# Stage 20 — core platform: management group hierarchy + Azure Policy,
# from the official ALZ library via the AVM pattern module.

terraform {
  required_version = ">= 1.12"

  required_providers {
    alz = {
      source  = "azure/alz"
      version = "~> 0.21"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.4"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {}
}

provider "azurerm" {
  features {}
}

provider "azapi" {}

# Policy/architecture definitions: our custom library (repo /lib), which
# declares the versioned platform/alz library as its dependency — bump the
# platform version in lib/alz_library_metadata.json, never fork upstream.
provider "alz" {
  library_references = [
    {
      custom_url = "${path.root}/../../lib"
    }
  ]
}

data "azurerm_client_config" "current" {}

module "alz_core" {
  source  = "Azure/avm-ptn-alz/azurerm"
  version = "0.21.0" # exact pin — Renovate proposes bumps

  architecture_name  = var.architecture_name
  parent_resource_id = data.azurerm_client_config.current.tenant_id
  location           = var.location

  # Stage 10 management runs first, so the workspace reference resolves on pass one
  policy_default_values = var.policy_default_values
}
