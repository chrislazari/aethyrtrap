#!/usr/bin/env bash
# Size-capped store for files that attackers deliver. Never execute its contents.
set -euo pipefail
umask 077
state=${STACK_STATE_DIR:?}
image="$state/quarantine.img"
store="$state/quarantine"
usage() {
  local blocks inodes
  blocks=$(df -P "$store" | awk 'END { gsub(/%/, "", $5); print $5 }')
  inodes=$(df -Pi "$store" | awk 'END { gsub(/%/, "", $5); print $5 }')
  echo $(( blocks > inodes ? blocks : inodes ))
}
files() { find "$store" -xdev -mindepth 1 -maxdepth 1 -type f "$@"; }

case "${1:-}" in
  prepare)
    install -d -m 0700 "$store"
    if ! mountpoint -q "$store"; then
      if [[ ! -e "$image" ]]; then
        pending=$(mktemp "$state/.quarantine.XXXXXX")
        trap 'rm -f -- "$pending"' EXIT
        fallocate -l 256M "$pending"
        mkfs.ext4 -q -F -m 0 "$pending"
        mv -T "$pending" "$image"
      fi
      mount -o loop,nodev,noexec,nosuid,noatime "$image" "$store"
    fi
    options=",$(findmnt -no OPTIONS "$store"),"
    [[ "$options" == *,nodev,* && "$options" == *,noexec,* && "$options" == *,nosuid,* ]]
    chown 999:999 "$store"
    chmod 0700 "$store"
    ;;
  expire)
    mountpoint -q "$store"
    files -mmin +10080 -delete
    # A flood removes the oldest files first, so file writes keep working.
    if (( $(usage) >= 80 )); then
      while (( $(usage) >= 60 )) && [[ -n $(files -print -quit) ]]; do
        files -printf '%T@ %p\0' | sort -zn | sed -zn 1,50p | cut -zd ' ' -f 2- | xargs -0r rm -f --
      done
      logger -t aethyrtrap "Quarantine was nearly full. Removed the oldest files early."
    fi
    printf '{"quarantine_files":%d,"quarantine_used_pct":%d}\n' "$(files -printf . | wc -c)" "$(usage)"
    ;;
  *) echo "Use prepare or expire." >&2; exit 2 ;;
esac
