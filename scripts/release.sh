#!/bin/sh
# Publish a HopperSafe release on GitHub.
#   scripts/release.sh 0.2.0 [--notes "text"]
#
# 1. sets CFBundleShortVersionString to 0.2.0 and bumps CFBundleVersion
# 2. builds build/HopperSafe.app and zips it to build/HopperSafe-0.2.0.zip
# 3. commits "Release v0.2.0", pushes main, and creates GitHub release v0.2.0 (tag on main)
#    with the zip attached. "Check for Updates…" in the app reads the latest release.
set -eu
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--notes text]}"
shift
NOTES=""
if [ "${1:-}" = "--notes" ]; then NOTES="${2:-}"; fi

case "$VERSION" in v*) VERSION="${VERSION#v}" ;; esac
TAG="v$VERSION"

[ "$(git branch --show-current)" = "main" ] || { echo "Release from main"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Working tree is not clean"; exit 1; }
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "main is not in sync with origin/main"; exit 1; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then echo "Tag $TAG already exists"; exit 1; fi

PLIST=Resources/Info.plist
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((BUILD + 1))" "$PLIST"

scripts/build-app.sh
ZIP="build/HopperSafe-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent build/HopperSafe.app "$ZIP"

git add "$PLIST"
git commit -q -m "Release $TAG"
git push -q origin main

if [ -n "$NOTES" ]; then
  gh release create "$TAG" "$ZIP" --target main --title "HopperSafe $VERSION" --notes "$NOTES"
else
  gh release create "$TAG" "$ZIP" --target main --title "HopperSafe $VERSION" --generate-notes
fi
echo "Released $TAG"
