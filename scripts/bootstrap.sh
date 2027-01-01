#!/usr/bin/env bash
# Install or refresh the closed pilot from a reviewed release.
set -euo pipefail
umask 077
source_root=$(cd "$(dirname "$0")/.." && pwd)

if [[ ${1:-} == --validate ]]; then
  cd "$source_root"
  if [[ "${REMOTE_SENSOR:-false}" != true ]]; then
    [[ -s ${GRAFANA_PASSWORD_FILE:?} && -r "$GRAFANA_PASSWORD_FILE" ]]
  fi
  docker compose config -q
  exit
fi
if [[ $# -gt 1 || ( $# -eq 1 && ${1:-} != --stage ) || $(id -u) != 0 ]]; then
  echo "Run the reviewed bootstrap with sudo. Use --validate for a non-mutating Compose check." >&2
  exit 2
fi
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 24.04 && $(dpkg --print-architecture) == amd64 ]] || {
  echo "Bootstrap supports Ubuntu 24.04 on amd64." >&2
  exit 2
}

install_root=/opt/aethyrtrap
state=/var/lib/aethyrtrap
password=/etc/aethyrtrap/grafana-password

if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  apt-get update
  apt-get install -y ca-certificates curl gpg
  install -d -m 0755 /etc/apt/keyrings
  key=$(mktemp)
  trap 'rm -f -- "$key"' EXIT
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o "$key"
  fingerprint=$(gpg --batch --show-keys --with-colons "$key" | awk -F: '$1=="fpr" && !seen++ {print $10}')
  [[ "$fingerprint" == 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 ]]
  install -m 0644 "$key" /etc/apt/keyrings/docker.asc
  printf '%s\n' 'deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable' >/etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
fi
systemctl enable --now docker.service
major=$(docker version --format '{{.Server.Version}}' | cut -d. -f1)
[[ "$major" =~ ^[0-9]+$ ]] && (( major >= 28 ))

# New installations start armed once. Reruns never recreate a removed marker.
if [[ ! -e "$state" ]] && mkdir -m 0755 "$state"; then
  install -m 0600 /dev/null "$state/guard.armed"
  sync -f "$state"
fi
[[ $(stat -c '%u:%a' "$state") == 0:755 ]]
install -d -m 0755 "$state/health" "$install_root"
install -d -o 473 -g 473 -m 0750 "$state/alloy"
install -d -o 10001 -g 10001 -m 0750 "$state/loki"
install -d -o 472 -g 0 -m 0750 "$state/grafana"

if [[ "$source_root" != "$install_root" ]]; then
  (cd "$source_root" && tar -cf - compose*.yaml stack scripts) |
    (cd "$install_root" && tar --no-same-owner -xf -)
fi
if [[ ! -e "$install_root/.env" ]]; then
  cat >"$install_root/.env" <<'ENV'
STACK_STATE_DIR=/var/lib/aethyrtrap
HEALTH_DIR=/var/lib/aethyrtrap/health
GRAFANA_PASSWORD_FILE=/etc/aethyrtrap/grafana-password
PILOT_PERMIT_DIR=/run/aethyrtrap/permit
GRAFANA_PORT=3000
SENSOR_ID=sensor-1
SENSOR_REGION=ams3
ENV
fi
[[ $(stat -c '%u:%a' "$install_root/.env") == 0:600 ]]
cd "$install_root"
set -a
source ./.env
set +a
[[ "$STACK_STATE_DIR" == "$state" && "$GRAFANA_PASSWORD_FILE" == "$password" ]]
[[ "$PILOT_PERMIT_DIR" == /run/aethyrtrap/permit && "$GRAFANA_PORT" == 3000 ]]
if [[ "${PUBLIC_SENSORS_ENABLED:-false}" == true ]]; then
  command -v nft >/dev/null || apt-get install -y nftables
  if [[ ! -e "$state/opencanary.conf" ]]; then
    install -m 0644 stack/opencanary.conf "$state/opencanary.conf"
  fi
  if [[ "${REMOTE_SENSOR:-false}" == true ]]; then
    [[ "$LOKI_PUSH_URL" == https://* ]]
  fi
fi
if [[ ":${COMPOSE_FILE:-}:" == *:compose.spaces.yaml:* ]]; then
  [[ $(stat -c '%u:%a' /etc/aethyrtrap/loki-spaces.env) == 0:600 ]] || {
    echo "Provide /etc/aethyrtrap/loki-spaces.env owned by root with mode 0600." >&2
    exit 2
  }
fi
if [[ "${REMOTE_SENSOR:-false}" != true && ${1:-} != --stage ]] &&
   [[ ! -f "$password" || -L "$password" || ! -s "$password" || $(stat -c '%u:%g:%a' "$password") != 0:0:440 ]]; then
  echo "Provide a nonempty Grafana password file at $password owned by root:root with mode 0440." >&2
  exit 2
fi
docker compose config -q

install -m 0644 stack/aethyrtrap.service stack/aethyrtrap-check.{service,timer} /etc/systemd/system/
systemctl daemon-reload
if [[ ${1:-} == --stage ]]; then
  echo "Closed pilot staged. Supply the Grafana password out of band before starting the service."
  exit
fi
bash scripts/bootstrap.sh --validate
systemctl enable aethyrtrap.service aethyrtrap-check.timer
if [[ ! -f "$state/guard.armed" || -e "$state/shutdown.latch" ]]; then
  systemctl stop aethyrtrap.service
  echo "Installed and validated. Start refused because the pilot is latched closed." >&2
  exit 1
fi
systemctl restart aethyrtrap.service
systemctl start aethyrtrap-check.timer
