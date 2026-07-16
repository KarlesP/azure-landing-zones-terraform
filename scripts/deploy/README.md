# scripts/deploy — local drivers

Local mirrors of the GitHub workflows: **same sequence, same remote state**, the human at the terminal is the approval gate. Deploy with one driver, update with another — no split-brain.

Pick your file by OS — **Linux/macOS: `bash/`, Windows: `pwsh/`** (bash also works on Windows via Git Bash):

| Script | Linux/macOS | Windows | Run as | Required access |
|---|---|---|---|---|
| `alz-deploy` | [`bash/alz-deploy.sh`](bash/alz-deploy.sh) | [`pwsh/alz-deploy.ps1`](pwsh/alz-deploy.ps1) | your user account **or** a service principal (`az login --service-principal`) | **Owner or User Access Administrator at root `/`** ([why](../../README.md#%EF%B8%8F-required-access--read-this-before-anything-else)) — reduced-privilege customers: set `REQUIRED_ROOT_ROLES` per [scenario 2](../../README.md#supported-scenarios) |
| `alz-destroy` | [`bash/alz-destroy.sh`](bash/alz-destroy.sh) | [`pwsh/alz-destroy.ps1`](pwsh/alz-destroy.ps1) | same | same |

Flows mirrored: `alz-deploy` = `alz-deploy.yml` (preflight verdict → subscription check → state backend → per stage: plan → `Apply? (yes/no)` → apply); `alz-destroy` = `alz-destroy.yml` (validate privileges → workload → 30 → 20 → 10, prompt per step). Both validate your login and root-scope role **before** touching anything.

## Usage

```bash
az login    # user account — or: az login --service-principal -u <appId> -p <secret> --tenant <id>
TF_SA_NAME=<unique-sa-name> ./bash/alz-deploy.sh [--include-connectivity] [--include-workload] [--billing-scope <id>] [--auto-approve]
./bash/alz-destroy.sh [--include-workload] [--include-connectivity] [--auto-approve]
```

```powershell
az login
./pwsh/alz-deploy.ps1 -TfSaName <unique-sa-name> [-IncludeConnectivity] [-IncludeWorkload] [-BillingScope <id>] [-AutoApprove]
./pwsh/alz-destroy.ps1 -TfSaName <unique-sa-name> [-IncludeWorkload] [-IncludeConnectivity] [-AutoApprove]
```

Environment overrides (bash): `STATE_RG` (default `rg-alz-tfstate`… deploy / `rg-tfstate`… destroy), `CONTAINER_NAME` (`tfstate`), `PRIMARY_LOCATION` (`westeurope`), `SUB_PREFIX` (`alz`).

## Notes

- Both drivers validate credentials/privileges up front and abort on a `BLOCKED` preflight — nothing is touched with missing rights.
- Skipping a stage prompt stops the run (later stages depend on earlier ones); destroy prompts skip per step instead.
- Subscription handling: platform subscriptions are found by display name (`alz-management` etc.); missing ones are created only when a billing scope is provided, otherwise the run falls back to the current subscription — evaluation only. Customers may equally pre-create subscriptions by hand; the check simply finds them.
- Requirements: Terraform ≥ 1.12, az CLI. Run from anywhere — scripts locate the repo root themselves.
