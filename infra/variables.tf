variable "installation_id" {
  type        = string
  description = "Short unique name for this installation. It is part of every resource name."
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,19}$", var.installation_id))
    error_message = "Use 3 to 20 lowercase letters and digits, starting with a letter."
  }
}

variable "region" {
  type    = string
  default = "ams3"
}

variable "droplet_size" {
  type    = string
  default = "s-1vcpu-2gb"
}

variable "owner_approved_size" {
  type    = string
  default = ""
}

variable "owner_public_keys" {
  type = list(string)
  validation {
    condition     = length(var.owner_public_keys) > 0 && alltrue([for key in var.owner_public_keys : can(regex("^ssh-ed25519 [A-Za-z0-9+/=]+( [^\r\n]*)?$", key))])
    error_message = "Provide at least one existing, single-line Ed25519 public key."
  }
}

variable "public_sensor_ports" {
  type    = set(string)
  default = []

  validation {
    condition     = alltrue([for port in var.public_sensor_ports : contains(["22", "80", "1433", "3306", "3389", "6379"], port)])
    error_message = "Public ingress may contain only supported TCP sensor ports."
  }
}
