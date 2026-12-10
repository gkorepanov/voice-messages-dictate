#!/bin/zsh
# Renders design/*.svg into the asset catalog (needs rsvg-convert: brew install librsvg).
set -euo pipefail
cd "${0:A:h}/.."
icons=VoiceInk/Assets.xcassets
for s in 16 32 64 128 256 512 1024; do
  rsvg-convert -w $s -h $s design/app-icon.svg -o $icons/AppIcon.appiconset/$s-mac.png
done
rsvg-convert -w 66 -h 66 design/menubar-icon.svg -o $icons/menuBarIcon.imageset/menuBarIcon.png
