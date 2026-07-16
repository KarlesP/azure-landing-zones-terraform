#!/usr/bin/env bash
# Platform subscription check — and creation when missing.
#
# Looks for the 4 recommended ALZ subscriptions by display name
# (${SUB_PREFIX:-alz}-management/-connectivity/-identity/-security).
# Missing + BILLING_SCOPE set  -> creates them via `az account alias create`.
# Missing + no BILLING_SCOPE   -> warns; deployment falls back to the current
#                                 subscription (single-sub evaluation mode).
#
# Emits alz-subs.env (MGMT_SUB_ID / CONN_SUB_ID) for the deploy drivers.
# BILLING_SCOPE = EA enrollment-account or MCA invoice-section resource ID —
# discover yours with: az billing account list
set -uo pipefail

prefix="${SUB_PREFIX:-alz}"
billing="${BILLING_SCOPE:-}"
missing=0
mgmt_id=""; conn_id=""

echo "== ALZ platform subscriptions =="
if [ -n "$billing" ]; then
  az extension show -n account >/dev/null 2>&1 || az extension add -n account >/dev/null
fi

for role in management connectivity identity security; do
  name="$prefix-$role"
  id=$(az account list --all --query "[?name=='$name'].id | [0]" -o tsv 2>/dev/null)
  if [ -n "$id" ]; then
    echo "✅ $name ($id)"
  elif [ -n "$billing" ]; then
    echo "⏳ creating $name ..."
    id=$(MSYS_NO_PATHCONV=1 az account alias create --name "$name" --display-name "$name" \
      --workload Production --billing-scope "$billing" \
      --query "properties.subscriptionId" -o tsv)
    echo "✅ $name created ($id)"
  else
    echo "❌ $name missing — set BILLING_SCOPE to create it here, or create it in the portal"
    missing=$((missing+1))
  fi
  case "$role" in
    management)   mgmt_id="$id" ;;
    connectivity) conn_id="$id" ;;
  esac
done

current=$(az account show --query id -o tsv)
# Resolved-IDs file only matters to the local deploy driver, which sets EMIT_ENV;
# CI reads the report from stdout and would just discard the file.
if [ -n "${EMIT_ENV:-}" ]; then
  {
    echo "MGMT_SUB_ID=${mgmt_id:-$current}"
    echo "CONN_SUB_ID=${conn_id:-$current}"
  } > alz-subs.env
fi

if [ "$missing" -gt 0 ]; then
  echo "ℹ️  $missing platform subscription(s) missing — stages fall back to the current subscription ($current); fine for evaluation, not for production"
fi
exit 0
