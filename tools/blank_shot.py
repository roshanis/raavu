#!/usr/bin/env python3
"""Exit 0 if a Simulator screenshot is blank (the app had not drawn yet), 1 if it shows something.

A screenshot taken before the app's first frame is one flat colour with the Dynamic Island on top
(07 light in screenshots run 657). Below the top 8 % of the picture a blank shot has at most a few
colours; any screen of the app has text, so many. Standard library only: it runs on the macOS runner
with the system Python. Reads 8-bit, non-interlaced RGB or RGBA PNGs, as `simctl io screenshot` writes.

    python3 tools/blank_shot.py shot.png && echo blank
"""

import struct
import sys
import zlib

MAX_BLANK_COLOURS = 4


def _pixels(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat = 8, b""
    width = height = channels = None
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, colour, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or colour not in (2, 6) or interlace:
                raise ValueError("unsupported PNG")
            channels = 3 if colour == 2 else 4
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
        pos += 12 + length
    raw = zlib.decompress(idat)
    stride = width * channels
    return width, height, channels, _rows(raw, height, stride, channels)


def _rows(raw, height, stride, channels):
    """Each row's bytes, top to bottom, unfiltered one at a time (so a busy screen stops early)."""
    prev = bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            a = line[i - channels] if i >= channels else 0
            b = prev[i]
            c = prev[i - channels] if i >= channels else 0
            if kind == 1:
                line[i] = (line[i] + a) & 255
            elif kind == 2:
                line[i] = (line[i] + b) & 255
            elif kind == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        yield bytes(line)
        prev = line


def is_blank(path):
    width, height, channels, rows = _pixels(path)
    colours = set()
    for y, row in enumerate(rows):
        if y < height * 8 // 100 or y % 7:
            continue
        for x in range(0, width, 7):
            colours.add(row[x * channels:x * channels + 3])
            if len(colours) > MAX_BLANK_COLOURS:
                return False
    return True


if __name__ == "__main__":
    sys.exit(0 if is_blank(sys.argv[1]) else 1)
