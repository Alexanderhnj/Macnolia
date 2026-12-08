#!/bin/zsh
# Builds Macnolia (Release) and installs it as /Applications/Macnolia.app, so Spotlight,
# Launchpad and the Dock find it. Run it again after changes to update the installed copy.
#
#   Tools/install.sh            build, install, index
#   Tools/install.sh --open     ...and open the installed app
#
# Privacy grants (Full Disk Access) are tied to the app's designated requirement: bundle id plus
# signing certificate. The script replaces the app in place and checks that the requirement is
# unchanged, so grants carry over; it says so plainly if they would not.
# Tools/clean.sh removes the build leftovers our own tooling made.
#
# Build products stay outside the project folder.
set -euo pipefail

ROOT=${0:A:h:h}
BUILD=${MACNOLIA_BUILD_DIR:-$HOME/Library/Developer/Macnolia/Release}
DEST_DIR=/Applications
[[ -w $DEST_DIR ]] || DEST_DIR=$HOME/Applications
DEST=$DEST_DIR/Macnolia.app

cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate -q
echo "Building Release into $BUILD"
xcodebuild -project Macnolia.xcodeproj -scheme Macnolia -configuration Release \
  -derivedDataPath "$BUILD" build -quiet
BUILT=$BUILD/Build/Products/Release/Macnolia.app
codesign --verify --deep --strict "$BUILT"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUILT/Contents/Info.plist")

# Replace only our own app; never anything else that happens to be called Macnolia.app.
if [[ -e $DEST ]]; then
  existing=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)
  if [[ $existing != $BUNDLE_ID ]]; then
    echo "Stopping: $DEST belongs to '${existing:-unknown}', not $BUNDLE_ID" >&2
    exit 1
  fi
fi

old_req=""
[[ -e $DEST ]] && old_req=$(codesign -d -r- "$DEST" 2>/dev/null | sed -n 's/^designated => //p')
new_req=$(codesign -d -r- "$BUILT" 2>/dev/null | sed -n 's/^designated => //p')

# Quit the installed copy if it is running (it is asked to quit, never forced).
if pgrep -f "$DEST/Contents/MacOS/Macnolia" >/dev/null; then
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" || true
  for _ in {1..20}; do pgrep -f "$DEST/Contents/MacOS/Macnolia" >/dev/null || break; sleep 0.5; done
fi

mkdir -p "$DEST_DIR"
STAGE=$(mktemp -d "$DEST_DIR/.Macnolia-install.XXXXXX")
ditto "$BUILT" "$STAGE/Macnolia.app"
codesign --verify --deep --strict "$STAGE/Macnolia.app"
[[ -e $DEST ]] && rm -rf "$DEST"
mv "$STAGE/Macnolia.app" "$DEST"
rmdir "$STAGE"

if [[ -n $old_req && $old_req != $new_req ]]; then
  echo "Note: the signature changed, so macOS will ask for Full Disk Access again." >&2
  echo "  before: $old_req" >&2
  echo "  now:    $new_req" >&2
elif [[ -n $old_req ]]; then
  echo "Signature unchanged: Full Disk Access and other grants carry over."
fi
# Build logs are not needed after a successful install.
rm -rf "$BUILD/Logs"

# Register with Launch Services and Spotlight right away.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
mdimport "$DEST" 2>/dev/null || true

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist" 2>/dev/null || echo "?")
echo "Installed Macnolia $version at $DEST"
[[ ${1:-} == --open ]] && open "$DEST"
exit 0
