# scripts — what you need before running anything

Every script exists in two flavors: **Linux/macOS → `bash/`**, **Windows → `pwsh/`** (bash versions also run on Windows in Git Bash). Same behavior, same flags, same error messages.

The flow starts with one question — after the branches merge at **wire**, everything is the same regardless of tenant:

```mermaid
flowchart TB
    Q{"Whose tenant?<br/>Do I hold root '/' access myself?"}

    Q -- "mine — I have root access<br/>(or can elevate)" --> A1["wire<br/>bootstrap-wiring<br/>my account creates identities,<br/>roles, repo config"]

    Q -- "a customer's — no root for me,<br/>they trust a temporary SP" --> B1["bootstrap<br/>bootstrap-sp<br/>customer GA runs it once"] --> B2["wire<br/>bootstrap.yml workflow<br/>the temporary SP does the wiring"]

    Q -- "a customer's — they will not run<br/>any elevated third-party code" --> C1["create by hand<br/>customer makes apps, roles,<br/>subscriptions in the portal"] --> C2["wire<br/>bootstrap-wiring --verify-only<br/>creates NOTHING, checks + repo config"]

    A1 & B2 & C2 --> PF["preflight<br/>alz-preflight<br/>VERDICT: POSSIBLE / BLOCKED"]

    PF --> DE["deploy<br/>alz-deploy<br/>plan -> confirm -> apply per stage"]
    DE --> UP["update<br/>edit tfvars / lib / pins"] --> RD["redeploy<br/>alz-deploy again<br/>state converges"]
    RD -.day-2 loop.-> UP
    RD --> DS["destroy<br/>alz-destroy<br/>reverse: workload -> 30 -> 20 -> 10"]
    DS --> DG["downgrade<br/>downgrade-privileges<br/>remove elevated grants,<br/>retire the temporary SP"]
```

Before you run anything, know **who you must be** (rows follow the flow):

| Step | Script | Run as | Required access | Linux/macOS | Windows |
|---|---|---|---|---|---|
| **bootstrap** *(Path B only)* | `bootstrap-sp` | **your user account** (never an SP) | **Global Administrator** of the tenant + root `/` access ([elevate access](https://learn.microsoft.com/azure/role-based-access-control/elevate-access-global-admin) first) | [`bootstrap/bash/bootstrap-sp.sh`](bootstrap/bash/bootstrap-sp.sh) | [`bootstrap/pwsh/bootstrap-sp.ps1`](bootstrap/pwsh/bootstrap-sp.ps1) |
| **wire** | `bootstrap-wiring` | your user account **or** the bootstrap SP (via `bootstrap.yml`) | **Owner or User Access Administrator at root `/`** + rights to create Entra app registrations — or **plain login** with `--verify-only` (creates nothing) | [`bootstrap/bash/bootstrap-wiring.sh`](bootstrap/bash/bootstrap-wiring.sh) | Git Bash (bash-only; Windows: run in Git Bash, or use the workflow) |
| **preflight** | `alz-preflight` (in [`checks/`](../checks/README.md); also runs inside every deploy) | anyone | plain `az login` — it only *reads* and reports the verdict | [`../checks/alz-preflight.sh`](../checks/alz-preflight.sh) | [`../checks/alz-preflight.ps1`](../checks/alz-preflight.ps1) |
| **deploy** / **update** / **redeploy** | `alz-deploy` (update = edit, run again) | your user account or an SP (`az login --service-principal`) | **Owner or UAA at root `/`** — or the [scenario-2 reduced combo](../README.md#supported-scenarios) with `REQUIRED_ROOT_ROLES` set | [`deploy/bash/alz-deploy.sh`](deploy/bash/alz-deploy.sh) | [`deploy/pwsh/alz-deploy.ps1`](deploy/pwsh/alz-deploy.ps1) |
| **destroy** | `alz-destroy` | your user account or an SP | same as deploy | [`deploy/bash/alz-destroy.sh`](deploy/bash/alz-destroy.sh) | [`deploy/pwsh/alz-destroy.ps1`](deploy/pwsh/alz-destroy.ps1) |
| **downgrade** | `downgrade-privileges` | your user account | **Owner or UAA at root `/`** (you are removing grants, which itself needs `roleAssignments/delete`) | [`bootstrap/bash/downgrade-privileges.sh`](bootstrap/bash/downgrade-privileges.sh) | [`bootstrap/pwsh/downgrade-privileges.ps1`](bootstrap/pwsh/downgrade-privileges.ps1) |

Rules that hold for every script here:

- **Log in first** — `az login` (user) or `az login --service-principal -u <appId> -p <secret> --tenant <id>` (SP). GitHub-touching scripts additionally need `gh auth login`.
- **Nothing runs blind** — every script validates your login, role at root `/`, and (where relevant) Graph/GitHub access **before** its first mutating command, and fails with the exact fix if you lack something.
- **Access is bootstrap-time, not standing** — when the deploy is done, run `downgrade-privileges` to narrow or remove the elevated grants.
- Prerequisites: [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli), Terraform ≥ 1.12 (deploy/destroy), [GitHub CLI](https://cli.github.com/) (bootstrap/wiring only).

## Upgrading the landing zones — testable examples

These assume the enterprise ALZ deployment this repo ships by default (`architecture_name = "alz"` in [`stages/20_core/env/prod.tfvars`](../stages/20_core/env/prod.tfvars) — the full enterprise-scale hierarchy: platform/landingzones/corp/online/… with the complete policy set). Every command below is runnable as-is from the repo root; nothing mutates Azure until you answer `yes` at a prompt.

**1. See what you run vs what exists** (read-only, safe anywhere):

```bash
grep '"ref"' lib/alz_library_metadata.json                 # pinned policy library
grep -h 'version = ' stages/*/main.tf                      # pinned module versions
gh api repos/Azure/Azure-Landing-Zones-Library/tags --paginate --jq '.[].name' \
  | grep '^platform/alz/' | sort -V | tail -3              # newest library releases
gh api repos/Azure/terraform-azurerm-avm-ptn-alz/releases/latest --jq .tag_name
```

**2. Upgrade the policy library** (the common quarterly upgrade — new/changed Azure Policy content for the enterprise hierarchy):

```bash
# pick the newest release straight from the tag list — no guessing versions
NEW_REF=$(gh api repos/Azure/Azure-Landing-Zones-Library/tags --paginate --jq '.[].name' \
  | grep '^platform/alz/' | sort -V | tail -1 | sed 's|platform/alz/||')
sed -i "s|\"ref\": \".*\"|\"ref\": \"$NEW_REF\"|" lib/alz_library_metadata.json

# offline sanity first (no Azure access needed):
terraform -chdir=stages/20_core init -backend=false -upgrade && terraform -chdir=stages/20_core validate

# preview against the REAL deployed state — run the driver, READ the core plan, answer 'no':
TF_SA_NAME=<your-sa-name> ./deploy/bash/alz-deploy.sh      # 'no' at the prompt = plan-only, nothing applied
```

Expect policy churn in the `20_core` plan (definition updates, new assignments); management/connectivity should plan empty. Happy with the diff → re-run and answer `yes`, or commit and go the PR + workflow route.

**3. Upgrade a module pin** (module behavior, not policy content):

```bash
sed -i 's|version = "0.21.0"|version = "<new-version>"|' stages/20_core/main.tf   # from step 1's latest
terraform -chdir=stages/20_core init -backend=false -upgrade && terraform -chdir=stages/20_core validate
# then the same plan-preview / apply cycle as example 2
```

**4. Prove the upgrade converged** (after applying — an idempotency check):

```bash
TF_SA_NAME=<your-sa-name> ./deploy/bash/alz-deploy.sh      # every stage plan must now say: 0 to add, 0 to change, 0 to destroy
```

Non-empty plans here mean drift or a half-applied upgrade — same signal the Monday `alz-plan.yml` drift run alerts on. PowerShell users: identical flow with `./deploy/pwsh/alz-deploy.ps1 -TfSaName <sa>`; the `sed` edits are one-line file changes you can make in any editor. Release notes to read before any bump: [avm-ptn-alz](https://github.com/Azure/terraform-azurerm-avm-ptn-alz/releases) · [ALZ library](https://github.com/Azure/Azure-Landing-Zones-Library/releases).

---

Details per folder: [`bootstrap/README.md`](bootstrap/README.md) · [`deploy/README.md`](deploy/README.md). Full role table with Microsoft references: [root README → Required access](../README.md#%EF%B8%8F-required-access--read-this-before-anything-else).
