#!/usr/bin/env bash
set -Eeuo pipefail

# Homelab nightly backup.
# - Dumps the three Seafile databases.
# - Backs up /etc, compose files, env, Seafile data, Pi-hole, Syncthing,
#   Tailscale state, and game saves to restic repo A (local 500 GB HDD).
# - Optionally backs up critical data (and /srv/seafile if flagged) to repo B
#   (300 GB HDD, rotated off-site).
# - Mirrors game saves to the Seafile "GameSaves" library over WebDAV.
#
# Run as root. The real .env is /srv/homelab/.env (mode 600).

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077

ROOT=/srv/homelab
ENV_FILE="$ROOT/.env"
SEAFILE_COMPOSE="$ROOT/compose/seafile/docker-compose.yml"
STATE_DIR="${BACKUP_STATE_DIR:-/var/backups/homelab}"
LOCK=/run/lock/homelab-backup.lock
LOG_TAG=homelab-backup

log() {
  printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >&2
  logger -t "$LOG_TAG" -- "$*" || true
}

die() {
  log "ERROR: $*"
  exit 1
}

[ "$(id -u)" -eq 0 ] || die "run as root"
[ -r "$ENV_FILE" ] || die "missing $ENV_FILE"
command -v docker >/dev/null 2>&1 || die "docker not installed"
command -v restic >/dev/null 2>&1 || die "restic not installed"

set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

: "${RESTIC_REPO_A:?}" "${RESTIC_PASSWORD_FILE:?}" "${SEAFILE_VOLUME:?}" \
  "${SYNCTHING_VOLUME:?}" "${RCLONE_SEAFILE_REMOTE:?}" "${RCLONE_SEAFILE_LIBRARY:?}"
[ -r "$RESTIC_PASSWORD_FILE" ] || die "missing restic password file"
SEAFILE_VOLUME=${SEAFILE_VOLUME%/}
SYNCTHING_VOLUME=${SYNCTHING_VOLUME%/}
SEAFILE_MOUNT=$(dirname "$SEAFILE_VOLUME")
[ -d "$SEAFILE_VOLUME" ] || die "missing Seafile volume: $SEAFILE_VOLUME"
[ -d "$SYNCTHING_VOLUME" ] || die "missing Syncthing volume: $SYNCTHING_VOLUME"
mountpoint -q "$SEAFILE_MOUNT" || die "Seafile data disk is not mounted at $SEAFILE_MOUNT"

mkdir -p "$STATE_DIR" /var/log/homelab

exec 9>"$LOCK"
flock -n 9 || die "another backup is running"

MOUNTED_A=0
MOUNTED_B=0
cleanup() {
  if [ "$MOUNTED_A" -eq 1 ]; then umount /mnt/backup-a 2>/dev/null || true; fi
  if [ "$MOUNTED_B" -eq 1 ]; then umount /mnt/backup-b 2>/dev/null || true; fi
}
trap cleanup EXIT

# Only unmount what this script mounted. Leave a pre-mounted drive alone.
if ! mountpoint -q /mnt/backup-a; then
  mount /mnt/backup-a || die "backup A is not mounted and mount failed"
  MOUNTED_A=1
fi

# ---------------------------------------------------------------------------
# 1. Seafile database dump. Database first, data directory second.
# ---------------------------------------------------------------------------
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
DB_DUMP="$STATE_DIR/seafile-db-$STAMP.sql.gz"

log "checking Seafile MariaDB health"
[ "$(docker inspect -f '{{.State.Health.Status}}' seafile-mysql 2>/dev/null || echo missing)" = "healthy" ] \
  || die "seafile-mysql is not healthy"

log "dumping Seafile databases"
docker compose --env-file "$ENV_FILE" -f "$SEAFILE_COMPOSE" exec -T db \
  sh -c 'exec mariadb-dump -u root -p"$MYSQL_ROOT_PASSWORD" --single-transaction --quick --routines --events --databases ccnet_db seafile_db seahub_db' \
  | gzip > "$DB_DUMP"
gzip -t "$DB_DUMP" || die "database dump is not a valid gzip file"
log "database dump: $DB_DUMP"

# ---------------------------------------------------------------------------
# 2. Local restic repository A.
# ---------------------------------------------------------------------------
RESTIC_A=(restic -r "$RESTIC_REPO_A" --password-file "$RESTIC_PASSWORD_FILE")
snapshots_json=$("${RESTIC_A[@]}" snapshots --json 2>/dev/null) \
  || die "restic repository A is not initialized"

BACKUP_PATHS=(
  /etc
  /home/homelab
  /root/.config/rclone
  /srv/homelab
  "$SEAFILE_MOUNT"
  "$SYNCTHING_VOLUME"
  /var/backups/homelab
  /var/lib/tailscale
)

avail_a=$(df -B1 --output=avail /mnt/backup-a | tail -n 1)
if printf '%s' "$snapshots_json" | grep -q '"id"'; then
  if [ "$avail_a" -lt $((15 * 1024 * 1024 * 1024)) ]; then
    die "backup A has less than 15 GiB free for an incremental snapshot"
  fi
else
  need_a=$(du -scb "${BACKUP_PATHS[@]}" | tail -n 1 | awk '{print $1}')
  if [ "$avail_a" -lt "$need_a" ]; then
    die "A first backup needs ${need_a} bytes but only ${avail_a} are free"
  fi
fi

log "restic backup to A"
ionice -c2 -n7 nice -n 10 "${RESTIC_A[@]}" backup "${BACKUP_PATHS[@]}" \
  --host thinkpad --tag homelab \
  --exclude-caches \
  --exclude='*.log' \
  --exclude='**/logs/var-log/**' \
  --exclude='**/.cache/**' \
  || die "restic backup A failed"

# ---------------------------------------------------------------------------
# 3. Optional off-site repository B. Critical data by default; full Seafile
#    only when BACKUP_B_FULL_SEAFILE=1 and the free space check passes.
# ---------------------------------------------------------------------------
if ! mountpoint -q /mnt/backup-b; then
  if mount /mnt/backup-b 2>/dev/null; then
    MOUNTED_B=1
  fi
fi

if mountpoint -q /mnt/backup-b; then
  RESTIC_B=(restic -r "$RESTIC_REPO_B" --password-file "$RESTIC_PASSWORD_FILE")
  if "${RESTIC_B[@]}" snapshots >/dev/null 2>&1; then
    B_PATHS=(
      /etc
      /home/homelab
      /root/.config/rclone
      /srv/homelab
      "$SYNCTHING_VOLUME/config"
      /var/backups/homelab
      "$SEAFILE_VOLUME/seafile/conf"
      /var/lib/tailscale
    )

    if [ "${BACKUP_B_FULL_SEAFILE:-0}" = "1" ]; then
      need=$(du -sb "$SEAFILE_VOLUME" | awk '{print $1}')
      avail=$(df -B1 --output=avail /mnt/backup-b | tail -n 1)
      # Hard cap: a full copy on B is only safe below 220 GiB.
      if [ "$need" -gt $((220 * 1024 * 1024 * 1024)) ]; then
        die "Seafile exceeds 220 GiB; B full copy is not allowed"
      fi
      if [ "$avail" -lt "$((need + 5368709120))" ]; then
        die "B cannot hold a full Seafile copy (need ${need} bytes, ${avail} free)"
      fi
      B_PATHS+=("$SEAFILE_MOUNT")
    fi

    log "restic backup to B (full_seafile=${BACKUP_B_FULL_SEAFILE:-0})"
    ionice -c2 -n7 nice -n 10 "${RESTIC_B[@]}" backup "${B_PATHS[@]}" \
      --host thinkpad --tag homelab-critical \
      --exclude-caches \
      --exclude='*.log' \
      --exclude='**/logs/var-log/**' \
      --exclude='**/.cache/**' \
      || die "restic backup B failed"
  else
    log "WARNING: restic repository B is not initialized; skipping"
  fi
else
  log "WARNING: backup B is not connected; skipping"
fi

# ---------------------------------------------------------------------------
# 4. Game saves to the Seafile "GameSaves" library over WebDAV.
#    The remote is configured in /root/.config/rclone/rclone.conf.
# ---------------------------------------------------------------------------
if command -v rclone >/dev/null 2>&1 \
   && rclone listremotes 2>/dev/null | grep -qx "${RCLONE_SEAFILE_REMOTE}:"; then
  log "syncing game saves to Seafile"
  rclone sync "$SYNCTHING_VOLUME/gamesaves" \
    "${RCLONE_SEAFILE_REMOTE}:${RCLONE_SEAFILE_LIBRARY}" \
    --create-empty-src-dirs --stats-one-line \
    || die "rclone game-save sync failed"
else
  log "WARNING: rclone remote not configured; skipping game-save upload"
fi

date -u +%FT%TZ > "$STATE_DIR/last-success"
log "backup complete"
