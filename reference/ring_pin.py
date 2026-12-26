"""The one ring this Mac may sync: ring-pin.local.json (git-ignored).

A second ring of the same model can be near the Mac. The Mac's sync connects only to the ring pinned in
ring-pin.local.json, found by the address in its advertisement: docs/PROTOCOL.md section 9, manufacturer data
under company id 0x1234 whose bytes are FE E7 followed by the address. Without a pin it connects to no ring.
Pinning is done by hand, on the Mac: read_connected.py --pin.

This module only reads and writes the pin file. It imports nothing for Bluetooth, so a shell script can run it
before the sync to check the pin without scanning or connecting:
  .venv/bin/python reference/ring_pin.py   exits 0 for a usable pin, 3 without a pin file, and 4 (printing why) for a
                                 pin file that cannot be used.
read_connected.py imports these names, so read_connected.load_pin and the others keep working.
"""
import json
import os
import re
import sys
import tempfile
from pathlib import Path

_HERE_DIR = Path(__file__).parent
HERE = _HERE_DIR.parent if _HERE_DIR.name == "reference" else _HERE_DIR
PIN_FILE = HERE / "ring-pin.local.json"
PIN_COMMAND = ".venv/bin/python reference/read_connected.py --pin"
RING_COMPANY_ID = 0x1234
RING_DATA_PREFIX = b"\xfe\xe7"
_ADDRESS = re.compile(r"[0-9A-F]{2}(?::[0-9A-F]{2}){5}")
_MAC_IDENTIFIER = re.compile(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}")
NOT_PINNED = ("No ring is pinned on this Mac, so it connects to none. To pin yours, run this in Terminal on "
              f"this Mac, with the ring next to it and not connected to a phone: {PIN_COMMAND}")
NO_PIN, BAD_PIN = 3, 4  # exit codes of `python reference/ring_pin.py`, for a shell script


class RingNotPinned(RuntimeError):
    """No usable ring pin on this Mac, so it connects to none. A RuntimeError, so ring_sync.main records
    the failed run with its reason."""


def ring_address(manufacturer_data: dict[int, bytes]) -> str | None:
    """The address in a ring's advertisement, as upper-case hex pairs joined by ":", or None when the
    manufacturer data is not this ring model's. bleak gives the data keyed by company id, holding the
    bytes after the id."""
    data = (manufacturer_data or {}).get(RING_COMPANY_ID)
    start = len(RING_DATA_PREFIX)
    if not isinstance(data, (bytes, bytearray)) or len(data) < start + 6 or bytes(data[:start]) != RING_DATA_PREFIX:
        return None
    return ":".join(f"{b:02X}" for b in data[start:start + 6])


def pin_problem(pin) -> str | None:
    """Why a pin read from the file cannot be used; None when it can."""
    if not isinstance(pin, dict):
        return "it does not hold a ring pin"
    if type(pin.get("schema")) is not int or pin["schema"] != 1:
        return f"its schema is {pin.get('schema')!r}, not 1"
    address = pin.get("address")
    if not isinstance(address, str) or not _ADDRESS.fullmatch(address.upper()):
        return 'its "address" is not 6 hex pairs joined by ":"'
    known = pin.get("mac_peripheral_id")
    if known is not None and (not isinstance(known, str) or not _MAC_IDENTIFIER.fullmatch(known.upper())):
        return "its \"mac_peripheral_id\" is not this Mac's identifier for a ring"
    if not isinstance(pin.get("name_end", ""), str):
        return 'its "name_end" is not text'
    return None


def _bad_pin(path: Path, why: str):
    raise RingNotPinned(f"{path}: this ring pin cannot be used ({why}). This Mac connects to no ring until it is "
                        f"pinned again. To pin the ring again, run this in Terminal on this Mac: {PIN_COMMAND}")


def load_pin(path: Path | None = None) -> dict | None:
    """The pinned ring from PIN_FILE (or `path`), or None when there is no pin file. A pin file that
    cannot be used raises RingNotPinned, with a message naming it, before Bluetooth is touched."""
    path = PIN_FILE if path is None else Path(path)
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except (OSError, UnicodeDecodeError) as e:
        _bad_pin(path, f"it cannot be read: {getattr(e, 'strerror', None) or e}")
    try:
        pin = json.loads(text)
    except (ValueError, RecursionError):
        _bad_pin(path, "it is not a ring pin")
    problem = pin_problem(pin)
    if problem:
        _bad_pin(path, problem)
    return pin


def save_pin(pin: dict, path: Path | None = None) -> None:
    """Write the pin through a temp file with a name of its own in the same folder, then rename it over the
    pin file, so a cut-off write never leaves half a pin and two writers never share a temp file. The temp
    name ends in .local.json, so git ignores it too. Nothing is removed: a temp file left by a failed write
    stays, and it never blocks a later write."""
    path = PIN_FILE if path is None else Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp-", suffix=".local.json")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(json.dumps(pin) + "\n")
    os.replace(tmp, path)


def pick_pinned(found: list[tuple[object, str | None]], address: str) -> object | None:
    """The one entry of `found` (device, address) whose address is the pinned one, or None. Never the
    first entry, never one chosen by name. If two entries claim the pinned address, neither is taken."""
    want = str(address).upper()
    hits = [dev for dev, addr in found if addr is not None and str(addr).upper() == want]
    return hits[0] if len(hits) == 1 else None


def tool_target(name: str | None, address: str | None, path: Path | None = None) -> tuple[str, str | None]:
    """Which ring a hand-run tool in tools/ connects to. ("pinned", None) by default: the ring pinned on
    this Mac, found the same way as the sync finds it. ("address", ...) or ("name", ...) only when the
    person typed --address or --name. Without a pin and without either, raises RingNotPinned, so a tool
    never connects to whichever ring of this model happens to be nearby."""
    if address:
        return "address", address
    if name:
        return "name", name
    if load_pin(path) is None:
        raise RingNotPinned(NOT_PINNED + ". Or choose a ring for this run only with --name or --address")
    return "pinned", None


def looks_like_ring(name: str | None) -> bool:
    """Whether a name is one of these rings': "R09_XXXX", with the brand first or not, and "COLMI Ring 2", as a new
    R09 calls itself. The names the iPhone lists too (`RingCandidate.canBeListed`)."""
    name = (name or "").strip()
    brand = name.upper()
    return (name.startswith(("R0", "R1")) or brand == "COLMI RING"
            or brand.startswith(("COLMI RING ", "COLMI R0", "COLMI R1")))


def pick_unpair_target(peers: list[tuple[object, str | None, str | None]], pin: dict | None):
    """The one ring macOS holds that tools/unpair_ring.py may release, and why. `peers` holds
    (peripheral, name, this Mac's identifier) for rings macOS holds right now (`looks_like_ring` and
    offering the ring's service). With a pin that knows this Mac's identifier, only that ring. With a pin
    that knows only the end of the ring's name, only a ring named "R0x_XXXX" or "R1x_XXXX" with that end, and only while
    no other ring's name ends the same: "COLMI Ring 2" is the name of every new R09, so it tells nothing. Without a pin,
    the one ring there is (an unpinned Mac must still be able to release its ring). Never a guess between two.
    Returns (peripheral or None, reason)."""
    if not peers:
        return None, "No ring is held by this Mac (already unpaired, out of range, or asleep). Nothing to do."
    known = (pin or {}).get("mac_peripheral_id")
    name_end = (pin or {}).get("name_end") or ""
    if known:
        hits = [p for p, _n, ident in peers if ident and ident.upper() == known.upper()]
        why = "the pinned ring"
    elif pin is not None:
        same_end = [(p, (n or "").strip()) for p, n, _i in peers
                    if name_end and (n or "").strip().upper().endswith("_" + name_end.upper())]
        hits = [p for p, n in same_end if len(same_end) > 1 or n.startswith(("R0", "R1"))]
        why = f"the pinned ring (name ending {name_end})"
    else:
        hits = [p for p, _n, _i in peers]
        why = "the only ring this Mac holds (no ring is pinned)"
    if len(hits) == 1:
        return hits[0], why
    if not hits:
        return None, (f"This Mac holds {len(peers)} ring(s), but not the pinned one, or can't tell that it is, "
                      "so nothing is changed.")
    return None, f"{len(hits)} rings match; refusing to guess, so nothing is changed."


def check(path: Path | None = None) -> int:
    """For a shell script: 0 for a usable pin, NO_PIN without a pin file, BAD_PIN (printing why) for a pin
    file that cannot be used. Reads the file only: no scan, no Bluetooth."""
    try:
        pin = load_pin(path)
    except RingNotPinned as e:
        print(e)
        return BAD_PIN
    return 0 if pin is not None else NO_PIN


if __name__ == "__main__":
    sys.exit(check())
