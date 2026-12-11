provider "oci" {
  tenancy_ocid        = var.tenancy_ocid
  region              = var.region
  config_file_profile = var.oci_config_profile
}

# Identity resources (policies) must be written in the tenancy's home region.
provider "oci" {
  alias               = "home"
  tenancy_ocid        = var.tenancy_ocid
  region              = var.home_region != "" ? var.home_region : var.region
  config_file_profile = var.oci_config_profile
}

# Cloud Guard only accepts create/update/delete calls in its REPORTING region,
# which can differ from both var.region and the home region.
provider "oci" {
  alias               = "cloudguard"
  tenancy_ocid        = var.tenancy_ocid
  region              = var.cloud_guard_reporting_region != "" ? var.cloud_guard_reporting_region : (var.home_region != "" ? var.home_region : var.region)
  config_file_profile = var.oci_config_profile
}
