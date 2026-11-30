#!/bin/bash
# build-kernel.sh — Tier-1: rebuild the NTC 4.4.13 kernel (CHIP-linux,
# branch debian/4.4.13-ntc-mlc) with ZRAM added, cross-compiled for armhf.
#
# Runs INSIDE the build container (kit root mounted at /kit).
# NOTE: buster's cross-binutils (>=2.31) breaks on this 2016 tree
# (assembler ".err encountered" in kernel/fork.o etc.) — use stretch
# (gcc-6 / binutils-2.28, the era the kernel actually shipped in):
#   docker run --rm -v /home/luzm/git/pocketchip:/kit \
#       -e KIT_UID=$(id -u) -e KIT_GID=$(id -g) \
#       debian:stretch bash /kit/kernel/build-kernel.sh
#
# Inputs (already on disk):
#   kernel/chip-linux/     source, from the debian/4.4.13-ntc-mlc tarball
#   kernel/ntc-linux.config NTC's production config (ntc-chip-buildroot,
#                          board/nextthing/chip/linux.config)
# Output → kernel/out/:
#   zImage-4.4.13-ntc-rebuild, sun5i-r8-chip.dtb,
#   modules-4.4.13-ntc-rebuild.tar.gz, config-4.4.13-ntc-rebuild, System.map,
#   rtl8723bs.ko (best-effort)
set -e

ARCH=arm
X=arm-linux-gnueabihf-
K=/kit/kernel
SRC=$K/chip-linux
OUT=$K/out
J=$(nproc)
LOG() { echo; echo "### $*"; echo; }

[ -f "$SRC/Makefile" ] || { echo "missing $SRC (download the source first)" >&2; exit 1; }
[ -f "$K/ntc-linux.config" ] || { echo "missing $K/ntc-linux.config" >&2; exit 1; }
mkdir -p "$OUT"

LOG "container apt: archived stretch (the kit's own configs; gcc-6 era)"
cp /kit/files/etc/apt/sources.list.stretch /etc/apt/sources.list
cp /kit/files/etc/apt/apt.conf.d/99archive /etc/apt/apt.conf.d/99archive
apt-get update
apt-get install -y --no-install-recommends \
    gcc-arm-linux-gnueabihf build-essential bc bison flex \
    libssl-dev u-boot-tools kmod cpio ca-certificates wget git
arm-linux-gnueabihf-gcc --version | head -n1

LOG "config: NTC production config + zram additions"
cd "$SRC"
cp "$K/ntc-linux.config" .config
# --- additions (Tier-1 goal) -------------------------------------------
./scripts/config --enable ZSMALLOC
./scripts/config --enable ZRAM
./scripts/config --enable ZRAM_LZ4_COMPRESS
./scripts/config --enable LZ4_COMPRESS
./scripts/config --enable LZ4_DECOMPRESS
./scripts/config --enable IKCONFIG
./scripts/config --enable IKCONFIG_PROC
# deterministic, distinguishable kernel name; pairs with its own modules dir
./scripts/config --set-str LOCALVERSION "-ntc-rebuild"
./scripts/config --disable LOCALVERSION_AUTO
# ------------------------------------------------------------------------
make ARCH=$ARCH CROSS_COMPILE=$X olddefconfig
grep -E "^CONFIG_(ZRAM|ZSMALLOC|LZ4_|IKCONFIG|LOCALVERSION)" .config

LOG "build: zImage + dtbs + modules (-j$J, gcc-8)"
make -j"$J" ARCH=$ARCH CROSS_COMPILE=$X zImage dtbs modules

LOG "modules_install → $OUT/modroot"
rm -rf "$OUT/modroot"
make ARCH=$ARCH CROSS_COMPILE=$X INSTALL_MOD_PATH="$OUT/modroot" modules_install

LOG "collect artifacts"
KVER=$(make ARCH=$ARCH CROSS_COMPILE=$X -s kernelrelease 2>/dev/null || echo 4.4.13-ntc-rebuild)
echo "kernelrelease: $KVER"
cp arch/arm/boot/zImage                     "$OUT/zImage-$KVER"
cp arch/arm/boot/dts/sun5i-r8-chip.dtb      "$OUT/sun5i-r8-chip.dtb"
cp System.map                               "$OUT/System.map-$KVER"
cp .config                                  "$OUT/config-$KVER"
tar -C "$OUT/modroot" -czf "$OUT/modules-$KVER.tar.gz" .
rm -rf "$OUT/modroot"

LOG "rtl8723bs wifi module (NextThingCo/RTL8723BS) — best effort"
if git clone --depth 1 https://github.com/NextThingCo/RTL8723BS.git "$K/rtl8723bs" 2>/dev/null; then
    cd "$K/rtl8723bs"
    # NTC's buildroot package invokes this driver with KSRC=
    if ! make ARCH=$ARCH CROSS_COMPILE=$X KSRC="$SRC" modules 2>&1 | tail -n 20; then
        echo "WARN: rtl8723bs module build failed (non-fatal — retry with an older gcc,"
        echo "      or build on-device against /lib/modules/$KVER/build)"
    fi
    find . -name '*.ko' -exec cp {} "$OUT/" \; 2>/dev/null || true
    find "$OUT" -maxdepth 1 -name '*.ko' || echo "(no .ko produced)"
else
    echo "WARN: could not clone RTL8723BS (non-fatal)"
fi

LOG "artifacts"
ls -l "$OUT"

LOG "done"
chown -R "${KIT_UID:-1000}:${KIT_GID:-1000}" "$K" 2>/dev/null || true