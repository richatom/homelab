# 03 — SSH and Tailscale

**Goal:** SSH from Windows with keys only, Tailscale reachability from anywhere, key expiry disabled, and a documented way back in without a monitor.
**Time:** 30–45 minutes.
**Prerequisites:** [02-thinkpad-os.md](02-thinkpad-os.md) complete; Windows and the ThinkPad on the same LAN.

---

## 1. Windows: install the SSH client and make a key

Open **PowerShell as Administrator** once:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0
```

Expected: `Online: True` and `RestartNeeded: False`. If it says the capability is already installed, that is fine.

Then, in a normal PowerShell window:

```powershell
ssh-keygen -t ed25519 -a 100 -C "windows-laptop"
```

Press Enter for the default path (`C:\Users\<you>\.ssh\id_ed25519`). Set a passphrase; Windows will ask for it when the key is used. If you use a passphrase, load the key into the Windows ssh-agent:

```powershell
Set-Service ssh-agent -StartupType Automatic
Start-Service ssh-agent
ssh-add $env:USERPROFILE\.ssh\id_ed25519
```

Expected: `Identity added`.

**Copy the public key to the ThinkPad** (the first login uses the password from 02):

```powershell
$pub = Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub"
$pub | ssh homelab@192.168.1.10 "umask 077; mkdir -p ~/.ssh; cat >> ~/.ssh/authorized_keys"
```

Expected: one password prompt, then no output. Test key-only login:

```powershell
ssh -o BatchMode=yes homelab@192.168.1.10 hostname
```

Expected: `thinkpad`, with no password prompt. **Do not continue until this works.** If it fails, see Troubleshooting.

---

## 2. ThinkPad: harden OpenSSH

On the ThinkPad:

```bash
sudo install -d -m 700 -o homelab -g homelab /home/homelab/.ssh
sudo chmod 700 /home/homelab/.ssh
sudo chmod 600 /home/homelab/.ssh/authorized_keys
```

Check the file has your public key:

```bash
wc -l /home/homelab/.ssh/authorized_keys
```

Expected: at least `1`.

Create a drop-in instead of editing the main config:

```bash
sudo tee /etc/ssh/sshd_config.d/10-hardening.conf >/dev/null <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowUsers homelab
X11Forwarding no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
sudo sshd -t
```

Expected: no output from `sshd -t`. If it prints an error, fix it before restarting.

```bash
sudo systemctl restart ssh
sudo systemctl status ssh --no-pager
```

Expected: `active (running)`. **Test from Windows in a new PowerShell window before closing the current session:**

```powershell
ssh -o BatchMode=yes homelab@192.168.1.10 "echo ssh-ok"
```

Expected: `ssh-ok`. If it fails, you still have the console; restore:

```bash
sudo rm /etc/ssh/sshd_config.d/10-hardening.conf
sudo systemctl restart ssh
```

> **Lockout warning:** do not disable password authentication until key-only login works. Keep the console or a second SSH session open while you restart `ssh`.

---

## 3. Tailscale

On the ThinkPad:

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --accept-dns=false
```

Expected: a login URL. Open it in the Windows browser, sign in with the same account you will use on Windows and Android, and approve the machine. Then:

```bash
tailscale status
tailscale ip -4
```

Expected: `thinkpad` is listed, and a `100.x.y.z` address is printed. `--accept-dns=false` keeps the server on its public resolvers; we do not want the server's own DNS to depend on Pi-hole or MagicDNS.

On Windows, install Tailscale from <https://tailscale.com/download/windows>, sign in with the same account, and run:

```powershell
tailscale status
tailscale ping thinkpad
ssh -o BatchMode=yes homelab@100.x.y.z hostname
```

Expected: `pong` from `tailscale ping`, and `thinkpad` from `ssh`. Replace `100.x.y.z` with the address from the ThinkPad.

**Get the exact MagicDNS name for Seafile later:**

```bash
tailscale status --json | jq -r '.Self.DNSName' | sed 's/\.$//'
```

Expected: `thinkpad.<tailnet>.ts.net`. Copy it; it goes into `.env` as `SEAFILE_SERVER_HOSTNAME`.

---

## 4. Disable key expiry (do this now)

By default, a Tailscale node key expires after **180 days**. When it expires, the device silently drops off the tailnet. For a headless server, that is a self-inflicted outage.

1. Open <https://login.tailscale.com/admin/machines>.
2. Find `thinkpad`.
3. Open the **⋯** menu at the far right.
4. Choose **Disable key expiry**.

**Verify:** the machine row shows key expiry disabled (or the menu now offers **Enable key expiry**). Record the date and the fact in your notes.

If the key has already expired, re-authenticate on the ThinkPad:

```bash
sudo tailscale up --force-reauth
```

That needs the console or an existing session. With expiry disabled, you should not need it again.

---

## 5. Tailscale SSH as the second way in

OpenSSH and Tailscale are two independent paths. OpenSSH listens on the LAN and the Tailscale IP; Tailscale SSH is built into `tailscaled` and does not use `sshd_config`. If you break OpenSSH, Tailscale SSH can still let you in.

On the ThinkPad:

```bash
sudo tailscale set --ssh
```

Then add an SSH rule to the tailnet policy. In the admin console, **Access Controls** → edit the policy file. For a single-user tailnet, this is the rule Tailscale documents:

```json
{
  "ssh": [
    {
      "action": "accept",
      "src": ["autogroup:member"],
      "dst": ["autogroup:self"],
      "users": ["autogroup:nonroot"]
    }
  ]
}
```

This allows any member to SSH to their own devices as a non-root local user. It does not allow root. If you have a custom ACL that blocks port 22, add an access rule for TCP 22; Tailscale SSH needs both network access and the SSH rule.

From Windows:

```powershell
ssh homelab@100.x.y.z
```

Expected: a shell prompt, authenticated by Tailscale, without your OpenSSH key. The first connection may ask you to confirm the host key.

> **Warning:** enabling Tailscale SSH can cause existing SSH connections to the Tailscale IP to hang. Open a new session. LAN OpenSSH on `192.168.1.10` is unaffected.

**Which path is which:**

| Path | Uses | Works if |
|---|---|---|
| `ssh homelab@192.168.1.10` | OpenSSH on the LAN | You are home and `sshd` is healthy |
| `ssh homelab@100.x.y.z` | OpenSSH over Tailscale | Tailscale is up, you are anywhere |
| Tailscale SSH to `100.x.y.z` | `tailscaled`, not `sshd` | Tailscale is up and the ACL allows it |

---

## 6. Access recovery without a monitor

This is the plan if Tailscale or SSH breaks. It is honest: no software can guarantee access if the network stack, both SSH paths, and the OS are all broken. The goal is to keep at least one remote path alive.

### 6.1 If Tailscale breaks, but the LAN works

You are home, or you can reach the LAN through another device:

```powershell
ssh homelab@192.168.1.10
```

On the server, repair Tailscale:

```bash
sudo systemctl status tailscaled
sudo tailscale status
sudo tailscale up --force-reauth
```

If `tailscaled` will not start, reinstall it:

```bash
sudo apt install --reinstall tailscale
sudo systemctl restart tailscaled
```

### 6.2 If OpenSSH breaks, but Tailscale works

From anywhere:

```powershell
ssh homelab@100.x.y.z
```

If Tailscale SSH is enabled, this uses `tailscaled`, not the broken `sshd`. Repair OpenSSH:

```bash
sudo sshd -t
sudo systemctl status ssh
sudo journalctl -u ssh -n 50 --no-pager
```

Remove the bad drop-in if needed:

```bash
sudo rm /etc/ssh/sshd_config.d/10-hardening.conf
sudo systemctl restart ssh
```

### 6.3 If both Tailscale and OpenSSH break

You need physical access or an out-of-band console. Options, in order:

1. **Console:** a monitor and USB keyboard. This is the reliable last resort. The T530 has VGA and DisplayPort; a small monitor or a TV works.
2. **PiKVM or similar:** HDMI capture + USB HID gives a remote console and BIOS access. It is the only true “no monitor” hardware recovery. It costs money and is not part of the base build; add it only if remote recovery matters more than the cost.
3. **USB rescue:** boot a Debian live USB, start SSH, and repair the installed system. This still needs someone to insert the USB and select it at boot; without a monitor, that is physical access.
4. **Do not rely on:** a second SSH port, a root cron job, or a “magic” network command. If `sshd` and `tailscaled` are both down, none of those can be reached.

### 6.4 Prevent the common causes

- Keep **key expiry disabled** (section 4).
- Keep the **LAN IP fixed** (01).
- Keep **Tailscale SSH** enabled as the independent path (section 5).
- Do not change `sshd_config` without `sshd -t` and a second session.
- Keep the BIOS **Power On with AC Attach** enabled, so a power cut does not leave the machine off.
- Keep a **restic backup** and a tested restore; see [09-backups.md](09-backups.md).

---

## 7. How you know it worked

From Windows, all three:

```powershell
ssh -o BatchMode=yes homelab@192.168.1.10 hostname
ssh -o BatchMode=yes homelab@100.x.y.z hostname
tailscale ping thinkpad
```

Expected: `thinkpad`, `thinkpad`, and `pong`. Then close the lid on the ThinkPad, wait 60 seconds, and repeat the LAN SSH. It must still work.

On the ThinkPad:

```bash
sudo sshd -T | grep -E 'passwordauthentication|permitrootlogin|allowusers'
```

Expected: `passwordauthentication no`, `permitrootlogin no`, `allowusers homelab`.

---

## 8. Three most likely failures

1. **`Permission denied (publickey)` from Windows.** The public key is in the wrong file, has wrong permissions, or the user is not allowed.
   - On the ThinkPad: `ls -ld /home/homelab/.ssh`, `ls -l /home/homelab/.ssh/authorized_keys`, `tail -n 3 /home/homelab/.ssh/authorized_keys`. Fix ownership (`homelab:homelab`), mode (`700` directory, `600` file), and `AllowUsers homelab`. Use `ssh -vvv` on Windows to see which key is offered.
2. **`tailscale up` prints a login URL that never completes.** The browser is on a different account, or the machine is not approved.
   - Open the URL on Windows, sign in with the same identity you will use on the phone, and approve the machine in the admin console. Then `tailscale status` on both sides. If the machine is still not listed, check `sudo systemctl status tailscaled` and `sudo tailscale up --force-reauth`.
3. **Tailscale SSH says “tailnet policy does not permit access.”** The SSH rule is missing or the ACL has no port 22 access.
   - Add the `"ssh"` rule from section 5. If you have a custom policy, add a grant/access rule for TCP 22 from your user to the device. Check the policy editor's preview before saving. Run `tailscale status` on the server; it should show SSH enabled.

---

## 9. Undo / uninstall

- **Undo sshd hardening:** `sudo rm /etc/ssh/sshd_config.d/10-hardening.conf`, then `sudo systemctl restart ssh`. Password login returns; that is less secure.
- **Remove your key:** edit `/home/homelab/.ssh/authorized_keys` and delete the `windows-laptop` line. **Do not do this until another key or console access works.**
- **Undo Tailscale SSH:** `sudo tailscale set --ssh=false`; remove the `"ssh"` rule from the policy.
- **Undo Tailscale:** `sudo tailscale down`; `sudo apt purge tailscale`; remove `/var/lib/tailscale`. The machine leaves the tailnet.
- **Re-enable key expiry:** admin console → Machines → `thinkpad` → **Enable key expiry**.
- **Undo Tailscale Serve (later):** `sudo tailscale serve --https=443 off`, `--https=8443 off`, `--https=10000 off`.
