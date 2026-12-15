#!/usr/bin/env python3
"""Adapte le DTS decompile d'Armbian sun50i-h618-orangepi-zero2w.dtb (6.12.58)
pour la TV Box TV98 (Allwinner H616, 2 Gio RAM, BL31+OPTEE, AC200, DE33 HDMI, Mali-G31).

Usage :
  python3 tools/patch_sunxi64_dtb.py --in /tmp/base.dts --out /tmp/tv98-sunxi64.dts
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path


def find_node_span(text: str, node_name: str, start_pos: int = 0) -> tuple[int, int, int]:
    """Trouve un bloc `<node_name> { ... };` et renvoie (header_start, brace_open, brace_close)."""
    pat = re.compile(rf"(^|\n)([ \t]*{re.escape(node_name)}\s*\{{)", re.MULTILINE)
    m = pat.search(text, start_pos)
    if not m:
        raise ValueError(f"Noeud DTS introuvable : {node_name}")
    header_start = m.start(2)
    brace_open = text.index("{", header_start)
    depth = 0
    i = brace_open
    n = len(text)
    in_str = False
    while i < n:
        ch = text[i]
        if ch == '"' and (i == 0 or text[i - 1] != "\\"):
            in_str = not in_str
        elif not in_str:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return header_start, brace_open, i
        i += 1
    raise ValueError(f"Accolade non fermee pour le noeud : {node_name}")


def set_node_status(text: str, node_name: str, new_status: str) -> str:
    _, bo, bc = find_node_span(text, node_name)
    body = text[bo + 1 : bc]
    # Ne modifier que le status direct du noeud (pas celui d'un sous-noeud)
    # On cherche un `status = "...";` au niveau racine du body (profondeur 0)
    depth = 0
    in_str = False
    i = 0
    n = len(body)
    top_spans: list[tuple[int, int]] = []
    seg_start = 0
    while i < n:
        ch = body[i]
        if ch == '"' and (i == 0 or body[i - 1] != "\\"):
            in_str = not in_str
        elif not in_str:
            if ch == "{":
                if depth == 0:
                    top_spans.append((seg_start, i))
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    seg_start = i + 1
        i += 1
    if depth == 0:
        top_spans.append((seg_start, n))

    status_re = re.compile(r'status\s*=\s*"[^"]*";')
    for s, e in top_spans:
        m = status_re.search(body, s, e)
        if m:
            new_body = body[: m.start()] + f'status = "{new_status}";' + body[m.end() :]
            return text[: bo + 1] + new_body + text[bc:]

    # Si aucune propriete status directe, l'inserer en debut de bloc (avant tout sous-noeud)
    new_body = f'\n\t\tstatus = "{new_status}";' + body
    return text[: bo + 1] + new_body + text[bc:]


def get_node_direct_status(text: str, node_name: str) -> str:
    _, bo, bc = find_node_span(text, node_name)
    body = text[bo + 1 : bc]
    depth = 0
    in_str = False
    buf: list[str] = []
    for i, ch in enumerate(body):
        if ch == '"' and (i == 0 or body[i - 1] != "\\"):
            in_str = not in_str
        elif not in_str:
            if ch == "{":
                depth += 1
                continue
            elif ch == "}":
                depth -= 1
                continue
        if depth == 0:
            buf.append(ch)
    top_text = "".join(buf)
    m = re.search(r'status\s*=\s*"([^"]*)";', top_text)
    return m.group(1) if m else "okay"


def get_node_phandle(text: str, node_name: str) -> str:
    _, bo, bc = find_node_span(text, node_name)
    body = text[bo + 1 : bc]
    depth = 0
    in_str = False
    buf: list[str] = []
    for i, ch in enumerate(body):
        if ch == '"' and (i == 0 or body[i - 1] != "\\"):
            in_str = not in_str
        elif not in_str:
            if ch == "{":
                depth += 1
                continue
            elif ch == "}":
                depth -= 1
                continue
        if depth == 0:
            buf.append(ch)
    m = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|\d+)>;", "".join(buf))
    if not m:
        raise ValueError(f"phandle introuvable dans {node_name}")
    return m.group(1)


def patch_dts(text: str) -> str:
    # 1. Modele TV98
    text, n_model = re.subn(
        r'model\s*=\s*"[^"]*";',
        'model = "TV98 Allwinner H616 Box (sunxi64)";',
        text,
        count=1,
    )
    assert n_model == 1, "Propriete model introuvable"

    # 2. Regions reserved-memory critiques TV98 (BL31 16 Mio @ 0x48000000 + OP-TEE 80 Mio @ 0xBB000000)
    _, r_bo, r_bc = find_node_span(text, "reserved-memory")
    r_body = text[r_bo + 1 : r_bc]
    add_rsv = ""
    if "bl31@48000000" not in r_body:
        add_rsv += (
            "\n\t\tbl31@48000000 {\n"
            "\t\t\treg = <0x00 0x48000000 0x00 0x1000000>;\n"
            "\t\t\tno-map;\n"
            "\t\t};\n"
        )
    if "sec-mem@bb000000" not in r_body:
        add_rsv += (
            "\n\t\tsec-mem@bb000000 {\n"
            "\t\t\treg = <0x00 0xbb000000 0x00 0x5000000>;\n"
            "\t\t\tno-map;\n"
            "\t\t};\n"
        )
    if add_rsv:
        text = text[:r_bc] + add_rsv + "\t" + text[r_bc:]

    # 3. Memoire 2 Gio @ 0x40000000
    if "memory@40000000" in text:
        _, m_bo, m_bc = find_node_span(text, "memory@40000000")
        new_mem = '\n\t\tdevice_type = "memory";\n\t\treg = <0x00 0x40000000 0x00 0x80000000>;\n\t'
        text = text[: m_bo + 1] + new_mem + text[m_bc:]
    else:
        _, root_bo, root_bc = find_node_span(text, "/")
        mem_node = (
            '\n\tmemory@40000000 {\n'
            '\t\tdevice_type = "memory";\n'
            '\t\treg = <0x00 0x40000000 0x00 0x80000000>;\n'
            '\t};\n'
        )
        text = text[:root_bc] + mem_node + text[root_bc:]

    # 4. Ports USB TV98 : desactiver musb OTG (usb@5100000), activer ehci0 (5101000) + ohci0 (5101400)
    text = set_node_status(text, "usb@5100000", "disabled")
    text = set_node_status(text, "usb@5101000", "okay")
    text = set_node_status(text, "usb@5101400", "okay")
    for usb_node in (
        "usb@5200000",
        "usb@5200400",
        "usb@5310000",
        "usb@5310400",
        "usb@5311000",
        "usb@5311400",
    ):
        text = set_node_status(text, usb_node, "okay")

    # Regulateur fixe PH8 (usb1-vbus TV98, always-on)
    pio_phandle = get_node_phandle(text, "pinctrl@300b000")
    if "tv98-usb1-vbus" not in text:
        _, root_bo, root_bc = find_node_span(text, "/")
        vbus_node = (
            "\n\ttv98-usb1-vbus {\n"
            '\t\tcompatible = "regulator-fixed";\n'
            '\t\tregulator-name = "tv98-usb1-vbus";\n'
            "\t\tregulator-min-microvolt = <0x4c4b40>;\n"
            "\t\tregulator-max-microvolt = <0x4c4b40>;\n"
            f"\t\tgpio = <{pio_phandle} 0x07 0x08 0x00>;\n"
            "\t\tenable-active-high;\n"
            "\t\tregulator-always-on;\n"
            "\t};\n"
        )
        text = text[:root_bc] + vbus_node + text[root_bc:]

    # 5. Activer GPU Mali-G31 MP2 (Panfrost)
    text = set_node_status(text, "gpu@1800000", "okay")

    # 5b. Plages de tension PMIC AXP313a adaptees a la TV98 DDR3 (ne JAMAIS forcer 1,10 V sur DDR3!)
    def set_regulator_range(dts: str, reg_node: str, min_hex: str, max_hex: str) -> str:
        _, bo, bc = find_node_span(dts, reg_node)
        body = dts[bo + 1 : bc]
        body, n1 = re.subn(r"regulator-min-microvolt\s*=\s*<[^>]*>;", f"regulator-min-microvolt = <{min_hex}>;", body, count=1)
        body, n2 = re.subn(r"regulator-max-microvolt\s*=\s*<[^>]*>;", f"regulator-max-microvolt = <{max_hex}>;", body, count=1)
        assert n1 == 1 and n2 == 1, f"Plage tension introuvable dans {reg_node}"
        return dts[: bo + 1] + body + dts[bc:]

    text = set_regulator_range(text, "dcdc1", "0x7a120", "0x33e140")  # 0.50 V .. 3.40 V (vdd-gpu-sys)
    text = set_regulator_range(text, "dcdc2", "0x7a120", "0x177fa0")  # 0.50 V .. 1.54 V (vdd-cpu)
    text = set_regulator_range(text, "dcdc3", "0x7a120", "0x1c1380")  # 0.50 V .. 1.84 V (vdd-dram DDR3 1.50 V)

    # 6. Wi-Fi SDIO pwrseq : PG18 (wlan_regon) + PG19 (chip_en TV98)
    _, w_bo, w_bc = find_node_span(text, "wifi-pwrseq")
    w_body = text[w_bo + 1 : w_bc]
    new_gpios = f"reset-gpios = <{pio_phandle} 0x06 0x12 0x01 {pio_phandle} 0x06 0x13 0x01>;"
    w_body_new, n_gpio = re.subn(r"reset-gpios\s*=\s*<[^>]*>;", new_gpios, w_body, count=1)
    assert n_gpio == 1, "reset-gpios introuvable dans wifi-pwrseq"
    text = text[: w_bo + 1] + w_body_new + text[w_bc:]

    # 6b. Liberer les broches eMMC (PC0/PC13/PC15/PC16) utilisees par SPI0/LEDs sur Orange Pi Zero 2W
    text = set_node_status(text, "spi@5010000", "disabled")
    text = set_node_status(text, "leds", "disabled")

    # Activer eMMC interne TV98 (mmc@4022000, 8-bit, 1.8V aldo1 + 3.3V dldo1, max 100 MHz)
    # Sur TV98, la banque PC (eMMC) fonctionne en 1.8V (aldo1), comme dans tv98-running.dtb.
    dldo1_phandle = get_node_phandle(text, "dldo1")
    aldo1_phandle = get_node_phandle(text, "aldo1")
    _, pio_bo, pio_bc = find_node_span(text, "pinctrl@300b000")
    pio_body = text[pio_bo + 1 : pio_bc]
    pio_body_new, n_vcc_pc = re.subn(
        r"vcc-pc-supply\s*=\s*<[^>]*>;",
        f"vcc-pc-supply = <{aldo1_phandle}>;",
        pio_body,
        count=1,
    )
    assert n_vcc_pc == 1, "vcc-pc-supply introuvable dans pinctrl@300b000"
    text = text[: pio_bo + 1] + pio_body_new + text[pio_bc:]

    text = set_node_status(text, "mmc@4022000", "okay")
    _, m2_bo, m2_bc = find_node_span(text, "mmc@4022000")
    m2_body = text[m2_bo + 1 : m2_bc]
    m2_body = re.sub(r"max-frequency\s*=\s*<[^>]*>;", "max-frequency = <0x5f5e100>;", m2_body, count=1)
    for rm_prop in ("cap-sd-highspeed;", "mmc-ddr-3_3v;", "cap-sdio-irq;"):
        m2_body = m2_body.replace(rm_prop, "")
    add_m2 = (
        f"\n\t\tvmmc-supply = <{dldo1_phandle}>;\n"
        f"\t\tvqmmc-supply = <{aldo1_phandle}>;\n"
        "\t\tbus-width = <0x08>;\n"
        "\t\tnon-removable;\n"
        "\t\tno-sd;\n"
        "\t\tno-sdio;\n"
        "\t\tmmc-ddr-1_8v;\n"
        "\t\tmmc-hs200-1_8v;\n\t"
    )
    text = text[: m2_bo + 1] + m2_body.rstrip() + add_m2 + text[m2_bc:]

    # 7. Assertions finales de coherence TV98
    for must_ok in (
        "display-engine",
        "hdmi@6000000",
        "i2c@5002c00",
        "ethernet@5030000",
        "mmc@4021000",
        "mmc@4022000",
        "gpu@1800000",
        "usb@5101000",
        "usb@5101400",
        "usb@5200000",
    ):
        st = get_node_direct_status(text, must_ok)
        assert st == "okay", f"Noeud {must_ok} n'est pas 'okay' (got: {st})"

    assert get_node_direct_status(text, "usb@5100000") == "disabled"
    assert get_node_direct_status(text, "spi@5010000") == "disabled"
    assert get_node_direct_status(text, "leds") == "disabled"
    assert "bl31@48000000" in text and "sec-mem@bb000000" in text
    assert "x-powers,ac200-ephy-sunxi" in text
    assert "tv98-usb1-vbus" in text
    _, d3_bo, d3_bc = find_node_span(text, "dcdc3")
    d3_body = text[d3_bo + 1 : d3_bc]
    assert "0x1c1380" in d3_body and "0x10c8e0" not in d3_body, "dcdc3 doit autoriser DDR3 (0x1c1380), pas 1.10 V!"
    return text


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch DTS Armbian sunxi64 pour TV98 H616.")
    parser.add_argument("--in", dest="in_path", required=True, help="Fichier DTS source (decompile)")
    parser.add_argument("--out", dest="out_path", required=True, help="Fichier DTS sortie patche")
    args = parser.parse_args()

    src = Path(args.in_path).read_text(encoding="utf-8")
    patched = patch_dts(src)
    Path(args.out_path).write_text(patched, encoding="utf-8", newline="\n")
    print(f"OK : DTS TV98 sunxi64 genere dans {args.out_path} ({len(patched)} octets)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
