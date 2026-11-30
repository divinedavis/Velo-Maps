#!/usr/bin/env bash
# Sourced by every script that builds, tests or archives Velo Maps: picks Xcode 27.1 or newer.
# The app compiles against the iOS 27 SDK (Apple's maps App Intents schemas, the Dynamic
# Island width check, AppIntentsTesting), so an older Xcode can't build it — and the Mac's
# default Xcode (xcode-select) is still 26.x. Nothing here changes xcode-select.
#
#   VELO_XCODE=/Applications/Xcode-27.2.app ./scripts/ship.sh notes.txt   # pick one by hand
#
# Exits the calling script with a clear message when no suitable Xcode is installed.

velo_xcode_version() {   # prints "27.1" for an Xcode.app, or nothing
  "$1/Contents/Developer/usr/bin/xcodebuild" -version 2>/dev/null | awk '/^Xcode /{print $2; exit}'
}

velo_xcode_ok() {        # Xcode 27.1 or newer
  local v; v=$(velo_xcode_version "$1")
  [ -n "$v" ] && awk -v v="$v" 'BEGIN { split(v, p, "."); exit !((p[1] > 27) || (p[1] == 27 && p[2] + 0 >= 1)) }'
}

if [ -z "${VELO_XCODE_READY:-}" ]; then
  _velo_xcode=""
  if [ -n "${VELO_XCODE:-}" ]; then
    velo_xcode_ok "$VELO_XCODE" || {
      echo "ERROR: VELO_XCODE=$VELO_XCODE is not Xcode 27.1 or newer (found: $(velo_xcode_version "$VELO_XCODE" || true))." >&2
      exit 1
    }
    _velo_xcode="$VELO_XCODE"
  fi
  # VELO_XCODE_SEARCH: where to look (tests of this script point it elsewhere).
  for _x in ${VELO_XCODE_SEARCH:-/Applications/Xcode-27.1*.app /Applications/Xcode-27*.app /Applications/Xcode.app /Applications/Xcode-beta.app}; do
    [ -z "$_velo_xcode" ] || break
    [ -d "$_x" ] && velo_xcode_ok "$_x" && _velo_xcode="$_x"
  done
  if [ -z "$_velo_xcode" ]; then
    echo "ERROR: Xcode 27.1 (or newer) is not installed. Velo Maps uses the iOS 27 SDK and will not build" >&2
    echo "       with Xcode $(xcodebuild -version 2>/dev/null | awk '/^Xcode /{print $2; exit}'). Install Xcode 27.1 in /Applications," >&2
    echo "       or point VELO_XCODE at it: VELO_XCODE=/path/to/Xcode.app $0 ..." >&2
    exit 1
  fi
  export DEVELOPER_DIR="$_velo_xcode/Contents/Developer"
  export VELO_XCODE_READY=1
  echo "xcode: $(velo_xcode_version "$_velo_xcode") ($_velo_xcode)" >&2
  unset _x _velo_xcode
fi
