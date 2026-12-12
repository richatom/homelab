# 05 — Pi-hole (DNS only)

**Goal:** Pi-hole v6 at `192.168.1.10:53`, admin UI on loopback/Tailscale, router DHCP handing out Pi-hole as DNS, and a known fallback.
**Time:** 30–45 minutes.
**Prerequisites:** [04-docker-base.md](04-docker-base.md) complete; `.env` filled; router admin access.
**Versions checked 2026-12-02:** Pi-hole 2026.11.0. Official docs: <https://docs.pi-hole.net/docker/>.

---

## 1. What Pi-hole is and is not

Pi-hole is **DNS only** here. The router remains the DHCP server. Reasons:

- If Pi-hole is down, DHCP still works; clients keep their leases.
- Pi-hole does not need `NET_ADMIN`, port 67, or host networking for DHCP.
- A failed Pi-hole is a DNS outage, not a “no network at all” outage.

**Do not enable Pi-hole DHCP.** One DHCP server is enough; a second one causes address conflicts.

---

## 2. Start the stack

```bash
cd /srv/homelab/compose/pihole
sudo docker compose --env-file /srv/homelab/.env up -d
sudo docker compose --env-file /srv/homelab/.env ps
```

Expected: `pihole` is `Up` and then `healthy`. If it is `starting`, wait 60 seconds and check again.

```bash
sudo docker logs pihole --tail=100
```

Expected: `FTL started` and no fatal error. The admin password comes from `FTLCONF_webserver_api_password` in `.env`. Environment variables are read-only; changing the password in the web UI will not work while the variable is set. Edit `.env` and recreate the container instead.

Check the config file:

```bash
sudo ls -l /srv/homelab/compose/pihole/etc-pihole/pihole.toml
sudo grep -E 'upstreams|listeningMode|domain' /srv/homelab/compose/pihole/etc-pihole/pihole.toml
```

Expected: `pihole.toml` exists. **Pi-hole v6 uses `/etc/pihole/pihole.toml`; `setupVars.conf` is gone.** Do not follow v5 guides that edit `setupVars.conf`.

---

## 3. Verify DNS before pointing any client at it

From the ThinkPad:

```bash
dig @127.0.0.1 example.com
dig @127.0.0.1 doubleclick.net
```

Expected:

- `example.com` returns an `A` record and `status: NOERROR`.
- `doubleclick.net` returns `0.0.0.0` (blocked).

From Windows, before changing DHCP:

```powershell
nslookup example.com 192.168.1.10
```

Expected: a non-authoritative answer. If this fails, do not change the router yet.

Check the web UI locally:

```bash
curl -I http://127.0.0.1:8081/admin/
```

Expected: `HTTP/1.1 200 OK` or a redirect to the login page.

---

## 4. Publish the admin UI over Tailscale (not the LAN)

The admin UI is bound to `127.0.0.1:8081`. Use Tailscale Serve to expose it over HTTPS on port 8443:

```bash
sudo tailscale serve --bg --https=8443 8081
sudo tailscale serve status
```

Expected: `https://thinkpad.<tailnet>.ts.net:8443` proxying to `127.0.0.1:8081`. Open that URL from Windows or Android and sign in.

> **Do not publish 8081 on `0.0.0.0`.** The Pi-hole admin UI is a privileged interface; Tailscale identity and ACLs are the access control.

---

## 5. Point the router's DHCP at Pi-hole

This is the cutover. Do it after section 3 passes.

1. Router admin → **LAN → DHCP**.
2. **Primary DNS:** `192.168.1.10`.
3. **Secondary DNS:** **blank**. If the router insists on a second value, use the router itself only as a last resort; a public secondary lets clients bypass Pi-hole.
4. **IPv6 DNS / RDNSS:** disable it, or point it at Pi-hole's IPv6 address. A router-advertised IPv6 DNS can bypass Pi-hole even when IPv4 DNS is correct.
5. Save/apply.
6. Renew a Windows lease:
   ```powershell
   ipconfig /release
   ipconfig /renew
   ipconfig /all
   ```
   Expected: `DNS Servers . . . . . . . . . . . : 192.168.1.10`.
7. Open a new website and check the Pi-hole **Query Log**; the Windows client should appear.

**Do not change the ThinkPad's own DNS.** It stays on `1.1.1.1`/`9.9.9.9`; see [01-network-plan.md](01-network-plan.md). Pi-hole's upstream is `1.1.1.1;9.9.9.9`, so it does not loop through the router.

---

## 6. What you lose if Pi-hole is down

- Clients that use Pi-hole lose name resolution. IP connectivity still works; most apps fail because they cannot resolve.
- Ad blocking stops.
- Local names served by Pi-hole stop.
- The ThinkPad itself is unaffected because it does not use Pi-hole for its own DNS.

**Fallback plan (keep this on paper):**

1. Router admin → DHCP → set **Primary DNS** to `1.1.1.1` and **Secondary** to `9.9.9.9`.
2. Renew leases on clients, or reboot the router.
3. Fix Pi-hole; then set the router back to `192.168.1.10` and remove the public DNS.

This is a two-minute change, but only if you can reach the router. Do not use a permanent secondary DNS; clients may prefer it and bypass blocking even when Pi-hole is healthy.

---

## 7. Bypass checks: Android Private DNS and router-pushed DNS

Pi-hole only sees queries that are actually sent to it. These bypass it:

- **Android Private DNS (DNS-over-TLS).** If it is set to a hostname, Android sends DNS to that provider, not to Pi-hole. Turn it **off**; see [11-android.md](11-android.md).
- **Router-pushed DNS.** If the router hands out its own address or a public resolver, clients use that. Check `ipconfig /all` on Windows and the Wi-Fi details on Android. The DNS server must be `192.168.1.10`.
- **IPv6 RDNSS.** Router advertisements can hand out an IPv6 DNS server that clients prefer. Disable IPv6 DNS on the LAN, or point it at Pi-hole.
- **Chrome/Edge secure DNS.** Browser DNS-over-HTTPS bypasses the OS resolver. Turn it off if you want Pi-hole to see browser queries.
- **VPNs and Tailscale DNS.** A VPN can set its own DNS. Tailscale's DNS setting can override local DNS; see 10 and 11.

**How to check:** open the Pi-hole **Query Log**, then load a page on the client. If the client's queries do not appear, it is bypassing Pi-hole. On Android, the browser may use DoH even when the system DNS is correct; disable secure DNS in the browser.

---

## 8. How you know it worked

From Windows, after the lease renewal:

```powershell
ipconfig /all
nslookup doubleclick.net
```

Expected: DNS server `192.168.1.10`; `doubleclick.net` returns `0.0.0.0`. The Pi-hole Query Log shows the Windows client. From Android, the query log shows the phone after you load a page (see 11).

---

## 9. Three most likely failures

1. **`pihole` is unhealthy or restarts.** Port 53 is already in use, or the container cannot bind.
   - Check `sudo ss -lntup 'sport = :53'`. On Debian, `systemd-resolved` may hold port 53. Disable its DNS stub or set it to listen on `127.0.0.53` only, then restart Pi-hole. Do not stop Docker's DNS; check the host's own resolver first.
2. **The admin UI password does not work.** `FTLCONF_webserver_api_password` is set, so the web UI is read-only for that setting; changing it in the UI does nothing.
   - Edit `/srv/homelab/.env`, change `PIHOLE_PASSWORD`, then `sudo docker compose --env-file /srv/homelab/.env up -d --force-recreate pihole`. If you removed the variable, the container prints a random password in the logs; check `docker logs pihole`.
3. **Clients still bypass Pi-hole.** The router hands out a second DNS or IPv6 RDNSS, or Android Private DNS is on.
   - `ipconfig /all` on Windows; the DNS server must be only `192.168.1.10`. On Android, Wi-Fi details; turn Private DNS off. Check the router's IPv6 DNS/RDNSS setting. The Pi-hole query log is the proof.

---

## 10. Undo / uninstall

1. **Restore router DNS first:** set the router's DHCP DNS back to its previous value (usually the ISP or `1.1.1.1`). Renew client leases. Do this before stopping Pi-hole, or clients lose DNS.
2. Remove the Tailscale Serve endpoint:
   ```bash
   sudo tailscale serve --https=8443 off
   ```
3. Stop and remove the stack:
   ```bash
   cd /srv/homelab/compose/pihole
   sudo docker compose --env-file /srv/homelab/.env down
   ```
4. **DESTRUCTIVE:** remove the Pi-hole data directory if you want to erase the config, gravity database, and query history:
   ```bash
   sudo rm -rf /srv/homelab/compose/pihole/etc-pihole
   ```
5. Remove `PIHOLE_*` values from `.env` if you are removing the service permanently.
