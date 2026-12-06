#!/usr/bin/env bash
# Build the place index behind search-row icons and open/closed (owner, 12/6): every named
# shop, restaurant, bar, pharmacy, gym… in NY, NJ and CT with its kind and opening hours, from
# OpenStreetMap (Geofabrik extracts, ODbL). Apple's MapKit gives apps neither hours nor a
# "clothing" category.
#
#   ./scripts/build_places_index.sh      # → build.nosync/places.sqlite
#   ./scripts/deploy_places.sh           # upload it with the service
#
# Re-run monthly with the speed-limit tiles (hours change more often than roads do).
set -euo pipefail
cd "$(dirname "$0")/.."
W=build.nosync/osm; mkdir -p "$W"
for s in new-york new-jersey connecticut; do
  f="$W/$s-latest.osm.pbf"
  if [ ! -f "$f" ] || [ -n "$(find "$f" -mtime +25)" ]; then
    echo "== downloading Geofabrik $s extract =="
    curl -fL --progress-bar -o "$f" "https://download.geofabrik.de/north-america/us/$s-latest.osm.pbf"
  fi
done
echo "== named places =="
for s in new-york new-jersey connecticut; do
  osmium tags-filter --overwrite -o "$W/$s-places.osm.pbf" "$W/$s-latest.osm.pbf" \
    nwr/shop nwr/amenity nwr/leisure nwr/tourism nwr/craft nwr/office nwr/healthcare
  osmium export --overwrite -f geojsonseq -o "$W/$s-places.geojsonseq" "$W/$s-places.osm.pbf" \
    --geometry-types=point,polygon
done
python3 -I scripts/places_index.py build.nosync/places.sqlite \
  "$W/new-york-places.geojsonseq" "$W/new-jersey-places.geojsonseq" "$W/connecticut-places.geojsonseq"
