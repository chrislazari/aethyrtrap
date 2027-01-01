#!/usr/bin/env bash
# Disposable test: load seven days of synthetic telemetry into the pinned Loki with the repository
# query limits and the production memory and CPU limits, then check every dashboard panel directly
# and through the pinned Grafana. Only ingestion settings differ, so that past days can be loaded.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
project="honeypot-queries-$$"
loki_image=$(sed -n 's/^ *image: \(grafana\/loki:.*\)$/\1/p' compose.yaml)
grafana_image=$(sed -n 's/^ *image: \(grafana\/grafana:.*\)$/\1/p' compose.yaml)
cleanup() {
  status=$?
  (( status == 0 )) || docker logs --tail 40 "$project-loki" >&2 || true
  docker rm -f "$project-loki" "$project-grafana" >/dev/null 2>&1 || true
  docker network rm "$project" >/dev/null 2>&1 || true
  sudo rm -rf -- "$scratch"
}
trap cleanup EXIT

# Both Loki configurations must apply the same query limits.
python3 - <<'PY'
import yaml
local, spaces = (yaml.safe_load(open(f"stack/{name}.yaml"))["limits_config"] for name in ("loki", "loki-spaces"))
for key in ("max_query_length", "max_query_series", "max_query_parallelism", "tsdb_max_query_parallelism",
            "split_queries_by_interval", "split_instant_metric_queries_by_interval", "query_timeout"):
    assert local.get(key) == spaces.get(key), f"{key} differs between loki.yaml and loki-spaces.yaml"
PY

end=$(( $(date +%s) - 120 ))
python3 scripts/dashboard-queries.py generate --end "$end" --out "$scratch/data"
mkdir -p "$scratch/loki"
python3 - "$scratch/loki/config.yaml" <<'PY'
import sys, yaml
config = yaml.safe_load(open("stack/loki.yaml"))
config["limits_config"].update(reject_old_samples=False, ingestion_rate_mb=64, ingestion_burst_size_mb=64,
                               per_stream_rate_limit="64MB", per_stream_rate_limit_burst="64MB")
yaml.safe_dump(config, open(sys.argv[1], "w"))
PY
sudo chown -R 10001:10001 "$scratch/loki"
docker network create "$project" >/dev/null
docker run -d --name "$project-loki" --network "$project" --network-alias loki --user 10001:10001 \
  --memory 768m --cpus 0.65 -p 127.0.0.1:13100:3100 \
  -v "$scratch/loki:/loki" "$loki_image" -config.file=/loki/config.yaml >/dev/null
for attempt in $(seq 1 60); do
  curl -fs http://127.0.0.1:13100/ready >/dev/null 2>&1 && break
  [[ "$attempt" != 60 ]] || { echo "Loki did not start." >&2; exit 1; }
  sleep 2
done
python3 - "$scratch/data/batches.jsonl" <<'PY'
import sys, urllib.request
for line in open(sys.argv[1]):
    urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:13100/loki/api/v1/push", data=line.encode(),
                                                  headers={"Content-Type": "application/json"})).read()
PY
# Write the loaded data to storage, as it would be after hours of normal running.
curl -fsS -X POST http://127.0.0.1:13100/flush
sleep 20

printf 'fixture-only' >"$scratch/password"
chmod 0444 "$scratch/password"
docker run -d --name "$project-grafana" --network "$project" --user 472:0 --memory 512m -p 127.0.0.1:13002:3000 \
  -e GF_SECURITY_ADMIN_PASSWORD__FILE=/run/password -e GF_ANALYTICS_REPORTING_ENABLED=false \
  -e GF_ANALYTICS_CHECK_FOR_UPDATES=false -e GF_PLUGINS_PREINSTALL_DISABLED=true \
  -v "$scratch/password:/run/password:ro" \
  -v "$PWD/stack/grafana/provisioning/datasources:/etc/grafana/provisioning/datasources:ro" \
  -v "$PWD/stack/grafana/provisioning/dashboards:/etc/grafana/provisioning/dashboards:ro" \
  -v "$PWD/stack/grafana/dashboards:/dashboards:ro" "$grafana_image" >/dev/null
for attempt in $(seq 1 60); do
  curl -fs -u admin:fixture-only http://127.0.0.1:13002/api/dashboards/uid/honeypot-pilot >/dev/null 2>&1 && break
  [[ "$attempt" != 60 ]] || { echo "Grafana did not provision the dashboards." >&2; docker logs --tail 30 "$project-grafana" >&2; exit 1; }
  sleep 2
done

echo "== Loki direct"
python3 scripts/dashboard-queries.py check --truth "$scratch/data/truth.json" --loki http://127.0.0.1:13100
echo "== Through Grafana, as the dashboards send them"
python3 scripts/dashboard-queries.py check --truth "$scratch/data/truth.json" --loki http://127.0.0.1:13100 \
  --grafana http://127.0.0.1:13002 --password fixture-only
id=$(docker inspect -f '{{.Id}}' "$project-loki")
peak=$(cat "/sys/fs/cgroup/system.slice/docker-$id.scope/memory.peak" 2>/dev/null || echo 0)
echo "Loki peak memory: $(( peak / 1048576 )) MiB of 768 MiB"
echo "PASS: every dashboard panel returned exact results through Loki and Grafana"
