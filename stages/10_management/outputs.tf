output "log_analytics_workspace_id" {
  description = "Consumed by stage 20 core policy_default_values (management deploys first)"
  value       = module.management.log_analytics_workspace.id
}
