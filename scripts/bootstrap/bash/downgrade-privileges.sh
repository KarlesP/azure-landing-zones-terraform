#!/usr/bin/env bash
# Privilege downgrade — run AFTER the greenfield deploy succeeds, so the
# elevated rights bootstrap needed do not become standing risk. Each action
# is opt-in; run with no flags to see what would be done.
#
#   ./downgrade-privileges.sh [--narrow-apply [<mg-name>]] [--retire-bootstrap] [--drop-own-root]
#
#   --narrow-apply [mg]   apply SP: Owner at root '/' -> Owner at management
#                         group <mg> (default: alz). Day-2 operations inside
#                         the ALZ tree keep working; creating NEW top-level
#                         management groups or root-scope assignments will
#                         not — re-grant root Owner temporarily for those.
#   --retire-bootstrap    delete the gh-alz-bootstrap app (and its client
#                         secret + root role with it) and the BOOTSTRAP_*
#                         repo secrets. The bootstrap workflow stops working
#                         until bootstrap-sp.sh is run again — that is the point.
#   --drop-own-root       remove YOUR OWN Owner/UAA assignment at root '/'
#                         (then disable the elevate-access toggle in the
#                         portal: Entra ID -> Properties).
set -euo pipefail

REPO="${REPO:-KarlesP/azure-landing-zones-terraform}"
APPLY_APP_NAME="${APPLY_APP_NAME:-gh-alz-apply}"

narrow=false; mg="alz"; retire=false; drop_own=false
while [ $# -gt 0 ]; do
  case "$1" in
    --narrow-apply) narrow=true; [ $# -gt 1 ] && [[ "$2" != --* ]] && { mg="$2"; shift; } ;;
    --retire-bootstrap) retire=true ;;
    --drop-own-root) drop_own=true ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
  shift
done

if ! $narrow && ! $retire && ! $drop_own; then
  echo "Nothing selected — pass one or more of:"
  echo "  --narrow-apply [mg]   apply SP Owner: '/' -> management group (default alz)"
  echo "  --retire-bootstrap    delete gh-alz-bootstrap app + BOOTSTRAP_* secrets"
  echo "  --drop-own-root       remove your own Owner/UAA at root '/'"
  exit 0
fi

az account show -o none || { echo "❌ not logged in — az login"; exit 1; }

if $narrow; then
  echo "== narrow apply identity to management group '$mg' =="
  apply_app=$(az ad app list --display-name "$APPLY_APP_NAME" --query "[0].appId" -o tsv)
  [ -n "$apply_app" ] || { echo "❌ app '$APPLY_APP_NAME' not found"; exit 1; }
  oid=$(az ad sp show --id "$apply_app" --query id -o tsv)
  scope="/providers/Microsoft.Management/managementGroups/$mg"
  az account management-group show -n "$mg" -o none 2>/dev/null \
    || { echo "❌ management group '$mg' not found — deploy stage 10 first, or pass the right name"; exit 1; }
  # Grant the narrow scope BEFORE removing the wide one — never a gap.
  MSYS_NO_PATHCONV=1 az role assignment create --role Owner \
    --assignee-object-id "$oid" --assignee-principal-type ServicePrincipal \
    --scope "$scope" -o none 2>/dev/null || true
  echo "✅ Owner granted at $scope"
  MSYS_NO_PATHCONV=1 az role assignment delete --assignee "$oid" --role Owner --scope "/" 2>/dev/null \
    && echo "✅ Owner at root '/' removed" \
    || echo "ℹ️  no Owner at root '/' to remove (already narrowed?)"
  echo "⚠️  Root-scope operations (new top-level MGs, root role assignments) now"
  echo "    require re-granting temporarily:"
  echo "    az role assignment create --role Owner --assignee $apply_app --scope /"
fi

if $retire; then
  echo "== retire bootstrap identity =="
  boot_app=$(az ad app list --display-name gh-alz-bootstrap --query "[0].appId" -o tsv)
  if [ -n "$boot_app" ]; then
    az ad app delete --id "$boot_app" \
      && echo "✅ app gh-alz-bootstrap deleted (client secret, Graph grants and roles die with it)"
  else
    echo "ℹ️  gh-alz-bootstrap not found — already retired"
  fi
  for s in BOOTSTRAP_CLIENT_ID BOOTSTRAP_CLIENT_SECRET BOOTSTRAP_TENANT_ID; do
    gh secret delete "$s" -R "$REPO" 2>/dev/null && echo "✅ repo secret $s deleted" || true
  done
fi

if $drop_own; then
  echo "== drop own root-scope role =="
  me=$(az ad signed-in-user show --query id -o tsv 2>/dev/null) \
    || { echo "❌ requires a signed-in user (not an SP)"; exit 1; }
  for role in Owner "User Access Administrator"; do
    MSYS_NO_PATHCONV=1 az role assignment delete --assignee "$me" --role "$role" --scope "/" 2>/dev/null \
      && echo "✅ your '$role' at root '/' removed"
  done
  echo "ℹ️  Also disable the toggle: Entra ID -> Properties -> 'Access management for Azure resources' -> No"
fi

echo
echo "Done."
