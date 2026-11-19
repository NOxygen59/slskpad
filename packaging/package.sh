#!/usr/bin/env bash
# Builds Slskpad for iOS 15+ (iPad and iPhone) and packages it.
#
#   packaging/package.sh               -> dist/Slskpad-<version>-ios15.tipa (TrollStore)
#   packaging/package.sh --simulator   -> dist/simulator/Slskpad.app
#
# Needs Xcode. No Xcode project: the protocol (Sources/SoulseekKit), the music library
# (Sources/LibraryKit) and the app (App/) are compiled together by swiftc as one module.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
VERSION=1.0.0
SIMULATOR=0
[ "${1:-}" = "--simulator" ] && SIMULATOR=1
if [ "$SIMULATOR" = 1 ]; then
  SDK=iphonesimulator; TARGET=arm64-apple-ios15.0-simulator; PLATFORM=iPhoneSimulator
else
  SDK=iphoneos; TARGET=arm64-apple-ios15.0; PLATFORM=iPhoneOS
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Payload/Slskpad.app"
mkdir -p "$APP"
xcrun -sdk "$SDK" swiftc -target "$TARGET" -swift-version 5 -O -whole-module-optimization -parse-as-library \
  -module-name Slskpad Sources/SoulseekKit/*.swift Sources/LibraryKit/*.swift App/*.swift -lz -o "$APP/Slskpad"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@PLATFORM@/$PLATFORM/g" packaging/Info.plist.in >"$APP/Info.plist"
plutil -lint "$APP/Info.plist" >/dev/null
plutil -convert binary1 "$APP/Info.plist"
printf 'APPL????' >"$APP/PkgInfo"

ICON=packaging/icon-1024.png
for spec in "AppIcon60x60@2x:120" "AppIcon60x60@3x:180" "AppIcon76x76@2x~ipad:152" "AppIcon83.5x83.5@2x~ipad:167" "AppIcon76x76~ipad:76"; do
  sips -z "${spec##*:}" "${spec##*:}" "$ICON" --out "$APP/${spec%%:*}.png" >/dev/null
done
strip -x "$APP/Slskpad" 2>/dev/null || true

if [ "$SIMULATOR" = 1 ]; then
  # Simulators of iOS 27 and later stop apps linked against their SDK without the UIScene life
  # cycle declared in a scene delegate; SwiftUI apps have it, so nothing to rewrite here.
  codesign --force --sign - --timestamp=none "$APP"
  rm -rf dist/simulator && mkdir -p dist/simulator && cp -R "$APP" dist/simulator/
  echo "$ROOT/dist/simulator/Slskpad.app"
  exit 0
fi
codesign --force --sign - --timestamp=none --entitlements packaging/entitlements.plist "$APP"
mkdir -p dist
OUT="$ROOT/dist/Slskpad-$VERSION-ios15.tipa"
rm -f "$OUT"
(cd "$STAGE" && zip -qry "$OUT" Payload)
echo "$OUT"
