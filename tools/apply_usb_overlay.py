#!/usr/bin/env python3
"""Cree un initrd-overlay.img (flux unique gzip cpio) auto-nettoyant sur TV98BOOT
pour appliquer la config AZERTY + compte `inova` au prochain boot Linux sans reflasher.

- Ne modifie jamais E:\\initrd.img (garde intact).
- Aucun mot de passe ni hash n'est inclus dans initrd-overlay.img.
- Auto-verifie le flux unique gzip cpio avant de modifier extlinux.conf.
"""
from __future__ import annotations

import argparse
import gzip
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

if [ -d /root/etc ] && [ ! -f /root/var/lib/tv98-apply-v2.done ]; then
    mount -t ext4 -o remount,rw none /root 2>/dev/null || true
    mkdir -p /root/usr/local/sbin /root/etc/systemd/system/multi-user.target.wants /root/etc/X11/xorg.conf.d /root/etc/default /root/var/lib /root/var/log

    LOG="/root/var/log/tv98-apply.log"
    {
        echo "[TV98-APPLY] Debut application AZERTY + inova"
        cat /tv98_apply/tv98-set-azerty.py > /root/usr/local/sbin/tv98-set-azerty.py
        echo "[TV98-APPLY] tv98-set-azerty.py rc=$?"
        cat /tv98_apply/tv98-console-azerty.service > /root/etc/systemd/system/tv98-console-azerty.service
        cat /tv98_apply/00-keyboard.conf > /root/etc/X11/xorg.conf.d/00-keyboard.conf
        cat /tv98_apply/keyboard > /root/etc/default/keyboard
        cat /tv98_apply/tv98-firstboot.sh > /root/usr/local/sbin/tv98-firstboot.sh
        echo "[TV98-APPLY] tv98-firstboot.sh rc=$?"
        cat /tv98_apply/tv98-firstboot.service > /root/etc/systemd/system/tv98-firstboot.service

        chroot /root /bin/chmod 0755 /usr/local/sbin/tv98-set-azerty.py /usr/local/sbin/tv98-firstboot.sh
        echo "[TV98-APPLY] chmod 755 rc=$?"
        chroot /root /bin/chmod 0644 /etc/systemd/system/tv98-console-azerty.service /etc/X11/xorg.conf.d/00-keyboard.conf /etc/default/keyboard /etc/systemd/system/tv98-firstboot.service
        chroot /root /bin/rm -f /var/lib/tv98-firstboot.done
        echo "[TV98-APPLY] rm firstboot.done rc=$?"
        chroot /root /bin/ln -sf /etc/systemd/system/tv98-console-azerty.service /etc/systemd/system/multi-user.target.wants/tv98-console-azerty.service
        chroot /root /bin/ln -sf /etc/systemd/system/tv98-firstboot.service /etc/systemd/system/multi-user.target.wants/tv98-firstboot.service
        echo "[TV98-APPLY] symlinks rc=$?"
        : > /root/var/lib/tv98-apply-v2.done
        echo "[TV98-APPLY] TERMINE OK"
    } > "$LOG" 2>&1 || true

    if [ -c /dev/console ]; then
        echo "[TV98-APPLY] Config AZERTY + inova appliquee sur /root." > /dev/console 2>/dev/null || true
    fi
    sync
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


def build_merged_cpio(orig_cpio: bytes) -> tuple[bytes, dict[str, tuple[int, int]]]:
    extra_entries: list[tuple[str, int, bytes]] = [
        ("tv98_apply", 0o040755, b""),
        ("tv98_apply/tv98-set-azerty.py", 0o100755, _read_lf(REPO_ROOT / "linux/scripts/tv98-set-azerty.py")),
        ("tv98_apply/tv98-console-azerty.service", 0o100644, _read_lf(REPO_ROOT / "linux/config/systemd/tv98-console-azerty.service")),
        ("tv98_apply/00-keyboard.conf", 0o100644, _read_lf(REPO_ROOT / "linux/config/xorg/00-keyboard.conf")),
        ("tv98_apply/keyboard", 0o100644, KEYBOARD_DEFAULT.encode("utf-8")),
        ("tv98_apply/tv98-firstboot.sh", 0o100755, _read_lf(REPO_ROOT / "linux/scripts/tv98-firstboot.sh")),
        ("tv98_apply/tv98-firstboot.service", 0o100644, _read_lf(REPO_ROOT / "linux/config/systemd/tv98-firstboot.service")),
        ("scripts/init-bottom/tv98-apply", 0o100755, INIT_BOTTOM_APPLY.encode("utf-8")),
    ]
    order_bytes = INIT_BOTTOM_ORDER.encode("utf-8")

    expected: dict[str, tuple[int, int]] = {"scripts/init-bottom/ORDER": (0o100644, len(order_bytes))}
    for name, mode, data in extra_entries:
        if b"\r" in data:
            raise ValueError(f"CR (\\r) detecte dans {name}")
        expected[name] = (mode, len(data))

    out_chunks: list[bytes] = []
    pos = 0
    replaced_order = False
    max_ino = 0
    saw_trailer = False

    while pos + 110 <= len(orig_cpio):
        hdr = orig_cpio[pos : pos + 110]
        if hdr[:6] != b"070701":
            raise ValueError(f"En-tete cpio invalide dans initrd.img a l'offset {pos}")
        ino = int(hdr[6:14], 16)
        if ino > max_ino:
            max_ino = ino
        filesize = int(hdr[54:62], 16)
        namesize = int(hdr[94:102], 16)
        name = orig_cpio[pos + 110 : pos + 110 + namesize - 1].decode("utf-8", "surrogateescape")
        data_start = (pos + 110 + namesize + 3) & ~3
        next_pos = (data_start + filesize + 3) & ~3

        if name == "TRAILER!!!":
            saw_trailer = True
            break

        if name == "scripts/init-bottom/ORDER":
            out_chunks.append(_cpio_entry(ino, name, 0o100644, order_bytes))
            replaced_order = True
        elif name not in expected:
            out_chunks.append(orig_cpio[pos:next_pos])

        pos = next_pos

    if not saw_trailer:
        raise ValueError("initrd.img original sans TRAILER!!!")

    next_ino = max_ino + 100
    if not replaced_order:
        out_chunks.append(_cpio_entry(next_ino, "scripts/init-bottom/ORDER", 0o100644, order_bytes))
        next_ino += 1

    for name, mode, data in extra_entries:
        out_chunks.append(_cpio_entry(next_ino, name, mode, data))
        next_ino += 1

    out_chunks.append(_cpio_entry(0, "TRAILER!!!", 0, b""))
    raw = b"".join(out_chunks)
    rem512 = len(raw) % 512
    if rem512:
        raw += b"\x00" * (512 - rem512)
    return raw, expected


def verify_single_stream_initrd(path: Path, expected: dict[str, tuple[int, int]]) -> None:
    raw = gzip.decompress(path.read_bytes())
    pos = 0
    seen_counts: dict[str, int] = {}
    parsed: dict[str, tuple[int, bytes]] = {}
    saw_trailer = False

    while pos + 110 <= len(raw):
        hdr = raw[pos : pos + 110]
        if hdr[:6] != b"070701":
            raise AssertionError(f"En-tete cpio invalide a l'offset {pos}")
        mode = int(hdr[14:22], 16)
        filesize = int(hdr[54:62], 16)
        namesize = int(hdr[94:102], 16)
        name = raw[pos + 110 : pos + 110 + namesize - 1].decode("utf-8", "surrogateescape")
        data_start = (pos + 110 + namesize + 3) & ~3
        filedata = raw[data_start : data_start + filesize]
        pos = (data_start + filesize + 3) & ~3
        if name == "TRAILER!!!":
            saw_trailer = True
            break
        seen_counts[name] = seen_counts.get(name, 0) + 1
        if name in expected or name in ("init", "scripts/init-bottom/udev"):
            parsed[name] = (mode, filedata)

    if not saw_trailer:
        raise AssertionError("TRAILER!!! manquant dans initrd-overlay.img")
    if "init" not in parsed or "scripts/init-bottom/udev" not in parsed:
        raise AssertionError("init ou scripts/init-bottom/udev manquant dans initrd-overlay.img")
    if seen_counts.get("scripts/init-bottom/ORDER", 0) != 1:
        raise AssertionError(f"scripts/init-bottom/ORDER present {seen_counts.get('scripts/init-bottom/ORDER', 0)} fois (attendu: 1)")
    if b"/scripts/init-bottom/tv98-apply" not in parsed["scripts/init-bottom/ORDER"][1]:
        raise AssertionError("scripts/init-bottom/ORDER ne reference pas tv98-apply")

    for name, (exp_mode, exp_len) in expected.items():
        if name not in parsed:
            raise AssertionError(f"Entree manquante: {name}")
        got_mode, got_data = parsed[name]
        if got_mode != exp_mode:
            raise AssertionError(f"Mode incorrect pour {name}: {oct(got_mode)} != {oct(exp_mode)}")
        if len(got_data) != exp_len:
            raise AssertionError(f"Taille incorrecte pour {name}: {len(got_data)} != {exp_len}")
        if b"\r" in got_data:
            raise AssertionError(f"CR (\\r) detecte dans {name}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Genere initrd-overlay.img (flux unique) sur TV98BOOT.")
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

    orig_cpio = gzip.decompress(orig_initrd.read_bytes())
    merged_cpio, expected = build_merged_cpio(orig_cpio)
    merged_gz = gzip.compress(merged_cpio, compresslevel=1, mtime=0)

    overlay_initrd.write_bytes(merged_gz)
    verify_single_stream_initrd(overlay_initrd, expected)

    conf_text = extlinux_conf.read_text(encoding="utf-8").replace("\r\n", "\n")
    if "INITRD /initrd-overlay.img" not in conf_text:
        if "INITRD /initrd.img" not in conf_text:
            raise ValueError("Ligne 'INITRD /initrd.img' introuvable dans extlinux.conf")
        conf_text = conf_text.replace("INITRD /initrd.img", "INITRD /initrd-overlay.img", 1)
    if "root=LABEL=TV98ROOT ro " in conf_text:
        conf_text = conf_text.replace("root=LABEL=TV98ROOT ro ", "root=LABEL=TV98ROOT rw ", 1)
    extlinux_conf.write_bytes(conf_text.encode("utf-8"))

    print(f"OK : {overlay_initrd} cree (flux unique gzip, {overlay_initrd.stat().st_size} octets)")
    print(f"OK : {extlinux_conf} configure temporairement en /initrd-overlay.img + rw (auto-restaure au 1er boot)")
    print("VERIFICATION OK : flux unique gzip cpio valide, ORDER unique, toutes les entrees presentes.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
