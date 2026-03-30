# wifi-debug

Real-time WiFi quality monitor for macOS. Samples signal strength, noise, Tx rate, channel congestion, and ping latency via `airportd` system logs, stores everything in SQLite, and serves a live Chart.js dashboard.

![Dashboard](https://img.shields.io/badge/port-8089-blue) ![macOS](https://img.shields.io/badge/macOS-only-lightgrey)

## What it monitors

- **RSSI / Noise / SNR** — signal quality over time
- **Tx Rate** — link speed in Mbps (color-coded by quality)
- **CCA** — channel congestion percentage
- **Ping RTT** — gateway + internet latency, packet loss markers
- **BSSID / Channel changes** — roaming and channel-switch events
- **Tx Retransmits** — retransmission count
- **Event log** — roaming triggers, deauths, auto-join events from airportd

## Quick start

```bash
git clone <repo-url>
cd wifi-debug
./install.sh
open http://localhost:8089
```

The installer sets up two launchd agents that start at login and auto-restart if they crash. No `sudo` required (unless migrating from an older system-level install).

## Requirements

- **macOS** (uses `airportd` logs and `log` CLI)
- **python3** — standard library only, no pip packages needed
  - Ships with Xcode CLT (`xcode-select --install`) or install via Homebrew

## How it works

**`collector.sh`** runs every 5 seconds:
1. Reads the latest `airportd` LQM log line for RSSI, noise, SNR, Tx rate, CCA, retransmits
2. Detects BSSID roams and channel changes, logs them as events
3. Watches `airportd` event stream for roaming triggers, deauths, auto-join events
4. Pings gateway (192.168.4.1) and internet (8.8.8.8) every second
5. Stores everything in a SQLite database

**`server.py`** serves:
- `/` — the dashboard UI
- `/api/samples?minutes=N` — time-series signal/rate/congestion data
- `/api/events?minutes=N` — event log
- `/api/pings?minutes=N` — ping latency data
- `/api/status` — current values for the top bar

Data is retained for 24 hours automatically.

## Configuration

| Env var | Default | Description |
|---------|---------|-------------|
| `WIFI_DEBUG_DB` | `./data/wifi.db` | Path to SQLite database |
| `WIFI_DEBUG_PORT` | `8089` | Dashboard HTTP port |

To change the port, edit `~/.wifi-debug-port` or set it before installing:
```bash
WIFI_DEBUG_PORT=9090 ./install.sh
```

## Management

```bash
# Check service status
launchctl list | grep wifi-debug

# View logs
tail -f data/collector.stderr.log
tail -f data/server.stderr.log

# Restart collector (e.g., after editing collector.sh)
launchctl kickstart -k gui/$(id -u)/com.wifi-debug.collector

# Restart server
launchctl kickstart -k gui/$(id -u)/com.wifi-debug.server
```

## Uninstall

```bash
./uninstall.sh
```

Stops services, removes LaunchAgent plists, and optionally deletes collected data.

## Manual run (without launchd)

```bash
./collector.sh &
python3 server.py
```

## Customizing ping targets

Edit the `PING_TARGETS` array in `collector.sh`:
```bash
PING_TARGETS=("192.168.1.1" "8.8.8.8" "1.1.1.1")
```

Then restart the collector.
