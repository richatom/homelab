# 08 — Monitoring (Netdata)

**Goal:** one dashboard over Tailscale showing host CPU/RAM/disk, per-container usage, and per-interface traffic; an honest answer on Windows apps.
**Time:** 20–30 minutes.
**Prerequisites:** [04-docker-base.md](04-docker-base.md) complete; [03-ssh-tailscale.md](03-ssh-tailscale.md) gives the Tailscale hostname.
**Versions checked 2026-12-02:** Netdata v2.13.0. Official docs: <https://learn.netdata.cloud/docs/netdata-agent/installation/docker>.

---

## 1. Netdata or the full stack?

**Use Netdata alone.** It already collects host CPU, RAM, disk, network, per-interface traffic, and per-container cgroups, and it has alerts. You do **not** need Grafana + Prometheus + node_exporter + cAdvisor for this build.

| Tool | Do you need it? | Why |
|---|---|---|
| Netdata | **Yes** | Agent on the host, reads `/proc`, `/sys`, and the Docker socket; dashboard and alerts |
| Prometheus | No, for now | Long-term metric storage and PromQL; add only if you want months of history or custom queries |
| Grafana | No, for now | Dashboards on top of Prometheus; Netdata has its own dashboard |
| node_exporter | No | Redundant with Netdata's host collector |
| cAdvisor | No | Redundant with Netdata's Docker/cgroup collector |

The trade-off: Netdata's retention is bounded by RAM/disk and its own database; Prometheus is better for long-term retention and complex queries. For a single host, Netdata is enough. Add Prometheus + Grafana later only if you need cross-host history.

---

## 2. Start the stack

```bash
cd /srv/homelab/compose/monitoring
sudo docker compose --env-file /srv/homelab/.env up -d
sudo docker compose --env-file /srv/homelab/.env ps
```

Expected: `netdata` is `Up` and `healthy`.

```bash
sudo docker logs netdata --tail=80
```

Expected: `Netdata started` and no permission error for the Docker socket.

**Why host networking and `pid: host`?** Netdata must see the host's interfaces and all processes, not just its own container. The config binds the web listener to `127.0.0.1:19999` so the dashboard is not exposed on the LAN.

---

## 3. Publish the dashboard over Tailscale

```bash
sudo tailscale serve --bg --https=10000 19999
sudo tailscale serve status
```

Expected: `https://thinkpad.<tailnet>.ts.net:10000` → `http://127.0.0.1:19999`.

Open it from Windows or Android. You should see:

- **System → CPU**, **Memory**, **Disk**.
- **Network → enp0s25** (the Ethernet interface), plus `docker0` and virtual interfaces.
- **Docker → containers**, one chart per running container.
- **Apps → cgroups**, including `pihole`, `seafile`, `syncthing`, `netdata`.

If Docker charts are empty, see Troubleshooting.

---

## 4. Per-container, host, and per-interface traffic

| View | Where | What it means |
|---|---|---|
| Host CPU/RAM | **System → CPU / Memory** | Whole ThinkPad, including all containers |
| Per-container CPU/RAM | **Docker → <container>** or **Apps → cgroups** | One container's cgroup usage |
| Per-container network | **Apps → cgroups → <container> → network** | The container's network namespace counters |
| Per-interface traffic | **Network → <interface>** | Bytes/packets on the host interface |
| Disk I/O | **System → Disk** and **Disk → <device>** | Host disk throughput and utilization |

**Caveat:** a container in **host network mode** (Syncthing, Netdata, Pi-hole's DNS) shares the host's network namespace. Its per-container network chart may be empty or show the host's counters, not a separate interface. Use the host interface chart for those. Pi-hole's DNS traffic appears on `enp0s25` and `docker0`, not as a separate `pihole` interface.

---

## 5. Windows desktop apps: the honest answer

There is **no official Netdata Windows desktop app** that connects to a Linux Netdata instance. The real options are:

1. **Browser over Tailscale (recommended):** `https://thinkpad.<tailnet>.ts.net:10000`. This is the dashboard, with alerts and charts. It works on Windows, Android, and any device on the tailnet.
2. **Netdata Cloud:** a hosted dashboard that can connect to the agent. It adds an account and outbound connection; not required.
3. **Grafana desktop?** Grafana is a web app, not a native Windows app. There is no official Windows desktop client for a Linux Netdata box.
4. **Third-party desktop wrappers:** do not rely on them; they are not official and may not be maintained.

So: **browser over Tailscale is the real option.** Do not promise a native Windows app that does not exist.

---

## 6. Alerts

Netdata's default health configuration alerts on CPU, RAM, disk space, and more. Check:

```bash
curl -s http://127.0.0.1:19999/api/v1/alarms?active=true | head -c 500
```

Expected: a JSON list, possibly `[]` if nothing is firing. The dashboard shows the same under **Alerts**.

Do not add email alerts in this build. If you want them later, Netdata can send to a mail relay; that is a separate change, and it needs an SMTP service.

---

## 7. How you know it worked

From Windows or Android:

1. Open `https://thinkpad.<tailnet>.ts.net:10000`.
2. **System → CPU** shows a chart with data.
3. **Docker** shows at least `pihole`, `seafile`, `syncthing`, and `netdata`.
4. **Network → enp0s25** shows traffic when you load a page from Seafile.

From the ThinkPad:

```bash
curl -fsS http://127.0.0.1:19999/api/v1/info | head -c 300
sudo tailscale serve status
sudo ss -lntp 'sport = :19999'
```

Expected: JSON with `"version"`, the Serve URL, and `127.0.0.1:19999` (not `0.0.0.0`).

---

## 8. Three most likely failures

1. **Docker charts are empty.** Netdata cannot read `/var/run/docker.sock`, or the socket path is wrong.
   - `sudo docker logs netdata | grep -i docker`; check the volume `- /var/run/docker.sock:/var/run/docker.sock:ro`. Confirm the socket exists with `ls -l /var/run/docker.sock`. Do not make the socket world-writable; fix group access instead.
2. **Charts are blank or the dashboard is unreachable over Tailscale.** Netdata bound to `0.0.0.0` or the Serve target is wrong.
   - `sudo ss -lntp 'sport = :19999'` must show `127.0.0.1`. `sudo tailscale serve status` must show `10000` → `19999`. If not, `sudo tailscale serve --https=10000 off` and re-add it.
3. **High CPU from Netdata itself.** Too many charts or a short retention with a large database.
   - Check **Netdata → System → CPU** and the `netdata` cgroup. Reduce retention (`db retention` in `netdata.conf`) or disable unused plugins. Do not set a huge retention on the 128 GB disk.

---

## 9. Undo / uninstall

1. Remove the Tailscale Serve endpoint:
   ```bash
   sudo tailscale serve --https=10000 off
   ```
2. Stop and remove the stack:
   ```bash
   cd /srv/homelab/compose/monitoring
   sudo docker compose --env-file /srv/homelab/.env down
   ```
3. **DESTRUCTIVE:** remove Netdata's volumes (configuration, database, cache):
   ```bash
   sudo docker volume rm monitoring_netdata-config monitoring_netdata-lib monitoring_netdata-cache
   ```
   The volume names are prefixed by the Compose project (`name: monitoring`). Check `docker volume ls` first; do not remove an unrelated volume.
4. Remove `NETDATA_IMAGE` from `.env` if you are removing the service permanently.
