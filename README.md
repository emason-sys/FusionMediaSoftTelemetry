# FusionMedia: secure OCI VM (Terraform)

Terraform for a hardened Ubuntu 24.04 VM in Oracle Cloud Infrastructure (UK South, London), built for an
external party who will own and operate the VM over SSH but has **no OCI Console or IAM access**.

## What gets built

| Area | Resources | Notes |
|---|---|---|
| Placement | Existing compartment `fusionmedia` (looked up, never created) | Region `uk-london-1`, AD1 |
| Network | Dedicated VCN `10.60.0.0/24`, public subnet `/28`, internet gateway, route table | Default security list emptied; filtering is done by one NSG |
| Firewall (NSG) | Inbound TCP 22 from `ssh_allowed_cidrs`; optional `app_tcp_ports`; ICMP 3/4 | Outbound limited to TCP 80/443 plus OCI link-local services (metadata, DNS, NTP) |
| Compute | `VM.Standard.E5.Flex`, 2 OCPU / 8 GB, latest Canonical Ubuntu 24.04 image | Shielded Instance (Secure Boot, Measured Boot, vTPM), IMDSv2 only, live migration |
| Storage | 50 GB boot volume encrypted with a **customer-managed key** (Vault, AES-256, HSM) | In-transit encryption between VM and boot volume |
| Public IP | **Reserved** public IP attached to the VNIC | The address survives VM rebuilds |
| OS hardening (cloud-init) | Admin user `fmadmin` only, key-only SSH, no root login, `ubuntu` user not created, ufw, fail2ban, unattended-upgrades, auditd, chrony, sysctl hardening | See `cloud-init/cloud-init.yaml.tftpl` |
| Security services | Cloud Guard target, Vulnerability Scanning (weekly host + CIS + port scan), VCN flow logs (90 days), monthly budget + email alerts | Service IAM policy scoped to the compartment |
| State | OCI Object Storage, native `oci` backend, private versioned bucket, lock files | See "Remote state" |

**Why no OCI Bastion:** the Bastion service needs OCI IAM users, and the external party has none. Access is
direct SSH with keys only, protected by the NSG, ufw rate-limiting and fail2ban. The Bastion agent plugin is disabled.

**Rough cost:** about $58/month (VM, boot volume, reserved IP; Vault software keys are free, HSM key versions are free
for the first 20). Check with the [OCI cost estimator](https://www.oracle.com/cloud/costestimator.html) for your currency.

> **Step-by-step guide:** [docs/DEPLOYMENT_RUNBOOK.md](docs/DEPLOYMENT_RUNBOOK.md) has every command, expected output and fix,
> from installing the tools to handover and teardown. The sections below are a summary.
> What was actually done for the first deployment, including incidents: [docs/PROVISIONING_RECORD.md](docs/PROVISIONING_RECORD.md).

## Prerequisites (one-off, done by Eric)

1. **Tools:** Terraform >= 1.12 (native `oci` backend), OCI CLI, `jq`.
2. **API key auth:** an OCI user with an API signing key in `~/.oci/config` (`oci setup config`). The user needs
   to manage resources in `fusionmedia` and write IAM policies and budgets in the root compartment
   (an Administrators group member is simplest).
3. **Cloud Guard enabled** in the tenancy: Console > Identity & Security > Cloud Guard > Enable, reporting region
   your home region. This also creates Cloud Guard's own service policy. If you don't want this, set
   `create_cloud_guard_target = false`. If its reporting region (Cloud Guard > Settings) isn't your home region, set
   `cloud_guard_reporting_region`, because Cloud Guard only accepts changes in that region.
4. **Your values:**
   - Tenancy OCID: Console > Profile menu > Tenancy.
   - Home region: Console > Profile menu > Tenancy (Home Region). If it isn't `uk-london-1`, set `home_region`.
   - Object Storage namespace: `oci os ns get` (the bootstrap script fills this in for you).
   - Your SSH public key (`ssh-keygen -t ed25519 -C eric-test` if you need one).
   - Email address(es) for budget alerts.

## Remote state (bootstrap once)

The state bucket must exist before `terraform init`, so it is created with the OCI CLI rather than Terraform:

```bash
./scripts/bootstrap-state-bucket.sh fusionmedia fusionmedia-tfstate uk-london-1 DEFAULT
```

This creates a **private, versioned** bucket `fusionmedia-tfstate` in the `fusionmedia` compartment and writes
`backend.hcl` (git-ignored). To do it by hand instead, create the bucket in the Console (no public access,
versioning on) and copy `backend.hcl.example` to `backend.hcl`.

The backend locks state with a `.lock` object in the same bucket, so two applies can't run at once.

## Deploy

```bash
cp terraform.tfvars.example terraform.tfvars   # fill in tenancy_ocid, your SSH key, emails
terraform init -backend-config=backend.hcl
terraform fmt -check && terraform validate
terraform plan -out tfplan
terraform apply tfplan
```

First boot runs updates and hardening, then reboots once. Allow **5 to 10 minutes** after apply, then:

```bash
terraform output ssh_command
ssh -i ~/.ssh/<your_private_key> fmadmin@<public_ip>
```

### Test checklist (Eric, before asking the party for their key)

- [ ] `ssh fmadmin@<ip>` works with your key.
- [ ] `ssh ubuntu@<ip>` and `ssh root@<ip>` are refused.
- [ ] `ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password fmadmin@<ip>` is refused (no password prompt).
- [ ] On the VM: `sudo ufw status verbose`, `sudo fail2ban-client status sshd`, `systemctl is-active auditd chrony unattended-upgrades`.
- [ ] `sudo cloud-init status --long` shows `done` with no errors.
- [ ] `curl -s -o /dev/null -w '%{http_code}\n' http://169.254.169.254/opc/v1/instance/` returns 404 (IMDSv1 off), while
      `curl -s -H 'Authorization: Bearer Oracle' http://169.254.169.254/opc/v2/instance/ | head` works.
- [ ] Console: instance shows Shielded Instance enabled, boot volume shows your Vault key, Cloud Guard target and Vulnerability Scanning target exist.

## Day-2 changes

| Change | How |
|---|---|
| Tighten SSH source IPs | Set `ssh_allowed_cidrs` and `terraform apply`. The NSG is the source-IP control; ufw on the host only rate-limits port 22. |
| Open an app port | Add it to `app_tcp_ports` and apply (NSG). On the VM also run `sudo ufw allow <port>/tcp` (cloud-init only ran at first boot). |
| Allow all outbound | `egress_allow_all = true` (only if the party needs non-HTTP(S) outbound access). |
| Swap SSH key / handover | See [docs/HANDOVER.md](docs/HANDOVER.md). |

### Things deliberately protected

- `oci_kms_vault`, `oci_kms_key` and `oci_core_public_ip` have `prevent_destroy`. Deleting the key would make the boot
  volume unreadable; deleting the reserved IP would change the party's address. Remove the lifecycle block on purpose if
  you ever tear everything down. A deleted Vault goes into a 7 to 30 day pending-deletion state.
- The instance ignores changes to `metadata` (cloud-init) and the image OCID, so a newer Ubuntu image or an edited
  key list never silently rebuilds the party's VM. Rebuild on purpose with `terraform apply -replace=oci_core_instance.vm`.

## Repository layout

```
versions.tf / providers.tf   Terraform + provider config, oci backend
variables.tf                 All inputs with secure defaults
main.tf                      Compartment / AD / image lookups
network.tf                   VCN, subnet, IGW, routing, NSG rules
kms.tf                       Vault + customer-managed key
iam.tf                       Service policy (block storage key use, vulnerability scanning)
compute.tf                   VM + reserved public IP
security.tf                  Cloud Guard target, Vulnerability Scanning, flow logs, budget
cloud-init/                  First-boot hardening
scripts/                     State bucket bootstrap
docs/HANDOVER.md             Runbook for the external party
```

## CI

`.github/workflows/terraform.yml` runs `terraform fmt -check`, `terraform validate`, `shellcheck`, and a guard that
fails if any `*.tfvars`, `backend.hcl`, state file or private key is committed. **Never commit real tfvars, keys or state.**
