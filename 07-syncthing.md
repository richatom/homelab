# 07 — Syncthing (Windows game saves only)

**Goal:** Windows game saves sync to the ThinkPad, then upload to Seafile; no Android folder; no ping-pong; 30 days of versions on the server.
**Time:** 30–45 minutes.
**Prerequisites:** [06-seafile.md](06-seafile.md) complete and WebDAV returning `207`; Syncthing GUI reachable through an SSH tunnel.
**Versions checked 2026-12-02:** Syncthing 2.1.7. Official docs: <https://docs.syncthing.net/users/versioning.html>.

---

## 1. Service account and folders

Syncthing must not run as root. Create a service account with UID/GID **1001** (or change `.env` and every path if 1001 is taken):

```bash
if ! getent group 1001 >/dev/null; then
  sudo groupadd --system --gid 1001 syncthing
fi
if ! getent passwd 1001 >/dev/null; then
  sudo useradd --system --uid 1001 --gid 1001 \
    --home-dir /srv/syncthing --shell /usr/sbin/nologin syncthing
fi
sudo install -d -o 1001 -g 1001 -m 0750 /srv/syncthing
sudo install -d -o 1001 -g 1001 -m 0750 /srv/syncthing/gamesaves
```

Expected: `id syncthing` shows `uid=1001(syncthing) gid=1001(syncthing)`. If the UID or GID belongs to another account, choose another pair and update `.env`; do not reuse someone else's account.

```bash
id syncthing
```

Update `.env` if it is not 1001:

```dotenv
PUID=1001
PGID=1001
```

> **Do not use `root`.** A Syncthing container running as root writes root-owned files, and the non-root account cannot fix permissions later.

---

## 2. Start the stack and tunnel the GUI

```bash
cd /srv/homelab/compose/syncthing
sudo docker compose --env-file /srv/homelab/.env up -d
sudo docker compose --env-file /srv/homelab/.env ps
```

Expected: `syncthing` is `Up` and `healthy`.

The GUI is bound to `127.0.0.1:8384`. From Windows, open an SSH tunnel:

```powershell
ssh -N -L 18384:127.0.0.1:8384 homelab@192.168.1.10
```

Leave that window open, then open <http://127.0.0.1:18384> in the Windows browser. Over Tailscale, use `homelab@100.x.y.z` instead of the LAN address.

**Why host networking?** Bridge networking hides the host's LAN address and usually forces sync through a relay. Host mode lets Syncthing use LAN discovery and direct transfers. The cost is that the GUI would listen on all interfaces; `STGUIADDRESS=127.0.0.1:8384` keeps it on loopback.

If the GUI is unreachable, check the bind:

```bash
sudo ss -lntp 'sport = :8384'
```

Expected: `127.0.0.1:8384`, not `0.0.0.0:8384`.

---

## 3. Windows: install and add the server

1. Install Syncthing for Windows from <https://syncthing.net/downloads/>. Use the **SyncTrayzor** wrapper if you want it to start at login, or add the Syncthing shortcut to `shell:startup`.
2. Open the Windows GUI at <http://127.0.0.1:8384>.
3. On the ThinkPad GUI, **Actions → Show ID**. Copy the device ID.
4. On Windows, **Add Remote Device**, paste the ThinkPad device ID, name it `thinkpad`.
5. On the ThinkPad, accept the Windows device. Name it `windows-laptop`.

Expected: both sides show the other as **Connected**. If they show **Disconnected**, see Troubleshooting.

---

## 4. Exact Windows save paths

These are the paths to add as **three separate folders**. Do not add `C:\` or the whole user profile.

| Folder name | Windows path | What it covers |
|---|---|---|
| `SavedGames` | `%USERPROFILE%\Saved Games` | Games that use the Saved Games known folder |
| `MyGames` | `%USERPROFILE%\Documents\My Games` | Games that write under Documents |
| `SteamUserdata` | `%ProgramFiles(x86)%\Steam\userdata\<SteamID3>` | Steam Cloud / Steam userdata |

Find your SteamID3 and the actual Steam path:

```powershell
$steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamPath
$steam
Get-ChildItem "$steam\userdata"
```

Expected: a path such as `C:\Program Files (x86)\Steam`, and one or more numeric folders (the SteamID3). Add the numeric folder itself, not all of `userdata`, if only one Windows account uses Steam. If multiple Windows accounts play, add each numeric folder separately.

Some games ignore all three and write under:

- `%USERPROFILE%\AppData\Local\<Game>` (common for Unity games)
- `%USERPROFILE%\AppData\LocalLow\<Company>\<Game>`
- `%USERPROFILE%\Documents\My Games\<Game>`

Those are game-specific. Add a folder only when you know the game writes there; do not blindly sync all of `AppData`.

---

## 5. Folder configuration (Send Only on Windows, Receive Only on the server)

For each of the three folders, on **Windows**:

1. **Add Folder** → set the **Folder Path** to the Windows path above.
2. **Folder ID:** `saved-games`, `my-games`, or `steam-userdata`. Use these exact IDs on both sides so they match.
3. **Folder Type:** **Send Only**.
4. **Sharing:** tick `thinkpad`.
5. **Versioning:** **No File Versioning** on Windows. Versions are kept on the server, not doubled on the client.
6. Save.

On the **ThinkPad**, accept each folder and set:

1. **Folder Path:** `${SYNCTHING_VOLUME}/gamesaves/saved-games` etc. With `SYNCTHING_VOLUME=/srv/syncthing`, the paths are:
   - `/srv/syncthing/gamesaves/saved-games`
   - `/srv/syncthing/gamesaves/my-games`
   - `/srv/syncthing/gamesaves/steam-userdata`
2. **Folder Type:** **Receive Only**.
3. **Versioning:** **Staggered File Versioning** (section 6).
4. Save.

**Why these types?**

- Windows **Send Only** means the server never sends a change back, so a half-written save on the server cannot overwrite a good local save.
- The server **Receive Only** means it accepts Windows changes and never initiates them. This is what stops ping-pong.
- If you later need to restore a save **from** the server, temporarily switch both sides: server **Send Only**, Windows **Receive Only**. After the restore, switch them back. Do not leave both Send & Receive.

> **Do not add an Android folder.** Syncthing is for Windows game saves only. Android uses Seafile for file access; see [11-android.md](11-android.md).

---

## 6. Staggered versioning with real numbers

On the ThinkPad, for each folder, open **Edit → Versioning**:

- **Versioning Type:** Staggered File Versioning.
- **Keep Versions:** leave the default; the parameters below control it.
- **Maximum Age:** `2592000` seconds = **30 days**.
- **Clean Out After:** `30` days.
- **Cleanup Interval:** `3600` seconds = 1 hour.
- **Versions Path:** leave blank; Syncthing uses `.stversions` inside the folder.

If you edit the config file directly, the folder block looks like this (GUI is safer):

```xml
<versioning type="staggered">
  <param key="cleanoutDays" val="30"></param>
  <param key="cleanupIntervalS" val="3600"></param>
  <param key="maxAge" val="2592000"></param>
  <param key="versionPath" val=""></param>
</versioning>
```

Expected: the GUI shows the same numbers. Versions are stored at:

```bash
find /srv/syncthing/gamesaves -type d -name .stversions
```

Expected: one `.stversions` directory per folder. These are on the **128 GB OS disk** at `/srv/syncthing`, **not** on the 500 GB Seafile disk, and they do **not** count against the 400 GB Seafile quota. They do consume the OS disk, together with Docker, MariaDB, logs, and the OS itself. A save that changes every few minutes creates many versions; the 30-day age cap and hourly cleanup bound the age, but there is **no size cap**.

Check the real usage:

```bash
df -h / /srv/syncthing
du -sh /srv/syncthing/gamesaves/*/.stversions
```

If the total grows past roughly 20 GiB, reduce `maxAge`/`cleanoutDays` or remove old versions; do not let versions crowd the OS disk or the Seafile database.

---

## 7. Upload everything to Seafile

The server's `gamesaves` tree is the source for one rclone job. Create the Seafile library first:

1. In Seafile, create a library named exactly `GameSaves`.
2. In a Seafile user's account, create an **app password** if your account uses 2FA; otherwise use the account password. Store it in rclone's config, not in a script.
3. On the ThinkPad, configure the WebDAV remote interactively (avoids the password in shell history):

   ```bash
   rclone config
   ```

   - `n` for new remote.
   - Name: `seafile`.
   - Storage: `webdav`.
   - URL: `https://thinkpad.<tailnet>.ts.net/seafdav/`.
   - Vendor: `other`.
   - User: your Seafile email.
   - Password: your Seafile password or app password (choose `y` to obscure it).
   - Advanced config: no.

   Expected: `Remote config` saved, and `rclone listremotes` shows `seafile:`.

4. Test:

   ```bash
   rclone lsd seafile:GameSaves
   ```

   Expected: no error. An empty library may show nothing.

5. Upload:

   ```bash
   rclone sync /srv/syncthing/gamesaves seafile:GameSaves \
     --create-empty-src-dirs --stats-one-line
   ```

   Expected: `Transferred: ...` and no `403`.

**How often?** The provided `scripts/backup.sh` runs this sync after the restic backups. Schedule it daily (see 09). Do not use `rclone copy` if you want deletions reflected; use `sync`, and understand that a deletion on the server propagates to Seafile. Seafile's library trash and history are the recovery path.

> **DESTRUCTIVE:** `rclone sync` deletes files at the destination that are not at the source. If the source is wrong or empty, it can empty the Seafile library. Test with `rclone sync --dry-run` first, and keep Seafile library history/trash enabled.

---

## 8. How you know it worked

1. On Windows, put a small test file in each folder:
   ```powershell
   'test' | Out-File "$env:USERPROFILE\Saved Games\syncthing-test.txt"
   ```
2. In the Windows Syncthing GUI, each folder shows **Up to Date**, and the ThinkPad shows the file.
3. On the ThinkPad:
   ```bash
   find /srv/syncthing/gamesaves -name 'syncthing-test.txt'
   ```
   Expected: three paths (or one, if you only created one test file).
4. After the rclone sync, the Seafile `GameSaves` library shows the files.
5. Remove the test files after verifying. On Windows, delete them; the server and Seafile should remove them on the next sync. If they do not, check the folder type.

---

## 9. Three most likely failures

1. **`permission denied` on the server folder.** The container writes as UID/GID 1001, but the host directory is owned by root or 1000.
   - `sudo chown -R 1001:1001 /srv/syncthing`; `sudo chmod 750 /srv/syncthing`; restart the container. Do not `chmod 777`; that hides the ownership problem and exposes the data.
2. **The devices never connect (Disconnected).** Host networking is off, the firewall blocks `22000`, or both devices are behind symmetric NAT.
   - Confirm `network_mode: host` in the Compose file. On Windows, allow Syncthing through Windows Defender Firewall for private networks. Check `sudo ss -lunp 'sport = :22000'`. If direct fails, Syncthing falls back to a relay; that is slower but still works. Do not open router ports just for Syncthing; Tailscale is the remote path.
3. **Saves ping-pong or the server overwrites a newer local save.** Both sides are Send & Receive, or the server is Send Only.
   - Set Windows **Send Only**, server **Receive Only**. For a restore, switch deliberately, restore, switch back. Check the folder type in both GUIs; the type is per folder, not per device.

---

## 10. Undo / uninstall

1. In both GUIs, remove the three folders. Choose **Remove** and confirm; this does **not** delete the files by default.
2. On the ThinkPad, stop and remove the stack:
   ```bash
   cd /srv/homelab/compose/syncthing
   sudo docker compose --env-file /srv/homelab/.env down
   ```
3. **DESTRUCTIVE:** remove the Syncthing data and versions:
   ```bash
   sudo rm -rf /srv/syncthing
   ```
   This erases the server's copies and `.stversions`; the Windows originals remain unless you delete them too.
4. Remove the `seafile:` rclone remote:
   ```bash
   rclone config delete seafile
   ```
5. On Windows, uninstall Syncthing/SyncTrayzor and remove it from `shell:startup`.
6. Remove `SYNCTHING_*` and `PUID`/`PGID` from `.env` if you are removing the service permanently.
