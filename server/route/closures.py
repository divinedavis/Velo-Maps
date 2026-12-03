"""NYC street closures for Velo Maps routing (owner, 11/28: "reroute people … the parade should
reroute people").

Source: NYC Open Data "NYC Permitted Event Information" (tvpp-9vvx, the next month of approved
events). Events whose street_closure_type is a full street closure — parades, street fairs,
block parties, film shoots that close a street — list where they are as text, one piece per
block range: "6 AVENUE between WEST 59 STREET and WEST 34 STREET". Times are the permit's
window (setup to breakdown), so a closure here starts a little early and ends a little late.
The 2025 Macy's parade was in it: 8:30 AM–12 PM, Central Park West, 6 Av, W 34 St, side streets.

DOT construction closures (i6b5-j7bu) are deliberately NOT used: DOT says those streets "may be
closed to through traffic for only a portion of the time, and open at other times", and there
are ~2,500 active at once — avoiding them all day would send drivers around open streets.

How a closure becomes something the router (our Valhalla) avoids:
  1. text → (on street, from street, to street), names normalised ("WEST 34 STREET" and OSM's
     "West 34th Street" both become "W 34 ST");
  2. the street index (scripts/build_closure_streets.py, from OpenStreetMap): the crossings of
     the on-street with the from- and to-streets, and the shortest stretch of the on-street
     between them (which also picks the right borough when a name repeats);
  3. one point in the middle of each closed block (away from the corners, so the router doesn't
     exclude the cross street instead) → Valhalla `exclude_locations`, at most 50 per request.
Exclusions are best effort, so routes that still pass a closed block are dropped
when another route avoids them (see velomaps_route.py).
"""
import gzip, heapq, json, math, re, threading, time, urllib.parse, urllib.request
from datetime import datetime, timedelta

try:
    from zoneinfo import ZoneInfo
    NYC_TZ = ZoneInfo("America/New_York")
except Exception:                                   # no tz database: the server runs in ET anyway
    NYC_TZ = None

EVENTS_URL = "https://data.cityofnewyork.us/resource/tvpp-9vvx.json"
CLOSING = ("Full Street Closure", "Sidewalk and Street Closure")
LEAD = timedelta(minutes=30)        # avoid a closure that starts within the next half hour
MAX_POINTS = 50                     # closed points sent per request (was Mapbox's limit; kept)
NEAR_END = 150                      # m: never exclude a block the trip starts or ends on

# ---------------------------------------------------------------------------------------------
# Street names

ABBR = {"STREET": "ST", "AVENUE": "AVE", "AV": "AVE", "ROAD": "RD", "BOULEVARD": "BLVD",
        "PLACE": "PL", "DRIVE": "DR", "PARKWAY": "PKWY", "LANE": "LN", "COURT": "CT",
        "TERRACE": "TER", "EXPRESSWAY": "EXPY", "HIGHWAY": "HWY", "SQUARE": "SQ", "PLAZA": "PLZ",
        "TURNPIKE": "TPKE", "CIRCLE": "CIR", "EAST": "E", "WEST": "W", "NORTH": "N",
        "SOUTH": "S", "SAINT": "ST", "MOUNT": "MT", "FORT": "FT", "JUNIOR": "JR",
        "FIRST": "1", "SECOND": "2", "THIRD": "3", "FOURTH": "4", "FIFTH": "5", "SIXTH": "6",
        "SEVENTH": "7", "EIGHTH": "8", "NINTH": "9", "TENTH": "10", "ELEVENTH": "11",
        "TWELFTH": "12"}
ALIAS = {"CPW": "CENTRAL PARK W", "CPS": "CENTRAL PARK S", "AVE OF THE AMERICAS": "6 AVE",
         "AVE OF AMERICAS": "6 AVE"}


def norm(name):
    """A street name in one spelling for both the city's data and OpenStreetMap."""
    s = (name or "").upper().replace(".", "").replace("'", "").replace("’", "")
    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    s = re.sub(r"\b(\d+)(ST|ND|RD|TH)\b", r"\1", s)
    words = [ABBR.get(w, w) for w in s.split()]
    half = len(words) // 2
    if words and len(words) % 2 == 0 and words[:half] == words[half:]:
        words = words[:half]                        # the city's "72 STREET 72 STREET"
    s = " ".join(words)
    return ALIAS.get(s, s)


def key(name):
    """Index key: the normalised name without spaces ("GUNHILL" = OSM's "Gun Hill")."""
    return norm(name).replace(" ", "")


def variants(name):
    """The name as given, then with/without a compass word in front: Manhattan's "81 STREET"
    is OSM's "West 81st Street"."""
    k = norm(name)
    words = k.split()
    out = [k]
    if words and words[0] in ("W", "E", "N", "S") and len(words) > 1:
        out.append(" ".join(words[1:]))
    elif words and words[0][:1].isdigit():
        out += [f"W {k}", f"E {k}"]
    return [v.replace(" ", "") for v in out]


PIECE = re.compile(r"^\s*(.+?)\s+between\s+(.+?)\s+and\s+(.+?)\s*$", re.I)


def pieces(location):
    """event_location → [(on, from, to)], normalised. Addresses ("841 58 STREET") and park or
    plaza areas ("Central Park: …") are not street stretches and are skipped."""
    out = []
    for part in (location or "").split(","):
        if ":" in part:
            continue
        m = PIECE.match(part)
        if m:
            on, a, b = (norm(g) for g in m.groups())   # spelled out; Streets.blocks keys them
            if on and a and b and (on, a, b) not in out:
                out.append((on, a, b))
    return out


# ---------------------------------------------------------------------------------------------
# Geometry (metres; an equirectangular approximation is plenty at city scale)

def _xy(p, lat0):
    return (p[1] * 111_320 * math.cos(math.radians(lat0)), p[0] * 110_540)


def dist(a, b):
    ax, ay = _xy(a, a[0]); bx, by = _xy(b, a[0])
    return math.hypot(ax - bx, ay - by)


def seg_dist(p, a, b):
    """Metres from p to the segment a–b (all (lat, lon))."""
    px, py = _xy(p, p[0]); ax, ay = _xy(a, p[0]); bx, by = _xy(b, p[0])
    dx, dy = bx - ax, by - ay
    t = 0 if dx == dy == 0 else max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)))
    return math.hypot(px - ax - t * dx, py - ay - t * dy)


def along(line, frac):
    """The point `frac` of the way along a polyline of (lat, lon)."""
    lens = [dist(line[i], line[i + 1]) for i in range(len(line) - 1)]
    goal, run = sum(lens) * frac, 0.0
    for i, l in enumerate(lens):
        if run + l >= goal and l > 0:
            t = (goal - run) / l
            a, b = line[i], line[i + 1]
            return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
        run += l
    return line[-1]


# ---------------------------------------------------------------------------------------------
# Street index (built by scripts/build_closure_streets.py)

class Streets:
    """For each normalised street name, its pieces between junctions:
    {"nodes": {id: [lat, lon]}, "junctions": [ids where 2+ named streets meet],
     "streets": {key: [[node a, node b, metres, [[lat, lon], …]], …]},
     "crossings": {key: [ids]} where a car-free street (plaza) meets a road}"""

    def __init__(self, data):
        self.coord = {int(k): tuple(v) for k, v in data["nodes"].items()}
        self.junctions = set(data["junctions"])
        self.edges = {}         # name → {node: [(other node, metres, shape)]}
        self.on = {}            # name → set of nodes
        for name, edges in data["streets"].items():
            adj = self.edges.setdefault(name, {})
            for a, b, m, shape in edges:
                shape = [tuple(p) for p in shape]
                adj.setdefault(a, []).append((b, m, shape))
                adj.setdefault(b, []).append((a, m, shape[::-1]))
            self.on[name] = set(adj)
        # Car-free streets (Broadway at Herald Square) as points: closures still end at them.
        self.plaza = {name: [tuple(p) for p in pts] for name, pts in data.get("crossings", {}).items()}

    def _crossing(self, on, other, near=25, far=110):
        """Nodes of `on` where `other` crosses it: shared nodes; else nodes of `on` within
        `near` metres of `other` (a crossing OSM maps a few metres apart); else, up to `far`
        metres, only the closest corner (Broadway's Herald Square plaza stops ~100 m short of
        W 34 St)."""
        shared = self.on[on] & self.on.get(other, set())
        if shared:
            return shared
        pts = list(self.plaza.get(other, []))
        for edges in self.edges.get(other, {}).values():
            for _, _, shape in edges:
                pts += shape
        if not pts:
            return set()
        cell = 0.001                                    # ~100 m grid of the other street's points
        grid = {}
        for p in pts:
            grid.setdefault((int(p[0] // cell), int(p[1] // cell)), []).append(p)
        gap = {}
        for n in self.on[on]:
            q = self.coord[n]
            i, j = int(q[0] // cell), int(q[1] // cell)
            d = min((dist(q, p) for di in (-1, 0, 1) for dj in (-1, 0, 1) for p in grid.get((i + di, j + dj), ())),
                    default=math.inf)
            if d <= far:
                gap[n] = d
        if not gap:
            return set()
        close = {n for n, d in gap.items() if d <= near}
        if close:
            return close
        best = min(gap.values())
        return {n for n, d in gap.items() if d <= best + 15}

    @classmethod
    def load(cls, path):
        with gzip.open(path, "rt") as f:
            return cls(json.load(f))

    def blocks(self, on, frm, to, longest=6_000):
        """The closed stretch of `on` between its crossings with `frm` and `to`, as blocks
        (junction to junction): [[(lat, lon), …]]. [] when a name or crossing isn't found.
        Names are tried as given first, then with/without a leading W/E (variants())."""
        for o in variants(on):
            for f in variants(frm):
                for t in variants(to):
                    found = self._blocks(o, f, t, longest)
                    if found:
                        return found
        return []

    def _blocks(self, on, frm, to, longest):
        if on not in self.edges:
            return []
        starts, ends = self._crossing(on, frm), self._crossing(on, to)
        if not starts or not ends or starts & ends:
            return []
        adj = self.edges[on]
        best = {n: 0.0 for n in starts}
        back = {}
        heap = [(0.0, n) for n in starts]
        heapq.heapify(heap)
        found = None
        while heap:
            d, n = heapq.heappop(heap)
            if d > best.get(n, math.inf):
                continue
            if n in ends:
                found = n
                break
            for m, metres, shape in adj.get(n, []):
                nd = d + metres
                if nd <= longest and nd < best.get(m, math.inf):
                    best[m] = nd
                    back[m] = (n, shape)
                    heapq.heappush(heap, (nd, m))
        if found is None:
            return []
        path = []                       # (shape, node it ends on), start to end
        n = found
        while n in back:
            prev, shape = back[n]
            path.append((shape, n))
            n = prev
        path.reverse()
        # Merge the pieces into blocks that run from one junction to the next.
        blocks, cur = [], []
        for shape, end_node in path:
            cur = cur + (shape if not cur else shape[1:])
            if end_node in self.junctions:
                blocks.append(cur)
                cur = []
        if len(cur) >= 2:
            blocks.append(cur)
        return blocks


# ---------------------------------------------------------------------------------------------
# Closures

def now_nyc():
    return datetime.now(NYC_TZ).replace(tzinfo=None) if NYC_TZ else datetime.now()


def parse_time(s):
    try:
        return datetime.fromisoformat((s or "")[:19])
    except ValueError:
        return None


def closures_from_events(events, streets, cache=None):
    """Socrata event rows → closures with blocks:
    [{"name", "start", "end", "blocks": [[(lat, lon), …]], "points": [(lat, lon)]}].
    `cache` maps (on, from, to) → blocks between refreshes (the index doesn't change)."""
    cache = {} if cache is None else cache
    out = []
    for e in events:
        if e.get("street_closure_type") not in CLOSING:
            continue
        start, end = parse_time(e.get("start_date_time")), parse_time(e.get("end_date_time"))
        if not start or not end or end <= start:
            continue
        blocks = []
        for key in pieces(e.get("event_location")):
            if key not in cache:
                cache[key] = streets.blocks(*key)
            blocks += cache[key]
        if blocks:
            out.append({"name": clean_name(e.get("event_name")), "start": start, "end": end,
                        "blocks": blocks, "points": [along(b, 0.5) for b in blocks]})
    return out


def clean_name(name):
    """Event names are typed by applicants: collapse spaces, cap the length."""
    s = re.sub(r"\s+", " ", name or "Street event").strip()
    return s[:80] or "Street event"


def active(closures, when):
    return [c for c in closures if c["start"] - LEAD <= when <= c["end"]]


def pick(closures, a, b, extra=(), limit=MAX_POINTS):
    """The closed-block points worth sending for a trip from a to b (all (lat, lon)): within a
    corridor around the straight line (2 km, or a third of the trip if longer), not where the
    trip starts or ends, nearest the line first, `extra` (the rider's own reports) always in.
    → (points, closures touched [(closure, [blocks])])."""
    corridor = max(2_000, dist(a, b) / 3)
    cands = []
    for c in closures:
        for block, p in zip(c["blocks"], c["points"]):
            if dist(p, a) < NEAR_END or dist(p, b) < NEAR_END:
                continue
            d = seg_dist(p, a, b)
            if d <= corridor:
                cands.append((d, p, id(c), block))
    cands.sort(key=lambda t: t[0])
    room = max(0, limit - len(extra))
    chosen, seen = [], set()
    for cand in cands:                  # the same block listed by two permits counts once
        spot = (round(cand[1][0], 5), round(cand[1][1], 5))
        if spot not in seen and len(chosen) < room:
            seen.add(spot)
            chosen.append(cand)
    by_closure = {}
    for _, _, cid, block in chosen:
        by_closure.setdefault(cid, []).append(block)
    touched = [(c, by_closure[id(c)]) for c in closures if id(c) in by_closure]
    return list(extra) + [p for _, p, _, _ in chosen], touched


def near(line, points, within=15):
    """The `points` a route line ([(lat, lon)]) passes within `within` metres of. The line's
    segments go in a ~110 m grid first, so a long route against many closed blocks stays cheap."""
    if not points or len(line) < 2:
        return []
    cell, grid = 0.001, {}
    for i in range(len(line) - 1):
        a, b = line[i], line[i + 1]
        for gi in range(int(min(a[0], b[0]) // cell), int(max(a[0], b[0]) // cell) + 1):
            for gj in range(int(min(a[1], b[1]) // cell), int(max(a[1], b[1]) // cell) + 1):
                grid.setdefault((gi, gj), []).append(i)
    out = []
    for p in points:
        gi, gj = int(p[0] // cell), int(p[1] // cell)
        segs = {i for di in (-1, 0, 1) for dj in (-1, 0, 1) for i in grid.get((gi + di, gj + dj), ())}
        if any(seg_dist(p, line[i], line[i + 1]) <= within for i in segs):
            out.append(p)
    return out


def passes(line, points, within=15):
    """Does a route line ([(lat, lon)]) pass within `within` metres of any of `points`?"""
    return bool(near(line, points, within))


def summary(touched):
    """What the app draws and says: [{"name", "until", "lines": [[[lat, lon], …]]}]."""
    return [{"name": c["name"], "until": c["end"].isoformat(timespec="minutes"),
             "lines": [[[round(p[0], 6), round(p[1], 6)] for p in block] for block in blocks]}
            for c, blocks in touched]


# ---------------------------------------------------------------------------------------------
# Refreshing from NYC Open Data

def fetch_events(when, ahead=timedelta(hours=36), timeout=20):
    """Events with a street closure that are on now or start within `ahead` (NYC local time;
    Socrata stores these as floating timestamps)."""
    fmt = "%Y-%m-%dT%H:%M:%S"
    where = (f"street_closure_type in('{CLOSING[0]}','{CLOSING[1]}') "
             f"AND end_date_time >= '{when.strftime(fmt)}' "
             f"AND start_date_time <= '{(when + ahead).strftime(fmt)}'")
    q = urllib.parse.urlencode({"$where": where, "$limit": "5000",
                                "$select": "event_name,start_date_time,end_date_time,event_location,street_closure_type"})
    req = urllib.request.Request(f"{EVENTS_URL}?{q}", headers={"User-Agent": "velomaps-route/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


class Feed:
    """Keeps the closures current: refreshes every `every` seconds in a background thread and
    keeps the last good set when NYC Open Data is unreachable."""

    def __init__(self, index_path, every=900, state_path=None, log=print):
        self.index_path, self.every, self.state_path, self.log = index_path, every, state_path, log
        self.closures, self.lock, self.cache = [], threading.Lock(), {}
        self.streets = None
        self.updated = None

    def start(self):
        threading.Thread(target=self._loop, daemon=True).start()

    def _loop(self):
        while True:
            self.refresh()
            time.sleep(self.every)

    def refresh(self):
        try:
            if self.streets is None:
                self.streets = Streets.load(self.index_path)
            when = now_nyc()
            events = fetch_events(when)
            found = closures_from_events(events, self.streets, self.cache)
            with self.lock:
                self.closures, self.updated = found, when
            missed = [k for k, v in self.cache.items() if not v]
            self.log(f"closures: {len(found)} events with street closures, "
                     f"{sum(len(c['blocks']) for c in found)} blocks; {len(missed)} unmatched stretches", flush=True)
            if self.state_path:
                with open(self.state_path, "w") as f:
                    json.dump({"updated": when.isoformat(timespec="minutes"), "unmatched": [list(k) for k in missed][:200],
                               "closures": [{"name": c["name"], "start": c["start"].isoformat(), "end": c["end"].isoformat(),
                                             "blocks": len(c["blocks"])} for c in found]}, f, indent=1)
        except FileNotFoundError:
            self.log("closures: no street index yet (scripts/build_closure_streets.sh)", flush=True)
        except Exception as e:                       # keep the last good set
            self.log(f"closures: refresh failed: {type(e).__name__}", flush=True)

    def now_active(self):
        with self.lock:
            return active(self.closures, now_nyc())
