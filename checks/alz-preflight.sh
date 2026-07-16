#!/usr/bin/env bash
# Greenfield ALZ readiness check — can this identity bootstrap Azure landing
# zones per https://azure.github.io/Azure-Landing-Zones/bootstrap/ ?
#
# Verdict at the end: POSSIBLE or BLOCKED, with the exact fix per ❌.
set -uo pipefail

pass=0; fail=0; warn=0
ok()   { echo "✅ $1"; pass=$((pass+1)); }
bad()  { echo "❌ $1"; fail=$((fail+1)); }
info() { echo "ℹ️  $1"; warn=$((warn+1)); }

echo "== ALZ greenfield readiness =="

command -v az >/dev/null 2>&1 || command -v az.cmd >/dev/null 2>&1 \
  && ok "Azure CLI installed" || bad "Azure CLI missing — https://aka.ms/azure-cli"
command -v terraform >/dev/null 2>&1 \
  && ok "Terraform installed ($(terraform version | head -1))" \
  || bad "Terraform missing — https://developer.hashicorp.com/terraform/install"

account=$(az account show -o json 2>/dev/null)
if [ -z "$account" ]; then
  bad "Not logged in — run: az login"
  echo; echo "== BLOCKED: fix the items above and re-run =="; exit 1
fi
me=$(az ad signed-in-user show --query id -o tsv 2>/dev/null || echo "")
# Service principal / managed identity (CI): user.name holds the client id
[ -z "$me" ] && me=$(az account show --query user.name -o tsv 2>/dev/null || echo "")
tenant=$(az account show --query tenantId -o tsv)
ok "Logged in — tenant $tenant"

# Tenant root management group visibility
if az account management-group list --no-register -o none 2>/dev/null; then
  ok "Can read management groups"
else
  bad "Cannot list management groups — you need Management Group Reader or elevated access"
fi

# Required role(s) at tenant root scope "/" — any match passes.
# REQUIRED_ROOT_ROLES (comma list) overrides for reduced-privilege scenarios,
# e.g. REQUIRED_ROOT_ROLES=Contributor for customers who refuse Owner.
required="${REQUIRED_ROOT_ROLES:-Owner,User Access Administrator}"
pattern=$(echo "$required" | sed 's/ *, */|/g')
roles=$(MSYS_NO_PATHCONV=1 az role assignment list --assignee "${me:-self}" --scope "/" --query "[].roleDefinitionName" -o tsv 2>/dev/null | sort -u)
if echo "$roles" | grep -qxE "$pattern"; then
  ok "Root scope '/' role present: $(echo $roles | tr '\n' ' ')"
else
  bad "None of [$required] at root '/'. Fix: Entra ID -> Properties -> enable 'Access management for Azure resources' (elevate access), then: az role assignment create --role '<role>' --assignee $me --scope /"
fi

# Subscriptions for the platform (management / connectivity / identity / security)
sub_count=$(az account list --query "length(@)" -o tsv 2>/dev/null || echo 0)
if [ "$sub_count" -ge 4 ]; then
  ok "$sub_count subscriptions visible (>= 4 recommended for management/connectivity/identity/security)"
elif [ "$sub_count" -ge 1 ]; then
  info "$sub_count subscription(s) visible — ALZ recommends 4 dedicated ones (management, connectivity, identity, security); a single-subscription greenfield works for evaluation"
  pass=$((pass+1))
else
  bad "No subscriptions visible"
fi

# Resource provider needed for management group operations
rp=$(az provider show -n Microsoft.Management --query registrationState -o tsv 2>/dev/null || echo "Unknown")
if [ "$rp" = "Registered" ]; then
  ok "Microsoft.Management resource provider registered"
else
  info "Microsoft.Management RP is '$rp' on the current subscription — register with: az provider register -n Microsoft.Management"
fi

# Existing management groups = brownfield signal
mg_count=$(az account management-group list --no-register --query "length(@)" -o tsv 2>/dev/null || echo "?")
if [ "$mg_count" != "?" ] && [ "$mg_count" -gt 1 ]; then
  info "$mg_count management groups already exist — this tenant is not fully greenfield; review stage tfvars so ALZ management groups do not collide"
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "== VERDICT: greenfield ALZ bootstrap POSSIBLE ($pass checks passed, $warn notices) =="
else
  echo "== VERDICT: BLOCKED — $fail item(s) to fix above =="
fi
exit "$fail"
