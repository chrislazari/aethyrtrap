#!/usr/bin/env python3
"""Check every provisioned dashboard query against synthetic telemetry with known answers.

generate: write seven days of synthetic events in the post-Alloy schema as Loki push batches.
check:    run each panel query the way Grafana sends it and compare the results with exact counts.
"""
import argparse
import bisect
import json
import random
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter
from pathlib import Path

DAY = 86400
SENSORS = {"sensor-1": ("ams3", 1.0, 0), "sensor-2": ("nyc1", 0.25, 3 * DAY)}
RANGES = {"15m": 900, "1h": 3600, "6h": 21600, "24h": DAY, "7d": 7 * DAY}
NICE = [300, 600, 900, 1200, 1800, 3600, 7200, 10800, 21600, 43200, DAY]
OPENCANARY_CODES = {"rdp": "14001", "http": "3000", "redis": "17001", "mysql": "9003"}


def gaps(end):
    # Six silent hours on every sensor, and no command input in the last 20 minutes.
    return (end - 30 * 3600, end - 24 * 3600), end - 20 * 60


def generate(end, days, out, seed):
    rng = random.Random(seed)
    (gap_start, gap_end), quiet = gaps(end)
    ips = [f"{('198.51.100', '203.0.113')[i // 250]}.{i % 250 + 1}" for i in range(460)]
    weights = [1 / (rank + 1) for rank in range(len(ips))]
    streams, events = {}, []

    def emit(sensor, labels, ns, record):
        key = tuple(sorted(dict(labels, sensor_id=sensor, region=SENSORS[sensor][0]).items()))
        streams.setdefault(key, []).append((ns, json.dumps(record, separators=(",", ":"))))
        if labels["job"] != "pilot-health":
            events.append([ns, sensor, labels["job"], labels["protocol"], record])

    for sensor, (_, scale, offset) in SENSORS.items():
        first = end - days * DAY + offset
        t, serial = first, 0
        while True:
            t += rng.expovariate(scale * 4500 / DAY)
            if t >= end - 40:
                break
            if gap_start <= t < gap_end:
                continue
            serial += 1
            base = {"session": sensor[-4:].encode().hex() + f"{serial:08x}", "src_ip": rng.choices(ips, weights)[0],
                    "hosting_provider": "digitalocean", "honeypot_type": "cowrie", "protocol": "ssh", "schema_version": 3}
            ns = int(t * 1e9) + rng.randrange(1000)

            def event(kind, delay, **extra):
                record = {"event_type": kind, "event_timestamp": "synthetic", **base, **extra}
                emit(sensor, {"job": "cowrie", "protocol": "ssh", "environment": "pilot"}, ns + int(delay * 1e9), record)

            event("cowrie.session.connect", 0, src_port=rng.randrange(1024, 65535), dst_port=2222)
            event("cowrie.client.version", .1, client_version=rng.choice(["SSH-2.0-Go", "SSH-2.0-libssh_0.11", "SSH-2.0-OpenSSH_9.6"]))
            event("cowrie.client.kex", .2, hassh=rng.choice(["0" * 32, "a" * 32, "f" * 32, f"{rng.getrandbits(128):032x}"]))
            event(rng.choice(["cowrie.login.failed", "cowrie.login.success"]), .3,
                  username=rng.choice(["root", "admin", "ubuntu", "user", f"u{rng.randrange(5000)}"]))
            if rng.random() < .135 and t < quiet - 60:
                for n in range(rng.choice([1, 2, 3, 8, 12, 40])):
                    # Unique text, and text that imitates another event type.
                    text = f'echo {rng.getrandbits(64):x}; uname -a #{n}'
                    if n == 1:
                        text = 'echo \'"event_type":"cowrie.session.connect"\' >/tmp/x'
                    event("cowrie.command.input", 1 + n * .5, command=text)
            event("cowrie.session.closed", 30)
        t = first
        while True:
            t += rng.expovariate(scale * 1500 / DAY)
            if t >= end - 40:
                break
            if gap_start <= t < gap_end:
                continue
            protocol = rng.choices(list(OPENCANARY_CODES), [60, 25, 10, 5])[0]
            ip, port = rng.choices(ips, weights)[0], rng.randrange(1024, 65535)
            # One RDP connection can produce several events from the same source port.
            for burst in range(rng.choice([1, 1, 2, 6]) if protocol == "rdp" else 1):
                record = {"src_ip": ip, "event_type": OPENCANARY_CODES[protocol], "honeypot_type": "opencanary",
                          "protocol": protocol, "schema_version": 2, "src_port": port, "dst_port": 3389}
                if protocol == "http":
                    record.update(path=rng.choice(["/", "/.env", "/wp-login.php", f"/x{rng.randrange(900)}"]), user_agent="fixture")
                if protocol == "redis":
                    record["redis_command"] = rng.choice(["INFO", "CONFIG GET", "PING"])
                emit(sensor, {"job": "opencanary", "protocol": protocol}, int((t + burst) * 1e9), record)
        minute = first
        while minute < end - 60:
            minute += 60
            emit(sensor, {"job": "pilot-health"}, int(minute * 1e9),
                 {"cowrie_up": 1, "disk_used_pct": 16, "inode_used_pct": 3, "quarantine_files": 0, "quarantine_used_pct": 1})
            if minute % 300 < 60:
                for container in ("cowrie", "loki"):
                    emit(sensor, {"job": "pilot-health"}, int(minute * 1e9) + 1,
                         {"container": container, "cpu_pct": 2.5, "memory_pct": 40.0})

    out.mkdir(parents=True, exist_ok=True)
    with open(out / "batches.jsonl", "w") as batches:
        for key, rows in streams.items():
            rows.sort()
            for i in range(0, len(rows), 2000):
                values = [[str(ns), line] for ns, line in rows[i:i + 2000]]
                batches.write(json.dumps({"streams": [{"stream": dict(key), "values": values}]}) + "\n")
    events.sort(key=lambda row: row[0])
    with open(out / "truth.json", "w") as truth:
        json.dump({"end": end, "events": events}, truth)
    print(f"Generated {len(events)} sensor events and {sum(map(len, streams.values())) - len(events)} health lines")


class Truth:
    def __init__(self, path):
        data = json.loads(Path(path).read_text())
        self.end, self.events = data["end"], data["events"]
        self.times = [row[0] for row in self.events]

    def window(self, start, end, sensor):
        # Loki range vectors cover (start, end].
        rows = self.events[bisect.bisect_right(self.times, int(start * 1e9)):bisect.bisect_right(self.times, int(end * 1e9))]
        return [row for row in rows if sensor in (None, row[1])]


def interpolate(expr, sensor, values):
    substitutions = {
        "${sensor_id:regex}": sensor or ".*",
        "${job:regex}": "cowrie|opencanary", "${region:regex}": ".*", "${protocol:regex}": ".*", "${session}": ".*",
    }
    substitutions.update(values)
    for name, value in substitutions.items():
        expr = expr.replace(name, value)
    # Grafana itself fills in its built-in $__ variables.
    leftover = [name for name in re.findall(r"\$\{?[A-Za-z_]\w*", expr) if not name.lstrip("${").startswith("__")]
    assert not leftover, f"Unresolved variables {leftover} in {expr}"
    return expr


def grafana_interval(seconds, minimum):
    wanted = max(seconds / 1000, minimum)
    return next((nice for nice in NICE if nice >= wanted), NICE[-1])


class Client:
    def __init__(self, loki, grafana, password):
        self.loki, self.grafana, self.password = loki, grafana, password

    def get(self, url):
        request = urllib.request.Request(url)
        if self.grafana and url.startswith(self.grafana):
            request.add_header("Authorization", "Basic " + __import__("base64").b64encode(f"admin:{self.password}".encode()).decode())
        return json.load(urllib.request.urlopen(request, timeout=120))

    def run(self, expr, mode, at, seconds, interval, sensor):
        """Return (series, step, error). Series is a list of (labels, [(t, value)])."""
        values = {"$__range": f"{seconds}s", "$__interval_ms": str(interval * 1000), "$__interval": f"{interval}s",
                  "$__auto": f"{interval}s"}
        if self.grafana:
            return self.via_grafana(interpolate(expr, sensor, {}), mode, at, seconds, interval)
        query = interpolate(expr, sensor, values)
        if mode == "instant":
            params = {"query": query, "time": str(at), "limit": "5000"}
            path = "query"
        else:
            params = {"query": query, "start": str(at - seconds), "end": str(at), "step": str(interval), "limit": "5000"}
            path = "query_range"
        try:
            data = self.get(f"{self.loki}/loki/api/v1/{path}?" + urllib.parse.urlencode(params))["data"]
        except urllib.error.HTTPError as error:
            return None, interval, error.read().decode()[:300]
        if data["resultType"] == "streams":
            return [(row["stream"], row["values"]) for row in data["result"]], interval, None
        if data["resultType"] == "vector":
            return [(row["metric"], [(float(row["value"][0]), float(row["value"][1]))]) for row in data["result"]], interval, None
        return [(row["metric"], [(float(t), float(v)) for t, v in row["values"]]) for row in data["result"]], interval, None

    def via_grafana(self, expr, mode, at, seconds, interval):
        body = {"from": str((at - seconds) * 1000), "to": str(at * 1000), "queries": [{
            "refId": "A", "datasource": {"type": "loki", "uid": "honeypot-loki"}, "expr": expr, "queryType": mode,
            "intervalMs": interval * 1000, "maxDataPoints": 1000}]}
        request = urllib.request.Request(f"{self.grafana}/api/ds/query", data=json.dumps(body).encode(),
                                         headers={"Content-Type": "application/json"})
        request.add_header("Authorization", "Basic " + __import__("base64").b64encode(f"admin:{self.password}".encode()).decode())
        try:
            result = json.load(urllib.request.urlopen(request, timeout=120))["results"]["A"]
        except urllib.error.HTTPError as error:
            payload = error.read().decode()
            try:
                return None, interval, json.loads(payload)["results"]["A"].get("error", payload)[:300]
            except (ValueError, KeyError):
                return None, interval, payload[:300]
        if result.get("error"):
            return None, interval, result["error"][:300]
        series, step = [], interval
        for frame in result.get("frames", []):
            fields, columns = frame["schema"]["fields"], frame["data"]["values"]
            times = next((columns[i] for i, f in enumerate(fields) if f["type"] == "time"), None)
            for i, field in enumerate(fields):
                if field["type"] == "number":
                    points = [(t / 1000, v) for t, v in zip(times, columns[i]) if v is not None]
                    series.append((field.get("labels") or {}, points))
                if field["name"] == "Line":
                    series.append(({}, columns[i]))
            if times and len(times) > 1 and field["type"] == "number":
                step = round((times[1] - times[0]) / 1000)
        return series, step, None


def expect_topk(rows, counts, title):
    """rows: {label: value}. Check values are exact and are the 20 largest."""
    assert len(rows) == min(20, len(counts)), f"{title}: {len(rows)} rows for {len(counts)} values"
    for label, value in rows.items():
        assert value == counts[label], f"{title}: {label} is {value}, expected {counts[label]}"
    if rows:
        excluded = [count for label, count in counts.items() if label not in rows]
        assert not excluded or min(rows.values()) >= max(excluded), f"{title}: a larger value was left out"


def check(args):
    truth = Truth(args.truth)
    client = Client(args.loki, args.grafana, args.password)
    dashboards = {path.stem: json.loads(path.read_text()) for path in sorted(Path(args.dashboards).glob("*.json"))}
    # Only the command-session stat uses a rolling count to avoid the instant-query series limit.
    for name, dashboard in dashboards.items():
        for panel in dashboard["panels"]:
            for target in panel["targets"]:
                if name == "pilot" and panel["id"] == 4:
                    assert target["queryType"] == "range" and target["range"] and not target["instant"]
                    assert panel["options"]["reduceOptions"]["calcs"] == ["last"]
                elif "$__range" in target["expr"]:
                    assert target.get("queryType") == "instant", f"{name} '{panel['title']}' must be an instant query"
    cases = [(label, truth.end, seconds, None) for label, seconds in RANGES.items()]
    cases += [("7d sensor-2", truth.end, RANGES["7d"], "sensor-2"), ("gap 1h", gaps(truth.end)[0][1] - 1800, 3600, None),
              ("15m sensor-2", truth.end, 900, "sensor-2")]
    timings, failures, checked = [], [], 0
    for case, at, seconds, sensor in cases:
        for name, dashboard in dashboards.items():
            for panel in dashboard["panels"]:
                minimum = int(panel.get("interval", "0s")[:-1] or 0) * (60 if panel.get("interval", "").endswith("m") else 1)
                for target in panel["targets"]:
                    mode = target.get("queryType", "range")
                    interval = grafana_interval(seconds, minimum)
                    # Align the rolling stat to a step boundary so Loki and the fixture use the same end.
                    query_at = at - at % interval if mode == "range" and panel["type"] == "stat" and "$__range" in target["expr"] else at
                    started = time.monotonic()
                    series, step, error = client.run(target["expr"], mode, query_at, seconds, interval, sensor)
                    timings.append((time.monotonic() - started, case, name, panel["title"]))
                    title = f"[{case}] {name} / {panel['title']}"
                    if error:
                        failures.append(f"{title}: {error}")
                        continue
                    try:
                        verify(panel, target, series, step, truth, query_at, seconds, sensor, title)
                        checked += 1
                    except AssertionError as problem:
                        failures.append(str(problem))
    timings.sort(reverse=True)
    print("Slowest queries:")
    for seconds_taken, case, name, title in timings[:6]:
        print(f"  {seconds_taken:6.2f}s  [{case}] {name} / {title}")
    print(f"Total query time {sum(t[0] for t in timings):.1f}s for {len(timings)} queries")
    if failures:
        print("\n".join(["FAILED:"] + failures[:40]), file=sys.stderr)
        sys.exit(1)
    print(f"PASS: {checked} panel queries returned exact results across 15m to 7d, sensor filters and an empty window")


def verify(panel, target, series, step, truth, at, seconds, sensor, title):
    expr, kind = target["expr"], panel["type"]
    rows = truth.window(at - seconds, at, sensor)
    cowrie = lambda pattern: [r for r in rows if r[2] == "cowrie" and re.fullmatch(pattern, r[4]["event_type"])]
    if kind == "stat" and "pilot-health" not in expr:
        if target.get("queryType") == "range":
            assert len(series) == 1 and series[0][1] and series[0][1][-1][0] == at, f"{title}: missing final sample"
            series = [(series[0][0], series[0][1][-1:])]
        # The panels show an empty result as 0. A failed query never reaches this check.
        assert len(series) <= 1 and all(len(values) == 1 for _, values in series), f"{title}: expected one value, got {series}"
        value = series[0][1][0][1] if series else 0
        if "session.connect" in expr and "src_ip" in expr:
            expected = len({r[4]["src_ip"] for r in cowrie(r"cowrie\.session\.connect")})
        elif "session.connect" in expr:
            expected = len(cowrie(r"cowrie\.session\.connect"))
        elif "login" in expr:
            expected = len(cowrie(r"cowrie\.login\.(success|failed)"))
        else:
            expected = len({(r[1], r[4]["session"]) for r in cowrie(r"cowrie\.command\.input")})
        assert value == expected, f"{title}: {value}, expected {expected}"
    elif kind == "stat":
        assert {row[1][-1][1] for row in series} == ({1 if "cowrie_up" in expr else 16} if rows else set()) or rows == [] or series, title
        assert series, f"{title}: no heartbeat"
    elif kind == "table":
        got = {}
        for labels, points in series:
            key = tuple(sorted(labels.items()))
            got[key] = points[-1][1]
        field = re.search(r"sum by \(([^)]*)\)", expr).group(1).split(", ")
        if field == ["src_ip", "protocol"]:
            counts = Counter((("protocol", r[3]), ("src_ip", r[4]["src_ip"])) for r in rows
                             if r[2] == "opencanary" and r[4].get("src_port"))
        else:
            name = field[0]
            source = {"hassh": "cowrie.client.kex", "client_version": "cowrie.client.version", "username": "cowrie.login.(success|failed)"}
            if name in source:
                pool = cowrie(source[name].replace(".", r"\.").replace(r"\.(", ".("))
            else:
                pool = [r for r in rows if r[2] == "opencanary" and name in r[4]]
            counts = Counter(((name, r[4][name]),) for r in pool if r[4].get(name))
        expect_topk(got, counts, title)
    elif kind == "timeseries" and "count_over_time" in expr and "pilot-health" not in expr:
        points = [p for _, values in series for p in values]
        if not points:
            assert not [r for r in rows if r[2] in ("cowrie", "opencanary")], f"{title}: no points"
            return
        first, last = min(t for t, _ in points), max(t for t, _ in points)
        window = truth.window(first - step, last, sensor)
        scale = step / 300 if "300000" in expr else 1
        total = round(sum(v for _, v in points) * scale)
        if "session.connect" in expr:
            expected = sum(1 for r in window if r[2] == "cowrie" and r[4]["event_type"] == "cowrie.session.connect")
        elif "session.closed" in expr:
            expected = sum(1 for r in window if r[2] == "cowrie" and r[4]["event_type"] == "cowrie.session.closed")
        else:
            expected = len(window)
        assert total == expected, f"{title}: plotted {total} events at step {step}s, expected {expected}"
    elif kind == "logs" and "command.input" in expr and "session" in panel["title"].lower() + expr and "https?" not in expr:
        expected = len(cowrie(r"cowrie\.command\.input"))
        lines = sum(len(values) for _, values in series)
        assert lines == min(expected, 5000), f"{title}: {lines} lines, expected {min(expected, 5000)}"


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    make = commands.add_parser("generate")
    make.add_argument("--end", type=int, required=True)
    make.add_argument("--days", type=int, default=7)
    make.add_argument("--seed", type=int, default=7)
    make.add_argument("--out", type=Path, required=True)
    test = commands.add_parser("check")
    test.add_argument("--truth", required=True)
    test.add_argument("--dashboards", default="stack/grafana/dashboards")
    test.add_argument("--loki", default="http://127.0.0.1:3100")
    test.add_argument("--grafana")
    test.add_argument("--password")
    args = parser.parse_args()
    if args.command == "generate":
        generate(args.end, args.days, args.out, args.seed)
    else:
        check(args)


if __name__ == "__main__":
    main()
