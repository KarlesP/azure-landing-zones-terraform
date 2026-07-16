variable "location" {
  description = "Primary region for policy managed identities"
  type        = string
}

variable "architecture_name" {
  description = "ALZ architecture definition to deploy from the library"
  type        = string
  default     = "alz"
}

variable "policy_default_values" {
  description = "Policy default values (e.g. log analytics workspace id from stage 10 management)"
  type        = map(string)
  default     = {}
}
