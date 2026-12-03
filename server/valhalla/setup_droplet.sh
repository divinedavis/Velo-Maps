#!/usr/bin/env bash
# One-time setup of the velo-routing droplet (161.35.140.224, s-2vcpu-4gb nyc3, created 12/3).
# Valhalla (open-source router, OpenStreetMap data) in Docker, reachable only from the
# private network (the velomaps-route proxy on sites-main calls it); public: SSH only.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
# 4 GB swap: the tile build peaks above the 4 GB of RAM.
if [ ! -f /swapfile ]; then fallocate -l 4G /swapfile; chmod 600 /swapfile; mkswap /swapfile; swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab; sysctl -w vm.swappiness=10; echo vm.swappiness=10 > /etc/sysctl.d/99-swap.conf; fi
# A fresh droplet runs its own apt on first boot: wait for it.
while fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock >/dev/null 2>&1; do sleep 5; done
apt-get update -q
apt-get install -y -q docker.io osmium-tool ufw unattended-upgrades
systemctl enable --now docker
# Firewall: SSH from anywhere, Valhalla only from the DigitalOcean private network.
ufw default deny incoming; ufw default allow outgoing
ufw allow 22/tcp
ufw allow from 10.0.0.0/8 to any port 8002 proto tcp
ufw --force enable
mkdir -p /srv/valhalla/custom_files
cd /srv/valhalla/custom_files
for s in new-york new-jersey connecticut; do
  curl -fsSL -o "$s.osm.pbf" "https://download.geofabrik.de/north-america/us/$s-latest.osm.pbf"
done
osmium merge --overwrite -o region.osm.pbf new-york.osm.pbf new-jersey.osm.pbf connecticut.osm.pbf
rm -f new-york.osm.pbf new-jersey.osm.pbf connecticut.osm.pbf
docker rm -f valhalla 2>/dev/null || true
# Listens on the private address only (and localhost for health checks).
PRIV=$(ip -4 addr show eth1 | awk '/inet /{print $2}' | cut -d/ -f1)
docker run -d --name valhalla --restart unless-stopped \
  -p "$PRIV:8002:8002" -p 127.0.0.1:8002:8002 \
  -v /srv/valhalla/custom_files:/custom_files \
  -e serve_tiles=True -e build_admins=True -e build_time_zones=True -e build_elevation=False \
  -e use_tiles_ignore_pbf=True -e force_rebuild=False -e server_threads=2 \
  ghcr.io/valhalla/valhalla-scripted:latest
echo "private address: $PRIV"
