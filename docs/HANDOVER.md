# Handover runbook

Two parts: what Eric does to hand the VM over, and a guide to send to the external party.

---

## Part A: Eric's handover steps

1. **Ask the party for an SSH public key** (ed25519 preferred). Ask for the `.pub` file content only, never a private
   key. If they send a private key by mistake, tell them to generate a new pair.
   ```bash
   ssh-keygen -t ed25519 -C "<name>@<company>"   # they run this; they send ~/.ssh/id_ed25519.pub
   ```
2. **Ask whether they have fixed source IP ranges.** If yes, set `ssh_allowed_cidrs` to them. If not, leave
   `0.0.0.0/0` (key-only SSH, fail2ban and ufw rate limiting still apply) and revisit later.
3. **Ask which application ports they need**, if any. Keep `app_tcp_ports = []` until they ask.
4. **Swap the key and rebuild**, so your test key and any test changes are gone:
   ```bash
   # terraform.tfvars
   ssh_public_keys = ["ssh-ed25519 AAAA... their-key"]

   terraform plan  -replace=oci_core_instance.vm -out tfplan
   terraform apply tfplan
   ```
   The reserved public IP is kept, so the address you give them does not change. The rebuild wipes the boot volume:
   only do this before they start using the VM.
   (Alternative without a rebuild: SSH in and replace `~fmadmin/.ssh/authorized_keys` with their key.)
5. **Verify** that your own key is now refused: `ssh fmadmin@<ip>` should fail with `Permission denied (publickey)`.
6. **Send them Part B**, filling in the IP, user name and the open ports. Send the IP and user name over a channel
   you trust, separately from anything public.
7. **Record** the handover date, the key fingerprint (`ssh-keygen -lf their_key.pub`) and the contact in your notes.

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
