#!/bin/bash
# VPN4TV icon generator — rebuilds every app-icon asset from the source SVGs in
# this folder (white VPN4TV wordmark on the brand purple gradient, matching the
# vpn4tv-native Android launcher). Requires rsvg-convert (brew install librsvg),
# iconutil and python3. Run from the repo root: tools/icon/generate.sh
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
  set -- $pair; sz=$1; shift; r "$sz" "$A/$*.png" "$SVG"
done

# iPhone/iPad: an Icon Composer icon (SFI/AppIcon.icon), Xcode renders every
# size, appearance and older-iOS image from it. Its one layer is the wordmark
# of $SVG without the background; the background is the gradient in icon.json:
# $SVG's stops, and $DARK's for the dark appearance (keep them in step by hand).
# Tinted and clear come from the layer itself. Preview:
#   "$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool" SFI/AppIcon.icon \
#     --export-image --output-file /tmp/i.png --platform iOS --rendition Dark --width 512 --height 512 --scale 1
sed -e 's#<defs>.*</defs>##' -e 's#<rect [^>]*/>##' "$SVG" > SFI/AppIcon.icon/Assets/VPN4TV.svg

# Widget extension single-size (light/dark/tinted)
for SET in WidgetExtension/Assets.xcassets/AppIcon.appiconset; do
  r 1024 "$SET/1024.png" "$SVG"
  r 1024 "$SET/1024-dark.png" "$DARK"
  r 1024 "$SET/1024-tinted.png" "$TINT"
done

# The Control Center control's symbol: the menu bar's wordmark as a custom SF Symbol
python3 tools/icon/control_symbol.py

# tvOS layered app icon: the gradient on Back, the wordmark on Front (the
# focus parallax moves them apart; no Middle layer) + top shelf
BA="SFT/Assets.xcassets/App Icon & Top Shelf Image.brandassets"
TV=tools/icon/vpn4tv_tv_icon.svg
TVL=$(mktemp -d)
sed -e 's#<g transform=.*</g>##' "$TV" > "$TVL/back.svg"
sed -e 's#<defs>.*</defs>##' -e 's#<rect [^>]*/>##' "$TV" > "$TVL/front.svg"
SMALL="$BA/App Icon.imagestack"
STORE="$BA/App Icon - App Store.imagestack"
rsvg-convert -w 400 -h 240  "$TVL/back.svg"  -o "$SMALL/Back.imagestacklayer/Content.imageset/tv- App Icon Small - Back - 400 x 240 pt.png"
rsvg-convert -w 800 -h 480  "$TVL/back.svg"  -o "$SMALL/Back.imagestacklayer/Content.imageset/tv - App Icon Small - Back - 400 x 240 pt@2x.png"
rsvg-convert -w 400 -h 240  "$TVL/front.svg" -o "$SMALL/Front.imagestacklayer/Content.imageset/tv - App Icon Small - Front - 400 x 240 pt.png"
rsvg-convert -w 800 -h 480  "$TVL/front.svg" -o "$SMALL/Front.imagestacklayer/Content.imageset/tv - App Icon Small - Front - 400 x 240 pt@2x.png"
rsvg-convert -w 1280 -h 768 "$TVL/back.svg"  -o "$STORE/Back.imagestacklayer/Content.imageset/tv - App Icon - AppStore - Back -1280 x 768 pt.png"
rsvg-convert -w 1280 -h 768 "$TVL/front.svg" -o "$STORE/Front.imagestacklayer/Content.imageset/tv - App Icon - AppStore - Front -1280 x 768 pt.png"
rsvg-convert -w 1920 -h 720  tools/icon/vpn4tv_tv_topshelf.svg      -o "$BA/Top Shelf Image.imageset/1920 x 720 pt.png"
rsvg-convert -w 3840 -h 1440 tools/icon/vpn4tv_tv_topshelf.svg      -o "$BA/Top Shelf Image.imageset/1920 x 720 pt@2x.png"
rsvg-convert -w 2320 -h 720  tools/icon/vpn4tv_tv_topshelf_wide.svg -o "$BA/Top Shelf Image Wide.imageset/tv - Top Shelf - Wide - 2320 x 720 pt.png"
rsvg-convert -w 4640 -h 1440 tools/icon/vpn4tv_tv_topshelf_wide.svg -o "$BA/Top Shelf Image Wide.imageset/tv - Top Shelf - Wide - 2320 x 720 pt@2x.png"

echo "VPN4TV icons regenerated."
