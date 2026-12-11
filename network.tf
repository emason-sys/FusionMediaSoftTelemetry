############################################
# Dedicated VCN, public subnet, IGW, routing
############################################

resource "oci_core_vcn" "this" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-vcn"
  cidr_blocks    = [var.vcn_cidr]
  dns_label      = substr(replace(var.name_prefix, "-", ""), 0, 15)
  freeform_tags  = local.tags
}

resource "oci_core_internet_gateway" "this" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-igw"
  enabled        = true
  freeform_tags  = local.tags
}

resource "oci_core_route_table" "public" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-public-rt"
  freeform_tags  = local.tags

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.this.id
    description       = "Default route to the internet gateway"
  }
}

# Strip every rule from the VCN's default security list. All filtering is
# done by the NSG attached to the VM's VNIC, which is easier to audit.
resource "oci_core_default_security_list" "locked" {
  manage_default_resource_id = oci_core_vcn.this.default_security_list_id
  display_name               = "${var.name_prefix}-default-sl-empty"
  freeform_tags              = local.tags
}

resource "oci_core_subnet" "public" {
  compartment_id             = local.compartment_id
  vcn_id                     = oci_core_vcn.this.id
  display_name               = "${var.name_prefix}-public-subnet"
  cidr_block                 = var.subnet_cidr
  dns_label                  = "pub"
  route_table_id             = oci_core_route_table.public.id
  security_list_ids          = [oci_core_vcn.this.default_security_list_id]
  prohibit_public_ip_on_vnic = false
  freeform_tags              = local.tags

  depends_on = [oci_core_default_security_list.locked]
}

############################################
# Network Security Group (the only firewall in front of the VM)
############################################

resource "oci_core_network_security_group" "vm" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-vm-nsg"
  freeform_tags  = local.tags
}

resource "oci_core_network_security_group_security_rule" "ssh_in" {
  for_each = toset(var.ssh_allowed_cidrs)

  network_security_group_id = oci_core_network_security_group.vm.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = each.value
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "SSH from ${each.value}"

  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}

resource "oci_core_network_security_group_security_rule" "app_in" {
  for_each = { for pair in setproduct(var.app_tcp_ports, var.app_allowed_cidrs) : "${pair[0]}-${pair[1]}" => pair }

  network_security_group_id = oci_core_network_security_group.vm.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = each.value[1]
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "App TCP ${each.value[0]} from ${each.value[1]}"

  tcp_options {
    destination_port_range {
      min = each.value[0]
      max = each.value[0]
    }
  }
}

# Path MTU discovery (ICMP type 3 code 4), as in OCI's default rules.
resource "oci_core_network_security_group_security_rule" "icmp_pmtu_in" {
  network_security_group_id = oci_core_network_security_group.vm.id
  direction                 = "INGRESS"
  protocol                  = "1"
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "ICMP fragmentation needed (path MTU discovery)"

  icmp_options {
    type = 3
    code = 4
  }
}

resource "oci_core_network_security_group_security_rule" "egress_tcp" {
  for_each = var.egress_allow_all ? toset([]) : toset([for p in var.egress_tcp_ports : tostring(p)])

  network_security_group_id = oci_core_network_security_group.vm.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
  stateless                 = false
  description               = "Outbound TCP ${each.value}"

  tcp_options {
    destination_port_range {
      min = tonumber(each.value)
      max = tonumber(each.value)
    }
  }
}

# OCI link-local services: instance metadata (IMDSv2), VCN DNS resolver and NTP.
resource "oci_core_network_security_group_security_rule" "egress_link_local" {
  count = var.egress_allow_all ? 0 : 1

  network_security_group_id = oci_core_network_security_group.vm.id
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "169.254.0.0/16"
  destination_type          = "CIDR_BLOCK"
  stateless                 = false
  description               = "OCI metadata, DNS and NTP (link-local)"
}

resource "oci_core_network_security_group_security_rule" "egress_all" {
  count = var.egress_allow_all ? 1 : 0

  network_security_group_id = oci_core_network_security_group.vm.id
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
  stateless                 = false
  description               = "All outbound traffic (egress_allow_all = true)"
}
