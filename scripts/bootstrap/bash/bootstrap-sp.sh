#!/usr/bin/env bash
# Creates the BOOTSTRAP service principal + repo secrets consumed by the
# 'Bootstrap tenant wiring' workflow (.github/workflows/bootstrap.yml).
#
# Run as a HUMAN with: Global Administrator (the admin-consent step) and
# root-scope access ('/'; Entra ID -> Properties -> elevate access first).
# Point at a customer tenant with: az login --tenant <id>
#
#   REPO=<owner/name> ./bootstrap-sp.sh        # default KarlesP/azure-landing-zones-terraform
#
# After the bootstrap workflow succeeds, retire the standing secret:
#   gh secret delete BOOTSTRAP_CLIENT_SECRET -R <repo>
#   az ad app credential delete --id <appId> --key-id <keyId>
set -euo pipefail

REPO="${REPO:-KarlesP/azure-landing-zones-terraform}"
GRAPH_API="00000003-0000-0000-c000-000000000000"          # Microsoft Graph (same in every tenant)
APP_RW_ALL="1bfefb4e-e0b5-418b-a88f-73c46d2cc8e9"         # Application.ReadWrite.All app role

echo "== 0. validation =="
az account show -o none 2>/dev/null || { echo "❌ not logged in — az login --tenant <id>"; exit 1; }
az ad signed-in-user show -o none 2>/dev/null \
  || { echo "❌ not a signed-in user — run this as a human Global Administrator, not an SP"; exit 1; }
gh api "repos/$REPO" --jq .full_name >/dev/null \
  || { echo "❌ gh cannot reach $REPO — run: gh auth login"; exit 1; }
gh api "repos/$REPO/actions/secrets/public-key" --jq .key_id >/dev/null \
  || { echo "❌ your gh login cannot write secrets on $REPO"; exit 1; }
echo "✅ az (user) + gh (secret write) validated — note: step 2's admin-consent still requires Global Administrator"

echo "== 1. app + SP + client secret =="
appId=$(az ad app list --display-name gh-alz-bootstrap --query "[0].appId" -o tsv)
[ -n "$appId" ] || appId=$(az ad app create --display-name gh-alz-bootstrap --query appId -o tsv)
az ad sp show --id "$appId" -o none 2>/dev/null || az ad sp create --id "$appId" -o none
secret=$(az ad app credential reset --id "$appId" --years 1 --query password -o tsv)
tenant=$(az account show --query tenantId -o tsv)
echo "appId: $appId"

echo "== 2. Graph Application.ReadWrite.All + admin consent =="
az ad app permission add --id "$appId" --api "$GRAPH_API" \
  --api-permissions "$APP_RW_ALL=Role" 2>/dev/null || true # already added
sleep 20 # Graph propagation before consent
az ad app permission admin-consent --id "$appId"

echo "== 3. User Access Administrator at root '/' =="
oid=$(az ad sp show --id "$appId" --query id -o tsv)
MSYS_NO_PATHCONV=1 az role assignment create --role "User Access Administrator" \
  --assignee-object-id "$oid" --assignee-principal-type ServicePrincipal \
  --scope / -o none 2>/dev/null || true # exists already

echo "== 4. repo secrets ($REPO) =="
gh secret set BOOTSTRAP_CLIENT_ID     -R "$REPO" -b "$appId"
gh secret set BOOTSTRAP_CLIENT_SECRET -R "$REPO" -b "$secret"
gh secret set BOOTSTRAP_TENANT_ID     -R "$REPO" -b "$tenant"

echo
echo "Remaining manual step — GH_ADMIN_TOKEN cannot be minted by az/gh:"
echo "  1. https://github.com/settings/personal-access-tokens -> fine-grained PAT,"
echo "     this repo only: Secrets RW, Variables RW, Environments RW, Administration RW"
echo "  2. gh secret set GH_ADMIN_TOKEN -R $REPO"
echo "Then dispatch 'Bootstrap tenant wiring' with confirm=bootstrap."
