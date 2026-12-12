# 01 — Network plan

**Goal:** one fixed LAN address for the ThinkPad, one DNS server (Pi-hole), and no port forwarding. Tailscale carries all remote access.
**Time:** 20 minutes.
**Record this plan before installing the OS.** You need to decide the address before SSH, Docker, or DNS exists. The router reservation itself needs the Ethernet MAC, so you may add it right after the install; the static address in [02-thinkpad-os.md](02-thinkpad-os.md) works without waiting for the reservation.

---

## 1. Address plan (record this)

The example uses `192.168.1.0/24`. If your router uses a different subnet, replace `192.168.1.` everywhere before you start.

| Device | Address | How it is assigned | Notes |
|---|---|---|---|
| Router | `192.168.1.1` | Fixed by router | Gateway and DHCP server |
| ThinkPad | `192.168.1.10` | **Static on the ThinkPad + router reservation** | Outside the DHCP pool; server |
| DHCP pool | `192.168.1.100–199` | Router | Keep the server out of this range |
| Pi-hole DNS | `192.168.1.10:53` | Same ThinkPad | DNS only; not DHCP |
| Seafile web | `https://thinkpad.<tailnet>.ts.net` | Tailscale Serve → `127.0.0.1:8080` | No LAN port 80/443 |
| Pi-hole admin | `https://thinkpad.<tailnet>.ts.net:8443` | Tailscale Serve → `127.0.0.1:8081` | LAN admin is loopback only |
| Netdata | `https://thinkpad.<tailnet>.ts.net:10000` | Tailscale Serve → `127.0.0.1:19999` | LAN dashboard is loopback only |
| Syncthing GUI | `127.0.0.1:8384` | Loopback only | Reach it through an SSH tunnel |
| Syncthing sync | `22000/tcp`, `22000/udp`, `21027/udp` | Host network | LAN and Tailscale; no router forward |

Write these in your password manager or a paper note:

- Router admin URL and password.
- ThinkPad Ethernet MAC address (you will read it after install; see below).
- The fixed IP you chose.
- The tailnet name (from Tailscale, after install).

**Why static plus a router reservation?** The static address works even if the router resets, and the reservation stops the router from handing that address to another device. If you only want one method, use the router reservation; it is easier and less likely to break when the interface name changes.

---

## 2. Router: DHCP reservation

The router menus vary. Look for **LAN → DHCP → Address Reservation**, **Static Lease**, or **Bind IP to MAC**.

1. Find the ThinkPad's Ethernet MAC. After Debian is installed, run:

   ```bash
   ip -br link
   ip link show enp0s25
   ```

   Expected output includes `link/ether xx:xx:xx:xx:xx:xx`. The interface on a T530 is usually `enp0s25`; confirm it.

2. In the router, reserve `192.168.1.10` for that MAC.
3. Make sure `192.168.1.10` is **outside** the DHCP pool (`192.168.1.100–199`).
4. Save and reboot the router if it asks.

**Verify from the router:** the reservation table shows `192.168.1.10` and the ThinkPad MAC. From Windows, after the server is up:

```powershell
ping 192.168.1.10
```

Expected: four replies. If it fails, see Troubleshooting.

---

## 3. ThinkPad: static address

Do this during or immediately after the Debian install. The Debian installer can set a static address, or you can edit `/etc/network/interfaces` after first boot. Use **one** method, not both.

### Option A — Debian installer (simpler)

At **Configure the network**:

- **IP address:** `192.168.1.10`
- **Netmask:** `255.255.255.0` (or `/24`)
- **Gateway:** `192.168.1.1`
- **Name server:** `1.1.1.1` (do not point the server at Pi-hole yet; Pi-hole does not exist)
- **Hostname:** `thinkpad`
- **Domain name:** `lan`

Then finish the install. The installer writes `/etc/network/interfaces`.

### Option B — after first boot

`dns-nameservers` is a `resolvconf` hook. Install it first if it is missing, or the nameserver line can silently do nothing:

```bash
if ! dpkg -s resolvconf >/dev/null 2>&1; then
  sudo apt install -y resolvconf
fi
```

Expected: `resolvconf` is installed. If `apt` cannot resolve names because DNS is already broken, fix `/etc/resolv.conf` first or use Option A.

Check the interface name:

```bash
ip -br link
```

Then edit the file:

```bash
sudo cp /etc/network/interfaces /etc/network/interfaces.bak
sudo editor /etc/network/interfaces
```

The stanza should look like this, replacing `enp0s25` if your interface differs:

```text
auto lo
iface lo inet loopback

auto enp0s25
iface enp0s25 inet static
    address 192.168.1.10/24
    gateway 192.168.1.1
    dns-nameservers 1.1.1.1 9.9.9.9
```

Apply it without a full reboot:

```bash
sudo systemctl restart networking
```

If `networking.service` is not present, reboot.

**Verify on the ThinkPad:**

```bash
ip -4 addr show enp0s25
ip route
cat /etc/resolv.conf
ping -c 3 1.1.1.1
```

Expected:

- `inet 192.168.1.10/24` on `enp0s25`.
- `default via 192.168.1.1`.
- `nameserver 1.1.1.1` (or a local stub; see below).
- Three replies from `1.1.1.1`.

> **Do not point the ThinkPad's own DNS at Pi-hole.** If Pi-hole is down, the server cannot resolve names for Docker pulls, updates, or Tailscale. Keep the host on `1.1.1.1` and `9.9.9.9`; point *clients* at Pi-hole. Pi-hole's own upstream is also public.

---

## 4. DNS plan

| Question | Answer |
|---|---|
| Who is DHCP? | The router. Pi-hole is **DNS only**. |
| Who is DNS for LAN clients? | Pi-hole at `192.168.1.10`. |
| Who is DNS for the ThinkPad itself? | Public resolvers (`1.1.1.1`, `9.9.9.9`); not Pi-hole. |
| Who is Pi-hole's upstream? | Public resolvers (`1.1.1.1;9.9.9.9`), not the router (avoids a loop if the router ever points back at Pi-hole). |
| What about Android Private DNS? | Turn it **off**, or it bypasses Pi-hole with DNS-over-TLS. |
| What about router-pushed DNS? | The router must hand out `192.168.1.10` as the only DNS. A second DNS entry lets clients bypass Pi-hole. |
| What about IPv6 DNS? | Router advertisements (RDNSS) can bypass Pi-hole. Disable IPv6 DNS on the LAN, or point it at Pi-hole's IPv6 address. Check with `ip -6 route` and the phone's Wi-Fi details. |
| What about Tailscale DNS? | On clients, either use Pi-hole as the global nameserver (works anywhere), or leave Tailscale DNS off and use Pi-hole only at home. See 10 and 11. |
| What happens if Pi-hole is down? | Clients that use it lose name resolution and ad blocking. The fallback is to set the router's DHCP DNS to `1.1.1.1` temporarily. Do not use a permanent secondary DNS: clients may use it and bypass blocking. |

Later, after Pi-hole is running, change the router's DHCP DNS from `1.1.1.1` to `192.168.1.10`. Do not change the ThinkPad's own resolver.

---

## 5. Ports and exposure

| Port | Where it listens | Reachable from | Purpose |
|---|---|---|---|
| 22 | LAN + Tailscale | LAN, tailnet | OpenSSH and Tailscale SSH |
| 53/tcp, 53/udp | All interfaces on the ThinkPad | LAN, tailnet | Pi-hole DNS |
| 8080 | `127.0.0.1` | ThinkPad only | Seafile nginx; Tailscale Serve proxies it |
| 8081 | `127.0.0.1` | ThinkPad only | Pi-hole admin; Tailscale Serve proxies it |
| 8384 | `127.0.0.1` | ThinkPad only | Syncthing GUI; use an SSH tunnel |
| 19999 | `127.0.0.1` | ThinkPad only | Netdata; Tailscale Serve proxies it |
| 22000/tcp, 22000/udp | All interfaces | LAN, tailnet | Syncthing sync |
| 21027/udp | All interfaces | LAN | Syncthing local discovery |

**Router:** no port forwarding for any of these. UPnP off. No DMZ. No Tailscale subnet router or exit node. Tailscale is a direct WireGuard mesh, not a forwarded port.

**Firewall:** the router's NAT and the loopback bindings are the first line. Do not run `ufw` and Docker together without understanding Docker's iptables rules; Docker publishes ports around UFW. The safest rule is: bind services to `127.0.0.1` unless they must be on the LAN (Pi-hole DNS, SSH, Syncthing sync).

---

## 6. How you know it worked

From Windows, after the server is installed and on the LAN:

```powershell
ping 192.168.1.10
ssh homelab@192.168.1.10 hostname
```

Expected: `ping` replies, and `thinkpad` from `hostname`.

On the ThinkPad:

```bash
ip -4 addr show
ip route
```

Expected: one `192.168.1.10/24` address and a default route via `192.168.1.1`. No second DHCP address on the same interface.

---

## 7. Three most likely failures

1. **Duplicate IP.** Another device already has `192.168.1.10`. The server has connectivity, then drops; `arping` shows two MACs.
   - Find it in the router's client list, remove the old lease, and pick a free address outside the pool. Do not use `.10` if the router's own management address is there.
2. **Wrong interface name.** The file says `enp0s25` but the T530 uses `eno0` or `eth0`. Networking fails at boot.
   - Boot with a monitor/keyboard, run `ip -br link`, fix `/etc/network/interfaces`, then `systemctl restart networking`.
3. **Router still hands out its own DNS.** Clients resolve through the router and bypass Pi-hole. `ipconfig /all` on Windows shows a DNS server that is not `192.168.1.10`.
   - Set the router's DHCP DNS to `192.168.1.10` only, renew the client lease (`ipconfig /release`, `ipconfig /renew`), and re-check. If the router has a separate IPv6 DNS/RDNSS setting, change or disable it.

---

## 8. Undo

- Remove the router's DHCP reservation for the ThinkPad.
- Set the ThinkPad back to DHCP:
  ```bash
  sudo cp /etc/network/interfaces.bak /etc/network/interfaces
  sudo systemctl restart networking
  ```
  If you used the installer's static setting and have no backup, edit the stanza back to `iface enp0s25 inet dhcp`.
- Restore the router's original DHCP DNS (usually the ISP or `1.1.1.1`).
- Remove any local DNS record for `thinkpad.lan`.

No data is destroyed by this part.
