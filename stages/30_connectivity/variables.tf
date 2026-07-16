variable "connectivity_subscription_id" {
  description = "Subscription for the connectivity resources"
  type        = string
}

variable "location" {
  description = "Region for the hub network"
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for connectivity resources"
  type        = string
  default     = "rg-alz-connectivity"
}

variable "hub_vnet_name" {
  description = "Hub virtual network name"
  type        = string
  default     = "vnet-hub"
}

variable "hub_address_space" {
  description = "Hub virtual network address space"
  type        = list(string)
  default     = ["10.100.0.0/16"]
}

