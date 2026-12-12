# 09 — Backups (restic, two HDDs)

**Goal:** encrypted restic backups of Seafile, Syncthing, Pi-hole, Compose/env, and the host config; a tested restore; and an honest 3-2-1 plan with two small drives.
**Time:** 45–90 minutes, plus the first full backup.
**Prerequisites:** [06-seafile.md](06-seafile.md), [07-syncthing.md](07-syncthing.md), and [08-monitoring.md](08-monitoring.md) complete; both external HDDs available.
**Versions checked 2026-12-02:** restic 0.20.0. Official docs: <https://restic.readthedocs.io/en/stable/>.

---

## 1. Capacity: what actually fits

> **A preflight is not a guarantee.** With at least one snapshot already in A, `backup.sh` refuses to start if A has less than 15 GiB free; that is a floor for an incremental snapshot. On an **empty** repository, it estimates the bytes in the backup paths and requires that much free before the first run. Neither check is proof that the backup will finish; check `df` and `restic snapshots` before the first run.

Manufacturers sell decimal gigabytes; `df` shows binary GiB.

| Drive | Decimal | Raw GiB | ext4 with `-m 0` (about) |
|---|---|---|---|
| Backup A, 500 GB HDD | 500 GB | 465.7 GiB | **~459 GiB** |
| Backup B, 300 GB HDD | 300 GB | 279.4 GiB | **~275 GiB** |
| Combined | 800 GB | 745.1 GiB | **~734 GiB** |

`-m 0` removes the 5% root reserve. These are backup drives, not a root filesystem; the reserve buys nothing. Expect a little less after ext4 metadata and restic's own index/pack overhead. **Record the real `df -h` numbers on paper** and use those in the table below.

| Data | Where it lives | Budget |
|---|---|---|
| Seafile blocks + history | `/srv/seafile` on the 500 GB internal SSD | up to **380 GiB** real disk, even though the user quota is 400 GB (372.5 GiB logical) |
| Seafile database | `/var/lib/seafile-mysql` on the 128 GB SSD | a few GiB |
| Seafile config | `/srv/seafile/seafile-data/seafile/conf` | megabytes |
| Syncthing config + versions + game saves | `/srv/syncthing` on the 128 GB SSD | usually a few GiB; versions are bounded by 30 days |
| Pi-hole config + gravity DB | `/srv/homelab/compose/pihole/etc-pihole` | hundreds of MB |
| Compose, `.env`, scripts | `/srv/homelab` | megabytes |
| Host config | `/etc`, `/home/homelab`, `/root/.config/rclone`, `/var/lib/tailscale` | a few GiB |
| Total non-Seafile | | roughly **10–30 GiB** |

**What fits where:**

- **A (~459 GiB):** a full copy of everything, including all of `/srv/seafile`, plus several daily/weekly snapshots. 380 + 30 = 410 GiB of data; 459 leaves ~49 GiB for restic overhead and a few changed-file snapshots. It fits, but not with months of every version. Retention is bounded (section 5).
- **B (~275 GiB):** normally **critical data only**: `/etc`, home, Compose/env, Pi-hole config, Syncthing config, Seafile DB dump, Tailscale state, and Seafile config. That is ~10–30 GiB. A **full** Seafile copy on B is allowed only if `/srv/seafile` is **≤220 GiB** and the free-space check passes. 220 GiB + 30 GiB critical = 250 GiB; 275 leaves ~25 GiB for restic overhead. This is a hard check in `backup.sh`, not a guess.
- **Total:** ~734 GiB across both drives, not one 734 GiB pool. A and B are separate repositories; do not span them or stripe them.

> **The Seafile UI does not show this.** It shows the user's logical library usage against the 400 GB quota, not `df` and not the block store. Use `df -h /srv/seafile` and `du -sh /srv/seafile/seafile-data/seafile-data` for the real numbers.

---

## 2. Format the backup drives

> **DESTRUCTIVE:** `wipefs`, `parted`, and `mkfs` erase the selected drive. Confirm the device with `lsblk` immediately before each command. The backup drives are **not** the ThinkPad's internal disks.

Connect one drive at a time. Identify it:

```bash
lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN
```

Expected: an external USB drive with the size you expect. Note its `/dev/sdX` name and serial. Do **not** trust the letter; `sdc` can become `sdd`.

For **A** (replace `/dev/sdX`):

```bash
sudo wipefs -a /dev/sdX
sudo parted -s /dev/sdX mklabel gpt
sudo parted -s /dev/sdX mkpart primary ext4 0% 100%
sudo mkfs.ext4 -m 0 -L BACKUP-A /dev/sdX1
```

Repeat for **B**, with `-L BACKUP-B`.

Get the UUIDs:

```bash
sudo blkid /dev/sdX1
```

Expected: `LABEL="BACKUP-A"` or `BACKUP-B`, with a `UUID`.

Create mount points and fstab entries:

```bash
sudo mkdir -p /mnt/backup-a /mnt/backup-b
echo 'UUID=CHANGE_A /mnt/backup-a ext4 defaults,noatime,nofail,x-systemd.device-timeout=10s 0 2' | sudo tee -a /etc/fstab
echo 'UUID=CHANGE_B /mnt/backup-b ext4 defaults,noatime,nofail,x-systemd.device-timeout=10s 0 2' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount -a
findmnt /mnt/backup-a /mnt/backup-b
df -h /mnt/backup-a /mnt/backup-b
```

Expected: both mounted; **about 459G** and **275G** total, with almost all available. `nofail` means a missing backup drive does not stop the OS from booting. That is deliberate.

Protect the mount points:

```bash
sudo chmod 700 /mnt/backup-a /mnt/backup-b
```

---

## 3. Restic password and repositories

Install restic 0.20.0 from the official release, not a distribution package:

```bash
cd /tmp
curl -LO https://github.com/restic/restic/releases/download/v0.20.0/restic_0.20.0_linux_amd64.bz2
curl -LO https://github.com/restic/restic/releases/download/v0.20.0/SHA256SUMS
grep 'restic_0.20.0_linux_amd64.bz2' SHA256SUMS | sha256sum -c -
bunzip2 restic_0.20.0_linux_amd64.bz2
sudo install -m 0755 restic_0.20.0_linux_amd64 /usr/local/bin/restic
restic version
```

Expected: `restic 0.20.0 compiled with go...`. If the checksum fails, stop; do not install the binary. If the release asset name has changed, read the release page and use the exact name; do not guess.

Generate the repository password **once**:

```bash
sudo install -d -m 0750 -o root -g root /etc/homelab
(umask 077; openssl rand -base64 48 | sudo tee /etc/homelab/restic-password >/dev/null)
sudo chmod 600 /etc/homelab/restic-password
sudo wc -c /etc/homelab/restic-password
```

Expected: about 65 bytes. **Copy this password into your password manager and onto paper now.** If the OS disk dies and the only copy is on the OS disk, the backup repositories are unrecoverable. This is the single most important secret in the build.

Initialize each repository:

```bash
mountpoint -q /mnt/backup-a || { echo "connect and mount backup A first"; exit 1; }
mountpoint -q /mnt/backup-b || { echo "connect and mount backup B first"; exit 1; }
sudo mkdir -p /mnt/backup-a/restic /mnt/backup-b/restic
sudo restic -r /mnt/backup-a/restic --password-file /etc/homelab/restic-password init
sudo restic -r /mnt/backup-b/restic --password-file /etc/homelab/restic-password init
```

Expected: `created restic repository ...` for each. Do not initialize the same repository twice; `init` refuses if it already exists.

**Verify:**

```bash
sudo restic -r /mnt/backup-a/restic --password-file /etc/homelab/restic-password snapshots
sudo restic -r /mnt/backup-b/restic --password-file /etc/homelab/restic-password snapshots
```

Expected: no snapshots yet, and no error.

---

## 4. What is backed up, and where

| Path | A (full) | B (critical) | Why |
|---|---|---|---|
| `/etc` | yes | yes | Host config, including sshd, logind, fstab, systemd units |
| `/home/homelab` | yes | yes | User config and SSH public keys |
| `/root/.config/rclone` | yes | yes | WebDAV remote config; contains the Seafile password, so the repo is encrypted |
| `/srv/homelab` | yes | yes | Compose files, `.env`, scripts; `.env` is a secret |
| `/srv/seafile` | yes | only if `BACKUP_B_FULL_SEAFILE=1` and it fits | Seafile blocks + history + config |
| `/srv/syncthing` | yes | **config only** | Game saves and `.stversions`; B takes `/srv/syncthing/config` only |
| `/var/backups/homelab` | yes | yes | Seafile database dumps and the `last-success` marker |
| `/var/lib/tailscale` | yes | yes | Tailscale state, so the node identity can be restored |

**What is not backed up:**

- Docker images and build cache. They are reproducible from the Compose files and registries.
- The Debian OS itself. Reinstall from [02-thinkpad-os.md](02-thinkpad-os.md).
- `/proc`, `/sys`, `/dev`, `/run`, and logs. They are runtime state.
- The 128 GB disk as a block image. A bare-metal image would be large and not more useful than a reinstall.

**Database first, data second.** `backup.sh` dumps the three Seafile databases before restic runs. A database dump that is consistent matters more than a file copy of a live InnoDB directory; copying the live MariaDB files without a dump can produce an unrestorable database. The dump is gzipped and checked with `gzip -t` before it is included.

---

## 5. Retention, checks, and the schedule

Create the units:

```bash
sudo tee /etc/systemd/system/homelab-backup.service >/dev/null <<'EOF'
[Unit]
Description=Homelab nightly backup
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=root
ExecStart=/srv/homelab/scripts/backup.sh
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
EOF

sudo tee /etc/systemd/system/homelab-backup.timer >/dev/null <<'EOF'
[Unit]
Description=Run homelab backup nightly

[Timer]
OnCalendar=*-*-* 03:15:00
Persistent=true
RandomizedDelaySec=30m

[Install]
WantedBy=timers.target
EOF

sudo tee /etc/systemd/system/homelab-health.service >/dev/null <<'EOF'
[Unit]
Description=Homelab healthcheck
After=docker.service tailscaled.service

[Service]
Type=oneshot
User=root
ExecStart=/srv/homelab/scripts/healthcheck.sh
EOF

sudo tee /etc/systemd/system/homelab-health.timer >/dev/null <<'EOF'
[Unit]
Description=Run homelab healthcheck every 15 minutes

[Timer]
OnCalendar=*:0/15
Persistent=true

[Install]
WantedBy=timers.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now homelab-backup.timer homelab-health.timer
```

**Verify:**

```bash
systemctl list-timers --all | grep -E 'homelab-(backup|health)'
sudo systemctl start homelab-backup.service
sudo journalctl -u homelab-backup.service -n 80 --no-pager
```

Expected: both timers listed; the manual run ends with `backup complete`. The first run can take a long time.

**Retention in `prune.sh`:** A keeps 7 daily, 4 weekly, and 3 monthly snapshots; B keeps 7 daily, 4 weekly, and 6 monthly. That is a **bounded** history, not every version forever. Seafile's own history is separate and is bounded by `keep_days=90` and the 30-day library trash. Prune removes unreferenced restic data; `forget` alone does not free space.

**Checks:**

- `restic check` runs weekly on A; on the first Sunday of the month it reads a 5% data subset. A full data check is slow; do it quarterly if you can.
- `restic check` catches repository damage; it does not prove the application data is restorable. **Only a restore test proves that.**

---

## 6. Test restore (do this before trusting the backup)

List snapshots:

```bash
sudo restic -r /mnt/backup-a/restic --password-file /etc/homelab/restic-password snapshots
```

Expected: at least one snapshot with a recent timestamp.

Restore one file to a scratch directory:

```bash
sudo rm -rf /tmp/restore-test
sudo restic -r /mnt/backup-a/restic --password-file /etc/homelab/restic-password \
  restore latest --target /tmp/restore-test \
  --include '/srv/homelab/compose/pihole/docker-compose.yml'
sudo find /tmp/restore-test -type f
sudo diff /tmp/restore-test/srv/homelab/compose/pihole/docker-compose.yml \
  /srv/homelab/compose/pihole/docker-compose.yml
```

Expected: the file exists and `diff` prints nothing. If it differs, the live file changed after the snapshot; that is normal. The restore itself succeeded.

**Restore the Seafile database** (only in a real recovery, or in a test container):

1. Stop Seafile and Seahub, but leave MariaDB running:
   ```bash
   cd /srv/homelab/compose/seafile
   sudo docker compose --env-file /srv/homelab/.env stop seafile
   ```
2. **DESTRUCTIVE:** the dump contains `CREATE DATABASE`/`USE` for the three databases and overwrites them. Confirm the dump is the one you want:
   ```bash
   ls -lh /var/backups/homelab/seafile-db-*.sql.gz
   ```
3. Restore:
   ```bash
   sudo gunzip -c /var/backups/homelab/seafile-db-TIMESTAMP.sql.gz \
     | sudo docker compose --env-file /srv/homelab/.env \
         -f /srv/homelab/compose/seafile/docker-compose.yml exec -T db \
         sh -c 'exec mariadb -uroot -p"$MYSQL_ROOT_PASSWORD"'
   ```
4. Start Seafile:
   ```bash
   sudo docker compose --env-file /srv/homelab/.env start seafile
   ```
5. Verify login and a file download.

If you restored an older dump, the file metadata may point at blocks that are also in the restored `/srv/seafile` tree. **Restore the database and the data directory from snapshots close together**, or use the same restic snapshot for both.

---

## 7. Recovery for a completely failed ThinkPad

A “completely failed” machine means the OS disk is gone or unbootable, not necessarily both internal disks. The recovery order:

1. **Get a working Debian install.** Follow [02-thinkpad-os.md](02-thinkpad-os.md). Do not restore `/etc` over a fresh install before SSH works; you can lock yourself out.
2. **Install Docker and Tailscale.** Follow [04-docker-base.md](04-docker-base.md) and [03-ssh-tailscale.md](03-ssh-tailscale.md). Join the same tailnet; the old node may still exist, so remove the stale machine in the admin console first.
3. **Recreate the mount points and mount the 500 GB data disk.** Follow [02-thinkpad-os.md](02-thinkpad-os.md), section 5.2. If the data disk survived, do **not** format it; mount it and check `findmnt`.
4. **Restore the host config from A:**
   ```bash
   sudo restic -r /mnt/backup-a/restic --password-file /etc/homelab/restic-password \
     restore latest --target / --include '/etc' --include '/home/homelab' \
     --include '/root/.config/rclone' --include '/srv/homelab' \
     --include '/srv/syncthing' --include '/var/backups/homelab' \
     --include '/var/lib/tailscale'
   ```
   Restoring over `/` is **DESTRUCTIVE** to those paths. Do it on a fresh install before starting services, not on a live system you still need. Review `restic ls latest` first. `/var/backups/homelab` is essential: the Seafile database dump lives there, and the next step needs it.
5. **Restore Seafile data if needed.** If the 500 GB disk survived, skip. If it did not, restore `/srv/seafile` from A. That is a long restore and needs enough free space.
6. **Initialize the Seafile database user before importing the dump.** A brand-new MariaDB volume has no `seafile` user; the dump contains schemas, not that account. Start the database and Seafile once, wait for the admin creation, then stop Seafile:
   ```bash
   cd /srv/homelab/compose/seafile
   sudo docker compose --env-file /srv/homelab/.env up -d db redis
   sudo docker compose --env-file /srv/homelab/.env up -d seafile
   sudo docker compose --env-file /srv/homelab/.env logs -f seafile
   ```
   Expected: `Successfully created seafile admin`. Press `Ctrl+C` after that line; that does not stop the container. This temporarily creates empty databases; the dump overwrites them. Then:
   ```bash
   sudo docker compose --env-file /srv/homelab/.env stop seafile
   ```
7. **Restore the database dump** into MariaDB with the dump import commands in section 6.
8. **Start the stacks** in order: Pi-hole, Seafile, Syncthing, monitoring. Verify with [05-pihole.md](05-pihole.md), [06-seafile.md](06-seafile.md), and [07-syncthing.md](07-syncthing.md).
9. **Run `healthcheck.sh`.** Only then point clients at Pi-hole again.

If **both** internal disks failed, the OS is a reinstall and Seafile data comes from A or B. That is exactly why the backup drives are separate.

---

## 8. 3-2-1, and what these drives do not solve

**The plan:**

- **3 copies:** the live data, backup A, and backup B.
- **2 media:** the internal SSDs and the external HDDs.
- **1 off-site:** **not yet true if A and B are both in the same house.** A fire, flood, or theft takes both. Rotate B to another location monthly, or add an encrypted cloud repository:
  ```bash
  sudo restic -r s3:https://s3.example.com/bucket --password-file /etc/homelab/restic-password init
  ```
  That command is an example, not a provider recommendation; the endpoint and credentials are yours. Use the provider's official restic/S3 instructions. If you cannot do off-site, say so plainly: you have 2 local copies, not 3-2-1.
- **Off-site copy should be critical-only** if capacity is tight: `/etc`, `/home/homelab`, `/srv/homelab`, Seafile config and DB dump, Syncthing config. A full Seafile copy off-site needs the full 380 GiB; a 300 GB drive cannot hold it.

**What these drives do not solve:**

- **RAID or ZFS redundancy is not a backup.** It protects against one disk failing, not against deletion, ransomware, or a bad `rm`.
- **Syncthing is not a backup.** It propagates deletions. Versioning softens that for 30 days, but it is not a historical archive.
- **A snapshot on the same disk is not a backup.** A filesystem snapshot dies with the disk.
- **A backup you never restore is not proven.** Do the test restore.
- **An unplugged drive is good.** Keep B disconnected except during the backup window; ransomware and accidental deletion cannot reach an offline disk. `backup.sh` skips B if it is not mounted, and it does not mount it automatically after a failure.
- **The restic password is a single point of failure.** A copy in the password manager is mandatory.

---

## 9. How you know it worked

```bash
sudo restic -r /mnt/backup-a/restic --password-file /etc/homelab/restic-password snapshots
sudo restic -r /mnt/backup-b/restic --password-file /etc/homelab/restic-password snapshots
systemctl list-timers --all | grep homelab-backup
sudo find /tmp/restore-test -type f
```

Expected: a recent snapshot in A; a snapshot in B if it was mounted; the timer listed; and the restored test file present. A backup with no restore test is only half verified.

---

## 10. Three most likely failures

1. **`restic backup` fails with `repository is already locked`.** A previous run was killed, or two runs overlap.
   - `sudo restic -r ... unlock` only if no backup is running. Check `ps aux | grep '[r]estic'` and the lock file in `/run/lock/homelab-backup.lock`. Do not unlock a live backup; that can corrupt the repository.
2. **A drive is not mounted, and the backup writes to the empty mount point.** `df` shows the root filesystem, not the external drive.
   - `findmnt /mnt/backup-a`; if empty, `sudo mount /mnt/backup-a`. `backup.sh` must fail if `/srv/seafile` is not mounted; check the `mountpoint` guard before the dump. A backup that silently captures an empty directory is worse than a failed backup.
3. **`wrong password` or the repository cannot be opened after an OS reinstall.** The password file was only on the old OS disk, or the repository was initialized with a different password.
   - Use the copy in your password manager. If it is also lost, the repository is unrecoverable; restic has no recovery. Do not reinitialize over it. This is why the password copy is part of the build.

---

## 11. Undo / uninstall

- Stop and disable the timers:
  ```bash
  sudo systemctl disable --now homelab-backup.timer homelab-health.timer
  sudo rm /etc/systemd/system/homelab-backup.service /etc/systemd/system/homelab-backup.timer \
    /etc/systemd/system/homelab-health.service /etc/systemd/system/homelab-health.timer
  sudo systemctl daemon-reload
  ```
- Remove the fstab lines for `/mnt/backup-a` and `/mnt/backup-b`; `sudo umount` both.
- **DESTRUCTIVE:** `sudo rm -rf /mnt/backup-a/restic /mnt/backup-b/restic` deletes every snapshot on those drives. Only do this if you intend to destroy the backups.
- **DESTRUCTIVE:** `sudo wipefs -a /dev/sdX1` erases the backup filesystem. Do not run it on an internal disk.
- Remove `/etc/homelab/restic-password` only after you have confirmed the repositories are being destroyed; otherwise keep it.
- Remove `RESTIC_*` and `BACKUP_*` from `.env` if you are removing backups permanently.
