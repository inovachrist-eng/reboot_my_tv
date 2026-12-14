#!/usr/bin/env python3
"""Cree un initrd-overlay.img auto-nettoyant sur TV98BOOT (ex: E:\\) pour appliquer
la config AZERTY + compte `inova` au prochain boot Linux sans reflasher la cle USB.

- Ne modifie jamais E:\\initrd.img (garde intact).
- Aucun mot de passe ni hash n'est inclus dans initrd-overlay.img.
- Auto-verifie les 2 flux gzip concatenees avant de modifier extlinux.conf.
"""
from __future__ import annotations

import argparse
import gzip
import zlib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

KEYBOARD_DEFAULT = (
    'XKBMODEL="pc105"\n'
    'XKBLAYOUT="fr"\n'
    'XKBVARIANT="latin9"\n'
    'XKBOPTIONS=""\n'
    'BACKSPACE="guess"\n'
)

INIT_BOTTOM_APPLY = """#!/bin/sh
PREREQ="udev"
prereqs() { echo "$PREREQ"; }
case "${1:-}" in prereqs) prereqs; exit 0 ;; esac

if [ -d /root/etc ] && [ ! -f /root/var/lib/tv98-apply-v1.done ]; then
    mount -o remount,rw /root || exit 0
    mkdir -p /root/usr/local/sbin /root/etc/systemd/system/multi-user.target.wants /root/etc/X11/xorg.conf.d /root/etc/default /root/var/lib

    cat /tv98_apply/tv98-set-azerty.py > /root/usr/local/sbin/tv98-set-azerty.py
    cat /tv98_apply/tv98-console-azerty.service > /root/etc/systemd/system/tv98-console-azerty.service
    cat /tv98_apply/00-keyboard.conf > /root/etc/X11/xorg.conf.d/00-keyboard.conf
    cat /tv98_apply/keyboard > /root/etc/default/keyboard
    cat /tv98_apply/tv98-firstboot.sh > /root/usr/local/sbin/tv98-firstboot.sh
    cat /tv98_apply/tv98-firstboot.service > /root/etc/systemd/system/tv98-firstboot.service

    chroot /root /bin/chmod 0755 /usr/local/sbin/tv98-set-azerty.py /usr/local/sbin/tv98-firstboot.sh
    chroot /root /bin/chmod 0644 /etc/systemd/system/tv98-console-azerty.service /etc/X11/xorg.conf.d/00-keyboard.conf /etc/default/keyboard /etc/systemd/system/tv98-firstboot.service
    chroot /root /bin/rm -f /var/lib/tv98-firstboot.done
    chroot /root /bin/ln -sf /etc/systemd/system/tv98-console-azerty.service /etc/systemd/system/multi-user.target.wants/tv98-console-azerty.service
    chroot /root /bin/ln -sf /etc/systemd/system/tv98-firstboot.service /etc/systemd/system/multi-user.target.wants/tv98-firstboot.service
    : > /root/var/lib/tv98-apply-v1.done
    sync
    mount -o remount,ro /root || true
fi
exit 0
"""

INIT_BOTTOM_ORDER = """/scripts/init-bottom/udev "$@"
[ -e /conf/param.conf ] && . /conf/param.conf
/scripts/init-bottom/tv98-apply "$@"
[ -e /conf/param.conf ] && . /conf/param.conf
"""


def _read_lf(path: Path) -> bytes:
    return path.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n")


def _pad4(n: int) -> bytes:
    rem = n % 4
    return b"\x00" * (0 if rem == 0 else 4 - rem)


def _cpio_entry(ino: int, name: str, mode: int, data: bytes) -> bytes:
    name_b = name.encode("utf-8") + b"\x00"
    nlink = 2 if (mode & 0o170000) == 0o040000 else 1
    hdr = (
        f"070701"
        f"{ino:08X}"
        f"{mode:08X}"
        f"{0:08X}"
        f"{0:08X}"
        f"{nlink:08X}"
        f"{0:08X}"
        f"{len(data):08X}"
        f"{0:08X}"
        f"{0:08X}"
        f"{0:08X}"
        f"{0:08X}"
        f"{len(name_b):08X}"
        f"{0:08X}"
    ).encode("ascii")
    out = hdr + name_b + _pad4(len(hdr) + len(name_b))
    if data:
        out += data + _pad4(len(data))
    return out


def build_overlay_cpio() -> tuple[bytes, dict[str, tuple[int, int]]]:
    entries: list[tuple[str, int, bytes]] = [
        ("tv98_apply", 0o040755, b""),
        ("tv98_apply/tv98-set-azerty.py", 0o100755, _read_lf(REPO_ROOT / "linux/scripts/tv98-set-azerty.py")),
        ("tv98_apply/tv98-console-azerty.service", 0o100644, _read_lf(REPO_ROOT / "linux/config/systemd/tv98-console-azerty.service")),
        ("tv98_apply/00-keyboard.conf", 0o100644, _read_lf(REPO_ROOT / "linux/config/xorg/00-keyboard.conf")),
        ("tv98_apply/keyboard", 0o100644, KEYBOARD_DEFAULT.encode("utf-8")),
        ("tv98_apply/tv98-firstboot.sh", 0o100755, _read_lf(REPO_ROOT / "linux/scripts/tv98-firstboot.sh")),
        ("tv98_apply/tv98-firstboot.service", 0o100644, _read_lf(REPO_ROOT / "linux/config/systemd/tv98-firstboot.service")),
        ("scripts", 0o040755, b""),
        ("scripts/init-bottom", 0o040755, b""),
        ("scripts/init-bottom/tv98-apply", 0o100755, INIT_BOTTOM_APPLY.encode("utf-8")),
        ("scripts/init-bottom/ORDER", 0o100644, INIT_BOTTOM_ORDER.encode("utf-8")),
    ]

    expected: dict[str, tuple[int, int]] = {}
    chunks: list[bytes] = []
    for idx, (name, mode, data) in enumerate(entries, start=1001):
        if b"\r" in data:
            raise ValueError(f"CR (\\r) detecte dans {name}")
        chunks.append(_cpio_entry(idx, name, mode, data))
        expected[name] = (mode, len(data))

    chunks.append(_cpio_entry(0, "TRAILER!!!", 0, b""))
    raw = b"".join(chunks)
    # Aligner la fin de l'archive sur 512 octets (standard cpio)
    rem512 = len(raw) % 512
    if rem512:
        raw += b"\x00" * (512 - rem512)
    return raw, expected


def _parse_cpio(data: bytes) -> tuple[dict[str, tuple[int, bytes]], bool]:
    pos = 0
    parsed: dict[str, tuple[int, bytes]] = {}
    saw_trailer = False
    while pos + 110 <= len(data):
        hdr = data[pos : pos + 110]
        if hdr[:6] != b"070701":
            raise ValueError(f"En-tete cpio invalide a l'offset {pos}: {hdr[:6]!r}")
        mode = int(hdr[14:22], 16)
        filesize = int(hdr[54:62], 16)
        namesize = int(hdr[94:102], 16)
        name = data[pos + 110 : pos + 110 + namesize - 1].decode("utf-8")
        data_start = (pos + 110 + namesize + 3) & ~3
        filedata = data[data_start : data_start + filesize]
        pos = (data_start + filesize + 3) & ~3
        if name == "TRAILER!!!":
            saw_trailer = True
            break
        parsed[name] = (mode, filedata)
    return parsed, saw_trailer


def verify_concatenated_initrd(path: Path, expected_overlay: dict[str, tuple[int, int]]) -> None:
    blob = path.read_bytes()

    # Flux 1 : initrd.img Debian original
    d1 = zlib.decompressobj(16 + zlib.MAX_WBITS)
    stream1 = d1.decompress(blob) + d1.flush()
    parsed1, trailer1 = _parse_cpio(stream1)
    if not trailer1 or "init" not in parsed1 or "scripts/init-bottom/udev" not in parsed1:
        raise AssertionError("Flux 1 (initrd original) invalide ou incomplet.")

    # Sauter le padding NUL entre les deux flux gzip
    rest = d1.unused_data.lstrip(b"\x00")
    if not rest.startswith(b"\x1f\x8b"):
        raise AssertionError("Flux 2 (overlay gzip) introuvable apres le flux 1.")

    # Flux 2 : notre overlay AZERTY + firstboot
    d2 = zlib.decompressobj(16 + zlib.MAX_WBITS)
    stream2 = d2.decompress(rest) + d2.flush()
    parsed2, trailer2 = _parse_cpio(stream2)
    if not trailer2:
        raise AssertionError("Flux 2 sans TRAILER!!!.")

    for name, (exp_mode, exp_len) in expected_overlay.items():
        if name not in parsed2:
            raise AssertionError(f"Entree manquante dans flux 2: {name}")
        got_mode, got_data = parsed2[name]
        if got_mode != exp_mode:
            raise AssertionError(f"Mode incorrect pour {name}: {oct(got_mode)} != {oct(exp_mode)}")
        if len(got_data) != exp_len:
            raise AssertionError(f"Taille incorrecte pour {name}: {len(got_data)} != {exp_len}")
        if b"\r" in got_data:
            raise AssertionError(f"CR (\\r) detecte dans {name}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Genere initrd-overlay.img sur TV98BOOT.")
    parser.add_argument("--boot-dir", default="E:\\", help="Racine de la partition FAT32 TV98BOOT (defaut: E:\\)")
    args = parser.parse_args()

    boot_dir = Path(args.boot_dir)
    orig_initrd = boot_dir / "initrd.img"
    overlay_initrd = boot_dir / "initrd-overlay.img"
    extlinux_conf = boot_dir / "extlinux" / "extlinux.conf"

    if not orig_initrd.is_file():
        raise FileNotFoundError(f"Introuvable : {orig_initrd}")
    if not extlinux_conf.is_file():
        raise FileNotFoundError(f"Introuvable : {extlinux_conf}")

    orig_bytes = orig_initrd.read_bytes()
    overlay_cpio, expected = build_overlay_cpio()
    overlay_gz = gzip.compress(overlay_cpio, compresslevel=9, mtime=0)
    pad = _pad4(len(orig_bytes))

    overlay_initrd.write_bytes(orig_bytes + pad + overlay_gz)
    verify_concatenated_initrd(overlay_initrd, expected)

    conf_text = extlinux_conf.read_text(encoding="utf-8").replace("\r\n", "\n")
    if "INITRD /initrd-overlay.img" not in conf_text:
        if "INITRD /initrd.img" not in conf_text:
            raise ValueError("Ligne 'INITRD /initrd.img' introuvable dans extlinux.conf")
        conf_text = conf_text.replace("INITRD /initrd.img", "INITRD /initrd-overlay.img", 1)
        extlinux_conf.write_bytes(conf_text.encode("utf-8"))

    print(f"OK : {overlay_initrd} cree ({len(orig_bytes)} + {len(pad)} + {len(overlay_gz)} = {overlay_initrd.stat().st_size} octets)")
    print(f"OK : {extlinux_conf} pointe temporairement vers /initrd-overlay.img (auto-restaure au 1er boot)")
    print("VERIFICATION OK : 2 flux gzip concatenees et toutes les entrees cpio valides.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
