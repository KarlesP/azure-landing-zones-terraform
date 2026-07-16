#!/usr/bin/env bash
# Fail-fast credential + privilege validation. Run after az login, BEFORE any
# terraform or wiring step, so a missing role fails in seconds with a named
# fix instead of minutes into an apply.
#
#   validate-identity.sh --require-role "Owner,User Access Administrator" \
#       [--storage-account <sa> --container <c>]
#
# --require-role: comma list, ANY match at root scope '/' passes.
# --storage-account/--container: also prove the state backend is reachable.
set -uo pipefail

required=""; sa=""; container=""
while [ $# -gt 0 ]; do
  case "$1" in
    --require-role) required="$2"; shift ;;
    --storage-account) sa="$2"; shift ;;
    --container) container="$2"; shift ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
  shift
done

fail=0
ok()  { echo "✅ $1"; }
bad() { echo "❌ $1"; fail=$((fail+1)); }

echo "== identity/privilege validation =="

sub=$(az account show --query id -o tsv 2>/dev/null)
if [ -z "$sub" ]; then
  bad "Not logged in to Azure — az login (or OIDC login step) must precede this check"
  echo "== BLOCKED =="; exit 1
fi
ok "Logged in — subscription $sub"

# Resolve own principal: human first, then SP/MI (user.name holds the client id)
me=$(az ad signed-in-user show --query id -o tsv 2>/dev/null || echo "")
[ -z "$me" ] && me=$(az account show --query user.name -o tsv 2>/dev/null || echo "")
if [ -z "$me" ]; then
  bad "Cannot resolve own identity (no signed-in user, no SP client id)"
else
  ok "Identity resolved: $me"
fi

if [ -n "$required" ] && [ -n "$me" ]; then
  roles=$(MSYS_NO_PATHCONV=1 az role assignment list --assignee "$me" --scope "/" \
    --query "[].roleDefinitionName" -o tsv 2>/dev/null | sort -u)
  matched=""
  IFS=',' read -ra want <<< "$required"
  for r in "${want[@]}"; do
    echo "$roles" | grep -qx "$r" && matched="$r" && break
  done
  if [ -n "$matched" ]; then
    ok "Root scope '/' role present: $matched"
  else
    bad "Missing required role at root '/'. Need one of: $required. Have: ${roles:-none}. Fix: az role assignment create --role '<role>' --assignee $me --scope /"
  fi
fi

if [ -n "$sa" ]; then
  if az storage account show -n "$sa" -o none 2>/dev/null; then
    ok "State storage account '$sa' reachable"
  else
    bad "State storage account '$sa' not found/visible — check TF_SA_NAME and RBAC on the state RG"
  fi
  if [ -n "$container" ]; then
    if [ "$(az storage container exists -n "$container" --account-name "$sa" --auth-mode key --query exists -o tsv 2>/dev/null)" = "true" ]; then
      ok "State container '$container' accessible (key auth)"
    else
      bad "Cannot access container '$container' on '$sa' — identity lacks key/list rights or container missing"
    fi
  fi
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "== validation PASSED =="
else
  echo "== validation FAILED — $fail item(s) above =="
fi
exit "$fail"
