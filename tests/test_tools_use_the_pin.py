"""The hand-run tools in tools/ (probe.py, diag.py, unpair_ring.py) connect to the ring pinned on this
Mac, like the sync, unless the person types --name or --address for one run. Without a pin they connect
to no ring. unpair_ring.py releases only the pinned ring and never guesses between two."""
import asyncio
import importlib.util
import json
from pathlib import Path

import pytest

import ring_pin
from ring_pin import RingNotPinned, looks_like_ring, pick_unpair_target, tool_target

HERE = Path(__file__).resolve().parent.parent
# Made up, and built in pieces so the privacy check never mistakes them for a real ring's.
PIN = {"schema": 1, "address": ":".join(["A0"] * 5 + ["01"]), "name_end": "EE01"}
NAME_A, NAME_B = "R09" + "_EE01", "R09" + "_FF02"


@pytest.fixture
def pin_file(tmp_path, monkeypatch):
    path = tmp_path / "ring-pin.local.json"
    monkeypatch.setattr(ring_pin, "PIN_FILE", path)
    return path


def _load_tool(name):
    spec = importlib.util.spec_from_file_location(f"tool_{name}", HERE / "tools" / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# ---------- tool_target ----------
def test_with_a_pin_the_tools_use_the_pinned_ring(pin_file):
    pin_file.write_text(json.dumps(PIN))
    assert tool_target(None, None) == ("pinned", None)


def test_without_a_pin_the_tools_connect_to_no_ring(pin_file):
    with pytest.raises(RingNotPinned, match="--name or --address"):
        tool_target(None, None)


def test_a_typed_name_or_address_is_used_for_that_run(pin_file):
    assert tool_target("R0", None) == ("name", "R0")
    assert tool_target(None, "0000-1111") == ("address", "0000-1111")


def test_a_broken_pin_is_reported_not_skipped(pin_file):
    pin_file.write_text("{not a pin")
    with pytest.raises(RingNotPinned, match="cannot be used"):
        tool_target(None, None)


# ---------- probe.py and diag.py go through it ----------
def test_probe_connects_to_the_pinned_ring(pin_file, monkeypatch):
    pin_file.write_text(json.dumps(PIN))
    probe = _load_tool("probe")
    seen = object()

    async def pinned():
        return seen

    async def no_scan(**_kw):
        raise AssertionError("must not scan by name")

    monkeypatch.setattr(probe, "connected_ring", pinned)
    monkeypatch.setattr(probe.BleakScanner, "discover", no_scan)
    assert asyncio.run(probe.find_address(None, None)) is seen


def test_probe_without_a_pin_stops_before_bluetooth(pin_file, monkeypatch):
    probe = _load_tool("probe")

    async def never():
        raise AssertionError("must not look for a ring")

    monkeypatch.setattr(probe, "connected_ring", never)
    with pytest.raises(SystemExit, match="No ring is pinned"):
        asyncio.run(probe.find_address(None, None))


def test_diag_without_a_pin_stops_before_bluetooth(pin_file, monkeypatch):
    diag = _load_tool("diag")

    async def never():
        raise AssertionError("must not look for a ring")

    monkeypatch.setattr(diag, "connected_ring", never)
    with pytest.raises(SystemExit, match="No ring is pinned"):
        asyncio.run(diag.main(None))


def test_diag_with_a_pin_uses_the_pinned_ring(pin_file, monkeypatch):
    pin_file.write_text(json.dumps(PIN))
    diag = _load_tool("diag")
    asked = []

    async def pinned():
        asked.append(True)
        return None  # not found: diag says so and stops

    monkeypatch.setattr(diag, "connected_ring", pinned)
    asyncio.run(diag.main(None))
    assert asked == [True]


# ---------- unpair_ring.py: only the pinned ring ----------
A, B = object(), object()
PEERS = [(A, NAME_A, "11111111-2222-3333-4444-555555555555"),
         (B, NAME_B, "66666666-7777-8888-9999-000000000000")]


def test_unpair_knows_a_rings_name():
    """A new R09 calls itself "COLMI Ring 2" and was "No ring is held by this Mac" (issue 213)."""
    for name in (NAME_A, "R10" + "_EE01", "COLMI Ring 2", "COLMI RING 2", "Colmi Ring", "COLMI " + NAME_A):
        assert looks_like_ring(name), name
    for name in (None, "", "Magic Mouse", "Ring Doorbell", "COLMI P28", "COLMI Ringtone", "MX Keys R09"):
        assert not looks_like_ring(name), name
    tool = (HERE / "tools" / "unpair_ring.py").read_text()
    assert tool.count("looks_like_ring(") == 2 and 'startswith(("R0"' not in tool


def test_unpair_takes_the_pinned_ring_by_this_macs_identifier():
    pin = {**PIN, "mac_peripheral_id": "66666666-7777-8888-9999-000000000000"}
    assert pick_unpair_target(PEERS, pin)[0] is B


def test_unpair_takes_the_pinned_ring_by_its_name_end():
    assert pick_unpair_target(PEERS, PIN)[0] is A


def test_unpair_never_takes_a_ring_by_the_name_every_new_one_has():
    """Codex on PR 245: with "ng 2" typed for "COLMI Ring 2" and only another person's R09 held, that one was taken."""
    other = [(B, "COLMI Ring 2", "66666666-7777-8888-9999-000000000000")]
    both = [(A, "COLMI Ring 2", "11111111-2222-3333-4444-555555555555"), *other]
    for name_end in ("ng 2", "NG 2", ""):
        for held in (other, both):
            ring, why = pick_unpair_target(held, {**PIN, "name_end": name_end})
            assert ring is None and "can't tell" in why
    known = {**PIN, "name_end": "ng 2", "mac_peripheral_id": both[0][2]}
    assert pick_unpair_target(both, known)[0] is A
    assert pick_unpair_target(other, known)[0] is None
    assert pick_unpair_target(other, None)[0] is B  # no pin: the one ring this Mac holds
    # A second ring whose name ends the same, with the brand in front: only the Mac's number can tell them apart.
    branded = [(B, "COLMI " + NAME_A, PEERS[1][2])]
    assert pick_unpair_target(branded, PIN)[0] is None
    assert pick_unpair_target(branded, {**PIN, "mac_peripheral_id": PEERS[1][2]})[0] is B
    # Held together with one named "R09_XXXX", either could be the pinned one, so neither is taken.
    twice = [(A, NAME_A, PEERS[0][2]), *branded]
    for held in (twice, twice[::-1]):
        ring, why = pick_unpair_target(held, PIN)
        assert ring is None and "refusing to guess" in why


def test_unpair_leaves_everything_when_the_pinned_ring_is_not_held():
    pin = {**PIN, "name_end": "0000"}
    ring, why = pick_unpair_target(PEERS, pin)
    assert ring is None and "not the pinned one" in why


def test_unpair_without_a_pin_takes_the_only_ring_and_never_guesses_between_two():
    assert pick_unpair_target(PEERS[:1], None)[0] is A
    ring, why = pick_unpair_target(PEERS, None)
    assert ring is None and "refusing to guess" in why


def test_unpair_with_nothing_held_does_nothing():
    ring, why = pick_unpair_target([], PIN)
    assert ring is None and "Nothing to do" in why


# ---------- probe.py leaves the HID ("mouse") service alone unless --all ----------
class _Char:
    def __init__(self, uuid, props):
        self.uuid, self.properties, self.description = uuid, props, ""


class _Svc:
    def __init__(self, uuid, chars):
        self.uuid, self.characteristics, self.description = uuid, chars, ""


HID = "00001812-0000-1000-8000-00805f9b34fb"
UART_SVC = "6e40fff0-b5a3-f393-e0a9-e50e24dcca9e"


def _run_probe(monkeypatch, tmp_path, *argv):
    probe = _load_tool("probe")
    touched = []

    class FakeClient:
        services = [_Svc(HID, [_Char("00002a4d-0000-1000-8000-00805f9b34fb", ["read", "notify"])]),
                    _Svc(UART_SVC, [_Char("6e400003-b5a3-f393-e0a9-e50e24dcca9e", ["notify"]),
                                    _Char("00002a26-0000-1000-8000-00805f9b34fb", ["read"])])]

        def __init__(self, _dev):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *exc):
            return False

        async def read_gatt_char(self, ch):
            touched.append(("read", ch.uuid))
            return b"x"

        async def start_notify(self, ch, _handler):
            touched.append(("notify", ch.uuid))

        async def write_gatt_char(self, *_a, **_k):
            touched.append(("write",))

    async def found(_name, _address):
        return "ring"

    async def no_wait(_s):
        return None

    monkeypatch.setattr(probe, "BleakClient", FakeClient)
    monkeypatch.setattr(probe, "guard_writes", lambda c: None)
    monkeypatch.setattr(probe, "find_address", found)
    monkeypatch.setattr(probe.asyncio, "sleep", no_wait)
    monkeypatch.setattr(probe, "__file__", str(tmp_path / "probe.py"))  # the log goes to tmp_path
    import argparse
    args = argparse.Namespace(name=None, address=None, seconds=0, all="--all" in argv)
    asyncio.run(probe.main(args))
    return touched


def test_probe_does_not_read_or_subscribe_to_the_hid_service_by_default(monkeypatch, tmp_path):
    touched = _run_probe(monkeypatch, tmp_path)
    assert not any(uuid.startswith("00002a4d") for _what, *rest in touched for uuid in rest)
    assert ("read", "00002a26-0000-1000-8000-00805f9b34fb") in touched  # the rest is still read
    assert ("notify", "6e400003-b5a3-f393-e0a9-e50e24dcca9e") in touched
    assert "not read and not subscribed" in next(tmp_path.glob("probe-*.log")).read_text()


def test_probe_with_all_reads_the_hid_service_too(monkeypatch, tmp_path):
    touched = _run_probe(monkeypatch, tmp_path, "--all")
    assert ("read", "00002a4d-0000-1000-8000-00805f9b34fb") in touched
    assert ("notify", "00002a4d-0000-1000-8000-00805f9b34fb") in touched
