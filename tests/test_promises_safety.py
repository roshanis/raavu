# SPDX-License-Identifier: MIT
"""The promises in docs/PROMISES.md about the ring, your data and privacy (R1-R3, D1-D3, P1, P3, P4), on the
Mac's Python side and in the iPhone app's source. The phone's own behaviour is checked in Swift: the
`test_R…`, `test_D…` and `test_P…` functions under ios/*/Tests.

Random inputs come from `random.Random` with a fixed seed, so a failure always comes back the same way and
no extra package is needed. Command ids and limits are written out here, never read from the code, so a
change to the allow-list fails a test. Every value is made up: no real ring, address or reading.
"""
import asyncio
import random
import re
import sqlite3
from datetime import datetime
from pathlib import Path

import pytest

import ingest
import read_connected
import ring_guard
import ring_pin
import ring_sync
import store
import raavu

ROOT = Path(__file__).resolve().parent.parent
IOS = ROOT / "ios"

# The UART commands the Mac may send (docs/PROTOCOL.md), written out.
UART_OK = {0x01, 0x03, 0x15, 0x16, 0x1E, 0x2C, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x69, 0x6A}
SETTINGS_OP_AT_1 = (0x16, 0x2C, 0x36, 0x38)
V2_OK = {
    bytes.fromhex("bc2a0100ff00ff"),  # SpO2 history
    bytes.fromhex("bc270100ff00ff"),  # sleep history
    bytes.fromhex("bc2501003e8102"),  # temperature history
}


def frame(cmd: int, payload=b"") -> bytes:
    body = bytes([cmd]) + bytes(payload) + bytes(14 - len(payload))
    return body + bytes([sum(body) & 0xFF])


# ------------------------------------------------------------------ R1: the allow-list

@pytest.mark.parametrize("cmd", [0x08, 0xFF])  # power off, factory reset
def test_R1_power_off_and_factory_reset_are_refused_whatever_follows(cmd, tmp_path):
    rng = random.Random(cmd)
    for _ in range(300):
        p = frame(cmd, bytes(rng.randrange(256) for _ in range(14)))
        assert ring_guard._verdict("uart", p) is not None
        with pytest.raises(ring_guard.Refused):
            ring_guard.check("uart", p, log_path=tmp_path / "tx.log")
    assert "REFUSED" in (tmp_path / "tx.log").read_text()


def test_R1_settings_delete_is_always_refused():
    rng = random.Random(3)
    for cmd in SETTINGS_OP_AT_1:
        for _ in range(100):
            p = frame(cmd, bytes([0x03]) + bytes(rng.randrange(256) for _ in range(13)))
            assert ring_guard._verdict("uart", p) is not None, p.hex()
    for _ in range(100):
        p = frame(0x3A, bytes([0x03, 0x03]) + bytes(rng.randrange(256) for _ in range(12)))
        assert ring_guard._verdict("uart", p) is not None, p.hex()


def test_R1_a_random_packet_passes_only_when_its_command_is_on_the_list():
    rng = random.Random(1)
    passed = set()
    for _ in range(20000):
        cmd = rng.randrange(256)
        # Half the time a payload that looks like a read or write, so the settings shapes get reached.
        if rng.random() < 0.5:
            payload = bytes([rng.choice([1, 2, 3])] + [rng.choice([0, 0, 0, 1, 2, 3, 5, 30, 61]) for _ in range(13)])
        else:
            payload = bytes(rng.randrange(256) for _ in range(14))
        p = frame(cmd, payload)
        if ring_guard._verdict("uart", p) is None:
            passed.add(cmd)
            assert cmd in UART_OK, hex(cmd)
            if cmd in SETTINGS_OP_AT_1:
                assert p[1] in (0x01, 0x02)
    assert passed, "the random packets never reached an allowed one"
    # A bad checksum, a short packet, an unknown channel and any other V2 request are refused too.
    good = frame(0x03)
    assert ring_guard._verdict("uart", good[:15] + bytes([good[15] ^ 1])) is not None
    assert ring_guard._verdict("uart", good[:15]) is not None
    assert ring_guard._verdict("other", good) is not None
    for _ in range(2000):
        v2 = bytes([0xBC]) + bytes(rng.randrange(256) for _ in range(6))
        assert (ring_guard._verdict("v2", v2) is None) == (v2 in V2_OK)
    for v2 in V2_OK:
        assert ring_guard._verdict("v2", v2) is None


# ------------------------------------------------------------------ R2: history before the clock (Mac)

def test_R2_the_mac_reads_the_whole_history_before_it_sets_the_clock(tmp_path, monkeypatch):
    # The phone's order is checked in Swift (test_R2_… in RingGuardTests and RingSyncTests). Here the Mac's
    # sync runs against a stand-in ring that records every request in order.
    events = []

    class Battery:
        battery_level, charging = 80, False

    class Props:
        properties = ["write"]

    class Services:
        def get_characteristic(self, _uuid):
            return Props()

    class Bleak:
        services = Services()

        async def start_notify(self, *_a):
            events.append("v2-listen")

        async def write_gatt_char(self, _uuid, req, response=False):
            events.append(f"v2:{bytes(req).hex()}")

    class Client:
        bleak_client = Bleak()

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_a):
            return False

    class Device:
        name = "stand-in"

    async def fake_ring():
        return Device()

    async def battery(*_a):
        events.append("battery")
        return Battery()

    async def nothing(*_a, **_k):
        return None

    async def uart(_client, _tap, cmd, _payload):
        events.append(f"uart:{cmd:02x}")
        return activity if cmd == 0x43 else []

    async def set_clock(_client):
        events.append("clock")

    async def no_wait(*_a):
        return None

    monkeypatch.setattr(ring_sync, "CLOCK_FILE", tmp_path / ".ring-clock.local.json")
    monkeypatch.setattr(ring_sync, "connected_ring", fake_ring)
    monkeypatch.setattr(ring_sync, "make_client", lambda _dev: Client())
    monkeypatch.setattr(ring_sync, "Tap", lambda _client: None)
    monkeypatch.setattr(ring_sync, "_battery", battery)
    monkeypatch.setattr(ring_sync, "keep_profile", nothing)
    monkeypatch.setattr(ring_sync, "uart", uart)
    monkeypatch.setattr(ring_sync, "set_clock", set_clock)
    monkeypatch.setattr(ring_sync.asyncio, "sleep", no_wait)
    db = store.connect(tmp_path / "ring.db")
    try:
        # No reply is not a history that was read: the clock is left alone
        # (every other way a reply can fall short: tests/test_ring_sync_incomplete.py).
        activity = []
        with pytest.raises(ring_sync.IncompleteSync):
            asyncio.run(ring_sync.sync(db, datetime(2026, 11, 30, 7, 0)))
        assert "uart:43" in events and "clock" not in events
        events.clear()
        ring_sync.CLOCK_FILE.unlink()  # start again with a ring whose clock wasn't left alone before
        activity = [bytes([0x43, 0xFF]) + bytes(13) + bytes([0x42])]  # the ring's whole "no data" answer
        asyncio.run(ring_sync.sync(db, datetime(2026, 11, 30, 8, 0)))
    finally:
        db.close()
    assert events.count("clock") == 1
    clock = events.index("clock")
    before = events[:clock]
    for history in ("uart:43", "uart:15", "uart:39", "uart:37"):
        assert history in before, history
    assert sum(e.startswith("v2:") for e in before) == 3
    assert not any(e.startswith(("uart:", "v2:")) for e in events[clock + 1:])


# ------------------------------------------------------------------ R3: only your own ring

def test_R3_only_the_one_ring_with_the_pinned_address_is_taken():
    rng = random.Random(7)
    pinned = "FF:FF:FF:FF:FF:FF"
    for _ in range(500):
        others = [(f"dev{i}", f"02:00:00:00:01:{i:02X}") for i in range(rng.randrange(6))]
        others += [(f"quiet{i}", None) for i in range(rng.randrange(3))]
        copies = rng.choice([0, 1, 1, 2])
        mine = [(f"mine{i}", rng.choice([pinned, pinned.lower()])) for i in range(copies)]
        found = others + mine
        rng.shuffle(found)
        got = ring_pin.pick_pinned(found, pinned)
        if copies == 1:
            assert got == "mine0"
        else:
            assert got is None  # none there, or two claim it: never a guess


def test_R3_without_a_usable_pin_the_mac_connects_to_no_ring(tmp_path, monkeypatch):
    assert ring_pin.load_pin(tmp_path / "none.local.json") is None
    bad = tmp_path / "bad.local.json"
    bad.write_text("not a pin")
    with pytest.raises(ring_pin.RingNotPinned):
        ring_pin.load_pin(bad)

    def no_bluetooth(*_a, **_k):
        raise AssertionError("Bluetooth was touched without a pin")

    monkeypatch.setattr(read_connected, "load_pin", lambda *a, **k: None)
    monkeypatch.setattr(read_connected, "BleakScanner", no_bluetooth, raising=False)
    with pytest.raises(ring_pin.RingNotPinned):
        asyncio.run(read_connected.connected_ring())


# ------------------------------------------------------------------ D1: raw first, never a delete

def test_D1_the_raw_reply_is_saved_before_decoding_and_kept_when_decoding_fails(tmp_path, monkeypatch):
    db = store.connect(tmp_path / "ring.db")
    order = []
    real_add_raw = store.add_raw

    def add_raw(*a, **k):
        order.append("raw")
        return real_add_raw(*a, **k)

    def broken_decoder(*_a, **_k):
        order.append("decode")
        raise ValueError("made-up corrupt reply")

    monkeypatch.setattr(store, "add_raw", add_raw)
    monkeypatch.setattr(ingest, "ingest", broken_decoder)
    counts, errors = {}, []
    ring_sync._keep(db, counts, errors, "hr:2026-11-30", [bytes([0x15]) + bytes(15)])
    assert order == ["raw", "decode"]
    assert errors and counts == {}
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == 1
    db.close()


def test_D1_inside_a_sync_no_reading_or_raw_reply_can_be_deleted(tmp_path):
    db = store.connect(tmp_path / "ring.db")
    try:
        store.add_raw(db, datetime(2026, 11, 30, 8, 0), "hr:2026-11-30", [bytes(16)])
        store.upsert_series(db, "hr", [(datetime(2026, 11, 30, 7, 0), 56.0)])
        with store.no_deletes(db):
            for sql in ("DELETE FROM samples", "DELETE FROM raw_packets",
                        "DELETE FROM samples WHERE kind = 'hr'"):
                with pytest.raises(sqlite3.IntegrityError):
                    db.execute(sql)
            # Updating a reading in place still works.
            store.upsert_series(db, "hr", [(datetime(2026, 11, 30, 7, 0), 57.0)])
        assert db.execute("SELECT COUNT(*) FROM samples").fetchone()[0] == 1
        assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == 1
    finally:
        db.close()


# ------------------------------------------------------------------ P1: no network code in the app

NETWORK = ("URLSession", "NSURLConnection", "NWConnection", "NWPathMonitor", "CFNetwork", "import Network",
           "WKWebView", "SFSafariViewController", "CFStream", "Socket(")


def _swift_without_comments(path: Path) -> str:
    text = re.sub(r"/\*.*?\*/", "", path.read_text(encoding="utf-8"), flags=re.S)
    return "\n".join(line.split("//", 1)[0] for line in text.splitlines())


def test_P1_the_app_and_the_widget_have_no_network_code():
    roots = [IOS / "RingDiary" / "RingDiary", IOS / "RingDiary" / "RingWidget", IOS / "RingDiary" / "Shared",
             IOS / "RingDiaryCore" / "Sources", IOS / "RingKit" / "Sources"]
    files = [p for r in roots for p in sorted(r.rglob("*.swift"))]
    assert len(files) > 100, "the app's sources were not found"
    hits = [f"{p.relative_to(ROOT)}: {w}" for p in files for w in NETWORK if w in _swift_without_comments(p)]
    assert hits == []


def test_P1_the_app_asks_for_no_network_entitlement():
    for path in sorted((IOS / "RingDiary").rglob("*.entitlements")):
        text = path.read_text(encoding="utf-8")
        for key in ("network.client", "network.server", "networking."):
            assert key not in text, f"{path.relative_to(ROOT)}: {key}"


# ------------------------------------------------------------------ P3: diagnostics carry no identifiers

MAC_ADDRESS = re.compile(r"\b[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}\b")


def test_P3_the_environment_report_holds_only_versions():
    assert set(raavu.probe_report()) == {"os", "os_release", "machine", "python", "sqlite", "bleak"}


def test_P3_the_setup_check_never_shows_a_reading_a_ring_or_a_path(tmp_path):
    doctor = pytest.importorskip("doctor", reason="the Mac setup check is removed with the Mac trim (PR 64)")
    home = tmp_path / "home"
    (home / "logs").mkdir(parents=True)
    db = store.connect(home / "ring.db")
    store.upsert_series(db, "hr", [(datetime(2026, 11, 30, 7, 0), 187.0)])
    store.add_raw(db, datetime(2026, 11, 30, 8, 0), "hr:2026-11-30", [bytes.fromhex("15" + "ab" * 15)])
    db.close()
    (home / "ring-pin.local.json").write_text('{"address": "FF:FF:FF:FF:FF:FF", "name_end": "ABCD"}')
    text = doctor.report(doctor.run(home / "ring.db", home=home, agents=tmp_path / "agents",
                                    now=datetime(2026, 11, 30, 9, 0)))
    assert "187" not in text
    assert MAC_ADDRESS.search(text) is None
    assert "ABCD" not in text
    assert str(tmp_path) not in text


# ------------------------------------------------------------------ P4: extras start off

def _default(path: Path, pattern: str) -> str:
    m = re.search(pattern, path.read_text(encoding="utf-8"))
    assert m, f"{path.name}: {pattern}"
    return m.group(1)


def test_P4_every_optional_extra_starts_off():
    app = IOS / "RingDiary" / "RingDiary"
    # Switches kept with @AppStorage start at false.
    for name, key in (("TodayView.swift", "CheckInFirst.enabledKey"), ("SettingsPage.swift", "CheckInFirst.enabledKey")):
        assert _default(app / name, rf"@AppStorage\({re.escape(key)}\) private var \w+ = (\w+)") == "false"
    # Ask Raavu's Apple Intelligence switch.
    assert _default(app / "AskSheet.swift", r"@AppStorage\(AskSheet\.appleKey\) private var useApple = (\w+)") == "false"
    # Switches read with UserDefaults.bool(forKey:), which is false until set: reminders, the week
    # reminder, the early-warning notice, the charge reminder, the Health copy and backups.
    for name, key in (("RingSyncModel.swift", "Key.reminders"), ("RingSyncModel.swift", "Key.weekReminder"),
                      ("RingSyncModel.swift", "Key.driftNotice"), ("RingSyncModel.swift", "Key.chargeNotice")):
        assert re.search(rf"= defaults\.bool\(forKey: {re.escape(key)}\)", (app / name).read_text(encoding="utf-8")), key
    # Apple Health copies nothing while its switch is off, whatever else holds.
    policy = (IOS / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "HealthExportPolicy.swift").read_text(encoding="utf-8")
    assert "guard switchOn," in policy


def test_P4_the_look_is_a_display_choice_and_ambient_is_the_default():
    """The owner chose Ambient as the default look (2026-12-14), so P4 no longer counts the look as an extra.
    Changing the default is a promise change."""
    look = IOS / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "AmbientLook.swift"
    assert _default(look, r"static let defaultLook = Look\.(\w+)") == "ambient"
