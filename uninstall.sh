#!/bin/bash
set -euo pipefail

# wifi-debug uninstaller

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
DATA_DIR="$REPO_DIR/data"

echo "Uninstalling wifi-debug..."
echo

# Stop and remove services from both possible locations
for label in com.wifi-debug.collector com.wifi-debug.server; do
  # System-level LaunchDaemons
  plist="/Library/LaunchDaemons/${label}.plist"
  if [[ -f "$plist" ]]; then
    echo "  Stopping $label (requires sudo)..."
    sudo launchctl unload "$plist" 2>/dev/null || true
    sudo rm -f "$plist"
    echo "  ✓ Removed $plist"
  fi
  # User-level LaunchAgents
  plist="$HOME/Library/LaunchAgents/${label}.plist"
  if [[ -f "$plist" ]]; then
    launchctl unload "$plist" 2>/dev/null || true
    rm -f "$plist"
    echo "  ✓ Removed $plist"
  fi
done

echo
echo "✓ Services stopped and removed."

# Offer to delete collected data
if [[ -d "$DATA_DIR" ]]; then
  echo
  read -p "Delete collected data in $DATA_DIR? [y/N] " -n 1 -r
  echo
  if [[ $REPLY =~ ^[Yy]$ ]]; then
    rm -rf "$DATA_DIR"
    echo "  Data deleted."
  else
    echo "  Data kept at $DATA_DIR"
  fi
fi

echo
echo "Done. You can delete the repo directory if you no longer need it."
