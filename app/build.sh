#!/bin/bash
# Build "Rasat.app" into ../build. Needs Xcode's swiftc.
#   ./build.sh             build only
#   ./build.sh --install   build and copy to /Applications
# Rebuilding changes the app's signature; macOS may ask for camera access again.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(cat ../VERSION)"
OUT="../build"
APP="$OUT/Rasat.app"
mkdir -p "$OUT"

swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 \
    -framework AppKit -framework AVFoundation -framework CoreAudio -framework CoreImage -framework CoreMedia -framework WebKit \
    -o "$OUT/Rasat" Sources/*.swift

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$OUT/Rasat" "$APP/Contents/MacOS/Rasat"
sed -e "s|__VERSION__|$VERSION|g" Info.plist > "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# The app carries the plugin, so "Connect to Claude Code" can install it without the repository.
MARKET="$APP/Contents/Resources/marketplace"
mkdir -p "$MARKET"
cp -R ../.claude-plugin "$MARKET/.claude-plugin"
cp -R ../plugin "$MARKET/plugin"
find "$MARKET" \( -name __pycache__ -o -name .DS_Store \) -prune -exec rm -rf {} +

codesign --force --sign - "$APP"
echo "built: $(cd "$OUT" && pwd)/Rasat.app"

if [ "${1:-}" = "--install" ]; then
    rm -rf "/Applications/Rasat.app"
    cp -R "$APP" "/Applications/Rasat.app"
    echo "installed: /Applications/Rasat.app"
fi
