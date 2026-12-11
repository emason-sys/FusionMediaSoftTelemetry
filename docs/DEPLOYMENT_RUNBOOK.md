# Deployment runbook: FusionMedia secure OCI VM

This runbook takes you from an empty laptop to a running, hardened VM, then on to handover, day-2 operations and
teardown. Each step says **what** it does, **why** it matters, the **exact command**, the **expected result**, and
**what to do if it fails**.

| | |
|---|---|
| Region | `uk-london-1` (UK South, London), availability domain 1 |
| Compartment | `fusionmedia`, already created under the root compartment (Terraform looks it up and never creates it) |
| State | OCI Object Storage bucket `fusionmedia-tfstate`, native Terraform `oci` backend |
| Login user on the VM | `fmadmin` (the default `ubuntu` user is never created) |
| Time needed | about 60 minutes the first time, plus 5 to 10 minutes of VM first boot |

Commands are shown for **macOS / Linux** (bash or zsh). On Windows, use **WSL (Ubuntu)**, because the bootstrap
script is a bash script.

Lines starting with `$` are what you type. The rest is what you should see (shortened where it says `...`).

---

## Phase 1: Prerequisites

### 1.1 Install Terraform (1.12 or later)

**What:** installs the Terraform CLI.
**Why:** this repo uses the native `oci` state backend, which only exists in Terraform 1.12 and later.

```bash
# macOS (Homebrew)
brew tap hashicorp/tap
brew install hashicorp/tap/terraform

# Ubuntu / Debian / WSL
wget -O- https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" \
  | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt-get update && sudo apt-get install -y terraform
```

**Check:**
```
$ terraform version
Terraform v1.12.x (or newer)
```

**If it fails:** if the version shown is older than 1.12, another copy earlier in your `PATH` is winning. Run
`which -a terraform`, then remove or upgrade the old one.

### 1.2 Install the OCI CLI and jq

**What:** installs Oracle's command-line tool and a JSON parser.
**Why:** the bootstrap script uses both to find your compartment and namespace and to create the state bucket.
The OCI CLI also writes the API key config that Terraform uses.

```bash
# macOS
brew install oci-cli jq

# Ubuntu / Debian / WSL
bash -c "$(curl -L https://raw.githubusercontent.com/oracle/oci-cli/master/scripts/install/install.sh)"
sudo apt-get install -y jq
exec -l $SHELL   # reload PATH
```

**Check:**
```
$ oci --version
3.x.x
$ jq --version
jq-1.7
```

**If it fails:** if you get `oci: command not found` after the Linux installer, open a new terminal or add
`~/bin` to your `PATH`.

### 1.3 Find your tenancy OCID and home region

**What:** collects the two tenancy identifiers Terraform needs.
**Why:** `tenancy_ocid` is required in `terraform.tfvars`. IAM policies can only be written in the **home region**.
If your home region isn't London, you must set `home_region`.

Console: **Profile menu (top right) > Tenancy: \<name\>**.
- Copy **OCID**. It looks like `ocid1.tenancy.oc1..aaaa...`.
- Note **Home Region**, for example `uk-london-1`.

### 1.4 Create an OCI API signing key and `~/.oci/config`

**What:** creates the credentials that the OCI CLI and Terraform use to call OCI as your user.
**Why:** Terraform authenticates with an API key (`auth = "APIKey"` in `backend.hcl`, and the default for the provider).

**Option A: the CLI does everything (recommended)**
```bash
oci setup config
```
Answer the prompts:
- Config location: press Enter for `~/.oci/config`.
- User OCID: Console > Profile > My profile > copy **OCID** (`ocid1.user.oc1..`).
- Tenancy OCID: from step 1.3.
- Region: `uk-london-1`.
- Generate a new API signing RSA key pair: `Y`. Set a passphrase, or enter `N/A` for none.

Then upload the **public** key: Console > Profile > My profile > **API keys** > **Add API key** > **Paste a public key**,
and paste the contents of `~/.oci/oci_api_key_public.pem`.

**Option B: Console-generated key**
Console > My profile > API keys > **Add API key** > **Generate API key pair** > download the private key >
**Add**. Copy the **Configuration file preview** into `~/.oci/config` and fix `key_file=` to point to the downloaded
`.pem`. Then run `chmod 600 ~/.oci/config ~/.oci/*.pem`.

Your `~/.oci/config` should look like this:
```ini
[DEFAULT]
user=ocid1.user.oc1..aaaa...
fingerprint=12:34:...:ef
tenancy=ocid1.tenancy.oc1..aaaa...
region=uk-london-1
key_file=~/.oci/oci_api_key.pem
```

**Check:**
```
$ oci os ns get
{
  "data": "abcd1234efgh"
}
```
That value is your **Object Storage namespace**. Note it, because `backend.hcl` uses it.

**If it fails:**
| Error | Fix |
|---|---|
| `NotAuthenticated` / 401 | The fingerprint in the config doesn't match the uploaded key, or the key isn't uploaded yet. Compare it with the fingerprint shown under My profile > API keys. Uploads can take up to a minute to take effect. |
| `Config file ... is invalid` | Check for typos in the `[DEFAULT]` section and that `key_file` points to an existing file. |
| `WARNING: Permissions on ... are too open` | Run `oci setup repair-file-permissions --file ~/.oci/config` and the same for the `.pem`. |

### 1.5 Confirm your IAM permissions

**What:** makes sure your user can create everything in this stack.
**Why:** the stack writes a policy in the root compartment and creates a budget there, so compartment-only rights are not enough.

**Simplest:** your user is in the **Administrators** group. If it is, skip ahead to 1.6.

**Least privilege:** put your user in a dedicated group, for example `FusionMediaDeployers`, with this policy in the
**root** compartment. On tenancies with Identity Domains, write the group as `'Default'/'FusionMediaDeployers'`.
```
Allow group FusionMediaDeployers to manage all-resources in compartment fusionmedia
Allow group FusionMediaDeployers to inspect compartments in tenancy
Allow group FusionMediaDeployers to read objectstorage-namespaces in tenancy
Allow group FusionMediaDeployers to manage policies in tenancy
Allow group FusionMediaDeployers to manage usage-budgets in tenancy
Allow group FusionMediaDeployers to read cloud-guard-family in tenancy
```
`manage policies in tenancy` is powerful, because a member could grant themselves more. Keep that group small.

**Check:**
```
$ oci iam compartment list --compartment-id <TENANCY_OCID> --name fusionmedia --query 'data[0].id' --raw-output
ocid1.compartment.oc1..aaaa...
```

**If it fails:** an empty result or `NotAuthorizedOrNotFound` means the name is wrong (it's case-sensitive), the
compartment isn't directly under root, or your user can't inspect compartments.

### 1.6 Enable Cloud Guard (one-time, tenancy-wide)

**What:** switches on Oracle's security posture service.
**Why:** Terraform creates a Cloud Guard **target** for `fusionmedia`, which only works once Cloud Guard is enabled.
Enabling it in the Console also creates Cloud Guard's own service policy.

Console: **Identity & Security > Cloud Guard > Enable Cloud Guard**.
- Policies: accept the suggested policy.
- Basic information: Reporting region = your **home region**. Leave the default root target in place.
- If Cloud Guard was already enabled, note its reporting region under **Cloud Guard > Settings**. If it isn't `uk-london-1`, set `cloud_guard_reporting_region` in `terraform.tfvars` (Phase 3).
- Click **Enable**.

**Check:** Cloud Guard > Overview loads with no "enable" banner. Cloud Guard > Configuration > Detector recipes lists
"OCI Configuration Detector Recipe (Oracle managed)".

**If you don't want Cloud Guard:** set `create_cloud_guard_target = false` in `terraform.tfvars` and skip this step.

### 1.7 Generate your SSH key pair (for testing)

**What:** creates the key you'll use to log in to the VM before the external party's key is swapped in.
**Why:** the VM only accepts SSH keys. There is no password login at all.

```bash
ssh-keygen -t ed25519 -a 100 -C "eric-fusionmedia-test" -f ~/.ssh/fusionmedia_test
```
Use a passphrase. The output is:
- `~/.ssh/fusionmedia_test`: the **private** key. It stays on your laptop and is never shared or committed.
- `~/.ssh/fusionmedia_test.pub`: the **public** key, which goes into `terraform.tfvars`.

**Check:**
```
$ cat ~/.ssh/fusionmedia_test.pub
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... eric-fusionmedia-test
```

### 1.8 Get the code

```bash
git clone https://github.com/emason-sys/FusionMediaSoftTelemetry.git
cd FusionMediaSoftTelemetry
git checkout main   # after PR 1 is merged (before that: git checkout feature/secure-oci-vm)
```

---

## Phase 2: Remote state bucket and backend

### 2.1 Create the state bucket

**What:** `scripts/bootstrap-state-bucket.sh` looks up the `fusionmedia` compartment and your namespace. It then creates a
**private, versioned** bucket `fusionmedia-tfstate` and writes `backend.hcl`.
**Why:** Terraform keeps track of what it built in a state file. Keeping it in OCI, not on your laptop, means it
survives a lost laptop, can be locked while an apply runs, and keeps every previous version so you can roll back.
The bucket has to exist before `terraform init`, so it's created with the CLI rather than with Terraform.

```bash
./scripts/bootstrap-state-bucket.sh fusionmedia fusionmedia-tfstate uk-london-1 DEFAULT
#                                   compartment  bucket              region      ~/.oci/config profile
```

**Expected output:**
```
Creating private, versioned bucket fusionmedia-tfstate in fusionmedia (uk-london-1)...
Wrote backend.hcl (git-ignored).

Namespace : abcd1234efgh
Bucket    : fusionmedia-tfstate
Next      : terraform init -backend-config=backend.hcl
```
The script is safe to re-run. A second run prints `Bucket fusionmedia-tfstate already exists, leaving it as is.`

**Check:** `cat backend.hcl` shows your namespace. In the Console, the bucket under Storage > Buckets
(compartment `fusionmedia`) shows **Visibility: Private** and **Object Versioning: Enabled**.

**If it fails:**
| Message | Fix |
|---|---|
| `Could not read tenancy from ~/.oci/config profile DEFAULT` | The profile name is wrong or the `tenancy=` line is missing. Pass the right profile as the 4th argument. |
| `Compartment 'fusionmedia' not found under the root compartment` | See step 1.5. |
| `BucketAlreadyExists` | The name is taken in your namespace by something else. Pick another name (2nd argument). |
| `Permission denied` running the script | Run `chmod +x scripts/bootstrap-state-bucket.sh`. |

### 2.2 Initialise Terraform with the backend

**What:** downloads the `oracle/oci` and `hashicorp/time` providers and connects Terraform to the bucket.
**Why:** every later command reads and writes state in the bucket.

```bash
terraform init -backend-config=backend.hcl
```

**Expected output (abridged):**
```
Initializing the backend...
Successfully configured the backend "oci"! Terraform will automatically
use this backend unless the backend configuration changes.
Initializing provider plugins...
- Installing oracle/oci v9.x.x...
- Installing hashicorp/time v0.x.x...
Terraform has been successfully initialized!
```

Commit the generated `.terraform.lock.hcl` so every machine uses the same provider versions. To make it work on Mac,
Linux and Windows:
```bash
terraform providers lock -platform=darwin_arm64 -platform=darwin_amd64 -platform=linux_amd64 -platform=windows_amd64
git add .terraform.lock.hcl && git commit -m "Pin provider versions"
```

**If it fails:**
| Message | Fix |
|---|---|
| `Unsupported backend type "oci"` | Your Terraform is older than 1.12. See step 1.1. |
| `401 NotAuthenticated` / `404 BucketNotFound` | Check `namespace`, `bucket`, `region` and `config_file_profile` in `backend.hcl`. Test with `oci os bucket get --bucket-name fusionmedia-tfstate`. |
| `Backend configuration changed` | Run `terraform init -reconfigure -backend-config=backend.hcl`. |

---

## Phase 3: Variables (`terraform.tfvars`)

**What:** your real settings for this deployment.
**Why:** the repo only ships `terraform.tfvars.example`. Your real file is **git-ignored**, and CI fails if a `.tfvars`
file is ever committed.

```bash
cp terraform.tfvars.example terraform.tfvars
chmod 600 terraform.tfvars
```

Edit `terraform.tfvars`:

```hcl
tenancy_ocid = "ocid1.tenancy.oc1..aaaa..."        # step 1.3
region       = "uk-london-1"
# home_region = "uk-london-1"                       # set ONLY if your home region is not London
# oci_config_profile = "DEFAULT"                    # if you used another profile

compartment_name = "fusionmedia"

ssh_public_keys = [
  "ssh-ed25519 AAAAC3Nza... eric-fusionmedia-test", # paste ~/.ssh/fusionmedia_test.pub, one line
]

ssh_allowed_cidrs = ["0.0.0.0/0"]                   # see note below
app_tcp_ports     = []                              # keep closed until the party asks

budget_amount       = 75                            # monthly, in your billing currency; 0 = no budget
budget_alert_emails = ["you@yourdomain.com"]
```

**Optional:** you can restrict SSH to your own IP for the test phase. Find your address with
`curl -s https://ifconfig.me`, then set `ssh_allowed_cidrs = ["<that IP>/32"]`. Set it back to the party's ranges, or
`0.0.0.0/0`, before handover.

**All variables and their defaults** (from `variables.tf`):

| Variable | Default | Meaning |
|---|---|---|
| `tenancy_ocid` | (required) | Tenancy OCID |
| `ssh_public_keys` | (required) | Public keys for `fmadmin` |
| `region` | `uk-london-1` | Deployment region |
| `home_region` | `""` (= region) | Region for IAM policy writes |
| `oci_config_profile` | `DEFAULT` | `~/.oci/config` profile |
| `compartment_name` | `fusionmedia` | Existing compartment under root |
| `name_prefix` | `fusionmedia` | Prefix of every display name |
| `vcn_cidr` / `subnet_cidr` | `10.60.0.0/24` / `10.60.0.0/28` | Network ranges |
| `ssh_allowed_cidrs` | `["0.0.0.0/0"]` | Sources allowed to TCP 22 (NSG) |
| `app_tcp_ports` / `app_allowed_cidrs` | `[]` / `["0.0.0.0/0"]` | Extra inbound ports and sources |
| `egress_tcp_ports` | `[80, 443]` | Outbound ports allowed |
| `egress_allow_all` | `false` | Allow all outbound traffic |
| `availability_domain_number` | `1` | AD1 |
| `instance_shape` / `instance_ocpus` / `instance_memory_gbs` | `VM.Standard.E5.Flex` / `2` / `8` | Size |
| `boot_volume_size_gbs` / `boot_volume_vpus_per_gb` | `50` / `10` | Disk size and performance (Balanced) |
| `image_ocid` | `""` | Override the auto-selected Ubuntu 24.04 image |
| `enable_shielded_instance` | `true` | Secure Boot, Measured Boot, vTPM |
| `hostname` / `admin_username` | `fmvm01` / `fmadmin` | VM host name and login user |
| `timezone` | `Europe/London` | VM timezone |
| `auto_reboot_after_upgrades` / `auto_reboot_time` | `true` / `04:00` | Patch reboots |
| `kms_key_protection_mode` | `HSM` | Vault key protection |
| `create_cloud_guard_target` | `true` | Needs step 1.6 |
| `cloud_guard_reporting_region` | `""` (= home region) | Cloud Guard > Settings > Reporting region. Cloud Guard only accepts writes there. |
| `enable_vulnerability_scanning` | `true` | Weekly host scans |
| `enable_flow_logs` / `log_retention_days` | `true` / `90` | Subnet flow logs |
| `budget_amount` / `budget_alert_emails` | `75` / `[]` | Budget and alert recipients |
| `freeform_tags` | `{}` | Extra tags |

**If it fails:** variable mistakes are caught at plan time, with clear messages such as
`Provide at least one OpenSSH public key` or `app_tcp_ports must be 1-65535 and must not include 22`.
Fix the value and run the plan again.

---

## Phase 4: Validate, plan, apply

### 4.1 Format and validate

**What:** checks syntax and internal consistency without calling OCI.
**Why:** this is the same check CI runs on every PR, so it catches typos cheaply.

```bash
terraform fmt -check -recursive
terraform validate
```
**Expected:** `fmt` prints nothing, and `validate` prints `Success! The configuration is valid.`
**If it fails:** run `terraform fmt -recursive` to auto-fix formatting. `validate` errors name the file and line.

### 4.2 Plan

**What:** Terraform reads your tenancy and shows exactly what it would create. It changes nothing.
**Why:** the plan is your review gate. Saving it to a file guarantees that apply does exactly what you reviewed.

```bash
terraform plan -out tfplan
```

**What to expect.** With the example tfvars (one SSH CIDR and one alert email), the plan ends with:
```
Plan: 25 to add, 0 to change, 0 to destroy.
```
The 25 resources are:

| # | Resource | Check in the plan |
|---|---|---|
| 1 | `oci_core_vcn.this` | `cidr_blocks = ["10.60.0.0/24"]` |
| 2 | `oci_core_internet_gateway.this` | |
| 3 | `oci_core_route_table.public` | one rule, `0.0.0.0/0` to the IGW |
| 4 | `oci_core_default_security_list.locked` | **no** ingress or egress rules |
| 5 | `oci_core_subnet.public` | `cidr_block = "10.60.0.0/28"` |
| 6 | `oci_core_network_security_group.vm` | |
| 7 | `oci_core_network_security_group_security_rule.ssh_in["0.0.0.0/0"]` | port 22 only, one per CIDR |
| 8 | `...security_rule.icmp_pmtu_in` | ICMP type 3 code 4 |
| 9-10 | `...security_rule.egress_tcp["80"]`, `["443"]` | |
| 11 | `...security_rule.egress_link_local[0]` | `169.254.0.0/16` |
| 12 | `oci_kms_vault.this` | `vault_type = "DEFAULT"` |
| 13 | `oci_kms_key.boot` | `protection_mode = "HSM"`, AES length 32 |
| 14 | `oci_identity_policy.services` | statements for `blockstorage` and `vulnerability-scanning-service` |
| 15 | `time_sleep.iam_propagation` | 60s pause so the policy takes effect |
| 16 | `oci_core_instance.vm` | shape E5.Flex, `ocpus = 2`, `memory_in_gbs = 8`, `boot_volume_size_in_gbs = "50"`, `kms_key_id` set, `are_legacy_imds_endpoints_disabled = true`, `platform_config` with secure and measured boot and TPM, `assign_public_ip = "false"` |
| 17 | `oci_core_public_ip.vm` | `lifetime = "RESERVED"` |
| 18 | `oci_cloud_guard_target.compartment[0]` | (absent if `create_cloud_guard_target = false`) |
| 19-20 | `oci_vulnerability_scanning_host_scan_recipe.this[0]`, `..._target.this[0]` | |
| 21-22 | `oci_logging_log_group.this[0]`, `oci_logging_log.flow[0]` | |
| 23 | `oci_budget_budget.this[0]` | |
| 24-25 | `oci_budget_alert_rule.actual_80[0]`, `.forecast_100[0]` | (absent if no emails) |

**Red flags:** stop and investigate if the plan shows **any** `destroy` or `must be replaced` on a first run,
an SSH rule for a CIDR you didn't expect, or a port other than 22 open inbound.

The instance's `metadata.user_data` is base64 cloud-init. To read exactly what will run on the VM, render it with
`terraform console`:
```bash
echo 'templatefile("cloud-init/cloud-init.yaml.tftpl", {admin_username="fmadmin", ssh_public_keys=["ssh-ed25519 AAAA test"], app_tcp_ports=[], hostname="fmvm01", timezone="Europe/London", auto_reboot_after_upgrades=true, auto_reboot_time="04:00"})' | terraform console
```

**If it fails:**
| Message | Cause and fix |
|---|---|
| `Check block assertion failed: Expected exactly one ACTIVE compartment named 'fusionmedia'` | The compartment name or case is wrong, or it isn't directly under root. |
| `Invalid index` on `data.oci_core_images.ubuntu_2404.images[0]` | No Ubuntu 24.04 image matched the shape. Set `image_ocid` manually (Console > Compute > Images > Canonical Ubuntu 24.04 > copy OCID for uk-london-1). |
| Error reading `oci_cloud_guard_detector_recipes` | Cloud Guard isn't enabled (step 1.6), or you lack `read cloud-guard-family`. |
| `401-NotAuthenticated` | API key problem. See step 1.4. |

### 4.3 Apply

**What:** creates everything in the reviewed plan.
**Why:** using the saved `tfplan` means no surprises between review and execution.

```bash
terraform apply tfplan
```
It takes about **5 to 8 minutes**. The Vault takes the longest, then there's the 60s IAM pause, then the instance.

**Expected output:**
```
Apply complete! Resources: 25 added, 0 changed, 0 destroyed.

Outputs:
boot_volume_kms_key_id   = "ocid1.key.oc1.uk-london-1...."
compartment_id           = "ocid1.compartment.oc1..aaaa..."
image_id                 = "ocid1.image.oc1.uk-london-1...."
instance_id              = "ocid1.instance.oc1.uk-london-1...."
object_storage_namespace = "abcd1234efgh"
private_ip               = "10.60.0.x"
public_ip                = "x.x.x.x"
ssh_command              = "ssh fmadmin@x.x.x.x"
```

**Then wait 5 to 10 minutes.** On first boot, cloud-init installs updates and the hardening packages, configures
everything, and **reboots once**. SSH may refuse connections or drop during that window, which is normal.

**If it fails:** partial applies are safe. Fix the cause and run `terraform plan -out tfplan && terraform apply tfplan`
again. Terraform only creates what's missing. See the troubleshooting table in Phase 8 for specific errors.

---

## Phase 5: Post-deploy verification

Run these from your laptop. They are the acceptance test before you involve the external party.

### 5.1 SSH login

```bash
IP=$(terraform output -raw public_ip)
ssh -i ~/.ssh/fusionmedia_test fmadmin@$IP
```
**Expected:** the banner `Authorised access only...`, then a shell prompt `fmadmin@fmvm01:~$`.

| Negative test (each must FAIL) | Command | Expected |
|---|---|---|
| Default user | `ssh -i ~/.ssh/fusionmedia_test ubuntu@$IP` | `Permission denied (publickey)` |
| Root | `ssh -i ~/.ssh/fusionmedia_test root@$IP` | `Permission denied (publickey)` |
| Password auth | `ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive fmadmin@$IP` | `Permission denied (publickey)` with no password prompt |
| Wrong key | `ssh -i ~/.ssh/some_other_key fmadmin@$IP` | `Permission denied (publickey)` |

Don't repeat the failing tests more than a couple of times. fail2ban bans your IP for 1 hour after 5 failures in
10 minutes.

### 5.2 Hardening checks (on the VM)

```bash
sudo cloud-init status --long          # status: done, no errors
sudo sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|allowusers|authenticationmethods)'
#   permitrootlogin no / passwordauthentication no / kbdinteractiveauthentication no
#   allowusers fmadmin / authenticationmethods publickey
id ubuntu                              # "no such user"
sudo ufw status verbose                # Status: active; Default: deny (incoming); 22/tcp LIMIT IN
sudo fail2ban-client status sshd       # Status for the jail: sshd
systemctl is-active auditd chrony fail2ban unattended-upgrades   # four lines: active
sudo auditctl -l | head                # the identity/sudoers/sshd watch rules
chronyc sources                        # ^* 169.254.169.254
cat /etc/apt/apt.conf.d/52unattended-upgrades-local | grep Reboot
sudo sysctl net.ipv4.conf.all.accept_redirects kernel.kptr_restrict   # 0 and 2
mokutil --sb-state                     # SecureBoot enabled
```

**Metadata service (IMDSv2 only):**
```bash
curl -s -o /dev/null -w '%{http_code}\n' http://169.254.169.254/opc/v1/instance/            # 404 (v1 disabled)
curl -s -H 'Authorization: Bearer Oracle' http://169.254.169.254/opc/v2/instance/ | jq .shape # "VM.Standard.E5.Flex"
```

**Egress restrictions:**
```bash
curl -sI https://ubuntu.com | head -1                  # HTTP/2 200 (443 allowed)
timeout 5 bash -c '</dev/tcp/portquiz.net/8080' && echo OPEN || echo BLOCKED   # BLOCKED
```

**Disk:**
```bash
df -h /            # about 48G size
lsblk              # sda about 50G
```

### 5.3 External port scan (from your laptop)

**What:** confirms what the internet can actually see.
**Why:** this proves the NSG and ufw together expose only SSH.

```bash
brew install nmap      # or: sudo apt-get install -y nmap
nmap -Pn -T4 --top-ports 1000 $IP
```
**Expected:**
```
PORT   STATE SERVICE
22/tcp open  ssh
```
Everything else should be `filtered`. For a full sweep, run `nmap -Pn -T4 -p- $IP`, which takes several minutes.

Optional SSH crypto check: `nmap -Pn -p22 --script ssh2-enum-algos $IP` should list only curve25519/sntrup KEX and
chacha20/AES-GCM/AES-CTR ciphers.

### 5.4 Console checks

| Where | What you should see |
|---|---|
| Compute > Instances > `fusionmedia-vm` | State Running. Shape VM.Standard.E5.Flex, 2 OCPU, 8 GB. **Shielded instance: Enabled** (Secure Boot, Measured Boot, TPM). **Instance metadata service: Version 2 only**. In-transit encryption: Enabled. |
| Instance > Attached VNICs | Public IP shows the reserved IP. NSG `fusionmedia-vm-nsg` is attached. |
| Instance > Boot volume | Size 50 GB. **Encryption key: `fusionmedia-boot-volume-key`** (customer-managed). |
| Networking > Reserved public IPs | `fusionmedia-vm-public-ip`, assigned. |
| Identity & Security > Vault > `fusionmedia-vault` | Key `fusionmedia-boot-volume-key` Enabled, HSM. |
| Identity > Policies (root) | `fusionmedia-service-policy` |
| Cloud Guard > Targets | `fusionmedia-cloud-guard-target` with 2 detector recipes |
| Scanning > Host scan targets | `fusionmedia-host-scan-target`. The first results appear after the next scheduled run (Sunday) or within about 24h. |
| Observability > Logging > Log groups > `fusionmedia-log-group` | `fusionmedia-subnet-flow-log`. Entries appear within about 10 minutes of traffic. |
| Billing > Budgets | `fusionmedia-monthly-budget` with 2 alert rules |

---

## Phase 6: Handover to the external party

This phase summarises [HANDOVER.md](HANDOVER.md), which also contains the guide to send them.

### 6.1 Collect from the party
- Their SSH **public** key (`.pub` content, one line, ed25519 preferred). Check it with `ssh-keygen -lf their_key.pub`.
- Fixed source IP ranges, if they have any.
- Any inbound application ports they need.

### 6.2 Update `terraform.tfvars`
```hcl
ssh_public_keys   = ["ssh-ed25519 AAAA... their-name@their-company"]   # your key removed
ssh_allowed_cidrs = ["0.0.0.0/0"]       # or their ranges
app_tcp_ports     = []                  # or what they asked for
```

### 6.3 Rebuild the VM with their key
**What:** replaces the VM with a fresh one whose only key is theirs.
**Why:** the instance deliberately ignores changes to cloud-init metadata, so nothing ever silently rebuilds their VM.
A deliberate `-replace` gives a clean machine with no trace of your test session. The **reserved public IP, Vault
key, network and monitoring are kept**.

```bash
terraform plan -replace=oci_core_instance.vm -out tfplan
```
**Expected:** `Plan: 1 to add, 1 to change, 1 to destroy.` The destroy and add are `oci_core_instance.vm`, and the
change is `oci_core_public_ip.vm` being re-pointed. NSG rule changes appear too if you changed CIDRs or ports.
Make sure **only** those resources appear.

```bash
terraform apply tfplan
```
Wait 5 to 10 minutes for first boot.

**Only do this before the party has data on the VM.** It wipes the boot volume.

### 6.4 Verify and hand over
```bash
ssh -i ~/.ssh/fusionmedia_test fmadmin@$IP     # must now FAIL: Permission denied (publickey)
nmap -Pn -T4 --top-ports 1000 $IP              # still only 22 (plus agreed ports)
```
Send the party Part B of [HANDOVER.md](HANDOVER.md) with the IP filled in. Record the date and their key fingerprint.

---

## Phase 7: Ongoing operations

| Task | How | Notes |
|---|---|---|
| Tighten or change SSH sources | Edit `ssh_allowed_cidrs`, then `terraform plan -out tfplan && terraform apply tfplan` | Takes effect in seconds. Don't lock out the party: confirm their ranges first. |
| Open an app port | Add it to `app_tcp_ports` and apply. Also ask the party to run `sudo ufw allow <port>/tcp` | cloud-init only ran at first boot, so ufw on the host isn't changed by Terraform. |
| Resize the VM | Change `instance_ocpus` / `instance_memory_gbs` and apply | In-place update. The VM reboots, so agree a window with the party. |
| Grow the disk | Raise `boot_volume_size_gbs` and apply, then on the VM run `sudo growpart /dev/sda 1 && sudo resize2fs /dev/sda1` | Online resize. It can't shrink. |
| Check for drift | `terraform plan` (expect "No changes") | Run it monthly or before any change. |
| Review findings | Cloud Guard > Problems; Scanning > Host vulnerability reports | Pass OS-level findings to the party, since they own patching inside the VM beyond unattended-upgrades. |
| Key rotation | Vault > key > **Rotate key** (or enable auto-rotation in the Console) | New key versions are used for new encryption. Old versions are kept. |
| Revoke access in an emergency | Set `ssh_allowed_cidrs = ["192.0.2.1/32"]` (an unused documentation address) and apply, **or** stop the instance in the Console | Use Console stop for the fastest effect. |
| Provider upgrades | `terraform init -upgrade`, then plan, review and commit `.terraform.lock.hcl` | |

### Teardown (end of engagement)

**Warning: this permanently deletes the VM and its data.** Agree it with the party first, and take a boot volume
backup if needed (Console > Boot volume > Create backup).

The vault, key and reserved IP have `prevent_destroy = true`, so `terraform destroy` refuses until you remove those
guards on purpose:

1. In `kms.tf` (both resources) and `compute.tf` (`oci_core_public_ip.vm`), delete the `lifecycle { prevent_destroy = true }` blocks.
2. Run:
   ```bash
   terraform plan -destroy -out destroy.tfplan     # review: everything listed as destroy
   terraform apply destroy.tfplan
   ```
3. Expected result: `Destroy complete! Resources: 25 destroyed.`
   - The **key and vault go into "Pending deletion"**, which defaults to 30 days and can be 7 to 30. You can cancel it in
     the Console during that window. The vault name can't be reused until it's deleted.
   - The `fusionmedia` compartment and the state bucket are **not** deleted. Delete the bucket last, from the Console:
     delete all object versions, then the bucket.

---

## Phase 8: Troubleshooting and rollback

### Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `404 ... Authorization failed or requested resource not found` on `oci_cloud_guard_target` (CreateTarget) | Cloud Guard write calls only work in its **reporting region**, which differs from where the call went | Find it with `oci cloud-guard configuration get --compartment-id <TENANCY_OCID> --query 'data."reporting-region"' --raw-output`, set `cloud_guard_reporting_region = "<that region>"` in `terraform.tfvars`, then plan and apply. |
| `Error acquiring the state lock` | An earlier run was interrupted, or someone else is applying | Make sure no one else is running Terraform, then `terraform force-unlock <LOCK_ID>` (the ID is in the error). |
| `404-NotAuthorizedOrNotFound` creating `oci_identity_policy.services` | Not in the home region, or no `manage policies` | Set `home_region`. See step 1.5. |
| Instance create fails mentioning the KMS key / `kmsKeyId` | The Block Storage policy hasn't propagated yet | Re-run plan and apply. The policy now exists. |
| `Out of host capacity` | No E5 capacity in AD1 right now | Retry later, or set `availability_domain_number = 2` (or 3). |
| `Shielded instance is not supported for this shape/image` | Platform image or shape limitation | Set `enable_shielded_instance = false` and note it as an exception, or choose another image with `image_ocid`. |
| `LimitExceeded` / service limit | Tenancy limits for E5 cores, vaults or reserved IPs | Governance > Limits > request an increase in uk-london-1. |
| SSH `Connection timed out` | First boot or reboot still running; NSG doesn't include your IP; fail2ban ban | Wait 10 minutes. Check `ssh_allowed_cidrs` against `curl -s https://ifconfig.me`. Bans clear after 1h, or connect from another IP. |
| SSH `Permission denied (publickey)` with the right user | Wrong private key, or the key in tfvars was changed after creation (ignored by design) | Use `-i` with the matching key. To change keys, use the `-replace` flow (Phase 6) or edit `authorized_keys` on the VM. |
| `cloud-init status` shows `error` | A package mirror failure during first boot | `sudo cat /var/log/cloud-init-output.log`. Re-run the failed step by hand, or rebuild with `-replace` before handover. |
| Vulnerability scan shows no results | The agent plugin hasn't run yet, or the policy is missing | Instance > Oracle Cloud Agent tab: "Vulnerability Scanning" should be Running. Wait for the weekly schedule. |
| Flow log is empty | No traffic yet, or a delay | Generate traffic (SSH in) and wait 10 minutes. |
| Budget alert emails not arriving | Typo, or spam filter | Check `budget_alert_emails`. Alerts come from Oracle's notification address. |
| `Instance cannot be destroyed because it has lifecycle.prevent_destroy` | Guard working as intended | See Teardown. |
| Locked out completely (no working key) | Key lost | There's no password console login by design. Recovery: stop the instance, detach the boot volume, attach it to a temporary VM, fix `/home/fmadmin/.ssh/authorized_keys`, reattach and start. Or rebuild with `-replace` if there's no data to keep. |

### Rollback

| Situation | Rollback |
|---|---|
| Apply failed halfway | Nothing to undo. Fix the cause and re-run plan and apply. Terraform continues from the recorded state. |
| A config change had a bad effect (e.g. wrong CIDR) | `git revert <commit>` (or restore the previous `terraform.tfvars` values), then plan and apply. |
| Need the previous VM back after a `-replace` | Not possible from Terraform, because the old boot volume is deleted (`preserve_boot_volume = false`). Take a boot volume backup **before** any `-replace` if there's anything to keep. |
| State file damaged or wrongly edited | The bucket is versioned. List versions with `oci os object list-object-versions -bn fusionmedia-tfstate --prefix fusionmedia/vm/terraform.tfstate`, then download a good one with `oci os object get -bn fusionmedia-tfstate --name fusionmedia/vm/terraform.tfstate --version-id <ID> --file good.tfstate`, then run `terraform state push good.tfstate` (add `-force` only if the serial check refuses and you're sure). |
| Resource deleted outside Terraform | `terraform plan` shows it as "to add". Apply recreates it. For the reserved IP, a new address is allocated, so tell the party. |
