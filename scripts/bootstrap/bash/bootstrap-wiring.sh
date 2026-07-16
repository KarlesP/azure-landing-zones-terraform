#!/usr/bin/env bash
# One-time wiring: the two federated identities + their roles + GitHub repo
# secrets/vars/environment. Idempotent — safe to re-run.
#
# Two modes:
#   (default)      creates apps/SPs/fed-creds/roles — needs UAA/Owner at root
#                  '/' and rights to create Entra applications.
#   --verify-only  creates NOTHING in Azure. For customers who pre-create the
#                  identities by hand (see scripts/bootstrap/README.md): finds
#                  the apps by display name, VERIFIES fed creds + roles exist,
#                  and only writes the GitHub secrets/vars/environment. Every
#                  missing piece is reported with the exact portal/CLI fix.
#
#   REPO=<owner/name> ./bootstrap-wiring.sh [--verify-only]
set -euo pipefail

REPO="${REPO:-KarlesP/azure-landing-zones-terraform}"
STATE_RG="${STATE_RG:-rg-alz-tfstate}" # must match the deploy default
TF_SA_NAME="${TF_SA_NAME:-stalztfstateCHANGEME}"
CONTAINER_NAME="${CONTAINER_NAME:-tfstate}"
PRIMARY_LOCATION="${PRIMARY_LOCATION:-westeurope}"
PLAN_APP_NAME="${PLAN_APP_NAME:-gh-alz-plan}"
APPLY_APP_NAME="${APPLY_APP_NAME:-gh-alz-apply}"

verify_only=false
while [ $# -gt 0 ]; do
  case "$1" in
    --verify-only) verify_only=true ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
  shift
done

tenant=$(az account show --query tenantId -o tsv)
sub=$(az account show --query id -o tsv)
issuer="https://token.actions.githubusercontent.com"
aud='["api://AzureADTokenExchange"]'
missing=0

# ---- validate every credential BEFORE creating anything -------------------
# (a bad gh token once left Azure identities created but the repo unwired)
echo "== validation =="
if $verify_only; then
  # Read-only Azure access is enough here — no root role required of YOU.
  az account show -o none || { echo "❌ not logged in — az login"; exit 1; }
else
  bash "$(dirname "$0")/../../../checks/validate-identity.sh" --require-role "Owner,User Access Administrator"
fi
az ad app list --display-name probe -o none \
  || { echo "❌ cannot read Entra applications (Graph)"; exit 1; }
echo "✅ Graph application read access"
gh api "repos/$REPO" --jq .full_name >/dev/null \
  || { echo "❌ gh cannot reach $REPO — run: gh auth login (or fix GH_TOKEN)"; exit 1; }
gh api "repos/$REPO/actions/secrets/public-key" --jq .key_id >/dev/null \
  || { echo "❌ token cannot write repo secrets — needs Secrets/Variables/Environments/Administration RW on $REPO"; exit 1; }
echo "✅ GitHub token can write repo settings"
# ---------------------------------------------------------------------------

ensure_app() { # <display-name> -> appId (or verify it exists)
  local name="$1" id i
  id=$(az ad app list --display-name "$name" --query "[0].appId" -o tsv)
  if $verify_only; then
    if [ -z "$id" ]; then
      echo "❌ app '$name' not found — create an App registration with this exact name (portal: Entra ID -> App registrations -> New)" >&2
      missing=$((missing+1)); echo ""; return 0
    fi
    az ad sp show --id "$id" -o none 2>/dev/null \
      || { echo "❌ no service principal for '$name' — portal: the app's Overview -> 'Create service principal', or: az ad sp create --id $id" >&2; missing=$((missing+1)); }
    echo "$id"; return 0
  fi
  [ -n "$id" ] || id=$(az ad app create --display-name "$name" --query appId -o tsv)
  for i in 1 2 3 4 5; do # Graph replication race between app create and sp create
    az ad sp create --id "$id" -o none 2>/dev/null || az ad sp show --id "$id" -o none 2>/dev/null && break
    sleep 10
  done
  az ad sp show --id "$id" -o none # hard fail if the SP still does not exist
  echo "$id"
}

ensure_fed() { # <appId> <cred-name> <subject>
  local i
  [ -z "$1" ] && return 0 # app missing in verify mode; already reported
  az ad app federated-credential show --id "$1" --federated-credential-id "$2" -o none 2>/dev/null && return 0
  if $verify_only; then
    echo "❌ federated credential '$2' missing on app $1 — portal: App registration -> Certificates & secrets -> Federated credentials -> GitHub Actions, subject: $3" >&2
    missing=$((missing+1)); return 0
  fi
  for i in 1 2 3; do # transient Graph 400s when creating creds in quick succession
    az ad app federated-credential create --id "$1" --parameters \
      "{\"name\":\"$2\",\"issuer\":\"$issuer\",\"subject\":\"$3\",\"audiences\":$aud}" -o none 2>/dev/null && return 0
    sleep 10
    az ad app federated-credential show --id "$1" --federated-credential-id "$2" -o none 2>/dev/null && return 0
  done
  echo "failed to create federated credential '$2' on app $1" >&2
  return 1
}

ensure_role() { # <appId> <role> <scope>
  local oid
  [ -z "$1" ] && return 0
  oid=$(az ad sp show --id "$1" --query id -o tsv 2>/dev/null) || return 0
  if $verify_only; then
    if ! MSYS_NO_PATHCONV=1 az role assignment list --assignee "$oid" --scope "$3" \
        --query "[?roleDefinitionName=='$2']" -o tsv 2>/dev/null | grep -q .; then
      echo "❌ role '$2' missing at '$3' for app $1 — portal: scope -> Access control (IAM) -> Add role assignment, or: az role assignment create --role '$2' --assignee $1 --scope '$3'" >&2
      missing=$((missing+1))
    fi
    return 0
  fi
  MSYS_NO_PATHCONV=1 az role assignment create --role "$2" \
    --assignee-object-id "$oid" --assignee-principal-type ServicePrincipal \
    --scope "$3" -o none 2>/dev/null || true # exists already
}

echo "== identities =="
plan_app=$(ensure_app "$PLAN_APP_NAME")
apply_app=$(ensure_app "$APPLY_APP_NAME")
echo "plan:  ${plan_app:-MISSING}"
echo "apply: ${apply_app:-MISSING}"

echo "== federated credentials =="
ensure_fed "$plan_app"  gh-main    "repo:$REPO:ref:refs/heads/main"
ensure_fed "$plan_app"  gh-pr      "repo:$REPO:pull_request"
ensure_fed "$apply_app" gh-env-alz "repo:$REPO:environment:alz"

echo "== roles =="
ensure_role "$plan_app"  Reader      "/"
ensure_role "$plan_app"  Contributor "/subscriptions/$sub/resourceGroups/$STATE_RG"
ensure_role "$apply_app" Owner       "/"   # tenant root — required for ALZ; narrow later with downgrade-privileges.sh

if $verify_only && [ "$missing" -gt 0 ]; then
  echo
  echo "== BLOCKED — $missing item(s) missing above. Create them (portal steps printed per item), then re-run. Nothing was written to GitHub. =="
  exit "$missing"
fi

echo "== github wiring ($REPO) =="
gh secret set AZURE_PLAN_CLIENT_ID  -R "$REPO" -b "$plan_app"
gh secret set AZURE_APPLY_CLIENT_ID -R "$REPO" -b "$apply_app"
gh secret set AZURE_TENANT_ID       -R "$REPO" -b "$tenant"
gh secret set AZURE_SUBSCRIPTION_ID -R "$REPO" -b "$sub"
gh variable set DEPLOYMENTS_ENABLED -R "$REPO" -b true
gh variable set STATE_RG            -R "$REPO" -b "$STATE_RG"
gh variable set TF_SA_NAME          -R "$REPO" -b "$TF_SA_NAME"
gh variable set CONTAINER_NAME      -R "$REPO" -b "$CONTAINER_NAME"
gh variable set PRIMARY_LOCATION    -R "$REPO" -b "$PRIMARY_LOCATION"
# Environment (no required reviewers here — add them in Settings -> Environments for production)
gh api -X PUT "repos/$REPO/environments/alz" -H "Accept: application/vnd.github+json" --silent

echo
echo "Done. Plan identity: Reader at '/' + Contributor on $STATE_RG."
echo "Apply identity: Owner at '/' — narrow or remove when the greenfield deploy is done:"
echo "  scripts/bootstrap/bash/downgrade-privileges.sh --narrow-apply"
