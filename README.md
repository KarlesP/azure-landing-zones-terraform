# azure-landing-zones-terraform

**Greenfield Azure Landing Zones — staged, gated, and driveable three ways.**

This repo deploys, updates, and destroys [Azure Landing Zones](https://azure.github.io/Azure-Landing-Zones/) using the official AVM pattern modules. Every mutation runs the same sequence — *validate → plan → approve → apply* — whether a GitHub workflow or a human at a terminal drives it, against the same remote state. Every path documented here was proven by a full E2E run: deploy → workload → update → teardown.

---

## Table of contents

- [At a glance](#at-a-glance)
- [Why it's built this way](#why-its-built-this-way)
- [Supported scenarios](#supported-scenarios)
- [How to run it](#how-to-run-it)
  - [⚠️ Required access](#%EF%B8%8F-required-access--read-this-before-anything-else)
  - [0. One-time tenant wiring](#0-one-time-tenant-wiring)
  - [1. Preflight — can this tenant do it?](#1-preflight--can-this-tenant-do-it)
  - [2. Deploy — three ways](#2-deploy--three-ways)
  - [3. Update — two ways](#3-update--two-ways)
  - [4. Tear down](#4-tear-down)
- [Worked examples](#worked-examples)
- [Reference](#reference)
  - [Repo layout](#repo-layout)
  - [Stages](#stages) · [Workflows](#workflows) · [Scripts](#scripts) · [Identities & secrets](#identities--secrets)
  - [Day-2 & upgrades](#day-2--upgrades)

---

## At a glance

| | |
|---|---|
| **What** | Management groups + policy, monitoring, hub networking, sample workload — in 3+1 stages |
| **Engine** | Terraform ≥ 1.12, [AVM pattern modules](https://azure.github.io/Azure-Verified-Modules/), versioned ALZ policy library |
| **Drivers** | GitHub workflows (OIDC, no stored passwords) · bash · PowerShell — interchangeable, shared state |
| **Gates** | Read-only plans always; applies only behind the `alz` environment approval (CI) or a `yes` prompt (local) |
| **Safety** | Every credential and root-scope privilege validated *before* the step that needs it |

```mermaid
flowchart TB
    subgraph r1 ["once per tenant"]
        direction LR
        B["bootstrap-sp<br/>(human, GA)"] -.optional.-> BW["bootstrap.yml"]
        B2["bootstrap-wiring<br/>(human, local)"] --> W
        BW --> W["identities + secrets<br/>+ vars + env 'alz'"] --> P["preflight<br/>greenfield verdict"]
    end
    subgraph r2 [" "]
        direction RL
        S["subscriptions<br/>check / create"] --> MP["10 mgmt: plan"] --> MA{{"approve"}} --> MAA["10 mgmt: apply"]
    end
    subgraph r3 [" "]
        direction LR
        CP["20 core: plan"] --> CA{{"approve"}} --> CAA["20 core: apply"] --> NP["30 conn: plan<br/>(opt-in)"]
    end
    subgraph r4 [" "]
        direction RL
        NA{{"approve"}} --> NAA["30 conn: apply"] --> WP["workload: plan<br/>(opt-in)"] --> WA{{"approve"}} --> WAA["workload: apply"]
    end
    r1 --> r2 --> r3 --> r4
    style r2 fill:none,stroke:none
    style r3 fill:none,stroke:none
    style r4 fill:none,stroke:none
```

---

## Why it's built this way

- **Stages instead of one Terraform root.** One state file holding management groups, policies, monitoring, and networking makes every blast radius the whole platform. Split into `10_management` → `20_core` → `30_connectivity`, each with its own state blob (management first, so core's logging policies can reference the Log Analytics workspace on the very first pass — no two-pass dance):
  - a networking change can never corrupt policy state,
  - plans stay small enough to actually read,
  - stages re-run independently — the numbering is the dependency order.
- **Two identities instead of one.**
  - *Plan identity* — **Reader at root `/`**: can compute any diff, mutate nothing. PR plans and drift checks are safe to automate.
  - *Apply identity* — **Owner at root `/`** (unavoidable for ALZ: it creates management groups and role assignments), but its federated credential only matches `environment:alz`. The environment approval is not a courtesy gate — it is *the only path in existence* to write credentials. Compromise the repo and you still can't apply.
- **Same flow, three drivers.** Workflow, bash, and PowerShell execute the identical sequence against the *same remote state*: bootstrap a customer via workflow, hot-fix locally at 2am, and the next PR plan sees exactly what you left. No split-brain.
- **Preflight runs as the apply identity.** A readiness verdict about your laptop login is worthless if the SP doing the apply lacks root access. The verdict must be about the identity that mutates the tenant.
- **Custom library layer over the pinned platform library.** Never fork upstream policy content. Org overrides live in [`lib/`](lib/README.md); the official `platform/alz` release is a pinned dependency in [`lib/alz_library_metadata.json`](lib/alz_library_metadata.json). Upgrades become a one-line ref bump with a reviewable plan diff — exercised live when Azure tightened policy validation (`2025.02.0 → 2026.04.2`, one line, done).
- **Updating = re-deploying.** No separate update machinery. Terraform converges from state; the gates show the diff before it lands. Scheduled drift detection catches portal-clickers — the historical killer of ALZ repos.
- **Plan handoff through the state storage account, not GitHub artifacts.** Plan files can embed sensitive values, and artifact quota is account-wide (it exhausted mid-E2E). Blobs under `plans/<run_id>/` in the customer's own storage have neither problem and are deleted after apply.
- **Workloads consume the public module mirror.** CI runners have no credentials for the private module monorepo — and shouldn't. The public [iac-tf-azure](https://github.com/KarlesP/iac-tf-azure) mirror with identical version tags is the deliberate client-consumable surface.
- **Every credential and privilege is validated before it is used.** Each plan/apply/destroy job checks its identity's root-scope role via [`checks/validate-identity.sh`](checks/validate-identity.sh) (wired into [`tf-setup`](.github/actions/tf-setup/action.yml)) before Terraform runs; the bootstrap chain validates the GitHub token's secret-write access and the SP's Graph rights **before creating any identity**. A bad token once left Azure identities created but the repo half-wired — validation-first fails in seconds, with the fix named, before anything mutates.

---

## Supported scenarios

The E2E-tested cases this repo is built for, and the knob each one turns:

| # | Scenario | Identity & roles | Knobs |
|---|---|---|---|
| 1 | **Our tenant, full access** — SP with Owner | apply SP: **Owner at `/`** (the default) | none — this is the out-of-the-box configuration |
| 2 | **Customer tenant, no Owner** — time-limited reduced access | apply SP: **Contributor + Management Group Contributor + Resource Policy Contributor** at `/`, granted time-limited (PIM or expiring assignment) | repo var `APPLY_REQUIRE_ROLE=Contributor` (workflows) / env `REQUIRED_ROOT_ROLES=Contributor` (scripts) |
| 3 | **Pre-created subscriptions, any naming** — customer made subscriptions/MGs by hand | any of the above | subscription IDs in `stages/*/env/prod.tfvars` (authoritative), or repo var / env `SUB_PREFIX` if they follow a `<prefix>-management` naming |
| 4 | **Update deployed landing zones** | plan SP for PR plans; apply SP for the gated re-apply | none — [updating is re-deploying](#3-update--two-ways) from shared state |

**Scenario 2, honestly:** plain Contributor cannot write `Microsoft.Authorization/*`, so the combo above is the real minimum — Management Group Contributor for the MG tree, Resource Policy Contributor for policy definitions/assignments. One thing still needs `roleAssignments/write`: the DINE/Modify policies' managed-identity **role assignments**. Options, pick one with the customer: (a) they grant **User Access Administrator with a [delegation condition](https://learn.microsoft.com/azure/role-based-access-control/delegate-role-assignments-overview)** constraining which roles the SP may assign — this is the modern answer to "afraid of Owner"; (b) a customer admin runs the core apply's role-assignment step themselves; (c) accept that the core apply reports those specific failures and the customer remediates in the portal. Everything else — management, connectivity, workloads, MG tree, policies — deploys cleanly with the combo. All grants should be time-limited; when the engagement ends, [`downgrade-privileges`](scripts/bootstrap/bash/downgrade-privileges.sh) removes what's left.

**Scenario 3, details:** the subscription check ([`checks/alz-subscriptions.sh`](checks/alz-subscriptions.sh)) looks up subscriptions **by display name** using `SUB_PREFIX` (default `alz` → `alz-management`, `alz-connectivity`, …) and never creates anything unless `BILLING_SCOPE` is set. Arbitrary names? Skip the lookup entirely: put the real subscription IDs in the stage tfvars — they are always authoritative. Hand-built management groups are adopted by the core stage's Terraform state on first apply (read the plan carefully — brownfield).

---

## How to run it

### ⚠️ Required access — read this before anything else

Landing zones are **tenant-level** infrastructure. They are deployed at the root of the management-group hierarchy, and no ordinary subscription role (not even subscription Owner) is enough. These are hard requirements from Microsoft, not choices this repo made — the preflight and every job validate them and fail fast with the fix if they're missing:

| Who / what | Exact access required | Why | Microsoft resource |
|---|---|---|---|
| **Human running the bootstrap** (Path A) | **Owner or User Access Administrator at root scope `/`** — obtained via *elevate access* (Global Administrator toggles Entra ID → Properties → *Access management for Azure resources*), **plus** rights to create Entra app registrations | creates the deployment identities and grants their roles | [Elevate access to manage all subscriptions and management groups](https://learn.microsoft.com/azure/role-based-access-control/elevate-access-global-admin) · [Who can create app registrations](https://learn.microsoft.com/entra/identity/role-based-access-control/delegate-app-roles) |
| **Global Administrator** (Path B only) | GA of the target tenant — the one-time **admin consent** for the bootstrap SP's Graph `Application.ReadWrite.All` cannot be delegated lower | lets the bootstrap workflow create identities in the customer tenant | [Application.ReadWrite.All reference](https://learn.microsoft.com/graph/permissions-reference#applicationreadwriteall) · [Grant tenant-wide admin consent](https://learn.microsoft.com/entra/identity/enterprise-apps/grant-admin-consent) |
| **Apply identity** (`AZURE_APPLY_CLIENT_ID`) | **Owner at root `/`** (default, scenario 1) — or the scenario-2 reduced combo: **Contributor + Management Group Contributor + Resource Policy Contributor** at `/`, ideally with delegation-conditioned UAA | creates management groups, policy definitions/assignments, and the DINE policies' role assignments | [ALZ accelerator prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/prerequisites/) · [Azure built-in roles](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles) · [Delegate role assignments with conditions](https://learn.microsoft.com/azure/role-based-access-control/delegate-role-assignments-overview) |
| **Plan identity** (`AZURE_PLAN_CLIENT_ID`) | **Reader at root `/`** + **Contributor on the state resource group** | computes diffs across the whole hierarchy; writes only Terraform state | [Management group access](https://learn.microsoft.com/azure/governance/management-groups/overview#management-group-access) |
| **Subscription creation** (optional, `BILLING_SCOPE`) | billing rights on an EA enrollment account or MCA invoice section | lets preflight create the 4 platform subscriptions; without it, pre-create them by hand | [Programmatically create subscriptions](https://learn.microsoft.com/azure/cost-management-billing/manage/programmatically-create-subscription) |

Two consequences worth spelling out: **a fresh tenant always starts with the elevate-access step** — nobody has root `/` access by default, not even the Global Administrator; and **all of this is bootstrap-time privilege, not standing privilege** — after the greenfield deploy, [`downgrade-privileges`](scripts/bootstrap/bash/downgrade-privileges.sh) narrows or removes every grant above.

### 0. One-time tenant wiring

Trust starts with a human — a workflow can't create the credentials it logs in with. Pick the trust level your org is comfortable with (details: [`scripts/bootstrap/README.md`](scripts/bootstrap/README.md)):

| | Path A — local | Path B — via workflow | Path C — manual + verify |
|---|---|---|---|
| **For** | your own tenant (recommended) | customer tenants | orgs that won't run elevated third-party code |
| **You need** | UAA/Owner at root `/` + rights to create Entra apps | **Global Administrator** of the target tenant | portal access to create apps/roles by hand; script needs only a plain login |
| **Run** | `./scripts/bootstrap/bash/bootstrap-wiring.sh` | `./scripts/bootstrap/bash/bootstrap-sp.sh` → PAT → dispatch `bootstrap.yml` | create by hand → `./scripts/bootstrap/bash/bootstrap-wiring.sh --verify-only` |
| **Validates first** | az role, Graph access, gh token | all 4 secrets, PAT secret-write, SP root role + Graph | *everything* — creates nothing in Azure, reports each missing piece with its portal fix |

**Path A** — `az login` + `gh auth login`, then:

```bash
./scripts/bootstrap/bash/bootstrap-wiring.sh
```

[Elevate access](https://learn.microsoft.com/azure/role-based-access-control/elevate-access-global-admin) first on a fresh tenant (Entra ID → Properties → *Access management for Azure resources*). Idempotent — safe to re-run; it skips whatever exists.

**Path B** — as a Global Administrator:

1. `./scripts/bootstrap/bash/bootstrap-sp.sh` (or [`bootstrap-sp.ps1`](scripts/bootstrap/pwsh/bootstrap-sp.ps1)) — creates a temporary secret-based SP (Graph `Application.ReadWrite.All` + UAA at `/`) and sets the `BOOTSTRAP_*` repo secrets.
2. Mint a [fine-grained PAT](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens) — this repo only: **Secrets, Variables, Environments, Administration, all RW** — and store it: `gh secret set GH_ADMIN_TOKEN -R <owner/repo>`.
3. Dispatch **Bootstrap tenant wiring** with `confirm=bootstrap`.
4. Afterwards: delete the `BOOTSTRAP_*` secrets and revoke the SP's client secret — day-to-day deploys are passwordless OIDC.

**Path C** — no Global Administrator, no elevated script execution. Create the two app registrations, federated credentials, role assignments (and optionally subscriptions/management groups) **by hand** following the [manual checklist](scripts/bootstrap/README.md#3-manual-creation-script-verifies--no-global-administrator-no-elevated-script-execution), then:

```bash
az login && gh auth login
./scripts/bootstrap/bash/bootstrap-wiring.sh --verify-only    # creates NOTHING in Azure
```

**Afterwards — downgrade.** Elevated rights are for bootstrap, not for life. Once the greenfield deploy succeeds:

```bash
./scripts/bootstrap/bash/downgrade-privileges.sh --narrow-apply --retire-bootstrap --drop-own-root
```

- `--narrow-apply` — apply SP: Owner at `/` → Owner at the `alz` management group (grants the narrow scope *before* removing the wide one; root-scope operations later need a temporary re-grant, command printed).
- `--retire-bootstrap` — deletes the bootstrap SP and the `BOOTSTRAP_*` secrets.
- `--drop-own-root` — removes *your own* Owner/UAA at `/`.

> Files: [`bootstrap-wiring.sh`](scripts/bootstrap/bash/bootstrap-wiring.sh) · [`bootstrap-sp.sh`](scripts/bootstrap/bash/bootstrap-sp.sh) / [`bootstrap-sp.ps1`](scripts/bootstrap/pwsh/bootstrap-sp.ps1) · [`.github/workflows/bootstrap.yml`](.github/workflows/bootstrap.yml) · [`checks/validate-identity.sh`](checks/validate-identity.sh) — Docs: [GitHub OIDC federation](https://learn.microsoft.com/entra/workload-id/workload-identity-federation-create-trust) · [Graph app permissions](https://learn.microsoft.com/graph/permissions-reference#applicationreadwriteall)

### 1. Preflight — can this tenant do it?

```bash
checks/alz-preflight.sh        # or .ps1 — ends with VERDICT: POSSIBLE or BLOCKED
```

Example output:

```text
== ALZ greenfield readiness ==
✅ Azure CLI installed
✅ Terraform installed (Terraform v1.12.2)
✅ Logged in — tenant 00000000-0000-0000-0000-000000000000
✅ Can read management groups
✅ Root scope '/' role present: User Access Administrator
ℹ️  1 subscription(s) visible — ALZ recommends 4 dedicated ones; single-subscription evaluation works
✅ Microsoft.Management resource provider registered

== VERDICT: greenfield ALZ bootstrap POSSIBLE (7 checks passed, 1 notices) ==
```

Every ❌ prints its exact fix. Then set real subscription IDs in `stages/*/env/prod.tfvars` (or rely on the subscription check's current-subscription fallback — evaluation only).

> Files: [`checks/alz-preflight.sh`](checks/alz-preflight.sh) / [`.ps1`](checks/alz-preflight.ps1) · [`checks/alz-subscriptions.sh`](checks/alz-subscriptions.sh) · tfvars: [`10_management`](stages/10_management/env/prod.tfvars), [`20_core`](stages/20_core/env/prod.tfvars), [`30_connectivity`](stages/30_connectivity/env/prod.tfvars) — Docs: [ALZ prerequisites](https://azure.github.io/Azure-Landing-Zones/bootstrap/) · [platform subscriptions](https://learn.microsoft.com/azure/cloud-adoption-framework/ready/landing-zone/design-area/resource-org-subscriptions)

### 2. Deploy — three ways

All three are interchangeable — same sequence, same remote state. Every path validates the acting identity's root-scope role before each plan/apply.

1. **GitHub workflow** — customer tenants, OIDC, environment reviewers are the gates:

   ```bash
   gh workflow run alz-deploy.yml -f include_connectivity=true
   ```

2. **Bash script** — your own tenant; you are the gate, each stage prompts `Apply? (yes/no)`:

   ```bash
   az login    # identity with Owner/UAA at '/'
   TF_SA_NAME=stalzclient01 ./scripts/deploy/bash/alz-deploy.sh --include-connectivity
   ```

3. **PowerShell script** — native mirror, same flow and flags:

   ```powershell
   az login
   ./scripts/deploy/pwsh/alz-deploy.ps1 -TfSaName stalzclient01 -IncludeConnectivity
   ```

Optional parameters are **1-to-1 across all three drivers** — same names, same validations, same error messages (the workflows call the same `checks/` scripts):

| bash | pwsh | workflow input | Effect |
|---|---|---|---|
| `--include-connectivity` | `-IncludeConnectivity` | `include_connectivity` | adds stage 30 (hub network) |
| `--include-workload` | `-IncludeWorkload` | `include_workload` | adds the sample VM + SQL workload |
| `--billing-scope <id>` | `-BillingScope <id>` | `BILLING_SCOPE` secret | lets the subscription check *create* missing platform subscriptions |
| `--auto-approve` | `-AutoApprove` | *(the `alz` environment approval is the CI equivalent)* | skips the per-stage prompts |

**No second pass needed:** management deploys before core, so the workspace reference in [`stages/20_core/env/prod.tfvars`](stages/20_core/env/prod.tfvars) `policy_default_values` resolves on the first greenfield run (see [`stages/10_management/outputs.tf`](stages/10_management/outputs.tf) and the [worked example](#example-2--point-policies-at-the-workspace) below).

> Files: [`.github/workflows/alz-deploy.yml`](.github/workflows/alz-deploy.yml) · [`alz-deploy.sh`](scripts/deploy/bash/alz-deploy.sh) / [`alz-deploy.ps1`](scripts/deploy/pwsh/alz-deploy.ps1) · [`.github/actions/tf-setup`](.github/actions/tf-setup/action.yml) — Docs: [avm-ptn-alz](https://registry.terraform.io/modules/Azure/avm-ptn-alz/azurerm/latest) · [avm-ptn-alz-management](https://registry.terraform.io/modules/Azure/avm-ptn-alz-management/azurerm/latest) · [avm-ptn-hubnetworking](https://registry.terraform.io/modules/Azure/avm-ptn-hubnetworking/azurerm/latest)

### 3. Update — two ways

Updating **is** re-running the deploy: Terraform converges incrementally from the same state, and the gates show exactly what changes before it lands.

```mermaid
flowchart TB
    subgraph u1 ["change"]
        direction LR
        E["edit tfvars /<br/>lib/ overrides /<br/>version pins"] --> PR["open PR"] --> PP["alz-plan.yml<br/>read-only plan per stage"] --> RV{{"review<br/>plan"}}
    end
    subgraph u2 [" "]
        direction RL
        MG["merge to main"] --> DP["dispatch<br/>ALZ multistage deploy"] --> SP["per stage: plan"] --> SA{{"approve"}}
    end
    subgraph u3 [" "]
        direction LR
        AP["apply<br/>(state converges)"] --> LZ["updated<br/>landing zones"] --> DR["Monday drift plan<br/>-detailed-exitcode"] --> DV{{"non-empty?<br/>run fails -> new PR"}}
    end
    u1 --> u2 --> u3
    style u2 fill:none,stroke:none
    style u3 fill:none,stroke:none
```

The local-script path is the same rectangle with you as both gates: edit → `alz-deploy` shows each stage's plan → `yes` → converged.

1. **PR + workflow (recommended)**
   1. Edit what changed — `stages/*/env/prod.tfvars`, `lib/` policy overrides, or version pins.
   2. Open a PR — [`alz-plan.yml`](.github/workflows/alz-plan.yml) posts a read-only plan per stage in the run summary.
   3. Review the plan, merge.
   4. Dispatch *ALZ multistage deploy*, approve stage by stage.
2. **Local scripts** — same edit, then re-run `./scripts/deploy/bash/alz-deploy.sh` / `./scripts/deploy/pwsh/alz-deploy.ps1`; each stage shows its plan and prompts. State is shared, so the next PR plan or drift run sees the platform exactly as the script left it.

> Files: [`.github/workflows/alz-plan.yml`](.github/workflows/alz-plan.yml) · [`lib/`](lib/README.md) ([`alz_library_metadata.json`](lib/alz_library_metadata.json) pins the platform library) · [`renovate.json`](renovate.json) — Docs: [ALZ library releases](https://github.com/Azure/Azure-Landing-Zones-Library/releases) · [custom library how-to](https://azure.github.io/Azure-Landing-Zones/terraform/howtos/customlibrary/)

### 4. Tear down

Reverse order, always — workloads first, then stages 30 → 20 → 10:

```bash
# workload is torn down by alz-destroy.yml (include_workload) — or standalone:
gh workflow run alz-destroy.yml -f confirm=destroy -f include_workload=true
gh workflow run alz-destroy.yml -f confirm=destroy -f include_connectivity=true
# or locally:
./scripts/deploy/bash/alz-destroy.sh --include-workload --include-connectivity      # / alz-destroy.ps1
```

Destroy paths validate root-scope write privilege and state-backend reachability before touching any stage; the workflow additionally requires typing `destroy`.

> Files: [`.github/workflows/alz-destroy.yml`](.github/workflows/alz-destroy.yml) · [`alz-destroy.sh`](scripts/deploy/bash/alz-destroy.sh) / [`alz-destroy.ps1`](scripts/deploy/pwsh/alz-destroy.ps1) · [`workloads/e2e/main.tf`](workloads/e2e/main.tf)

### Rules of thumb

- Never `terraform apply` by hand inside a stage directory — you'd skip the gates.
- Plans are always safe to run.
- A stage failed mid-apply? Re-run it — Terraform resumes from state.
- A plan looks huge? Suspect a library/module version change before suspecting your edit.

---

## Worked examples

### Example 1 — full greenfield, own tenant, all local

```bash
az login
./scripts/bootstrap/bash/bootstrap-wiring.sh                                  # identities + repo wiring (validates first)
checks/alz-preflight.sh                                # VERDICT: POSSIBLE
TF_SA_NAME=stalzdemo42 ./scripts/deploy/bash/alz-deploy.sh --include-connectivity
# answer 'yes' three times, reading each plan
```

### Example 2 — point policies at the workspace

Stage 10 (management) owns the Log Analytics workspace and deploys first, so core's logging policies can reference it from day one:

```hcl
# stages/20_core/env/prod.tfvars
policy_default_values = {
  log_analytics_workspace_id = "{\"value\":\"/subscriptions/<sub-id>/resourceGroups/rg-alz-management/providers/Microsoft.OperationalInsights/workspaces/law-alz-management\"}"
}
```

Commit → PR (read the stage-10 plan: policy assignments update, nothing else) → merge → dispatch *ALZ multistage deploy*.

### Example 3 — override a policy without forking upstream

Drop an archetype override into `lib/` — for instance, disable a single policy assignment the org handles differently:

```jsonc
// lib/root_override.alz_archetype_override.json
{
  "base_archetype": "root",
  "name": "root_override",
  "policy_assignments_to_remove": ["Deploy-MDFC-Config-H224"]
}
```

Then point `architecture_name` (or a custom `*.alz_architecture_definition.json`) at the override. PR → plan shows exactly the removed assignment → merge → deploy. The platform library stays pristine; the next upgrade is still a one-line ref bump. Conventions: [`lib/README.md`](lib/README.md).

### Example 4 — quarterly upgrade

```diff
 // lib/alz_library_metadata.json
-      "ref": "2026.04.2"
+      "ref": "2026.07.0"
```

```diff
 # stages/20_core/main.tf
-  version = "0.21.0" # exact pin — Renovate proposes bumps
+  version = "0.22.0" # exact pin — Renovate proposes bumps
```

PR → read the stage-10 plan for policy churn → merge → deploy → approve stage by stage. (Renovate opens these PRs for you if the app is enabled.)

### Example 5 — deploy a workload onto the platform

```bash
gh workflow run alz-deploy.yml -f include_workload=true    # platform stages converge (no-op), then workload plan -> approve -> apply
```

[`workloads/e2e/main.tf`](workloads/e2e/main.tf) consumes the public module mirror via pinned git tags:

```hcl
module "vm" {
  source = "git::https://github.com/KarlesP/iac-tf-azure.git//modules/linux_vm?ref=linux_vm/v1.0.0"
  # ...
}
```

Credentials are generated in-config (`tls_private_key`, `random_password`) — fine for a disposable E2E workload, **not** the production pattern (use Key Vault there).

---

## Reference

### Repo layout

```text
.
├── scripts/
│   ├── bootstrap/                    # once per tenant, elevated — then downgraded (README inside)
│   │   ├── bash/
│   │   │   ├── bootstrap-sp.sh       #   temporary bootstrap SP + BOOTSTRAP_* secrets (Path B)
│   │   │   ├── bootstrap-wiring.sh   #   identities/roles/repo wiring; --verify-only = manual Path C
│   │   │   └── downgrade-privileges.sh   # narrow apply SP, retire bootstrap, drop own root role
│   │   └── pwsh/
│   │       ├── bootstrap-sp.ps1
│   │       └── downgrade-privileges.ps1
│   └── deploy/                       # local drivers, mirror the workflows (README inside)
│       ├── bash/
│       │   ├── alz-deploy.sh         #   preflight -> subs -> backend -> plan/confirm/apply per stage
│       │   └── alz-destroy.sh        #   teardown: workload, then 30 -> 20 -> 10
│       └── pwsh/
│           ├── alz-deploy.ps1
│           └── alz-destroy.ps1
├── checks/                           # read-only guards (README inside)
│   ├── alz-preflight.sh|.ps1         #   greenfield readiness verdict
│   ├── alz-subscriptions.sh          #   platform subscription check (create only with BILLING_SCOPE)
│   └── validate-identity.sh          #   fail-fast role + backend validation (used everywhere)
├── lib/                              # custom policy library, layered over pinned platform/alz
├── stages/
│   ├── 10_management/                # log analytics, automation (avm-ptn-alz-management) — FIRST
│   ├── 20_core/                      # management groups + policy (avm-ptn-alz)
│   └── 30_connectivity/              # hub network, opt-in (avm-ptn-hubnetworking)
├── workloads/
│   └── e2e/                          # sample VM + SQL from the public module mirror
└── .github/
    ├── actions/tf-setup/             # OIDC login -> validate role -> backend -> terraform init
    └── workflows/                    # bootstrap / deploy / plan+drift / workload / destroy
```

### Stages

| Stage | Module | Scope | State key |
|---|---|---|---|
| [`stages/10_management`](stages/10_management/main.tf) | [`Azure/avm-ptn-alz-management`](https://registry.terraform.io/modules/Azure/avm-ptn-alz-management/azurerm/latest) | Log Analytics, Automation, monitoring prerequisites — deploys first | `alz.management.tfstate` |
| [`stages/20_core`](stages/20_core/main.tf) | [`Azure/avm-ptn-alz`](https://registry.terraform.io/modules/Azure/avm-ptn-alz/azurerm/latest) | MG hierarchy + Azure Policy from the versioned library | `alz.core.tfstate` |
| [`stages/30_connectivity`](stages/30_connectivity/main.tf) | [`Azure/avm-ptn-hubnetworking`](https://registry.terraform.io/modules/Azure/avm-ptn-hubnetworking/azurerm/latest) | Hub VNet (opt-in; vWAN/NVA are later swaps) | `alz.connectivity.tfstate` |
| [`workloads/e2e`](workloads/e2e/main.tf) | `linux_vm` + `sql_server` ([public mirror](https://github.com/KarlesP/iac-tf-azure)) | Sample workload proving the platform | `alz.workload-e2e.tfstate` |

### Workflows

| Workflow | Trigger | Identity | Does |
|---|---|---|---|
| [`bootstrap.yml`](.github/workflows/bootstrap.yml) | dispatch (`confirm=bootstrap`, `verify_only`) | bootstrap SP (secret-based, temporary) | wraps `bootstrap-wiring.sh` — identical validations/messages; `verify_only` = script `--verify-only` |
| [`alz-deploy.yml`](.github/workflows/alz-deploy.yml) | dispatch (`include_connectivity`, `include_workload`) | plan SP for plans, apply SP for applies | preflight → subscriptions → staged plan/approve/apply — same order as `alz-deploy.sh` |
| [`alz-plan.yml`](.github/workflows/alz-plan.yml) | PR + Mondays 06:00 UTC | plan SP (read-only) | PR plan review; scheduled run fails on drift |
| [`_tf-stage.yml`](.github/workflows/_tf-stage.yml) | called by deploy/destroy | plan or apply SP per mode | shared stage runner: plan/apply/destroy + blob plan handoff |
| [`alz-destroy.yml`](.github/workflows/alz-destroy.yml) | dispatch (`confirm=destroy`, `include_connectivity`, `include_workload`) | apply SP | staged teardown — same order as `alz-destroy.sh`: workload → 30 → 20 → 10 |

### Scripts

| Script (`.sh` + `.ps1`) | Who runs it | Purpose |
|---|---|---|
| [`bootstrap-sp`](scripts/bootstrap/bash/bootstrap-sp.sh) | human, once per tenant | temporary bootstrap SP + `BOOTSTRAP_*` secrets for `bootstrap.yml` |
| [`bootstrap-wiring`](scripts/bootstrap/bash/bootstrap-wiring.sh) (bash) | human locally, **or** `bootstrap.yml` | OIDC identities, roles, repo secrets/vars, `alz` environment |
| [`checks/alz-preflight`](checks/alz-preflight.sh) | anyone / CI | greenfield readiness verdict |
| [`checks/alz-subscriptions`](checks/alz-subscriptions.sh) (bash) | CI / local driver | finds the 4 platform subscriptions, creates missing when `BILLING_SCOPE` set |
| [`checks/validate-identity`](checks/validate-identity.sh) (bash) | every CI job / destroy scripts | fail-fast root-role + state-backend validation before any terraform runs |
| [`alz-deploy`](scripts/deploy/bash/alz-deploy.sh) | human | full local deploy; `--include-workload` adds the sample workload |
| [`alz-destroy`](scripts/deploy/bash/alz-destroy.sh) | human | local teardown in workflow order: workload, then 30 → 20 → 10 |
| [`downgrade-privileges`](scripts/bootstrap/bash/downgrade-privileges.sh) | human, after greenfield deploy | narrow apply SP to MG scope, retire bootstrap SP, drop own root role |

### Identities & secrets

| Item | Value |
|---|---|
| Secret `AZURE_PLAN_CLIENT_ID` | SP with **Reader** at `/` + **Contributor** on the state RG; federated to `main` and `pull_request` |
| Secret `AZURE_APPLY_CLIENT_ID` | SP with **Owner** at `/`; federated **only** to `environment:alz` |
| Secrets `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` | target tenant / default subscription |
| Secret `BILLING_SCOPE` (optional) | EA/MCA billing scope ID (`az billing account list`) — enables subscription creation |
| Vars | `STATE_RG`, `TF_SA_NAME`, `CONTAINER_NAME`, `PRIMARY_LOCATION`, `DEPLOYMENTS_ENABLED=true` |
| Environment `alz` | created **without** reviewers — add required reviewers in Settings → Environments before production |

### Day-2 & upgrades

- **All changes via PR** — [`alz-plan.yml`](.github/workflows/alz-plan.yml) posts read-only plans; apply is always gated.
- **Drift detection** — Mondays 06:00 UTC, `-detailed-exitcode`; a non-empty plan on core/management fails the run. (Connectivity skipped: opt-in stages always "drift" until deployed.)
- **Version bumps via Renovate** ([`renovate.json`](renovate.json)) — modules pinned exact; platform policy library pinned in [`lib/alz_library_metadata.json`](lib/alz_library_metadata.json).
- **Upgrade procedure** (per the [official guide](https://azure.github.io/Azure-Landing-Zones/accelerator/starter-terraform/upgrade-guide/)):
  1. Read the release notes: [avm-ptn-alz](https://github.com/Azure/terraform-azurerm-avm-ptn-alz/releases) · [ALZ library](https://github.com/Azure/Azure-Landing-Zones-Library/releases).
  2. Bump pins — module versions in `stages/*/main.tf`, library ref in `lib/alz_library_metadata.json` (or merge the Renovate PR).
  3. Open a PR — read the stage plans, especially policy churn on the core stage.
  4. Merge, dispatch *ALZ multistage deploy*, approve stage by stage.
  - Cadence: quarterly, or immediately when release notes flag policy/security changes.
