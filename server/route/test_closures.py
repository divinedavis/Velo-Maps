"""server/route closures + routing proxy: python3 -I -m unittest discover -s server/route"""
import json, os, sys, tempfile, threading, unittest, urllib.request
from datetime import datetime, timedelta
from http.server import ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
os.environ.setdefault("APP_TOKEN", "test-token")
os.environ.setdefault("STATE_DIRECTORY", tempfile.mkdtemp())
import closures as c  # noqa: E402
import velomaps_route as vr  # noqa: E402

# A small Manhattan-like grid: "6 Avenue" runs north through W 30–35 St (one block ≈ 80 m),
# and "Broadway" is a plaza (car-free) that ends 60 m short of W 34 St.
LAT0, LON0, BLOCK = 40.75, -73.98, 0.00072


def grid():
    nodes, streets, junctions = {}, {}, []
    for i in range(6):                                  # W 30 St … W 35 St crossing 6 Av
        nodes[str(100 + i)] = [LAT0 + i * BLOCK, LON0]
        junctions.append(100 + i)
    for i in range(5):
        a, b = 100 + i, 101 + i
        streets.setdefault(c.key("6 AVENUE"), []).append([a, b, 80.0, [nodes[str(a)], nodes[str(b)]]])
    for i in range(6):                                  # each street: west end → 6 Av → east end
        w, e, mid = 200 + i, 300 + i, 100 + i
        nodes[str(w)] = [LAT0 + i * BLOCK, LON0 - 0.003]
        nodes[str(e)] = [LAT0 + i * BLOCK, LON0 + 0.003]
        k = c.key(f"WEST {30 + i} STREET")
        streets.setdefault(k, []).append([w, mid, 250.0, [nodes[str(w)], nodes[str(mid)]]])
        streets[k].append([mid, e, 250.0, [nodes[str(mid)], nodes[str(e)]]])
    plaza = [[LAT0 + 4 * BLOCK + 0.00054, LON0 + 0.0028], [LAT0 + 5 * BLOCK, LON0 + 0.0028]]
    return c.Streets({"nodes": nodes, "junctions": junctions, "streets": streets,
                      "crossings": {c.key("BROADWAY"): plaza}})


def event(location, start="2026-11-26T08:30:00.000", end="2026-11-26T12:00:00.000",
          kind="Full Street Closure", name="Test   Parade"):
    return {"event_name": name, "start_date_time": start, "end_date_time": end,
            "event_location": location, "street_closure_type": kind}


class Names(unittest.TestCase):
    def test_city_and_osm_spellings_meet(self):
        self.assertEqual(c.norm("WEST   34 STREET"), c.norm("West 34th Street"))
        self.assertEqual(c.norm("8 AVENUE"), c.norm("Eighth Avenue"))
        self.assertEqual(c.norm("CPW"), c.norm("Central Park West"))
        self.assertEqual(c.norm("72 STREET 72 STREET"), "72 ST")
        self.assertEqual(c.key("E GUNHILL RD"), c.key("East Gun Hill Road"))
        self.assertEqual(c.norm("St. Mark's Place"), c.norm("SAINT MARKS PLACE"))

    def test_variants_add_and_drop_the_compass_word(self):
        self.assertIn("W81ST", c.variants("81 STREET"))
        self.assertIn("34ST", c.variants("WEST 34 STREET"))
        self.assertEqual(c.variants("BROADWAY"), ["BROADWAY"])

    def test_pieces_from_the_2025_macys_listing(self):
        text = ("CENTRAL PARK WEST between WEST   76 STREET and WEST   81 STREET,  "
                "6 AVENUE between WEST   59 STREET and WEST   34 STREET, 841 58 STREET, "
                "Central Park: Central Park West Sidewalks - 65th St to 72nd St, "
                "6 AVENUE between WEST 59 STREET and WEST 34 STREET")
        self.assertEqual(c.pieces(text), [("CENTRAL PARK W", "W 76 ST", "W 81 ST"),
                                          ("6 AVE", "W 59 ST", "W 34 ST")])


class Blocks(unittest.TestCase):
    def setUp(self):
        self.s = grid()

    def test_avenue_between_two_streets_is_one_block_each(self):
        blocks = self.s.blocks("6 AVENUE", "WEST 31 STREET", "WEST 34 STREET")
        self.assertEqual(len(blocks), 3)
        mids = [c.along(b, 0.5) for b in blocks]
        for i, m in enumerate(mids):           # middle of each block, not at a corner
            self.assertAlmostEqual(m[0], LAT0 + (1.5 + i) * BLOCK, places=6)
        self.assertEqual(self.s.blocks("6 AVENUE", "WEST 34 STREET", "WEST 31 STREET")[0][0],
                         blocks[-1][-1])       # same stretch either way round

    def test_manhattan_street_without_west(self):
        self.assertEqual(len(self.s.blocks("33 STREET", "6 AVENUE", "6 AVENUE")), 0)   # same corner
        self.assertEqual(len(self.s.blocks("6 AVENUE", "32 STREET", "33 STREET")), 1)

    def test_unknown_names_and_far_crossings_give_nothing(self):
        self.assertEqual(self.s.blocks("6 AVENUE", "WEST 31 STREET", "MADE UP STREET"), [])
        self.assertEqual(self.s.blocks("NO SUCH AVENUE", "WEST 31 STREET", "WEST 34 STREET"), [])

    def test_plaza_end_counts_as_a_crossing(self):
        blocks = self.s.blocks("WEST 34 STREET", "6 AVENUE", "BROADWAY")
        self.assertEqual(len(blocks), 1)       # 6 Av → the east end nearest the plaza


class Events(unittest.TestCase):
    def setUp(self):
        self.s = grid()

    def test_only_full_closures_with_matched_streets(self):
        rows = [event("6 AVENUE between WEST 31 STREET and WEST 34 STREET"),
                event("6 AVENUE between WEST 31 STREET and WEST 34 STREET", kind="Curb Lane Only"),
                event("MADE UP between X and Y"),
                event("6 AVENUE between WEST 30 STREET and WEST 31 STREET", end="2026-11-26T08:00:00")]
        found = c.closures_from_events(rows, self.s)
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["name"], "Test Parade")
        self.assertEqual(len(found[0]["points"]), 3)

    def test_active_from_half_an_hour_before(self):
        found = c.closures_from_events([event("6 AVENUE between WEST 31 STREET and WEST 34 STREET")], self.s)
        start = datetime(2026, 11, 26, 8, 30)
        self.assertEqual(len(c.active(found, start - timedelta(minutes=29))), 1)
        self.assertEqual(len(c.active(found, start - timedelta(minutes=31))), 0)
        self.assertEqual(len(c.active(found, datetime(2026, 11, 26, 12, 1))), 0)


class Picking(unittest.TestCase):
    def setUp(self):
        self.found = c.closures_from_events([event("6 AVENUE between WEST 30 STREET and WEST 35 STREET")], grid())

    def test_points_near_the_trip_only(self):
        a, b = (LAT0 + 2 * BLOCK, LON0 - 0.01), (LAT0 + 2 * BLOCK, LON0 + 0.01)   # crosstown
        pts, touched = c.pick(self.found, a, b)
        self.assertEqual(len(pts), 5)
        self.assertEqual(len(touched), 1)
        far_a, far_b = (40.60, -73.95), (40.61, -73.94)                          # Brooklyn
        self.assertEqual(c.pick(self.found, far_a, far_b), ([], []))

    def test_never_the_block_the_trip_starts_on(self):
        a = c.along(self.found[0]["blocks"][0], 0.5)
        pts, _ = c.pick(self.found, a, (LAT0, LON0 + 0.02))
        self.assertNotIn(a, pts)

    def test_rider_reports_first_and_the_limit_of_fifty(self):
        pts80 = [(LAT0 + 0.0003, LON0 - 0.008 + 0.0002 * i) for i in range(80)]
        many = [dict(self.found[0], blocks=[[p, p] for p in pts80], points=pts80)]
        extra = [(LAT0 + 0.0001, LON0 + 0.0001)]
        pts, _ = c.pick(many, (LAT0, LON0 - 0.01), (LAT0, LON0 + 0.01), extra=extra)
        self.assertEqual(len(pts), c.MAX_POINTS)
        self.assertEqual(pts[0], extra[0])

    def test_passes(self):
        line = [(LAT0, LON0 - 0.001), (LAT0, LON0 + 0.001)]
        self.assertTrue(c.passes(line, [(LAT0 + 0.00005, LON0)]))          # ~5 m off
        self.assertFalse(c.passes(line, [(LAT0 + 0.0005, LON0)]))          # ~55 m off
        self.assertFalse(c.passes(line, []))
        long_line = [(LAT0 + i * 0.0001, LON0) for i in range(3000)]           # ~33 km
        self.assertEqual(c.near(long_line, [(LAT0 + 0.15, LON0 + 0.0001), (LAT0 + 0.15, LON0 + 0.01)]),
                         [(LAT0 + 0.15, LON0 + 0.0001)])

    def test_route_through_an_unsent_closed_block_is_dropped_too(self):
        through = [(LAT0, LON0 - 0.001), (LAT0, LON0 + 0.001)]
        clear = [(LAT0 + 0.01, LON0 - 0.001), (LAT0 + 0.01, LON0 + 0.001)]
        out = json.loads(vr.around(routes(through, clear), [(LAT0, LON0)], []))
        self.assertEqual(len(out["routes"]), 1)
        self.assertNotIn("velo_closures", out)
        both = json.loads(vr.around(routes(through, through), [(LAT0, LON0)], []))
        self.assertEqual(len(both["routes"]), 2)          # every route does: keep them all


def routes(*lines):
    return json.dumps({"code": "Ok", "routes": [
        {"duration": 60.0 * (i + 1), "geometry": {"coordinates": [[p[1], p[0]] for p in line]}}
        for i, line in enumerate(lines)]}).encode()


class Proxy(unittest.TestCase):
    """The routing proxy end to end, with the router stubbed out (tests never call it)."""

    def setUp(self):
        self.calls = []
        self.vias = []
        self.hints = []
        self.answers = []
        self.saved = (vr.directions, vr.VALHALLA, vr.FEED.now_active, vr.STATE)
        vr.VALHALLA = "http://router.test"
        vr.STATE = tempfile.mkdtemp()
        found = c.closures_from_events([event("6 AVENUE between WEST 30 STREET and WEST 35 STREET")], grid())
        vr.FEED.now_active = lambda: found

        def fake(a, b, bearing=None, clear=None, points=(), via=None, facing=None):
            self.calls.append(list(points))
            self.vias.append(via)
            self.hints.append((bearing, facing))
            answer = self.answers.pop(0)
            if isinstance(answer, Exception):
                raise answer
            return answer
        vr.directions = fake
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), vr.Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        vr.directions, vr.VALHALLA, vr.FEED.now_active, vr.STATE = self.saved

    def get(self, query):
        req = urllib.request.Request(f"http://127.0.0.1:{self.server.server_port}/route?{query}",
                                     headers={"X-Velo-App": os.environ["APP_TOKEN"]})
        with urllib.request.urlopen(req, timeout=5) as r:
            return json.loads(r.read())

    def test_closures_list_for_the_map_needs_the_app_token_and_spends_nothing(self):
        out = self.get_path("/route/closures")
        self.assertEqual(self.calls, [])
        self.assertEqual([x["name"] for x in out["velo_closures"]], ["Test Parade"])
        self.assertEqual(len(out["velo_closures"][0]["lines"]), 5)
        with self.assertRaises(urllib.error.HTTPError) as e:
            urllib.request.urlopen(f"http://127.0.0.1:{self.server.server_port}/route/closures", timeout=5)
        self.assertEqual(e.exception.code, 403)

    def test_a_stop_on_the_way_goes_to_the_router_and_bad_ones_are_refused(self):
        self.answers = [routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])]
        self.get(self.crosstown + f"&via={LAT0 - 0.01:.6f},{LON0:.6f}")
        self.assertEqual(self.vias, [[(round(LAT0 - 0.01, 6), round(LON0, 6))]])
        six = ";".join(["40.7,-74.0"] * 6)
        for bad in ("junk", "91,0", "40.7,-74.0;junk", "40.7,-74.0;", six):
            with self.assertRaises(urllib.error.HTTPError) as e:
                self.get(self.crosstown + "&via=" + bad)
            self.assertEqual(e.exception.code, 400)
        self.assertEqual(len(self.vias), 1, "a bad stop never reaches the router")

    def test_several_stops_go_to_the_router_in_the_order_given(self):
        self.answers = [routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])]
        self.get(self.crosstown + "&via=40.750000,-73.990000;40.760000,-73.980000")
        self.assertEqual(self.vias, [[(40.75, -73.99), (40.76, -73.98)]])

    def test_router_request_has_legs_in_order_and_no_alternatives_with_a_stop(self):
        one = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), 90, 50, (), via=(40.75, -73.95))
        self.assertEqual([(l["lat"], l["lon"]) for l in one["locations"]], [(40.7, -74.0), (40.75, -73.95), (40.8, -73.9)])
        self.assertNotIn("alternates", one)
        self.assertEqual((one["locations"][0]["heading"], one["locations"][0]["heading_tolerance"]), (90, 45))
        self.assertTrue(all("heading" not in l for l in one["locations"][1:]), "the heading is for the start only")
        two = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), 90, 50, (), via=[(40.75, -73.95), (40.76, -73.94)])
        self.assertEqual(len(two["locations"]), 4)
        plain = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), 90, 50, ())
        self.assertEqual(plain["alternates"], 2)
        self.assertEqual((plain["format"], plain["shape_format"], plain["costing"]), ("osrm", "geojson", "auto"))
        self.assertTrue(plain["costing_options"]["auto"]["exclude_unpaved"])
        closed = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), points=[(40.75, -73.95)])
        self.assertEqual(closed["exclude_locations"], [{"lat": 40.75, "lon": -73.95}])

    def get_path(self, path):
        req = urllib.request.Request(f"http://127.0.0.1:{self.server.server_port}{path}",
                                     headers={"X-Velo-App": os.environ["APP_TOKEN"]})
        with urllib.request.urlopen(req, timeout=5) as r:
            return json.loads(r.read())

    crosstown = f"from={LAT0 + 2 * BLOCK:.6f},{LON0 - 0.01:.6f}&to={LAT0 + 2 * BLOCK:.6f},{LON0 + 0.01:.6f}"

    def test_closures_sent_and_route_through_them_dropped(self):
        through = [(LAT0 + 2.5 * BLOCK, LON0 - 0.01), (LAT0 + 2.5 * BLOCK, LON0 + 0.01)]
        around = [(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)]
        self.answers = [routes(through, around)]
        out = self.get(self.crosstown)
        self.assertEqual(len(self.calls[0]), 5)
        self.assertEqual(len(out["routes"]), 1)
        self.assertEqual(out["routes"][0]["duration"], 120.0)
        self.assertEqual(out["velo_closures"][0]["name"], "Test Parade")
        self.assertEqual(len(out["velo_closures"][0]["lines"]), 5)

    def test_no_route_around_asks_again_without(self):
        self.answers = [json.dumps({"code": "NoRoute", "routes": []}).encode(),
                        routes([(LAT0, LON0), (LAT0, LON0 + 0.01)])]
        out = self.get(self.crosstown)
        self.assertEqual([len(p) for p in self.calls], [5, 0])
        self.assertNotIn("velo_closures", out)

    def test_rider_reports_are_validated_and_capped(self):
        self.answers = [routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])]
        reports = ";".join(["junk", "91,0"] + [f"{LAT0 + 0.001 * i:.6f},{LON0 + 0.005:.6f}" for i in range(8)])
        self.get(self.crosstown + "&avoid=" + reports)
        sent = [p for p in self.calls[0] if abs(p[1] - (LON0 + 0.005)) < 1e-9]
        self.assertEqual(len(sent), 3)         # the first 5 entries only, junk dropped

    def test_closed_block_past_the_50_is_sent_on_a_second_ask(self):
        # 80 closed blocks along the trip line: the nearest 50 go first; the route the router
        # returns runs through one of the other 30, so it is asked once more with it in.
        pts80 = [(LAT0 + 0.0002 * (i % 40), LON0 - 0.004 + 0.0002 * (i // 40)) for i in range(80)]
        vr.FEED.now_active = lambda: [{"name": "Big Parade", "start": datetime(2026, 1, 1), "end": datetime(2026, 1, 2),
                                       "blocks": [[p, p] for p in pts80], "points": pts80}]
        a, b = (LAT0 + 0.004, LON0 - 0.004), (LAT0 + 0.004, LON0 + 0.02)
        first = {"calls": 0}

        def answer():
            sent = set(self.calls[-1])
            missing = next(p for p in pts80 if p not in sent)
            return routes([(missing[0], missing[1] - 0.001), (missing[0], missing[1] + 0.001)])
        def fake(a_, b_, bearing=None, clear=None, points=(), via=None, facing=None):
            self.calls.append(list(points))
            first["calls"] += 1
            return answer() if first["calls"] == 1 else routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])
        vr.directions = fake
        out = self.get(f"from={a[0]:.6f},{a[1]:.6f}&to={b[0]:.6f},{b[1]:.6f}")
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(len(self.calls[1]), 50)
        self.assertTrue(set(self.calls[1]) - set(self.calls[0]))      # the missed block went in
        self.assertEqual(out["velo_closures"][0]["name"], "Big Parade")

    def test_a_parked_cars_facing_is_loose_and_local(self):
        start = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), facing=270)["locations"][0]
        self.assertEqual((start["heading"], start["heading_tolerance"], start["radius"]), (270, 90, 30))
        stop = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), via=(40.75, -73.95), facing=270)["locations"]
        self.assertNotIn("radius", stop[1])
        moving = vr.valhalla_request((40.7, -74.0), (40.8, -73.9), 90, 50, facing=270)["locations"][0]
        self.assertEqual((moving["heading"], moving["heading_tolerance"]), (90, 45))   # a moving car's bearing wins
        self.assertNotIn("radius", moving)

    def test_facing_is_validated_and_a_bearing_wins(self):
        route = lambda: routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])
        self.answers = [route(), route(), route()]
        self.get(self.crosstown + "&facing=270")
        self.get(self.crosstown + "&facing=360")
        self.get(self.crosstown + "&bearing=90&clear=50&facing=270")
        self.assertEqual(self.hints, [(None, 270), (None, None), (90, None)])

    def test_no_road_that_way_drops_the_facing_first(self):
        # A one-way street the other way (or a fix 40 m off): no road matches, so the
        # street's own direction decides, with the closures still avoided.
        self.answers = [json.dumps({"code": "NoSegment", "routes": []}).encode(),
                        routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])]
        self.get(self.crosstown + "&facing=270")
        self.assertEqual(self.hints, [(None, 270), (None, None)])
        self.assertEqual([len(p) for p in self.calls], [5, 5])
        err = urllib.error.HTTPError("u", 400, "x", {}, None)
        self.hints, self.calls = [], []
        self.answers = [err, routes([(LAT0 - 0.01, LON0 - 0.01), (LAT0 - 0.01, LON0 + 0.01)])]
        self.get(self.crosstown + "&facing=270")
        self.assertEqual(self.hints, [(None, 270), (None, None)])

    def test_three_router_tries_at_most(self):
        err = urllib.error.HTTPError("u", 400, "x", {}, None)
        self.answers = [err, err, err, err]
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self.get(self.crosstown + "&bearing=90&clear=50")
        self.assertEqual(ctx.exception.code, 502)
        self.assertEqual(len(self.calls), 3)


    def post_match(self, body, token=None):
        req = urllib.request.Request(f"http://127.0.0.1:{self.server.server_port}/route/match", method="POST",
                                     data=json.dumps(body).encode(),
                                     headers={"X-Velo-App": token or os.environ["APP_TOKEN"], "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=5) as r:
            return json.loads(r.read())

    def test_apples_route_is_matched_and_bad_shapes_are_refused(self):
        sent = []
        saved = vr.match
        vr.match = lambda shape: (sent.append(shape), routes([(LAT0, LON0), (LAT0, LON0 + 0.01)]))[1]
        try:
            out = self.post_match({"shape": [[LAT0, LON0], [LAT0, LON0 + 0.01]]})
            self.assertEqual(out["code"], "Ok")
            self.assertEqual(sent, [[(LAT0, LON0), (LAT0, LON0 + 0.01)]])
            for bad in ({"shape": [[LAT0, LON0]]}, {"shape": [[91, 0], [0, 0]]}, {"shape": "x"}, {},
                        {"shape": [[0, 0]] * (vr.MAX_SHAPE + 1)}, {"shape": [["a", 0], [0, 0]]}):
                with self.assertRaises(urllib.error.HTTPError) as e:
                    self.post_match(bad)
                self.assertEqual(e.exception.code, 400, bad)
            with self.assertRaises(urllib.error.HTTPError) as e:
                self.post_match({"shape": [[LAT0, LON0], [LAT0, LON0 + 0.01]]}, token="nope")
            self.assertEqual(e.exception.code, 403)
            self.assertEqual(len(sent), 1)
        finally:
            vr.match = saved

    def test_a_match_answer_in_osrm_match_shape_becomes_routes(self):
        class Answer:
            def __init__(self, body): self.body = body
            def __enter__(self): return self
            def __exit__(self, *a): return False
            def read(self): return self.body
        seen = []
        saved = vr.urllib.request.urlopen
        vr.urllib.request.urlopen = lambda req, timeout: (seen.append(json.loads(req.data)), Answer(json.dumps(
            {"code": "Ok", "matchings": [{"duration": 5}], "tracepoints": [None]}).encode()))[1]
        try:
            out = json.loads(vr.match([(40.7, -74.0), (40.71, -74.0)]))
        finally:
            vr.urllib.request.urlopen = saved
        self.assertEqual(out, {"code": "Ok", "routes": [{"duration": 5}]})
        self.assertEqual((seen[0]["shape_match"], seen[0]["format"]), ("map_snap", "osrm"))


if __name__ == "__main__":
    unittest.main()
