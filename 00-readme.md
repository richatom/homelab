# Homelab: ThinkPad T530 home server

**Target:** ThinkPad T530, x86_64, 16 GB RAM, 128 GB mSATA SSD, 500 GB 2.5" SATA SSD, plus two external USB backup HDDs (500 GB and 300 GB).
**Clients:** Windows laptop and Android phone.
**Access model:** Tailscale only — no domain, no port forwarding, no public exposure.
**Versions checked:** 2026-12-02. Re-check versions before you start; software moves.

---

## Read this first

This folder is the whole build. Work through the files in the order below. **Do not start the next numbered part until the verification step in the current part passes.** The first milestone is not Pi-hole or Seafile; it is a headless ThinkPad you can SSH into over Tailscale from Windows.

If you only have one evening, do **00 → 01 → 02 → 03** and stop. That gives you a headless, remotely reachable server. Add one service at a time after that.

### Two hard rules

1. **Never expose a service by port forwarding.** Tailscale is the only remote path. The router gets no forwarded ports.
2. **A synchronization tool is not a backup.** Syncthing copies changes, including deletions. RAID-like redundancy is not a backup either. Only the restic repositories in [09-backups.md](09-backups.md) are backups.

---

## Index, order, and realistic time

| # | File | What it does | Time | Verification |
|---|------|--------------|------|--------------|
| 00 | this file | Decisions, order, supplies, version record | 10 min | You can state the chosen encryption path and the IP plan |
| 01 | [01-network-plan.md](01-network-plan.md) | LAN IP plan, DHCP reservation/static IP, DNS plan | 20 min | `ip -4 addr` shows the fixed address; router records it |
| 02 | [02-thinkpad-os.md](02-thinkpad-os.md) | Debian 13.8 install, disk layout, hardening, power behaviour | 60–90 min | Reboots without a login; SSH and lid-close behaviour survive |
| 03 | [03-ssh-tailscale.md](03-ssh-tailscale.md) | SSH keys, sshd hardening, Tailscale, key expiry, recovery path | 30–45 min | From Windows: `ssh` works over LAN and Tailscale; Tailscale ping works |
| 04 | [04-docker-base.md](04-docker-base.md) | Docker Engine, data-root, log rotation, prune timer | 20–30 min | `docker info` shows the expected data-root; hello-world runs |
| 05 | [05-pihole.md](05-pihole.md) | Pi-hole v6, DNS only, router DNS cutover | 30–45 min | `dig @127.0.0.1` resolves and blocks; a client uses it |
| 06 | [06-seafile.md](06-seafile.md) | Seafile CE 14.0.11, MariaDB, nginx, WebDAV, quotas | 45–60 min | Login, upload/download, WebDAV `PROPFIND` returns 207 |
| 07 | [07-syncthing.md](07-syncthing.md) | Game-save sync, Receive Only, versioning, Seafile archive | 30–45 min | Windows folder shows “Up to Date”; server copy appears; Seafile library updates |
| 08 | [08-monitoring.md](08-monitoring.md) | Netdata, host/container/interface stats, Tailscale dashboard | 20–30 min | Dashboard opens over Tailscale; container charts populate |
| 09 | [09-backups.md](09-backups.md) | restic, two HDDs, 3-2-1, restore test | 45–90 min | `restic snapshots` lists a snapshot; a test restore succeeds |
| 10 | [10-windows.md](10-windows.md) | Full Windows client: Tailscale, SSH, Syncthing, save paths | 30–45 min | SSH alias works; Syncthing folder is Up to Date; saves reach Seafile |
| 11 | [11-android.md](11-android.md) | Android Tailscale, DNS/Private DNS, dashboard check | 15–20 min | Phone uses Pi-hole at home; dashboard opens over Tailscale |

**Total:** roughly 5–7 hours, plus data transfer time. The OS install and the first Seafile sync dominate.

### Build order (stop and verify after each)

```
00 readme
  → 01 network plan
  → 02 OS + first-boot hardening
  → 03 SSH + Tailscale  ← first real milestone
  → 04 Docker base
  → 05 Pi-hole          ← verify DNS before pointing any client at it
  → 06 Seafile           ← database + reverse proxy before the web UI
  → 07 Syncthing
  → 08 Monitoring
  → 09 Backups
  → 10 Windows client
  → 11 Android client
```

The Windows check inside [03-ssh-tailscale.md](03-ssh-tailscale.md) is deliberately early: it proves remote access. The full Windows client setup is [10-windows.md](10-windows.md), after the services exist. Do not skip the early check.

---

## Decisions I made for you (so you did not have to answer questions)

You asked me to batch questions and then build. These are the assumptions. If one is wrong, change it before you run the matching command; most are placeholders, not hard-coded facts.

| Decision | Value used here | Where to change it |
|---|---|---|
| LAN subnet | `192.168.1.0/24` | [01-network-plan.md](01-network-plan.md) |
| Router | `192.168.1.1` | [01-network-plan.md](01-network-plan.md) |
| ThinkPad fixed IP | `192.168.1.10` | [01-network-plan.md](01-network-plan.md), [02-thinkpad-os.md](02-thinkpad-os.md) |
| DHCP pool | `192.168.1.100–199` | [01-network-plan.md](01-network-plan.md) |
| Tailnet name | `CHANGE_ME.ts.net` | `.env.example`, [03-ssh-tailscale.md](03-ssh-tailscale.md) |
| Time zone | `Europe/London` | `.env.example` |
| Linux admin user | `homelab` | [02-thinkpad-os.md](02-thinkpad-os.md) |
| Syncthing service UID/GID | `1001:1001` | `.env.example`, [07-syncthing.md](07-syncthing.md) |
| Encryption | **Path A: unencrypted system disk** | [02-thinkpad-os.md](02-thinkpad-os.md), section “Encryption decision” |
| Reverse proxy | **nginx** (not Caddy) | [06-seafile.md](06-seafile.md), `compose/seafile/` |
| Dashboard access | **Tailscale Serve** on 443 / 8443 / 10000 | [05-pihole.md](05-pihole.md), [06-seafile.md](06-seafile.md), [08-monitoring.md](08-monitoring.md) |
| Seafile edition | **Community Edition 14.0.11** | [06-seafile.md](06-seafile.md) |
| Backup tool | **restic 0.20.0** | [09-backups.md](09-backups.md) |
| Game-save archive | **rclone over Seafile WebDAV** | [07-syncthing.md](07-syncthing.md), [09-backups.md](09-backups.md) |

> If your LAN is not `192.168.1.0/24`, do a find-and-replace of `192.168.1.` in the files **before** running commands. The router address, ThinkPad address, and DHCP pool must be consistent.

---

## What you must supply (no secrets are stored here)

Put real values only in `/srv/homelab/.env`, never in this folder, never in Git:

- The real Tailscale tailnet name (`tailscale status --json`, field `Self.DNSName`).
- A long random Pi-hole admin password.
- Seafile MariaDB root password, Seafile database password, and Redis password.
- A Seafile admin email and password.
- A 40+ character `JWT_PRIVATE_KEY` (`openssl rand -hex 32`, which gives 64 characters).
- A restic repository password, stored in `/etc/homelab/restic-password` (mode `600`), plus a copy in your password manager.
- A Seafile account password for rclone's WebDAV remote.
- The two backup HDDs, formatted and labeled as described in [09-backups.md](09-backups.md).
- A decision on whether Seafile data will stay below the off-site budget (see the capacity table in [09-backups.md](09-backups.md)).

Create the real file once:

```bash
cd /srv/homelab
sudo cp .env.example .env
sudo chmod 600 .env
sudo editor .env
```

Replace every `CHANGE_ME`. Do not commit `.env`. The compose files read it with `--env-file`.

---

## Chosen encryption path: A (unencrypted system disk)

**Chosen: (a) unencrypted system disk.** This is the only option that satisfies “recovers on its own after reboot or power loss, all services running, no login required” without a human present.

- **Why not (b) LUKS + dropbear-initramfs:** the initramfs SSH server is a separate, minimal environment. Tailscale is not up there, so you must unlock over the LAN before the server rejoins the tailnet. After an away-from-home power cut, the machine stays locked and every service stays down until you are on the LAN. That directly breaks the unattended-recovery requirement.
- **Why not (c) key file on a USB stick:** it works unattended only while that stick is present and readable. A failed stick, a moved port, or a USB enumeration change turns into a machine that will not boot after a power cut. It also puts the key in the same physical box as the disk, so a stolen machine usually includes the key.
- **What A does and does not protect:** it does not protect data at rest if the whole machine is stolen. It does protect availability, which is the stated priority. Use full-disk encryption only if you later decide theft is the bigger threat and accept manual unlocks. The Seafile data disk can optionally be LUKS-encrypted with a key file on the system disk later; that protects a removed data disk, not a stolen whole machine. See [02-thinkpad-os.md](02-thinkpad-os.md) for the full trade-off.

The restic backups in [09-backups.md](09-backups.md) are encrypted, so the backup copies are protected even though the live system disk is not.

---

## Versions used here (checked 2026-12-02)

| Component | Pinned version | Official source |
|---|---|---|
| Debian | **13.8** (Trixie, 2026-11-21) | <https://www.debian.org/News/2026/20261121> |
| Docker Engine | **29.10.1** (2026-11-24) | <https://docs.docker.com/engine/install/debian/> |
| Docker Compose | **v5.8.1** | same Docker install |
| Pi-hole | **2026.11.0** | <https://docs.pi-hole.net/docker/> |
| Seafile CE | **14.0.11** (2026-11-30) | <https://manual.seafile.com/14.0/setup/setup_ce_by_docker/> |
| MariaDB | **10.11.20** (2026-11-16) | <https://mariadb.com/docs/release-notes/community-server/10.11/10.11.20> |
| Redis | **7.4.12** (2026-10-26) | <https://github.com/redis/redis/releases/tag/7.4.12> |
| nginx | **1.30.8** stable (2026-11-23) | <https://nginx.org/en/download.html> |
| Syncthing | **2.1.7** (2026-10-20) | <https://github.com/syncthing/syncthing/releases> |
| Netdata | **v2.13.0** (2026-11-19) | <https://learn.netdata.cloud/docs/netdata-agent/installation/docker> |
| restic | **0.20.0** (2026-11-19) | <https://github.com/restic/restic/releases/tag/v0.20.0> |
| rclone | current stable; WebDAV backend | <https://rclone.org/webdav/> |
| Tailscale | current stable | <https://tailscale.com/docs/features/access-control/key-expiry> |

**Outdated-guide warnings, stated plainly:**

- Seafile CE 14 still documents binary packages, but this build uses the official Docker path. Do not mix binary and Docker instructions; pick one install method and follow it.
- Pi-hole v6 **removed `setupVars.conf`**; the single config file is now `/etc/pihole/pihole.toml`. Guides that edit `setupVars.conf` are for v5.
- rclone's **Seafile backend** documents support only through Seafile 9.x; it does not claim Seafile 14. We use Seafile **WebDAV** instead, which CE 14 supports.
- Docker's Debian **`docker.io`** package is older than Docker CE. We use Docker's official apt repository, not `docker.io`.

---

## Folder map

```
.
├── 00-readme.md
├── 01-network-plan.md
├── 02-thinkpad-os.md
├── 03-ssh-tailscale.md
├── 04-docker-base.md
├── 05-pihole.md
├── 06-seafile.md
├── 07-syncthing.md
├── 08-monitoring.md
├── 09-backups.md
├── 10-windows.md
├── 11-android.md
├── .env.example
├── compose/
│   ├── pihole/docker-compose.yml
│   ├── seafile/docker-compose.yml
│   ├── seafile/nginx.conf
│   ├── syncthing/docker-compose.yml
│   └── monitoring/
│       ├── docker-compose.yml
│       └── netdata.conf
└── scripts/
    ├── backup.sh
    ├── prune.sh
    └── healthcheck.sh
```

The real runtime tree on the ThinkPad is `/srv/homelab/` (this folder), plus data at `/srv/seafile/`, `/srv/syncthing/`, and `/var/lib/seafile-mysql/`. The compose files use paths relative to themselves; the scripts use absolute paths.

---

## Safety notes

- **Destructive commands are marked** with `DESTRUCTIVE` in a blockquote. Read the line before you press Enter.
- `mkfs`, `wipefs`, `parted`, `docker compose down -v`, `rm -rf` on data paths, and `restic restore` over a live tree can erase data. Backups are not a substitute for reading the command.
- **Do not run `docker compose down -v`** unless you intend to delete that stack's data volumes. `docker compose down` alone is the normal stop.
- **Do not add port forwards** for 22, 53, 80, 443, 8080, 8081, 8384, or 19999. Tailscale Serve and Tailscale itself are the remote path.
- **Do not put secrets in compose files or scripts.** `grep -R "CHANGE_ME" /srv/homelab/.env` must find nothing; `.env.example` contains the placeholders, and the guides use some placeholder text. Real values live only in `.env`.
- **Test restores, not just backups.** A backup you have never restored is a hope, not a backup.

---

## What “done” looks like

- The ThinkPad boots headless after a power cut, with Docker, Tailscale, and all four stacks running.
- From Windows: `ssh thinkpad` works, `tailscale ping thinkpad` works, and the three dashboards open over Tailscale.
- Pi-hole answers DNS and blocks an ad domain; a Windows and an Android client use it at home.
- Seafile login works; a file uploads and downloads; WebDAV returns `207`.
- Syncthing shows “Up to Date”; game saves land on the server and in the Seafile `GameSaves` library.
- Netdata shows host CPU/RAM/disk, per-interface traffic, and per-container usage.
- `restic snapshots` lists a backup; a test restore of one file succeeds; the off-site drive is rotated.
