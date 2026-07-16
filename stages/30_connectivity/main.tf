# Stage 30 — connectivity (optional): hub-and-spoke hub network in the
# connectivity subscription. Virtual WAN and NVA topologies are deliberate
# later additions — swap the module, keep the stage contract.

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
  subscription_id = var.connectivity_subscription_id
}

resource "azurerm_resource_group" "connectivity" {
  name     = var.resource_group_name
  location = var.location
}

module "hub" {
  source  = "Azure/avm-ptn-hubnetworking/azurerm"
  version = "0.13.2" # exact pin — Renovate proposes bumps

  hub_virtual_networks = {
    hub = {
      name          = var.hub_vnet_name
      address_space = var.hub_address_space
      location      = var.location
      parent_id     = azurerm_resource_group.connectivity.id
    }
  }
}
