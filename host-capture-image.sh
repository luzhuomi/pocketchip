#!/usr/bin/env bash
# host-capture-image.sh — capture a running CHIP's state as a flashable image.
#
# Produces a flash-dir that host-flash-image.sh can write to any CHIP (FEL):
# today's rootfs (scrubbed), the board's current U-Boot env, stock SPL/U-Boot.
# The rootfs is rebuilt with NTC's little-endian mkfs.ubifs and wrapped by
# image/ubinize-dist3.py (NTC consolidated-UBI layout: linear data in paired
# chip-EBs, soft-SLC odd-chain for sparse LEBs — byte-validated against the
# stock b149 artifact; see IMAGE-CAPTURE.md for the whole format story:
# NTC-LE UBIFS magic 0x06101831, ~crc32 headers, dist3 pairing).
#
# Phases:
#   1. dump the env partition (mtd3) for the flash-dir
#   2. quiesce the board (X down, journald masked+stopped) and stream a tar
#      of / (read-only is not remountable on this old UBIFS — quiesced-RW is
#      the accepted trade-off; the only live writers left are NM state files)
#   3. restore the board (unmask journald, reboot) — the live filesystem keeps
#      everything the scrub removes: scrubbing happens on the laptop copy only
#   4. docker: extract as root (ownership fidelity) → FULL SCRUB → mkfs.ubifs
#      (LZO, NTC's own flags) → dist3 wrap → assemble + validate flash-dir
#
# Scrubbed from the image (not from the board!): the wifi PSK profile,
# authorized_keys, machine-id, NM/dhcp state, wifi-watch unit, /root session
# artifacts (hop logs/scripts, env dumps, shell history, caches), /var/log,
# apt .deb cache. The board's own ~/pocket-kit copy (installed by
# install-files.sh) is deliberately kept in the image.
#
# Usage: bash host-capture-image.sh
# Env:   CHIP_HOST (default: from ~/chip-ip, else chip.local)
#        PW (sudo password on the board, default: chip)
#        WORK (default: ~/chip-image-capture)
#        DL_DIR (stock artifacts, default: Flash-CHIP .dl stable-server-b149)
set -euo pipefail

KIT=$(cd "$(dirname "$0")" && pwd)
CHIP_HOST=${CHIP_HOST:-chip@$(cat ~/chip-ip 2>/dev/null || echo chip.local)}
PW=${PW:-chip}
WORK=${WORK:-$HOME/chip-image-capture}
DL_DIR=${DL_DIR:-$HOME/git/Flash-CHIP/CHIP-tools/.dl/stable-server-b149}
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $CHIP_HOST"
SSHCMD="ssh -o BatchMode=yes $CHIP_HOST"

mkdir -p "$WORK/flash-dir"

# ---- preflight ----------------------------------------------------------
command -v docker   >/dev/null || { echo "docker required" >&2; exit 1; }
command -v python3  >/dev/null || { echo "python3 required" >&2; exit 1; }
for f in sunxi-spl.bin spl-400000-4000-680.bin uboot-400000.bin chip-400000-4000-680.ubi.sparse; do
    [ -f "$DL_DIR/$f" ] || { echo "missing $DL_DIR/$f" >&2; exit 1; }
done
[ -x "$KIT/image/ntc-mtd/mkfs.ubifs/mkfs.ubifs" ] || bash "$KIT/image/build-mkfs-ubifs.sh"
echo ">> ssh: $CHIP_HOST  (password: $PW)"
$SSH true 2>/dev/null || { echo "board not reachable: $CHIP_HOST" >&2; exit 1; }

# ---- 1. env dump (the board's current U-Boot env, incl. video-mode fix) ---
echo ">> dumping env partition (mtd3, 4 MiB)"
$SSHCMD "echo $PW | sudo -S -p '' dd if=/dev/mtd3 bs=1024k 2>/dev/null" \
    > "$WORK/flash-dir/env-new.bin"
[ "$(stat -c%s "$WORK/flash-dir/env-new.bin")" = "4194304" ] || { echo "env dump wrong size" >&2; exit 1; }

# ---- 2. quiesce + capture ------------------------------------------------
echo ">> quiescing (X down, journald masked+stopped; ssh stays)"
$SSHCMD "echo $PW | sudo -S -p '' systemctl isolate multi-user.target; \
         echo $PW | sudo -S -p '' systemctl mask systemd-journald.service; \
         echo $PW | sudo -S -p '' systemctl stop systemd-journald.service 2>/dev/null; \
         echo $PW | sudo -S -p '' systemctl stop wifi-watch.service 2>/dev/null; \
         echo $PW | sudo -S -p '' sync" >/dev/null

echo ">> streaming tar of / (~5-15 min on wifi)"
$SSHCMD "echo $PW | sudo -S -p '' tar -C / -czf - --one-file-system \
         --exclude=./proc --exclude=./sys --exclude=./dev --exclude=./run \
         --exclude=./tmp --exclude=./lost+found . 2>/tmp/capture-tar.err; \
         echo \"TAR_EXIT=\$?\" >&2" > "$WORK/rootfs.tar.gz"

echo ">> restoring the board (unmask journald + reboot)"
$SSHCMD "echo $PW | sudo -S -p '' systemctl unmask systemd-journald.service >/dev/null; \
         echo $PW | sudo -S -p '' shutdown -r now" 2>&1 | tail -1 || true

gzip -t "$WORK/rootfs.tar.gz" || { echo "tar.gz corrupt" >&2; exit 1; }
echo ">> capture verified: $(du -h "$WORK/rootfs.tar.gz" | cut -f1), $(tar -tzf "$WORK/rootfs.tar.gz" | wc -l) files"

# ---- 3. rebuild: extract (root) -> scrub -> mkfs -> dist3 wrap -------------
echo ">> docker: extract + scrub + mkfs.ubifs (lzo)"
docker run --rm -v "$WORK:/work" -v "$KIT/image:/kit" debian:bookworm bash -euxc '
  apt-get update -qq >/dev/null
  apt-get install -y -qq --no-install-recommends liblzo2-2 >/dev/null
  R=/work/ubifs-root; rm -rf "$R"; mkdir -p "$R"
  tar -C "$R" -xzf /work/rootfs.tar.gz

  # full scrub — the board itself keeps all of this; only the image drops it
  rm -f "$R/etc/NetworkManager/system-connections/Wi-Fi connection 1"
  rm -f "$R/home/chip/.ssh/authorized_keys"
  : > "$R/etc/machine-id"
  rm -f "$R/var/lib/systemd/random-seed"
  rm -f "$R/var/lib/NetworkManager/NetworkManager.state" "$R/var/lib/NetworkManager/timestamps"
  rm -rf "$R/var/lib/dhcp"
  rm -f "$R/root/hop"*.sh "$R/root/hop"*.log "$R/root/hop"*.done "$R/root/"*.log
  rm -f "$R/root/env-backup.bin" "$R/root/env-new.bin" "$R/root/runtime-fdt.dtb"
  rm -f "$R/root/.bash_history" "$R/home/chip/.bash_history"
  rm -f "$R/etc/systemd/system/wifi-watch.service"
  rm -f "$R/etc/systemd/system/multi-user.target.wants/wifi-watch.service"
  find "$R/var/log" -mindepth 1 -delete 2>/dev/null || true
  find "$R/var/cache/apt/archives" -name "*.deb" -delete 2>/dev/null || true
  rm -rf "$R/home/chip/.cache" "$R/root/.cache"

  # the shipped rootfs.tar.gz must be the SCRUBBED tree, not the raw board
  # capture: the raw tar carries the wifi PSK, authorized_keys, machine-id and
  # session artifacts. Re-tar the scrubbed tree in place of the streamed one.
  tar -C "$R" --numeric-owner -czf /work/rootfs.tar.gz.scrubbed . \
      && mv /work/rootfs.tar.gz.scrubbed /work/rootfs.tar.gz

  /kit/ntc-mtd/mkfs.ubifs/mkfs.ubifs -m 16384 -e 2064384 -c 4096 -x lzo \
      -d "$R" -o /work/rootfs.ubifs
  rm -rf "$R"
'

# stock reference: the wrapper clones chip-EB 0 (layout volume + vtbl)
# verbatim from the factory artifact and parses the sparse itself — pass the
# .sparse directly (a header-stripped .raw is NOT accepted by the wrapper).
REF="$DL_DIR/chip-400000-4000-680.ubi.sparse"

echo ">> dist3 wrap + sparse"
python3 "$KIT/image/ubinize-dist3.py" "$WORK/rootfs.ubifs" \
        "$WORK/flash-dir/chip-400000-4000-680.ubi.sparse" "$REF"

# ---- 4. validate + assemble ----------------------------------------------
python3 - "$WORK/flash-dir/chip-400000-4000-680.ubi.sparse" <<'EOF'
import struct, sys
data = open(sys.argv[1], "rb").read()
magic, maj, min_, hsz, chsz, blk, total, nch, isz = struct.unpack("<IHHHHIIII", data[:28])
assert magic == 0xED26FF3A and blk == 4194304, "bad sparse header"
pos, blocks = 28, 0
for i in range(nch):
    t, r, nb, tsz = struct.unpack("<HHII", data[pos:pos+12])
    assert t in (0xCAC1, 0xCAC3), "chunk %d type" % i
    assert tsz == 12 + nb * blk or (t == 0xCAC3 and tsz == 12), "chunk %d total_sz" % i
    assert nb * blk % 4096 == 0, "chunk %d 4096-alignment" % i
    blocks += nb; pos += tsz
assert blocks == total and pos == len(data), "sparse walk mismatch"
print("sparse validated: %d blocks x 4 MiB, walk clean" % total)
EOF

cp "$DL_DIR/sunxi-spl.bin"             "$WORK/flash-dir/"
cp "$DL_DIR/spl-400000-4000-680.bin"    "$WORK/flash-dir/"
cp "$DL_DIR/uboot-400000.bin"           "$WORK/flash-dir/"

echo ">> flash-dir assembled:"
ls -la "$WORK/flash-dir"
md5sum "$WORK/flash-dir/"* | sed 's#'"$WORK"'/flash-dir/##'
echo
echo "flash it to a CHIP in FEL mode with:"
echo "  sudo bash $KIT/host-flash-image.sh $WORK/flash-dir"
