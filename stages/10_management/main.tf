# Stage 10 — management resources (runs FIRST: core policies reference the workspace): Log Analytics, Automation, DCRs and AMA
# policy prerequisites, in the management subscription.

terraform {
  required_version = ">= 1.12"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {}
}

provider "azurerm" {
  features {}
  subscription_id = var.management_subscription_id
}

module "management" {
  source  = "Azure/avm-ptn-alz-management/azurerm"
  version = "0.9.0" # exact pin — Renovate proposes bumps

  location            = var.location
  resource_group_name = var.resource_group_name

  automation_account_name      = var.automation_account_name
  log_analytics_workspace_name = var.log_analytics_workspace_name
}
