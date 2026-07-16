#!/usr/bin/env bash
# Local ALZ teardown — same flow as
# alz-destroy.yml: workload first, then stages in reverse (30 -> 20 -> 10).
# The human is the approval gate; each step prompts unless --auto-approve.
#
#   az login    # identity needs Owner/UAA at root '/'
#   TF_SA_NAME=<sa-name> ./alz-destroy.sh [--include-connectivity] \
#       [--include-workload] [--auto-approve]
set -euo pipefail
cd "$(dirname "$0")/../../.."  # repo root

include_connectivity=false; include_workload=false; auto=false
while [ $# -gt 0 ]; do
  case "$1" in
    --include-connectivity) include_connectivity=true ;;
    --include-workload) include_workload=true ;;
    --auto-approve) auto=true ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
  shift
done

STATE_RG="${STATE_RG:-rg-alz-tfstate}" # must match the deploy default
TF_SA_NAME="${TF_SA_NAME:?set TF_SA_NAME (state storage account name)}"
CONTAINER_NAME="${CONTAINER_NAME:-tfstate}"

export ARM_SUBSCRIPTION_ID="${ARM_SUBSCRIPTION_ID:-$(az account show --query id -o tsv)}"

# Destroys need root-scope write — validate before touching any stage
# (REQUIRED_ROOT_ROLES overrides for reduced-privilege scenarios)
bash checks/validate-identity.sh --require-role "${REQUIRED_ROOT_ROLES:-Owner,User Access Administrator}" \
  --storage-account "$TF_SA_NAME" --container "$CONTAINER_NAME"

destroy_stage() { # <dir> <state-key> [extra -var args...]
  local dir="$1" key="$2"; shift 2
  echo; echo "== destroy $dir =="
  terraform -chdir="$dir" init -input=false \
    -backend-config="resource_group_name=$STATE_RG" \
    -backend-config="storage_account_name=$TF_SA_NAME" \
    -backend-config="container_name=$CONTAINER_NAME" \
    -backend-config="key=$key"
  local varfile=()
  [ -f "$dir/env/prod.tfvars" ] && varfile=(-var-file=env/prod.tfvars)
  if ! $auto; then
    read -rp "Destroy $dir? (yes/no) " answer
    [ "$answer" = "yes" ] || { echo "skipped $dir"; return 0; }
  fi
  terraform -chdir="$dir" destroy -input=false -auto-approve "${varfile[@]}" "$@"
}

if $include_workload; then
  destroy_stage workloads/e2e alz.workload-e2e.tfstate
fi
if $include_connectivity; then
  destroy_stage stages/30_connectivity alz.connectivity.tfstate
fi
destroy_stage stages/20_core       alz.core.tfstate
destroy_stage stages/10_management alz.management.tfstate

echo
echo "Teardown complete."
