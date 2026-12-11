############################################
# Ubuntu 24.04 VM: Shielded, IMDSv2 only, CMK boot volume, in-transit encryption
############################################

resource "oci_core_instance" "vm" {
  compartment_id      = local.compartment_id
  availability_domain = local.availability_domain
  display_name        = "${var.name_prefix}-vm"
  shape               = var.instance_shape
  freeform_tags       = local.tags

  # Encrypt data between the instance and its paravirtualized boot volume.
  is_pv_encryption_in_transit_enabled = true

  shape_config {
    ocpus         = var.instance_ocpus
    memory_in_gbs = var.instance_memory_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = local.image_id
    boot_volume_size_in_gbs = var.boot_volume_size_gbs
    boot_volume_vpus_per_gb = var.boot_volume_vpus_per_gb
    kms_key_id              = oci_kms_key.boot.id
  }

  create_vnic_details {
    subnet_id                 = oci_core_subnet.public.id
    nsg_ids                   = [oci_core_network_security_group.vm.id]
    assign_public_ip          = "false" # the reserved public IP is attached below
    assign_private_dns_record = true
    hostname_label            = var.hostname
    display_name              = "${var.name_prefix}-vm-vnic"
  }

  launch_options {
    network_type                        = "PARAVIRTUALIZED"
    is_pv_encryption_in_transit_enabled = true
  }

  # IMDSv2 only: the legacy v1 metadata endpoints are disabled.
  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  dynamic "platform_config" {
    for_each = var.enable_shielded_instance ? [1] : []
    content {
      type                               = "AMD_VM"
      is_secure_boot_enabled             = true
      is_measured_boot_enabled           = true
      is_trusted_platform_module_enabled = true
    }
  }

  availability_config {
    is_live_migration_preferred = true
    recovery_action             = "RESTORE_INSTANCE"
  }

  agent_config {
    is_management_disabled = false
    is_monitoring_disabled = false

    plugins_config {
      name          = "Vulnerability Scanning"
      desired_state = var.enable_vulnerability_scanning ? "ENABLED" : "DISABLED"
    }
    plugins_config {
      name          = "Compute Instance Monitoring"
      desired_state = "ENABLED"
    }
    plugins_config {
      # Not usable: the external party has no OCI IAM access.
      name          = "Bastion"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Compute Instance Run Command"
      desired_state = "DISABLED"
    }
  }

  # Keys are delivered only through cloud-init to the admin user; the default
  # 'ubuntu' user is never created, so no ssh_authorized_keys metadata is set.
  metadata = {
    user_data = base64encode(templatefile("${path.module}/cloud-init/cloud-init.yaml.tftpl", {
      admin_username             = var.admin_username
      ssh_public_keys            = [for k in var.ssh_public_keys : trimspace(k)]
      app_tcp_ports              = var.app_tcp_ports
      hostname                   = var.hostname
      timezone                   = var.timezone
      auto_reboot_after_upgrades = var.auto_reboot_after_upgrades
      auto_reboot_time           = var.auto_reboot_time
    }))
  }

  preserve_boot_volume = false

  lifecycle {
    # cloud-init runs only on first boot, and a newer Ubuntu image would force
    # a rebuild. Neither should silently replace a VM that the external party
    # owns. To rebuild deliberately (e.g. at key handover) use:
    #   terraform apply -replace=oci_core_instance.vm
    ignore_changes = [
      metadata,
      source_details[0].source_id,
    ]
  }

  depends_on = [time_sleep.iam_propagation]
}

# Look up the VM's primary private IP so the reserved public IP can be attached.
data "oci_core_vnic_attachments" "vm" {
  compartment_id = local.compartment_id
  instance_id    = oci_core_instance.vm.id
}

data "oci_core_private_ips" "vm" {
  vnic_id = data.oci_core_vnic_attachments.vm.vnic_attachments[0].vnic_id
}

# Reserved public IP: survives instance rebuilds, so the external party's
# address never changes.
resource "oci_core_public_ip" "vm" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-vm-public-ip"
  lifetime       = "RESERVED"
  private_ip_id  = [for ip in data.oci_core_private_ips.vm.private_ips : ip.id if ip.is_primary][0]
  freeform_tags  = local.tags

  lifecycle {
    prevent_destroy = true
  }
}
