#!/usr/bin/env bash
# The owner controls the root-owned config and Docker socket.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z ${STACK_STATE_DIR:-} ]]; then
  [[ $(id -u) == 0 && $(stat -c '%u:%a' .env) == 0:600 ]]
  set -a
  source ./.env
  set +a
fi
state=${STACK_STATE_DIR:?}
permit=${PILOT_PERMIT_DIR:?}
latch="$state/shutdown.latch"
armed="$state/guard.armed"
[[ "$state" == /* && "$permit" == /* && -d "$state" ]]
[[ $(id -u) == 0 && $(stat -c '%u:%a' "$state") == 0:755 ]]
project_args=()
if [[ -n ${COMPOSE_PROJECT_NAME:-} ]]; then
  project_args=(-p "$COMPOSE_PROJECT_NAME")
fi
compose() { docker compose "${project_args[@]}" "$@"; }

# The state directory lives off /run, so this also serialises manual recovery.
exec 9>"$state/guard.lock"
flock -w 120 9

stop_stack() {
  rmdir "$permit" 2>/dev/null || [[ ! -e "$permit" ]]
  # Use the project label so an invalid Compose file or a removed overlay
  # cannot prevent shutdown. The default matches the name in compose.yaml.
  local running
  running=$(docker ps -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-aethyrtrap}")
  if [[ -n "$running" ]]; then
    local ids
    mapfile -t ids <<<"$running"
    docker stop "${ids[@]}"
  fi
}

trip() {
  # Removing an existing marker still works when there are no spare inodes.
  # Always try to stop the stack even if the filesystem rejects the write.
  if ! rm -f -- "$armed" || ! sync -f "$state"; then
    echo "Could not persist the shutdown transition. Keep the host stopped and investigate storage." >&2
  fi
  if [[ ! -e "$latch" ]] && pending=$(mktemp "$state/.shutdown.XXXXXX"); then
    if printf '%s %s\n' "$(date -u +%FT%TZ)" "$1" >"$pending" &&
       mv -T "$pending" "$latch"; then
      sync -f "$state" || true
    else
      rm -f -- "$pending" || true
    fi
  fi
  stop_stack
  printf '%s\n' "Pilot latched closed. Inspect $latch and explicitly reset after recovery." >&2
}

probe() {
  local usage
  usage=$(df -Pk "$state" | awk 'END { gsub(/%/, "", $5); print $4, $5 }') || return 1
  read -r available used <<< "$usage"
  inodes=$(df -Pi "$state" | awk 'END { gsub(/%/, "", $5); print $5 }') || return 1
  [[ "$available" =~ ^[0-9]+$ && "$used" =~ ^[0-9]+$ && "$inodes" =~ ^[0-9]+$ ]]
}

case "${1:-}" in
  stop)
    stop_stack
    exit
    ;;
  reset)
    if [[ ${2:-} != RESET || ( -f "$armed" && ! -e "$latch" ) ]]; then
      echo "Reset requires an unarmed or latched pilot and the explicit RESET argument." >&2
      exit 1
    fi
    stop_stack
    if ! probe || (( used >= 70 || inodes >= 70 || available <= 10485760 )); then
      echo "Reset refused. Disk blocks and inodes must be below warning thresholds." >&2
      exit 1
    fi
    install -m 0600 /dev/null "$armed"
    rm -f -- "$latch"
    sync -f "$state"
    echo "Latch cleared. The pilot remains stopped until a separate guarded start."
    exit
    ;;
  start|check) ;;
  *) echo "Use start, stop, check, or reset RESET." >&2; exit 2 ;;
esac

if [[ -e "$latch" || ! -f "$armed" ]]; then
  stop_stack
  echo "Pilot is latched closed. Inspect $latch." >&2
  exit 1
fi
if ! probe; then
  trip disk-probe-failed
  exit 1
fi
if (( used >= 80 || inodes >= 80 || available <= 6291456 )); then
  trip disk-shutdown-threshold
  exit 1
fi
if (( used >= 70 || inodes >= 70 || available <= 10485760 )); then
  logger -p daemon.warning -t aethyrtrap "Disk usage warning. Check telemetry growth."
fi
if [[ "$1" == start ]]; then
  if ! networks=$(compose config --networks); then
    trip stack-config-invalid
    exit 1
  fi
  if grep -Fxq sensor-edge <<<"$networks"; then
    if [[ "${PUBLIC_SENSORS_ENABLED:-false}" != true ]]; then
      trip sensor-edge-not-authorized
      exit 1
    fi
    # Keep the table in place through service stops and Docker restarts.
    # Delete and replace it in one kernel transaction.
    if ! {
      nft list table inet honeypot_edge >/dev/null 2>&1 &&
        printf '%s\n' 'delete table inet honeypot_edge'
      cat stack/sensor-edge.nft
    } | nft -f -; then
      trip sensor-edge-filter-install-failed
      exit 1
    fi
  fi
  if ! bash scripts/quarantine.sh prepare; then
    trip quarantine-prepare-failed
    exit 1
  fi
  install -d -m 0755 "$permit"
  services=()
  if [[ "${REMOTE_SENSOR:-false}" == true ]]; then
    services=(opencanary alloy)
    if [[ ",${COMPOSE_PROFILES:-}," == *,ssh,* ]]; then
      services+=(cowrie)
    fi
  fi
  if ! compose up -d --wait --wait-timeout 180 "${services[@]}"; then
    trip stack-start-failed
    exit 1
  fi
elif [[ -d "$permit" ]]; then
  if [[ "${PUBLIC_SENSORS_ENABLED:-false}" == true ]] && ! nft list table inet honeypot_edge >/dev/null; then
    trip sensor-edge-filter-missing
    exit 1
  fi
  bash scripts/host-check.sh "$available" "$used" "$inodes"
fi
