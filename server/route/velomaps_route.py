#!/usr/bin/env python3
"""Velo Maps routing: live-traffic driving routes with up to 2 alternatives, from Mapbox's
driving-traffic profile (owner, 11/9: route with traffic, ask for 2 alternatives per route,
keep checking for a faster route while driving). The Mapbox token never leaves this server.

GET /route?from=<lat>,<lon>&to=<lat>,<lon>[&via=<lat>,<lon>][&bearing=<0-359>&clear=<1-200>][&facing=<0-359>][&avoid=<lat>,<lon>;…]
    header X-Velo-App: <APP_TOKEN>
    → Mapbox Directions JSON (OSRM-style: routes[], legs[].steps[] with lanes, exits and
      sign destinations), plus "velo_closures" when NYC street closures were avoided.
    bearing/clear (a car already moving: reroutes, faster-route checks): start the route in
    the direction of travel (±45°) with no significant maneuver in the first `clear` metres,
    so it can't begin with a U-turn. If Mapbox finds no road that way, asked again without.
    facing (a parked car, owner 12/2: maps can't tell which way you face at the start): the
    app's best guess (where it parked, the phone's compass and mount). Looser than a moving
    car's bearing — ±90°, so it only picks which way along the street, and only a road within
    30 m may match — and no maneuver-free distance (the first corner may be the turn). A
    one-way street the guess disagrees with has no matching road, so Mapbox says NoSegment
    and it is asked again without: the street's direction always wins over the guess. A
    bearing, when sent, wins over facing.
    Every request excludes ferries and unpaved roads. Only these named, validated values are
    passed on — the phone can't send arbitrary Mapbox parameters.
    Street closures (owner, 11/28: reroute around the parade): NYC permitted events that close
    a street (closures.py, refreshed every 15 min from NYC Open Data) near the trip, plus up to
    5 `avoid` points (the rider's own "Road closed" reports), go to Mapbox as
    exclude=point(lon lat) (≤ 50). Mapbox's exclusions are best effort, so a route that still
    passes a closed block is dropped when another one doesn't. If Mapbox finds no route with
    the closures, asked again without them (the trip may start or end inside one).
    "velo_closures": [{"name", "until", "lines": [[[lat, lon], …]]}] — what the app draws.
    via (owner, 11/28: Add Stop, like Apple Maps): stops on the way, in the order to visit
    them, "lat,lon" or "lat,lon;lat,lon;…" (owner, 12/2: adding a stop adds one, it no longer
    replaces the last; at most MAX_STOPS). The route has one leg per stop plus one (Mapbox
    gives no alternatives for more than two waypoints, so none are asked for).

GET /route/closures   header X-Velo-App: <APP_TOKEN>
    → {"velo_closures": [...]}: every NYC street closure on now, same shape, so the app can
      draw them (yellow) before a trip is planned (owner, 11/28). No Mapbox request.

Guards (owner rule: never blow the budget):
  * a hard daily cap on requests sent to Mapbox (DAILY_ROUTES, default 3000 ≈ 90k a month,
    under Mapbox's free monthly allowance) → 429 once reached; the app falls back to the
    public OSRM server, then Apple;
  * no Mapbox token configured → 503 (same fallback);
  * coordinates validated; nginx rate-limits per IP.
Env (from /etc/velomaps-route.env, root:velomaps 0640): MAPBOX_TOKEN, APP_TOKEN, DAILY_ROUTES.
"""
import json, os, re, sys, threading, urllib.error, urllib.request
from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlencode, urlparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import closures  # noqa: E402

STATE = os.environ.get("STATE_DIRECTORY", "/var/lib/velomaps-route")
MAPBOX = os.environ.get("MAPBOX_TOKEN", "").strip()
TOKEN = os.environ["APP_TOKEN"]
DAILY = int(os.environ.get("DAILY_ROUTES", "3000"))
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
    """Reserve one Mapbox request from today's budget; False once the cap is reached."""
    path = os.path.join(STATE, f"budget-{date.today().isoformat()}.json")
    with lock:
        used = json.load(open(path))["requests"] if os.path.exists(path) else 0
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


def directions(a, b, bearing=None, clear=None, points=(), via=None, facing=None):
    # `via`: one stop (lat, lon) or a list of them, in order.
    vias = [via] if via and isinstance(via[0], (int, float)) else list(via or [])
    stops = [a] + vias + [b]
    coords = ";".join(f"{p[1]:.6f},{p[0]:.6f}" for p in stops)
    exclude = "ferry,unpaved" + "".join(f",point({p[1]:.6f} {p[0]:.6f})" for p in points)
    q = {"alternatives": "false" if via else "true", "geometries": "geojson", "overview": "full",
         "steps": "true", "exclude": exclude, "access_token": MAPBOX}
    if bearing is not None:
        q["bearings"] = f"{bearing},45" + ";" * (len(stops) - 1)    # the start only
        q["avoid_maneuver_radius"] = str(clear or 50)
    elif facing is not None:
        q["bearings"] = f"{facing},{FACING_TOLERANCE}" + ";" * (len(stops) - 1)
        q["radiuses"] = f"{FACING_RADIUS}" + ";unlimited" * (len(stops) - 1)
    req = urllib.request.Request(f"https://api.mapbox.com/directions/v5/mapbox/driving-traffic/{coords}?{urlencode(q, quote_via=quote)}",
                                 headers={"User-Agent": "velomaps-route/1.0"})
    with urllib.request.urlopen(req, timeout=12) as r:
        return r.read()


def ok(body):
    try:
        return json.loads(body).get("code") == "Ok"
    except ValueError:
        return False


def around(body, points, touched):
    """Mapbox's answer with the routes that still pass a closed point (any near the trip, sent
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
    """Closed points that weren't sent (past Mapbox's 50) and that every route passes."""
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
            state = "ok" if MAPBOX else "ok (no mapbox token)"
            return self.send(200, f"{state}; {len(FEED.now_active())} street closures active".encode())
        if url.path not in ("/route", "/route/closures"):
            return self.send(404)
        if self.headers.get("X-Velo-App") != TOKEN:
            return self.send(403)
        if url.path == "/route/closures":
            # Every closure on now (or within the half-hour lead), for the map before a trip.
            # No Mapbox call, so nothing from the budget; nothing about the rider is sent.
            on = FEED.now_active()
            body = {"velo_closures": closures.summary([(c, c["blocks"]) for c in on])}
            return self.send(200, json.dumps(body, separators=(",", ":")).encode(), "application/json")
        q = parse_qs(url.query)
        a, b = parse((q.get("from") or [""])[0]), parse((q.get("to") or [""])[0])
        via = stops_from((q.get("via") or [""])[0]) if q.get("via") else None
        if not a or not b or (q.get("via") and not via):
            return self.send(400)
        if not MAPBOX:
            return self.send(503, b"traffic routing not configured")
        bearing = whole((q.get("bearing") or [""])[0], 0, 359)
        clear = whole((q.get("clear") or [""])[0], 1, 200)
        facing = None if bearing is not None else whole((q.get("facing") or [""])[0], 0, 359)
        reported = avoid_points((q.get("avoid") or [""])[0])
        # Every closed block near the trip, nearest the straight line first; Mapbox takes 50.
        # (The stop is left out of the corridor: a street fair at the stop is the rider's call.)
        nearby, touched = closures.pick(FEED.now_active(), a, b, extra=reported, limit=10_000)
        points, unsent = nearby[:closures.MAX_POINTS], nearby[closures.MAX_POINTS:]
        # With a heading (or a parked car's facing) first; if Mapbox has no road that way (GPS
        # course off, parking lot, a one-way street the other way), once more without. With closures first; if Mapbox finds no route around them, once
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
                print(f"mapbox error: HTTP {e.code}", flush=True)       # never the URL (token)
                if e.code == 422 and (heading is not None or face is not None):
                    tries = [(None, None, pts)]
                    continue
                if e.code == 422 and pts:
                    tries = [(None, None, [])]
                    continue
                return self.send(502)
            except (urllib.error.URLError, TimeoutError) as e:
                print(f"mapbox unreachable: {type(e).__name__}", flush=True)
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


if __name__ == "__main__":
    os.makedirs(STATE, exist_ok=True)
    FEED.start()
    ThreadingHTTPServer(("127.0.0.1", 3131), Handler).serve_forever()
