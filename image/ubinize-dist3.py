#!/usr/bin/env python3
"""ubinize-dist3.py — wrap an NTC-fork mkfs.ubifs image into the C.H.I.P.'s
SLC/consolidated-UBI NAND image (Android sparse v1.0 output).

ALGORITHM — reverse-engineered from the factory b149 artifact and verified
against NTC's own patched mtd-utils (nextthingco/ntc-CHIP-mtd-utils, branch
nextthing/1.5.2/next-mlc, ubi-utils/libubigen.c `ubigen_write_volume`) and the
device kernel fork (CHIP-linux debian/4.4.13-ntc-mlc, drivers/mtd/ubi/*).

The kernel's consolidated UBI (lebs_per_cpeb = dist3 pairing groups = 2) packs
up to TWO logical eraseblocks (each `LEB` = 0x1F8000) into ONE 4 MiB chip
eraseblock. The image builder walks the input LEBs in order and decides per
LEB (`can_consolidate` — is the LAST 16 KiB page of the LEB non-FF?):

  * "full" LEB   -> appended to a pending consolidation buffer. When TWO
                    full LEBs are pending, one consolidated chip-EB is
                    emitted:  EC hdr @ 0x0
                              VID-A @ 0x4000+0x00 (lnum of 1st LEB)
                              VID-B @ 0x4000+0x40 (lnum of 2nd LEB)
                              data stored LINEARLY:
                                1st LEB @ 0x8000 .. 0x1FFFFF
                                2nd LEB @ 0x200000 .. 0x3F7FFF
                              whole area 0x4000..0x400000 pre-zeroed
                              (=> pages 254/255 read as ZEROS)
                    The kernel reads these back with a RAW linear read
                    (`ubi_eba_read_leb`: ubi_io_raw_read(off+leb_start+
                    lpos*leb_size)) — NO page interleaving for pairs.

  * "sparse" LEB -> emitted IMMEDIATELY as its own single-LEB "soft SLC"
                    chip-EB:  EC hdr @ 0x0
                              VID page 0x4000..0x8000 ZERO-filled, VID @ 0x0
                              data spread on the dist3 group-0 chain:
                                data page j -> physical page 2j+3
                                (odd pages 3,5,...,253 = 126 pages)
                              everything else left 0xFF (even-chain pages
                              AND pages 254/255)
                    The kernel reads this through the dist3 pairing
                    translation (group 0 only). The pending consolidation
                    buffer is NOT flushed — later full LEBs keep pairing.

  * at EOF, ONE leftover full LEB in the buffer -> flushed as a soft-SLC
    chip-EB (same shape as the sparse case). This is why the factory image
    tail looks "scrambled": eb70=129 (all-FF -> soft), eb71=(128,130) pair,
    eb72=132 (partial -> soft), eb73=131 (leftover -> soft).

chip-EB 0 (layout volume + volume table) is fs-independent and is cloned
verbatim from the reference factory artifact (zero-filled markers of unknown
semantics — reconstructed headers were rejected by attach when hit live).

Volume table record 0: name "rootfs", dynamic, alignment 1, data_pad 0,
reserved_lebs 3641 (matches the live board; must be >= the mkfs.ubifs -c).

Usage: ubinize-dist3.py <rootfs.ubifs> <out.ubi.sparse> [stock-ubi.raw]
The optional reference file is used to clone EB0 byte-exact.
"""
import struct, sys, zlib

PAGE = 0x4000            # 16 KiB NAND page (min I/O)
CPEB = 0x400000          # 4 MiB chip erase block (consolidated PEB)
VID_OFF = 0x4000         # one VID page, two 64-byte slots
DATA_OFF = 0x8000        # first LEB's linear data start in a chip-EB
LEB = 0x1F8000           # 2,064,384 usable bytes per logical eraseblock
IMAGE_SEQ = 0x525412a3   # stock image sequence (must match cloned EB0)
EC = 0
RESERVED_LEBS = 3641
VOL_NAME = b"rootfs"
LAYOUT_VOL_ID = 0x7FFFEFFF   # UBI_INTERNAL_VOL_START

def ubi_crc(data):
    # NTC convention (kernel crc32 with UBI_CRC32_INIT=0xffffffff): ~crc32
    return (~zlib.crc32(data)) & 0xffffffff

def ec_header():
    h = bytearray(64)
    h[0:4] = b"UBI#"
    h[4] = 1                                   # version
    struct.pack_into(">Q", h, 8, EC)           # erase counter (stock uses 0)
    struct.pack_into(">I", h, 0x10, VID_OFF)   # vid_hdr_offset
    struct.pack_into(">I", h, 0x14, DATA_OFF)  # data_offset
    struct.pack_into(">I", h, 0x18, IMAGE_SEQ) # image_seq
    struct.pack_into(">I", h, 0x3c, ubi_crc(bytes(h[:60])))
    return bytes(h)

def vid_header(lnum):
    h = bytearray(64)
    h[0:4] = b"UBI!"
    h[4] = 1                                   # version
    h[5] = 1                                   # UBI_VID_DYNAMIC
    struct.pack_into(">I", h, 0x08, 0)          # vol_id 0 = rootfs
    struct.pack_into(">I", h, 0x0c, lnum)
    struct.pack_into(">I", h, 0x3c, ubi_crc(bytes(h[:60])))
    return bytes(h)

# NTC's compact ubi_vtbl_record (172 bytes, NOT mainline's 192):
def vtbl_record(name, reserved, vtype, align=1, dpad=0):
    r = bytearray(172)
    struct.pack_into(">I", r, 0, reserved)
    struct.pack_into(">I", r, 4, align)
    struct.pack_into(">I", r, 8, dpad)
    r[12] = vtype
    struct.pack_into(">H", r, 14, len(name))
    r[16:16+len(name)] = name
    struct.pack_into(">I", r, 168, ubi_crc(bytes(r[:168])))
    return bytes(r)

def empty_vtbl_record():
    r = bytearray(172)
    struct.pack_into(">I", r, 168, ubi_crc(bytes(r[:168])))
    return bytes(r)

def build_chip_eb0(ref_eb0):
    """Layout volume PEB, cloned verbatim from the stock artifact. Its
    zero-filled markers (page-0 tail, page 128, pages 254/255) are
    load-bearing: reconstructed headers were rejected by ubi attach when
    tried live, so the kit always passes the reference."""
    if ref_eb0 is None:
        raise SystemExit("EB0 requires the stock reference artifact (pass it as arg 3)")
    return bytes(ref_eb0[:CPEB])

def full_leb(leb):
    """can_consolidate(): last min-IO page of the LEB must be non-FF."""
    return leb[-PAGE:] != b"\xff" * PAGE

def emit_soft_slc(lnum, vid, data):
    """One single-LEB chip-EB: EC, zeroed VID page (VID@+0x0), data on the
    odd dist3 group-0 chain (data page j -> physical page 2j+3), rest 0xFF."""
    eb = bytearray(b"\xff" * CPEB)
    eb[0:64] = ec_header()
    vidpage = bytearray(PAGE)                  # whole VID page ZERO-filled
    vidpage[0:64] = vid
    eb[VID_OFF:VID_OFF+PAGE] = vidpage
    for j in range(LEB // PAGE):
        page = data[j*PAGE:(j+1)*PAGE]
        eb[(2*j+3)*PAGE:(2*j+4)*PAGE] = page
    return bytes(eb)

def build_image(lebs, ref_eb0):
    chunks = [build_chip_eb0(ref_eb0)]

    cons = None            # pending consolidation buffer (list of (lnum, vid, data))
    for lnum, leb in enumerate(lebs):
        vid = vid_header(lnum)
        if full_leb(leb):
            if cons is None:
                cons = []
            cons.append((lnum, vid, leb))
            if len(cons) == 2:
                eb = bytearray(b"\xff" * CPEB)      # 0x40..vid_hdr_offs stays FF
                eb[0:64] = ec_header()
                eb[VID_OFF:CPEB] = b"\x00" * (CPEB - VID_OFF)  # tool zeroes past the VID page
                vidpage = bytearray(PAGE)
                vidpage[0:64] = cons[0][1]
                vidpage[64:128] = cons[1][1]
                eb[VID_OFF:VID_OFF+PAGE] = vidpage
                eb[DATA_OFF:DATA_OFF+LEB] = cons[0][2]
                eb[DATA_OFF+LEB:DATA_OFF+2*LEB] = cons[1][2]
                chunks.append(bytes(eb))
                cons = None
        else:
            chunks.append(emit_soft_slc(lnum, vid, leb))

    if cons:                                          # leftover single full LEB
        lnum, vid, data = cons[0]
        chunks.append(emit_soft_slc(lnum, vid, data))
    return chunks

def sparse_write(blocks, out_path):
    """Android sparse v1.0, factory convention: block size = one chip-EB
    (4 MiB), ONE raw chunk spanning all blocks, chunk total_sz INCLUDES the
    12-byte chunk header."""
    n = len(blocks)
    body = b"".join(blocks)
    hdr = struct.pack("<IHHHHIIII", 0xED26FF3A, 1, 0, 28, 12, CPEB, n, 1, 0)
    chk = struct.pack("<HHII", 0xCAC1, 0, n, 12 + len(body))
    with open(out_path, "wb") as f:
        f.write(hdr + chk + body)

def main():
    src, out = sys.argv[1], sys.argv[2]
    ref = sys.argv[3] if len(sys.argv) > 3 else None
    if not ref:
        raise SystemExit("pass the stock artifact as arg 3 (EB0 is cloned from it)")
    ref_raw = open(ref, "rb").read()
    ref_eb0 = extract_blocks(ref_raw)[0]

    img = open(src, "rb").read()
    if len(img) % LEB != 0:
        img += b"\xff" * (LEB - len(img) % LEB)
    lebs = [img[i*LEB:(i+1)*LEB] for i in range(len(img)//LEB)]
    nfull = sum(1 for l in lebs if full_leb(l))
    print("wrapping %d LEBs (%.1f MiB fs); %d full / %d sparse"
          % (len(lebs), len(img)/1048576, nfull, len(lebs)-nfull))

    chunks = build_image(lebs, ref_eb0)
    sparse_write(chunks, out)
    print("wrote %s (%d chip-EBs incl. EB0)" % (out, len(chunks)))

def extract_blocks(raw):
    """Android sparse v1.0 (factory convention: raw chunks, 4 MiB blocks)."""
    magic, maj, mn, hs, chs, bs, tb, tc, extra = struct.unpack("<IHHHHIIII", raw[:28])
    assert magic == 0xED26FF3A and bs == CPEB, "not a CHIP sparse file"
    off = hs
    blocks = []
    for _ in range(tc):
        marker, res, nb, tsz = struct.unpack("<HHII", raw[off:off+12])
        assert marker == 0xCAC1, "only raw chunks supported"
        d = raw[off+12:off+12+nb*bs]
        blocks += [d[i*bs:(i+1)*bs] for i in range(nb)]
        off += tsz
    return blocks

if __name__ == "__main__":
    main()
