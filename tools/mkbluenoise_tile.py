#!/usr/bin/env python3
# tools/mkbluenoise_tile.py — render core/bluenoise64.h (64x64 ranks) as a
# grayscale PNG: pixel value = rank * 255 / 4095. Deterministic (stdlib
# only, zlib level 9). Output: looks/assets/bluenoise64.png.
#
#   python3 tools/mkbluenoise_tile.py [header] [output]
import re, struct, sys, zlib

def main():
    hdr_path = sys.argv[1] if len(sys.argv) > 1 else "core/bluenoise64.h"
    out_path = sys.argv[2] if len(sys.argv) > 2 else "looks/assets/bluenoise64.png"
    body = open(hdr_path).read()
    ranks = [int(x) for x in re.findall(r"\d+", body[body.index("{") + 1:body.rindex("}")])]
    if len(ranks) != 4096 or sorted(ranks) != list(range(4096)):
        sys.exit("bluenoise64.h ranks are not a permutation of 0..4095")
    raw = b"".join(b"\x00" + bytes(round(r * 255 / 4095) for r in ranks[y * 64:(y + 1) * 64]) for y in range(64))
    def chunk(typ, data):
        return struct.pack(">I", len(data)) + typ + data + struct.pack(">I", zlib.crc32(typ + data) & 0xffffffff)
    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 64, 8, 0, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(raw, 9))
           + chunk(b"IEND", b""))
    with open(out_path, "wb") as f:
        f.write(png)

if __name__ == "__main__":
    main()
