#!/usr/bin/env bash
# Called only by the disposable Docker smoke test.
set -euo pipefail
scratch=$1
project=$2
[[ "$project" == honeypot-smoke-* && "$STACK_STATE_DIR" == "$scratch/data" &&
   "$PILOT_PERMIT_DIR" == "$scratch/runtime/permit" ]]
mkdir -p "$scratch/bin"
cat >"$scratch/bin/df" <<'STUB'
#!/usr/bin/env bash
printf 'Filesystem blocks used available percent mount\n'
case "$1" in
  -Pk)
    case "$TEST_DISK" in
      hot) printf 'fixture 24000000 20000000 4000000 84%% %s\n' "$2" ;;
      cool) printf 'fixture 24000000 8000000 16000000 34%% %s\n' "$2" ;;
      *) exit 2 ;;
    esac
    ;;
  -Pi) printf 'fixture 100 10 90 10%% %s\n' "$2" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$scratch/bin/df"
guard() {
  local scenario=$1
  shift
  sudo env "PATH=$scratch/bin:$PATH" "TEST_DISK=$scenario" \
    "COMPOSE_PROJECT_NAME=$project" "STACK_STATE_DIR=$STACK_STATE_DIR" \
    "PILOT_PERMIT_DIR=$PILOT_PERMIT_DIR" "HEALTH_DIR=$HEALTH_DIR" \
    "GRAFANA_PASSWORD_FILE=$GRAFANA_PASSWORD_FILE" "GRAFANA_PORT=$GRAFANA_PORT" \
    "SENSOR_ID=$SENSOR_ID" bash scripts/pilot-guard.sh "$@"
}
must_fail() {
  if "$@"; then
    echo "Expected refusal: $*" >&2
    exit 1
  fi
}
compose() { docker compose -p "$project" "$@"; }
sudo install -m 0600 /dev/null "$STACK_STATE_DIR/guard.armed"
cowrie=$(compose ps -q cowrie)
must_fail guard hot check
latch="$STACK_STATE_DIR/shutdown.latch"
[[ $(stat -c '%u:%a' "$latch") == 0:600 ]]
[[ ! -e "$STACK_STATE_DIR/guard.armed" && ! -e "$PILOT_PERMIT_DIR" ]]
[[ -z $(compose ps -q --status running) ]]
must_fail docker start "$cowrie"
must_fail compose restart cowrie
must_fail compose up -d cowrie
# Simulate /run being lost on reboot while the filesystem and latch persist.
rmdir "$(dirname "$PILOT_PERMIT_DIR")"
must_fail guard cool start
must_fail guard hot reset RESET
must_fail guard cool reset
[[ -f "$latch" && ! -e "$PILOT_PERMIT_DIR" ]]
guard cool reset RESET
[[ ! -e "$latch" && ! -e "$PILOT_PERMIT_DIR" && -f "$STACK_STATE_DIR/guard.armed" ]]
[[ -z $(compose ps -q --status running) ]]
guard cool start
sudo test -d "$PILOT_PERMIT_DIR"
running=$(compose ps --services --status running | sort)
[[ "$running" == $'alloy\ncowrie\ngrafana\nloki' ]] || {
  printf 'Unexpected services after recovery:\n%s\n' "$running" >&2
  exit 1
}
guard cool stop
[[ ! -e "$PILOT_PERMIT_DIR" && -z $(compose ps -q --status running) ]]
printf '%s\n' "PASS: persistent shutdown, blocked container and Compose restart, simulated reboot, and explicit recovery"
