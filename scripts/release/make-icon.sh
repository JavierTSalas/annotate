#!/usr/bin/env bash
# Makes AppIcon.icns from the brand files.
#
#   scripts/release/make-icon.sh OUT.icns
#
# Source, in order:
#   1. Brand/icon/AppIcon.appiconset (hand-tuned small sizes)
#   2. Brand/icon/annotate-icon.svg, rendered by Quick Look and scaled by sips
# Exits 1 when neither exists.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

OUT="${1:?usage: make-icon.sh OUT.icns}"
SET_DIR="$ROOT/Brand/icon/AppIcon.appiconset"
SVG="$ROOT/Brand/icon/annotate-icon.svg"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"

# name:pixels for every slot of a macOS iconset.
SLOTS=(
    icon_16x16.png:16 icon_16x16@2x.png:32
    icon_32x32.png:32 icon_32x32@2x.png:64
    icon_128x128.png:128 icon_128x128@2x.png:256
    icon_256x256.png:256 icon_256x256@2x.png:512
    icon_512x512.png:512 icon_512x512@2x.png:1024
)

# Finds a PNG of exactly N px in the appiconset. Prints its path.
find_png() {
    local px="$1" f w
    for f in "$SET_DIR"/*.png; do
        w="$(sips -g pixelWidth "$f" 2>/dev/null | awk '/pixelWidth/ {print $2}')"
        if [[ "$w" == "$px" ]]; then echo "$f"; return 0; fi
    done
    return 1
}

MASTER=""
if [[ -d "$SET_DIR" ]]; then
    log "Icon from $SET_DIR"
    MASTER="$(find_png 1024 || true)"
elif [[ -f "$SVG" ]]; then
    log "Icon from $SVG"
    qlmanage -t -s 1024 -o "$WORK" "$SVG" >/dev/null 2>&1 || true
    MASTER="$WORK/$(basename "$SVG").png"
    [[ -f "$MASTER" ]] || die "Quick Look could not render $SVG"
else
    echo "make-icon: no Brand/icon source" >&2
    exit 1
fi

for slot in "${SLOTS[@]}"; do
    name="${slot%%:*}"; px="${slot##*:}"
    src=""
    [[ -d "$SET_DIR" ]] && src="$(find_png "$px" || true)"
    if [[ -n "$src" ]]; then
        cp "$src" "$ICONSET/$name"
    else
        [[ -n "$MASTER" ]] || die "no $px px icon and no 1024 px master"
        sips -z "$px" "$px" "$MASTER" --out "$ICONSET/$name" >/dev/null
    fi
done

iconutil -c icns "$ICONSET" -o "$OUT"
log "Icon: $OUT"
