#!/usr/bin/env bash
set -Eeuo pipefail

# Weekly maintenance:
# - restic forget/prune on repos A and B, monthly data check on A.
# - Docker dangling-image, stopped-container, build-cache, and old-image prune.
# - systemd journal vacuum.
# - old local Seafile database dumps.
#
# Run as root. Does not prune Docker volumes: a volume may hold data.

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077

ROOT=/srv/homelab
ENV_FILE="$ROOT/.env"
STATE_DIR="${BACKUP_STATE_DIR:-/var/backups/homelab}"
LOCK=/run/lock/homelab-prune.lock
LOG_TAG=homelab-prune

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

set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

: "${RESTIC_REPO_A:?}" "${RESTIC_PASSWORD_FILE:?}"
[ -r "$RESTIC_PASSWORD_FILE" ] || die "missing restic password file"

exec 9>"$LOCK"
flock -n 9 || die "another prune is running"

MOUNTED_A=0
cleanup() {
  if [ "$MOUNTED_A" -eq 1 ]; then umount /mnt/backup-a 2>/dev/null || true; fi
}
trap cleanup EXIT

if ! mountpoint -q /mnt/backup-a; then
  mount /mnt/backup-a || die "backup A is not mounted and mount failed"
  MOUNTED_A=1
fi

RESTIC_A=(restic -r "$RESTIC_REPO_A" --password-file "$RESTIC_PASSWORD_FILE")
log "restic forget/prune on A"
"${RESTIC_A[@]}" forget \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 3 --prune \
  || die "restic forget/prune A failed"

log "restic check on A"
"${RESTIC_A[@]}" check || die "restic check A failed"

# A full data check is slow. Run a 5% subset on the first Sunday of the month.
if [ "$(date +%u)" = "7" ] && [ "$(date +%d)" -le 7 ]; then
  log "restic check (5% data subset) on A"
  "${RESTIC_A[@]}" check --read-data-subset=5% || die "restic check A failed"
fi

# B is optional and normally off-site.
if mountpoint -q /mnt/backup-b; then
  RESTIC_B=(restic -r "$RESTIC_REPO_B" --password-file "$RESTIC_PASSWORD_FILE")
  if "${RESTIC_B[@]}" snapshots >/dev/null 2>&1; then
    log "restic forget/prune on B"
    "${RESTIC_B[@]}" forget \
      --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune \
      || die "restic forget/prune B failed"
  fi
fi

log "Docker prune"
# Keep tagged images used by pinned compose files for 30 days, then remove
# unused ones. Do not prune volumes.
docker system prune -f --filter "until=168h" >/dev/null
docker image prune -a -f --filter "until=720h" >/dev/null
docker builder prune -f --filter "until=168h" >/dev/null
docker system df >&2

log "journal vacuum"
journalctl --vacuum-time=14d >/dev/null 2>&1 || true
journalctl --vacuum-size=500M >/dev/null 2>&1 || true

# Keep only two weeks of local database dumps; restic holds longer history.
if [ -d "$STATE_DIR" ]; then
  find "$STATE_DIR" -maxdepth 1 -type f -name 'seafile-db-*.sql.gz' -mtime +14 -delete
fi

log "prune complete"
