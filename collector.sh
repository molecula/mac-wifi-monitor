#!/bin/bash
# WiFi Debug Collector Daemon
# Runs continuously, sampling WiFi metrics into SQLite.
# Uses airportd LQM log lines (no sudo required) as primary data source.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DB="${WIFI_DEBUG_DB:-$SCRIPT_DIR/data/wifi.db}"
SAMPLE_INTERVAL=5
PING_TARGETS=("8.8.8.8")

# ---- Dynamic gateway detection ----
get_gateway() {
  route -n get default 2>/dev/null | awk '/gateway:/{print $2}'
}

mkdir -p "$(dirname "$DB")"

# ---- Initialize database ----
sqlite3 "$DB" <<'SQL'
PRAGMA journal_mode=WAL;

CREATE TABLE IF NOT EXISTS samples (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  timestamp TEXT NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime')),
  rssi INTEGER,
  noise INTEGER,
  snr INTEGER,
  bssid TEXT,
  channel INTEGER,
  tx_rate REAL,
  mcs INTEGER,
  cca REAL,
  tx_retrans INTEGER,
  rx_retries INTEGER
);

CREATE TABLE IF NOT EXISTS events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  timestamp TEXT NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime')),
  event_type TEXT NOT NULL,
  message TEXT
);

CREATE TABLE IF NOT EXISTS pings (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  timestamp TEXT NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime')),
  target TEXT NOT NULL,
  rtt_ms REAL,
  lost INTEGER DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_samples_ts ON samples(timestamp);
CREATE INDEX IF NOT EXISTS idx_events_ts ON events(timestamp);
CREATE INDEX IF NOT EXISTS idx_pings_ts ON pings(timestamp);
SQL

echo "[collector] DB initialized at $DB"

# ---- Track BSSID / channel changes ----
LAST_BSSID=""
LAST_CHANNEL=""

# ---- WiFi sampler using airportd LQM log lines ----
sample_wifi() {
  local lqm
  lqm=$(log show --predicate 'process == "airportd" AND eventMessage CONTAINS "LQM"' \
    --last 10s --info --style compact 2>/dev/null | tail -1)

  [ -z "$lqm" ] && return

  # Parse the LQM line
  local rssi noise snr cca tx_rate bssid channel tx_retrans rx_retries
  rssi=$(echo "$lqm" | grep -oE 'rssi=-?[0-9]+' | head -1 | cut -d= -f2)
  noise=$(echo "$lqm" | grep -oE 'noise=-?[0-9]+' | head -1 | cut -d= -f2)
  snr=$(echo "$lqm" | grep -oE 'snr=[0-9]+' | head -1 | cut -d= -f2)
  cca=$(echo "$lqm" | grep -oE 'cca=[0-9.]+' | head -1 | cut -d= -f2)
  tx_rate=$(echo "$lqm" | grep -oE 'txRate=[0-9.]+' | head -1 | cut -d= -f2)
  bssid=$(echo "$lqm" | grep -oE 'bssid = [^ ]+' | head -1 | awk '{print $3}')
  channel=$(echo "$lqm" | grep -oE 'channel = [0-9]+' | head -1 | awk '{print $3}')
  tx_retrans=$(echo "$lqm" | grep -oE 'txRetrans=[0-9]+' | head -1 | cut -d= -f2)
  rx_retries=$(echo "$lqm" | grep -oE 'rxRetryFrames=[0-9]+' | head -1 | cut -d= -f2)

  [ -z "$rssi" ] && return

  sqlite3 "$DB" "INSERT INTO samples (rssi, noise, snr, bssid, channel, tx_rate, mcs, cca, tx_retrans, rx_retries) \
    VALUES (${rssi:--999}, ${noise:--93}, ${snr:-0}, '${bssid:-unknown}', ${channel:-0}, ${tx_rate:-0}, 0, ${cca:-0}, ${tx_retrans:-0}, ${rx_retries:-0});"

  # Detect BSSID changes
  if [ -n "$LAST_BSSID" ] && [ "$bssid" != "$LAST_BSSID" ] && [ -n "$bssid" ]; then
    sqlite3 "$DB" "INSERT INTO events (event_type, message) VALUES ('bssid_change', 'Roamed from $LAST_BSSID to $bssid on channel $channel');"
    echo "[collector] BSSID CHANGE: $LAST_BSSID -> $bssid"
  fi
  LAST_BSSID="${bssid:-$LAST_BSSID}"

  # Detect channel changes
  if [ -n "$LAST_CHANNEL" ] && [ "$channel" != "$LAST_CHANNEL" ] && [ -n "$channel" ]; then
    sqlite3 "$DB" "INSERT INTO events (event_type, message) VALUES ('channel_change', 'Channel changed from $LAST_CHANNEL to $channel (BSSID: $bssid)');"
    echo "[collector] CHANNEL CHANGE: $LAST_CHANNEL -> $channel"
  fi
  LAST_CHANNEL="${channel:-$LAST_CHANNEL}"
}

# ---- Ping sampler (runs in background) ----
ping_one() {
  local target="$1"
  while true; do
    local result rtt
    if result=$(ping -c 1 -t 2 "$target" 2>/dev/null); then
      rtt=$(echo "$result" | grep 'time=' | grep -oE 'time=[0-9.]+' | cut -d= -f2)
      sqlite3 "$DB" "INSERT INTO pings (target, rtt_ms, lost) VALUES ('$target', ${rtt:-0}, 0);" 2>/dev/null
    else
      sqlite3 "$DB" "INSERT INTO pings (target, rtt_ms, lost) VALUES ('$target', 0, 1);" 2>/dev/null
    fi
    sleep 1
  done
}

# ---- Gateway ping sampler (re-detects gateway each cycle) ----
ping_gateway() {
  local current_gw=""
  while true; do
    local gw
    gw=$(get_gateway)
    if [ -n "$gw" ]; then
      if [ -n "$current_gw" ] && [ "$gw" != "$current_gw" ]; then
        echo "[collector] GATEWAY CHANGE: $current_gw -> $gw"
        sqlite3 "$DB" "INSERT INTO events (event_type, message) VALUES ('gateway_change', 'Gateway changed from $current_gw to $gw');" 2>/dev/null || true
      fi
      current_gw="$gw"
      local result rtt
      if result=$(ping -c 1 -t 2 "$gw" 2>/dev/null); then
        rtt=$(echo "$result" | grep 'time=' | grep -oE 'time=[0-9.]+' | cut -d= -f2)
        sqlite3 "$DB" "INSERT INTO pings (target, rtt_ms, lost) VALUES ('gateway:$gw', ${rtt:-0}, 0);" 2>/dev/null
      else
        sqlite3 "$DB" "INSERT INTO pings (target, rtt_ms, lost) VALUES ('gateway:$gw', 0, 1);" 2>/dev/null
      fi
    fi
    sleep 1
  done
}

# ---- Airportd log event watcher (runs in background) ----
event_watcher() {
  log stream \
    --predicate 'process == "airportd" AND (
      eventMessage CONTAINS "roam trigger" OR
      eventMessage CONTAINS "roaming to" OR
      eventMessage CONTAINS "deauthenticated" OR
      eventMessage CONTAINS "disassociated from" OR
      eventMessage CONTAINS "reassociated" OR
      eventMessage CONTAINS "AUTO-JOIN: Auto-join STARTED" OR
      eventMessage CONTAINS "AUTO-JOIN: Auto-join COMPLETED" OR
      eventMessage CONTAINS "LINK_CHANGED" OR
      eventMessage CONTAINS "APPLE80211_M_SSID_CHANGED" OR
      eventMessage CONTAINS "APPLE80211_M_POWER_CHANGED"
    )' \
    --info \
    --style compact 2>/dev/null | while IFS= read -r line; do
    # Skip header lines from log stream
    echo "$line" | grep -qE '^Filtering|^Timestamp' && continue
    local etype="info"
    echo "$line" | grep -qi 'roam' && etype="roam"
    echo "$line" | grep -qi 'deauthenticated' && etype="deauth"
    echo "$line" | grep -qi 'disassociated from' && etype="disassoc"
    echo "$line" | grep -qi 'reassociated' && etype="reassoc"
    echo "$line" | grep -qi 'AUTO-JOIN.*STARTED' && etype="autojoin_start"
    echo "$line" | grep -qi 'AUTO-JOIN.*COMPLETED' && etype="autojoin_done"
    echo "$line" | grep -qi 'LINK_CHANGED\|SSID_CHANGED\|POWER_CHANGED' && etype="link_changed"

    local safe_msg
    safe_msg=$(echo "$line" | sed "s/'/''/g" | tail -c 500)
    sqlite3 "$DB" "INSERT INTO events (event_type, message) VALUES ('$etype', '$safe_msg');" 2>/dev/null || true
  done
}

# ---- Data retention: keep only 24h ----
cleanup() {
  sqlite3 "$DB" "
    DELETE FROM samples WHERE timestamp < strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', '-24 hours');
    DELETE FROM events WHERE timestamp < strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', '-24 hours');
    DELETE FROM pings WHERE timestamp < strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', '-24 hours');
  " 2>/dev/null || true
}

# ---- Main ----
trap 'echo "[collector] Shutting down..."; kill $(jobs -p) 2>/dev/null; exit 0' INT TERM

echo "[collector] Starting gateway ping loop (auto-detects gateway)..."
ping_gateway &

for t in "${PING_TARGETS[@]}"; do
  echo "[collector] Starting ping loop for $t..."
  ping_one "$t" &
done

echo "[collector] Starting event watcher..."
event_watcher &

echo "[collector] Starting WiFi sampler (every ${SAMPLE_INTERVAL}s)..."
cleanup_counter=0
while true; do
  sample_wifi
  sleep "$SAMPLE_INTERVAL"
  cleanup_counter=$((cleanup_counter + 1))
  if [ $((cleanup_counter % 360)) -eq 0 ]; then
    cleanup
  fi
done
