#!/bin/sh
# Builds a universal (Apple silicon + Intel) T3 Point.app and zips it for a GitHub release.
# Does not install anything. Output: dist/T3-Point.zip. Run: ./release.sh
#
# Signed ad hoc: the app is not notarized, so macOS asks once before the first open
# (System Settings → Privacy & Security → Open Anyway).
set -e
cd "$(dirname "$0")"
OUT=dist
APP="$OUT/T3 Point.app"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos14.0" \
    -framework AppKit -framework Carbon -framework ApplicationServices -framework ServiceManagement -framework SwiftUI -framework Combine \
    Sources/*.swift -o "$OUT/T3Point-$ARCH"
done
lipo -create "$OUT/T3Point-arm64" "$OUT/T3Point-x86_64" -output "$APP/Contents/MacOS/T3Point"
rm "$OUT"/T3Point-*
codesign --force --sign - --identifier dev.shiv.t3point "$APP"
ditto -c -k --keepParent "$APP" "$OUT/T3-Point.zip"
echo "Built $OUT/T3-Point.zip"
