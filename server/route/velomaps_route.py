#!/usr/bin/env python3
"""Velo Maps routing on our own Valhalla server (velo-routing droplet, OpenStreetMap data for
NY, NJ and CT, private network only). Mapbox is gone (12/3): its terms need a paid license for
any app used in vehicles. Apple's own directions (on the phone) give live-traffic routes; this
service gives what Apple's can't — sign wording, exit numbers and lanes, starting the way the
car is going or facing, and going around closed streets.

GET /route?from=<lat>,<lon>&to=<lat>,<lon>[&via=<lat>,<lon>;…][&bearing=<0-359>&clear=<1-200>][&facing=<0-359>][&avoid=<lat>,<lon>;…]
    header X-Velo-App: <APP_TOKEN>
    → OSRM-style JSON (Valhalla's format=osrm: routes[], legs[].steps[] with lanes, exits and
      sign destinations), up to 2 alternatives, plus "velo_closures" when NYC street closures
      were avoided. No live traffic: the app compares with Apple's traffic-aware times.
    bearing (a car already moving: reroutes, faster-route checks): start the route in the
    direction of travel (±45°), so it can't begin with a U-turn. `clear` is accepted for older
    apps and ignored (Valhalla has no maneuver-free start distance). If there's no road that
    way, asked again without.
    facing (a parked car, owner 12/2): the app's best guess, looser — ±90° and only a road
    within 30 m — so it only picks which way along the street; a one-way street the guess
    disagrees with has no matching road, so it's asked again without (the street wins).
    Ferries are avoided and unpaved roads excluded. Only these named, validated values are
    passed on — the phone can't send arbitrary router parameters.
    Street closures (owner, 11/28: reroute around the parade): NYC permitted events that close
    a street (closures.py, refreshed every 15 min from NYC Open Data) near the trip, plus up to
    5 `avoid` points (the rider's own "Road closed" reports), go to Valhalla as
    exclude_locations (≤ 50). A route that still passes a closed block is dropped when another
    one doesn't. If no route gets around them, asked again without (the trip may start or end
    inside one). "velo_closures": [{"name", "until", "lines": [[[lat, lon], …]]}].
    via (Add Stop): stops on the way, in order, at most MAX_STOPS; one leg per stop plus one,
    no alternatives.

POST /route/match   header X-Velo-App, body {"shape": [[lat, lon], …]} (2–MAX_SHAPE points)
    → Apple's route (traffic-aware, chosen on the phone) matched onto our map: the same
      OSRM-style JSON with one route whose steps carry sign wording, exits and lanes.

GET /route/closures   header X-Velo-App
    → {"velo_closures": [...]}: every NYC street closure on now, for the map before a trip.

Guards (owner rule: never blow the budget — the router is ours, so this protects its CPU):
  * a daily cap on router requests (DAILY_ROUTES, default 20000) → 429; the app falls back to
    Apple's directions alone;
  * no router configured → 503 (same fallback);
  * coordinates validated; nginx rate-limits per IP.
Env (from /etc/velomaps-route.env, root:velomaps 0640): VALHALLA_URL, APP_TOKEN, DAILY_ROUTES.
"""
import json, os, re, sys, threading, urllib.error, urllib.request
from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlencode, urlparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import closures  # noqa: E402

STATE = os.environ.get("STATE_DIRECTORY", "/var/lib/velomaps-route")
# Our own Valhalla on the velo-routing droplet, over the private network (12/3: Mapbox's
# terms need a paid license for any vehicle app, so it's gone).
VALHALLA = os.environ.get("VALHALLA_URL", "").strip().rstrip("/")
TOKEN = os.environ["APP_TOKEN"]
DAILY = int(os.environ.get("DAILY_ROUTES", "20000"))
COORD = re.compile(r"^(-?\d{1,2}(?:\.\d{1,7})?),(-?\d{1,3}(?:\.\d{1,7})?)$")
lock = threading.Lock()
FEED = closures.Feed(os.environ.get("CLOSURE_INDEX", os.path.join(os.path.dirname(os.path.abspath(__file__)), "closure-streets.json.gz")),
                     state_path=os.path.join(STATE, "closures.json"))
MAX_AVOID = 5


def parse(value):
    """'lat,lon' → (lat, lon) or None."""
    m = COORD.match(value or "")
    if not m:
        return None
    lat, lon = float(m.group(1)), float(m.group(2))
    return (lat, lon) if -90 <= lat <= 90 and -180 <= lon <= 180 else None


def spend():
    """Reserve one router request from today's budget; False once the cap is reached."""
    path = os.path.join(STATE, f"budget-{date.today().isoformat()}.json")
    with lock:
        used = 0
        if os.path.exists(path):
            with open(path) as f:
                used = json.load(f)["requests"]
        if used + 1 > DAILY:
            return False
        with open(path, "w") as f:
            json.dump({"requests": used + 1}, f)
        return True


def whole(value, low, high):
    """A whole number in [low, high] from a query value, else None."""
    return int(value) if re.fullmatch(r"\d{1,3}", value or "") and low <= int(value) <= high else None


def avoid_points(value):
    """'lat,lon;lat,lon' (the rider's Road closed reports) → up to MAX_AVOID points; anything
    malformed is dropped."""
    pts = [parse(v) for v in (value or "").split(";")[:MAX_AVOID]]
    return [p for p in pts if p]


FACING_TOLERANCE = 90      # ± degrees: which way along the street, not an exact heading
FACING_RADIUS = 30         # metres: only the road the car is on, not one a block away


MAX_STOPS = 5              # stops on the way in one trip


def stops_from(value):
    """'lat,lon;lat,lon' → [(lat, lon), …], or None when any part is bad or there are too many."""
    parts = [parse(p) for p in (value or "").split(";")]
    return parts if parts and all(parts) and len(parts) <= MAX_STOPS else None


def valhalla_request(a, b, bearing=None, clear=None, points=(), via=None, facing=None):
    """The JSON body for Valhalla's /route. `via`: one stop (lat, lon) or a list, in order."""
    vias = [via] if via and isinstance(via[0], (int, float)) else list(via or [])
    stops = [a] + vias + [b]
    locations = [{"lat": round(p[0], 6), "lon": round(p[1], 6), "type": "break"} for p in stops]
    if bearing is not None:
        # A car already moving: start the way it's going (Valhalla has no maneuver-free
        # distance like Mapbox's avoid_maneuver_radius; the heading alone stops the U-turn).
        locations[0].update(heading=bearing, heading_tolerance=45)
    elif facing is not None:
        locations[0].update(heading=facing, heading_tolerance=FACING_TOLERANCE, radius=FACING_RADIUS)
    body = {
        "locations": locations,
        "costing": "auto",
        "costing_options": {"auto": {"use_ferry": 0.0, "exclude_unpaved": True}},
        "directions_options": {"units": "kilometers"},
        "format": "osrm",               # OSRM-style JSON: the app's existing parser reads it
        "shape_format": "geojson",
        "banner_instructions": False,
        "voice_instructions": False,
    }
    if not vias:
        body["alternates"] = 2
    if points:
        body["exclude_locations"] = [{"lat": round(p[0], 6), "lon": round(p[1], 6)} for p in points]
    return body


def valhalla(path, body, timeout=12):
    req = urllib.request.Request(f"{VALHALLA}{path}", data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "User-Agent": "velomaps-route/2.0"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def directions(a, b, bearing=None, clear=None, points=(), via=None, facing=None):
    return valhalla("/route", valhalla_request(a, b, bearing, clear, points, via, facing))


MAX_SHAPE = 4000           # points of an Apple route the phone may send (it thins longer ones)


def shape_from(body):
    """{"shape": [[lat, lon], …]} → [(lat, lon), …], or None when malformed or too long."""
    try:
        pts = json.loads(body)["shape"]
    except (ValueError, KeyError, TypeError):
        return None
    if not isinstance(pts, list) or not 2 <= len(pts) <= MAX_SHAPE:
        return None
    out = []
    for p in pts:
        if not (isinstance(p, list) and len(p) == 2 and all(isinstance(v, (int, float)) for v in p)):
            return None
        if not (-90 <= p[0] <= 90 and -180 <= p[1] <= 180):
            return None
        out.append((float(p[0]), float(p[1])))
    return out


def match(shape):
    """Apple's route line → Valhalla's map-matched route, OSRM-style, as {"code", "routes"}."""
    body = valhalla("/trace_route", {
        "shape": [{"lat": round(a, 6), "lon": round(b, 6)} for a, b in shape],
        "costing": "auto", "shape_match": "map_snap",
        # The phone fills long gaps (tunnels) itself; a wide breakage distance keeps the whole
        # drive one match if a gap still gets through.
        "trace_options": {"breakage_distance": 10000},
        "directions_options": {"units": "kilometers"},
        "format": "osrm", "shape_format": "geojson",
        "banner_instructions": False, "voice_instructions": False,
    }, timeout=15)
    data = json.loads(body)
    if "routes" not in data and "matchings" in data:      # OSRM's match shape → route shape
        data["routes"] = data.pop("matchings")
    data.pop("tracepoints", None)
    return json.dumps(data, separators=(",", ":")).encode()


def ok(body):
    try:
        return json.loads(body).get("code") == "Ok"
    except ValueError:
        return False


def around(body, points, touched):
    """The router's answer with the routes that still pass a closed point (any near the trip, sent
    or not) dropped, unless every route does, and the closures for the app to draw."""
    data = json.loads(body)
    routes = data.get("routes") or []
    clear = [r for r in routes
             if not closures.passes([(c[1], c[0]) for c in r.get("geometry", {}).get("coordinates", [])], points)]
    if clear:
        data["routes"] = clear
    if touched:
        data["velo_closures"] = closures.summary(touched)
    return json.dumps(data, separators=(",", ":")).encode()


def through(body, unsent):
    """Closed points that weren't sent (past the 50 we send) and that every route passes."""
    if not unsent:
        return []
    lines = [[(c[1], c[0]) for c in r.get("geometry", {}).get("coordinates", [])]
             for r in json.loads(body).get("routes") or []]
    hits = [closures.near(line, unsent) for line in lines]
    if not lines or not all(hits):
        return []
    return list(dict.fromkeys(p for h in hits for p in h))[:closures.MAX_POINTS // 2]


class Handler(BaseHTTPRequestHandler):
    server_version = "velomaps-route"

    def log_message(self, *args):          # no request lines (they'd hold where people drive)
        pass

    def send(self, code, body=b"", ctype="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/route/health":
            state = "ok" if VALHALLA else "ok (no router configured)"
            return self.send(200, f"{state}; {len(FEED.now_active())} street closures active".encode())
        if url.path not in ("/route", "/route/closures"):
            return self.send(404)
        if self.headers.get("X-Velo-App") != TOKEN:
            return self.send(403)
        if url.path == "/route/closures":
            # Every closure on now (or within the half-hour lead), for the map before a trip.
            # No router call, so nothing from the budget; nothing about the rider is sent.
            on = FEED.now_active()
            body = {"velo_closures": closures.summary([(c, c["blocks"]) for c in on])}
            return self.send(200, json.dumps(body, separators=(",", ":")).encode(), "application/json")
        q = parse_qs(url.query)
        a, b = parse((q.get("from") or [""])[0]), parse((q.get("to") or [""])[0])
        via = stops_from((q.get("via") or [""])[0]) if q.get("via") else None
        if not a or not b or (q.get("via") and not via):
            return self.send(400)
        if not VALHALLA:
            return self.send(503, b"routing not configured")
        bearing = whole((q.get("bearing") or [""])[0], 0, 359)
        clear = whole((q.get("clear") or [""])[0], 1, 200)
        facing = None if bearing is not None else whole((q.get("facing") or [""])[0], 0, 359)
        reported = avoid_points((q.get("avoid") or [""])[0])
        # Every closed block near the trip, nearest the straight line first; 50 are sent.
        # (The stop is left out of the corridor: a street fair at the stop is the rider's call.)
        nearby, touched = closures.pick(FEED.now_active(), a, b, extra=reported, limit=10_000)
        points, unsent = nearby[:closures.MAX_POINTS], nearby[closures.MAX_POINTS:]
        # With a heading (or a parked car's facing) first; if there's no road that way (GPS
        # course off, parking lot, a one-way street the other way), once more without. With closures first; if no route gets around them, once
        # more without. If every route uses a closed block that didn't fit in the 50, once
        # more with those blocks in. Each try is one request from the budget (at most 3).
        tries, spent, refined = [(bearing, facing, points)], 0, False
        while tries and spent < 3:
            heading, face, pts = tries.pop(0)
            spent += 1
            if not spend():
                return self.send(429, b"daily routing budget reached")
            try:
                body = directions(a, b, heading, clear, pts, via, facing=face)
            except urllib.error.HTTPError as e:
                # Valhalla answers 400 when it can't route as asked: no road that way within
                # the radius (heading/facing), or the start/end sits inside an excluded block.
                print(f"valhalla error: HTTP {e.code}", flush=True)
                if e.code == 400 and (heading is not None or face is not None):
                    tries = [(None, None, pts)]
                    continue
                if e.code == 400 and pts:
                    tries = [(None, None, [])]
                    continue
                return self.send(502)
            except (urllib.error.URLError, TimeoutError) as e:
                print(f"valhalla unreachable: {type(e).__name__}", flush=True)
                return self.send(502)
            if not ok(body):
                if face is not None:                # NoSegment: no road that way within 30 m
                    tries = [(None, None, pts)]
                elif pts:
                    tries = [(heading, None, [])]
                continue
            if not pts:
                return self.send(200, body, "application/json")
            missed = through(body, unsent)
            if missed and not refined and spent < 3:
                refined = True
                keep = reported + missed
                tries = [(heading, face, keep + [p for p in pts if p not in keep][:closures.MAX_POINTS - len(keep)])]
                unsent = [p for p in nearby if p not in tries[0][2]]
                fallback = body
                continue
            return self.send(200, around(body, nearby, touched), "application/json")
        if refined:                         # the refined ask failed: the first answer stands
            return self.send(200, around(fallback, nearby, touched), "application/json")
        return self.send(502)


def do_POST(self):
    url = urlparse(self.path)
    if url.path != "/route/match":
        return self.send(404)
    if self.headers.get("X-Velo-App") != TOKEN:
        return self.send(403)
    n = int(self.headers.get("Content-Length") or 0)
    shape = shape_from(self.rfile.read(n)) if 0 < n <= 256 * 1024 else None
    if not shape:
        return self.send(400)
    if not VALHALLA:
        return self.send(503, b"routing not configured")
    if not spend():
        return self.send(429, b"daily routing budget reached")
    try:
        body = match(shape)
    except urllib.error.HTTPError as e:
        print(f"valhalla match error: HTTP {e.code}", flush=True)
        return self.send(422 if e.code == 400 else 502)
    except (urllib.error.URLError, TimeoutError, ValueError) as e:
        print(f"valhalla match failed: {type(e).__name__}", flush=True)
        return self.send(502)
    self.send(200 if ok(body) else 422, body, "application/json")


Handler.do_POST = do_POST


if __name__ == "__main__":
    os.makedirs(STATE, exist_ok=True)
    FEED.start()
    ThreadingHTTPServer(("127.0.0.1", 3131), Handler).serve_forever()
