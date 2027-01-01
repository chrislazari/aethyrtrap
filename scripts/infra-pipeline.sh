#!/usr/bin/env bash
# Runs only in the authorised Actions job. Never emits the plan, state or raw tool logs.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
bash scripts/pipeline-authorize.sh
bucket=$(python3 scripts/operator-config.py state_bucket)
TF_VAR_installation_id=$(python3 scripts/operator-config.py installation_id)
TF_VAR_owner_public_keys=$(python3 scripts/operator-config.py ssh_public_keys)
export TF_VAR_installation_id TF_VAR_owner_public_keys
: "${AWS_ACCESS_KEY_ID:?Missing Spaces access key}" "${AWS_SECRET_ACCESS_KEY:?Missing Spaces secret key}"

scratch=$(mktemp -d "${RUNNER_TEMP:?}/honeypot-infra.XXXXXX")
export TF_DATA_DIR="$scratch/tfdata"
export TF_IN_AUTOMATION=true TF_INPUT=false TF_WORKSPACE=default AWS_EC2_METADATA_DISABLED=true
unset TF_LOG TF_LOG_PATH TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_apply
trap 'rm -rf -- "$scratch"' EXIT
fail() { echo "$1" >&2; exit 1; }
quiet() {
  local error=$1
  shift
  if ! "$@" >"$scratch/tool-output" 2>&1; then
    # Keep Terraform's state, plan and provider diagnostics private.
    if grep -Fq 'SignatureDoesNotMatch' "$scratch/tool-output"; then
      error+=" Native Terraform backend reported SignatureDoesNotMatch."
    elif grep -Eiq 'error acquiring the state lock|error releasing the state lock' "$scratch/tool-output"; then
      error+=" Terraform reported a state lock error. Check for an active run before attempting recovery."
    fi
    fail "$error"
  fi
}

spaces() {
  aws --no-cli-pager --region us-east-1 --endpoint-url https://ams3.digitaloceanspaces.com s3api "$@"
}
# Never echo CLI stderr. Return only fixed categories derived from known AWS diagnostics.
spaces_error_code() {
  local error_file=$1
  local code
  for code in AccessDenied Forbidden 403 InvalidAccessKeyId SignatureDoesNotMatch \
    AuthorizationHeaderMalformed ExpiredToken InvalidToken NoSuchBucket 404 \
    PermanentRedirect IllegalLocationConstraintException PreconditionFailed 412 \
    NotImplemented InvalidRequest SlowDown ServiceUnavailable; do
    if grep -Fq "($code) when calling" "$error_file"; then
      printf '%s\n' "$code"
      return
    fi
  done
  if grep -qiE 'could not connect to the endpoint|connection (closed|reset|refused)|timed out|timeout on endpoint' "$error_file"; then
    echo EndpointConnectionError
  elif grep -qiE 'SSL validation failed|certificate verify failed' "$error_file"; then
    echo TLSValidationError
  elif grep -qiE 'unknown options|command not found|invalid choice' "$error_file"; then
    echo CliUnavailableOrUnsupportedOption
  elif grep -qi 'Unable to locate credentials' "$error_file"; then
    echo CredentialsUnavailable
  else
    echo UnclassifiedError
  fi
}
spaces_checked() {
  local operation=$1
  shift
  local status
  if spaces "$operation" "$@" >"$scratch/tool-output" 2>"$scratch/spaces-error"; then
    return
  else
    status=$?
  fi
  fail "Spaces $operation failed ($(spaces_error_code "$scratch/spaces-error"); AWS CLI exit $status)."
}

if [[ "$OPERATION" == enable-versioning ]]; then
  export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
  spaces_checked put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
  spaces_checked get-bucket-versioning --bucket "$bucket" --query Status --output text
  grep -qx Enabled "$scratch/tool-output" || fail "Versioning is not enabled."
  echo "State bucket versioning is enabled. Revoke the temporary bootstrap key."
  exit
fi

: "${DIGITALOCEAN_TOKEN:?Missing DigitalOcean lifecycle credential}"
# Use only the native S3 backend for lifecycle state, signing and locking.
# Versioning is a bucket bootstrap prerequisite, independent of lifecycle jobs.
tf() { terraform -chdir=infra "$@"; }
quiet "Terraform could not initialise the Spaces backend or pinned provider." \
  tf init -reconfigure -input=false -lockfile=readonly "-backend-config=bucket=$bucket" \
  "-backend-config=key=$TF_VAR_installation_id/terraform.tfstate"
quiet "Terraform configuration validation failed." tf validate -no-color

plan_args=(-input=false -lock-timeout=5m "-out=$scratch/pilot.tfplan")
if [[ "$OPERATION" == destroy ]]; then
  quiet "Could not read the tracked destroy inventory." tf state list
  [[ -s "$scratch/tool-output" ]] || fail "No pilot resources are tracked for destruction."
  awk '!/^digitalocean_(droplet|firewall|tag|vpc)[.]pilot$/ { exit 1 }' "$scratch/tool-output" ||
    fail "Destroy refused. The existing remote state tracks resources outside the pilot."
  plan_args+=(-destroy)
fi
quiet "Terraform could not generate a fresh plan. Check state lock and provider permissions." tf plan "${plan_args[@]}"
tf show -json "$scratch/pilot.tfplan" >"$scratch/pilot.json" 2>"$scratch/show-error" ||
  fail "Could not read the generated plan."
python3 scripts/validate-plan.py "$OPERATION" "$scratch/pilot.json"
if [[ "$OPERATION" == plan ]]; then
  echo "Preview complete. No infrastructure was changed."
  exit
fi

# Refuse execution if a newer main revision arrived while planning.
bash scripts/pipeline-authorize.sh
quiet "Terraform did not complete successfully. Check the protected account inventory and lock before re-dispatching." \
  tf apply -input=false -lock-timeout=5m "$scratch/pilot.tfplan"
quiet "Could not verify the resulting state inventory." tf state list
if [[ "$OPERATION" == destroy ]]; then
  [[ ! -s "$scratch/tool-output" ]] || fail "Destroy completed with resources still tracked."
else
  printf '%s\n' digitalocean_droplet.pilot digitalocean_firewall.pilot digitalocean_tag.pilot digitalocean_vpc.pilot >"$scratch/expected"
  sort "$scratch/tool-output" >"$scratch/actual"
  cmp -s "$scratch/expected" "$scratch/actual" || fail "The resulting inventory differs from the approved pilot."
fi
echo "Validated ${OPERATION} completed. Inspect the resource inventory in the DigitalOcean Control Panel."
