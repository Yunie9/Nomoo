#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p AppIcon.appiconset
sips -z 1024 1024 Nomoo-Obsidian-Glass.png --out Nomoo-Icon.png >/dev/null
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((size * scale))
    target="AppIcon.appiconset/icon_${size}x${size}@${scale}x.png"
    if [ "$px" = 1024 ]; then
      cp Nomoo-Icon.png "$target"
    else
      sips -z "$px" "$px" Nomoo-Obsidian-Glass.png --out "$target" >/dev/null
    fi
  done
done
