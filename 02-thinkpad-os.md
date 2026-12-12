# 02 — ThinkPad OS, disk layout, power, and encryption

**Goal:** Debian 13.8 on the 128 GB mSATA SSD, the 500 GB SSD reserved for Seafile, headless boot, lid-close ignored, and BIOS power-on after AC loss.
**Time:** 60–90 minutes.
**Prerequisites:** [01-network-plan.md](01-network-plan.md) read; the 500 GB SSD can be disconnected during install; a USB stick (2 GB+) and a Windows machine to write it.
**Versions checked 2026-12-02:** Debian 13.8. Official docs: <https://www.debian.org/distrib/>.

---

## 1. Encryption decision (read this before installing)

**Chosen: Path A — unencrypted system disk.** The 500 GB data disk is also unencrypted at the block level.

### The conflict, stated plainly

- The server must come back by itself after a power cut, with all services running and no login.
- Full-disk encryption (LUKS) needs a passphrase or key at boot. A passphrase needs a human. A key on the same machine does not protect against theft of the machine.

### The three options

| Option | Unattended boot? | Protects data at rest? | Why I did or did not choose it |
|---|---|---|---|
| **(a) Unencrypted system disk** | **Yes** | No, if the whole machine is stolen | **Chosen.** Meets the stated availability requirement. Physical security plus encrypted restic backups carry the data-protection load. |
| (b) LUKS + dropbear-initramfs remote unlock | No | Yes, strong | The initramfs dropbear server is not Tailscale. After a power cut you must be on the LAN to unlock. The server and all services stay down until then. This breaks requirement 2. |
| (c) Key file on a USB stick at boot | Only while the stick is present and readable | Partly; the key is in the same box | A failed stick or a changed USB port means the machine will not boot after a power cut. A stolen machine usually includes the stick. Adds a single point of failure for little gain. |

### What this means in practice

- If the ThinkPad is stolen, the live disks are readable. The restic backup drives are encrypted and can be stored elsewhere.
- If you later decide theft is the bigger threat, the only strong option is (b), and you must accept manual unlocks after every power loss. Do not choose (b) and then expect unattended recovery.
- Optional later upgrade: LUKS-encrypt only the 500 GB data disk with a key file stored on the unencrypted system disk. That auto-unlocks at boot and protects a *removed* data disk, but not a stolen whole machine. It adds complexity; do it only if you have a specific reason.
- Use Seafile **encrypted libraries** for sensitive files if you want at-rest protection inside Seafile without changing the boot model.

**Decision recorded:** Path A. If you want Path B, stop now and rewrite the boot plan before installing.

---

## 2. BIOS settings

Enter BIOS with **F1** at the Lenovo/ThinkPad logo. Use **F12** for the one-time boot menu. A USB keyboard works; the T530 has no issue with F1.

Set:

1. **Config → Power → Power On with AC Attach = Enabled.**
   This is Lenovo's name for “power on after AC loss.” Without it, the machine stays off after a power cut until you press the power button. Lenovo's own support article describes the same setting; it is normally disabled to prevent unexpected power-on, which is exactly what a server wants.
2. **Config → Power → Wake on LAN = Disabled** unless you need it. Tailscale is the remote path; Wake-on-LAN is not.
3. **Startup → Boot = Both** or **UEFI Only**. Use UEFI for the Debian install. If the T530's early UEFI refuses the USB, use **Legacy Only** and install Debian in BIOS mode; the rest of this guide works, but device names and the bootloader path differ.
4. **Startup → UEFI/Legacy Boot Priority = UEFI First** (if available).
5. **Security → Secure Boot = Disabled** if the Debian installer does not boot with it enabled. Debian supports Secure Boot, but the T530's implementation is old; disabling it is simpler for a home server.
6. **Security → Computrace = Disabled** if present. It is a persistence mechanism you do not need. Do not enable it.
7. Set a **BIOS supervisor password** and store it in your password manager. It stops someone from changing the boot order or the power setting. If you forget it, clearing it may require a service visit; decide whether that trade-off is worth it.
8. **Date/time:** set UTC. Debian uses UTC in the BIOS and local time in userspace.

Save and exit (F10). Insert the Debian USB.

> **No monitor after this:** the BIOS setting is the only part that needs a screen. Once Debian is installed and SSH/Tailscale work, use [03-ssh-tailscale.md](03-ssh-tailscale.md) for remote access and recovery.

---

## 3. Make the Debian USB

On Windows:

1. Download the **Debian 13.8 netinst** image from <https://www.debian.org/distrib/>. The current directory is <https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/>.
2. Download `SHA512SUMS` from the same directory.
3. Verify in PowerShell (adjust the file names to the current ones):

   ```powershell
   Get-FileHash .\debian-13.8.0-amd64-netinst.iso -Algorithm SHA512
   Select-String -Path .\SHA512SUMS -Pattern 'netinst'
   ```

   The hash must match the line for `debian-13.8.0-amd64-netinst.iso`.
4. Write the ISO to the USB with **Rufus** (GPT/UEFI) or **balenaEtcher**. This erases the USB; that is expected.
5. Eject it safely.

> **DESTRUCTIVE:** writing the ISO erases the USB stick. Confirm the drive letter twice.

---

## 4. Install Debian 13.8

1. With the 500 GB SSD **physically disconnected**, boot the USB via **F12**. This prevents installing the bootloader or the OS onto the wrong disk.
2. Choose **Install** (not graphical install) for a headless server. The text installer is enough.
3. Language, location, keymap: your choice. Use `Europe/London` if you are in the UK.
4. **Hostname:** `thinkpad`.
5. **Domain name:** `lan`.
6. **Root password:** a long random password. Store it in your password manager. Root SSH login will be disabled later; this password is for console recovery.
7. **Full name / username:** `homelab`.
8. **Password:** a long random password. You will use the SSH key after this; the password is for the console and the first key copy.
9. **Time zone:** `Europe/London` (or your zone).
10. **Partitioning:** **Manual**. Only `/dev/sda` (the 128 GB mSATA) should be visible.
    - Create a **1 GB EFI system partition** (`/dev/sda1`, `efi`).
    - Create an **ext4 root partition** using the rest (`/dev/sda2`, `/`). Do **not** create a swap partition; use a swap file.
    - Write the changes and confirm.
11. **Package manager / mirror:** your country's mirror.
12. **Software selection:** uncheck everything except **SSH server** and **standard system utilities**. No desktop.
13. **GRUB:** install to `/dev/sda` (the 128 GB disk).
14. Finish, remove the USB, reboot.

**Expected prompt:** a text login on `thinkpad login:`. Log in as `homelab`.

> If the installer cannot find the mSATA disk, check BIOS → Config → Serial ATA → SATA Controller Mode. Use **AHCI**, not RAID. If it cannot find the USB, use Legacy boot or a different USB 2.0 port.

---

## 5. First boot and the 500 GB data disk

Log in on the console (or SSH after 03). Then:

### 5.1 Update and install the tools

```bash
sudo apt update
sudo apt full-upgrade -y
sudo apt install -y \
  ca-certificates curl gnupg lsb-release jq \
  htop vim rsync restic rclone \
  smartmontools lm-sensors ethtool \
  bind9-dnsutils bzip2 openssl \
  unattended-upgrades
```

Expected: `Reading package lists... Done` and no unmet dependencies.

### 5.2 Connect and identify the 500 GB disk

Connect the 500 GB SSD. **Do not format the wrong disk.**

```bash
lsblk -o NAME,SIZE,MODEL,SERIAL,MOUNTPOINT
```

Expected: the 128 GB disk is `sda`; the 500 GB disk is `sdb` (or vice versa). Confirm by size and model. If both are the same size, stop and use the serial numbers.

> **DESTRUCTIVE:** `wipefs`, `parted`, and `mkfs` erase the selected disk. Confirm the device name with `lsblk` immediately before each command. A wrong `sdb` can erase the 128 GB OS disk if the names swapped.

Format the 500 GB disk as one ext4 partition:

```bash
sudo wipefs -a /dev/sdb
sudo parted -s /dev/sdb mklabel gpt
sudo parted -s /dev/sdb mkpart primary ext4 0% 100%
sudo mkfs.ext4 -L seafile-data /dev/sdb1
```

Get the UUID:

```bash
sudo blkid /dev/sdb1
```

Expected: `UUID="..." TYPE="ext4" LABEL="seafile-data"`.

Create the mount point and add it to `/etc/fstab`:

```bash
sudo mkdir -p /srv/seafile
echo 'UUID=CHANGE_ME /srv/seafile ext4 defaults,noatime,nofail,x-systemd.device-timeout=10s 0 2' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount -a
findmnt /srv/seafile
```

Expected: `findmnt` shows `/dev/sdb1` on `/srv/seafile` with `rw,noatime`.

> Use `nofail` so a missing data disk does not stop the OS from booting. The service will fail loudly and the healthcheck will catch it; that is better than an unbootable server.

### 5.3 Swap file, not a swap partition

```bash
sudo fallocate -l 4G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

Set a low swappiness for a server with 16 GB RAM:

```bash
echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-homelab.conf
sudo sysctl --system
```

**Verify:**

```bash
free -h
swapon --show
```

Expected: 4.0Gi swap, used 0B.

### 5.4 Trim, time, journal, SMART

```bash
sudo systemctl enable --now fstrim.timer
sudo systemctl enable --now smartd
sudo systemctl enable --now systemd-timesyncd
timedatectl
```

Limit the journal so logs cannot fill the small OS disk:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
sudo tee /etc/systemd/journald.conf.d/99-size.conf >/dev/null <<'EOF'
[Journal]
SystemMaxUse=500M
SystemMaxFileSize=50M
EOF
sudo systemctl restart systemd-journald
```

**Verify:** `journalctl --disk-usage` shows under 500M.

### 5.5 Unattended security updates

```bash
sudo dpkg-reconfigure --priority=low unattended-upgrades
```

Answer **Yes**. Then confirm:

```bash
cat /etc/apt/apt.conf.d/20auto-upgrades
```

Expected: `APT::Periodic::Update-Package-Lists "1";` and `APT::Periodic::Unattended-Upgrade "1";`.

This does not reboot automatically. Kernel updates wait for your next planned reboot; that is deliberate for a server.

### 5.6 Hostname and hosts file

```bash
hostnamectl
```

Expected: `Static hostname: thinkpad`. If not:

```bash
sudo hostnamectl set-hostname thinkpad
```

Add a local entry:

```bash
echo '127.0.1.1 thinkpad.lan thinkpad' | sudo tee -a /etc/hosts
```

---

## 6. Headless power behaviour

### 6.1 Ignore the lid

```bash
sudo mkdir -p /etc/systemd/logind.conf.d
sudo tee /etc/systemd/logind.conf.d/10-headless.conf >/dev/null <<'EOF'
[Login]
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
HandleLidSwitchDocked=ignore
IdleAction=ignore
EOF
sudo systemctl restart systemd-logind
```

**Verify the merged config:**

```bash
systemd-analyze cat-config systemd/logind.conf | grep -E 'HandleLidSwitch|IdleAction'
```

Expected: all three `HandleLidSwitch*` are `ignore`.

Close the lid, wait 60 seconds, and SSH in from Windows. The server must still answer. Reopen the lid.

### 6.2 Mask the sleep targets

This prevents a manual `systemctl suspend` or a desktop tool from suspending the server:

```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
```

**Verify:**

```bash
systemctl status sleep.target
```

Expected: `Loaded: masked`. This is reversible (see Undo).

### 6.3 BIOS power-on and UPS

- **BIOS:** `Config → Power → Power On with AC Attach = Enabled` (section 2). Test it: shut down, unplug the charger, plug it back in. The ThinkPad should power on by itself.
- **UPS:** worth it, but optional. The T530's battery is a small built-in UPS if it still holds a charge. Check:

  ```bash
  cat /sys/class/power_supply/BAT0/status
  cat /sys/class/power_supply/BAT0/capacity
  ```

  If the battery is healthy, a short outage may be ridden out. If it is dead, a small 650 VA UPS gives 10–30 minutes and protects against corruption. A USB UPS with NUT can shut the server down gracefully, but NUT adds configuration; a UPS alone is still worth it. Do not rely on an old laptop battery as the only protection.
- **Without a UPS:** ext4 journaling and restic backups make a power cut survivable, but a cut during a write can still corrupt the database. The backup is the recovery path.

---

## 7. How you know it worked

From the console or SSH:

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT
df -h / /srv/seafile
free -h
systemd-analyze cat-config systemd/logind.conf | grep HandleLidSwitch
sudo systemctl is-enabled fstrim.timer smartd systemd-timesyncd
```

Expected:

- `sda` has the 1 GB EFI partition and the ext4 root; `sdb1` is `ext4` with label `seafile-data`, mounted at `/srv/seafile`.
- `/` has at least 40 GB free; `/srv/seafile` is nearly empty (under 1%).
- 4 GB swap, 0 used.
- All three lid settings are `ignore`.
- `fstrim.timer`, `smartd`, and `systemd-timesyncd` are `enabled`.

Then reboot:

```bash
sudo reboot
```

Wait 60 seconds, SSH from Windows (`ssh homelab@192.168.1.10`), and confirm `uptime` is short and `findmnt /srv/seafile` still works. The server booted without a login.

---

## 8. Three most likely failures

1. **The T530 will not boot the Debian USB in UEFI mode.** It drops to a BIOS boot menu or shows “no bootable device.”
   - Use **F12**, choose the USB under the **Legacy** entry, and install in Legacy mode. Or update the T530 BIOS from Lenovo and retry UEFI. If you install Legacy, GRUB goes to the MBR and the EFI partition is unused; adjust the disk layout accordingly.
2. **The installer cannot see the 500 GB or 128 GB disk.** The SATA mode is RAID, or the mSATA is not seated.
   - BIOS → Config → Serial ATA → **AHCI**. Reseat the mSATA. Check `lsblk` in the installer shell. If the 500 GB disk appears as `/dev/sda` and the 128 GB as `/dev/sdb`, adjust every disk command; use sizes and models, not names.
3. **The server suspends when the lid closes, or does not power on after AC returns.** The logind drop-in is not loaded, or the BIOS setting is off.
   - `systemd-analyze cat-config systemd/logind.conf | grep HandleLidSwitch`; if it shows `suspend`, the drop-in filename or section is wrong. Check `[Login]`, not `[login]`. For power-on, re-enter BIOS and confirm **Power On with AC Attach** is Enabled, then test with the charger, not the battery.

---

## 9. Undo / uninstall

- **Undo lid masking:**
  ```bash
  sudo systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target
  ```
- **Undo the lid drop-in:** remove `/etc/systemd/logind.conf.d/10-headless.conf`, then `sudo systemctl restart systemd-logind`.
- **Undo the static IP:** see [01-network-plan.md](01-network-plan.md), section 8.
- **Undo the data disk:** **DESTRUCTIVE.** `sudo umount /srv/seafile`, remove its `/etc/fstab` line, then `sudo wipefs -a /dev/sdb1` only if you intend to erase it. Do not run this on the OS disk.
- **Undo the swap file:** `sudo swapoff /swapfile`, remove the `/etc/fstab` line, `sudo rm /swapfile`.
- **Undo the OS:** reinstall Debian. There is no partial uninstall for the OS.
- **Undo the BIOS change:** set **Power On with AC Attach** back to Disabled. Do not clear the BIOS password unless you have recorded it.
