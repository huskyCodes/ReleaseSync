#!/bin/zsh
# Builds ReleaseSync and puts it in /Applications, replacing the copy that is there. That is the only copy left on this Mac:
# the build folder (hidden from Spotlight by its name) is removed afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET="/Applications/ReleaseSync.app"
BUILD="$PWD/build.noindex"
trap 'rm -rf "$BUILD"' EXIT

if pgrep -fq "^$TARGET/Contents/MacOS/"; then echo "ReleaseSync is open. Quit it first, then run this again." >&2; exit 1; fi

xcodegen generate >/dev/null
xcodebuild -project ReleaseSync.xcodeproj -scheme ReleaseSync -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$BUILD" COMPILER_INDEX_STORE_ENABLE=NO build 2>&1 | grep -E "[0-9]: error:|BUILD (SUCCEEDED|FAILED)" || true
APP="$BUILD/Build/Products/Release/ReleaseSync.app"
codesign --verify --deep --strict "$APP"

# copied next to the old one first, so a failed copy never leaves you without the app
rm -rf "$TARGET.new"
ditto "$APP" "$TARGET.new"
rm -rf "$TARGET"
mv "$TARGET.new" "$TARGET"
echo "Installed ReleaseSync $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$TARGET/Contents/Info.plist") in /Applications"
