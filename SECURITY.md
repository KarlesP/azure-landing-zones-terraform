# Security Policy

## Reporting a vulnerability

**Do not open a public issue for security problems.** Use [GitHub private vulnerability reporting](https://github.com/KarlesP/azure-landing-zones-terraform/security/advisories/new) — it reaches the maintainer privately.

Especially report:

- anything that could leak credentials or state contents (Terraform state can embed sensitive values),
- a path that bypasses the approval gates (`alz` environment / per-stage prompts),
- a way for the plan identity to mutate Azure, or for workflows to run without `DEPLOYMENTS_ENABLED`.

You can expect an acknowledgement within a week. Please include reproduction steps and affected files; do **not** include real tenant IDs, subscription IDs, or tokens in the report.

## Scope notes for users

- This repo ships **no credentials**. All Azure access is OIDC-federated to identities *you* create; secret-based auth exists only in the optional, temporary bootstrap path and should be retired after wiring (`scripts/bootstrap/*/downgrade-privileges.*`).
- The apply identity requires **Owner at tenant root `/`** — treat the GitHub environment `alz` (its only federation subject) as production-critical: require reviewers, restrict who can approve.
- Plan files are staged as blobs in **your** storage account and deleted after apply; never re-route them through artifacts or third-party storage.
- Keep module and policy-library pins exact; review release notes before bumping (see README → Day-2 & upgrades).
