terraform {
  # 1.12+ is required for the native "oci" state backend.
  required_version = ">= 1.12.0"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 7.0.0, < 10.0.0"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.9.0"
    }
  }

  # Native OCI Object Storage backend. Values are supplied at init time with
  #   terraform init -backend-config=backend.hcl
  # See backend.hcl.example and README.md ("Remote state").
  backend "oci" {}
}
