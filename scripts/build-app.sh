#!/bin/sh
# Build build/HopperSafe.app (release, ad-hoc signed).
#   scripts/build-app.sh            build
#   scripts/build-app.sh --install  build and copy to /Applications
set -eu
cd "$(dirname "$0")/.."

python3 scripts/update-manifest.py --check   # refuse to ship stale sha256 hashes
swift build -c release
BIN="$(swift build -c release --show-bin-path)/HopperSafe"
APP="build/HopperSafe.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/checks"
cp "$BIN" "$APP/Contents/MacOS/HopperSafe"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp checks/manifest.json checks/blocklist.json checks/*.sh "$APP/Contents/Resources/checks/"
chmod +x "$APP/Contents/Resources/checks/"*.sh

codesign --force --deep --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x HopperSafe 2>/dev/null || true
  rm -rf /Applications/HopperSafe.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/HopperSafe.app"
  open /Applications/HopperSafe.app
fi
