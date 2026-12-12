# 04 — Docker base

**Goal:** Docker Engine 29.10.1 and Compose v5.8.1, images and containers on the 128 GB disk, bounded logs, and a weekly prune.
**Time:** 20–30 minutes.
**Prerequisites:** [03-ssh-tailscale.md](03-ssh-tailscale.md) complete; the 128 GB root has at least 40 GB free.
**Versions checked 2026-12-02:** Docker Engine 29.10.1 and Compose v5.8.1. Official docs: <https://docs.docker.com/engine/install/debian/>.

---

## 1. Install Docker Engine from Docker's repository

Do **not** use Debian's `docker.io` package. It is older and follows Debian's release cadence. Use Docker's official apt repository.

```bash
sudo apt update
sudo apt install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: $(. /etc/os-release && echo "$VERSION_CODENAME")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF

sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

Expected: `Setting up docker-ce (5:29.10.1-1~debian.13~trixie)` or a newer patch, and `docker-compose-plugin` installed.

```bash
sudo systemctl enable --now docker
docker --version
docker compose version
```

Expected:

- `Docker version 29.10.1, build ...`
- `Docker Compose version v5.8.1`

If the versions differ, note them; the commands here still work on Docker 29.x and Compose v5.

**Do not add your user to the `docker` group.** Membership is equivalent to root. Use `sudo docker` for administration; the scripts run as root.

---

## 2. Data-root and log rotation

Docker's default data-root is `/var/lib/docker`, which is on the 128 GB root. That is what we want: images, containers, and build cache stay off the 500 GB Seafile disk. Set it explicitly and bound the logs.

```bash
sudo install -d -m 0755 /etc/docker
sudo tee /etc/docker/daemon.json >/dev/null <<'EOF'
{
  "data-root": "/var/lib/docker",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  },
  "live-restore": true
}
EOF
sudo systemctl restart docker
```

Expected: `docker.service` restarts; containers restart according to their policies. `live-restore` keeps containers running during a daemon restart, but a full reboot still restarts them.

**Verify:**

```bash
docker info --format '{{.DockerRootDir}}'
docker info --format '{{.LoggingDriver}}'
df -h /var/lib/docker
```

Expected:

- `/var/lib/docker`
- `json-file`
- The filesystem is `/` (128 GB), not `/srv/seafile` (500 GB).

Check a container's log limits after the first stack starts:

```bash
sudo docker inspect --format '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Config}}' pihole
```

Expected: `json-file map[max-file:3 max-size:10m]`.

---

## 3. Test it

```bash
sudo docker run --rm hello-world
```

Expected: `Hello from Docker!` and a successful exit. Then remove the test image if you want:

```bash
sudo docker image rm hello-world
```

---

## 4. Prune schedule

Use the provided script, not an ad-hoc `docker system prune -a` in a cron line. The script keeps tagged images for 30 days and never prunes volumes.

Make the scripts executable:

```bash
sudo chmod 0755 /srv/homelab/scripts/*.sh
```

Create the systemd units:

```bash
sudo tee /etc/systemd/system/homelab-prune.service >/dev/null <<'EOF'
[Unit]
Description=Homelab weekly prune
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
ExecStart=/srv/homelab/scripts/prune.sh
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
EOF

sudo tee /etc/systemd/system/homelab-prune.timer >/dev/null <<'EOF'
[Unit]
Description=Run homelab prune weekly

[Timer]
OnCalendar=Sun 03:45
Persistent=true
RandomizedDelaySec=15m

[Install]
WantedBy=timers.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now homelab-prune.timer
```

**Verify:**

```bash
systemctl list-timers --all | grep homelab-prune
```

Expected: `homelab-prune.timer` with a next run on Sunday. Start it once manually to see the output:

```bash
sudo systemctl start homelab-prune.service
sudo journalctl -u homelab-prune.service -n 30 --no-pager
```

Expected: restic prune, Docker prune, journal vacuum, and `prune complete`. If restic is not initialized yet, the script fails at the restic step; that is expected before [09-backups.md](09-backups.md). You can defer enabling this timer until backups exist.

> **Do not prune Docker volumes.** `prune.sh` deliberately does not use `--volumes`. A volume may hold the Seafile database or Pi-hole configuration even when its container is stopped.

---

## 5. How you know it worked

```bash
docker --version
docker compose version
docker info --format '{{.DockerRootDir}}'
docker info --format '{{.LoggingDriver}}'
sudo docker run --rm hello-world
systemctl list-timers --all | grep homelab-prune
```

Expected: Docker 29.x, Compose v5.8.1, `/var/lib/docker`, `json-file`, `Hello from Docker!`, and the prune timer listed.

---

## 6. Three most likely failures

1. **`apt update` fails with `NO_PUBKEY` or a 404 for the Docker repository.** The keyring path or the Debian codename is wrong.
   - Check `. /etc/os-release && echo "$VERSION_CODENAME"` prints `trixie`. Re-download the key to `/etc/apt/keyrings/docker.asc`, confirm the `.sources` file uses `Suites: trixie`, and run `sudo apt update` again. Do not mix the old `docker.list` and the new `docker.sources`.
2. **`permission denied while trying to connect to the Docker daemon socket`.** You are running `docker` as a user without access, or the service is not running.
   - Use `sudo docker ...`. Check `systemctl is-active docker`. Do not add the user to the `docker` group just to avoid `sudo`; that grants root-equivalent access.
3. **Docker still writes to the wrong disk after `daemon.json`.** The file is invalid JSON, or Docker did not restart.
   - `sudo systemctl restart docker`; `docker info --format '{{.DockerRootDir}}'`. Validate the JSON with `python3 -m json.tool /etc/docker/daemon.json`. If containers were created before the change, their data is still under the old root; recreate them after confirming the new root.

---

## 7. Undo / uninstall

- Stop and disable the prune timer:
  ```bash
  sudo systemctl disable --now homelab-prune.timer
  sudo rm /etc/systemd/system/homelab-prune.service /etc/systemd/system/homelab-prune.timer
  sudo systemctl daemon-reload
  ```
- Remove Docker packages:
  ```bash
  sudo apt purge -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  sudo apt autoremove -y
  ```
- Remove the daemon config: `sudo rm /etc/docker/daemon.json`.
- **DESTRUCTIVE:** removing `/var/lib/docker` deletes all images, containers, and volumes. Only do this if you intend to erase Docker data:
  ```bash
  sudo rm -rf /var/lib/docker
  ```
- Remove the apt source and key: `sudo rm /etc/apt/sources.list.d/docker.sources /etc/apt/keyrings/docker.asc`.
