#!/usr/bin/env python3
"""Genere stage2/trampoline/font8x16.h (ASCII 32..126, cellule 8x16) depuis Consolas.

Usage: python tools/gen_font_header.py
Le header genere est commite : la CI n'a pas besoin de Pillow ni de police.
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

FONT = r"C:\Windows\Fonts\consola.ttf"
OUT = Path(__file__).resolve().parent.parent / "stage2" / "trampoline" / "font8x16.h"

font = ImageFont.truetype(FONT, 14)
rows = []
for code in range(32, 127):
    img = Image.new("L", (8, 16), 0)
    ImageDraw.Draw(img).text((0, 0), chr(code), font=font, fill=255)
    glyph = []
    for y in range(16):
        byte = 0
        for x in range(8):
            if img.getpixel((x, y)) > 100:
                byte |= 0x80 >> x
        glyph.append(byte)
    rows.append((code, glyph))

lines = [
    "/* Genere par tools/gen_font_header.py - ASCII 32..126, 8x16, MSB = pixel gauche */",
    "#ifndef FONT8X16_H",
    "#define FONT8X16_H",
    "#include <stdint.h>",
    "static const uint8_t font8x16[95][16] = {",
]
for code, glyph in rows:
    lines.append("    {" + ",".join(f"0x{b:02X}" for b in glyph) + f"}}, /* {code} */")
lines += ["};", "#endif", ""]
OUT.write_text("\n".join(lines), encoding="ascii", newline="\n")
print(f"OK {OUT} ({len(rows)} glyphes)")
