# Creates the BOOTSTRAP service principal + repo secrets consumed by the
# 'Bootstrap tenant wiring' workflow — PowerShell mirror of bootstrap-sp.sh.
#
# Run as a HUMAN with: Global Administrator (the admin-consent step) and
# root-scope access ('/'; Entra ID -> Properties -> elevate access first).
# Point at a customer tenant with: az login --tenant <id>
[CmdletBinding()]
param(
    [string]$Repo = "KarlesP/azure-landing-zones-terraform"
)
$ErrorActionPreference = "Stop"
$graphApi = "00000003-0000-0000-c000-000000000000"   # Microsoft Graph (same in every tenant)
$appRwAll = "1bfefb4e-e0b5-418b-a88f-73c46d2cc8e9"   # Application.ReadWrite.All app role

Write-Host "== 0. validation =="
az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw "not logged in — az login --tenant <id>" }
az ad signed-in-user show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw "not a signed-in user — run this as a human Global Administrator, not an SP" }
gh api "repos/$Repo" --jq .full_name | Out-Null
if ($LASTEXITCODE -ne 0) { throw "gh cannot reach $Repo — run: gh auth login" }
gh api "repos/$Repo/actions/secrets/public-key" --jq .key_id | Out-Null
if ($LASTEXITCODE -ne 0) { throw "your gh login cannot write secrets on $Repo" }
Write-Host "✅ az (user) + gh (secret write) validated — note: step 2's admin-consent still requires Global Administrator"

Write-Host "== 1. app + SP + client secret =="
$appId = az ad app list --display-name gh-alz-bootstrap --query "[0].appId" -o tsv
if (-not $appId) { $appId = az ad app create --display-name gh-alz-bootstrap --query appId -o tsv }
az ad sp show --id $appId -o none 2>$null
if ($LASTEXITCODE -ne 0) { az ad sp create --id $appId -o none }
$secret = az ad app credential reset --id $appId --years 1 --query password -o tsv
$tenant = az account show --query tenantId -o tsv
Write-Host "appId: $appId"

Write-Host "== 2. Graph Application.ReadWrite.All + admin consent =="
az ad app permission add --id $appId --api $graphApi --api-permissions "$appRwAll=Role" 2>$null
Start-Sleep 20 # Graph propagation before consent
az ad app permission admin-consent --id $appId
if ($LASTEXITCODE -ne 0) { throw "admin-consent failed — are you Global Administrator?" }

Write-Host "== 3. User Access Administrator at root '/' =="
$oid = az ad sp show --id $appId --query id -o tsv
az role assignment create --role "User Access Administrator" `
    --assignee-object-id $oid --assignee-principal-type ServicePrincipal `
    --scope "/" -o none 2>$null # ignore 'exists already'

Write-Host "== 4. repo secrets ($Repo) =="
gh secret set BOOTSTRAP_CLIENT_ID     -R $Repo -b $appId
gh secret set BOOTSTRAP_CLIENT_SECRET -R $Repo -b $secret
gh secret set BOOTSTRAP_TENANT_ID     -R $Repo -b $tenant

Write-Host ""
Write-Host "Remaining manual step — GH_ADMIN_TOKEN cannot be minted by az/gh:"
Write-Host "  1. https://github.com/settings/personal-access-tokens -> fine-grained PAT,"
Write-Host "     this repo only: Secrets RW, Variables RW, Environments RW, Administration RW"
Write-Host "  2. gh secret set GH_ADMIN_TOKEN -R $Repo"
Write-Host "Then dispatch 'Bootstrap tenant wiring' with confirm=bootstrap."
