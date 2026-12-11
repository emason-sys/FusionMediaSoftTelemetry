############################################
# Lookups
############################################

# The compartment already exists (created by Eric under the root compartment).
data "oci_identity_compartments" "target" {
  compartment_id = var.tenancy_ocid
  name           = var.compartment_name
  state          = "ACTIVE"
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.tenancy_ocid
}

# Latest Canonical Ubuntu 24.04 (non-minimal, x86_64) platform image for the shape.
data "oci_core_images" "ubuntu_2404" {
  compartment_id           = local.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = var.instance_shape
  state                    = "AVAILABLE"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"

  filter {
    name   = "display_name"
    values = ["^Canonical-Ubuntu-24\\.04-[0-9]{4}\\.[0-9]{2}\\.[0-9]{2}-[0-9]+$"]
    regex  = true
  }
}

locals {
  compartment_id = one(data.oci_identity_compartments.target.compartments[*].id)

  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[var.availability_domain_number - 1].name

  image_id = var.image_ocid != "" ? var.image_ocid : data.oci_core_images.ubuntu_2404.images[0].id

  tags = merge({
    "project"    = var.name_prefix
    "managed-by" = "terraform"
  }, var.freeform_tags)
}

check "compartment_found" {
  assert {
    condition     = length(data.oci_identity_compartments.target.compartments) == 1
    error_message = "Expected exactly one ACTIVE compartment named '${var.compartment_name}' directly under the root compartment."
  }
}
