## What & why

<!-- One concern per PR. What changes, and why — link the issue if one exists. -->

## Checklist

- [ ] `terraform validate` + `fmt -check` pass for every touched stage (`-backend=false`)
- [ ] bash and pwsh mirrors both updated (same flags, same messages) — or change touches neither
- [ ] script flags ↔ workflow inputs still 1-to-1 — or change touches neither
- [ ] approval gates untouched: no path to apply/destroy without the `alz` environment or the local prompt
- [ ] no real tenant/subscription IDs, storage-account names, or secrets — placeholders only
- [ ] docs updated where behavior changed (README / folder READMEs / AGENTS.md)

## Plan impact

<!-- For stages/lib changes: what should reviewers expect in the alz-plan.yml output? "Empty plan", "policy churn on 20_core", etc. -->
