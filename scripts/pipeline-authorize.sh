#!/usr/bin/env bash
# Fail closed unless the operator named in the reviewed operator.json started this run.
set -euo pipefail
cd "$(dirname "$0")/.."
repository=$(python3 scripts/operator-config.py repository)
operator_id=$(python3 scripts/operator-config.py operator_id)
installation=aethyrtrap-$(python3 scripts/operator-config.py installation_id)

if [[ ${GITHUB_ACTIONS:-} != true ||
      ${GITHUB_REPOSITORY:-} != "$repository" ||
      ${GITHUB_EVENT_NAME:-} != workflow_dispatch ||
      ${GITHUB_REF:-} != refs/heads/main ||
      ${GITHUB_ACTOR_ID:-} != "$operator_id" ||
      -z ${GITHUB_ACTOR:-} ||
      ${GITHUB_TRIGGERING_ACTOR:-} != "$GITHUB_ACTOR" ||
      ${GITHUB_RUN_ATTEMPT:-} != 1 ]]; then
  echo "Dispatch is restricted to the operator and repository in operator.json, on current main. Re-dispatch instead of re-running." >&2
  exit 1
fi

case "${OPERATION:-}" in
  plan) expected='' ;;
  apply) expected="APPLY $installation s-1vcpu-2gb" ;;
  destroy) expected="DESTROY $installation" ;;
  enable-versioning) expected="ENABLE VERSIONING $installation" ;;
  *) echo "Unsupported operation." >&2; exit 1 ;;
esac
if [[ ${CONFIRMATION:-} != "$expected" ]]; then
  echo "Confirmation does not match the selected operation and installation." >&2
  exit 1
fi

current=$(gh api "repos/$repository/git/ref/heads/main" --jq .object.sha)
if [[ -z "$current" || "$current" != "${GITHUB_SHA:-}" || $(git rev-parse HEAD) != "$current" ]]; then
  echo "Dispatch is stale. Start a new run from current main." >&2
  exit 1
fi
