# Tier 1 — rebuilding the NTC 4.4.13 kernel (with ZRAM)

The PocketCHIP boots `linux-image-4.4.13-ntc-mlc` (the last kernel NTC shipped, and the
only one that drives the CHIP's NAND). This rebuilds *that exact tree* with one change:
**ZRAM enabled** — so Firefox gets swap headroom on the 512 MB RAM (there is no other
swap option: UBIFS has no swapfile).

## Status

* **Built and validated** on this machine (2026-11-28): zImage + dtb + 291 modules + the
  out-of-tree `8723bs.ko` Wi-Fi driver. Artifacts in `kernel/out/`.
* **Not yet booted on the device.** First-boot checklist at the bottom.

## Source & config provenance (the part that matters)

| what | where |
|---|---|
| kernel source | `github.com/NextThingCo/CHIP-linux`, branch **`debian/4.4.13-ntc-mlc`** (NOT `chip/stable` — that's a stale 2015 4.2-rc1 branch; NOT `nextthingco/linux` — that's a 4.4.66-stable mirror) |
| production config | **`ntc-chip-buildroot`** repo, `board/nextthing/chip/linux.config` — NTC's own config for exactly this tree, wired to it by `configs/chip_defconfig`. Saved here as `kernel/ntc-linux.config`. Complete with `MTD_NAND_SUNXI`, `MTD_UBI`, `UBIFS_FS`, `cfg80211/mac80211=m` (the out-of-tree driver's deps) |
| Wi-Fi driver | out-of-tree: `github.com/NextThingCo/RTL8723BS` (NTC never carried it in-tree). BT: `rtl8723bs_bt`. |
| U-Boot | `CHIP-u-boot` branch `production-mlc` — untouched, already on the device |

## Local changes on top of NTC's config

```
+CONFIG_ZSMALLOC=y  +CONFIG_ZRAM=y  +CONFIG_ZRAM_LZ4_COMPRESS=y
+CONFIG_LZ4_COMPRESS=y  +CONFIG_LZ4_DECOMPRESS=y
+CONFIG_IKCONFIG=y  +CONFIG_IKCONFIG_PROC=y   (/proc/config.gz for future debugging)
CONFIG_LOCALVERSION="-ntc-rebuild"  (LOCALVERSION_AUTO off)
```

`LOCALVERSION="-ntc-rebuild"` makes the kernel
**`4.4.13-ntc-rebuild`** — a name that can never collide with the stock
`4.4.13-ntc-mlc`, so the new modules dir (`/lib/modules/4.4.13-ntc-rebuild/`) and the
old one coexist; rollback = boot the old kernel.

## Toolchain (the one real pitfall)

The tree is 2016-era: **buster's cross-binutils (≥2.31) breaks on it** (assembler
`Error: .err encountered` in `kernel/fork.o`, `fs/fat/dir.o`, `drivers/input/evdev.o`).
gcc-8 is fine for C; it's the assembler that fails.

→ Build with **`debian:stretch`, gcc-6 `/ binutils-2.28** — the era the kernel shipped
in. Also: `gcc-arm-linux-gnueabihf` (the default-version package), *not*
`gcc-8-arm-linux-gnueabihf` (which only installs the versioned binary names — my first
failure).

## Reproducing the build

```sh
docker run --rm -v /home/luzm/git/pocketchip:/kit \
    -e KIT_UID=$(id -u) -e KIT_GID=$(id -g) \
    debian:stretch bash /kit/kernel/build-kernel.sh
```

(~25 min on a 12-core machine; sources ~1 GB under `kernel/`; container uses the kit's
own archived-stretch apt configs.)

## Artifacts (`kernel/out/`)

| file | what |
|---|---|
| `zImage-4.4.13-ntc-rebuild` | the kernel (7.0 MB, ARM boot executable) |
| `sun5i-r8-chip.dtb` | board device tree (40 KB) |
| `modules-4.4.13-ntc-rebuild.tar.gz` | 291 modules, `/lib/modules/4.4.13-ntc-rebuild/` inside (3.9 MB) |
| `8723bs.ko` | out-of-tree RTL8723BS Wi-Fi driver, built against this kernel (2.0 MB) |
| `config-…`, `System.map-…` | the config as built, and the symbol map |

## Deploying to the device

**Do the bullseye upgrade first** (runbook §1–§7) — this kernel is orthogonal to it, but
there's no point debugging two variables at once.

```sh
# from this machine, to the CHIP:
cd kernel/out
scp zImage-4.4.13-ntc-rebuild sun5i-r8-chip.dtb \
    modules-4.4.13-ntc-rebuild.tar.gz 8723bs.ko chip@chip:
```

On the CHIP (stock U-Boot loads `/boot/zImage` + `/boot/sun5i-r8-chip.dtb` from the
rootfs — **verify first with `ls /boot`**, layouts differ between images):

```sh
sudo -s
cd /boot
cp zImage zImage.stock-backup               # keep the rollback pieces
cp sun5i-r8-chip.dtb sun5i-r8-chip.dtb.stock-backup
cp /home/chip/zImage-4.4.13-ntc-rebuild /boot/zImage
cp /home/chip/sun5i-r8-chip.dtb /boot/sun5i-r8-chip.dtb
tar xzf /home/chip/modules-4.4.13-ntc-rebuild.tar.gz -C /          # → /lib/modules/…
mkdir -p /lib/modules/4.4.13-ntc-rebuild/extra
cp /home/chip/8723bs.ko /lib/modules/4.4.13-ntc-rebuild/extra/
depmod 4.4.13-ntc-rebuild
reboot
```

### First-boot checklist

```sh
uname -r                 # → 4.4.13-ntc-rebuild
zcat /proc/config.gz | grep -E "ZRAM|ZSMALLOC|LZ4"   # (IKCONFIG)
ls /sys/class/backlight/ # → backlight node exists
zramctl  || (modprobe zram && zramctl)              # → zram0 available
dmesg | grep -iE "err|fail|warn|sunxi|nand|axp" | head -40
iw dev                   # wifi interface (driver = r8723bs staging-style out-of-tree)
```

* zram setup: `zram-tools` from bullseye (`/etc/default/zramswap`: `PERCENT=75`,
  `PRIORITY=100`), or the manual `modprobe zram; zramctl --find --size 384M …` fallback
  in the runbook §6.
* Wi-Fi module: NTC's stock rtl8723bs loads from `/lib/modules/$(uname -r)/` via its
  depmod; ours sits in `4.4.13-ntc-rebuild/extra`. Its firmware (`rtl8723bs_fw.bin` etc.)
  ships in the stock image under `/lib/firmware` — unchanged by this rebuild.

### Rollback

Restore the two `/boot` backups, `reboot`. The modules dirs can coexist forever.
If `/boot` was rendered unbootable: FEL-reflash (§ Preparation) — this kernel never
touches U-Boot itself.

## Known-benign quirks of this build

* `modpost: Found 1 section mismatch(es)` — sunxi-4.4 legacy noise; shipped in stock
  kernels too. Verify nothing shows up as an *oops* at first boot (`dmesg`).
* gcc-6 warnings (`log2.h noreturn/const`, `sys_chmod attribute-alias`) — warnings only,
  the build is clean.

## What this does NOT do

No security backports (4.4.13-mlc is frozen except for mainline-4.4.y LTS backports —
cherry-picking 300+ stable patches is a possible Tier-1.5, but each one risks the
"does it still boot the NAND" property, so it's opt-in, not default). No mainline
(→ Tier 2, `kernel/KERNEL.md` will grow that section when we do it).