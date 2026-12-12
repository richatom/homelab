#!/usr/bin/env bash
set -uo pipefail

# Homelab healthcheck. Prints each failure and exits non-zero if any check fails.
# Intended for a systemd timer every 15 minutes; output goes to the journal.
# Run as root (needs docker and tailscale access).

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ROOT=/srv/homelab
ENV_FILE="$ROOT/.env"
STATE_DIR="${BACKUP_STATE_DIR:-/var/backups/homelab}"
LOG_TAG=homelab-health

FAIL=0

log() {
  printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >&2
  logger -t "$LOG_TAG" -- "$*" || true
}

bad() {
  FAIL=1
  log "FAIL: $*"
}

ok() {
  log "OK: $*"
}

[ -r "$ENV_FILE" ] || { bad "missing $ENV_FILE"; exit 1; }
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

SEAFILE_VOLUME=${SEAFILE_VOLUME%/}
SEAFILE_MOUNT=$(dirname "${SEAFILE_VOLUME:-/srv/seafile/seafile-data}")

# ---------------------------------------------------------------------------
# Units
# ---------------------------------------------------------------------------
for unit in docker tailscaled ssh; do
  if systemctl is-active --quiet "$unit"; then
    ok "unit $unit is active"
  else
    bad "unit $unit is not active"
  fi
done

# ---------------------------------------------------------------------------
# Containers and healthchecks
# ---------------------------------------------------------------------------
CONTAINERS=(pihole seafile-mysql seafile-redis seafile seafile-nginx syncthing netdata)
for c in "${CONTAINERS[@]}"; do
  status=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null || echo missing)
  case "$status" in
    healthy|running) ok "container $c: $status" ;;
    *) bad "container $c: $status" ;;
  esac
done

# ---------------------------------------------------------------------------
# DNS: Pi-hole must resolve and must block a known ad domain.
# ---------------------------------------------------------------------------
if dig +short +time=2 +tries=1 @127.0.0.1 example.com 2>/dev/null \
   | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
  ok "Pi-hole resolves example.com"
else
  bad "Pi-hole does not resolve example.com"
fi

if dig +short +time=2 +tries=1 @127.0.0.1 doubleclick.net 2>/dev/null \
   | grep -qx '0\.0\.0\.0'; then
  ok "Pi-hole blocks doubleclick.net"
else
  bad "Pi-hole is not blocking doubleclick.net"
fi

# ---------------------------------------------------------------------------
# Local HTTP endpoints
# ---------------------------------------------------------------------------
check_http() {
  local name=$1 url=$2
  if curl -fsS --max-time 5 -o /dev/null "$url"; then
    ok "$name responds"
  else
    bad "$name does not respond at $url"
  fi
}

check_http "Seafile nginx" "http://127.0.0.1:8080/"
check_http "Pi-hole admin" "http://127.0.0.1:8081/admin/"
check_http "Netdata API" "http://127.0.0.1:19999/api/v1/info"
check_http "Syncthing API" "http://127.0.0.1:8384/rest/noauth/health"

# ---------------------------------------------------------------------------
# Tailscale
# ---------------------------------------------------------------------------
if command -v tailscale >/dev/null 2>&1; then
  ts_state=$(tailscale status --json 2>/dev/null \
    | grep -o '"BackendState":"[^"]*"' | cut -d'"' -f4 || true)
  if [ "$ts_state" = "Running" ]; then
    ok "Tailscale backend is Running"
  else
    bad "Tailscale backend state: ${ts_state:-unknown}"
  fi

  if [ -n "$(tailscale ip -4 2>/dev/null || true)" ]; then
    ok "Tailscale has an IPv4 address"
  else
    bad "Tailscale has no IPv4 address"
  fi
else
  bad "tailscale command is missing"
fi

# ---------------------------------------------------------------------------
# Disk usage
# ---------------------------------------------------------------------------
for mount in / "$SEAFILE_MOUNT"; do
  if mountpoint -q "$mount" || [ "$mount" = "/" ]; then
    use=$(df -P "$mount" | awk 'NR==2 {gsub(/%/,"",$5); print $5}')
    if [ -n "$use" ] && [ "$use" -ge 90 ]; then
      bad "$mount is ${use}% full"
    else
      ok "$mount is ${use:-unknown}% full"
    fi
  else
    bad "$mount is not mounted"
  fi
done

# ---------------------------------------------------------------------------
# Backup age (must be less than 36 hours)
# ---------------------------------------------------------------------------
if [ -f "$STATE_DIR/last-success" ]; then
  age=$(( $(date +%s) - $(stat -c %Y "$STATE_DIR/last-success") ))
  if [ "$age" -le $((36 * 3600)) ]; then
    ok "last backup is ${age}s old"
  else
    bad "last backup is ${age}s old (>36h)"
  fi
else
  bad "no last-success marker in $STATE_DIR"
fi

if [ "$FAIL" -ne 0 ]; then
  log "healthcheck FAILED"
  exit 1
fi

log "healthcheck passed"
exit 0
