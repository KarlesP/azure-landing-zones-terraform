# scripts/bootstrap — one-time tenant wiring

Everything here runs **once per tenant**, needs elevated rights, and is designed so those rights do **not** stay elevated: bootstrap → deploy → [downgrade](#downgrade-after-the-greenfield-deploy).

Pick your file by OS — **Linux/macOS: `bash/`, Windows: `pwsh/`** (bash also works on Windows via Git Bash) — and check the *Run as* + *Required access* columns before running:

| Script | Linux/macOS | Windows | Run as | Required access | Creates |
|---|---|---|---|---|---|
| `bootstrap-wiring` | [`bash/bootstrap-wiring.sh`](bash/bootstrap-wiring.sh) | Git Bash (bash-only), or dispatch `bootstrap.yml` | **your user account**, or the bootstrap SP via `bootstrap.yml` | **Owner or UAA at root `/`** ([elevate access](https://learn.microsoft.com/azure/role-based-access-control/elevate-access-global-admin) first) + Entra app-creation rights. **`--verify-only`: plain `az login` is enough** | plan/apply identities, roles, fed creds, repo secrets/vars, `alz` environment |
| `bootstrap-sp` | [`bash/bootstrap-sp.sh`](bash/bootstrap-sp.sh) | [`pwsh/bootstrap-sp.ps1`](pwsh/bootstrap-sp.ps1) | **your user account only** — the script refuses SP logins (admin consent needs a human GA) | **Global Administrator** of the target tenant + root `/` access | temporary bootstrap SP + `BOOTSTRAP_*` secrets for the workflow path |
| `downgrade-privileges` | [`bash/downgrade-privileges.sh`](bash/downgrade-privileges.sh) | [`pwsh/downgrade-privileges.ps1`](pwsh/downgrade-privileges.ps1) | **your user account** (`--drop-own-root` requires a signed-in user) | **Owner or UAA at root `/`** — removing role assignments needs `roleAssignments/delete` | nothing — *removes* rights, see below |

All three also need `gh auth login` (they write or delete repo secrets). Every script validates login + roles **before** its first mutating command.

## Three trust levels — pick what your org is comfortable with

### 1. Full automation (fastest)

You (or the bootstrap SP) hold root access; the scripts create everything:

```bash
az login && gh auth login
./bash/bootstrap-wiring.sh
```

### 2. Workflow-driven (customer tenants)

A GA runs `bootstrap-sp.sh` once, then the `bootstrap.yml` workflow does the wiring with the temporary SP. Retire it afterwards (`--retire-bootstrap`).

### 3. Manual creation, script verifies — **no Global Administrator, no elevated script execution**

For customers who will not run third-party code with elevated rights: create the resources **by hand** (portal or your own CLI), then run the script in verify-only mode — it creates *nothing* in Azure, checks every piece, and only writes the GitHub configuration:

```bash
az login          # plain Reader-level login is enough
gh auth login
./bash/bootstrap-wiring.sh --verify-only
```

Every missing piece is reported with the exact portal path or CLI command; nothing is written to GitHub until all checks pass.

**Manual creation checklist** (what `--verify-only` expects):

1. **Two App registrations** (Entra ID → App registrations → New):
   - `gh-alz-plan` and `gh-alz-apply` (names overridable via `PLAN_APP_NAME`/`APPLY_APP_NAME`), each with a service principal (Enterprise application).
2. **Federated credentials** (each app → Certificates & secrets → Federated credentials → *GitHub Actions deploying Azure resources*):
   - plan app — `gh-main`, subject `repo:<owner>/<repo>:ref:refs/heads/main`
   - plan app — `gh-pr`, subject `repo:<owner>/<repo>:pull_request`
   - apply app — `gh-env-alz`, subject `repo:<owner>/<repo>:environment:alz`
3. **Role assignments** (scope → Access control (IAM) → Add):
   - plan SP — **Reader** at root `/` (or at your platform management group if root is off-limits — adjust drift/plan expectations accordingly)
   - plan SP — **Contributor** on the state resource group
   - apply SP — **Owner** at root `/` for the greenfield deploy (narrow it afterwards — see below), or Owner at your pre-created platform management group if the MG tree is also built by hand
4. **Platform subscriptions and/or management groups** created by hand are fine — the deploy's subscription check ([`checks/alz-subscriptions.sh`](../../checks/alz-subscriptions.sh)) finds subscriptions by display name and never creates unless `BILLING_SCOPE` is set, and the core stage adopts an existing MG tree via Terraform state on first apply (review the plan carefully in brownfield).

## Downgrade after the greenfield deploy

Elevated rights are for bootstrap, not for life:

```bash
./bash/downgrade-privileges.sh --narrow-apply            # apply SP: Owner '/' -> Owner at MG 'alz'
./bash/downgrade-privileges.sh --retire-bootstrap        # delete bootstrap SP + BOOTSTRAP_* secrets
./bash/downgrade-privileges.sh --drop-own-root           # remove YOUR Owner/UAA at '/'
```

(PowerShell: `./pwsh/downgrade-privileges.ps1 -NarrowApply -RetireBootstrap -DropOwnRoot`.)

- Narrowing grants the new scope **before** removing the wide one — no gap.
- After narrowing, day-2 changes inside the ALZ tree keep working; creating *new top-level* management groups or root-scope role assignments needs a temporary re-grant (the script prints the command).
- Run with no flags to see the menu without changing anything.
