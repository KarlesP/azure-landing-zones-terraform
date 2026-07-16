#!/usr/bin/env bash
# Local ALZ deploy — same stages and order as .github/workflows/alz-deploy.yml,
# driven by az CLI + terraform on a workstation (the human is the approval gate).
#
#   az login                               # identity needs Owner/UAA at root '/'
#   TF_SA_NAME=<unique-sa-name> ./alz-deploy.sh [--include-connectivity] \
#       [--billing-scope <id>] [--auto-approve]
#
# Env (defaults):  STATE_RG=rg-alz-tfstate  CONTAINER_NAME=tfstate
#                  PRIMARY_LOCATION=westeurope  SUB_PREFIX=alz
set -euo pipefail
cd "$(dirname "$0")/../../.."  # repo root

include_connectivity=false; include_workload=false; auto=false
while [ $# -gt 0 ]; do
  case "$1" in
    --include-connectivity) include_connectivity=true ;;
    --include-workload) include_workload=true ;;
    --billing-scope) export BILLING_SCOPE="$2"; shift ;;
    --auto-approve) auto=true ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
  shift
done

STATE_RG="${STATE_RG:-rg-alz-tfstate}"
TF_SA_NAME="${TF_SA_NAME:?set TF_SA_NAME (globally unique storage account name)}"
CONTAINER_NAME="${CONTAINER_NAME:-tfstate}"
PRIMARY_LOCATION="${PRIMARY_LOCATION:-westeurope}"

# 1. Verdict — abort on BLOCKED
bash checks/alz-preflight.sh

# 2. Platform subscriptions — check, create when BILLING_SCOPE set
EMIT_ENV=1 bash checks/alz-subscriptions.sh
# shellcheck disable=SC1091
source alz-subs.env

# azurerm 4.x needs an explicit subscription
export ARM_SUBSCRIPTION_ID="${ARM_SUBSCRIPTION_ID:-$(az account show --query id -o tsv)}"

# 3. State backend — same commands as .github/actions/tf-setup
echo "== state backend =="
az group create -n "$STATE_RG" -l "$PRIMARY_LOCATION" -o none
az storage account show -n "$TF_SA_NAME" -g "$STATE_RG" -o none 2>/dev/null || \
  az storage account create -n "$TF_SA_NAME" -g "$STATE_RG" -l "$PRIMARY_LOCATION" \
    --sku Standard_LRS --min-tls-version TLS1_2 --allow-blob-public-access false -o none
az storage container create -n "$CONTAINER_NAME" --account-name "$TF_SA_NAME" -o none

# 4. Stages: plan -> confirm -> apply
run_stage() { # <dir> <state-key> [extra -var args...]
  local dir="$1" key="$2"; shift 2
  echo; echo "== $dir =="
  terraform -chdir="$dir" init -input=false \
    -backend-config="resource_group_name=$STATE_RG" \
    -backend-config="storage_account_name=$TF_SA_NAME" \
    -backend-config="container_name=$CONTAINER_NAME" \
    -backend-config="key=$key"
  local varfile=()
  [ -f "$dir/env/prod.tfvars" ] && varfile=(-var-file=env/prod.tfvars)
  terraform -chdir="$dir" plan -input=false "${varfile[@]}" "$@" -out=tfplan
  if ! $auto; then
    read -rp "Apply $dir? (yes/no) " answer
    [ "$answer" = "yes" ] || { echo "skipped $dir — stopping (later stages depend on it)"; exit 1; }
  fi
  terraform -chdir="$dir" apply -input=false tfplan
}

# Management first: core's policy defaults reference its Log Analytics workspace
run_stage stages/10_management alz.management.tfstate -var "management_subscription_id=$MGMT_SUB_ID"
run_stage stages/20_core       alz.core.tfstate
if $include_connectivity; then
  run_stage stages/30_connectivity alz.connectivity.tfstate -var "connectivity_subscription_id=$CONN_SUB_ID"
fi
if $include_workload; then
  run_stage workloads/e2e alz.workload-e2e.tfstate
fi

echo
echo "Done. Second pass: feed stage 20's log_analytics_workspace_id output into"
echo "stage 10's policy_default_values and re-run core so logging policies point"
echo "at the workspace."
