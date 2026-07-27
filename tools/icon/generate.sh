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

# tvOS layered app icon (flat: full art on Back, transparent Middle) + top shelf
BA="SFT/Assets.xcassets/App Icon & Top Shelf Image.brandassets"
TV=tools/icon/vpn4tv_tv_icon.svg
rsvg-convert -w 400 -h 240  "$TV" -o "$BA/App Icon.imagestack/Back.imagestacklayer/Content.imageset/tv- App Icon Small - Back - 400 x 240 pt.png"
rsvg-convert -w 800 -h 480  "$TV" -o "$BA/App Icon.imagestack/Back.imagestacklayer/Content.imageset/tv - App Icon Small - Back - 400 x 240 pt@2x.png"
rsvg-convert -w 1280 -h 768 "$TV" -o "$BA/App Icon - App Store.imagestack/Back.imagestacklayer/Content.imageset/tv - App Icon - AppStore - Back -1280 x 768 pt.png"
TRANSPARENT='<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>'
mtp() { rsvg-convert -w "$1" -h "$2" <(echo "$TRANSPARENT") -o "$3"; }
mtp 400 240  "$BA/App Icon.imagestack/Middle.imagestacklayer/Content.imageset/tv- App Icon Small - Front - 400 x 240 pt.png"
mtp 800 480  "$BA/App Icon.imagestack/Middle.imagestacklayer/Content.imageset/tv - App Icon Small - Front - 400 x 240 pt@2x.png"
mtp 1280 768 "$BA/App Icon - App Store.imagestack/Middle.imagestacklayer/Content.imageset/tv - App Icon - AppStore - Front -1280 x 768 pt.png"
rsvg-convert -w 1920 -h 720  tools/icon/vpn4tv_tv_topshelf.svg      -o "$BA/Top Shelf Image.imageset/1920 x 720 pt.png"
rsvg-convert -w 3840 -h 1440 tools/icon/vpn4tv_tv_topshelf.svg      -o "$BA/Top Shelf Image.imageset/1920 x 720 pt@2x.png"
rsvg-convert -w 2320 -h 720  tools/icon/vpn4tv_tv_topshelf_wide.svg -o "$BA/Top Shelf Image Wide.imageset/tv - Top Shelf - Wide - 2320 x 720 pt.png"
rsvg-convert -w 4640 -h 1440 tools/icon/vpn4tv_tv_topshelf_wide.svg -o "$BA/Top Shelf Image Wide.imageset/tv - Top Shelf - Wide - 2320 x 720 pt@2x.png"

echo "VPN4TV icons regenerated."
