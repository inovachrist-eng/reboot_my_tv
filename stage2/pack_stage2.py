#!/usr/bin/env python3
"""Assemble trampoline.bin + en-tete TV98STG2 + Image AArch64 + DTB en stage2.bin."""
import argparse
import hashlib
import pathlib
import struct
import sys
import zlib

HEADER_OFFSET = 0x1000
HEADER_SIZE = 64
PAYLOAD_ALIGN = 0x1000
MAX_EMPTY_PART_BYTES = 16_252_928  # mmcblk0p14 (empty) = 31744 * 512 = 15.5 MiB

MAGIC0 = 0x38395654  # "TV98"
MAGIC1 = 0x32475453  # "STG2"


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) & ~(alignment - 1)


def main() -> int:
    ap = argparse.ArgumentParser(description="Pack TV98 Stage-2 image for mmcblk0p14 (empty)")
    ap.add_argument("--trampoline", required=True, type=pathlib.Path)
    ap.add_argument("--kernel", required=True, type=pathlib.Path)
    ap.add_argument("--dtb", required=True, type=pathlib.Path)
    ap.add_argument("--output", required=True, type=pathlib.Path)
    ap.add_argument("--flags", type=lambda x: int(x, 0), default=0)
    args = ap.parse_args()

    tramp = args.trampoline.read_bytes()
    kernel = args.kernel.read_bytes()
    dtb = args.dtb.read_bytes()

    if len(tramp) > HEADER_OFFSET:
        print(f"ERREUR: trampoline.bin ({len(tramp)} o) depasse {HEADER_OFFSET} o", file=sys.stderr)
        return 1

    # Verifier le magic ARM64 Linux Image ("ARM\x64" a l'offset 0x38)
    if len(kernel) < 64 or kernel[0x38:0x3C] != b"ARM\x64":
        print("ERREUR: le noyau fourni n'est pas une Image Linux AArch64 valide (magic ARMd absent)", file=sys.stderr)
        return 1

    # Verifier le magic FDT (0xD00DFEED big-endian)
    if len(dtb) < 40 or dtb[:4] != b"\xd0\x0d\xfe\xed":
        print("ERREUR: le DTB fourni n'est pas un FDT valide (magic 0xD00DFEED absent)", file=sys.stderr)
        return 1

    kernel_off = align_up(HEADER_OFFSET + HEADER_SIZE, PAYLOAD_ALIGN)  # 0x2000
    dtb_off = align_up(kernel_off + len(kernel), PAYLOAD_ALIGN)
    total_size = dtb_off + len(dtb)

    if total_size > MAX_EMPTY_PART_BYTES:
        print(
            f"ERREUR: stage2.bin ({total_size} o = {total_size/1048576:.2f} MiB) "
            f"depasse la partition empty ({MAX_EMPTY_PART_BYTES} o = 15.50 MiB) !",
            file=sys.stderr,
        )
        return 1

    out = bytearray(total_size)
    out[0 : len(tramp)] = tramp
    out[kernel_off : kernel_off + len(kernel)] = kernel
    out[dtb_off : dtb_off + len(dtb)] = dtb

    payload_crc = zlib.crc32(out[kernel_off : dtb_off + len(dtb)]) & 0xFFFFFFFF

    header = struct.pack(
        "<9I7I",
        MAGIC0,
        MAGIC1,
        1,  # version
        args.flags,
        kernel_off,
        len(kernel),
        dtb_off,
        len(dtb),
        payload_crc,
        0, 0, 0, 0, 0, 0, 0,
    )
    assert len(header) == HEADER_SIZE
    out[HEADER_OFFSET : HEADER_OFFSET + HEADER_SIZE] = header

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(out)
    sha = hashlib.sha256(out).hexdigest().upper()

    print(f"OK: {args.output} genere avec succes")
    print(f"  trampoline : {len(tramp):>10d} o @ 0x00000000")
    print(f"  header     : {HEADER_SIZE:>10d} o @ 0x{HEADER_OFFSET:08X}")
    print(f"  kernel     : {len(kernel):>10d} o @ 0x{kernel_off:08X}")
    print(f"  dtb        : {len(dtb):>10d} o @ 0x{dtb_off:08X}")
    print(f"  TOTAL      : {total_size:>10d} o ({total_size/1048576:.2f} / 15.50 MiB)")
    print(f"  CRC32      : 0x{payload_crc:08X}")
    print(f"  SHA-256    : {sha}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
