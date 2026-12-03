#!/bin/sh
# Publish a HopperSafe release on GitHub, guarded against broken or corrupted releases.
#   scripts/release.sh 0.3.0 [--notes "text"]
#
# Nothing reaches users until every step passes:
#  1. preflight: on main, clean, in sync, tag unused, signing key present and matching the key built
#     into the app (Sources/HopperSafe/UpdateKey.swift)
#  2. set the version, build build/HopperSafe.app, verify its code signature, run its --self-test
#  3. zip it, sign the zip (Ed25519), unzip a copy and run --self-test on that too
#  4. commit "Release vX" and push
#  5. create the GitHub release as a DRAFT (apps never see drafts) pinned to that commit
#  6. download the draft's assets back and check they are byte-identical and correctly signed
#  7. only then publish it as the latest release
# If a step after 5 fails, the draft stays unpublished; fix it and publish, or delete it.
set -eu
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--notes text]}"
shift
NOTES=""
if [ "${1:-}" = "--notes" ]; then NOTES="${2:-}"; fi
case "$VERSION" in v*) VERSION="${VERSION#v}" ;; esac
TAG="v$VERSION"
KEY="${HOPPERSAFE_SIGNING_KEY:-$HOME/.config/hoppersafe/release-signing.key}"
KEYTOOL="swift scripts/release-key.swift"

step() { printf '\n==> %s\n' "$*"; }

step "Preflight"
[ "$(git branch --show-current)" = "main" ] || { echo "Release from main"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Working tree is not clean"; exit 1; }
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "main is not in sync with origin/main"; exit 1; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || gh release view "$TAG" >/dev/null 2>&1; then
  echo "Release or tag $TAG already exists"; exit 1
fi
[ -f "$KEY" ] || { echo "Signing key not found at $KEY (see docs/RELEASING.md)"; exit 1; }
PUB=$($KEYTOOL public "$KEY")
grep -q "\"$PUB\"" Sources/HopperSafe/UpdateKey.swift || {
  echo "The signing key does not match UpdateKey.swift; apps could not verify this release"; exit 1; }

step "Build $VERSION"
PLIST=Resources/Info.plist
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((BUILD + 1))" "$PLIST"
restore_plist() { git checkout -- "$PLIST"; }
trap restore_plist EXIT          # undo the version bump if anything fails before the commit

scripts/build-app.sh
APP=build/HopperSafe.app
codesign --verify --deep --strict "$APP"
"$APP/Contents/MacOS/HopperSafe" --self-test

step "Package and sign"
ZIP="build/HopperSafe-$VERSION.zip"
SIG="$ZIP.sig"
rm -f "$ZIP" "$SIG"
ditto -c -k --keepParent "$APP" "$ZIP"
$KEYTOOL sign "$KEY" "$ZIP" > "$SIG"
$KEYTOOL verify "$PUB" "$ZIP" "$SIG"
CHECK=$(mktemp -d)
ditto -x -k "$ZIP" "$CHECK"
codesign --verify --deep --strict "$CHECK/HopperSafe.app"
"$CHECK/HopperSafe.app/Contents/MacOS/HopperSafe" --self-test
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CHECK/HopperSafe.app/Contents/Info.plist")" = "$VERSION" ]
rm -rf "$CHECK"

step "Commit and push"
git add "$PLIST"
git commit -q -m "Release $TAG"
trap - EXIT
git push -q origin main
COMMIT=$(git rev-parse HEAD)

step "Create draft release"
if [ -n "$NOTES" ]; then
  gh release create "$TAG" "$ZIP" "$SIG" --draft --target "$COMMIT" --title "HopperSafe $VERSION" --notes "$NOTES"
else
  gh release create "$TAG" "$ZIP" "$SIG" --draft --target "$COMMIT" --title "HopperSafe $VERSION" --generate-notes
fi

step "Verify uploaded assets"
DL=$(mktemp -d)
gh release download "$TAG" --dir "$DL"
cmp "$ZIP" "$DL/$(basename "$ZIP")"
cmp "$SIG" "$DL/$(basename "$SIG")"
$KEYTOOL verify "$PUB" "$DL/$(basename "$ZIP")" "$DL/$(basename "$SIG")"
rm -rf "$DL"

step "Publish"
gh release edit "$TAG" --draft=false --latest
echo "Released $TAG"
