#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu

source_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$source_dir/../.." && pwd)
output_dir="$repo_dir/build/mac-panel"
mkdir -p "$output_dir"
module_cache=$(mktemp -d "$source_dir/.module-cache.XXXXXXXX")
trap 'rm -rf "$module_cache"' EXIT
swiftc -O -module-cache-path "$module_cache" "$source_dir/main.swift" -o "$output_dir/mac-panel"

# The same binary as an application bundle, so that macOS gives it a name, a Dock icon
# and an identity that accessibility tools can address: open build/mac-panel/Carryseed.app
app="$output_dir/Carryseed.app/Contents"
mkdir -p "$app/MacOS"
cp "$output_dir/mac-panel" "$app/MacOS/mac-panel"
cp "$source_dir/Info.plist" "$app/Info.plist"
# The icon, from icon.svg.
iconset="$module_cache/Carryseed.iconset"
mkdir -p "$iconset" "$app/Resources"
swift -module-cache-path "$module_cache" "$source_dir/render-icon.swift" "$source_dir/icon.svg" "$iconset"
iconutil -c icns -o "$app/Resources/Carryseed.icns" "$iconset"
codesign -f -s - "$output_dir/Carryseed.app" 2>/dev/null
