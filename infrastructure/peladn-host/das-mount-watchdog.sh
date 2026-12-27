#!/usr/bin/env bash
# das-mount-watchdog.sh — auto-heal stale LXC bind mounts after a DAS USB flap.
#
# Runs on the Peladn Proxmox host (prop) on a 2-minute systemd timer.
#
# THE CONDITION IT FIXES:
#   When the USB DAS flaps off the bus and re-enumerates, the host re-mounts it at
#   /mnt/pvedas (healthy), but every running LXC with the bind mount
#   (/mnt/pvedas -> /mnt/das) is left pointing at the dead mount instance and gets
#   "Input/output error" until the LXC is rebooted:
#     CT 202  Nextcloud, Immich, Jellyfin, Downtify
#     CT 203  Gotify (its /health stays green while every message fails)
#   Until 2026-12-26 only CT 202 was checked, so Gotify was dead for 20 hours.
#
# IT IS DELIBERATELY CONSERVATIVE. It reboots an LXC only when all of these hold:
#   - the host CAN read .ncdata              (host mount healthy)
#   - the LXC is running and not locked      (no backup or migration in progress)
#   - the LXC CANNOT read .ncdata, twice in a row
#   - that LXC was not rebooted by this script within RATE_LIMIT_S
#     (one stamp per LXC, so recovering 202 never delays 203)
#
#   If the HOST can't read .ncdata the drive is gone and a reboot won't help, so it
#   only alerts (at most once per ALERT_REPEAT_S).
#
# ALERTS go out two ways, because Gotify lives in CT 203, on the DAS:
#   1. mail to root -> proxmox-mail-forward -> the Proxmox notification matcher.
#      Needs the matcher to use an authenticated SMTP target. The built-in
#      mail-to-root target is rejected by Gmail (no SPF/DKIM). See README.md.
#   2. Gotify, best effort, only if GOTIFY_TOKEN_FILE exists.

set -uo pipefail

LXC_IDS="${LXC_IDS:-202 203}"
HOST_NCDATA="${HOST_NCDATA:-/mnt/pvedas/nextcloud/data/.ncdata}"
LXC_NCDATA="${LXC_NCDATA:-/mnt/das/nextcloud/data/.ncdata}"
RATE_LIMIT_S="${RATE_LIMIT_S:-900}"          # per LXC: at most one reboot per 15 min
ALERT_REPEAT_S="${ALERT_REPEAT_S:-3600}"     # repeat an unresolved alert at most hourly
RETRY_S="${RETRY_S:-5}"                      # wait before confirming a failed read
VERIFY_TRIES="${VERIFY_TRIES:-24}"           # x 5 s after a reboot
VERIFY_WAIT_S="${VERIFY_WAIT_S:-5}"
STATE_DIR="${STATE_DIR:-/run/das-mount-watchdog}"
MAIL_TO="${MAIL_TO:-root}"
GOTIFY_URL="${GOTIFY_URL:-http://192.168.4.13:8800}"
GOTIFY_TOKEN_FILE="${GOTIFY_TOKEN_FILE:-/etc/das-watchdog-gotify.token}"

mkdir -p "$STATE_DIR"

log(){ logger -t das-watchdog "$*"; echo "das-watchdog: $*"; }

notify(){
  local title="$1" msg="$2" prio="${3:-7}" tok
  printf 'To: %s\nSubject: %s\n\n%s\n' "$MAIL_TO" "$title" "$msg" \
    | timeout 20 sendmail -t || log "ERROR: could not hand the alert mail to sendmail: $title"
  [ -r "$GOTIFY_TOKEN_FILE" ] || return 0
  tok="$(cat "$GOTIFY_TOKEN_FILE")"
  curl -fsS -m 8 -X POST "$GOTIFY_URL/message" -H "X-Gotify-Key: $tok" \
    -F "title=$title" -F "message=$msg" -F "priority=$prio" >/dev/null 2>&1 \
    || log "Gotify push failed: $title"
}

# due NAME SECONDS: true, and stamps the time, if NAME last fired SECONDS or more ago.
due(){
  local f="$STATE_DIR/$1" now last=0
  now="$(date +%s)"
  [ -f "$f" ] && last="$(cat "$f")"
  [ $(( now - ${last:-0} )) -ge "$2" ] || return 1
  echo "$now" > "$f"
}

host_reads(){ timeout 15 head -c 8 "$HOST_NCDATA" >/dev/null 2>&1; }
lxc_reads(){ timeout 15 pct exec "$1" -- head -c 8 "$LXC_NCDATA" >/dev/null 2>&1; }

# recover LXC: returns 0 if there was nothing to do or it recovered.
recover(){
  local id="$1" i
  if ! pct status "$id" 2>/dev/null | grep -q running; then return 0; fi
  if lxc_reads "$id"; then return 0; fi
  sleep "$RETRY_S"
  if lxc_reads "$id"; then return 0; fi
  if ! host_reads; then log "CT $id: host lost the DAS while checking; not rebooting"; return 1; fi

  log "CT $id: stale bind detected (host OK, CT cannot read $LXC_NCDATA)"
  if pct config "$id" | grep -q '^lock:'; then
    log "CT $id: locked (backup or migration running); will retry next tick"
    due "alert-locked-$id" "$ALERT_REPEAT_S" \
      && notify "DAS: CT $id stale but locked" "CT $id cannot read the DAS, but it is locked by a backup or migration. The watchdog will reboot it once the lock clears." 7
    return 1
  fi
  if ! due "reboot-$id" "$RATE_LIMIT_S"; then
    log "CT $id: already rebooted within ${RATE_LIMIT_S}s; skipping this tick"
    return 1
  fi

  log "CT $id: recovering with pct reboot"
  if ! timeout 150 pct reboot "$id"; then log "CT $id: pct reboot returned an error or timed out"; fi
  for i in $(seq 1 "$VERIFY_TRIES"); do
    sleep "$VERIFY_WAIT_S"
    if lxc_reads "$id"; then
      log "CT $id: recovered, it can read the DAS again"
      notify "DAS auto-recover: CT $id is back" "The USB DAS dropped and came back. CT $id had a stale mount, so the watchdog rebooted it. It can read the DAS again. Writes in progress at the time of the drop may be lost." 5
      return 0
    fi
  done
  log "ERROR: CT $id still cannot read the DAS after the reboot"
  notify "DAS recovery FAILED: CT $id" "Rebooted CT $id but it still cannot read $LXC_NCDATA. Needs a human." 10
  return 1
}

# --- host mount --------------------------------------------------------------
if ! host_reads; then
  log "HOST mount unhealthy ($HOST_NCDATA unreadable): DAS dropped. NOT rebooting any LXC."
  due alert-host-down "$ALERT_REPEAT_S" \
    && notify "DAS DOWN on Peladn" "The host cannot read $HOST_NCDATA: the USB DAS dropped and is not mounted. Nextcloud, Immich, Jellyfin and Gotify are affected. If this does not clear by itself, check the USB cable and enclosure." 9
  exit 1
fi
rm -f "$STATE_DIR/alert-host-down"

# --- NFS server --------------------------------------------------------------
# A DAS flap can make systemd STOP nfs-server (it depends on the /mnt/pvedas
# mount) and then NOT restart it when the mount returns. nfs-server exports
# /mnt/pvedas/{karakeep,mem0-backups,n8n} to the k8s cluster, so when it stays
# down karakeep wedges (HTTP 502) and the n8n-driven PVC backups can't write.
if ! systemctl is-active --quiet nfs-server; then
  log "nfs-server down while host mount is healthy: restarting + re-exporting"
  if systemctl start nfs-server && exportfs -ra; then
    log "nfs-server restarted"
  else
    log "ERROR: failed to restart nfs-server"
    due alert-nfs "$ALERT_REPEAT_S" \
      && notify "NFS recovery FAILED on Peladn" "nfs-server was down after a DAS flap and did not restart. Karakeep and the k8s PVC backups depend on it." 9
  fi
fi

# --- LXC bind mounts ---------------------------------------------------------
rc=0
for id in $LXC_IDS; do recover "$id" || rc=1; done
exit "$rc"
