location = "westeurope"

# Greenfield defaults: official ALZ architecture and current library release.
# Brownfield: point architecture_name at your own *.alz_architecture_definition
# in a custom library reference instead.
architecture_name = "alz"

# Stage 10 management (deployed first) provides this workspace; the value is a
# JSON object per the module's policy_default_values contract)
policy_default_values = {
  log_analytics_workspace_id = "{\"value\":\"/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-alz-management/providers/Microsoft.OperationalInsights/workspaces/law-alz-management\"}"
}
