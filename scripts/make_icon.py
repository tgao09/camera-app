#!/usr/bin/env python3
"""Draws the app icon: a dark square with a white ring. Run from the repository root."""
import json
import math
import pathlib
import struct
import zlib

SIZE, OUTER, INNER = 1024, 330, 262
BACKGROUND, RING = (20, 20, 22), (255, 255, 255)


def row(y):
    out = bytearray([0])  # PNG filter type: none
    for x in range(SIZE):
        r = math.hypot(x + 0.5 - SIZE / 2, y + 0.5 - SIZE / 2)
        cover = min(max(OUTER - r + 0.5, 0), 1) * min(max(r - INNER + 0.5, 0), 1)
        out += bytes(round(b + (f - b) * cover) for b, f in zip(BACKGROUND, RING))
    return bytes(out)


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


assets = pathlib.Path("App/Resources/Assets.xcassets")
icon = assets / "AppIcon.appiconset"
icon.mkdir(parents=True, exist_ok=True)
info = {"author": "xcode", "version": 1}
# No alpha channel: iOS rejects a transparent icon.
(icon / "AppIcon.png").write_bytes(
    b"\x89PNG\r\n\x1a\n"
    + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
    + chunk(b"IDAT", zlib.compress(b"".join(row(y) for y in range(SIZE)), 9))
    + chunk(b"IEND", b"")
)
(icon / "Contents.json").write_text(json.dumps({
    "images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
    "info": info,
}, indent=2) + "\n")
(assets / "Contents.json").write_text(json.dumps({"info": info}, indent=2) + "\n")
