output "compartment_id" {
  description = "OCID of the fusionmedia compartment."
  value       = local.compartment_id
}

output "public_ip" {
  description = "Reserved public IP of the VM (stable across rebuilds)."
  value       = oci_core_public_ip.vm.ip_address
}

output "private_ip" {
  description = "Private IP of the VM."
  value       = oci_core_instance.vm.private_ip
}

output "ssh_command" {
  description = "SSH command for the admin user."
  value       = "ssh ${var.admin_username}@${oci_core_public_ip.vm.ip_address}"
}

output "instance_id" {
  description = "OCID of the VM."
  value       = oci_core_instance.vm.id
}

output "image_id" {
  description = "Image OCID the VM was launched from."
  value       = local.image_id
}

output "boot_volume_kms_key_id" {
  description = "OCID of the customer-managed key that encrypts the boot volume."
  value       = oci_kms_key.boot.id
}

output "object_storage_namespace" {
  description = "Tenancy Object Storage namespace (needed for backend.hcl)."
  value       = data.oci_objectstorage_namespace.ns.namespace
}
