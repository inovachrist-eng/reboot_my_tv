#!/usr/bin/env python3
"""Validateur independant de la structure binaire de stage2.bin (TV98 H616)."""
import argparse
import pathlib
import struct
import sys
import zlib

HEADER_OFFSET = 0x2000
HEADER_SIZE = 64
PAYLOAD_ALIGN = 0x1000
MAX_EMPTY_PART_BYTES = 16_252_928  # mmcblk0p14 (empty) = 31744 * 512 = 15.50 MiB
MAGIC0 = 0x38395654  # "TV98"
MAGIC1 = 0x32475453  # "STG2"


def verify_stage2(path: pathlib.Path) -> int:
    if not path.is_file():
        print(f"ERREUR: fichier introuvable : {path}", file=sys.stderr)
        return 1

    data = path.read_bytes()
    total = len(data)
    if total < HEADER_OFFSET + HEADER_SIZE:
        print(f"ERREUR: stage2.bin trop petit ({total} o)", file=sys.stderr)
        return 1
    if total > MAX_EMPTY_PART_BYTES:
        print(
            f"ERREUR: stage2.bin ({total} o = {total/1048576:.2f} MiB) > 15.50 MiB ({MAX_EMPTY_PART_BYTES} o)",
            file=sys.stderr,
        )
        return 1

    # En-tete TV98STG2 a 0x2000
    fields = struct.unpack_from("<9I7I", data, HEADER_OFFSET)
    magic0, magic1, version, flags, kernel_off, kernel_sz, dtb_off, dtb_sz, crc_hdr = fields[:9]

    if magic0 != MAGIC0 or magic1 != MAGIC1:
        print(f"ERREUR: magic TV98STG2 invalide (0x{magic0:08X}, 0x{magic1:08X})", file=sys.stderr)
        return 1
    if version != 1:
        print(f"ERREUR: version d'en-tete inattendue ({version})", file=sys.stderr)
        return 1

    # Alignements, bornes et non-chevauchement
    if kernel_off < HEADER_OFFSET + HEADER_SIZE or (kernel_off % PAYLOAD_ALIGN) != 0:
        print(f"ERREUR: kernel_off invalide/non aligne : 0x{kernel_off:X}", file=sys.stderr)
        return 1
    if dtb_off < kernel_off + kernel_sz or (dtb_off % PAYLOAD_ALIGN) != 0:
        print(
            f"ERREUR: dtb_off invalide/chevauchement : 0x{dtb_off:X} (fin kernel=0x{kernel_off+kernel_sz:X})",
            file=sys.stderr,
        )
        return 1
    if kernel_sz < 64 or dtb_sz < 40:
        print(f"ERREUR: taille kernel ({kernel_sz}) ou dtb ({dtb_sz}) trop petite", file=sys.stderr)
        return 1
    if dtb_off + dtb_sz != total:
        print(
            f"ERREUR: fin payload (0x{dtb_off+dtb_sz:X}) != taille fichier (0x{total:X})",
            file=sys.stderr,
        )
        return 1

    # Magic ARM64 Linux Image ("ARM\x64" @ kernel_off + 0x38)
    if data[kernel_off + 0x38 : kernel_off + 0x3C] != b"ARM\x64":
        print("ERREUR: magic Linux ARM64 (ARMd) absent dans le payload kernel", file=sys.stderr)
        return 1

    # Magic FDT (0xD00DFEED big-endian @ dtb_off)
    if data[dtb_off : dtb_off + 4] != b"\xd0\x0d\xfe\xed":
        print("ERREUR: magic FDT (0xD00DFEED) absent dans le payload DTB", file=sys.stderr)
        return 1

    # Trampoline ARM32 non nul au debut
    if all(b == 0 for b in data[:64]):
        print("ERREUR: zone trampoline ARM32 (0x00..0x40) entierement nulle", file=sys.stderr)
        return 1

    # CRC32 payload
    crc_calc = zlib.crc32(data[kernel_off : dtb_off + dtb_sz]) & 0xFFFFFFFF
    if crc_calc != crc_hdr:
        print(
            f"ERREUR: CRC32 incoherent (header=0x{crc_hdr:08X}, calcule=0x{crc_calc:08X})",
            file=sys.stderr,
        )
        return 1

    print(
        f"OK: {path} valide ({total} o = {total/1048576:.2f} / 15.50 MiB, "
        f"kernel@0x{kernel_off:X} [{kernel_sz} o], dtb@0x{dtb_off:X} [{dtb_sz} o], "
        f"CRC32=0x{crc_calc:08X}, flags=0x{flags:X})"
    )
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Valide la structure binaire de stage2.bin")
    ap.add_argument("stage2_bin", type=pathlib.Path)
    args = ap.parse_args()
    return verify_stage2(args.stage2_bin)


if __name__ == "__main__":
    sys.exit(main())
