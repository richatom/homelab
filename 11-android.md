# 11 — Android client

**Goal:** Android reaches the ThinkPad over Tailscale, uses Pi-hole at home without bypassing it, and opens Seafile and the dashboard.
**Time:** 15–20 minutes.
**Prerequisites:** [05-pihole.md](05-pihole.md), [06-seafile.md](06-seafile.md), and [08-monitoring.md](08-monitoring.md) complete; the Android phone is on the home Wi-Fi.
**Versions checked 2026-12-02:** current Tailscale for Android. Official docs: <https://tailscale.com/download/android>.

---

## 1. Tailscale on Android

1. Install **Tailscale** from Google Play.
2. Sign in with the **same identity** as the ThinkPad and Windows. A different account is a different tailnet.
3. Turn the VPN on. Android shows a persistent VPN key notification; that is normal.
4. Open the Tailscale app → **Settings**:
   - **Use Tailscale DNS:** on, if you want Pi-hole/MagicDNS names to work over Tailscale.
   - **Use Tailscale subnets:** on only if you later add a subnet router. You do not have one; leave it off.
   - **Exit node:** none.
5. Verify in the app: `thinkpad` is listed and connected.

**Test:** open `https://thinkpad.<tailnet>.ts.net` in Chrome. The Seafile login page should load. If it does not, see Troubleshooting.

> Tailscale DNS is optional. If you turn it off, you can still reach the server by its `100.x.y.z` address, but MagicDNS names and the Pi-hole global nameserver will not apply. Choose one model and document it:
>
> - **Model A:** Tailscale DNS on, with Pi-hole as the global nameserver. Works at home and away; all DNS goes through Pi-hole when the tailnet is up.
> - **Model B:** Tailscale DNS off, router DNS at home. Works at home only; away, names use the mobile network's DNS and Pi-hole does not block.
>
> Do not mix them and then wonder why blocking is inconsistent.

---

## 2. Android Private DNS (the common bypass)

Android's **Private DNS** uses DNS-over-TLS to a hostname. If it is set, queries go to that provider, **not** to Pi-hole, even when the Wi-Fi DNS is `192.168.1.10`.

Turn it off:

1. **Settings → Network & internet → Private DNS** (the exact menu varies by manufacturer; on Samsung it may be under **Connections → More connection settings → Private DNS**).
2. Choose **Off** (or **Automatic** only if your router is the resolver; **Off** is the clear choice here).
3. Reconnect to Wi-Fi.

**Verify:** load a page, then check the Pi-hole **Query Log**; the phone should appear. If it does not, Private DNS is still on, or the browser is using its own secure DNS.

---

## 3. Router-pushed DNS and Chrome secure DNS

**Router DNS:** the phone gets DNS from the router's DHCP. At home, it should be `192.168.1.10` only.

1. Android Wi-Fi → the connected network → **Details** / **Advanced**.
2. Look at **DNS 1** and **DNS 2**. DNS 1 should be `192.168.1.10`; DNS 2 should be empty.
3. If it shows the router or a public resolver, the router is still handing out its own DNS. Fix the router; see [05-pihole.md](05-pihole.md), section 5. On some phones the DNS field is read-only; the router is the only place to change it.
4. **IPv6 DNS:** if the router advertises an IPv6 DNS server (RDNSS), the phone may prefer it. Disable IPv6 DNS on the LAN, or point it at Pi-hole. Check the phone's Wi-Fi details for an IPv6 DNS entry; if present, that is a bypass.

**Chrome secure DNS:** Chrome can use DNS-over-HTTPS independently of Android.

1. Chrome → **⋮ → Settings → Privacy and security → Use secure DNS**.
2. Turn it **off**, or choose **Custom** and a provider only if you intend to bypass Pi-hole. For this build, off.

**Other browsers:** Firefox has **DNS over HTTPS** under **Settings → Privacy & Security**. Turn it off if you want Pi-hole to see browser queries.

---

## 4. What works where

| App / URL | At home | Away |
|---|---|---|
| Seafile `https://thinkpad.<tailnet>.ts.net` | Yes, over Tailscale or LAN | Yes, over Tailscale |
| Pi-hole admin `https://thinkpad.<tailnet>.ts.net:8443` | Yes | Yes, over Tailscale |
| Netdata `https://thinkpad.<tailnet>.ts.net:10000` | Yes | Yes, over Tailscale |
| DNS through Pi-hole | Yes, if Private DNS is off and the router hands out `.10` | Only if Tailscale DNS is on and Pi-hole is the global nameserver |
| Android game saves | **No Syncthing on Android.** Use Seafile to view/download files. | Same |

**Why no Syncthing on Android?** The requirement is Windows game saves only. Adding Android would create a third writer and more ping-pong risk. Use the Seafile Android app to reach the `GameSaves` library if you need a file on the phone.

---

## 5. How you know it worked

1. **Tailscale:** the app shows `thinkpad` connected.
2. **Seafile:** open `https://thinkpad.<tailnet>.ts.net`, sign in, open `GameSaves`, download a file.
3. **Pi-hole:** open `https://thinkpad.<tailnet>.ts.net:8443`, sign in, check the **Query Log** for the phone after loading a page.
4. **Ad blocking:** in Chrome, open a page with a known ad domain; Pi-hole's query log should show it blocked. If the page loads the ad, the phone is bypassing Pi-hole.
5. **Netdata:** open `https://thinkpad.<tailnet>.ts.net:10000`; the dashboard loads.

---

## 6. Three most likely failures

1. **Pi-hole does not see the phone.** Android Private DNS is on, Chrome secure DNS is on, or the router hands out a second DNS.
   - Turn Private DNS off; turn Chrome secure DNS off; check the Wi-Fi DNS fields; check IPv6 RDNSS on the router. Reload a page and watch the Pi-hole query log. Do not assume the phone uses Pi-hole just because the Wi-Fi says so.
2. **Seafile will not load over Tailscale.** Tailscale is off, the phone is on a captive portal, or the tailnet account differs.
   - Open the Tailscale app and confirm it is connected and the same account. Turn off any other VPN. Try the `100.x.y.z` address directly. If the captive portal blocks the VPN, sign in to the portal first.
3. **The Pi-hole admin page or Netdata does not load.** Tailscale Serve is not running, or the phone's Tailscale DNS is off and MagicDNS does not resolve.
   - On the ThinkPad: `sudo tailscale serve status`; expected 443/8443/10000. Use the `100.x.y.z` address with the port if MagicDNS fails. Do not open the router ports as a workaround.

---

## 7. Undo / uninstall

- Turn off Tailscale on the phone and sign out; remove the device in the Tailscale admin console if you are removing it permanently. Uninstalling the app alone may leave a stale node.
- Set Android Private DNS back to **Automatic** if you changed it for this build.
- Re-enable Chrome secure DNS only if you had it on before.
- Restore the router's DHCP DNS to its previous value if you are removing Pi-hole; see [05-pihole.md](05-pihole.md), section 10.
- Delete the Seafile app's saved account if you added one; this does not delete server data.
