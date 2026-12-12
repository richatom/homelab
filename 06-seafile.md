# 06 — Seafile (CE 14.0.11)

**Goal:** Seafile CE 14 on the 500 GB disk, MariaDB on the 128 GB disk, nginx reverse proxy, HTTPS through Tailscale Serve, WebDAV enabled, and a clear answer on disk usage versus library size.
**Time:** 45–60 minutes.
**Prerequisites:** [04-docker-base.md](04-docker-base.md) complete; [03-ssh-tailscale.md](03-ssh-tailscale.md) gives the exact MagicDNS name; the 500 GB disk is mounted at `/srv/seafile`.
**Versions checked 2026-12-02:** Seafile CE 14.0.11, MariaDB 10.11.20, Redis 7.4.12, nginx 1.30.8. Official docs: <https://manual.seafile.com/14.0/setup/setup_ce_by_docker/> and <https://manual.seafile.com/14.0/extension/webdav/>.

---

## 1. Licensing and disk placement

| Question | Answer |
|---|---|
| Which edition? | **Community Edition (CE)**, image `seafileltd/seafile-mc:14.0.11`. |
| Does CE limit users? | No. CE is free and open source with no user cap. Pro is free for up to 3 users, but it adds features you do not need. |
| Where do file blocks live? | `/srv/seafile/seafile-data/seafile-data/` on the **500 GB** disk. This is the only large data. |
| Where do MariaDB, Redis, and config live? | MariaDB in `/var/lib/seafile-mysql`, Redis in memory, config under `/srv/seafile/seafile-data/seafile/conf`. All except the config are on the **128 GB** disk. |
| Does Seafile show total disk usage? | **No.** The web UI shows a user's **logical library usage against their quota**, not `df`. Use Netdata or `df` for the disk. |
| Per-library quota? | CE has a **per-user** quota (`[quota] default`), not a per-library quota. Pro adds `library_file_limit`, which caps file count, not bytes. |
| Library size caveat? | The library size is logical and computed asynchronously; it can show `0 B` or lag until the library is modified/synced. It is not disk usage and cannot be “switched on”; there is no toggle. |

> The nested `seafile-data` is not a mistake: the Compose volume maps `/shared` to `/srv/seafile/seafile-data`, and Seafile creates `/shared/seafile-data` for blocks. The full block path is `/srv/seafile/seafile-data/seafile-data`.

**Check before starting:**

```bash
findmnt /srv/seafile
df -h /srv/seafile /var/lib
```

Expected: `/dev/sdb1` mounted on `/srv/seafile`, and `/var/lib` on the 128 GB root. If `/srv/seafile` is not mounted, stop; see [02-thinkpad-os.md](02-thinkpad-os.md).

---

## 2. Configure `.env`

```bash
cd /srv/homelab
sudo editor .env
```

Set these, with your own values:

```dotenv
SEAFILE_SERVER_HOSTNAME=thinkpad.<tailnet>.ts.net
SEAFILE_SERVER_PROTOCOL=https
INIT_SEAFILE_ADMIN_EMAIL=you@example.com
INIT_SEAFILE_ADMIN_PASSWORD=<long-random>
INIT_SEAFILE_MYSQL_ROOT_PASSWORD=<long-random>
SEAFILE_MYSQL_DB_PASSWORD=<long-random>
REDIS_PASSWORD=<long-random>
ENABLE_SEAFDAV=true
SEAFDAV_WORKERS=5
JWT_PRIVATE_KEY=<openssl rand -hex 32>
```

Generate the values without writing them to shell history:

```bash
openssl rand -hex 32   # JWT_PRIVATE_KEY
openssl rand -base64 36
```

`JWT_PRIVATE_KEY` must be at least 32 characters. Seafile 14 requires it. `SEAFILE_SERVER_HOSTNAME` is the MagicDNS name **without** `https://` and **without** a trailing dot. Get it from 03:

```bash
tailscale status --json | jq -r '.Self.DNSName' | sed 's/\.$//'
```

Protect the file:

```bash
sudo chmod 600 /srv/homelab/.env
sudo chown root:root /srv/homelab/.env
```

---

## 3. Start the stack

```bash
cd /srv/homelab/compose/seafile
sudo docker compose --env-file /srv/homelab/.env up -d
sudo docker compose --env-file /srv/homelab/.env ps
```

Expected: `seafile-mysql`, `seafile-redis`, `seafile`, and `seafile-nginx` are `Up`; the database and Seafile become `healthy`. First start takes 2–5 minutes while it creates the databases.

Watch the initialization:

```bash
sudo docker logs seafile -f
```

Expected: `Seafile server started` and no `Traceback`. Press `Ctrl+C` to stop following; that does not stop the container.

**Verify the proxy from the ThinkPad:**

```bash
curl -I http://127.0.0.1:8080/
```

Expected: `HTTP/1.1 200 OK` or `302` to `/accounts/login/`. If it is `502`, see Troubleshooting.

---

## 4. Publish HTTPS over Tailscale

```bash
sudo tailscale serve --bg --https=443 8080
sudo tailscale serve status
```

Expected: `https://thinkpad.<tailnet>.ts.net` → `http://127.0.0.1:8080`. From Windows or Android, open the URL and sign in:

- **Email:** `INIT_SEAFILE_ADMIN_EMAIL`.
- **Password:** `INIT_SEAFILE_ADMIN_PASSWORD`.

The first start creates the admin from these values; the first login uses them. Change nothing in the UI that conflicts with `.env`.

**Why nginx?** Seafile's container serves plain HTTP on port 80. Tailscale Serve terminates TLS and forwards to the loopback nginx, which sets `X-Forwarded-Proto https` so Seafile generates `https://` links. Do not expose port 8080 on `0.0.0.0`.

---

## 5. Enable WebDAV

Seafile 14 turns WebDAV on with environment variables. In `.env`, set:

```dotenv
ENABLE_SEAFDAV=true
SEAFDAV_WORKERS=5
```

Recreate the container so the environment is applied:

```bash
cd /srv/homelab/compose/seafile
sudo docker compose --env-file /srv/homelab/.env up -d --force-recreate seafile
```

Wait for healthy, then test from the ThinkPad **before** configuring rclone:

```bash
curl -s -o /dev/null -w '%{http_code}\n' \
  -u 'you@example.com:YOUR_SEAFILE_PASSWORD' \
  -X PROPFIND -H 'Depth: 1' \
  https://thinkpad.<tailnet>.ts.net/seafdav/
```

Expected: `207` (Multi-Status). A `301` means the internal nginx is redirecting `/seafdav/`; test with `-L`, and if it still fails, confirm the location is proxied by the same nginx (`nginx.conf` proxies `/` to Seafile, and Seafile handles `/seafdav/`).

If Docker returns `404`, check that the config file inside the container exists and has the right name:

```bash
sudo docker exec seafile cat /shared/seafile/conf/seafdav.conf
```

If it is missing, create it **once**; this controls the port, path, and timeout, not the on/off switch:

```bash
sudo tee /srv/seafile/seafile-data/seafile/conf/seafdav.conf >/dev/null <<'EOF'
[WEBDAV]
port = 8080
share_name = /seafdav
timeout = 1200
EOF
cd /srv/homelab/compose/seafile
sudo docker compose --env-file /srv/homelab/.env restart seafile
```

The on/off switch is `ENABLE_SEAFDAV=true`; do not add `enabled = true` to this file in Seafile 14. The Docker container proxies `/seafdav/*` itself; no extra external nginx location is needed.

> WebDAV uses your **Seafile account password**, not the admin API token. Use a dedicated Seafile user for rclone if you prefer, and store its password in the rclone config (mode 600), not in a script.

---

## 6. Quotas, history, trash, and the library-size caveat

Edit the Seafile config on the host. **Do not replace the whole file**: it contains database and fileserver settings. Back it up, then add or change only these sections:

```bash
sudo cp /srv/seafile/seafile-data/seafile/conf/seafile.conf \
        /srv/seafile/seafile-data/seafile/conf/seafile.conf.bak
sudo editor /srv/seafile/seafile-data/seafile/conf/seafile.conf
```

Add or update:

```ini
[quota]
# Per-user quota in GB, integer only. This is logical library usage.
default = 400

[history]
keep_days = 90

[library_trash]
expire_days = 30
```

If a section already exists, change its values instead of adding a second section with the same name. A duplicate `[quota]` section is a config error.

Restart Seafile and Seahub (the single container runs both):

```bash
cd /srv/homelab/compose/seafile
sudo docker compose --env-file /srv/homelab/.env restart seafile
```

Wait for healthy.

**What this does:**

- A single user gets a 400 GB **logical** quota. The 500 GB disk is not all usable for file data: the OS, Docker images, MariaDB, logs, and free space need room. 400 GB is a safe ceiling for one user; keep actual usage below ~380 GiB.
- History is kept for 90 days. Older versions are pruned by Seafile's garbage collection, not automatically at 90 days; run GC during maintenance if disk pressure appears.
- Deleted libraries sit in the trash for 30 days.

**Library size in the web UI:** Seafile shows the library's logical size and the user's quota. It does **not** show disk usage or free disk space. There is no setting to “enable” the size display; it is part of the library page. If it shows `0 B` for a library that has data, the size has not been recalculated yet. Upload or sync one file, or run a library sync, then reload. The number can also differ from `du` because of block deduplication and retained history.

**Get the real disk usage:**

```bash
df -h /srv/seafile
du -sh /srv/seafile/seafile-data/seafile-data
du -sh /srv/seafile/seafile-data/seafile-data/storage/blocks
```

- `df -h /srv/seafile` is the filesystem's used/free space.
- `du -sh .../seafile-data` is the block store.
- Netdata shows the same `df` view over time; see [08-monitoring.md](08-monitoring.md).

---

## 7. How you know it worked

From Windows or Android:

1. Open `https://thinkpad.<tailnet>.ts.net` and sign in.
2. Create a library named `Test`, upload a small file, download it.
3. In **System Admin → Users**, the user shows a quota. That number is logical, not disk.

From the ThinkPad:

```bash
curl -I http://127.0.0.1:8080/
curl -s -o /dev/null -w '%{http_code}\n' \
  -u 'you@example.com:YOUR_SEAFILE_PASSWORD' \
  -X PROPFIND -H 'Depth: 1' \
  https://thinkpad.<tailnet>.ts.net/seafdav/
sudo docker compose --env-file /srv/homelab/.env ps
df -h /srv/seafile
```

Expected: `200`/`302`, `207`, all containers `Up`/`healthy`, and the 500 GB filesystem has free space.

---

## 8. Three most likely failures

1. **`seafile` restarts or logs show `Access denied for user 'seafile'`.** The database password in `.env` does not match the one created on first start, or MariaDB was initialized with a different root password.
   - On first start only, the init password creates the user. If you change `SEAFILE_MYSQL_DB_PASSWORD` later, it does not change the database user's password. Restore the original value, or log into MariaDB as root and run `ALTER USER 'seafile'@'%' IDENTIFIED BY '...'`. Do not delete the database volume to “fix” it; that destroys metadata.
2. **`502 Bad Gateway` from nginx.** Seafile is not healthy, or nginx started before it was ready.
   - `sudo docker compose ... ps`; `sudo docker logs seafile --tail=100`; `sudo docker logs seafile-nginx --tail=50`. Wait for `seafile` to be `healthy`, then `sudo docker compose ... restart nginx`. Confirm `curl http://127.0.0.1:8080/` works directly.
3. **WebDAV returns `404` or `405`.** WebDAV is not enabled in the environment, the config path is wrong, or the URL is missing the trailing slash.
   - Check the switch: `sudo docker exec seafile printenv ENABLE_SEAFDAV`; it must print `true`. Check `sudo docker exec seafile cat /shared/seafile/conf/seafdav.conf` for `share_name = /seafdav` and `port = 8080`; in Seafile 14 the on/off switch is the environment variable, not `enabled = true` in that file. Recreate `seafile` after changing `.env`, then test `https://.../seafdav/` with a trailing slash and `PROPFIND`. Do not use `/seafdav` without the slash.

---

## 9. Undo / uninstall

1. Remove the Tailscale Serve endpoint:
   ```bash
   sudo tailscale serve --https=443 off
   ```
2. Stop and remove the stack:
   ```bash
   cd /srv/homelab/compose/seafile
   sudo docker compose --env-file /srv/homelab/.env down
   ```
   This removes containers and the network, not the data.
3. **DESTRUCTIVE:** remove Seafile data only if you intend to erase all libraries and history:
   ```bash
   sudo rm -rf /srv/seafile/seafile-data
   ```
4. **DESTRUCTIVE:** remove the MariaDB directory only if you intend to erase all metadata:
   ```bash
   sudo rm -rf /var/lib/seafile-mysql
   ```
5. Remove `SEAFILE_*`, `REDIS_PASSWORD`, and `JWT_PRIVATE_KEY` from `.env` if you are removing the service permanently.
6. If you added a dedicated Seafile user for WebDAV, delete it in **System Admin → Users** first.
