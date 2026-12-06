import json, os, sqlite3, sys, tempfile, threading, unittest, urllib.error, urllib.request
from datetime import datetime
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import opening_hours as oh  # noqa: E402
import velomaps_places as vp  # noqa: E402

# 2026-12-07 is a Monday.
def at(day, hh, mm=0):
    return datetime(2026, 12, 7 + day, hh, mm)


class Hours(unittest.TestCase):
    def test_weekday_rules_and_days_off(self):
        h = "Mo-Fr 09:00-18:00; Sa 10:00-16:00; Su off"
        self.assertEqual(oh.status(h, at(0, 12)), {"open": True, "until": "6 PM"})
        self.assertEqual(oh.status(h, at(0, 8, 30)), {"open": False, "opens": "9 AM"})
        self.assertEqual(oh.status(h, at(0, 19)), {"open": False, "opens": "9 AM", "day": "tomorrow"})
        self.assertEqual(oh.status(h, at(5, 17)), {"open": False, "opens": "9 AM", "day": "Mon"})
        self.assertEqual(oh.status(h, at(6, 12)), {"open": False, "opens": "9 AM", "day": "tomorrow"})

    def test_split_hours_lists_and_minutes(self):
        h = "Mo,We,Fr 10:00-14:00,15:30-19:00"
        self.assertEqual(oh.status(h, at(0, 14, 30)), {"open": False, "opens": "3:30 PM"})
        self.assertEqual(oh.status(h, at(2, 16)), {"open": True, "until": "7 PM"})
        self.assertEqual(oh.status(h, at(1, 12)), {"open": False, "opens": "10 AM", "day": "tomorrow"})

    def test_past_midnight_and_later_rules_win(self):
        bar = "Tu-Su 17:00-02:00"
        self.assertEqual(oh.status(bar, at(2, 1)), {"open": True, "until": "2 AM"})   # Tue night into Wed
        self.assertEqual(oh.status(bar, at(0, 1)), {"open": True, "until": "2 AM"})   # Sun night into Mon
        self.assertEqual(oh.status(bar, at(0, 3))["open"], False)
        h = "Mo-Su 09:00-21:00; Su 10:00-18:00"
        self.assertEqual(oh.status(h, at(6, 19)), {"open": False, "opens": "9 AM", "day": "tomorrow"})
        self.assertEqual(oh.status(h, at(5, 19)), {"open": True, "until": "9 PM"})

    def test_a_comma_between_day_rules(self):
        h = "Mo-Sa 11:00-19:00, Su 12:00-18:00"
        self.assertEqual(oh.status(h, at(6, 13)), {"open": True, "until": "6 PM"})
        self.assertEqual(oh.status(h, at(0, 18)), {"open": True, "until": "7 PM"})
        self.assertEqual(oh.status("Mo,We,Fr 10:00-14:00,15:00-19:00", at(2, 16)), {"open": True, "until": "7 PM"})

    def test_all_day_and_no_days(self):
        self.assertEqual(oh.status("24/7", at(3, 3)), {"open": True, "until": None, "allDay": True})
        self.assertEqual(oh.status("10:00-22:00", at(6, 21, 59)), {"open": True, "until": "10 PM"})

    def test_anything_unclear_is_unknown(self):
        for h in ["Mo-Fr 09:00-17:00; PH off", "Jan-Mar Mo-Fr 09:00-17:00", "Mo-Fr 09:00+",
                  'Mo-Fr 09:00-17:00 "by appointment"', "sunrise-sunset", "Mo-Fr", "garbage", "",
                  "Mo-Fr 25:00-26:00"]:
            self.assertIsNone(oh.status(h, at(0, 12)), h)


class Lookup(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        path = os.path.join(self.dir.name, "p.sqlite")
        db = sqlite3.connect(path)
        db.execute("CREATE TABLE places (key TEXT, kind TEXT, hours TEXT, lat REAL, lon REAL)")
        db.executemany("INSERT INTO places VALUES (?, ?, ?, ?, ?)", [
            (vp.norm("Buck Mason"), "clothes", "Mo-Sa 11:00-20:00; Su 11:00-19:00", 40.7406, -73.9907),
            (vp.norm("Buck Mason"), "clothes", "Mo-Su 11:00-19:00", 40.7338, -74.0040),
            (vp.norm("The Smith"), "restaurant", None, 40.7720, -73.9820),
            (vp.norm("Starbucks"), "cafe", "garbage", 40.7500, -73.9900),
        ])
        db.commit(); db.close()
        self.index = vp.Index(path)

    def tearDown(self):
        self.index.db.close(); self.dir.cleanup()

    def test_same_name_nearby_with_kind_and_hours(self):
        out = self.index.details("Buck Mason", 40.7407, -73.9905, at(0, 12))
        self.assertEqual(out, {"kind": "clothes", "open": True, "until": "8 PM"})
        # The other store, 1.2 km away, is a different row.
        self.assertEqual(self.index.details("Buck Mason", 40.7339, -74.0041, at(0, 12))["until"], "7 PM")

    def test_names_are_compared_loosely_but_must_be_near(self):
        self.assertEqual(self.index.details("Smith", 40.7721, -73.9821, at(0, 12)), {"kind": "restaurant"})
        self.assertEqual(self.index.details("the smith!", 40.7721, -73.9821, at(0, 12)), {"kind": "restaurant"})
        self.assertEqual(self.index.details("Buck Mason", 40.7600, -73.9700, at(0, 12)), {})
        self.assertEqual(self.index.details("Zara", 40.7406, -73.9907, at(0, 12)), {})
        self.assertEqual(self.index.details("Starbucks", 40.7500, -73.9900, at(0, 12)), {"kind": "cafe"})

    def test_request_validation(self):
        ok = json.dumps({"places": [{"name": "A", "lat": 40, "lon": -73}]}).encode()
        self.assertEqual(vp.parse_request(ok), [("A", 40.0, -73.0)])
        for bad in [{}, {"places": []}, {"places": [{"name": "A", "lat": 91, "lon": 0}]},
                    {"places": [{"name": "A"}]}, {"places": [{"name": "A", "lat": 1, "lon": 1}] * 13}]:
            self.assertIsNone(vp.parse_request(json.dumps(bad).encode()), bad)

    def test_http_round_trip_needs_the_token(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), vp.make_handler(self.index, "tok", clock=lambda: at(0, 12)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            url = f"http://127.0.0.1:{server.server_address[1]}/places/lookup"
            body = json.dumps({"places": [{"name": "Buck Mason", "lat": 40.7407, "lon": -73.9905},
                                          {"name": "Nowhere", "lat": 40.0, "lon": -73.0}]}).encode()
            req = urllib.request.Request(url, data=body, method="POST", headers={"X-Velo-App": "tok"})
            with urllib.request.urlopen(req, timeout=5) as r:
                got = json.loads(r.read())
            self.assertEqual(got, {"places": [{"kind": "clothes", "open": True, "until": "8 PM"}, {}]})
            req = urllib.request.Request(url, data=body, method="POST", headers={"X-Velo-App": "nope"})
            with self.assertRaises(urllib.error.HTTPError) as e:
                urllib.request.urlopen(req, timeout=5)
            self.assertEqual(e.exception.code, 403)
        finally:
            server.shutdown(); server.server_close()


if __name__ == "__main__":
    unittest.main()
