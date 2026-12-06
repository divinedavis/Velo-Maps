#!/usr/bin/env python3
"""Velo Maps place details for search rows (owner, 12/6): what kind of place it is (a
clothing store gets a shirt icon, not a pin) and whether it's open now. Apple's MapKit gives
apps neither the hours nor a "clothing" category, so both come from OpenStreetMap: an index
of named shops, restaurants and other places in NY, NJ and CT built monthly by
scripts/build_places_index.sh (places.sqlite).

POST /places/lookup   header X-Velo-App: <APP_TOKEN>
    {"places": [{"name": "Buck Mason", "lat": 40.74, "lon": -73.99}, …]}   (1–MAX_PLACES)
    → {"places": [{"kind": "clothes", "open": true, "until": "8 PM"} | {"kind": …,
       "open": false, "opens": "11 AM", "day": "tomorrow"} | {"kind": …} | {}, …]}
    in the same order. A place matches an OpenStreetMap place with the same name (letters
    and digits only, case ignored, "the" dropped; or one name inside the other) within
    MATCH_M metres. No match, or hours that can't be read: no "open" key.
GET /places/health → {"ok": true, "places": N}
Env: APP_TOKEN, PLACES_DB (default /opt/velomaps-places/places.sqlite), TZ for local time.
Nothing about the request is logged or stored.
"""
import json, os, re, sqlite3, threading
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from math import cos, radians, sqrt
from zoneinfo import ZoneInfo

import opening_hours

MAX_PLACES = 12
MATCH_M = 120
ZONE = ZoneInfo("America/New_York")


def norm(name):
    s = re.sub(r"[^0-9a-z]+", " ", (name or "").casefold()).strip()
    s = re.sub(r"^the ", "", s)
    return s.replace(" ", "")


def metres(a_lat, a_lon, b_lat, b_lon):
    x = radians(b_lon - a_lon) * cos(radians((a_lat + b_lat) / 2))
    y = radians(b_lat - a_lat)
    return 6_371_000 * sqrt(x * x + y * y)


class Index:
    def __init__(self, path):
        self.db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, check_same_thread=False)
        self.lock = threading.Lock()

    def count(self):
        with self.lock:
            return self.db.execute("SELECT COUNT(*) FROM places").fetchone()[0]

    def find(self, name, lat, lon):
        """The OpenStreetMap place this search row is, or None."""
        want = norm(name)
        if len(want) < 2:
            return None
        d = MATCH_M / 111_000
        with self.lock:
            rows = self.db.execute(
                "SELECT key, kind, hours, lat, lon FROM places WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                (lat - d, lat + d, lon - 1.4 * d, lon + 1.4 * d)).fetchall()
        best = None
        for key, kind, hours, plat, plon in rows:
            if not (key == want or (len(key) >= 4 and (key in want or want in key))):
                continue
            m = metres(lat, lon, plat, plon)
            if m <= MATCH_M and (best is None or (key != want, m) < best[0]):
                best = ((key != want, m), kind, hours)
        return None if best is None else (best[1], best[2])

    def details(self, name, lat, lon, now):
        hit = self.find(name, lat, lon)
        if not hit:
            return {}
        kind, hours = hit
        out = {"kind": kind} if kind else {}
        st = opening_hours.status(hours, now) if hours else None
        if st:
            out.update({k: v for k, v in st.items() if v is not None})
        return out


def parse_request(body):
    try:
        places = json.loads(body)["places"]
    except (ValueError, KeyError, TypeError):
        return None
    if not isinstance(places, list) or not 1 <= len(places) <= MAX_PLACES:
        return None
    out = []
    for p in places:
        try:
            name, lat, lon = str(p["name"])[:120], float(p["lat"]), float(p["lon"])
        except (KeyError, TypeError, ValueError):
            return None
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
            return None
        out.append((name, lat, lon))
    return out


def make_handler(index, token, clock=lambda: datetime.now(ZONE)):
    class Handler(BaseHTTPRequestHandler):
        server_version = "velomaps-places"

        def log_message(self, *args):       # nothing logged: searches say where people go
            pass

        def send(self, code, body=None):
            data = b"" if body is None else json.dumps(body, separators=(",", ":")).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path == "/places/health":
                return self.send(200, {"ok": True, "places": index.count()})
            self.send(404)

        def do_POST(self):
            if self.path != "/places/lookup":
                return self.send(404)
            if self.headers.get("X-Velo-App") != token:
                return self.send(403)
            n = int(self.headers.get("Content-Length") or 0)
            req = parse_request(self.rfile.read(n)) if 0 < n <= 8192 else None
            if req is None:
                return self.send(400)
            now = clock()
            self.send(200, {"places": [index.details(name, lat, lon, now) for name, lat, lon in req]})
    return Handler


if __name__ == "__main__":
    idx = Index(os.environ.get("PLACES_DB", "/opt/velomaps-places/places.sqlite"))
    ThreadingHTTPServer(("127.0.0.1", 3133), make_handler(idx, os.environ["APP_TOKEN"])).serve_forever()
