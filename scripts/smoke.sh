#!/usr/bin/env bash
# Disposable local/CI project only. Never run this script against a deployment.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
project="honeypot-smoke-$$"
export PILOT_PERMIT_DIR="$scratch/runtime/permit"
export HEALTH_DIR="$scratch/health" GRAFANA_PASSWORD_FILE="$scratch/password" GRAFANA_PORT=13000
export SENSOR_ID=synthetic-smoke STACK_STATE_DIR="$scratch/data"
sudo install -d -m 0755 "$STACK_STATE_DIR"
mkdir -p "$PILOT_PERMIT_DIR"
install -d -m 0755 "$HEALTH_DIR"
sudo install -d -m 0750 -o 473 -g 473 "$STACK_STATE_DIR/alloy"
sudo install -d -m 0750 -o 10001 -g 10001 "$STACK_STATE_DIR/loki"
sudo install -d -m 0750 -o 472 -g 0 "$STACK_STATE_DIR/grafana"
sudo env "STACK_STATE_DIR=$STACK_STATE_DIR" bash scripts/quarantine.sh prepare
test_password=fixture-only-not-a-real-credential
printf '%s' "$test_password" >"$GRAFANA_PASSWORD_FILE"
chmod 0444 "$GRAFANA_PASSWORD_FILE"
compose() { docker compose -p "$project" "$@"; }
cleanup() {
  result=$?
  if (( result != 0 )); then
    compose ps -a >&2
    docker inspect --format "{{json .State.Health}}" "$(compose ps -aq grafana)" >&2 || true
    compose logs --no-color --tail=150 alloy loki grafana >&2
  fi
  compose down -v --remove-orphans
  sudo umount "$STACK_STATE_DIR/quarantine"
  sudo rm -rf -- "$scratch"
}
trap cleanup EXIT
bash scripts/bootstrap.sh --validate
bash scripts/bootstrap.sh --validate
compose run --rm --no-deps alloy validate /etc/alloy/config
compose run --rm --no-deps loki -config.file=/etc/loki/pilot.yaml -verify-config=true
compose up -d --wait --wait-timeout 180

docker inspect "$(compose ps -q cowrie)" "$(compose ps -q alloy)" "$(compose ps -q loki)" "$(compose ps -q grafana)" |
python3 -c '
import json, sys
containers = json.load(sys.stdin)
assert [c["HostConfig"]["Memory"] for c in containers] == [n * 1024**2 for n in (192,192,768,512)]
for c in containers:
    host = c["HostConfig"]
    assert c["Config"]["User"] and not c["Config"]["User"].startswith("0")
    assert host["ReadonlyRootfs"] and not host["Privileged"] and host["PidsLimit"] in (96,192)
    assert "ALL" in host["CapDrop"]
    assert host["RestartPolicy"]["Name"] == "on-failure" and host["RestartPolicy"]["MaximumRetryCount"] == 5
    assert host["NanoCpus"] > 0
    assert not any(m["Destination"] == "/var/run/docker.sock" for m in c["Mounts"])
assert containers[0]["HostConfig"]["NetworkMode"] == "none"
assert not any(c["HostConfig"]["PortBindings"] for c in containers[:3])
assert containers[3]["HostConfig"]["PortBindings"]["3000/tcp"][0]["HostIp"] == "127.0.0.1"
'
compose exec -T cowrie /cowrie/cowrie-env/bin/python3 - <<'PY'
import datetime, json, socket, time
from pathlib import Path
from datetime import timezone
assert socket.if_nameindex() == [(1, "lo")]
with socket.create_connection(("127.0.0.1", 2222), 5) as local:
    assert local.recv(256).startswith(b"SSH-")
for family, address in [(socket.AF_INET, ("192.0.2.1", 80)), (socket.AF_INET6, ("2001:db8::1", 80))]:
    try:
        with socket.socket(family) as probe:
            probe.settimeout(1)
            probe.connect(address)
    except OSError:
        continue
    raise AssertionError("Unexpected external route in closed namespace")
spool_path = Path("var/log/cowrie/cowrie.json")
for _ in range(25):
    if spool_path.is_file() and "cowrie.session.connect" in spool_path.read_text():
        break
    time.sleep(.2)
else:
    raise AssertionError("Cowrie did not write the in-namespace SSH connection to its JSON spool")
with spool_path.open("a") as spool:
    timestamp = datetime.datetime.now(timezone.utc).isoformat()
    fixtures = [
        ("cowrie.session.connect", "ignore synthetic-secret-marker", {"src_port": 41234, "dst_port": 2222}),
        ("cowrie.client.version", "ignore synthetic-secret-marker", {"version": "SSH-2.0-fixture"}),
        ("cowrie.client.kex", "ignore synthetic-secret-marker", {"hassh": "ab" * 16}),
        ("cowrie.login.failed", "ignore synthetic-secret-marker", {"username": "fixture\nuser"}),
        ("cowrie.session.file_download.failed", "ignore synthetic-secret-marker",
         {"url": "http://user:synthetic-secret-marker@example.invalid/x?token=synthetic-secret-marker"}),
        ("cowrie.session.file_download", "ignore synthetic-secret-marker",
         {"destfile": "/tmp/f", "shasum": "cd" * 32, "outfile": "synthetic-secret-marker"}),
        ("cowrie.session.file_upload", "ignore synthetic-secret-marker",
         {"filename": "f.sh", "shasum": "../synthetic-secret-marker"}),
        ("cowrie.command.input", "echo \"Unicode 雪\"\t; cat /etc/shadow"),
        ("cowrie.command.input", "PASSWORD='synthetic-secret-marker value' ls; "
         "curl -u fixture:synthetic-secret-marker https://user:synthetic-secret-marker@example.invalid/; "
         'echo \'{"token":"synthetic-secret-marker"}\''),
        ("cowrie.command.input", "echo repeat"),
        ("cowrie.command.input", "echo repeat"),
        ("cowrie.command.input", "echo " + "雪" * 1500),
    ]
    for eventid, command, *extra in fixtures:
        print(json.dumps({
            "eventid": eventid, "timestamp": timestamp,
            "session": "deadbeef", "src_ip": "192.0.2.42",
            "message": "synthetic-secret-marker", "password": "synthetic-secret-marker",
            "nested": {"password": "synthetic-secret-marker"}, "input": command,
            **(extra[0] if extra else {}),
        }), file=spool)
    print("malformed synthetic-secret-marker", file=spool)
PY
printf '%s\n' '{"cowrie_up":1,"disk_used_pct":10}' >"$HEALTH_DIR/health.jsonl"

grafana=http://127.0.0.1:$GRAFANA_PORT
curl -fsS -u "admin:$test_password" "$grafana/api/dashboards/uid/honeypot-pilot" |
  python3 -c 'import json,sys; assert len(json.load(sys.stdin)["dashboard"]["panels"]) == 8'
curl -fsS -u "admin:$test_password" "$grafana/api/dashboards/uid/cowrie-session-commands" >/dev/null
curl -fsS -u "admin:$test_password" "$grafana/api/dashboards/uid/honeypot-intelligence" |
  python3 -c 'import json,sys; assert len(json.load(sys.stdin)["dashboard"]["panels"]) == 9'
proxy="$grafana/api/datasources/proxy/uid/honeypot-loki/loki/api/v1"
for attempt in $(seq 1 30); do
  if curl -fsSG -u "admin:$test_password" "$proxy/query_range" \
      --data-urlencode 'query={job="cowrie",sensor_id="synthetic-smoke"}' \
      --data-urlencode 'direction=forward' --data-urlencode 'limit=100' >"$scratch/events" &&
     curl -fsSG -u "admin:$test_password" "$proxy/query" --data-urlencode \
      'query=last_over_time({job="pilot-health",sensor_id="synthetic-smoke"} | json | unwrap cowrie_up | __error__="" [3m])' >"$scratch/health-response"; then
    if python3 - "$scratch/events" "$scratch/health-response" <<'PY'
import json, sys
from pathlib import Path
raw = Path(sys.argv[1]).read_text()
if "synthetic-secret-marker" in raw:
    raise SystemExit(2)
events = [json.loads(row[1]) for stream in json.loads(raw)["data"]["result"] for row in stream["values"]]
fixture = [event for event in events if event["session"] == "deadbeef"]
keys = {"event_type","event_timestamp","session","src_ip","hosting_provider","honeypot_type","protocol","schema_version"}
if len(fixture) != 12:
    raise SystemExit(1)
commands = [row for row in fixture if row["event_type"] == "cowrie.command.input"]
expected = {
    "cowrie.session.connect": {"src_port": 41234, "dst_port": 2222},
    "cowrie.client.version": {"client_version": "SSH-2.0-fixture"},
    "cowrie.client.kex": {"hassh": "ab" * 16},
    "cowrie.login.failed": {"username": "fixture\nuser"},
    "cowrie.session.file_download.failed": {"url": "hxxp://[REDACTED]@example.invalid/x?token=[REDACTED]"},
    "cowrie.session.file_download": {"sha256": "cd" * 32, "filename": "/tmp/f"},
    "cowrie.session.file_upload": {"filename": "f.sh"},
}
for event in fixture:
    extra = {key: event[key] for key in set(event) - keys}
    if event["schema_version"] != 3 or not keys <= set(event):
        raise SystemExit(2)
    if event["event_type"] == "cowrie.command.input":
        if set(extra) != {"command"}:
            raise SystemExit(2)
    elif extra != expected[event["event_type"]]:
        raise SystemExit(2)
if [row["command"] for row in commands] != [
    'echo "Unicode 雪"\t; cat /etc/shadow',
    "PASSWORD=[REDACTED] ls; curl -u [REDACTED] https://[REDACTED]@example.invalid/; "
    "echo '{\"token\":\"[REDACTED]\"}'",
    "echo repeat",
    "echo repeat",
    "echo " + "雪" * 1363 + "…[truncated]",
]:
    raise SystemExit(2)
if len({event["event_timestamp"] for event in fixture}) != 1:
    raise SystemExit(2)
if any("command" in stream["stream"] for stream in json.loads(raw)["data"]["result"]):
    raise SystemExit(2)
health = json.loads(Path(sys.argv[2]).read_text())["data"]["result"]
if not any(float(row["value"][1]) == 1 for row in health):
    raise SystemExit(1)
PY
    then
      printf '%s\n' "PASS: containment, resource limits, provisioning, Loki ingestion and fixture redaction"
      COMPOSE_PROJECT_NAME="$project" bash scripts/synthetic-check.sh
      bash scripts/smoke-recovery.sh "$scratch" "$project"
      exit 0
    else
      result=$?
      if (( result == 2 )); then
        echo "Redaction check failed." >&2
        exit 1
      fi
    fi
  fi
  sleep 3
done
echo "Timed out waiting for fixture events and the health query." >&2
exit 1
