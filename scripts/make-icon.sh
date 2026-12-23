#!/bin/bash
# Creates Resources/AppIcon.icns from Resources/AppIcon.svg. Only needed after a change of the drawing.
set -euo pipefail
cd "$(dirname "$0")/../Resources"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
set=$work/AppIcon.iconset
mkdir "$set"
sips -s format png AppIcon.svg --out "$work/full.png" >/dev/null
# No smaller ones: macOS does not recognize the outline in them and puts the icon on a gray tile. It scales these down instead.
for size in 128 256 512; do
    sips -z $size $size "$work/full.png" --out "$set/icon_${size}x$size.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$work/full.png" --out "$set/icon_${size}x$size@2x.png" >/dev/null
done
iconutil --convert icns --output AppIcon.icns "$set"
