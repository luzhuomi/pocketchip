#!/usr/bin/env bash
# build-mkfs-ubifs.sh — build NTC's little-endian mkfs.ubifs for the host.
#
# Why: the CHIP's 4.4.13-ntc kernel reads a FORKED, little-endian UBIFS
# (UBIFS_NODE_MAGIC 0x06101831 — byte-reversed vs mainline) plus an SLC-mode
# dist3-paired UBI layout. Stock mtd-utils produces big-endian nodes the
# kernel cannot read. NTC's own fork (NextThingCo/ntc-CHIP-mtd-utils) is
# the matching tool — validated end-to-end against the live superblock and
# the stock flash artifact on 2026-11-29.
#
# Builds in docker (debian:bookworm) so the host apt state is untouched.
# Output: image/ntc-mtd/mkfs.ubifs/mkfs.ubifs
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE"

if [ -x ntc-mtd/mkfs.ubifs/mkfs.ubifs ]; then
    echo "mkfs.ubifs already built: $(pwd)/ntc-mtd/mkfs.ubifs/mkfs.ubifs"
    exit 0
fi
command -v docker >/dev/null || { echo "docker required" >&2; exit 1; }

rm -rf ntc-mtd
git clone --depth 1 https://github.com/NextThingCo/ntc-CHIP-mtd-utils.git ntc-mtd

# glibc >= 2.28 moved major()/minor()/makedev to <sys/sysmacros.h>; the old
# code binds those calls to shadowing locals without the include (hit live).
docker run --rm -v "$HERE:/work" -w /work/ntc-mtd debian:bookworm bash -euxc '
  apt-get update -qq >/dev/null
  apt-get install -y -qq --no-install-recommends build-essential zlib1g-dev liblzo2-dev uuid-dev >/dev/null
  for f in $(grep -rl "makedev\|major(" mkfs.ubifs/*.c ubi-utils/*.c lib/*.c 2>/dev/null); do
    grep -q sys/sysmacros.h $f || sed -i "0,/#include/s//#include <sys\/sysmacros.h>\n#include/" $f
  done
  make BINS="mkfs.ubifs/mkfs.ubifs" -j4 2>&1 | tail -3
  ls -la mkfs.ubifs/mkfs.ubifs
'
echo "built: $(pwd)/ntc-mtd/mkfs.ubifs/mkfs.ubifs"
