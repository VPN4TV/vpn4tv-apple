#!/bin/bash
# VPN4TV icon generator — rebuilds every app-icon asset from the source SVGs in
# this folder (white VPN4TV wordmark on the brand purple gradient, matching the
# vpn4tv-native Android launcher). Requires rsvg-convert (brew install librsvg)
# and iconutil. Run from the repo root: tools/icon/generate.sh
set -e
cd "$(dirname "$0")/../.."
SVG=tools/icon/vpn4tv_icon.svg
DARK=tools/icon/vpn4tv_icon_dark.svg
TINT=tools/icon/vpn4tv_icon_tinted.svg
r() { rsvg-convert -w "$1" -h "$1" "$3" -o "$2"; }

# macOS .icns (the actual mac app icon source) + iconset
IS=$(mktemp -d)/VPN4TV.iconset; mkdir -p "$IS"
for pair in "16 16x16" "32 16x16@2x" "32 32x32" "64 32x32@2x" "128 128x128" "256 128x128@2x" "256 256x256" "512 256x256@2x" "512 512x512" "1024 512x512@2x"; do
  set -- $pair; r "$1" "$IS/icon_$2.png" "$SVG"
done
iconutil -c icns "$IS" -o MacLibrary/Icons/AppIcon.icns

# macOS appiconset
A=MacLibrary/Assets.xcassets/AppIcon.appiconset
for pair in "16 apple-16 1x" "32 apple-16 2x" "32 apple-32 1x" "64 apple-32 2x 1" "128 apple-128 1x" "256 apple-128 2x" "256 apple-256 1x" "512 apple-256 2x" "512 apple-512 1x" "1024 apple-512 2x"; do
  sz=$1; shift; r "$sz" "$A/$*.png" "$SVG"
done

# iOS + Widget single-size (light/dark/tinted)
for SET in SFI/Assets.xcassets/AppIcon.appiconset WidgetExtension/Assets.xcassets/AppIcon.appiconset; do
  r 1024 "$SET/1024.png" "$SVG"
  r 1024 "$SET/1024-dark.png" "$DARK"
  r 1024 "$SET/1024-tinted.png" "$TINT"
done

echo "VPN4TV icons regenerated."
