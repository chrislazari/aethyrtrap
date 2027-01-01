#!/usr/bin/env bash
# Act as a new operator in a clean copy. All identities and credentials are synthetic.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin" "$scratch/copy"
cp -R infra scripts operator.example.json "$scratch/copy/"
cd "$scratch/copy"
cat >"$scratch/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${TEST_MAIN_SHA:?}"
STUB
cat >"$scratch/bin/git" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${GITHUB_SHA:?}"
STUB
cat >"$scratch/bin/terraform" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${RUNNER_TEMP:?}/terraform-calls"
[[ "$AWS_ACCESS_KEY_ID" == fake && "$AWS_SECRET_ACCESS_KEY" == fake ]]
[[ -z ${AWS_REQUEST_CHECKSUM_CALCULATION:-} && -z ${AWS_RESPONSE_CHECKSUM_VALIDATION:-} ]]
case "${2:-}" in
  init)
    [[ " $* " == *' -backend-config=bucket=aethyrtrap-state-fixture '* ]]
    [[ " $* " == *' -backend-config=key=fixture/terraform.tfstate '* ]]
    [[ "$TF_VAR_installation_id" == fixture && "$TF_VAR_owner_public_keys" == '["ssh-ed25519 '* ]]
    if [[ ${TEST_TERRAFORM:-} == signature ]]; then
      echo 'SignatureDoesNotMatch: fixture-private-signing-response' >&2
      exit 1
    fi
    ;;
  validate) ;;
  state)
    if [[ -e "$RUNNER_TEMP/applied" && "$OPERATION" == destroy ]]; then
      :
    elif [[ -e "$RUNNER_TEMP/applied" || "$OPERATION" == destroy ]]; then
      printf 'digitalocean_%s.pilot\n' droplet firewall tag vpc
      [[ ${TEST_TERRAFORM:-} != foreign-state ]] || echo digitalocean_domain.other
    fi
    ;;
  show) cat "$RUNNER_TEMP/plan.json" ;;
  apply)
    [[ " $* " == *' -lock-timeout=5m '* && "${*: -1}" == *.tfplan ]]
    touch "$RUNNER_TEMP/applied"
    ;;
  plan)
    [[ " $* " == *' -lock-timeout=5m '* && " $* " != *' -lock=false '* ]]
    if [[ "$OPERATION" == destroy ]]; then
      [[ " $* " == *' -destroy '* ]]
    fi
    [[ ${TEST_TERRAFORM:-} != ok ]] || { echo fixture-private-plan-output; exit; }
    echo 'Error acquiring the state lock: fixture-private-lock-response' >&2
    exit 1
    ;;
  *) exit 99 ;;
esac
STUB
cat >"$scratch/bin/aws" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
touch "${RUNNER_TEMP:?}/aws-called"
[[ "$OPERATION" == enable-versioning ]]
[[ "$*" == *"https://ams3.digitaloceanspaces.com"* ]]
case " $* " in
  *" put-bucket-versioning "*) touch "$RUNNER_TEMP/versioning-set" ;;
  *" get-bucket-versioning "*)
    touch "$RUNNER_TEMP/versioning-read"
    case "${TEST_VERSIONING:-denied}" in
      enabled) printf 'Enabled\n' ;;
      suspended) printf 'Suspended\n' ;;
      denied)
        echo 'An error occurred (AccessDenied) when calling the GetBucketVersioning operation: fixture-private-response' >&2
        exit 254
        ;;
    esac
    ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH"
export GITHUB_ACTIONS=true GITHUB_REPOSITORY=example-operator/my-trap GITHUB_EVENT_NAME=workflow_dispatch
export GITHUB_REF=refs/heads/main GITHUB_ACTOR_ID=1234567 GITHUB_ACTOR=example-operator
export GITHUB_TRIGGERING_ACTOR=example-operator GITHUB_RUN_ATTEMPT=1
export GITHUB_SHA=fixture-commit TEST_MAIN_SHA=fixture-commit OPERATION=apply CONFIRMATION='APPLY aethyrtrap-fixture s-1vcpu-2gb'
export RUNNER_TEMP="$scratch" GITHUB_RUN_ID=12345
must_fail() {
  if "$@"; then printf '%s\n' "Unexpected authorization: $*" >&2; exit 1; fi
}
configure() {
  python3 - "$@" <<'PY'
import base64, json, sys
# The standard OpenSSH encoding of a 32-byte Ed25519 public key.
key = b"\0\0\0\x0bssh-ed25519\0\0\0 " + bytes(range(32))
config = {"repository": "example-operator/my-trap", "operator_id": "1234567", "installation_id": "fixture",
          "state_bucket": "aethyrtrap-state-fixture",
          "ssh_public_keys": ["ssh-ed25519 " + base64.b64encode(key).decode() + " fixture"]}
for change in sys.argv[1:]:
    key, value = change.split("=", 1)
    if value == "missing":
        del config[key]
    else:
        config[key] = json.loads(value)
json.dump(config, open("operator.json", "w"))
PY
}

# A new copy cannot deploy until its operator commits a complete trust record.
must_fail bash scripts/pipeline-authorize.sh
cp operator.example.json operator.json
must_fail bash scripts/pipeline-authorize.sh
echo '{' >operator.json
must_fail bash scripts/pipeline-authorize.sh
for change in repository=missing 'repository="OWNER/REPOSITORY"' operator_id=missing operator_id=1234567 'operator_id="example-operator"' \
  'operator_id=""' 'installation_id="Not Valid"' 'installation_id="x; id"' 'state_bucket="another-project-state"' 'ssh_public_keys=[]' \
  'ssh_public_keys=["fixture-only-password"]' 'ssh_public_keys=["ssh-rsa AAAA"]' 'extra="field"'; do
  configure "$change"
  must_fail bash scripts/pipeline-authorize.sh
done
configure
bash scripts/pipeline-authorize.sh
must_fail env GITHUB_ACTIONS=false bash scripts/pipeline-authorize.sh
# A fork or copy of a configured repository inherits the file but not the repository name.
must_fail env GITHUB_REPOSITORY=someone-else/my-trap bash scripts/pipeline-authorize.sh
must_fail env GITHUB_EVENT_NAME=pull_request bash scripts/pipeline-authorize.sh
must_fail env GITHUB_REF=refs/heads/feature bash scripts/pipeline-authorize.sh
must_fail env GITHUB_EVENT_NAME=push bash scripts/pipeline-authorize.sh
must_fail env GITHUB_REF=refs/tags/main bash scripts/pipeline-authorize.sh
must_fail env GITHUB_ACTOR_ID=123 bash scripts/pipeline-authorize.sh
must_fail env GITHUB_TRIGGERING_ACTOR=collaborator bash scripts/pipeline-authorize.sh
must_fail env GITHUB_RUN_ATTEMPT=2 bash scripts/pipeline-authorize.sh
must_fail env TEST_MAIN_SHA=new-head bash scripts/pipeline-authorize.sh
must_fail env CONFIRMATION='APPLY aethyrtrap-other s-1vcpu-2gb' bash scripts/pipeline-authorize.sh
must_fail env OPERATION=destroy bash scripts/pipeline-authorize.sh
env OPERATION=destroy CONFIRMATION='DESTROY aethyrtrap-fixture' bash scripts/pipeline-authorize.sh
env OPERATION=plan CONFIRMATION='' bash scripts/pipeline-authorize.sh
env OPERATION=enable-versioning CONFIRMATION='ENABLE VERSIONING aethyrtrap-fixture' bash scripts/pipeline-authorize.sh

# All credentials below are fake and no command can contact Spaces or DigitalOcean.
export AWS_ACCESS_KEY_ID=fake AWS_SECRET_ACCESS_KEY=fake
export DIGITALOCEAN_TOKEN=fake
must_fail env AWS_ACCESS_KEY_ID= bash scripts/infra-pipeline.sh
must_fail env DIGITALOCEAN_TOKEN= bash scripts/infra-pipeline.sh
must_fail env GITHUB_ACTOR_ID=123 bash scripts/infra-pipeline.sh
[[ ! -e "$scratch/terraform-calls" && ! -e "$scratch/aws-called" ]]

must_fail env TEST_TERRAFORM=signature bash scripts/infra-pipeline.sh >"$scratch/failure" 2>&1
grep -q 'Native Terraform backend reported SignatureDoesNotMatch' "$scratch/failure"
! grep -q 'fixture-private-signing-response' "$scratch/failure"
[[ ! -e "$scratch/aws-called" ]]

# Each lifecycle operation must go straight to Terraform's native backend,
# preserve locking on its fresh plan, and stop if that lock fails.
for operation in plan apply destroy; do
  case "$operation" in
    plan) confirmation='' ;;
    apply) confirmation='APPLY aethyrtrap-fixture s-1vcpu-2gb' ;;
    destroy) confirmation='DESTROY aethyrtrap-fixture' ;;
  esac
  rm -f "$scratch/terraform-calls"
  must_fail env OPERATION="$operation" CONFIRMATION="$confirmation" \
    bash scripts/infra-pipeline.sh >"$scratch/failure" 2>&1
  grep -q 'Terraform reported a state lock error' "$scratch/failure"
  ! grep -q 'fixture-private-lock-response' "$scratch/failure"
  ! grep -q ' apply ' "$scratch/terraform-calls"
  [[ ! -e "$scratch/aws-called" ]]
done

# Successful runs with mocked Terraform. Output must not contain plan or tool details.
fixture_plan() {
  python3 - "$1" "$scratch/plan.json" <<'PY'
import json, runpy, sys
plan = runpy.run_path("scripts/test-plan-validation.py")["make_plan"](sys.argv[1] == "destroy")
plan["fixture"] = "fixture-private-plan-value"
json.dump(plan, open(sys.argv[2], "w"))
PY
}
lifecycle() { env TEST_TERRAFORM=ok OPERATION="$1" CONFIRMATION="$2" bash scripts/infra-pipeline.sh >"$scratch/output" 2>&1; }
quiet_output() { ! grep -Eq 'fixture-private|ssh-ed25519|aethyrtrap-state-fixture|fake' "$scratch/output"; }
rm -f "$scratch/terraform-calls"
fixture_plan apply
lifecycle plan '' && quiet_output
! grep -q ' apply ' "$scratch/terraform-calls"
lifecycle apply 'APPLY aethyrtrap-fixture s-1vcpu-2gb' && quiet_output
[[ -e "$scratch/applied" ]]
rm "$scratch/applied"
# A public port in the plan that the operator did not select must stop the run.
must_fail env TF_VAR_public_sensor_ports='["22"]' TEST_TERRAFORM=ok bash scripts/infra-pipeline.sh
[[ ! -e "$scratch/applied" ]]
fixture_plan destroy
lifecycle destroy 'DESTROY aethyrtrap-fixture' && quiet_output
[[ -e "$scratch/applied" ]]
rm "$scratch/applied"
must_fail env OPERATION=destroy CONFIRMATION='DESTROY aethyrtrap-fixture' TEST_TERRAFORM=foreign-state bash scripts/infra-pipeline.sh
[[ ! -e "$scratch/applied" ]]
rm -f "$scratch/terraform-calls"
bootstrap() {
  env OPERATION=enable-versioning CONFIRMATION='ENABLE VERSIONING aethyrtrap-fixture' \
    TEST_VERSIONING="$1" bash scripts/infra-pipeline.sh
}
must_fail bootstrap denied >"$scratch/failure" 2>&1
grep -q 'Spaces get-bucket-versioning failed (AccessDenied; AWS CLI exit 254)' "$scratch/failure"
! grep -q 'fixture-private-response' "$scratch/failure"
must_fail bootstrap suspended
bootstrap enabled
[[ -e "$scratch/versioning-set" && -e "$scratch/versioning-read" && ! -e "$scratch/terraform-calls" ]]
echo "PASS: new-operator trust record, fork and actor refusal, main, confirmation, bootstrap-only AWS CLI, native Terraform locking and redacted diagnostics"
