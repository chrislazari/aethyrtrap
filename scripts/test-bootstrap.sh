#!/usr/bin/env bash
# Exercise installer filesystem changes with mocked Ubuntu and systemd on CI.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'sudo rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch"/{bin,source,etc/systemd/system,etc/aethyrtrap,var/lib,opt,run}
cp -R compose.yaml stack scripts "$scratch/source/"
python3 - "$scratch" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
bootstrap = root / "source/scripts/bootstrap.sh"
text = bootstrap.read_text()
for path in ("/etc/os-release", "/opt/aethyrtrap", "/var/lib/aethyrtrap",
             "/etc/aethyrtrap", "/run/aethyrtrap", "/etc/systemd/system"):
    text = text.replace(path, str(root) + path)
bootstrap.write_text(text)
PY
printf 'ID=ubuntu\nVERSION_ID=24.04\n' >"$scratch/etc/os-release"
cat >"$scratch/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$SYSTEMCTL_LOG"
STUB
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == version ]]; then
  echo 28
else
  exec "$REAL_DOCKER" "$@"
fi
STUB
chmod +x "$scratch/bin/"*
bootstrap() {
  sudo env "PATH=$scratch/bin:$PATH" "SYSTEMCTL_LOG=$scratch/systemctl.log" \
    "REAL_DOCKER=$(command -v docker)" bash "$scratch/source/scripts/bootstrap.sh" "$@"
}
bootstrap --stage
if sudo grep -Eq '^((enable aethyrtrap)|(start aethyrtrap)|(restart aethyrtrap))' "$scratch/systemctl.log"; then
  echo "Secret-free staging must leave the pilot stopped." >&2
  exit 1
fi
printf 'fixture-only-test-password\n' >"$scratch/etc/aethyrtrap/grafana-password"
sudo chown root:root "$scratch/etc/aethyrtrap/grafana-password"
sudo chmod 0440 "$scratch/etc/aethyrtrap/grafana-password"
bootstrap
state="$scratch/var/lib/aethyrtrap"
installation="$scratch/opt/aethyrtrap"
[[ $(stat -c '%u:%a' "$state") == 0:755 ]]
[[ $(stat -c '%u:%g:%a' "$state/loki") == 10001:10001:750 ]]
[[ $(stat -c '%u:%a' "$installation/.env") == 0:600 ]]
[[ -f "$state/guard.armed" && -f "$scratch/etc/systemd/system/aethyrtrap.service" ]]
env_before=$(sudo sha256sum "$installation/.env")
bootstrap
[[ "$(sudo sha256sum "$installation/.env")" == "$env_before" ]]
sudo rm -- "$state/guard.armed"
sudo install -m 0600 /dev/null "$state/shutdown.latch"
restart_before=$(sudo grep -c '^restart aethyrtrap.service$' "$scratch/systemctl.log")
if bootstrap; then
  echo "Bootstrapping an existing latch should refuse to start." >&2
  exit 1
fi
[[ -f "$state/shutdown.latch" && ! -e "$state/guard.armed" ]]
[[ $(sudo grep -c '^restart aethyrtrap.service$' "$scratch/systemctl.log") == "$restart_before" ]]
sudo chmod 0444 "$scratch/etc/aethyrtrap/grafana-password"
if bootstrap; then
  echo "Bootstrap accepted an overly permissive password file." >&2
  exit 1
fi
printf '%s\n' "PASS: bootstrap stages files, preserves config on rerun and rejects latched startup and loose secret permissions"
