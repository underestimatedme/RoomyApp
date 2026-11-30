#!/bin/bash
# Package the source PNG into the standard macOS icon sizes.
set -euo pipefail
cd "$(dirname "$0")/.."

source_png="web/app-icon.png"
iconset="build/AppIcon.iconset"
mkdir -p "$iconset" Resources

for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$source_png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  retina_size=$((size * 2))
  sips -z "$retina_size" "$retina_size" "$source_png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$iconset" -o Resources/AppIcon.icns
