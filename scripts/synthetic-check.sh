#!/usr/bin/env bash
# Prove the closed pipeline on a running host with harmless synthetic events.
# The events use a documentation-only source address and a fresh session ID.
set -euo pipefail
cd "$(dirname "$0")/.."
container=$(docker compose ps -q cowrie)
if [[ -z "$container" || $(docker inspect -f '{{.HostConfig.NetworkMode}}' "$container") != none ]]; then
  echo "Refused. Cowrie must be running in the closed baseline without a network." >&2
  exit 1
fi
session=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
docker compose exec -T cowrie /cowrie/cowrie-env/bin/python3 - "$session" <<'PY'
import datetime, json, socket, sys
with socket.create_connection(("127.0.0.1", 2222), 5) as listener:
    assert listener.recv(256).startswith(b"SSH-"), "The simulated SSH service did not answer"
now = datetime.datetime.now(datetime.timezone.utc).isoformat()
base = {"timestamp": now, "session": sys.argv[1], "src_ip": "192.0.2.10"}
events = [
    {"eventid": "cowrie.session.connect", "src_port": 40000, "dst_port": 2222},
    {"eventid": "cowrie.client.version", "version": "SSH-2.0-synthetic-check"},
    {"eventid": "cowrie.client.kex", "hassh": "ab" * 16},
    {"eventid": "cowrie.login.failed", "username": "synthetic-user", "password": "synthetic-secret-marker"},
    {"eventid": "cowrie.command.input", "input": "echo synthetic; TOKEN=synthetic-secret-marker true"},
    {"eventid": "cowrie.session.closed"},
]
with open("var/log/cowrie/cowrie.json", "a") as spool:
    for event in events:
        print(json.dumps({**base, **event}), file=spool)
PY
# Grafana already reaches Loki on the private query network.
url="http://loki:3100/loki/api/v1/query_range?query=%7Bjob%3D%22cowrie%22%7D%7C%3D%22$session%22"
for _ in $(seq 1 30); do
  result=$(docker compose exec -T grafana wget -qO- "$url" </dev/null 2>/dev/null) || result=
  if python3 -c '
import json, sys
text = sys.stdin.read()
rows = [json.loads(row[1]) for stream in json.loads(text)["data"]["result"] for row in stream["values"]] if text else []
if "synthetic-secret-marker" in text:
    sys.exit(3)
sys.exit(0 if len(rows) == 6 else 1)
' <<<"$result"; then
    echo "PASS: six synthetic events reached Loki and the submitted secret was removed."
    echo "In Grafana, open Cowrie Session Commands and enter session $session."
    exit
  elif [[ $? == 3 ]]; then
    echo "FAIL: redaction did not remove the synthetic secret. Keep the pilot closed." >&2
    exit 1
  fi
  sleep 2
done
echo "FAIL: the synthetic events did not reach Loki. Check the alloy and loki logs." >&2
exit 1
