variable "management_subscription_id" {
  description = "Subscription for the management resources"
  type        = string
}

variable "location" {
  description = "Region for management resources"
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for management resources"
  type        = string
  default     = "rg-alz-management"
}

variable "automation_account_name" {
  description = "Automation account name"
  type        = string
  default     = "aa-alz-management"
}

variable "log_analytics_workspace_name" {
  description = "Log Analytics workspace name"
  type        = string
  default     = "law-alz-management"
}

