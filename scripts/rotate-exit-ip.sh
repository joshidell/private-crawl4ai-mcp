#!/usr/bin/env bash
# Rotate the Crawl4AI exit IP by reconnecting the gluetun VPN container.
#
# Usage: scripts/rotate-exit-ip.sh ["<reason, e.g. 429 example.com>"]
#
# VPN mode only. If the gluetun container is not running (standalone mode), this
# prints "VPN mode not enabled, skipping" and exits 0.
#
# Each reconnect makes gluetun pick a random server that matches SERVER_COUNTRIES /
# SERVER_CITIES from .env, so the server pool is whatever you configured there.
# The script retries up to ROTATE_MAX_TRIES times if the new IP is unchanged, is
# one of the last 5 exits, or is listed in ROTATE_AVOID_IPS.
#
# Prints one line:  status=... old=... new=... location=... tries=N took=Ns
# Exit codes: 0 OK or skipped, 1 error, 3 busy (another rotation running),
#             4 cooldown, 5 hourly/daily limit reached, 6 failed (tunnel left running;
#             gluetun's firewall still blocks non-VPN traffic).
#
# Guards: one rotation at a time, cooldown, per-hour and per-day caps.
# Each rotation interrupts crawls in progress for roughly 10-15 seconds.
# Only rotate when a site actually blocks you (HTTP 429/403 or a challenge page).
set -u

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$ROOT/.env}"

# Read only the settings this script needs from .env (it is never sourced or printed).
env_get() {
  local key="$1" line
  [[ -r "$ENV_FILE" ]] || return 0
  line="$(grep -E "^${key}=" "$ENV_FILE" | tail -1)" || return 0
  line="${line#*=}"; line="${line%\"}"; line="${line#\"}"
  printf '%s' "$line"
}
cfg() { # cfg NAME DEFAULT : environment wins, then .env, then default
  local v="${!1:-}"
  [[ -n "$v" ]] || v="$(env_get "$1")"
  printf '%s' "${v:-$2}"
}

GLUETUN="$(cfg GLUETUN_CONTAINER private-crawl4ai-mcp-gluetun)"
CRAWL="$(cfg CRAWL4AI_CONTAINER private-crawl4ai-mcp)"
COOLDOWN="$(cfg ROTATE_COOLDOWN_SECONDS 120)"
MAX_HOUR="$(cfg ROTATE_MAX_PER_HOUR 10)"
MAX_DAY="$(cfg ROTATE_MAX_PER_DAY 40)"
MAX_TRIES="$(cfg ROTATE_MAX_TRIES 3)"
WAIT="$(cfg ROTATE_WAIT_SECONDS 30)"
AVOID_CFG="$(cfg ROTATE_AVOID_IPS '')"
STATE_DIR="$(cfg ROTATE_STATE_DIR "$ROOT/.rotate-state")"
REASON="$(printf %s "${1:-manual}" | tr -cd 'A-Za-z0-9 ._:/-' | cut -c1-60)"

skip() { echo "VPN mode not enabled, skipping${1:+ ($1)}"; exit 0; }
out() { echo "status=$1 old=${2:--} new=${3:--} location=${4:--} tries=${5:-0} took=${6:-0}s${7:+ $7}"; }
log() { echo "$(date '+%F %T %Z') $*" >> "$STATE_DIR/rotate.log"; }

command -v docker >/dev/null 2>&1 || skip "docker CLI not found"
[[ "$(docker inspect -f '{{.State.Running}}' "$GLUETUN" 2>/dev/null)" == "true" ]] \
  || skip "container $GLUETUN is not running"

# Talk to gluetun's loopback control API from inside the shared network namespace.
api_ip() { docker exec "$GLUETUN" wget -qO- -T 5 http://127.0.0.1:8000/v1/publicip/ip 2>/dev/null; }
ip_now() { api_ip | sed -n 's/.*"public_ip" *: *"\([^"]*\)".*/\1/p'; }
loc_now() { api_ip | sed -n 's/.*"country" *: *"\([^"]*\)".*"city" *: *"\([^"]*\)".*/\1\/\2/p' | tr ' ' '_'; }
vpn_set() { # vpn_set stopped|running
  docker exec "$CRAWL" curl -s -m 10 -X PUT http://127.0.0.1:8000/v1/vpn/status \
    -H 'Content-Type: application/json' -d "{\"status\":\"$1\"}" >/dev/null 2>&1
}

mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR" 2>/dev/null
STATE="$STATE_DIR/state"; touch "$STATE"; chmod 600 "$STATE" 2>/dev/null
exec 9>"$STATE_DIR/lock"
command -v flock >/dev/null 2>&1 && { flock -n 9 || { out BUSY; exit 3; }; }

now=$(date +%s)
last="$(tail -1 "$STATE" | cut -d' ' -f1)"
if [[ -n "$last" ]] && (( now - last < COOLDOWN )); then
  out COOLDOWN "" "" "" 0 0 "retry_in=$(( COOLDOWN - (now - last) ))s"
  log "refused cooldown reason=$REASON"; exit 4
fi
h=$(awk -v t=$((now-3600)) '$1>t' "$STATE" | wc -l)
d=$(awk -v t=$((now-86400)) '$1>t' "$STATE" | wc -l)
if (( h >= MAX_HOUR || d >= MAX_DAY )); then
  out LIMIT "" "" "" 0 0 "hour=$h day=$d"; log "refused limit hour=$h day=$d reason=$REASON"; exit 5
fi

start=$(date +%s); old="$(ip_now)"
avoid=" $AVOID_CFG $old $(tail -5 "$STATE" | cut -d' ' -f3 | tr '\n' ' ') "
try=0; new=""; ok=0
while (( try < MAX_TRIES )); do
  try=$((try+1))
  vpn_set stopped; vpn_set running
  new=""
  for (( i = 0; i < WAIT; i++ )); do
    sleep 1; new="$(ip_now)"
    [[ -n "$new" && "$new" != "$old" ]] && break
  done
  if [[ -z "$new" ]]; then log "try $try: no public IP after ${WAIT}s"; continue; fi
  case "$avoid" in *" $new "*) log "try $try: landed on avoided/recent exit, re-rotating"; continue ;; esac
  ok=1; break
done
# Always leave the tunnel running; the firewall blocks non-VPN egress either way.
vpn_set running
loc="$(loc_now)"; took=$(( $(date +%s) - start ))
echo "$now ${old:-none} ${new:-none}" >> "$STATE"
if (( ok )); then st=OK; rc=0; else st=FAILED; rc=6; fi
log "rotate status=$st reason=$REASON old=${old:-none} new=${new:-none} tries=$try took=${took}s"
out "$st" "$old" "$new" "$loc" "$try" "$took"
exit $rc
