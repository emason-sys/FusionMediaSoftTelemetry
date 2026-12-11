############################################
# Service policies (tenancy level, scoped to the compartment)
############################################

locals {
  policy_statements = concat(
    [
      # Block Volume service may use ONLY the boot-volume key.
      "Allow service blockstorage to use keys in compartment id ${local.compartment_id} where target.key.id = '${oci_kms_key.boot.id}'",
    ],
    var.enable_vulnerability_scanning ? [
      "Allow service vulnerability-scanning-service to manage instances in compartment id ${local.compartment_id}",
      "Allow service vulnerability-scanning-service to read compartments in compartment id ${local.compartment_id}",
      "Allow service vulnerability-scanning-service to read vnics in compartment id ${local.compartment_id}",
      "Allow service vulnerability-scanning-service to read vnic-attachments in compartment id ${local.compartment_id}",
    ] : [],
  )
}

resource "oci_identity_policy" "services" {
  provider = oci.home

  compartment_id = var.tenancy_ocid
  name           = "${var.name_prefix}-service-policy"
  description    = "Service permissions for the ${var.compartment_name} VM (managed by Terraform)"
  statements     = local.policy_statements
  freeform_tags  = local.tags
}

# IAM changes take a short time to propagate before the instance is created
# with the customer-managed key.
resource "time_sleep" "iam_propagation" {
  depends_on      = [oci_identity_policy.services]
  create_duration = "60s"
}
