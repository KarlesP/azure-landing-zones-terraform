# Privilege downgrade — PowerShell mirror of downgrade-privileges.sh.
# Run AFTER the greenfield deploy succeeds. Each action is opt-in; run with
# no switches to see what would be done.
[CmdletBinding()]
param(
    [switch]$NarrowApply,
    [string]$ManagementGroup = "alz",
    [switch]$RetireBootstrap,
    [switch]$DropOwnRoot,
    [string]$Repo = "KarlesP/azure-landing-zones-terraform",
    [string]$ApplyAppName = "gh-alz-apply"
)
$ErrorActionPreference = "Stop"

if (-not ($NarrowApply -or $RetireBootstrap -or $DropOwnRoot)) {
    Write-Host "Nothing selected — pass one or more of:"
    Write-Host "  -NarrowApply [-ManagementGroup <mg>]  apply SP Owner: '/' -> management group (default alz)"
    Write-Host "  -RetireBootstrap                      delete gh-alz-bootstrap app + BOOTSTRAP_* secrets"
    Write-Host "  -DropOwnRoot                          remove your own Owner/UAA at root '/'"
    exit 0
}

az account show -o none
if ($LASTEXITCODE -ne 0) { throw "not logged in — az login" }

if ($NarrowApply) {
    Write-Host "== narrow apply identity to management group '$ManagementGroup' =="
    $applyApp = az ad app list --display-name $ApplyAppName --query "[0].appId" -o tsv
    if (-not $applyApp) { throw "app '$ApplyAppName' not found" }
    $oid = az ad sp show --id $applyApp --query id -o tsv
    $scope = "/providers/Microsoft.Management/managementGroups/$ManagementGroup"
    az account management-group show -n $ManagementGroup -o none 2>$null
    if ($LASTEXITCODE -ne 0) { throw "management group '$ManagementGroup' not found — deploy stage 10 first" }
    # Grant the narrow scope BEFORE removing the wide one — never a gap.
    az role assignment create --role Owner --assignee-object-id $oid `
        --assignee-principal-type ServicePrincipal --scope $scope -o none 2>$null
    Write-Host "✅ Owner granted at $scope"
    az role assignment delete --assignee $oid --role Owner --scope "/" 2>$null
    Write-Host "✅ Owner at root '/' removed (if it existed)"
    Write-Host "⚠️  Root-scope operations now require re-granting temporarily:"
    Write-Host "    az role assignment create --role Owner --assignee $applyApp --scope /"
}

if ($RetireBootstrap) {
    Write-Host "== retire bootstrap identity =="
    $bootApp = az ad app list --display-name gh-alz-bootstrap --query "[0].appId" -o tsv
    if ($bootApp) {
        az ad app delete --id $bootApp
        Write-Host "✅ app gh-alz-bootstrap deleted (client secret, Graph grants and roles die with it)"
    }
    else { Write-Host "ℹ️  gh-alz-bootstrap not found — already retired" }
    foreach ($s in "BOOTSTRAP_CLIENT_ID", "BOOTSTRAP_CLIENT_SECRET", "BOOTSTRAP_TENANT_ID") {
        gh secret delete $s -R $Repo 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Host "✅ repo secret $s deleted" }
    }
}

if ($DropOwnRoot) {
    Write-Host "== drop own root-scope role =="
    $me = az ad signed-in-user show --query id -o tsv 2>$null
    if (-not $me) { throw "requires a signed-in user (not an SP)" }
    foreach ($role in "Owner", "User Access Administrator") {
        az role assignment delete --assignee $me --role $role --scope "/" 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Host "✅ your '$role' at root '/' removed" }
    }
    Write-Host "ℹ️  Also disable the toggle: Entra ID -> Properties -> 'Access management for Azure resources' -> No"
}

Write-Host "`nDone."
