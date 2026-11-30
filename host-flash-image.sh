#!/usr/bin/env bash
# host-flash-image.sh — flash a captured state image to a CHIP over FEL+fastboot.
#
# Restores: stock SPL (x2), stock U-Boot, the CURRENT environment (incl. the
# video-mode=lcd fix from runbook §7b), and the UBI rootfs sparse image built
# by the capture pipeline (mkfs.ubifs + ubinize-dist3.py).
#
# Usage:  sudo bash host-flash-image.sh <image-dir>
#   <image-dir> must contain:
#     sunxi-spl.bin                    (stock; from Flash-CHIP .dl)
#     spl-400000-4000-680.bin         (stock SPL for this NAND geometry)
#     uboot-400000.bin                (stock U-Boot)
#     env-new.bin                     (the environment to restore, 4 MiB)
#     chip-400000-4000-680.ubi.sparse (the captured rootfs, wrapped)
#
# The CHIP must be in FEL mode (FEL pin jumpered to GND before plugging USB).
# Safe for any CHIP with the 4 MiB erase / 16 KiB page / 0x680 oob NAND
# (the 8 GB Hynix MLC); the .dl artifacts already carry the -500 variant
# for the other NAND type if needed.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then echo "run as root: sudo $0 <image-dir>" >&2; exit 1; fi
DIR=${1:?usage: sudo $0 <image-dir>}
cd "$DIR"
for f in sunxi-spl.bin spl-400000-4000-680.bin uboot-400000.bin chip-400000-4000-680.ubi.sparse; do
  [ -f "$f" ] || { echo "missing artifact: $f" >&2; exit 1; }
done
command -v sunxi-fel >/dev/null || { echo "sunxi-fel not found (sunxi-tools)" >&2; exit 1; }
command -v fastboot   >/dev/null || { echo "fastboot not found" >&2; exit 1; }
command -v mkimage    >/dev/null || { echo "mkimage not found (u-boot-tools)" >&2; exit 1; }

SPLMEM=0x43000000
UBOOTMEM=0x4a000000
SCRMEM=0x43100000
# 100 pages (hex "64"), NOT the full erase block: the stock flasher's
# bash quirk ($((400000/4000)) on hex-looking strings divides as decimals,
# then printf "%x") yields "64", and that accidental value is what the
# boot ROM expects to find. Writing 256 pages ("100" hex) also "succeeds"
# but fills the SPL region's padding pages — match the stock bytes.
PAGESEB=64

# ---- boot script: what U-Boot does on the CHIP -------------------------
# env handling replicates the stock flash script's setenv+saveenv section
# verbatim (with our LCD video-mode), rather than writing the env partition
# raw — a raw nand write of an env image was never validated on this
# U-Boot and saveenv uses the driver it was built with.
cat > /tmp/flash-image.cmds <<EOF
nand erase.chip
nand write.raw.noverify $SPLMEM 0x0 $PAGESEB
nand write.raw.noverify $SPLMEM 0x400000 $PAGESEB
nand write $UBOOTMEM 0x800000 0x400000
setenv mtdparts mtdparts=sunxi-nand.0:4m(spl),4m(spl-backup),4m(uboot),4m(env),-(UBI)
setenv bootargs root=ubi0:rootfs rootfstype=ubifs rw earlyprintk ubi.mtd=4
setenv bootcmd 'run test_fastboot; if test -n \${fel_booted} && test -n \${scriptaddr}; then echo (FEL boot); source \${scriptaddr}; fi; for path in \${bootpaths}; do run boot_\$path; done'
setenv fel_booted 0
setenv stdout serial
setenv stderr serial
setenv splashpos m,m
setenv bootpaths 'initrd noinitrd'
setenv boot_initrd 'mtdparts; ubi part UBI; ubifsmount ubi0:rootfs; ubifsload \$fdt_addr_r /boot/sun5i-r8-chip.dtb; ubifsload 0x44000000 /boot/initrd.uimage; ubifsload \$kernel_addr_r /boot/zImage; bootz \$kernel_addr_r 0x44000000 \$fdt_addr_r'
setenv boot_noinitrd 'mtdparts; ubi part UBI; ubifsmount ubi0:rootfs; ubifsload \$fdt_addr_r /boot/sun5i-r8-chip.dtb; ubifsload \$kernel_addr_r /boot/zImage; bootz \$kernel_addr_r - \$fdt_addr_r'
setenv dip_addr_r 0x43400000
setenv dip_overlay_dir /lib/firmware/nextthingco/chip/early
setenv dip_overlay_cmd 'if test -n "\${dip_overlay_name}"; then ubifsload \$dip_addr_r \$dip_overlay_dir/\${dip_overlay_name}; fi'
setenv video-mode sunxi:480x272-16@60,monitor=lcd
saveenv
echo going to fastboot mode
fastboot 0
while true; do; sleep 10; done;
EOF
mkimage -A arm -T script -C none -n "flash capture" -d /tmp/flash-image.cmds /tmp/flash-image.scr >/dev/null
echo "artifacts OK, uboot script built"

# ---- FEL handoff --------------------------------------------------------
# NOTE: no `sunxi-fel ver` pre-probe here. The FEL ROM's USB stack often wedges
# between two separate sunxi-fel sessions (open+close+reopen within seconds),
# so the FIRST sunxi-fel contact after replug must be the real work. Replug
# the CHIP, then run this script; if the spl write below fails, replug and
# rerun. (Hit live: manual `sudo sunxi-fel ver` OK, then the script's own
# probe failed until replug; removing the probe fixed the sequencing.)
echo ">> FEL: loading SPL (first contact — replug the CHIP first, don't run sunxi-fel manually before this)"
if ! sunxi-fel spl sunxi-spl.bin; then
  echo ">> retry once after 3s..."
  sleep 3
  sunxi-fel spl sunxi-spl.bin
fi
sleep 1
sunxi-fel write $UBOOTMEM uboot-400000.bin
sunxi-fel write $SPLMEM spl-400000-4000-680.bin
sunxi-fel write $SCRMEM /tmp/flash-image.scr
sunxi-fel exe $UBOOTMEM

# ---- fastboot: the rootfs -----------------------------------------------
echo "waiting for fastboot..."
for i in $(seq 1 40); do
  fastboot devices 2>/dev/null | grep -q . && break
  sleep 1
done
fastboot devices 2>/dev/null | grep -q . || { echo "fastboot never came up" >&2; exit 1; }
fastboot flash UBI chip-400000-4000-680.ubi.sparse
fastboot continue >/dev/null 2>&1 || true
echo "flash complete: SPL, U-Boot, env, rootfs written"
echo "power-cycle the CHIP (10 s off, then on) to boot the restored image"
