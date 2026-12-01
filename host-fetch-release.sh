#!/usr/bin/env bash
# host-fetch-release.sh — download a released snapshot from GitHub Releases and
# lay it out exactly the way host-flash-image.sh expects.
#
# Usage:   bash host-fetch-release.sh [tag] [dest]
#   tag:  release tag (default: the repo's latest release)
#   dest: destination dir (default: ./chip-flash)
#
# Result:
#   <dest>/flash-dir/{chip-400000-4000-680.ubi.sparse, env-new.bin,
#                     spl-400000-4000-680.bin, sunxi-spl.bin, uboot-400000.bin}
#   <dest>/SHA256SUMS.txt
#
# Only the flashable set is downloaded — rootfs.tar.gz / rootfs.ubifs are build
# intermediates (for inspecting/rebuilding) and are not needed to flash; grab
# them by hand from the release page if you want them.
#
# Then flash (whole-chip erase, see README):
#   sudo bash host-flash-image.sh <dest>/flash-dir
#
# Idempotent: already-present, checksum-verified files are skipped, so an
# interrupted download resumes where it left off.
set -euo pipefail

REPO=luzhuomi/pocketchip
TAG=${1:-}
DEST=${2:-./chip-flash}

fetch() { # fetch <url> <outfile>
    if command -v curl >/dev/null; then curl -fL --retry 5 -C - -o "$2" "$1"
    else wget -c -O "$2" "$1"; fi
}

# --- resolve tag -------------------------------------------------------------
if [ -z "$TAG" ]; then
    TAG=$(fetch "https://api.github.com/repos/$REPO/releases/latest" - \
          | grep -m1 '"tag_name"' | cut -d'"' -f4)
    [ -n "$TAG" ] || { echo "could not resolve latest release" >&2; exit 1; }
fi
BASE="https://github.com/$REPO/releases/download/$TAG"
echo ">> release: $TAG"

# --- checksums first ---------------------------------------------------------
SUMS="$DEST/SHA256SUMS.txt"
mkdir -p "$DEST" "$(dirname "$SUMS")"
fetch "$BASE/SHA256SUMS.txt" "$SUMS"

# --- download the flashable set (skip verified-complete files) ---------------
FLASH_FILES="sunxi-spl.bin spl-400000-4000-680.bin uboot-400000.bin env-new.bin chip-400000-4000-680.ubi.sparse"
mkdir -p "$DEST/flash-dir"
ok() { (cd "$DEST/flash-dir" && echo "$1  $2" | sha256sum -c - >/dev/null 2>&1); }

for f in $FLASH_FILES; do
    want=$(awk -v f="flash-dir/$f" '$2==f {print $1}' "$SUMS")
    [ -n "$want" ] || { echo "no checksum for $f in SHA256SUMS.txt" >&2; exit 1; }
    if [ -f "$DEST/flash-dir/$f" ] && ok "$want" "$f"; then
        echo ">> $f: already complete"
    else
        echo ">> $f: downloading"
        fetch "$BASE/$f" "$DEST/flash-dir/$f"
    fi
done

# --- final verification ------------------------------------------------------
(cd "$DEST/flash-dir" &&
 awk '$2 ~ /^flash-dir\// { name=$2; sub(/^flash-dir\//, "", name); print $1 "  " name }' "$SUMS" \
 | sha256sum -c -)

echo
echo "flash-dir ready: $DEST/flash-dir"
echo "next:  sudo bash $(dirname "$(readlink -f "$0")")/host-flash-image.sh $DEST/flash-dir"
