# Provisioning record: FusionMedia OCI VM

This records what was actually done to provision the VM with Terraform on **11 December 2026**, in order, including
the problems hit and how each was fixed. All times are UTC. For the generic procedure, see
[DEPLOYMENT_RUNBOOK.md](DEPLOYMENT_RUNBOOK.md). For the key swap, see [HANDOVER.md](HANDOVER.md).

There are deliberately no OCIDs, namespace, IP address, keys or emails in this file. Get live values with `terraform output`.

## Summary

| Item | Value |
|---|---|
| Operator | Eric, from a Windows laptop using WSL (Ubuntu) |
| Region / AD | `uk-london-1`, AD1 |
| Compartment | `fusionmedia` (pre-existing, under root) |
| State | Object Storage bucket `fusionmedia-tfstate` (private, versioned), key `fusionmedia/vm/terraform.tfstate`, native `oci` backend |
| Tooling | Terraform >= 1.12 (HashiCorp apt repo), OCI CLI 3.94.1, provider `oracle/oci` 9.16.0, `hashicorp/time` |
| Code | `emason-sys/FusionMediaSoftTelemetry`, branch `feature/secure-oci-vm` (PR 1) |
| Result | 25 resources created; all security verification checks passed at 17:37 |

## 1. Prerequisites and workstation setup (WSL)

| Step | What was done | Outcome |
|---|---|---|
| 1.1 | Chose to run Terraform from **WSL Ubuntu** on Windows. Everything is kept in the Linux home folder, not `/mnt/c`, so `chmod 600` on keys works. | OK |
| 1.2 | `sudo apt-get install -y curl wget gpg lsb-release jq git unzip nmap`. The `sudo` prompt needs the WSL Linux user's password, not the Windows one. | OK |
| 1.3 | Installed Terraform from the HashiCorp apt repository. | OK |
| 1.4 | Ran the OCI CLI installer. It refused with `Install directory '~/lib/oracle-cli' is not empty`, left by an earlier install. The `--suffix` and `SyntaxWarning` messages were harmless. | See next row |
| 1.5 | Checked the existing install: `~/bin/oci --version` gave `3.94.1`, so it worked. Added it to PATH with `echo 'export PATH="$HOME/bin:$PATH"' >> ~/.bashrc`. | OK, no reinstall needed |

## 2. OCI authentication

| Step | What was done | Outcome |
|---|---|---|
| 2.1 | Started `oci setup config`. It asked to overwrite `~/.oci/oci_api_key.pem`. | Answered **N**: that API key is also used for other work |
| 2.2 | Checked `~/.oci/config`. An existing `DEFAULT` profile already pointed at this tenancy in `uk-london-1`. | **Reused the `DEFAULT` profile**, which is the repo default. No new key. |
| 2.3 | Ran `oci os ns get` and the compartment lookup for `fusionmedia`. | Namespace returned, compartment found |

Follow-up to consider: the API key is shared with other work, so revoking it would affect both. A separate
`FUSIONMEDIA` profile and key can be added later without touching `DEFAULT`.

## 3. SSH test key and code

| Step | What was done |
|---|---|
| 3.1 | `ssh-keygen -t ed25519 -a 100 -C "eric-fusionmedia-test" -f ~/.ssh/fusionmedia_test` |
| 3.2 | `git clone https://github.com/emason-sys/FusionMediaSoftTelemetry.git` into `~/projects`, then `git checkout feature/secure-oci-vm` |

## 4. Cloud Guard

Checked under Identity & Security > Cloud Guard. Its configuration (`oci cloud-guard configuration get`) later
confirmed **status ENABLED, reporting region `uk-london-1`**, with Instance Security also enabled.

## 5. Remote state

| Step | Command | Outcome |
|---|---|---|
| 5.1 | `./scripts/bootstrap-state-bucket.sh fusionmedia fusionmedia-tfstate uk-london-1 DEFAULT` | Bucket `fusionmedia-tfstate` created, `backend.hcl` written (git-ignored) |
| 5.2 | `terraform init -backend-config=backend.hcl` (about 17:12) | `Terraform has been successfully initialized!` Provider `oracle/oci` 9.16.0 installed. |

## 6. Variables

`terraform.tfvars` (git-ignored, `chmod 600`) was generated from `~/.oci/config` and `~/.ssh/fusionmedia_test.pub`:

| Variable | Value used |
|---|---|
| `tenancy_ocid` | from `~/.oci/config` |
| `region` / `compartment_name` | `uk-london-1` / `fusionmedia` |
| `ssh_public_keys` | Eric's test key only |
| `ssh_allowed_cidrs` | `["0.0.0.0/0"]` (external party on changing IPs) |
| `app_tcp_ports` | `[]` |
| `budget_amount` / `budget_alert_emails` | `75` / Eric's address |
| `cloud_guard_reporting_region` | `uk-london-1` (added after incident 1) |

Everything else uses the defaults in `variables.tf`.

## 7. Plan and apply

| Time | Step | Outcome |
|---|---|---|
| 17:16 | `terraform validate` and `terraform plan -out tfplan` | `Plan: 25 to add, 0 to change, 0 to destroy.` Compartment, Ubuntu 24.04 image and Cloud Guard recipes resolved. |
| 17:22 | `terraform apply tfplan` (1st) | 24 of 25 created, including the reserved IP. **Failed on `oci_cloud_guard_target`** (incident 1). |
| 17:32 | `terraform apply tfplan` (2nd, after the fix) | Cloud Guard target created. **State save failed** with a connection reset (incident 2). |
| about 17:34 | `terraform state push errored.tfstate`, then `terraform output` | State restored to the bucket. All outputs read back correctly. |

## 8. Incidents and resolutions

### Incident 1: Cloud Guard target 404
- **Symptom:** `CreateTarget` returned `404 ... Authorization failed or requested resource not found` (the provider also
  reported a JSON parse error about the numeric error code).
- **Analysis:** Oracle documents that Cloud Guard create, update and delete calls only work in its **reporting region**, so
  the code was changed to send Cloud Guard calls to a configurable region (new variable `cloud_guard_reporting_region`
  and a `cloudguard` provider alias, commit "Send Cloud Guard calls to its reporting region"). The tenancy's reporting
  region turned out to be `uk-london-1` itself. The most likely real cause is that Cloud Guard was enabled shortly
  before the apply and wasn't ready to accept targets yet. This wasn't proven.
- **Resolution:** set `cloud_guard_reporting_region = "uk-london-1"`, ran `terraform init` again and applied. The target was created.
- **Note:** the first attempt to read the reporting region with `--query 'data."reporting-region"'` returned
  `Query returned empty result`. Running the command without `--query` showed the real values.

### Incident 2: State not saved after apply (connection reset)
- **Symptom:** after the Cloud Guard target was created, `Error saving state: failed to upload object ... connection reset by peer`.
  Terraform wrote `errored.tfstate` locally.
- **Cause:** a transient network drop between WSL and Object Storage. Nothing was wrong in OCI.
- **Resolution:** `terraform state push errored.tfstate` (**before** running anything else, to avoid a forked state),
  then confirmed with `terraform output` and deleted `errored.tfstate`. It's now also listed in `.gitignore`.

### Incident 3: Stray provider lock file blocked `git pull`
- **Symptom:** `git pull` aborted with `untracked working tree files would be overwritten by merge: .terraform.lock.hcl`.
- **Cause:** the Cloud Guard fix commit accidentally included a lock file from the code author's sandbox, pinned to
  `oracle/oci` 9.15.0 (the deployed state uses 9.16.0).
- **Resolution:** the lock file was removed from the repo (commit "Remove accidentally committed provider lock file").
  `git pull` then succeeded and Eric's own lock file (9.16.0) was kept.
- **Follow-up:** commit Eric's lock file so every machine uses the same provider version (see the runbook, step 2.2).

### Incident 4: cloud-init reported "degraded done"
- **Symptom:** `cloud-init status --long` showed `extended_status: degraded done`.
- **Cause:** a deprecation warning only. `power_state.delay: "+1"` as a string is deprecated since cloud-init 22.3.
  There were no errors in any stage, and the reboot happened.
- **Resolution:** changed to `delay: 1` in `cloud-init/cloud-init.yaml.tftpl`. The running VM needs no change. The next
  build (the key-swap rebuild) will report a clean `done`.

## 9. Verification results (17:37)

| Check | Result |
|---|---|
| SSH `fmadmin` with test key | Logged in, banner shown |
| `ubuntu` / `root` login | `Permission denied (publickey)` |
| `id ubuntu` | `no such user` |
| sshd effective config | `permitrootlogin no`, `passwordauthentication no`, `allowusers fmadmin`, `authenticationmethods publickey` |
| ufw | active; default deny incoming, allow outgoing, routed disabled; `22/tcp LIMIT IN` |
| Services | auditd, chrony, fail2ban, unattended-upgrades all `active` |
| Secure Boot | `SecureBoot enabled` |
| IMDSv1 endpoint | `404` (IMDSv2 only) |
| External scan, `nmap --top-ports 1000` | only `22/tcp open`, 999 filtered |
| cloud-init | `done` (degraded by deprecation warning only, see incident 4) |

Still to do: the Console checks in runbook section 5.4 (Shielded instance, CMK on the boot volume, Cloud Guard and
scanning targets, flow log, budget).

## 10. Final resource inventory (25)

| Area | Terraform address | Display name |
|---|---|---|
| Network | `oci_core_vcn.this` | `fusionmedia-vcn` (10.60.0.0/24) |
| | `oci_core_internet_gateway.this` | `fusionmedia-igw` |
| | `oci_core_route_table.public` | `fusionmedia-public-rt` |
| | `oci_core_default_security_list.locked` | `fusionmedia-default-sl-empty` (no rules) |
| | `oci_core_subnet.public` | `fusionmedia-public-subnet` (10.60.0.0/28) |
| | `oci_core_network_security_group.vm` | `fusionmedia-vm-nsg` |
| | `oci_core_network_security_group_security_rule.ssh_in["0.0.0.0/0"]` | SSH 22 inbound |
| | `...security_rule.icmp_pmtu_in` | ICMP 3/4 inbound |
| | `...security_rule.egress_tcp["80"]`, `["443"]` | HTTP/HTTPS outbound |
| | `...security_rule.egress_link_local[0]` | 169.254.0.0/16 outbound |
| Encryption | `oci_kms_vault.this` | `fusionmedia-vault` |
| | `oci_kms_key.boot` | `fusionmedia-boot-volume-key` (AES-256, HSM) |
| IAM | `oci_identity_policy.services` | `fusionmedia-service-policy` (root) |
| | `time_sleep.iam_propagation` | 60s wait |
| Compute | `oci_core_instance.vm` | `fusionmedia-vm`, host `fmvm01`, E5.Flex 2 OCPU / 8 GB, 50 GB CMK boot volume, Shielded, IMDSv2 only |
| | `oci_core_public_ip.vm` | `fusionmedia-vm-public-ip` (RESERVED) |
| Security | `oci_cloud_guard_target.compartment[0]` | `fusionmedia-cloud-guard-target` |
| | `oci_vulnerability_scanning_host_scan_recipe.this[0]` | `fusionmedia-host-scan-recipe` (weekly, Sunday) |
| | `oci_vulnerability_scanning_host_scan_target.this[0]` | `fusionmedia-host-scan-target` |
| Logging | `oci_logging_log_group.this[0]` | `fusionmedia-log-group` |
| | `oci_logging_log.flow[0]` | `fusionmedia-subnet-flow-log` (90 days) |
| Cost | `oci_budget_budget.this[0]` | `fusionmedia-monthly-budget` (75/month) |
| | `oci_budget_alert_rule.actual_80[0]`, `.forecast_100[0]` | 80% actual, 100% forecast |

Created outside Terraform: the state bucket `fusionmedia-tfstate` (bootstrap script) and Cloud Guard enablement (Console).

## 11. Next steps

1. Console checks (runbook 5.4).
2. Merge PR 1, then `git checkout main && git pull`. Commit `.terraform.lock.hcl`.
3. External party key swap: [HANDOVER.md](HANDOVER.md) Part A.
