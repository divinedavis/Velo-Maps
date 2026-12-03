#!/usr/bin/env python3
"""Velo Maps road reports, shared by every rider (owner, 12/3: "lets make them for all users").

A report is a kind and a spot: no account, no free text, nothing about the person beyond a
random per-install id that is only ever stored hashed (for rate limits, "not there", and so
a rider can't confirm their own report). Reports fade on their own; riders passing by can
say a report isn't there any more.

POST /reports            header X-Velo-App: <APP_TOKEN>
    {"kind": "pothole|police|accident|closure", "lat": 40.7, "lon": -73.9, "device": "<uuid>"}
    → 201 {"id": "...", "merged": false}   (a fresh report)
    → 200 {"id": "...", "merged": true}    (same kind already reported within MERGE_M:
                                            counted as a confirmation, its clock restarts)
    → 429 when the device or the whole service is over its limits.
GET  /reports?bbox=<south>,<west>,<north>,<east>   header X-Velo-App
    → {"reports": [{"id", "kind", "lat", "lon", "age_s", "confirmations"}]}  (live ones only;
      the box is at most MAX_BOX degrees on a side)
POST /reports/<id>/gone  {"device": "<uuid>"}  → 204. GONE_VOTES different riders (or the one
    who reported it) take a report down.
GET  /reports/health    → "ok; N live reports"

Lifetimes (a confirmation restarts the clock): police 2 h, accident 3 h, road closed 6 h,
pothole 30 days. Expired rows are deleted, not kept.
Env: APP_TOKEN (shared with the voice and route services), STATE_DIRECTORY (systemd).
"""
import hashlib, json, os, re, sqlite3, threading, time, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

LIFETIME = {"pothole": 30 * 86400, "police": 2 * 3600, "accident": 3 * 3600, "closure": 6 * 3600}
MERGE_M = {"pothole": 25, "police": 150, "accident": 150, "closure": 60}
GONE_VOTES = 2
MAX_BOX = 0.6                       # degrees (~65 km north–south): a long drive's next stretch
MAX_RESULTS = 500
PER_DEVICE_HOUR, PER_DEVICE_DAY = 12, 40
SERVICE_DAY = 20_000                # all riders together: a runaway client can't fill the disk
DEVICE = re.compile(r"^[0-9A-Fa-f-]{32,36}$")
REPORT_ID = re.compile(r"^[0-9a-f]{32}$")


def metres(lat1, lon1, lat2, lon2):
    """Short-distance approximation (equirectangular), plenty for tens of metres."""
    from math import cos, radians, sqrt
    x = radians(lon2 - lon1) * cos(radians((lat1 + lat2) / 2))
    y = radians(lat2 - lat1)
    return 6_371_000 * sqrt(x * x + y * y)


class Store:
    def __init__(self, path, salt, clock=time.time):
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS reports (
                id TEXT PRIMARY KEY, kind TEXT NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL,
                created REAL NOT NULL, refreshed REAL NOT NULL, confirmations INTEGER NOT NULL,
                reporter TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS reports_lat ON reports(lat);
            CREATE TABLE IF NOT EXISTS gone (report TEXT NOT NULL, device TEXT NOT NULL,
                PRIMARY KEY (report, device));
            CREATE TABLE IF NOT EXISTS posts (device TEXT NOT NULL, at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS posts_device ON posts(device, at);
        """)
        self.salt, self.clock, self.lock = salt, clock, threading.Lock()

    def who(self, device):
        return hashlib.sha256((self.salt + device.lower()).encode()).hexdigest()[:32]

    def expire(self):
        now = self.clock()
        for kind, life in LIFETIME.items():
            self.db.execute("DELETE FROM reports WHERE kind = ? AND refreshed < ?", (kind, now - life))
        self.db.execute("DELETE FROM gone WHERE report NOT IN (SELECT id FROM reports)")
        self.db.execute("DELETE FROM posts WHERE at < ?", (now - 86400,))

    def add(self, kind, lat, lon, device):
        """→ (status, body). Same kind close by = a confirmation of that one."""
        with self.lock:
            now, who = self.clock(), self.who(device)
            self.expire()
            hour = self.db.execute("SELECT COUNT(*) FROM posts WHERE device = ? AND at > ?", (who, now - 3600)).fetchone()[0]
            day = self.db.execute("SELECT COUNT(*) FROM posts WHERE device = ?", (who,)).fetchone()[0]
            everyone = self.db.execute("SELECT COUNT(*) FROM posts").fetchone()[0]
            if hour >= PER_DEVICE_HOUR or day >= PER_DEVICE_DAY or everyone >= SERVICE_DAY:
                return 429, {"error": "too many reports"}
            self.db.execute("INSERT INTO posts VALUES (?, ?)", (who, now))
            r = MERGE_M[kind] / 111_000
            near = self.db.execute(
                "SELECT id, lat, lon, reporter FROM reports WHERE kind = ? AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                (kind, lat - r, lat + r, lon - 2 * r, lon + 2 * r)).fetchall()
            near = [n for n in near if metres(lat, lon, n[1], n[2]) <= MERGE_M[kind]]
            if near:
                rid, _, _, reporter = min(near, key=lambda n: metres(lat, lon, n[1], n[2]))
                if reporter != who:     # your own repeat tap doesn't count as a second rider
                    self.db.execute("UPDATE reports SET confirmations = confirmations + 1, refreshed = ? WHERE id = ?", (now, rid))
                else:
                    self.db.execute("UPDATE reports SET refreshed = ? WHERE id = ?", (now, rid))
                self.db.execute("DELETE FROM gone WHERE report = ?", (rid,))
                return 200, {"id": rid, "merged": True}
            rid = uuid.uuid4().hex
            self.db.execute("INSERT INTO reports VALUES (?, ?, ?, ?, ?, ?, 1, ?)",
                            (rid, kind, round(lat, 6), round(lon, 6), now, now, who))
            return 201, {"id": rid, "merged": False}

    def within(self, south, west, north, east):
        with self.lock:
            self.expire()
            now = self.clock()
            rows = self.db.execute(
                "SELECT id, kind, lat, lon, created, confirmations FROM reports "
                "WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ? ORDER BY refreshed DESC LIMIT ?",
                (south, north, west, east, MAX_RESULTS)).fetchall()
            return [{"id": i, "kind": k, "lat": la, "lon": lo, "age_s": int(now - c), "confirmations": n}
                    for i, k, la, lo, c, n in rows]

    def gone(self, rid, device):
        """True when the report came down (or was already gone)."""
        with self.lock:
            who = self.who(device)
            row = self.db.execute("SELECT reporter FROM reports WHERE id = ?", (rid,)).fetchone()
            if not row:
                return True
            if row[0] == who:
                self.db.execute("DELETE FROM reports WHERE id = ?", (rid,))
                return True
            self.db.execute("INSERT OR IGNORE INTO gone VALUES (?, ?)", (rid, who))
            votes = self.db.execute("SELECT COUNT(*) FROM gone WHERE report = ?", (rid,)).fetchone()[0]
            if votes >= GONE_VOTES:
                self.db.execute("DELETE FROM reports WHERE id = ?", (rid,))
                return True
            return False

    def count(self):
        with self.lock:
            self.expire()
            return self.db.execute("SELECT COUNT(*) FROM reports").fetchone()[0]


def parse_bbox(value):
    try:
        s, w, n, e = (float(x) for x in value.split(","))
    except ValueError:
        return None
    if not (-90 <= s < n <= 90 and -180 <= w < e <= 180) or n - s > MAX_BOX or e - w > MAX_BOX:
        return None
    return s, w, n, e


def parse_report(body):
    try:
        d = json.loads(body)
        kind, lat, lon, device = d["kind"], float(d["lat"]), float(d["lon"]), str(d["device"])
    except (ValueError, KeyError, TypeError):
        return None
    if kind not in LIFETIME or not (-90 <= lat <= 90 and -180 <= lon <= 180) or not DEVICE.match(device):
        return None
    return kind, lat, lon, device


def make_handler(store, token):
    class Handler(BaseHTTPRequestHandler):
        server_version = "velomaps-reports"

        def log_message(self, *args):       # no request lines: they'd say where people drive
            pass

        def send(self, code, body=None):
            data = b"" if body is None else json.dumps(body, separators=(",", ":")).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def body(self):
            n = int(self.headers.get("Content-Length") or 0)
            return self.rfile.read(n) if 0 < n <= 1024 else b""

        def do_GET(self):
            url = urlparse(self.path)
            if url.path == "/reports/health":
                return self.send(200, {"ok": True, "live": store.count()})
            if url.path != "/reports":
                return self.send(404)
            if self.headers.get("X-Velo-App") != token:
                return self.send(403)
            box = parse_bbox((parse_qs(url.query).get("bbox") or [""])[0])
            if not box:
                return self.send(400)
            self.send(200, {"reports": store.within(*box)})

        def do_POST(self):
            url = urlparse(self.path)
            if self.headers.get("X-Velo-App") != token:
                return self.send(403)
            if url.path == "/reports":
                r = parse_report(self.body())
                if not r:
                    return self.send(400)
                code, out = store.add(*r)
                return self.send(code, out)
            m = re.fullmatch(r"/reports/([0-9a-f]{32})/gone", url.path)
            if m:
                try:
                    device = str(json.loads(self.body())["device"])
                except (ValueError, KeyError, TypeError):
                    return self.send(400)
                if not DEVICE.match(device):
                    return self.send(400)
                store.gone(m.group(1), device)
                return self.send(204)
            self.send(404)
    return Handler


if __name__ == "__main__":
    state = os.environ.get("STATE_DIRECTORY", "/var/lib/velomaps-reports")
    os.makedirs(state, exist_ok=True)
    salt_file = os.path.join(state, "salt")
    if not os.path.exists(salt_file):
        with open(os.open(salt_file, os.O_WRONLY | os.O_CREAT, 0o600), "w") as f:
            f.write(uuid.uuid4().hex)
    with open(salt_file) as f:
        salt = f.read().strip()
    store = Store(os.path.join(state, "reports.db"), salt)
    ThreadingHTTPServer(("127.0.0.1", 3132), make_handler(store, os.environ["APP_TOKEN"])).serve_forever()
