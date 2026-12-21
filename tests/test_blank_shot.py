"""tools/blank_shot.py: a Simulator screenshot taken before the app's first frame is caught and retaken.

Codex (PR 189): 07 light in screenshots run 657 was blank; 15 night light was too. The pictures here are
made in the test (standard library PNG writer, every row filter the format has), never real screenshots.
"""

import struct
import subprocess
import sys
import zlib
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import blank_shot  # noqa: E402


def _paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return a if pa <= pb and pa <= pc else b if pb <= pc else c


def _png(path, pixels, channels=4, filters=(0,)):
    """Write rows of (r, g, b[, a]) tuples, row y filtered with filters[y % len(filters)]."""
    height, width = len(pixels), len(pixels[0])
    raw, prev = b"", bytes(width * channels)
    for y, row in enumerate(pixels):
        line = bytes(v for px in row for v in px[:channels])
        kind = filters[y % len(filters)]
        out = bytearray()
        for i, v in enumerate(line):
            a = line[i - channels] if i >= channels else 0
            b = prev[i]
            c = prev[i - channels] if i >= channels else 0
            pred = (0, a, b, (a + b) // 2, _paeth(a, b, c))[kind]
            out.append((v - pred) & 255)
        raw += bytes([kind]) + bytes(out)
        prev = line

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    colour = 6 if channels == 4 else 2
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, colour, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
    return path


BACKGROUND = (243, 241, 237, 255)
ISLAND = (0, 0, 0, 255)


def _blank(width=60, height=120):
    rows = [[BACKGROUND] * width for _ in range(height)]
    for y in range(2, 8):   # the Dynamic Island, in the top 8 %
        for x in range(20, 40):
            rows[y][x] = ISLAND
    return rows


def _screen(width=60, height=120):
    rows = _blank(width, height)
    for y in range(30, 90):   # "text": many greys, as antialiased letters give
        for x in range(5, 55):
            g = (x * 37 + y * 11) % 200
            rows[y][x] = (g, g, g, 255)
    return rows


@pytest.mark.parametrize("filters", [(0,), (1,), (2,), (3,), (4,), (0, 1, 2, 3, 4)])
@pytest.mark.parametrize("channels", [3, 4])
def test_a_blank_shot_is_blank_and_a_drawn_screen_is_not(tmp_path, filters, channels):
    assert blank_shot.is_blank(_png(tmp_path / "blank.png", _blank(), channels, filters))
    assert not blank_shot.is_blank(_png(tmp_path / "screen.png", _screen(), channels, filters))


def test_the_status_bar_alone_does_not_count_as_drawn(tmp_path):
    rows = _blank()
    for y in range(0, 9):   # clock, signal and battery: busy, but all in the top 8 %
        for x in range(0, 60, 3):
            rows[y][x] = ((x * 7) % 256, y * 20, 90, 255)
    assert blank_shot.is_blank(_png(tmp_path / "bar.png", rows))


def test_a_small_drawing_low_on_the_screen_counts(tmp_path):
    rows = _blank()
    for y in range(105, 119):
        for x in range(0, 60):
            rows[y][x] = ((x * 13) % 256, (y * 5) % 256, 40, 255)
    assert not blank_shot.is_blank(_png(tmp_path / "low.png", rows))


def test_the_command_line_exit_codes(tmp_path):
    blank = _png(tmp_path / "blank.png", _blank())
    screen = _png(tmp_path / "screen.png", _screen())
    run = [sys.executable, "-I", str(ROOT / "tools" / "blank_shot.py")]
    assert subprocess.run(run + [str(blank)]).returncode == 0
    assert subprocess.run(run + [str(screen)]).returncode == 1
    (tmp_path / "junk.png").write_bytes(b"not a picture")
    # Something that can't be read is never called blank, so the run carries on as before.
    assert subprocess.run(run + [str(tmp_path / "junk.png")], capture_output=True).returncode == 1


def test_unsupported_pngs_are_refused(tmp_path):
    p = _png(tmp_path / "x.png", _blank())
    data = bytearray(p.read_bytes())
    data[24] = 16   # bit depth in IHDR
    p.write_bytes(bytes(data))
    with pytest.raises(ValueError):
        blank_shot.is_blank(p)


def test_every_shot_is_checked_and_retaken():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    shot = shots[shots.index("shot() {"):]
    shot = shot[:shot.index("\n}\n")]
    assert shot.count('xcrun simctl io "$UDID" screenshot "$OUT/$1.png"') == 2
    assert 'while python3 -I tools/blank_shot.py "$OUT/$1.png" && [ "$tries" -lt 2 ]; do' in shot
    assert 'echo "warning: $1 is still blank" >&2' in shot
