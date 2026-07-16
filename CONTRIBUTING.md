# Contributing

Thanks for considering a contribution. This repo deploys real tenant-level infrastructure, so the bar is: **every change keeps the gates, the parity, and the validations intact.** The full rulebook lives in [AGENTS.md](AGENTS.md) — it binds humans as much as AI assistants. The short version:

## Ground rules

1. **Never bypass the gates.** No change may make `terraform apply`/`destroy` reachable without the `alz` environment approval (CI) or the per-stage prompt (scripts).
2. **bash ↔ pwsh parity.** A behavior change in `scripts/*/bash/` must land in `scripts/*/pwsh/` in the same PR — same flags, same messages.
3. **Scripts ↔ workflows 1-to-1.** New script flag → matching workflow input, and vice versa. Shared logic goes in `checks/` so error messages cannot drift.
4. **Stage order is a dependency order** (`10_management` before `20_core`) and **state keys are frozen** — don't touch either without a very good reason spelled out in the PR.
5. **Validation before mutation.** If your change needs a new privilege, add its check (see `checks/validate-identity.sh`) before the step that uses it.
6. **Policy changes go in `lib/`**, never by forking the upstream platform library.

## Before you open a PR

Run locally (no Azure access needed):

```bash
# Terraform: every touched stage
terraform -chdir=stages/<stage> init -backend=false && terraform -chdir=stages/<stage> validate && terraform -chdir=stages/<stage> fmt -check

# bash syntax
bash -n <every touched .sh>

# PowerShell syntax
pwsh -c '[System.Management.Automation.Language.Parser]::ParseFile("<file.ps1>", [ref]$null, [ref]$e); $e'

# workflow YAML
python -c "import yaml; yaml.safe_load(open('.github/workflows/<file>.yml'))"
```

PRs touching `stages/**`, `lib/**` or `.github/**` automatically get read-only plans posted by `alz-plan.yml` (when the repo is wired to a tenant); reviewers read those before merging.

## What makes a good PR

- One concern per PR; smallest diff that works.
- Commit messages say **why**, not just what.
- Docs updated in the same PR when behavior changes (README, folder READMEs, AGENTS.md).
- No real tenant IDs, subscription IDs, storage-account names, or tokens anywhere — placeholders only (`00000000-…`, `<your-sa-name>`).

## Questions / ideas

Open an issue with the appropriate template. For security problems, **never** open an issue — see [SECURITY.md](SECURITY.md).
