#!/bin/sh
# Builds T3 Point.app and installs it in ~/Applications. Run: ./build.sh
#
# Signing: uses the "T3 Point Local Signing" certificate in the login keychain when it is there, so macOS keeps
# the Accessibility and Screen Recording permissions across rebuilds. Without it, it signs ad hoc, and every
# rebuild needs those permissions switched off and on again. README → "Signing" says how to make the certificate.
set -e
cd "$(dirname "$0")"
APP="build/T3 Point.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework Carbon -framework ApplicationServices -framework ServiceManagement -framework SwiftUI -framework Combine \
  Sources/*.swift -o "$APP/Contents/MacOS/T3Point"

IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk -F'"' '/T3 Point Local Signing/ {split($0, a, " "); print a[2]; exit}')
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --identifier dev.shiv.t3point "$APP"
else
  echo "No T3 Point signing certificate: signing ad hoc (permissions reset on every rebuild)."
  codesign --force --sign - --identifier dev.shiv.t3point "$APP"
fi

# Swap in the new app in one step, then restart it (launchd restarts it when it runs as a login item).
DEST="$HOME/Applications/T3 Point.app"
mkdir -p "$HOME/Applications"
rm -rf "$DEST.new"
cp -R "$APP" "$DEST.new"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"
touch "$DEST"
if launchctl print "gui/$(id -u)/dev.shiv.t3point" >/dev/null 2>&1; then
  launchctl kickstart -k "gui/$(id -u)/dev.shiv.t3point"
else
  pkill -x T3Point 2>/dev/null || true
fi
echo "Installed $DEST"
