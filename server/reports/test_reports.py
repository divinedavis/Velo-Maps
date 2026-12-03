import json, os, sys, tempfile, threading, unittest, urllib.request, urllib.error
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import velomaps_reports as vr  # noqa: E402

A = "11111111-1111-1111-1111-111111111111"
B = "22222222-2222-2222-2222-222222222222"
C = "33333333-3333-3333-3333-333333333333"


class Clock:
    def __init__(self): self.t = 1_000_000.0
    def __call__(self): return self.t


class StoreTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.clock = Clock()
        self.s = vr.Store(os.path.join(self.dir.name, "r.db"), "salt", clock=self.clock)

    def tearDown(self):
        self.s.db.close()
        self.dir.cleanup()

    def test_report_is_seen_by_everyone_in_the_box(self):
        code, out = self.s.add("police", 40.78, -73.98, A)
        self.assertEqual(code, 201)
        seen = self.s.within(40.7, -74.1, 40.9, -73.9)
        self.assertEqual([r["id"] for r in seen], [out["id"]])
        self.assertEqual(self.s.within(41.0, -74.1, 41.2, -73.9), [])

    def test_same_spot_from_another_rider_confirms(self):
        _, first = self.s.add("pothole", 40.78, -73.98, A)
        code, second = self.s.add("pothole", 40.78005, -73.98, B)     # ~6 m away
        self.assertEqual((code, second["id"], second["merged"]), (200, first["id"], True))
        self.assertEqual(self.s.within(40.7, -74.1, 40.9, -73.9)[0]["confirmations"], 2)
        # Your own second tap doesn't count as another rider.
        self.s.add("pothole", 40.78, -73.98, A)
        self.assertEqual(self.s.within(40.7, -74.1, 40.9, -73.9)[0]["confirmations"], 2)
        # Another kind at the same spot is its own report.
        self.assertEqual(self.s.add("police", 40.78, -73.98, B)[0], 201)

    def test_reports_fade_and_confirmations_restart_the_clock(self):
        self.s.add("police", 40.78, -73.98, A)
        self.clock.t += 1.5 * 3600
        self.s.add("police", 40.7801, -73.98, B)                       # confirmed
        self.clock.t += 1.5 * 3600                                     # 3 h after the first
        self.assertEqual(len(self.s.within(40.7, -74.1, 40.9, -73.9)), 1)
        self.clock.t += 0.6 * 3600
        self.assertEqual(self.s.within(40.7, -74.1, 40.9, -73.9), [])
        self.s.add("pothole", 40.78, -73.98, A)
        self.clock.t += 29 * 86400
        self.assertEqual(len(self.s.within(40.7, -74.1, 40.9, -73.9)), 1)
        self.clock.t += 2 * 86400
        self.assertEqual(self.s.within(40.7, -74.1, 40.9, -73.9), [])

    def test_two_riders_or_the_reporter_take_it_down(self):
        _, r = self.s.add("accident", 40.78, -73.98, A)
        self.assertFalse(self.s.gone(r["id"], B))
        self.assertFalse(self.s.gone(r["id"], B))                      # same rider twice = one vote
        self.assertTrue(self.s.gone(r["id"], C))
        self.assertEqual(self.s.within(40.7, -74.1, 40.9, -73.9), [])
        _, r = self.s.add("accident", 40.78, -73.98, A)
        self.assertTrue(self.s.gone(r["id"], A))
        self.assertEqual(self.s.within(40.7, -74.1, 40.9, -73.9), [])

    def test_rate_limits_per_device(self):
        for i in range(vr.PER_DEVICE_HOUR):
            self.assertIn(self.s.add("pothole", 40.0 + i * 0.01, -73.98, A)[0], (200, 201))
        self.assertEqual(self.s.add("pothole", 41.5, -73.98, A)[0], 429)
        self.assertEqual(self.s.add("pothole", 41.5, -73.98, B)[0], 201)   # others unaffected
        self.clock.t += 3601
        self.assertEqual(self.s.add("pothole", 41.6, -73.98, A)[0], 201)

    def test_device_ids_are_stored_hashed(self):
        self.s.add("pothole", 40.78, -73.98, A)
        stored = self.s.db.execute("SELECT reporter FROM reports").fetchone()[0]
        self.assertNotIn(A.replace("-", "")[:8], stored)
        self.assertNotIn(A, json.dumps(self.s.within(40.7, -74.1, 40.9, -73.9)))


class ParseTests(unittest.TestCase):
    def test_bbox(self):
        self.assertEqual(vr.parse_bbox("40.7,-74.1,40.9,-73.9"), (40.7, -74.1, 40.9, -73.9))
        self.assertIsNone(vr.parse_bbox("40.9,-74.1,40.7,-73.9"))     # south above north
        self.assertIsNone(vr.parse_bbox("40,-75,42,-73"))             # too big
        self.assertIsNone(vr.parse_bbox("x"))

    def test_report(self):
        ok = json.dumps({"kind": "police", "lat": 40.7, "lon": -73.9, "device": A}).encode()
        self.assertEqual(vr.parse_report(ok), ("police", 40.7, -73.9, A))
        for bad in [{"kind": "party", "lat": 40.7, "lon": -73.9, "device": A},
                    {"kind": "police", "lat": 140, "lon": -73.9, "device": A},
                    {"kind": "police", "lat": 40.7, "lon": -73.9, "device": "me; drop table"},
                    {"kind": "police", "lat": 40.7, "device": A}]:
            self.assertIsNone(vr.parse_report(json.dumps(bad).encode()), bad)


class HTTPTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        store = vr.Store(os.path.join(self.dir.name, "r.db"), "salt")
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), vr.make_handler(store, "tok"))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def tearDown(self):
        self.server.shutdown(); self.server.server_close(); self.dir.cleanup()

    def call(self, method, path, body=None, token="tok"):
        req = urllib.request.Request(self.base + path, method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"X-Velo-App": token, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.loads(r.read() or b"null")
        except urllib.error.HTTPError as e:
            return e.code, None

    def test_round_trip(self):
        code, out = self.call("POST", "/reports", {"kind": "closure", "lat": 40.78, "lon": -73.98, "device": A})
        self.assertEqual(code, 201)
        code, got = self.call("GET", "/reports?bbox=40.7,-74.1,40.9,-73.9")
        self.assertEqual((code, got["reports"][0]["kind"]), (200, "closure"))
        self.assertEqual(self.call("POST", f"/reports/{out['id']}/gone", {"device": A})[0], 204)
        self.assertEqual(self.call("GET", "/reports?bbox=40.7,-74.1,40.9,-73.9")[1]["reports"], [])

    def test_needs_the_app_token(self):
        self.assertEqual(self.call("GET", "/reports?bbox=40.7,-74.1,40.9,-73.9", token="nope")[0], 403)
        self.assertEqual(self.call("POST", "/reports", {"kind": "police"}, token="nope")[0], 403)
        self.assertEqual(self.call("GET", "/reports/health", token="nope")[0], 200)


if __name__ == "__main__":
    unittest.main()
