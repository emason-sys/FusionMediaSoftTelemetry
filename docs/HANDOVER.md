# Handover runbook

Two parts: what Eric does to hand the VM over, and a guide to send to the external party.

---

## Part A: Eric's handover steps (key swap)

Run everything from WSL, inside `~/projects/FusionMediaSoftTelemetry`, on the `main` branch.

### A1. Collect from the party

- Their SSH **public** key: the one line from their `.pub` file. Ask for ed25519. If they need to make one:
  `ssh-keygen -t ed25519 -a 100 -C "<name>@<company>"`, then send `~/.ssh/id_ed25519.pub`.
  **Never** accept a private key. If one arrives, tell them it's compromised and to generate a new pair.
- Fixed source IP ranges, if they have any. These go into `ssh_allowed_cidrs`.
- Inbound application ports they need, if any. These go into `app_tcp_ports`, which is empty by default.

### A2. Validate the key

Save exactly what they sent to a file, then check it:
```bash
nano ~/fusionmedia-party.pub          # paste the single line, save (Ctrl+O, Enter, Ctrl+X)

grep -c 'PRIVATE KEY' ~/fusionmedia-party.pub   # must print 0
grep -c . ~/fusionmedia-party.pub                # must print 1 (one line only)
ssh-keygen -l -f ~/fusionmedia-party.pub         # must print a fingerprint
```
**Good:** `256 SHA256:AbC...xyz name@company (ED25519)`. For RSA, the first number must be **3072 or more**.
**Reject it if** `grep` finds `PRIVATE KEY`, the file has more than one line, or `ssh-keygen` says `is not a public key file`.
Note the `SHA256:...` fingerprint. You'll record it in A8.

### A3. Decide whether to keep your own key

**Recommended: remove your key.** The party owns the VM, so your access should go. You still control the network,
firewall and disk through Terraform and the Console. If you've agreed a support period, you can keep both keys
for now and remove yours later with the same procedure, but only before they have data on the VM. After that, ask them
to remove it from `~fmadmin/.ssh/authorized_keys`.

### A4. Update `terraform.tfvars`

```bash
cp terraform.tfvars terraform.tfvars.bak-$(date +%Y%m%d)      # rollback copy (git-ignored)
nano terraform.tfvars
```
Change `ssh_public_keys` so it holds **only** their key:
```hcl
ssh_public_keys = ["ssh-ed25519 AAAA...their key... name@company"]
```
To keep both keys (see A3), use `ssh_public_keys = ["<their key>", "<your key>"]`.
In the same edit, set `ssh_allowed_cidrs` and `app_tcp_ports` if the party gave you ranges or ports.

Check the file:
```bash
grep -E '^(ssh_public_keys|ssh_allowed_cidrs|app_tcp_ports)' terraform.tfvars
```

### A5. Plan the rebuild

Cloud-init only runs on first boot, and the instance deliberately ignores key changes. A rebuild is therefore the
only way Terraform applies the new key:
```bash
git checkout main && git pull
terraform plan -replace=oci_core_instance.vm -out tfplan
```
**Expected:**
- `oci_core_instance.vm` **must be replaced**.
- `oci_core_public_ip.vm` **will be updated in-place**, because the reserved IP moves to the new VM.
- If you changed `ssh_allowed_cidrs` or `app_tcp_ports`, NSG rules are added or removed.
- The summary should be close to `Plan: 1 to add, 1 to change, 1 to destroy.` (more if NSG rules changed).

**Stop** if anything else is destroyed, especially `oci_kms_*` or `oci_core_public_ip` (they're protected and should error).

### A6. Apply

```bash
terraform apply tfplan
```
This takes 2 to 4 minutes, then you **wait about 10 minutes** for first boot (updates, hardening, one reboot).
- **Same public IP:** the reserved IP is kept.
- **The boot volume is wiped.** This is safe only because nothing of theirs is on it yet.
- **New SSH host key:** clear the old one from your machine, or SSH warns `REMOTE HOST IDENTIFICATION HAS CHANGED`:
  ```bash
  ssh-keygen -R "$(terraform output -raw public_ip)"
  ```
If a "Failed to save state" / connection reset appears, run `terraform state push errored.tfstate` **before anything else**
(see `docs/PROVISIONING_RECORD.md`).

### A7. Verify

From your laptop, after about 10 minutes:
```bash
IP=$(terraform output -raw public_ip)

# 1. The new VM carries exactly their key (reads the cloud-init the instance booted with):
oci compute instance get --instance-id "$(terraform output -raw instance_id)" \
  --query 'data.metadata.user_data' --raw-output | base64 -d | grep -A3 ssh_authorized_keys

# 2. Your key no longer works (if you removed it):
ssh -i ~/.ssh/fusionmedia_test fmadmin@$IP           # expect: Permission denied (publickey)

# 3. Only the expected ports are open:
nmap -Pn -T4 --top-ports 1000 $IP                    # expect: 22/tcp open (+ any agreed ports)

# 4. Host key fingerprint to send the party:
ssh-keyscan -t ed25519 $IP 2>/dev/null | ssh-keygen -lf -
```
Then ask the party to log in (`ssh fmadmin@<IP>`) and confirm that it works.

### A8. Send the party their details, and record the handover

Send them **Part B** below with these filled in:
- **IP address:** `terraform output -raw public_ip`
- **User:** `fmadmin`
- **Open ports:** 22, plus any agreed ports
- **Host key fingerprint:** from A7 step 4. They should check that it matches on first connect.

Use a channel you trust. Record the date, their key fingerprint (A2), the contact, and which keys are authorised.
Then delete `~/fusionmedia-party.pub` and your `terraform.tfvars.bak-*` once all is well.

### A9. Rollback

| Problem | Fix |
|---|---|
| The party can't log in (wrong or garbled key), and they haven't used the VM yet | Get a corrected key and repeat A2 to A7. To regain your own access meanwhile, put your key back (`cp terraform.tfvars.bak-<date> terraform.tfvars`) and repeat A5 to A6. |
| `apply` failed partway through | Fix the cause and run `terraform plan -out tfplan && terraform apply tfplan`. The reserved IP reattaches when the new instance exists. |
| The party already has data on the VM and needs a key changed | **Don't** use `-replace`. They edit `~fmadmin/.ssh/authorized_keys` themselves. If nobody can log in, follow "Locked out completely" in `docs/DEPLOYMENT_RUNBOOK.md` Phase 8. |

### After handover

- The party owns everything inside the OS. Infrastructure (network, firewall, disk, IP) stays in Terraform with you.
- Cloud Guard, Vulnerability Scanning findings, flow logs and budget alerts remain visible to you in OCI.
- Do **not** run `-replace` on the instance after handover; it would destroy their data.
- To revoke access in an emergency: remove the SSH rule (set `ssh_allowed_cidrs` to a single unused /32 and apply),
  or stop the instance in the Console.

---

## Part B: Guide for the external party

> **Your server**
>
> - Address: `<PUBLIC_IP>` (static)
> - Server host key fingerprint: `<SHA256:...>` (check it matches the first time you connect)
> - User: `fmadmin` (has passwordless `sudo`)
> - Login: SSH key only, with the key you sent us. Passwords and `root` logins are disabled.
> - Open inbound ports: `22/tcp` (SSH) `<plus any agreed ports>`
> - OS: Ubuntu 24.04 LTS, 4 vCPUs (2 OCPU), 8 GB RAM, 50 GB encrypted disk, timezone Europe/London
>
> **Connect**
> ```bash
> ssh -i ~/.ssh/id_ed25519 fmadmin@<PUBLIC_IP>
> ```
>
> **What is already set up**
> - Firewall `ufw`: inbound denied except SSH (rate-limited) and agreed ports. Our cloud firewall also filters traffic,
>   so to open a new port **ask us** as well as running `sudo ufw allow <port>/tcp`.
> - `fail2ban`: repeated failed SSH logins ban the source IP for 1 hour (increasing on repeat).
>   If you lock yourself out, wait or contact us.
> - Automatic security updates daily; if a reboot is needed it happens at **04:00 UK time**.
>   Disable with `sudo sed -i 's/Automatic-Reboot "true"/Automatic-Reboot "false"/' /etc/apt/apt.conf.d/52unattended-upgrades-local`
>   if you'd rather reboot yourself.
> - `auditd` logs logins, sudo use and changes to users/SSH config; time is synced by `chrony`.
> - Outbound internet is limited to HTTP/HTTPS (ports 80/443). Ask us if you need anything else.
>
> **Please**
> - Keep your private key safe, with a passphrase. Never share it, including with us.
> - To add a colleague: create their own user with their own key rather than sharing yours:
>   ```bash
>   sudo adduser --disabled-password <user>
>   sudo install -d -m 700 -o <user> -g <user> /home/<user>/.ssh
>   echo "<their public key>" | sudo tee /home/<user>/.ssh/authorized_keys
>   sudo chown <user>:<user> /home/<user>/.ssh/authorized_keys && sudo chmod 600 /home/<user>/.ssh/authorized_keys
>   # SSH only allows listed users:
>   sudo sed -i 's/^AllowUsers .*/& <user>/' /etc/ssh/sshd_config.d/00-hardening.conf && sudo sshd -t && sudo systemctl reload ssh
>   ```
> - Don't re-enable password login or root login.
> - Tell us if you need more CPU, memory or disk, or a fixed IP range to restrict SSH to.
