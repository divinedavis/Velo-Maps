#!/usr/bin/env python3
"""Street index for NYC closures (server/route/closures.py), from OpenStreetMap.

    python3 -I scripts/build_closure_streets.py build.nosync/osm/nyc-roads.opl build.nosync/closure-streets.json.gz

Input: drivable named roads with node locations, as OPL (scripts/build_closure_streets.sh makes
it with osmium). Output, gzipped JSON:
  nodes      {id: [lat, lon]} for every node where a piece starts or ends
  junctions  [ids] where two or more differently named streets meet (block corners)
  streets    {key: [[node a, node b, metres, [[lat, lon], …]], …]}
             one entry per piece of road between split nodes, under every name the road goes
             by (name, alt_name, official_name, …) so the city's spelling finds it; keys are
             closures.key() (normalised, no spaces).
  crossings  {key: [[lat, lon], …]} the points of car-free streets (pedestrian plazas).
"""
import gzip, json, math, os, re, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "route"))
from closures import dist, key  # noqa: E402

NAME_TAGS = ("name", "alt_name", "official_name", "short_name", "old_name", "name_1", "name_2", "loc_name")
ESC = re.compile(r"%([0-9a-fA-F]+)%")


def unescape(s):
    return ESC.sub(lambda m: chr(int(m.group(1), 16)), s)


def parse_way(line):
    """OPL way line → (tags, [(node id, lat, lon)])."""
    tags, nodes = {}, []
    for field in line.rstrip("\n").split(" "):
        if field.startswith("T") and len(field) > 1:
            for kv in field[1:].split(","):
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    tags[unescape(k)] = unescape(v)
        elif field.startswith("N") and len(field) > 1:
            for ref in field[1:].split(","):
                m = re.match(r"n(\d+)x(-?[\d.]+)y(-?[\d.]+)", ref)
                if m:
                    nodes.append((int(m.group(1)), round(float(m.group(3)), 6), round(float(m.group(2)), 6)))
    return tags, nodes


def simplify(pts, tol=2.0):
    """Douglas–Peucker in metres; keeps both ends."""
    if len(pts) <= 2:
        return pts
    from closures import seg_dist
    far, idx = 0.0, 0
    for i in range(1, len(pts) - 1):
        d = seg_dist(pts[i], pts[0], pts[-1])
        if d > far:
            far, idx = d, i
    if far <= tol:
        return [pts[0], pts[-1]]
    return simplify(pts[:idx + 1], tol)[:-1] + simplify(pts[idx:], tol)


def main(src, out):
    ways, plazas = [], []
    for line in open(src, encoding="utf-8"):
        if not line.startswith("w"):
            continue
        tags, nodes = parse_way(line)
        names = []
        for t in NAME_TAGS:
            for v in tags.get(t, "").split(";"):
                k = key(v)
                if k and k not in names:
                    names.append(k)
        if not names or len(nodes) < 2:
            continue
        if tags.get("highway") == "pedestrian":
            plazas.append((names, nodes))
        else:
            ways.append((names, nodes))

    uses, primary = {}, {}
    for wi, (names, nodes) in enumerate(ways):
        for n, _, _ in nodes:
            uses[n] = uses.get(n, 0) + 1
            primary.setdefault(n, set()).add(names[0])
    junctions = {n for n, p in primary.items() if len(p) >= 2}

    coords, streets, pieces = {}, {}, 0
    for names, nodes in ways:
        split = [i for i, (n, _, _) in enumerate(nodes) if i in (0, len(nodes) - 1) or uses[n] >= 2]
        for i, j in zip(split, split[1:]):
            seg = [(lat, lon) for _, lat, lon in nodes[i:j + 1]]
            metres = sum(dist(seg[k], seg[k + 1]) for k in range(len(seg) - 1))
            if metres <= 0:
                continue
            a, b = nodes[i][0], nodes[j][0]
            coords[a], coords[b] = seg[0], seg[-1]
            shape = [[p[0], p[1]] for p in simplify(seg)]
            for k in names:
                streets.setdefault(k, []).append([a, b, round(metres, 1), shape])
            pieces += 1

    # Car-free streets (pedestrian plazas) aren't routes, but the city still names them as the
    # ends of a closure ("W 34 ST between BROADWAY and 7 AV" at Herald Square).
    crossings = {}
    for names, nodes in plazas:
        for n, lat, lon in nodes:
            for k in names:
                crossings.setdefault(k, set()).add((lat, lon))
            if n in coords:
                junctions.add(n)
    data = {"nodes": {str(k): list(v) for k, v in coords.items()},
            "junctions": sorted(junctions & coords.keys()), "streets": streets,
            "crossings": {k: [list(p) for p in sorted(v)] for k, v in crossings.items()}}
    with gzip.open(out, "wt", compresslevel=9) as f:
        json.dump(data, f, separators=(",", ":"))
    print(f"{len(ways)} named roads, {pieces} pieces, {len(streets)} street names, "
          f"{len(data['junctions'])} junctions → {out} ({os.path.getsize(out) // 1024} KB)")


if __name__ == "__main__":
    main(*sys.argv[1:3])
