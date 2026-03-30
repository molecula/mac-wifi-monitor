#!/usr/bin/env python3
"""WiFi Debug Dashboard Web Server.

Serves the dashboard UI and JSON API endpoints backed by SQLite.
"""

import http.server
import json
import os
import sqlite3
import urllib.parse
from pathlib import Path

DB_PATH = os.environ.get("WIFI_DEBUG_DB", str(Path(__file__).resolve().parent / "data" / "wifi.db"))
STATIC_DIR = str(Path(__file__).parent / "static")
PORT = int(os.environ.get("WIFI_DEBUG_PORT", "8089"))
START_TIME = None


def get_db():
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    return conn


def query_db(sql, params=()):
    try:
        conn = get_db()
        rows = conn.execute(sql, params).fetchall()
        conn.close()
        return [dict(r) for r in rows]
    except Exception as e:
        return {"error": str(e)}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        # Quiet down request logging
        pass

    def send_json(self, data, status=200):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def send_file(self, path, content_type):
        try:
            with open(path, "rb") as f:
                body = f.read()
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except FileNotFoundError:
            self.send_error(404)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query)
        minutes = int(qs.get("minutes", ["60"])[0])

        if path == "/" or path == "/index.html":
            self.send_file(os.path.join(STATIC_DIR, "index.html"), "text/html")

        elif path == "/api/samples":
            rows = query_db(
                """SELECT timestamp, rssi, noise, snr, bssid, channel,
                          tx_rate, mcs, cca, tx_retrans, rx_retries
                   FROM samples
                   WHERE timestamp >= strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', ?)
                   ORDER BY timestamp""",
                (f"-{minutes} minutes",),
            )
            if isinstance(rows, dict) and "error" in rows:
                self.send_json(rows, 500)
            else:
                self.send_json({"samples": rows})

        elif path == "/api/events":
            rows = query_db(
                """SELECT timestamp, event_type, message
                   FROM events
                   WHERE timestamp >= strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', ?)
                   ORDER BY timestamp DESC
                   LIMIT 500""",
                (f"-{minutes} minutes",),
            )
            if isinstance(rows, dict) and "error" in rows:
                self.send_json(rows, 500)
            else:
                self.send_json({"events": rows})

        elif path == "/api/pings":
            # Downsample pings if too many (1/sec * 60min = 3600 points)
            # Return at most ~720 points by averaging over windows
            if minutes <= 5:
                # Return all for short windows
                rows = query_db(
                    """SELECT timestamp, target, rtt_ms, lost
                       FROM pings
                       WHERE timestamp >= strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', ?)
                       ORDER BY timestamp""",
                    (f"-{minutes} minutes",),
                )
            else:
                # Group into 5-second buckets
                rows = query_db(
                    """SELECT
                         strftime('%Y-%m-%d %H:%M:', timestamp) ||
                           printf('%02d', (CAST(strftime('%S', timestamp) AS INTEGER) / 5) * 5) as timestamp,
                         target,
                         ROUND(AVG(rtt_ms), 1) as rtt_ms,
                         MAX(lost) as lost
                       FROM pings
                       WHERE timestamp >= strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', ?)
                       GROUP BY 1, 2
                       ORDER BY 1""",
                    (f"-{minutes} minutes",),
                )
            if isinstance(rows, dict) and "error" in rows:
                self.send_json(rows, 500)
            else:
                self.send_json({"pings": rows})

        elif path == "/api/status":
            latest_sample = query_db(
                "SELECT * FROM samples ORDER BY id DESC LIMIT 1"
            )
            counts = query_db(
                """SELECT
                     (SELECT COUNT(*) FROM samples) as samples_count,
                     (SELECT COUNT(*) FROM events) as events_count,
                     (SELECT COUNT(*) FROM pings WHERE lost=1 AND
                       timestamp >= strftime('%Y-%m-%d %H:%M:%S', 'now', 'localtime', '-1 hour')) as recent_losses
                """
            )
            status = {}
            if isinstance(latest_sample, list) and latest_sample:
                s = latest_sample[0]
                status.update(
                    {
                        "rssi": s.get("rssi"),
                        "noise": s.get("noise"),
                        "snr": s.get("snr"),
                        "bssid": s.get("bssid"),
                        "channel": s.get("channel"),
                        "tx_rate": s.get("tx_rate"),
                        "cca": s.get("cca"),
                    }
                )
            if isinstance(counts, list) and counts:
                status.update(counts[0])
            import time
            global START_TIME
            status["uptime_seconds"] = int(time.time() - START_TIME) if START_TIME else 0
            self.send_json(status)

        else:
            self.send_error(404)


def main():
    global START_TIME
    import time
    START_TIME = time.time()

    server = http.server.HTTPServer(("", PORT), Handler)
    print(f"WiFi Debug Dashboard: http://localhost:{PORT}")
    print(f"Database: {DB_PATH}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down.")
        server.server_close()


if __name__ == "__main__":
    main()
