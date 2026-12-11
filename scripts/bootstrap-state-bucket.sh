#!/usr/bin/env bash
# One-time bootstrap of the Terraform state bucket in OCI Object Storage.
#
# Creates a private, versioned bucket in the existing compartment and writes
# backend.hcl for `terraform init`. Safe to re-run: it does nothing if the
# bucket already exists.
#
# Requires: OCI CLI configured (~/.oci/config) with rights to manage buckets
# in the compartment, and jq.
#
# Usage:
#   ./scripts/bootstrap-state-bucket.sh [compartment-name] [bucket-name] [region] [profile]
set -euo pipefail

COMPARTMENT_NAME="${1:-fusionmedia}"
BUCKET="${2:-fusionmedia-tfstate}"
REGION="${3:-uk-london-1}"
PROFILE="${4:-DEFAULT}"

oci_() { oci --profile "$PROFILE" --region "$REGION" "$@"; }

command -v oci >/dev/null || { echo "OCI CLI not found" >&2; exit 1; }
command -v jq  >/dev/null || { echo "jq not found" >&2; exit 1; }

TENANCY_OCID="$(awk -v p="[$PROFILE]" '$0==p{f=1;next} /^\[/{f=0} f && /^tenancy *=/{sub(/^tenancy *= */,"");print;exit}' ~/.oci/config)"
[ -n "$TENANCY_OCID" ] || { echo "Could not read tenancy from ~/.oci/config profile $PROFILE" >&2; exit 1; }

COMPARTMENT_OCID="$(oci_ iam compartment list --compartment-id "$TENANCY_OCID" \
  --name "$COMPARTMENT_NAME" --lifecycle-state ACTIVE --all | jq -r '.data[0].id // empty')"
[ -n "$COMPARTMENT_OCID" ] || { echo "Compartment '$COMPARTMENT_NAME' not found under the root compartment" >&2; exit 1; }

NAMESPACE="$(oci_ os ns get | jq -r .data)"

if oci_ os bucket get --namespace-name "$NAMESPACE" --bucket-name "$BUCKET" >/dev/null 2>&1; then
  echo "Bucket $BUCKET already exists, leaving it as is."
else
  echo "Creating private, versioned bucket $BUCKET in $COMPARTMENT_NAME ($REGION)..."
  oci_ os bucket create \
    --namespace-name "$NAMESPACE" \
    --compartment-id "$COMPARTMENT_OCID" \
    --name "$BUCKET" \
    --public-access-type NoPublicAccess \
    --storage-tier Standard \
    --versioning Enabled \
    --freeform-tags '{"project":"fusionmedia","purpose":"terraform-state"}' >/dev/null
fi

if [ -f backend.hcl ]; then
  echo "backend.hcl already exists, not overwriting."
else
  cat > backend.hcl <<EOF
bucket              = "$BUCKET"
namespace           = "$NAMESPACE"
key                 = "fusionmedia/vm/terraform.tfstate"
region              = "$REGION"
auth                = "APIKey"
config_file_profile = "$PROFILE"
EOF
  echo "Wrote backend.hcl (git-ignored)."
fi

echo
echo "Namespace : $NAMESPACE"
echo "Bucket    : $BUCKET"
echo "Next      : terraform init -backend-config=backend.hcl"
