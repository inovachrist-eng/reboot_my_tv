#!/usr/bin/env python3
"""Extrait les parametres materiels cles (DRAM, PMIC, GMAC, SDC0, USB) de tv98-running.dtb."""
import pathlib
import struct

DTB_PATH = pathlib.Path(r"D:\CODAGE\reboot_my_tv\backups\tv98_stock\tv98-running.dtb")


def parse_fdt(data: bytes):
    magic, totalsize, off_struct, off_strings, off_rsv, ver, comp, boot_cpu, sz_str, sz_struct = struct.unpack(
        ">10I", data[:40]
    )
    assert magic == 0xD00DFEED
    pos = off_struct
    stack = []
    out = {}
    while pos < off_struct + sz_struct:
        tok = struct.unpack(">I", data[pos : pos + 4])[0]
        pos += 4
        if tok == 1:
            end = data.find(b"\x00", pos)
            name = data[pos:end].decode("ascii", errors="replace")
            pos = (end + 4) & ~3
            stack.append(name)
        elif tok == 2:
            stack.pop()
        elif tok == 3:
            plen, nameoff = struct.unpack(">II", data[pos : pos + 8])
            pos += 8
            val = data[pos : pos + plen]
            pos = (pos + plen + 3) & ~3
            nend = data.find(b"\x00", off_strings + nameoff)
            pname = data[off_strings + nameoff : nend].decode("ascii", errors="replace")
            path = "/".join(stack)
            out.setdefault(path, {})[pname] = val
        elif tok == 9:
            break
    return out


def main():
    nodes = parse_fdt(DTB_PATH.read_bytes())
    keys = ["dram", "axp", "pmu", "power_sply", "gmac", "sdc0", "sdc2", "usbc0", "ehci", "memory", "box_start_os"]
    for path, props in sorted(nodes.items()):
        if any(k in path.lower() for k in keys):
            if "regulator" in path.lower() and not ("dcdc" in path.lower() or "aldo" in path.lower()):
                continue
            print(f"\n[{path}]")
            for k, v in props.items():
                if len(v) == 4:
                    u = struct.unpack(">I", v)[0]
                    print(f"  {k} = 0x{u:X} ({u})")
                elif len(v) == 8:
                    u1, u2 = struct.unpack(">II", v)
                    print(f"  {k} = <0x{u1:X} 0x{u2:X}>")
                elif 1 <= len(v) <= 96 and all(b == 0 or 32 <= b < 127 for b in v):
                    print(f"  {k} = {v.rstrip(b'\\x00').decode('ascii', errors='replace')!r}")


if __name__ == "__main__":
    main()
