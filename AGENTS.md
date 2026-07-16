# AGENTS.md — how an AI assistant should work with this repository

This file is for ANY AI coding assistant or LLM operating on this repo — Claude Code, OpenAI Codex, GitHub Copilot (Workspace/agent mode), Cursor, Windsurf, Aider, Gemini, local models via Ollama, Zen or other model routers, and whatever comes next. It is tool-agnostic: everything below is plain fact about the repo, no vendor-specific syntax. Humans: read [README.md](README.md) instead.

## What this repo is

Staged Terraform deployment of Azure Landing Zones (management groups + policy, monitoring, hub networking, sample workload) with approval gates. Three interchangeable drivers — GitHub workflows, bash, PowerShell — all run the same sequence against the **same remote state** (Azure blob, one state key per stage). Everything below has been proven by live E2E runs.

## Invariants — do not break these

1. **Never run `terraform apply` or `destroy` directly inside a stage directory.** It skips the approval gates and the identity/role validation. Mutations go through `alz-deploy.yml` / `alz-destroy.yml` (CI) or `scripts/deploy/*/alz-deploy.*` / `alz-destroy.*` (local).
2. **Stage order is a dependency order: `10_management` before `20_core`.** Core's `policy_default_values` reference the management stage's Log Analytics workspace. Reversing the order breaks fresh-tenant deploys with `ResourceGroupNotFound` (this happened; the ordering is the fix).
3. **State keys are frozen** (`alz.management.tfstate`, `alz.core.tfstate`, `alz.connectivity.tfstate`, `alz.workload-e2e.tfstate`). Renaming a stage directory is fine; changing its state key orphans deployed infrastructure.
4. **Two identities, never merged.** Plan SP (Reader at `/`) for anything read-only; apply SP (Owner at `/`) is federated **only** to the GitHub environment `alz` — the approval gate is deliberately the only path to write credentials.
5. **Plan files travel via the state storage account** (`plans/<run_id>/*.tfplan` blobs), never GitHub artifacts (quota + sensitivity).
6. **Validation before mutation.** Every job/script validates login, root-scope role, and (bootstrap) Graph/GitHub access *before* the first mutating command. If you add a step that needs a privilege, add its check first (`checks/validate-identity.sh`).
7. **Never fork the upstream policy library.** Org policy changes go in `lib/` as overrides; the platform library version is pinned in `lib/alz_library_metadata.json`.
8. **Workload modules come from the public mirror** (`github.com/KarlesP/iac-tf-azure` tags) — module sources must stay publicly resolvable — CI runners carry no git credentials, by design.
9. **Bash and PowerShell scripts are mirrors.** Any behavior change in one must land in the other (`scripts/*/bash/` ↔ `scripts/*/pwsh/`), with the same flags and error messages.
10. **Workflows and scripts are 1-to-1.** A new script flag needs a matching workflow input and vice versa; shared logic belongs in `checks/` so messages can't drift.

## Map

| Path | What | Edit when |
|---|---|---|
| `stages/10_management/` | Log Analytics, Automation (avm-ptn-alz-management) — deploys FIRST | monitoring changes |
| `stages/20_core/` | MG hierarchy + policy (avm-ptn-alz, `alz` provider + `lib/`) | policy/archetype changes |
| `stages/30_connectivity/` | hub VNet (avm-ptn-hubnetworking), opt-in | networking changes |
| `workloads/e2e/` | sample VM + SQL, consumes public mirror tags | testing the platform hosts workloads |
| `lib/` | custom policy library over pinned `platform/alz` | org policy overrides, library version bumps |
| `checks/` | read-only guards: preflight verdict, identity/role validation, subscription lookup | new validations |
| `scripts/bootstrap/{bash,pwsh}/` | one-time wiring, bootstrap SP, privilege downgrade | wiring/identity logic |
| `scripts/deploy/{bash,pwsh}/` | local deploy/destroy drivers (mirror the workflows) | driver behavior |
| `.github/workflows/_tf-stage.yml` | reusable plan/apply/destroy runner — the single copy of stage-job logic | stage mechanics (blob handoff, roles) |
| `.github/workflows/alz-{deploy,destroy,plan}.yml`, `bootstrap.yml` | orchestration: order, gates, inputs | flow/scenario changes |
| `.github/actions/tf-setup/` | OIDC login → role validation → backend bootstrap → terraform init | setup mechanics |
| `stages/*/env/prod.tfvars` | per-tenant values; subscription IDs here are authoritative | onboarding a tenant |

## Configuration knobs (GitHub repo settings)

Secrets: `AZURE_PLAN_CLIENT_ID`, `AZURE_APPLY_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`; optional `BILLING_SCOPE` (enables subscription creation), `BOOTSTRAP_*` + `GH_ADMIN_TOKEN` (bootstrap workflow only, retire after use).
Variables: `STATE_RG`, `TF_SA_NAME`, `CONTAINER_NAME`, `PRIMARY_LOCATION`, `DEPLOYMENTS_ENABLED` (master gate), optional `APPLY_REQUIRE_ROLE` (reduced-privilege customers, e.g. `Contributor`), optional `SUB_PREFIX` (pre-created subscription naming).
Environment `alz` with required reviewers = the approval gates. Script-side equivalents: `REQUIRED_ROOT_ROLES`, `SUB_PREFIX`, `EMIT_ENV` env vars.

## Common tasks

- **Validate a Terraform change locally** (no Azure access needed): `cd stages/<stage> && terraform init -backend=false && terraform validate && terraform fmt -check`. Set `TF_PLUGIN_CACHE_DIR` to avoid re-downloading providers.
- **Deploy / update / destroy**: dispatch `alz-deploy.yml` / `alz-destroy.yml` (`gh workflow run ...`), or the scripts in `scripts/deploy/`. Updating **is** re-deploying — there is no separate update path.
- **Bump the policy library**: change `ref` in `lib/alz_library_metadata.json`, PR, read the core-stage plan for policy churn. Module pins live in `stages/*/main.tf` (exact versions; Renovate proposes bumps).
- **Check syntax before committing**: `bash -n` every touched `.sh`; PowerShell parser (`[System.Management.Automation.Language.Parser]::ParseFile`) for `.ps1`; `python -c "import yaml; yaml.safe_load(...)"` for workflow YAML; verify README relative links resolve.
- **Watch a dispatched run**: `gh run list --workflow=<wf> --limit 1`, then poll `gh run view <id> --json jobs,status,conclusion`.

## Known traps

- `az role assignment list --scope "/"` under Git Bash on Windows mangles `/` — prefix with `MSYS_NO_PATHCONV=1` (existing scripts do).
- `az ad signed-in-user show` fails for service principals — fall back to `az account show --query user.name` (client id). Existing checks handle this.
- Entra Graph replication races: SP creation right after app creation can 404/400 transiently — retry loops exist in `bootstrap-wiring.sh`; keep them.
- `terraform <cmd> | tail` in CI masks exit codes — always `set -o pipefail` when piping terraform/scripts to `tee`.
- Some tenants/subscriptions have no VM capacity in `westeurope` on quota-backed families; the workload uses `swedencentral` + `Standard_D2als_v6` for that reason.
- GitHub-hosted runner actions: use the Node-24 majors already pinned (`checkout@v7`, `azure/login@v3`, `setup-terraform@v4`); don't downgrade.

## Security rules for agents (all tools)

- Never grant, escalate, or delete Azure role assignments without the human explicitly naming the grant in their request (especially **Owner at root `/`**).
- Never write secrets to files or logs; secret values only flow through `gh secret set` / GitHub secrets / generated-in-config (`random_password`, `tls_private_key`).
- After test cycles, remind the human about standing grants (`downgrade-privileges` script) rather than removing them unprompted.
- Commits: no AI co-author trailers in this repo family.
