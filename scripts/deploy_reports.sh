#!/usr/bin/env bash
# Deploy the shared road reports service (server/reports) to the droplet. The app token comes
# from the Mac keychain (velomaps-tts-app-token) into /etc/velomaps-reports.env (root:velomaps
# 0640) via a temp file deleted right after — never git. Reports live in
# /var/lib/velomaps-reports/reports.db (expired rows are deleted, not kept).
set -euo pipefail
cd "$(dirname "$0")/.."
HOST=root@104.236.120.144
python3 -I -m unittest discover -s server/reports >/dev/null 2>&1 || { echo "server tests failed: python3 -I -m unittest discover -s server/reports"; exit 1; }
ssh $HOST "id velomaps >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin velomaps; mkdir -p /opt/velomaps-reports"
scp -q server/reports/velomaps_reports.py $HOST:/opt/velomaps-reports/
scp -q server/reports/velomaps-reports.service $HOST:/etc/systemd/system/velomaps-reports.service
ENV=$(mktemp); chmod 600 "$ENV"
trap 'rm -f "$ENV"' EXIT
echo "APP_TOKEN=$(security find-generic-password -s velomaps-tts-app-token -w)" > "$ENV"
scp -q "$ENV" $HOST:/etc/velomaps-reports.env
ssh $HOST "chown root:velomaps /etc/velomaps-reports.env && chmod 640 /etc/velomaps-reports.env && chown -R root:root /opt/velomaps-reports && chmod 755 /opt/velomaps-reports && chmod 644 /opt/velomaps-reports/*.py && systemctl daemon-reload && systemctl enable --now velomaps-reports && systemctl restart velomaps-reports"
scp -q server/nginx-velomaps.conf $HOST:/etc/nginx/sites-available/velomaps
ssh $HOST "nginx -t 2>&1 | grep -v 'protocol options redefined' && systemctl reload nginx"
sleep 2
curl -s -w " (health HTTP %{http_code})\n" https://velomaps.104.236.120.144.sslip.io/reports/health
curl -s -o /dev/null -w "no token: HTTP %{http_code}\n" "https://velomaps.104.236.120.144.sslip.io/reports?bbox=40.7,-74.1,40.9,-73.9"
