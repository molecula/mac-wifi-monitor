#!/bin/bash
set -euo pipefail

# wifi-debug installer — sets up launchd services for collector + dashboard server

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
DATA_DIR="$REPO_DIR/data"
PORT="${WIFI_DEBUG_PORT:-8089}"
CURRENT_USER="$(whoami)"

# ── Preflight ──
if [[ "$(uname)" != "Darwin" ]]; then
  echo "Error: macOS required." >&2
  exit 1
fi

if ! command -v python3 &>/dev/null; then
  echo "Error: python3 not found. Install via Xcode CLT (xcode-select --install) or Homebrew." >&2
  exit 1
fi

if ! command -v sqlite3 &>/dev/null; then
  echo "Error: sqlite3 not found." >&2
  exit 1
fi

PYTHON3="$(command -v python3)"
echo "wifi-debug installer"
echo "===================="
echo "  python3:  $PYTHON3 ($(python3 --version 2>&1))"
echo "  repo:     $REPO_DIR"
echo "  data:     $DATA_DIR"
echo "  port:     $PORT"
echo "  user:     $CURRENT_USER"
echo

# ── Create data directory ──
mkdir -p "$DATA_DIR"

# ── Unload existing services ──
for label in com.wifi-debug.collector com.wifi-debug.server; do
  # Try user-level LaunchAgents
  plist="$HOME/Library/LaunchAgents/${label}.plist"
  if [[ -f "$plist" ]]; then
    launchctl unload "$plist" 2>/dev/null || true
    rm -f "$plist"
    echo "Removed old LaunchAgent: $(basename "$plist")"
  fi
  # Try system-level LaunchDaemons
  plist="/Library/LaunchDaemons/${label}.plist"
  if [[ -f "$plist" ]]; then
    echo "Removing old LaunchDaemon: $(basename "$plist") (requires sudo)"
    sudo launchctl unload "$plist" 2>/dev/null || true
    sudo rm -f "$plist"
  fi
done

echo

# ── Generate and load LaunchDaemons ──
# Using LaunchDaemons (system-level) for reliability — they work in all contexts
# and start at boot before login. Requires sudo.

COLLECTOR_PLIST="/Library/LaunchDaemons/com.wifi-debug.collector.plist"
SERVER_PLIST="/Library/LaunchDaemons/com.wifi-debug.server.plist"

echo "Installing LaunchDaemons (requires sudo)..."

sudo tee "$COLLECTOR_PLIST" > /dev/null <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.wifi-debug.collector</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$REPO_DIR/collector.sh</string>
    </array>
    <key>UserName</key>
    <string>$CURRENT_USER</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$DATA_DIR/collector.stdout.log</string>
    <key>StandardErrorPath</key>
    <string>$DATA_DIR/collector.stderr.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>WIFI_DEBUG_DB</key>
        <string>$DATA_DIR/wifi.db</string>
        <key>PATH</key>
        <string>/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
PLIST

sudo tee "$SERVER_PLIST" > /dev/null <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.wifi-debug.server</string>
    <key>ProgramArguments</key>
    <array>
        <string>$PYTHON3</string>
        <string>$REPO_DIR/server.py</string>
    </array>
    <key>UserName</key>
    <string>$CURRENT_USER</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$DATA_DIR/server.stdout.log</string>
    <key>StandardErrorPath</key>
    <string>$DATA_DIR/server.stderr.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>WIFI_DEBUG_DB</key>
        <string>$DATA_DIR/wifi.db</string>
        <key>WIFI_DEBUG_PORT</key>
        <string>$PORT</string>
        <key>PATH</key>
        <string>/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
PLIST

sudo launchctl load "$COLLECTOR_PLIST"
echo "  ✓ Loaded collector"
sudo launchctl load "$SERVER_PLIST"
echo "  ✓ Loaded server"

# ── Health check ──
echo
printf "Waiting for dashboard"
for i in $(seq 1 10); do
  if curl -s -o /dev/null "http://localhost:$PORT/"; then
    echo
    echo
    echo "✓ wifi-debug installed successfully"
    echo
    echo "  Dashboard:   http://localhost:$PORT"
    echo "  Database:    $DATA_DIR/wifi.db"
    echo "  Logs:        $DATA_DIR/*.log"
    echo "  Uninstall:   $REPO_DIR/uninstall.sh"
    echo
    exit 0
  fi
  printf "."
  sleep 1
done

echo
echo "⚠ Server did not respond on port $PORT within 10s."
echo "  Check logs: tail $DATA_DIR/server.stderr.log"
exit 1
