# IMAGE-CAPTURE.md — capturing a running CHIP as a flashable image

Companion to `runbook.md` (which covers the jessie→bullseye upgrade). This
document covers the **state-capture pipeline**: turning a running, configured
board into a `.ubi.sparse` image that `host-flash-image.sh` can write to any
CHIP over FEL — with the personal state scrubbed.

The two-command lifecycle:

```sh
bash host-capture-image.sh                      # board -> flash-dir (scrubbed)
sudo bash host-flash-image.sh <flash-dir>       # flash-dir -> any CHIP in FEL
```

---

## Why this is nontrivial: NTC's private disk formats

The CHIP's 4.4.13-ntc-mlc kernel reads **three stacked format quirks** that
stock tools do not produce. All were reverse-engineered from two golden
references: the stock b149 artifact (`chip-400000-4000-680.ubi.sparse`) and
the live board's own on-disk state.

1. **Little-endian UBIFS.** `UBIFS_NODE_MAGIC = 0x06101831` (byte-reversed
   vs mainline), all node fields little-endian, node common header is
   `magic|crc|sqnum(8)|len|type` (24 bytes). Stock mtd-utils emits
   big-endian nodes — **only NTC's fork builds readable images**
   (`NextThingCo/ntc-CHIP-mtd-utils`; `image/build-mkfs-ubifs.sh` clones,
   patches for modern glibc (`<sys/sysmacros.h>`), and builds it in docker).
   CRC convention everywhere: **`~crc32`** (bit-inverted), stored per-field
   endianness.

2. **SLC mode + dist3 pairing + LEB consolidation.** The 8 GiB MLC runs
   as SLC: the kernel sees one 2 MiB LEB (`0x1F8000` = 4 MiB erase block
   minus two 16 KiB pages) per chip erase block, with
   `mtd_pairing_groups_per_eb = 2` (drivers/mtd/nand/nand_base.c
   `dist3_pairing_scheme`). The NTC **consolidated-UBI fork** packs up to
   TWO LEBs per chip-EB, and — this was the long-standing mistake — the
   two layouts on media are DIFFERENT:
   * **consolidated chip-EB** (two full LEBs): page 0 = EC, page 1 = VID
     page (VID-A at +0x0, VID-B at +0x40), then data stored **LINEARLY**:
     LEB1 at `0x8000`, LEB2 at `0x200000` (the kernel reads these with a
     raw linear read: `ubi_eba_read_leb` → `ubi_io_raw_read(off +
     leb_start + lpos*leb_size)`).
   * **soft-SLC chip-EB** (one LEB): page 0 = EC, page 1 = VID page
     zero-filled (VID at +0x0), data on the **dist3 group-0 odd-page
     chain: data page j → physical page 2j+3** (pages 3,5,…,253). The
     kernel reads this through the pairing translation (`ubi_io_read`).
   The even-page group-1 chain is never used by images at all.

3. **NTC's volume table record is 172 bytes** (not mainline's 192):
   `reserved_pebs(0) alignment(4) data_pad(8) vol_type(12) upd_marker(13)
   name_len(14,BE) name[128](16) flags(144) padding[23] crc(168)`. The
   layout volume's ID in VID headers is `0x7FFFEFFF`
   (`UBI_INTERNAL_VOL_START = 0x7FFFFFFF - 4096`), compat byte 5 (REJECT).

### The stock image's construction rules (found in NTC's own sources, proven byte-exact)

The placement algorithm is NTC's patched `ubigen_write_volume`
(`NextThingCo/ntc-CHIP-mtd-utils`, branch **`nextthing/1.5.2/next-mlc`**,
`ubi-utils/libubigen.c`); the reader is the kernel fork's
`ubi_eba_read_leb`. The wrapper walks the input LEBs **in order** and
decides per LEB (`can_consolidate`: is the **last 16 KiB page of the LEB
non-FF**?):

* **"full" LEB** → appended to a pending consolidation buffer. When two
  full LEBs are pending, one **consolidated chip-EB** is emitted (linear
  data, see above; the whole area from the VID page onward is
  **pre-zeroed** — hence tail pages 254/255 read as ZEROS; the area between
  the EC header and the VID page stays FF).
* **"sparse" LEB** → emitted **immediately** as its own soft-SLC chip-EB
  (odd-page chain; everything except the EC header and the zero-filled VID
  page stays FF — tail pages 254/255 read as FF). The pending consolidation
  buffer is NOT flushed: later full LEBs keep pairing with it.
* **at EOF**, one leftover full LEB → flushed as a soft-SLC chip-EB.

This is why the factory tail looks scrambled — for stock's 133 LEBs:
LEBs 0-9 (sb/mst/log/lpt/orphan — naturally sparse) sit alone on EBs 1-10;
LEBs 10-127 pair densely on EBs 11-69; then LEB129 (all-FF) alone on EB70,
the pair (128,130) on EB71, LEB132 (partial) alone on EB72, and the
leftover LEB131 alone on EB73. Our first wrapper paired LEBs sequentially
(128,129 / 130,131) and put a VID in the B slot of half-empty EBs —
self-consistent, but NOT what the kernel's consolidation bookkeeping
expects: `ubifsmount` failed with every byte of the fs correct. The fixed
wrapper now **re-reproduces the factory artifact byte-for-byte** from the
extracted stock fs (`stock-fs3.ubifs` → identical
`chip-400000-4000-680.ubi.sparse`), and the real captured image built with
it **boots end-to-end** (u-boot `ubifsmount` → kernel → UBIFS root →
userspace; verified on the test CHIP 2026-11-30).

* **chip-EB 0** (layout volume + vtbl): clone the stock artifact's first
  4 MiB verbatim. It is zero-filled (not erased-FF) and carries markers of
  unknown semantics (a 4-byte value at chain-A data offset 0x7c, content at
  page 128, pages 254/255). Reconstructing it "more cleanly" — either
  populating both vtbl copies or zero-filling only — **breaks `ubi part`**.
* **The VID page is zero-filled** after the 64-byte header(s) — for both
  consolidated and soft-SLC EBs (the tool zeroes it; an FF tail breaks
  `ubifsmount` on real NAND even though every byte reads back correctly).
* **The sparse file is ONE giant RAW chunk** spanning all chip-EBs (stock
  convention: `blk=4MiB`, every EB one block, one chunk) — **validated**:
  the byte-identical regenerated artifact and the booting real image both
  use it.
* mkfs parameters (all references agree): `mkfs.ubifs -m 16384 -e 2064384
  -x lzo`. **LZO, not zlib** — both known-good superblocks say
  `default_compr=1`; x-chip-tools' "zlib packs tighter" advice applies to
  their own custom u-boot/kernel builds only. The mount-time check is
  `min_leb_cnt ≤ sb->leb_cnt ≤ volume reserved (3641)`
  (fs/ubifs/sb.c `ubifs_read_superblock`); the sb's `leb_cnt` is the used
  count (stock 133, our capture 297 — both pass).
* UBI headers are **big-endian** (per UBI spec) even though UBIFS nodes are
  little-endian; EC `image_seq` 0x525412a3, EC counter 0, VIDs with
  `dsize=used=sqnum=0`, vtbl reserves 3641 dynamic LEBs named `rootfs`.

## The scrub (image-side only — the live board keeps everything)

`host-capture-image.sh` removes, on the laptop copy only: the wifi PSK
profile, `authorized_keys`, machine-id, NM/dhcp state, the wifi-watch unit,
`/root` session artifacts (hop scripts/logs, env dumps, histories, caches),
`/var/log`, apt `.deb` cache. The capture restores the board (unmask journald
+ reboot) before the build step.

## Debugging toolkit (reusable)

* **The PMU-scratch probe.** U-Boot scripts can stamp step results into the
  AXP209's scratch registers (`i2c mw 0x34 0x4 <byte> 1` — they survive SoC
  resets), and a FEL-loaded U-Boot reads them back
  (`i2c read 0x34 0x4 4 0x7c00; reset` then `sunxi-fel read 0x7c00`).
  This turns a silent boot failure into a three-bit fault code.
  Use `if <step>; then i2c mw ...4f; else i2c mw ...46; fi` per step.
* **The byte-diff ladder.** Wrap the *stock* fs bytes with the current
  wrapper, then chunk-walk both images and diff per-EB/per-page. Every
  construction bug shows up as a small exact diff; the stock artifact is
  the ground truth that booted thousands of boards.
* **FEL/USB host hygiene** (`host-fel-prep.sh`): Ubuntu autosuspends the FEL
  device after 2 s and the FEL ROM dies on reset-resume (endless
  re-enumeration cycle in dmesg); ModemManager probes new devices open.
  Install the power-rule, stop MM, replug, and never pre-probe with
  `sunxi-fel ver` (the open+close wedges the next session — make the first
  sunxi-fel contact the real work).

## Debugging log (2026-11-29, in order)

| symptom | root cause | fix |
|---|---|---|
| `fastboot` rejects the sparse (`don't care size ... not a multiple`) + nonsense `image size` | Android sparse chunk `total_sz` must include the 12-byte chunk header itself | `sparse_write`: `total_sz = 12 + data_len` |
| flash "OK" but board silent on boot (no USB at all) | (multiple, see below — unbundled by the probe + A/B tests) | — |
| `ubi part UBI` fails on a reconstructed EB0 | EB0 must be cloned verbatim from the stock artifact (zero-fill + unknown markers) | `build_chip_eb0(ref_eb0)` clone |
| `ubifsmount` fails with zlib image | `default_compr` must match the reference (LZO) | `-x lzo` |
| `ubifsmount` still fails (stock bytes through our wrapper!) | VID page FF-tail; **wrong LEB placement algorithm** — sequential pairing is not NTC's `can_consolidate` rule (see construction rules above) | rewrite wrapper on NTC's `libubigen.c` algorithm; byte-identity vs factory artifact; boot test passes |
| A/B failure suspected a probe-flow bug | probe flow was never controlled against stock in the **same session shape** | control run: stock through the exact 2-session flow → O/K/L; tail pinned as sole trigger |
| zombie background `fastboot flash` raced a new cycle | `fastboot flash` blocks waiting for a device; killed shells may leave it alive | one cycle at a time; verify no stray fastboot before starting |

## Open items

All previously open items are closed as of 2026-11-30:

* Single-chunk sparse: **validated** — the regenerated byte-identical
  artifact and the booting real image are both one RAW chunk.
* `host-flash-image.sh` uses `PAGESEB=64` (the stock script's bash quirk —
  hex-looking strings divided as decimals — accidentally computes "64",
  100 pages), takes the stock env path (`setenv … ; saveenv`), and keeps
  our `video-mode` LCD line.
* Format facts folded into `image/ubinize-dist3.py`'s docstring; runbook
  §-pointer present.
* `.dl/chip-400000-4000-680.ubi.sparse` restored to the true stock
  artifact from `.stockbak` (it had temporarily held our real image for a
  Flash.sh test).

Optional polish, not blocking: read the test CHIP's serial console
(`/dev/ttyACM0`, needs laptop sudo) to watch the captured image's boot
banner; NM/dhcp state is scrubbed by design so usb0/wifi come up
unconfigured — that is the expected first-boot posture of a restored
image.
