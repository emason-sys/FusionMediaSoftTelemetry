############################################
# Tenancy / provider
############################################
variable "tenancy_ocid" {
  description = "OCID of the OCI tenancy (Profile > Tenancy in the Console)."
  type        = string
}

variable "region" {
  description = "Region to deploy into. UK South (London) is uk-london-1."
  type        = string
  default     = "uk-london-1"
}

variable "home_region" {
  description = "Tenancy home region, used for IAM policies. Leave empty if it is the same as var.region."
  type        = string
  default     = ""
}

variable "oci_config_profile" {
  description = "Profile in ~/.oci/config used for authentication."
  type        = string
  default     = "DEFAULT"
}

variable "compartment_name" {
  description = "Name of the EXISTING compartment directly under the root compartment that will hold every resource. It is looked up, never created."
  type        = string
  default     = "fusionmedia"
}

variable "name_prefix" {
  description = "Prefix used for display names."
  type        = string
  default     = "fusionmedia"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name_prefix))
    error_message = "name_prefix must be 2-21 chars: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "freeform_tags" {
  description = "Extra freeform tags applied to every taggable resource."
  type        = map(string)
  default     = {}
}

############################################
# Network
############################################
variable "vcn_cidr" {
  description = "CIDR block of the dedicated VCN."
  type        = string
  default     = "10.60.0.0/24"
}

variable "subnet_cidr" {
  description = "CIDR block of the public subnet that hosts the VM."
  type        = string
  default     = "10.60.0.0/28"
}

variable "ssh_allowed_cidrs" {
  description = "CIDRs allowed to reach SSH (TCP 22). Defaults to anywhere because the external party connects from changing IPs; tighten this as soon as stable ranges are known (see README)."
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.ssh_allowed_cidrs) > 0 && alltrue([for c in var.ssh_allowed_cidrs : can(cidrnetmask(c))])
    error_message = "ssh_allowed_cidrs must contain at least one valid IPv4 CIDR."
  }
}

variable "app_tcp_ports" {
  description = "Extra inbound TCP ports to open (for example [443]). Closed by default; open only when the external party asks."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for p in var.app_tcp_ports : p >= 1 && p <= 65535 && p != 22])
    error_message = "app_tcp_ports must be 1-65535 and must not include 22 (SSH is managed separately)."
  }
}

variable "app_allowed_cidrs" {
  description = "CIDRs allowed to reach app_tcp_ports."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "egress_tcp_ports" {
  description = "Outbound TCP ports the VM may use to reach the internet. 80/443 cover apt, snap and most APIs."
  type        = list(number)
  default     = [80, 443]
}

variable "egress_allow_all" {
  description = "Set true to allow all outbound traffic (less secure). Use only if the external party needs arbitrary outbound access."
  type        = bool
  default     = false
}

############################################
# Compute
############################################
variable "availability_domain_number" {
  description = "Availability domain number (1-based). AD1 = 1."
  type        = number
  default     = 1
}

variable "instance_shape" {
  description = "Compute shape."
  type        = string
  default     = "VM.Standard.E5.Flex"
}

variable "instance_ocpus" {
  description = "OCPUs for the flex shape."
  type        = number
  default     = 2
}

variable "instance_memory_gbs" {
  description = "Memory (GB) for the flex shape."
  type        = number
  default     = 8
}

variable "boot_volume_size_gbs" {
  description = "Boot volume size in GB."
  type        = number
  default     = 50
}

variable "boot_volume_vpus_per_gb" {
  description = "Boot volume performance: 10 = Balanced, 20 = Higher Performance."
  type        = number
  default     = 10
}

variable "image_ocid" {
  description = "Optional image OCID override. When empty, the latest Canonical Ubuntu 24.04 platform image for the shape is used."
  type        = string
  default     = ""
}

variable "enable_shielded_instance" {
  description = "Enable Shielded Instance (Secure Boot, Measured Boot, vTPM)."
  type        = bool
  default     = true
}

variable "hostname" {
  description = "Hostname / DNS label of the VM."
  type        = string
  default     = "fmvm01"
}

variable "admin_username" {
  description = "Login user created by cloud-init. The default 'ubuntu' user is not created."
  type        = string
  default     = "fmadmin"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,30}$", var.admin_username)) && !contains(["root", "ubuntu", "opc"], var.admin_username)
    error_message = "admin_username must be a valid Linux user name and not root, ubuntu or opc."
  }
}

variable "ssh_public_keys" {
  description = "SSH public keys authorised for admin_username. Put Eric's key here for testing; replace with the external party's key at handover (see docs/HANDOVER.md). Supply via terraform.tfvars, never commit it."
  type        = list(string)

  validation {
    condition     = length(var.ssh_public_keys) > 0 && alltrue([for k in var.ssh_public_keys : can(regex("^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ", trimspace(k)))])
    error_message = "Provide at least one OpenSSH public key (ssh-ed25519 recommended)."
  }
}

variable "timezone" {
  description = "Timezone configured on the VM."
  type        = string
  default     = "Europe/London"
}

variable "auto_reboot_after_upgrades" {
  description = "Allow unattended-upgrades to reboot automatically when a patch (e.g. kernel) requires it."
  type        = bool
  default     = true
}

variable "auto_reboot_time" {
  description = "Local time for automatic reboots (HH:MM)."
  type        = string
  default     = "04:00"
}

############################################
# Encryption
############################################
variable "kms_key_protection_mode" {
  description = "Vault key protection mode: HSM (recommended) or SOFTWARE."
  type        = string
  default     = "HSM"

  validation {
    condition     = contains(["HSM", "SOFTWARE"], var.kms_key_protection_mode)
    error_message = "kms_key_protection_mode must be HSM or SOFTWARE."
  }
}

############################################
# Security services / monitoring
############################################
variable "create_cloud_guard_target" {
  description = "Create a Cloud Guard target for the compartment. Cloud Guard must already be enabled in the tenancy (one-time Console step, see README)."
  type        = bool
  default     = true
}

variable "cloud_guard_reporting_region" {
  description = "Cloud Guard reporting region (Cloud Guard > Settings). Cloud Guard writes only work there. Empty = home_region, or region if that is empty too."
  type        = string
  default     = ""
}

variable "enable_vulnerability_scanning" {
  description = "Create a host scan recipe and target for the compartment."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Enable VCN flow logs on the subnet."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "Retention for flow logs, in days (multiple of 30, max 180)."
  type        = number
  default     = 90

  validation {
    condition     = var.log_retention_days % 30 == 0 && var.log_retention_days >= 30 && var.log_retention_days <= 180
    error_message = "log_retention_days must be 30, 60, 90, 120, 150 or 180."
  }
}

variable "budget_amount" {
  description = "Monthly budget for the compartment, in the tenancy's billing currency. Set 0 to skip creating a budget."
  type        = number
  default     = 75
}

variable "budget_alert_emails" {
  description = "Email addresses notified by budget alerts. Empty = budget without alert rules."
  type        = list(string)
  default     = []
}
