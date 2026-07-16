# Local ALZ deploy — PowerShell mirror of alz-deploy.sh. Same stages and order
# as .github/workflows/alz-deploy.yml; the human is the approval gate.
#
#   az login    # identity needs Owner/UAA at root '/'
#   ./alz-deploy.ps1 -TfSaName <unique-sa-name> [-IncludeConnectivity] `
#       [-BillingScope <id>] [-AutoApprove]
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TfSaName,
    [string]$StateRg = "rg-alz-tfstate",
    [string]$ContainerName = "tfstate",
    [string]$PrimaryLocation = "westeurope",
    [string]$SubPrefix = "alz",
    [string]$BillingScope = "",
    [switch]$IncludeConnectivity,
    [switch]$IncludeWorkload,
    [switch]$AutoApprove
)
$ErrorActionPreference = "Stop"
Set-Location (Resolve-Path (Join-Path $PSScriptRoot "../../.."))  # repo root

# 1. Verdict — abort on BLOCKED
& (Join-Path $PSScriptRoot "../../../checks/alz-preflight.ps1")
if ($LASTEXITCODE -ne 0) { throw "Preflight BLOCKED — fix the items above." }

# 2. Platform subscriptions — check, create when -BillingScope given
Write-Host "== ALZ platform subscriptions =="
if ($BillingScope) {
    az extension show -n account 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { az extension add -n account | Out-Null }
}
$subIds = @{}
$missing = 0
foreach ($role in "management", "connectivity", "identity", "security") {
    $name = "$SubPrefix-$role"
    $id = az account list --all --query "[?name=='$name'].id | [0]" -o tsv 2>$null
    if ($id) {
        Write-Host "✅ $name ($id)"
    }
    elseif ($BillingScope) {
        Write-Host "⏳ creating $name ..."
        $id = az account alias create --name $name --display-name $name `
            --workload Production --billing-scope $BillingScope `
            --query "properties.subscriptionId" -o tsv
        if ($LASTEXITCODE -ne 0) { throw "subscription creation failed for $name" }
        Write-Host "✅ $name created ($id)"
    }
    else {
        Write-Host "❌ $name missing — pass -BillingScope to create it here, or create it in the portal"
        $missing++
    }
    $subIds[$role] = $id
}
$current = az account show --query id -o tsv
if ($missing -gt 0) {
    Write-Host "ℹ️  $missing platform subscription(s) missing — stages fall back to current subscription ($current); fine for evaluation, not for production"
}
$mgmtSub = if ($subIds["management"]) { $subIds["management"] } else { $current }
$connSub = if ($subIds["connectivity"]) { $subIds["connectivity"] } else { $current }

# azurerm 4.x needs an explicit subscription
if (-not $env:ARM_SUBSCRIPTION_ID) { $env:ARM_SUBSCRIPTION_ID = $current }

# 3. State backend — same commands as .github/actions/tf-setup
Write-Host "== state backend =="
az group create -n $StateRg -l $PrimaryLocation -o none
az storage account show -n $TfSaName -g $StateRg -o none 2>$null
if ($LASTEXITCODE -ne 0) {
    az storage account create -n $TfSaName -g $StateRg -l $PrimaryLocation `
        --sku Standard_LRS --min-tls-version TLS1_2 --allow-blob-public-access false -o none
}
az storage container create -n $ContainerName --account-name $TfSaName -o none

# 4. Stages: plan -> confirm -> apply
function Invoke-Stage([string]$Dir, [string]$Key, [string[]]$ExtraVars = @()) {
    Write-Host "`n== $Dir =="
    terraform -chdir="$Dir" init -input=false `
        -backend-config="resource_group_name=$StateRg" `
        -backend-config="storage_account_name=$TfSaName" `
        -backend-config="container_name=$ContainerName" `
        -backend-config="key=$Key"
    if ($LASTEXITCODE -ne 0) { throw "init failed for $Dir" }
    $varFile = @()
    if (Test-Path "$Dir/env/prod.tfvars") { $varFile = @("-var-file=env/prod.tfvars") }
    terraform -chdir="$Dir" plan -input=false @varFile @ExtraVars -out=tfplan
    if ($LASTEXITCODE -ne 0) { throw "plan failed for $Dir" }
    if (-not $AutoApprove) {
        $answer = Read-Host "Apply $Dir? (yes/no)"
        if ($answer -ne "yes") { throw "skipped $Dir — stopping (later stages depend on it)" }
    }
    terraform -chdir="$Dir" apply -input=false tfplan
    if ($LASTEXITCODE -ne 0) { throw "apply failed for $Dir" }
}

# Management first: core's policy defaults reference its Log Analytics workspace
Invoke-Stage "stages/10_management" "alz.management.tfstate" @("-var", "management_subscription_id=$mgmtSub")
Invoke-Stage "stages/20_core" "alz.core.tfstate"
if ($IncludeConnectivity) {
    Invoke-Stage "stages/30_connectivity" "alz.connectivity.tfstate" @("-var", "connectivity_subscription_id=$connSub")
}
if ($IncludeWorkload) {
    Invoke-Stage "workloads/e2e" "alz.workload-e2e.tfstate"
}

Write-Host ""
Write-Host "Done. Second pass: feed stage 20's log_analytics_workspace_id output into"
Write-Host "stage 10's policy_default_values and re-run core so logging policies point"
Write-Host "at the workspace."
