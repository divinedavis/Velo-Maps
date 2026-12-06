#!/usr/bin/env python3
"""osmium geojsonseq (named places) → places.sqlite for server/places.

Each named place becomes a row: its name key (letters and digits, case ignored, "the"
dropped — server/places/velomaps_places.norm), its kind (the shop/amenity/… value, e.g.
"clothes", "restaurant"), its opening_hours text, and a point (polygons: the middle of their
outline). A brand that differs from the name gets a second row, so "Starbucks Reserve" is
also found as "Starbucks".

    python3 -I scripts/places_index.py out.sqlite a.geojsonseq [b.geojsonseq …]
"""
import json, os, sqlite3, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "places"))
from velomaps_places import norm  # noqa: E402

KEYS = ["shop", "amenity", "healthcare", "leisure", "tourism", "craft", "office"]
SKIP = {"parking_space", "bench", "waste_basket", "bicycle_parking", "vending_machine", "recycling",
        "toilets", "drinking_water", "parking_entrance", "post_box", "telephone", "atm", "shelter",
        "grave_yard", "fountain", "clock", "charging_station", "loading_dock"}


def point(geom):
    t, c = geom.get("type"), geom.get("coordinates")
    if t == "Point":
        return c[1], c[0]
    if t == "Polygon" and c and c[0]:
        ring = c[0]
    elif t == "MultiPolygon" and c and c[0] and c[0][0]:
        ring = c[0][0]
    else:
        return None
    return sum(p[1] for p in ring) / len(ring), sum(p[0] for p in ring) / len(ring)


def main(out, inputs):
    if os.path.exists(out):
        os.remove(out)
    db = sqlite3.connect(out)
    db.execute("CREATE TABLE places (key TEXT NOT NULL, kind TEXT, hours TEXT, lat REAL NOT NULL, lon REAL NOT NULL)")
    n = 0
    for path in inputs:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.lstrip("\x1e").strip()
                if not line:
                    continue
                feat = json.loads(line)
                tags = feat.get("properties") or {}
                name = tags.get("name")
                if not name:
                    continue
                kind = next((tags[k] for k in KEYS if tags.get(k) and tags[k] not in ("yes", "no")), None)
                if kind in SKIP:
                    continue
                p = point(feat.get("geometry") or {})
                if not p:
                    continue
                hours = tags.get("opening_hours")
                keys = {norm(name)}
                if tags.get("brand"):
                    keys.add(norm(tags["brand"]))
                for k in keys:
                    if len(k) >= 2:
                        db.execute("INSERT INTO places VALUES (?, ?, ?, ?, ?)", (k, kind, hours, round(p[0], 6), round(p[1], 6)))
                        n += 1
    db.execute("CREATE INDEX places_lat ON places(lat, lon)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"{n} places → {out}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2:])
