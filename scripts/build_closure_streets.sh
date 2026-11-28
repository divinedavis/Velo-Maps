#!/usr/bin/env bash
# Build the NYC street index the routing server uses to place city street closures
# (server/route/closures.py), from the Geofabrik New York extract (OSM, ODbL).
#
#   ./scripts/build_closure_streets.sh      # → build.nosync/closure-streets.json.gz
#   ./scripts/deploy_route.sh               # uploads it with the routing service
#
# Re-run monthly with the speed-limit tiles (streets rarely change). Reuses the extract
# build_speed_limit_tiles.sh downloads.
set -euo pipefail
cd "$(dirname "$0")/.."
W=build.nosync/osm; mkdir -p "$W"
BBOX="-74.26,40.49,-73.70,40.92"      # NYC five boroughs
if [ ! -f "$W/new-york-latest.osm.pbf" ] || [ -n "$(find "$W/new-york-latest.osm.pbf" -mtime +25)" ]; then
  echo "== downloading Geofabrik New York extract =="
  curl -fL --progress-bar -o "$W/new-york-latest.osm.pbf" https://download.geofabrik.de/north-america/us/new-york-latest.osm.pbf
fi
osmium extract -b "$BBOX" --overwrite -o "$W/nyc.osm.pbf" "$W/new-york-latest.osm.pbf"
osmium tags-filter --overwrite -o "$W/nyc-roads.osm.pbf" "$W/nyc.osm.pbf" \
  w/highway=motorway,trunk,primary,secondary,tertiary,unclassified,residential,living_street,motorway_link,trunk_link,primary_link,secondary_link,tertiary_link,pedestrian
osmium add-locations-to-ways --overwrite -f opl -o "$W/nyc-roads.opl" "$W/nyc-roads.osm.pbf"
python3 -I scripts/build_closure_streets.py "$W/nyc-roads.opl" build.nosync/closure-streets.json.gz
