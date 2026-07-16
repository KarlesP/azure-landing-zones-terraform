# checks — read-only guards

Nothing in this folder mutates Azure or GitHub (single exception noted below). Safe to run anywhere, anytime; both CI and the local drivers call them before anything privileged happens.

| Check | Used by | Answers |
|---|---|---|
| [`alz-preflight.sh`](alz-preflight.sh) / [`.ps1`](alz-preflight.ps1) | humans, `alz-deploy.yml` preflight job, local drivers | "Can this tenant do a greenfield ALZ bootstrap?" — ends `VERDICT: POSSIBLE` or `BLOCKED`, every ❌ names its fix |
| [`validate-identity.sh`](validate-identity.sh) | every CI plan/apply/destroy job (via [`tf-setup`](../.github/actions/tf-setup/action.yml)), destroy scripts, bootstrap | "Does the *acting* identity hold the required root-scope role, and is the state backend reachable?" — fails in seconds, before Terraform runs |
| [`alz-subscriptions.sh`](alz-subscriptions.sh) | `alz-deploy.yml` preflight job, local deploy driver | "Do the 4 platform subscriptions exist?" — finds by display name; **the exception:** creates missing ones *only* when `BILLING_SCOPE` is set, otherwise reports and falls back to the current subscription |

## Examples

```bash
checks/alz-preflight.sh
checks/validate-identity.sh --require-role "Owner,User Access Administrator" \
    --storage-account stalztf001 --container tfstate
SUB_PREFIX=contoso checks/alz-subscriptions.sh          # look for contoso-management etc.
```

Exit codes are the failure count — `0` means proceed.
