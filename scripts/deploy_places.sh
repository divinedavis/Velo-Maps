#!/usr/bin/env bash
# Deploy the place-details service (server/places) and its OpenStreetMap index
# (build.nosync/places.sqlite from scripts/build_places_index.sh) to the droplet. The app token
# comes from the Mac keychain (velomaps-tts-app-token) into /etc/velomaps-places.env
# (root:velomaps 0640) via a temp file deleted right after — never git.
set -euo pipefail
cd "$(dirname "$0")/.."
HOST=root@104.236.120.144
python3 -I -m unittest discover -s server/places >/dev/null 2>&1 || { echo "server tests failed: python3 -I -m unittest discover -s server/places"; exit 1; }
[ -f build.nosync/places.sqlite ] || { echo "no build.nosync/places.sqlite — run scripts/build_places_index.sh"; exit 1; }
ssh $HOST "id velomaps >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin velomaps; mkdir -p /opt/velomaps-places"
scp -q server/places/velomaps_places.py server/places/opening_hours.py $HOST:/opt/velomaps-places/
scp -q build.nosync/places.sqlite $HOST:/opt/velomaps-places/places.sqlite.new
scp -q server/places/velomaps-places.service $HOST:/etc/systemd/system/velomaps-places.service
ENV=$(mktemp); chmod 600 "$ENV"
trap 'rm -f "$ENV"' EXIT
{ echo "APP_TOKEN=$(security find-generic-password -s velomaps-tts-app-token -w)"; echo "PLACES_DB=/opt/velomaps-places/places.sqlite"; } > "$ENV"
scp -q "$ENV" $HOST:/etc/velomaps-places.env
ssh $HOST "mv /opt/velomaps-places/places.sqlite.new /opt/velomaps-places/places.sqlite && chown root:velomaps /etc/velomaps-places.env && chmod 640 /etc/velomaps-places.env && chown -R root:root /opt/velomaps-places && chmod 755 /opt/velomaps-places && chmod 644 /opt/velomaps-places/* && systemctl daemon-reload && systemctl enable --now velomaps-places && systemctl restart velomaps-places"
scp -q server/nginx-velomaps.conf $HOST:/etc/nginx/sites-available/velomaps
ssh $HOST "nginx -t 2>&1 | grep -v 'protocol options redefined' && systemctl reload nginx"
sleep 2
curl -s -w " (health HTTP %{http_code})\n" https://velomaps.104.236.120.144.sslip.io/places/health
