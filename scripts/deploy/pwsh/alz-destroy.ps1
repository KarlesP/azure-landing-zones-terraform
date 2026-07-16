# Local ALZ teardown — PowerShell mirror of alz-destroy.sh. Same flow as
# alz-destroy.yml: workload first, then
# stages in reverse (30 -> 20 -> 10). The human is the approval gate.
#
#   az login    # identity needs Owner/UAA at root '/'
#   ./alz-destroy.ps1 -TfSaName <sa-name> [-IncludeConnectivity] `
#       [-IncludeWorkload] [-AutoApprove]
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TfSaName,
    [string]$StateRg = "rg-alz-tfstate", # must match the deploy default
    [string]$ContainerName = "tfstate",
    [switch]$IncludeConnectivity,
    [switch]$IncludeWorkload,
    [switch]$AutoApprove
)
$ErrorActionPreference = "Stop"
Set-Location (Resolve-Path (Join-Path $PSScriptRoot "../../.."))  # repo root

if (-not $env:ARM_SUBSCRIPTION_ID) { $env:ARM_SUBSCRIPTION_ID = az account show --query id -o tsv }

# Destroys need root-scope write — validate before touching any stage
$me = az ad signed-in-user show --query id -o tsv 2>$null
if (-not $me) { $me = az account show --query user.name -o tsv 2>$null }
if (-not $me) { throw "not logged in — az login" }
# REQUIRED_ROOT_ROLES (comma list) overrides for reduced-privilege scenarios
$required = if ($env:REQUIRED_ROOT_ROLES) { $env:REQUIRED_ROOT_ROLES -split '\s*,\s*' } else { @("Owner", "User Access Administrator") }
$roles = az role assignment list --assignee $me --scope "/" --query "[].roleDefinitionName" -o tsv 2>$null
if (-not ($roles | Where-Object { $required -contains $_ })) {
    throw "none of [$($required -join ', ')] at root '/' — have: $($roles -join ', ')"
}
az storage account show -n $TfSaName -o none
if ($LASTEXITCODE -ne 0) { throw "state storage account '$TfSaName' not found/visible" }
Write-Host "✅ identity + state backend validated"

function Remove-Stage([string]$Dir, [string]$Key) {
    Write-Host "`n== destroy $Dir =="
    terraform -chdir="$Dir" init -input=false `
        -backend-config="resource_group_name=$StateRg" `
        -backend-config="storage_account_name=$TfSaName" `
        -backend-config="container_name=$ContainerName" `
        -backend-config="key=$Key"
    if ($LASTEXITCODE -ne 0) { throw "init failed for $Dir" }
    $varFile = @()
    if (Test-Path "$Dir/env/prod.tfvars") { $varFile = @("-var-file=env/prod.tfvars") }
    if (-not $AutoApprove) {
        $answer = Read-Host "Destroy $Dir? (yes/no)"
        if ($answer -ne "yes") { Write-Host "skipped $Dir"; return }
    }
    terraform -chdir="$Dir" destroy -input=false -auto-approve @varFile
    if ($LASTEXITCODE -ne 0) { throw "destroy failed for $Dir" }
}

if ($IncludeWorkload) { Remove-Stage "workloads/e2e" "alz.workload-e2e.tfstate" }
if ($IncludeConnectivity) { Remove-Stage "stages/30_connectivity" "alz.connectivity.tfstate" }
Remove-Stage "stages/20_core" "alz.core.tfstate"
Remove-Stage "stages/10_management" "alz.management.tfstate"

Write-Host "`nTeardown complete."
