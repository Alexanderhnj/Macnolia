#!/bin/zsh
# Builds Macnolia (Release) and packs it as a small disk image you can share or attach to a
# GitHub release: dist/Macnolia-<version>.dmg. Installs nothing.
#
# The app inside is signed the way Config/ says. Without a Developer ID and notarization, macOS
# asks people to allow it in System Settings > Privacy & Security the first time they open it.
set -euo pipefail

ROOT=${0:A:h:h}
BUILD=${MACNOLIA_BUILD_DIR:-$HOME/Library/Developer/Macnolia/Release}

cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate -q
echo "Building Release into $BUILD"
xcodebuild -project Macnolia.xcodeproj -scheme Macnolia -configuration Release \
  -derivedDataPath "$BUILD" build -quiet
APP=$BUILD/Build/Products/Release/Macnolia.app
codesign --verify --deep --strict "$APP"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Macnolia.app"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
OUT=dist/Macnolia-$VERSION.dmg
# ULMO packs tightest and opens on every macOS the app runs on.
hdiutil create -quiet -ov -volname Macnolia -srcfolder "$STAGE" -format ULMO "$OUT"
echo "Made $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
