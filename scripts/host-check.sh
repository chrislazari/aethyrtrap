#!/usr/bin/env bash
# Run as root under a timer from a root-owned installation.
set -euo pipefail
cd "$(dirname "$0")/.."
available=$1
used=$2
inodes=$3

# Raw spool is memory-backed. Periodic truncation bounds lifetime while the timer is healthy.
# Count the rotation in the host journal so potential tail gaps are visible.
stamp="$(dirname "${PILOT_PERMIT_DIR:?}")/raw-rotation"
now=$(date +%s)
if [[ ! -e $stamp ]]; then
  touch "$stamp"
elif (( now - $(stat -c %Y "$stamp") >= 1800 )); then
  if [[ -n $(docker compose ps -q --status running cowrie) ]]; then
    docker compose exec -T cowrie /cowrie/cowrie-env/bin/python3 -c '
import os, stat
try:
    fd = os.open("var/log/cowrie/cowrie.json", os.O_WRONLY | os.O_NOFOLLOW)
except FileNotFoundError:
    raise SystemExit(0)
with os.fdopen(fd, "wb") as spool:
    if stat.S_ISREG(os.fstat(spool.fileno()).st_mode):
        spool.truncate(0)
'
    logger -t aethyrtrap "Raw spool truncated. Check for collection gaps around rotation."
  fi
  if [[ "${PUBLIC_SENSORS_ENABLED:-false}" == true && -n $(docker compose ps -q --status running opencanary) ]]; then
    docker compose exec -T opencanary python -c '
import os, stat
for name in ("events.jsonl", "events.jsonl.1", "events.jsonl.2"):
    try:
        fd = os.open("/canary/" + name, os.O_WRONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        continue
    with os.fdopen(fd, "wb") as spool:
        if stat.S_ISREG(os.fstat(spool.fileno()).st_mode):
            spool.truncate(0)
'
    logger -t aethyrtrap "OpenCanary raw spool truncated. Check for collection gaps around rotation."
  fi
  touch "$stamp"
fi

health_file=${HEALTH_DIR:?set HEALTH_DIR in service environment}/health.jsonl
if [[ -f $health_file ]] && (( $(stat -c %s "$health_file") >= 262144 )); then
  truncate -s 0 "$health_file"
fi
if ! bash scripts/quarantine.sh expire >>"$health_file"; then
  logger -p daemon.warning -t aethyrtrap "Quarantine expiry failed. Check the quarantine mount."
fi
services=$(docker compose ps --status running --services)
cowrie_up=0
if grep -qx cowrie <<<"$services"; then
  cowrie_up=1
fi
printf '{"cowrie_up":%d,"disk_used_pct":%d,"disk_free_kib":%d,"inode_used_pct":%d}\n'   "$cowrie_up" "$used" "$available" "$inodes" >>"$health_file"
chmod 0644 "$health_file"

if [[ "${PUBLIC_SENSORS_ENABLED:-false}" == true ]]; then
  # Read Alloy's loopback endpoint from its network namespace using the host
  # client. No metrics port or Docker socket is exposed to a container.
  alloy_id=$(docker compose ps -q alloy)
  alloy_pid=0
  if [[ -n "$alloy_id" ]]; then
    alloy_pid=$(docker inspect -f '{{.State.Pid}}' "$alloy_id")
  fi
  metrics=
  if (( alloy_pid > 0 )); then
    metrics=$(nsenter -t "$alloy_pid" -n curl -fsS --max-time 3 http://127.0.0.1:12345/metrics) || metrics=
  fi
  printf '%s\n' "$metrics" | python3 -c '
import json, sys
totals = {"ingestion_dropped_entries_total": 0, "ingestion_retries_total": 0}
names = {"loki_write_dropped_entries_total": "ingestion_dropped_entries_total",
         "loki_write_batch_retries_total": "ingestion_retries_total"}
present = False
for line in sys.stdin:
    if line.strip():
        present = True
    if line.startswith("#") or not line.strip():
        continue
    metric, value = line.rsplit(maxsplit=1)
    if metric.split("{", 1)[0] in names:
        totals[names[metric.split("{", 1)[0]]] += float(value)
print(json.dumps(dict(totals, alloy_metrics_up=int(present))))
' >>"$health_file"

  ids=$(docker compose ps -aq)
  if [[ -n "$ids" ]]; then
    mapfile -t ids <<<"$ids"
    docker inspect --format '{"service":{{json (index .Config.Labels "com.docker.compose.service")}},"state":{{json .State.Status}},"health":{{if .State.Health}}{{json .State.Health.Status}}{{else}}"unprobed"{{end}},"oom_killed":{{.State.OOMKilled}}}' "${ids[@]}" >>"$health_file"
  fi
  ids=$(docker compose ps -q)
  if [[ -n "$ids" ]]; then
    mapfile -t ids <<<"$ids"
    timeout 15 docker stats --no-stream --format '{{json .}}' "${ids[@]}" |
      python3 -c '
import json, sys
for line in sys.stdin:
    row = json.loads(line)
    print(json.dumps({"container": row["Name"], "cpu_pct": float(row["CPUPerc"].rstrip("%")),
                      "memory_pct": float(row["MemPerc"].rstrip("%")), "memory_usage": row["MemUsage"]}))
' >>"$health_file"
  fi
fi
