#!/usr/bin/env python3
"""Configure la disposition clavier console Linux en francais AZERTY (PC-105).

- Si `loadkeys` est installe, execute `loadkeys fr`.
- Sinon (hors-ligne sur image sans kbd), applique la table AZERTY directement
  dans le noyau Linux via l'ioctl KDSKBENT (0x4B47) sur /dev/tty0.
"""
from __future__ import annotations

import fcntl
import os
import shutil
import struct
import subprocess
import sys

KDSKBENT = 0x4B47
K_ALTGR = 0x0701  # K(KT_SHIFT=7, KG_ALTGR=1)

# Tables kb_table : 0 = normal, 1 = Shift, 2 = AltGr, 4 = Ctrl
TBL_PLAIN = 0
TBL_SHIFT = 1
TBL_ALTGR = 2
TBL_CTRL = 4


def _k_char(ch: str) -> int:
    cp = ord(ch)
    if cp < 0x80:
        return cp
    return 0xF000 | cp


def _k_letter(ch: str) -> int:
    return 0x0B00 | ord(ch)


def build_azerty_entries() -> list[tuple[int, int, int]]:
    entries: list[tuple[int, int, int]] = [
        # RightAlt (keycode 100) -> AltGr
        (TBL_PLAIN, 100, K_ALTGR),
        (TBL_SHIFT, 100, K_ALTGR),
    ]

    # Rangee chiffres (keycodes Linux input-event-codes.h)
    num_row: list[tuple[int, str, str, str | None]] = [
        (41, "²", "~", None),
        (2, "&", "1", None),
        (3, "é", "2", "~"),
        (4, '"', "3", "#"),
        (5, "'", "4", "{"),
        (6, "(", "5", "["),
        (7, "-", "6", "|"),
        (8, "è", "7", "`"),
        (9, "_", "8", "\\"),
        (10, "ç", "9", "^"),
        (11, "à", "0", "@"),
        (12, ")", "°", "]"),
        (13, "=", "+", "}"),
    ]
    for kc, plain, shift, altgr in num_row:
        entries.append((TBL_PLAIN, kc, _k_char(plain)))
        entries.append((TBL_SHIFT, kc, _k_char(shift)))
        if altgr is not None:
            entries.append((TBL_ALTGR, kc, _k_char(altgr)))

    # Lettres permutees AZERTY (KT_LETTER pour gestion CapsLock + Ctrl)
    letters: list[tuple[int, str, str, int]] = [
        (16, "a", "A", 0x0001),  # Q -> A
        (17, "z", "Z", 0x001A),  # W -> Z
        (30, "q", "Q", 0x0011),  # A -> Q
        (39, "m", "M", 0x000D),  # ; -> M
        (44, "w", "W", 0x0017),  # Z -> W
    ]
    for kc, lo, hi, ctrl in letters:
        entries.append((TBL_PLAIN, kc, _k_letter(lo)))
        entries.append((TBL_SHIFT, kc, _k_letter(hi)))
        entries.append((TBL_CTRL, kc, ctrl))

    # Ponctuation et symboles specifiques AZERTY
    symbols: list[tuple[int, str, str]] = [
        (26, "^", "¨"),
        (27, "$", "£"),
        (40, "ù", "%"),
        (43, "*", "µ"),
        (86, "<", ">"),
        (50, ",", "?"),
        (51, ";", "."),
        (52, ":", "/"),
        (53, "!", "§"),
    ]
    for kc, plain, shift in symbols:
        entries.append((TBL_PLAIN, kc, _k_char(plain)))
        entries.append((TBL_SHIFT, kc, _k_char(shift)))

    return entries


def apply_ioctl_azerty() -> int:
    fd = -1
    for tty_path in ("/dev/tty0", "/dev/console"):
        try:
            fd = os.open(tty_path, os.O_RDWR)
            break
        except OSError:
            continue

    if fd < 0:
        print("[tv98-set-azerty] Aucun tty disponible (/dev/tty0, /dev/console).", file=sys.stderr)
        return 0

    try:
        for table, keycode, value in build_azerty_entries():
            arg = struct.pack("<BBH", table, keycode, value)
            try:
                fcntl.ioctl(fd, KDSKBENT, arg)
            except OSError as exc:
                print(
                    f"[tv98-set-azerty] Echec KDSKBENT (tbl={table}, kc={keycode}): {exc}",
                    file=sys.stderr,
                )
    finally:
        os.close(fd)
    return 0


def main() -> int:
    loadkeys = shutil.which("loadkeys")
    if loadkeys:
        res = subprocess.run([loadkeys, "fr"], check=False)
        if res.returncode == 0:
            return 0
    return apply_ioctl_azerty()


if __name__ == "__main__":
    raise SystemExit(main())
