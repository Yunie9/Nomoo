#!/bin/sh
set -eu
if [ "$#" -ne 3 ]; then
    printf '%s\n' 'Usage: build-icon.sh <asset catalog icon set> <temporary .iconset> <output .icns>' >&2
    exit 2
fi
assets=$1
iconset=$2
output=$3
mkdir -p "$iconset" "$(dirname "$output")"
for size in 16 32 128 256 512; do
    cp "$assets/icon_${size}x${size}@1x.png" "$iconset/icon_${size}x${size}.png"
    cp "$assets/icon_${size}x${size}@2x.png" "$iconset/"
done
iconutil --convert icns --output "$output" "$iconset"
