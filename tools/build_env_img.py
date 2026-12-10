#!/usr/bin/env python3
"""
Genere une image env U-Boot (16 Mio, CRC32 sur 128 Kio = 0x20000) a partir
de la sauvegarde stock tv98-env.img sans jamais modifier l'original.

Modes supportes :
  - verify         : verifie le CRC32 stock (0x01CB047D) et affiche les variables
  - phase1-oneshot : modifie UNIQUEMENT boot_recovery (test sans risque via adb reboot recovery)
  - phase2-bootcmd : active Stage-2 au demarrage normal (1. USB -> 2. SD -> 3. eMMC)
"""
import argparse
import hashlib
import pathlib
import struct
import sys
import zlib

ENV_CRC_SIZE = 0x20000  # 128 KiB (prouve exact sur tv98-env.img : 0x01CB047D)
STAGE2_CMD = "sunxi_flash read 50000000 empty;go 50000000"


def parse_env(data: bytes) -> tuple[int, list[str]]:
    stored_crc = struct.unpack("<I", data[:4])[0]
    calc_crc = zlib.crc32(data[4:ENV_CRC_SIZE]) & 0xFFFFFFFF
    if stored_crc != calc_crc:
        raise ValueError(f"CRC32 invalide : stocke=0x{stored_crc:08X} vs calcule=0x{calc_crc:08X}")
    blob = data[4:ENV_CRC_SIZE].split(b"\x00\x00", 1)[0]
    entries = [line.decode("ascii") for line in blob.split(b"\x00") if line]
    return stored_crc, entries


def build_env(template: bytes, entries: list[str]) -> bytes:
    payload = ("\x00".join(entries) + "\x00\x00").encode("ascii")
    if len(payload) > ENV_CRC_SIZE - 4:
        raise ValueError(f"Environnement trop grand ({len(payload)} o > {ENV_CRC_SIZE - 4} o)")
    out = bytearray(len(template))
    # Preserver le reste de la partition apres ENV_CRC_SIZE (tous zeros)
    out[ENV_CRC_SIZE:] = template[ENV_CRC_SIZE:]
    out[4 : 4 + len(payload)] = payload
    crc = zlib.crc32(out[4:ENV_CRC_SIZE]) & 0xFFFFFFFF
    struct.pack_into("<I", out, 0, crc)
    return bytes(out)


def set_var(entries: list[str], key: str, value: str) -> list[str]:
    prefix = f"{key}="
    updated = False
    res = []
    for e in entries:
        if e.startswith(prefix):
            res.append(f"{prefix}{value}")
            updated = True
        else:
            res.append(e)
    if not updated:
        res.append(f"{prefix}{value}")
    return res


def main() -> int:
    ap = argparse.ArgumentParser(description="Outil securise de generation env U-Boot TV98")
    ap.add_argument("--input", required=True, type=pathlib.Path, help="Chemin vers tv98-env.img stock")
    ap.add_argument("--mode", required=True, choices=["verify", "phase1-oneshot", "phase1-diag", "phase2-bootcmd"])
    ap.add_argument("--output", type=pathlib.Path, help="Fichier de sortie (interdit d'ecraser --input)")
    args = ap.parse_args()

    raw = args.input.read_bytes()
    crc, entries = parse_env(raw)
    print(f"Entree verifiee : {args.input.name} ({len(raw)} o, CRC32=0x{crc:08X}, {len(entries)} variables)")

    if args.mode == "verify":
        for e in entries:
            print(" ", e)
        return 0

    if not args.output:
        print("ERREUR: --output requis pour ce mode", file=sys.stderr)
        return 1
    if args.output.resolve() == args.input.resolve():
        print("SECURITE: refus d'ecraser le fichier stock d'entree !", file=sys.stderr)
        return 1

    new_entries = list(entries)
    if args.mode == "phase1-oneshot":
        # boot_normal et bootcmd restent 100 % stock ! Seul boot_recovery est modifie.
        new_entries = set_var(new_entries, "boot_recovery", f"{STAGE2_CMD};run boot_normal")
    elif args.mode == "phase1-diag":
        # Diagnostic par chronometrage (sans ecran) : sleep 15 avant Stage-2, sleep 5 si 'go' revient.
        # Android demarre a ~ +9 s (baseline) ; +24 s => boot_recovery execute ; +29 s => 'go' est revenu.
        new_entries = set_var(
            new_entries,
            "boot_recovery",
            f"sleep 15;{STAGE2_CMD};sleep 5;run boot_normal",
        )
    elif args.mode == "phase2-bootcmd":
        # Demarrage normal : tente Stage-2 (USB -> SD -> eMMC), sinon retombe sur Android stock.
        # Note : U-Boot stock remplace 'setargs_nand' par 'setargs_mmc' dans bootcmd (Ghidra 0x4A0034D8).
        new_entries = set_var(
            new_entries,
            "bootcmd",
            f"{STAGE2_CMD};run setargs_nand boot_normal",
        )

    out_bytes = build_env(raw, new_entries)
    new_crc, check_entries = parse_env(out_bytes)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(out_bytes)

    sha = hashlib.sha256(out_bytes).hexdigest().upper()
    print(f"OK: {args.output} genere ({len(out_bytes)} o, CRC32=0x{new_crc:08X}, SHA256={sha})")
    for e in check_entries:
        if e.startswith(("bootcmd=", "boot_normal=", "boot_recovery=")):
            print("  ->", e)
    return 0


if __name__ == "__main__":
    sys.exit(main())
