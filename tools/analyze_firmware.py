#!/usr/bin/env python3
"""Analyse statique (lecture seule) de preboot-clean.img, boot0, boot.img et vbmeta.img."""
import pathlib
import struct
import sys

BACKUP_DIR = pathlib.Path(r"D:\CODAGE\reboot_my_tv\backups\tv98_stock")
OUT_DIR = pathlib.Path(r"D:\CODAGE\reboot_my_tv\scratch_re")
OUT_DIR.mkdir(parents=True, exist_ok=True)


def scan_magics(data: bytes, label: str) -> None:
    print(f"\n=== SCAN MAGICS: {label} ({len(data)} bytes) ===")
    magics = [
        (b"eGON.BT0", "Allwinner SPL (eGON.BT0 - NON Secure Boot)"),
        (b"eGON.BT1", "Allwinner boot1 (eGON.BT1)"),
        (b"TOC0.GLH", "Allwinner TOC0 (Secure Boot!)"),
        (b"\x00\x98\x11\x89", "Allwinner TOC1 / boot_package (0x89119800 LE)"),
        (b"uboot", "TOC1 item 'uboot'"),
        (b"monitor", "TOC1 item 'monitor' (BL31)"),
        (b"optee", "TOC1 item 'optee'"),
        (b"scp", "TOC1 item 'scp'"),
        (b"dtb", "TOC1 item 'dtb'"),
        (b"EFI PART", "GPT Header"),
        (b"\xd0\x0d\xfe\xed", "FDT / DTB magic"),
        (b"ANDROID!", "Android boot image"),
        (b"AVB0", "AVB vbmeta magic"),
        (b"U-Boot 2018.05", "U-Boot version banner"),
    ]
    for pat, desc in magics:
        pos = 0
        hits = []
        while True:
            idx = data.find(pat, pos)
            if idx == -1:
                break
            hits.append(idx)
            pos = idx + 1
            if len(hits) >= 8:
                break
        if hits:
            hex_hits = ", ".join(f"0x{h:X} (sector {h // 512})" for h in hits)
            print(f"  {desc:48s}: {hex_hits}")


def parse_egon_bt0(data: bytes, offset: int) -> None:
    print(f"\n=== PARSE eGON.BT0 @ 0x{offset:X} ===")
    hdr = data[offset : offset + 0x60]
    jump_ins, magic, checksum, length, pub_head_size = struct.unpack("<I8sIII", hdr[:24])
    print(f"  jump_ins      : 0x{jump_ins:08X}")
    print(f"  magic         : {magic!r}")
    print(f"  checksum      : 0x{checksum:08X}")
    print(f"  length        : {length} bytes (0x{length:X})")
    print(f"  pub_head_size : {pub_head_size}")
    # Check DRAM para block (standard sunxi boot0_file_head_t: dram_para starts around offset 0x38 or 0x30)
    # Dump first 128 bytes as 32-bit words for exact inspection
    words = struct.unpack("<32I", data[offset : offset + 128])
    for i in range(0, 32, 4):
        print(f"  +0x{i*4:02X}: " + " ".join(f"0x{w:08X}" for w in words[i : i + 4]))


def parse_toc1(data: bytes, offset: int, tag: str) -> None:
    print(f"\n=== PARSE TOC1 / boot_package @ 0x{offset:X} ({tag}) ===")
    # struct sbrom_toc1_head_info (64 bytes):
    # char name[16]; u32 magic (0x89119800); u32 add_sum; u32 serial_num; u32 status;
    # u32 items_nr; u32 valid_len; u32 version_main; u32 version_sub; u32 reserved[3]; u32 end (0x3b45494d)
    hdr = data[offset : offset + 64]
    name = hdr[:16].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    magic, add_sum, serial_num, status, items_nr, valid_len, vmain, vsub = struct.unpack("<8I", hdr[16:48])
    end_magic = struct.unpack("<I", hdr[60:64])[0]
    print(f"  name       : {name!r}")
    print(f"  magic      : 0x{magic:08X} | end: 0x{end_magic:08X}")
    print(f"  add_sum    : 0x{add_sum:08X} | valid_len: {valid_len} bytes (0x{valid_len:X})")
    print(f"  items_nr   : {items_nr} | version: {vmain}.{vsub}")

    # struct sbrom_toc1_item_info (368 bytes each in Allwinner BSP!):
    # Let's detect item stride automatically (usually 368 bytes = 0x170: name[64], data_offset, data_len, encrypt, type, run_addr, index, reserved[69])
    stride = 0x170
    for i in range(min(items_nr, 16)):
        item_off = offset + 64 + i * stride
        item = data[item_off : item_off + stride]
        iname = item[:64].split(b"\x00", 1)[0].decode("ascii", errors="replace")
        data_offset, data_len, encrypt, itype, run_addr, idx = struct.unpack("<6I", item[64:88])
        abs_off = offset + data_offset
        print(
            f"  [{i}] name={iname:16s} off=+0x{data_offset:07X} (abs 0x{abs_off:07X}) "
            f"len={data_len:9d} (0x{data_len:X}) run_addr=0x{run_addr:08X} type={itype} enc={encrypt}"
        )
        # Extract each TOC1 item from the primary copy for Ghidra analysis!
        if tag == "copy1" and data_len > 0 and abs_off + data_len <= len(data):
            safe_name = "".join(c if c.isalnum() or c in "-_." else "_" for c in iname) or f"item_{i}"
            out_file = OUT_DIR / f"toc1_{i}_{safe_name}_0x{run_addr:08X}.bin"
            out_file.write_bytes(data[abs_off : abs_off + data_len])
            print(f"      -> extrait vers {out_file.name}")


def parse_boot_img(path: pathlib.Path) -> None:
    print(f"\n=== PARSE ANDROID BOOT IMAGE: {path.name} ===")
    d = path.read_bytes()
    if d[:8] != b"ANDROID!":
        print("  Pas un header ANDROID! standard.")
        return
    (
        kernel_size,
        kernel_addr,
        ramdisk_size,
        ramdisk_addr,
        second_size,
        second_addr,
        tags_addr,
        page_size,
        header_version,
        os_version,
    ) = struct.unpack("<10I", d[8:48])
    name = d[48:64].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    cmdline = d[64:576].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    print(f"  header_version : {header_version} | page_size: {page_size}")
    print(f"  kernel_size    : {kernel_size} (addr 0x{kernel_addr:08X})")
    print(f"  ramdisk_size   : {ramdisk_size} (addr 0x{ramdisk_addr:08X})")
    print(f"  second_size    : {second_size} | tags_addr: 0x{tags_addr:08X}")
    print(f"  name           : {name!r}")
    print(f"  cmdline        : {cmdline!r}")
    # Check AVB footer at end of partition (last 64 bytes: 'AVBf')
    avb_idx = d.rfind(b"AVBf")
    if avb_idx != -1:
        print(f"  AVB Footer     : FOUND at 0x{avb_idx:X} (offset from end: -{len(d)-avb_idx})")
    else:
        print("  AVB Footer     : ABSENT")
    # Check kernel compression magic at page_size
    kmagic = d[page_size : page_size + 16]
    print(f"  Kernel magic   : {kmagic.hex()} ({kmagic[:8]!r})")


def parse_vbmeta(path: pathlib.Path) -> None:
    print(f"\n=== PARSE VBMETA: {path.name} ===")
    d = path.read_bytes()
    if d[:4] != b"AVB0":
        print(f"  Pas AVB0 (magic={d[:8]!r})")
        return
    (
        req_maj,
        req_min,
        auth_size,
        aux_size,
        algo_type,
        hash_off,
        hash_size,
        sig_off,
        sig_size,
        pk_off,
        pk_size,
        pk_meta_off,
        pk_meta_size,
        desc_off,
        desc_size,
        rollback_idx,
        flags,
    ) = struct.unpack(">IIQQIQQQQQQQQQQQI", d[4:128])
    release_str = d[128:176].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    algos = {0: "NONE", 1: "SHA256_RSA2048", 2: "SHA256_RSA4096", 3: "SHA256_RSA8192", 4: "SHA512_RSA2048", 5: "SHA512_RSA4096", 6: "SHA512_RSA8192"}
    print(f"  AVB version    : {req_maj}.{req_min} | release: {release_str!r}")
    print(f"  algorithm      : {algo_type} ({algos.get(algo_type, 'UNKNOWN')})")
    print(f"  flags          : 0x{flags:08X} (bit0=HASHTREE_DISABLED, bit1=VERIFICATION_DISABLED)")
    print(f"  rollback_index : {rollback_idx} | pubkey_size: {pk_size} | desc_size: {desc_size}")


def main() -> int:
    preboot = (BACKUP_DIR / "tv98-preboot-clean.img").read_bytes()
    boot0 = (BACKUP_DIR / "tv98-boot0.img").read_bytes()

    scan_magics(boot0, "tv98-boot0.img (mmcblk0boot0)")
    scan_magics(preboot, "tv98-preboot-clean.img (mmcblk0 0..36MiB)")

    for label, buf in [("boot0", boot0), ("preboot", preboot)]:
        pos = buf.find(b"eGON.BT0")
        if pos != -1:
            parse_egon_bt0(buf, pos - 4)

    # Find all TOC1 / boot_package headers (magic 0x89119800 at +16 of 64-byte header)
    pos = 0
    idx = 0
    while True:
        hit = preboot.find(b"\x00\x98\x11\x89", pos)
        if hit == -1:
            break
        if hit >= 16:
            hdr_off = hit - 16
            end_m = struct.unpack("<I", preboot[hdr_off + 60 : hdr_off + 64])[0]
            if end_m == 0x3B45494D:
                idx += 1
                parse_toc1(preboot, hdr_off, f"copy{idx}")
        pos = hit + 4

    parse_boot_img(BACKUP_DIR / "tv98-boot.img")
    parse_boot_img(BACKUP_DIR / "tv98-recovery.img")
    parse_vbmeta(BACKUP_DIR / "tv98-vbmeta.img")
    parse_vbmeta(BACKUP_DIR / "tv98-vbmeta_system.img")
    parse_vbmeta(BACKUP_DIR / "tv98-vbmeta_vendor.img")
    return 0


if __name__ == "__main__":
    sys.exit(main())
