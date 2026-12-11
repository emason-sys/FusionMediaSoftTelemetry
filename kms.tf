############################################
# Vault + customer-managed key for the boot volume
############################################

resource "oci_kms_vault" "this" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-vault"
  vault_type     = "DEFAULT"
  freeform_tags  = local.tags

  # Deleting a vault schedules deletion (7-30 days) and makes every key in it
  # unusable, which would make the boot volume unreadable.
  lifecycle {
    prevent_destroy = true
  }
}

resource "oci_kms_key" "boot" {
  compartment_id      = local.compartment_id
  display_name        = "${var.name_prefix}-boot-volume-key"
  management_endpoint = oci_kms_vault.this.management_endpoint
  protection_mode     = var.kms_key_protection_mode
  freeform_tags       = local.tags

  key_shape {
    algorithm = "AES"
    length    = 32 # bytes = AES-256
  }

  lifecycle {
    prevent_destroy = true
  }
}
