#!/bin/sh
# Builds T3 Point.app and installs it in ~/Applications. Run: ./build.sh
set -e
cd "$(dirname "$0")"
APP="build/T3 Point.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework Carbon -framework ApplicationServices -framework ServiceManagement \
  Sources/*.swift -o "$APP/Contents/MacOS/T3Point"
codesign --force --sign - --identifier dev.shiv.t3point "$APP"
DEST="$HOME/Applications/T3 Point.app"
pkill -x T3Point 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "Installed $DEST"
