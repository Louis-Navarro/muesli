#!/bin/sh
set -eu

source=$1
output=$2
output_dir=$(dirname "$output")
mkdir -p "$output_dir"
work_dir=$(mktemp -d "$output_dir/.muesli-icon.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

iconset="$work_dir/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -s format png -Z "$size" "$source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -s format png -Z "$((size * 2))" "$source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$work_dir/AppIcon.icns"
mv "$work_dir/AppIcon.icns" "$output"
