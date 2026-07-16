# E2E workload: VM + SQL database consuming the public iac-tf-azure module mirror via
# git tags — proves the platform hosts real workloads. Credentials are
# generated in-config (tls/random) so the workflow needs no extra secrets;
# they live in the remote state, which is acceptable for a disposable E2E
# workload but NOT the pattern for production (use Key Vault there).

terraform {
  required_version = ">= 1.12"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {}
}

provider "azurerm" {
  features {}
}

locals {
  location = "swedencentral" # region with both quota and capacity for the VM SKU
  vm_size  = "Standard_D2als_v6"
  tags     = { purpose = "alz-e2e", ttl = "delete-me" }
}

resource "tls_private_key" "vm" {
  algorithm = "ED25519"
}

resource "random_password" "sql" {
  length  = 24
  special = true
}

resource "azurerm_resource_group" "workload" {
  name     = "rg-alz-e2e-workload"
  location = local.location
  tags     = local.tags
}

resource "azurerm_virtual_network" "workload" {
  name                = "vnet-alz-e2e"
  resource_group_name = azurerm_resource_group.workload.name
  location            = local.location
  address_space       = ["10.50.0.0/24"]
  tags                = local.tags
}

resource "azurerm_subnet" "workload" {
  name                 = "snet-workload"
  resource_group_name  = azurerm_resource_group.workload.name
  virtual_network_name = azurerm_virtual_network.workload.name
  address_prefixes     = ["10.50.0.0/26"]
}

module "vm" {
  source = "git::https://github.com/KarlesP/iac-tf-azure.git//modules/linux_vm?ref=linux_vm/v1.0.0"

  name                 = "vm-alz-e2e"
  location             = local.location
  resource_group_name  = azurerm_resource_group.workload.name
  subnet_id            = azurerm_subnet.workload.id
  size                 = local.vm_size
  admin_ssh_public_key = tls_private_key.vm.public_key_openssh
  tags                 = local.tags
}

module "sql" {
  source = "git::https://github.com/KarlesP/iac-tf-azure.git//modules/sql_server?ref=sql_server/v1.0.0"

  name                         = "sql-alz-e2e-${substr(md5(azurerm_resource_group.workload.id), 0, 8)}"
  location                     = local.location
  resource_group_name          = azurerm_resource_group.workload.name
  administrator_login          = "sqladminuser"
  administrator_login_password = random_password.sql.result
  database_name                = "e2edb"
  sku_name                     = "Basic"
  max_size_gb                  = 2
  tags                         = local.tags
}

output "vm_id" {
  value = module.vm.id
}

output "sql_database_id" {
  value = module.sql.database_id
}
