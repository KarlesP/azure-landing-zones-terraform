# Greenfield ALZ readiness check — PowerShell mirror of alz-preflight.sh
$pass = 0; $fail = 0; $warn = 0
function Ok($m)   { Write-Host "✅ $m"; $script:pass++ }
function Bad($m)  { Write-Host "❌ $m"; $script:fail++ }
function Info($m) { Write-Host "ℹ️  $m"; $script:warn++ }

Write-Host "== ALZ greenfield readiness =="

if (Get-Command az -ErrorAction SilentlyContinue) { Ok "Azure CLI installed" } else { Bad "Azure CLI missing — https://aka.ms/azure-cli" }
if (Get-Command terraform -ErrorAction SilentlyContinue) { Ok "Terraform installed ($(terraform version | Select-Object -First 1))" } else { Bad "Terraform missing" }

$account = az account show -o json 2>$null | ConvertFrom-Json
if (-not $account) { Bad "Not logged in — run: az login"; Write-Host "`n== BLOCKED =="; exit 1 }
Ok "Logged in — tenant $($account.tenantId)"
$me = az ad signed-in-user show --query id -o tsv 2>$null
# Service principal / managed identity (CI): user.name holds the client id
if (-not $me) { $me = az account show --query user.name -o tsv 2>$null }

$mgs = az account management-group list --no-register -o json 2>$null | ConvertFrom-Json
if ($null -ne $mgs) { Ok "Can read management groups" } else { Bad "Cannot list management groups — need Management Group Reader or elevated access" }

# REQUIRED_ROOT_ROLES (comma list) overrides for reduced-privilege scenarios
$required = if ($env:REQUIRED_ROOT_ROLES) { $env:REQUIRED_ROOT_ROLES -split '\s*,\s*' } else { @("Owner", "User Access Administrator") }
$roles = az role assignment list --assignee $me --scope "/" -o json 2>$null | ConvertFrom-Json | ForEach-Object roleDefinitionName | Sort-Object -Unique
if ($roles | Where-Object { $required -contains $_ }) {
    Ok "Root scope '/' role present: $($roles -join ', ')"
}
else {
    Bad "None of [$($required -join ', ')] at root '/'. Fix: elevate access in Entra ID, then: az role assignment create --role '<role>' --assignee $me --scope /"
}

$subs = az account list -o json 2>$null | ConvertFrom-Json
if ($subs.Count -ge 4) { Ok "$($subs.Count) subscriptions visible (>= 4 recommended)" }
elseif ($subs.Count -ge 1) { Info "$($subs.Count) subscription(s) — ALZ recommends 4 dedicated (management, connectivity, identity, security); single-subscription evaluation works"; $pass++ }
else { Bad "No subscriptions visible" }

$rp = az provider show -n Microsoft.Management --query registrationState -o tsv 2>$null
if ($rp -eq "Registered") { Ok "Microsoft.Management resource provider registered" }
else { Info "Microsoft.Management RP is '$rp' — register with: az provider register -n Microsoft.Management" }

if ($mgs -and $mgs.Count -gt 1) { Info "$($mgs.Count) management groups already exist — not fully greenfield; review stage tfvars for collisions" }

Write-Host ""
if ($fail -eq 0) { Write-Host "== VERDICT: greenfield ALZ bootstrap POSSIBLE ($pass checks passed, $warn notices) ==" }
else { Write-Host "== VERDICT: BLOCKED — $fail item(s) to fix above ==" }
exit $fail
