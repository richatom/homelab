# 10 — Windows client

**Goal:** Windows reaches the ThinkPad by name over Tailscale and LAN, tunnels the Syncthing GUI, and syncs the three game-save folders to the server.
**Time:** 30–45 minutes.
**Prerequisites:** [03-ssh-tailscale.md](03-ssh-tailscale.md) and [07-syncthing.md](07-syncthing.md) complete; the ThinkPad is on the tailnet.
**Versions checked 2026-12-02:** current Tailscale for Windows and Syncthing 2.1.7. Official docs: <https://tailscale.com/download/windows> and <https://syncthing.net/downloads/>.

---

## 1. Tailscale

1. Install Tailscale for Windows from <https://tailscale.com/download/windows>.
2. Sign in with the **same identity** you used on the ThinkPad. A different account is a different tailnet and will not see the server.
3. Open PowerShell:

   ```powershell
   tailscale status
   tailscale ping thinkpad
   ```

   Expected: `thinkpad` listed, and `pong` from the ping. If it says `no matching peer`, the accounts differ or the machine name is wrong.

4. Get the server's Tailscale address:

   ```powershell
   tailscale status | Select-String thinkpad
   ```

   Expected: a `100.x.y.z` address and the MagicDNS name.

---

## 2. SSH config and key

The key was created in [03-ssh-tailscale.md](03-ssh-tailscale.md). Confirm it works:

```powershell
ssh -o BatchMode=yes homelab@192.168.1.10 hostname
```

Expected: `thinkpad`, without a password. If it prompts, the key is not installed; go back to 03.

Create or edit `C:\Users\<you>\.ssh\config`:

```text
Host thinkpad
    HostName 100.x.y.z
    User homelab
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    LocalForward 18384 127.0.0.1:8384
    ServerAliveInterval 30
    ServerAliveCountMax 3

Host thinkpad-lan
    HostName 192.168.1.10
    User homelab
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    LocalForward 18384 127.0.0.1:8384
    ServerAliveInterval 30
    ServerAliveCountMax 3
```

Replace `100.x.y.z` with the real address. Test both aliases:

```powershell
ssh -o BatchMode=yes thinkpad hostname
ssh -o BatchMode=yes thinkpad-lan hostname
```

Expected: `thinkpad` from both. `thinkpad` works anywhere on the tailnet; `thinkpad-lan` works only at home.

**Open the Syncthing GUI through the tunnel:**

```powershell
ssh -N thinkpad
```

Leave that window open and browse <http://127.0.0.1:18384>. The Windows client GUI uses 8384; the tunneled server GUI is 18384. If 18384 is already in use, use 28384 for both the left side and the browser.

---

## 3. Syncthing on Windows

1. Install Syncthing for Windows from <https://syncthing.net/downloads/>. If you want it to start at login, add the shortcut to `shell:startup`, or use SyncTrayzor.
2. Open <http://127.0.0.1:8384>.
3. In the ThinkPad GUI, **Actions → Show ID**; copy it.
4. In Windows, **Add Remote Device**, paste the ID, name it `thinkpad`.
5. Accept the Windows device on the ThinkPad; name it `windows-laptop`.

Expected: both devices show **Connected**. If not, see [07-syncthing.md](07-syncthing.md), section 9.

### Add the three folders

Use the exact paths from [07-syncthing.md](07-syncthing.md), section 4:

| Folder | Windows path | Folder ID | Type |
|---|---|---|---|
| Saved Games | `%USERPROFILE%\Saved Games` | `saved-games` | **Send Only** |
| My Games | `%USERPROFILE%\Documents\My Games` | `my-games` | **Send Only** |
| Steam userdata | `%ProgramFiles(x86)%\Steam\userdata\<SteamID3>` | `steam-userdata` | **Send Only** |

For each: **Add Folder** → path → Folder ID → **Send Only** → share with `thinkpad` → no local versioning → Save. Accept on the server and set it to **Receive Only** with staggered versioning.

**Find the SteamID3:**

```powershell
$steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamPath
Get-ChildItem "$steam\userdata"
```

Expected: one or more numeric folders. Add the numeric folder itself.

> **Do not sync all of `AppData`.** It contains caches, tokens, and machine-specific state. Add game-specific folders only when you know a game writes there.

---

## 4. Windows Defender Firewall

On first run, Windows asks whether to allow Syncthing on private networks. Allow **Private**, not Public. If you dismissed it:

1. **Windows Security → Firewall & network protection → Allow an app through firewall**.
2. Find Syncthing and tick **Private**.
3. Do not tick **Public** unless you understand the exposure; the server is on the LAN.

Tailscale and OpenSSH need no inbound rule for outbound connections.

---

## 5. How you know it worked

1. **SSH:** `ssh thinkpad hostname` returns `thinkpad`.
2. **Tailscale:** `tailscale ping thinkpad` returns `pong`.
3. **Syncthing:** all three folders are **Up to Date** on Windows and **Receive Only** on the server.
4. **Test file:** create one in each Windows folder:
   ```powershell
   'test' | Out-File "$env:USERPROFILE\Saved Games\syncthing-test.txt"
   'test' | Out-File "$env:USERPROFILE\Documents\My Games\syncthing-test.txt"
   ```
5. On the ThinkPad:
   ```bash
   find /srv/syncthing/gamesaves -name 'syncthing-test.txt'
   ```
   Expected: the matching paths.
6. **Seafile:** after the rclone sync, the `GameSaves` library shows the files. Delete the test files when done.
7. **Dashboard:** `https://thinkpad.<tailnet>.ts.net:10000` loads Netdata.

---

## 6. Three most likely failures

1. **`ssh thinkpad` says `Permission denied (publickey)`.** Windows is offering the wrong key, or the server's `authorized_keys` has the wrong ownership/mode.
   - Run `ssh -vvv thinkpad` and look for the key offered. On the server: `ls -ld /home/homelab/.ssh`, `ls -l /home/homelab/.ssh/authorized_keys`; directory `700`, file `600`, owner `homelab`. Confirm `AllowUsers homelab` in `/etc/ssh/sshd_config.d/10-hardening.conf`.
2. **Tailscale works, but the MagicDNS name does not resolve in Windows.** Windows is using a different DNS server, or Tailscale DNS is disabled.
   - `tailscale status`; `nslookup thinkpad`; `ipconfig /all`. If the Tailscale DNS suffix is not used, use the `100.x.y.z` address in the SSH config. Do not disable Tailscale DNS on Windows if you want MagicDNS names.
3. **Syncthing says Disconnected, or the GUI tunnel fails.** The server GUI is not on `127.0.0.1:8384`, or local port 18384 is already in use.
   - On the server: `sudo ss -lntp 'sport = :8384'`; expected `127.0.0.1:8384`. On Windows: `netstat -ano | findstr :18384`. Change the local forward to `28384` if needed. Check the Windows firewall for Syncthing on Private.

---

## 7. Undo / uninstall

- Remove the SSH `Host thinkpad` and `Host thinkpad-lan` blocks from `C:\Users\<you>\.ssh\config`. This does not delete the key.
- Remove the Windows key from the server only if you are removing this client:
  ```bash
  sudo editor /home/homelab/.ssh/authorized_keys
  ```
  Delete the `windows-laptop` line. **Do not do this before another key or console access works.**
- In Syncthing, remove the three folders and the `thinkpad` device on Windows; remove `windows-laptop` and the three folders on the server. Removing a folder does not delete its files by default; confirm the dialog.
- Uninstall Syncthing/SyncTrayzor and remove it from `shell:startup`.
- Uninstall Tailscale from **Settings → Apps**. This removes the Windows node from the tailnet only after you sign out/remove it in the admin console; uninstalling alone may leave a stale node.
