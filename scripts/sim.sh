#!/usr/bin/env bash
# Prints the UDID of this app's own simulator, creating it if needed.
# Uniquely named on purpose: other projects' test runs target "name=iPhone 17 Pro" and
# grab any booted sim with that name (they launched their app on ours mid-run, 11/7).
set -euo pipefail
# VELO_SIM_NAME / VELO_SIM_IOS / VELO_SIM_DEVICE pick another simulator: run_tests.sh uses
# them for the iOS 27 one the AppIntentsTesting tests need (the 27.1 runtime only offers
# "iPhone Duo").
NAME="${VELO_SIM_NAME:-Velo Maps Phone}"
DEVICE="${VELO_SIM_DEVICE:-iPhone 17 Pro}"
# iOS 26.4, not 26.5: since 11/7 ~18:09 the 26.5 simulator runtime crashes every third-party
# app in dyld_sim (DyldSharedCache::getUUID) before main; Apple's own apps still launch.
RUNTIME="${VELO_SIM_IOS:-26.4}"
UDID=$(xcrun simctl list devices -j | /usr/bin/python3 -I -c "
import json,sys
for devs in json.load(sys.stdin)['devices'].values():
    for d in devs:
        if d['name']=='$NAME' and d.get('isAvailable'): print(d['udid']); sys.exit()")
if [ -z "$UDID" ]; then
  RT=$(xcrun simctl list runtimes -j | /usr/bin/python3 -I -c "
import json,sys
rs=[r for r in json.load(sys.stdin)['runtimes'] if r['platform']=='iOS' and r['isAvailable'] and (r['version']=='$RUNTIME' or r['version'].startswith('$RUNTIME.'))]
print(rs[0]['identifier'] if rs else '')")
  [ -n "$RT" ] || { echo "sim.sh: no iOS $RUNTIME simulator runtime is installed" >&2; exit 1; }
  UDID=$(xcrun simctl create "$NAME" "$DEVICE" "$RT")
fi
echo "$UDID"
