#!/bin/bash
# Builds the macOS app icon from square artwork.
#   scripts/make_icon.sh [input.png]     (default: Resources/AppIcon-source.png)
# Outputs: Resources/AppIcon.icns, Resources/AppIcon-1024.png, docs/icon.png
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INPUT="${1:-$ROOT/Resources/AppIcon-source.png}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

MASTER="$WORK/AppIcon-1024.png"
swift "$ROOT/scripts/make_icon.swift" "$INPUT" "$MASTER"

mkdir -p "$ROOT/Resources" "$ROOT/docs"
cp "$MASTER" "$ROOT/Resources/AppIcon-1024.png"
sips -z 512 512 "$MASTER" --out "$ROOT/docs/icon.png" >/dev/null

ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
make_icon() {
    local size="$1" name="$2"
    sips -z "$size" "$size" "$MASTER" --out "$ICONSET/$name" >/dev/null
}
make_icon 16   icon_16x16.png
make_icon 32   icon_16x16@2x.png
make_icon 32   icon_32x32.png
make_icon 64   icon_32x32@2x.png
make_icon 128  icon_128x128.png
make_icon 256  icon_128x128@2x.png
make_icon 256  icon_256x256.png
make_icon 512  icon_256x256@2x.png
make_icon 512  icon_512x512.png
make_icon 1024 icon_512x512@2x.png

iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
echo "Built $ROOT/Resources/AppIcon.icns"
