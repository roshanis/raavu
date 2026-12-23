"""Tests for PR 905: Sprint 1 reliability fixes (Mac history-before-clock & iOS invariants)."""

import asyncio
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
import pytest

import ring_sync as S
import store

REPO = Path(__file__).resolve().parent.parent


def _fake_bleak_client(events):
    class Char:
        properties = ["write"]

    class Services:
        def get_characteristic(self, uuid):
            return Char()

    class Bleak:
        services = Services()

        async def start_notify(self, uuid, cb):
            events.append(("v2_notify", uuid))

        async def write_gatt_char(self, uuid, req, response=True):
            events.append(("v2_write", bytes(req[:2])))

    return Bleak()


def test_mac_sync_pulls_all_history_before_setting_ring_clock(monkeypatch, tmp_path):
    """Setting the ring clock before pulling history can discard same-day activity when
    traveling west or stepping back for DST. Verify set_time runs strictly AFTER all
    UART history and V2 bigdata reads."""
    events = []

    class FakeClient:
        def __init__(self):
            self.bleak_client = _fake_bleak_client(events)

        async def __aenter__(self):
            return self

        async def __aexit__(self, *exc):
            return False

        async def set_time(self, when):
            events.append(("set_time", when))

    async def found():
        return SimpleNamespace(name="ring-standin")

    async def fake_battery(client, db, source):
        events.append(("battery", source))
        return SimpleNamespace(battery_level=80, charging=False)

    async def fake_profile(client, tap, started):
        events.append(("profile",))

    async def fake_uart(client, tap, cmd, sub, settle=1.5, max_wait=6.0):
        events.append(("uart", cmd))
        return [bytes([0x43, 0xFF]) + bytes(13) + bytes([0x42])] if cmd == 0x43 else []  # "no data", a whole answer

    async def fast_sleep(_sec):
        return None

    monkeypatch.setattr(S, "connected_ring", found)
    monkeypatch.setattr(S, "make_client", lambda dev: FakeClient())
    monkeypatch.setattr(S, "Tap", lambda client: object())
    monkeypatch.setattr(S, "_battery", fake_battery)
    monkeypatch.setattr(S, "keep_profile", fake_profile)
    monkeypatch.setattr(S, "uart", fake_uart)
    monkeypatch.setattr(asyncio, "sleep", fast_sleep)
    monkeypatch.setattr(S, "DAYS", 2)

    db = store.connect(str(tmp_path / "ring.db"))
    try:
        asyncio.run(S.sync(db, datetime(2026, 11, 1, 1, 30)))
    finally:
        db.close()

    clock_indices = [i for i, e in enumerate(events) if e[0] == "set_time"]
    assert len(clock_indices) == 1
    clock_idx = clock_indices[0]
    history_indices = [i for i, e in enumerate(events) if e[0] in ("uart", "v2_write")]
    assert history_indices, "expected history reads"
    assert max(history_indices) < clock_idx, f"set_time ran before history finished: {events}"
    assert events[0] == ("battery", "sync-start")
    assert events[-1] == ("battery", "sync-end")


def test_mac_sync_does_not_set_clock_if_history_read_fails(monkeypatch, tmp_path):
    """If history retrieval fails mid-sync, the ring clock must not be changed."""
    clock_called = False

    class FakeClient:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *exc):
            return False

        async def set_time(self, when):
            nonlocal clock_called
            clock_called = True

    async def found():
        return SimpleNamespace(name="ring-standin")

    async def fake_battery(client, db, source):
        return SimpleNamespace(battery_level=75, charging=False)

    async def fake_profile(client, tap, started):
        return None

    async def failing_uart(client, tap, cmd, sub, settle=1.5, max_wait=6.0):
        raise RuntimeError("link dropped during history read")

    monkeypatch.setattr(S, "connected_ring", found)
    monkeypatch.setattr(S, "make_client", lambda dev: FakeClient())
    monkeypatch.setattr(S, "Tap", lambda client: object())
    monkeypatch.setattr(S, "_battery", fake_battery)
    monkeypatch.setattr(S, "keep_profile", fake_profile)
    monkeypatch.setattr(S, "uart", failing_uart)

    db = store.connect(str(tmp_path / "ring.db"))
    try:
        with pytest.raises(RuntimeError, match="link dropped"):
            asyncio.run(S.sync(db, datetime(2026, 11, 1, 1, 30)))
    finally:
        db.close()

    assert not clock_called


def test_ios_reliability_invariants_in_source():
    today = (REPO / "ios" / "RingDiary" / "RingDiary" / "TodayView.swift").read_text(encoding="utf-8")
    sync_model = (REPO / "ios" / "RingDiary" / "RingDiary" / "RingSyncModel.swift").read_text(encoding="utf-8")
    ring_screen = (REPO / "ios" / "RingDiary" / "RingDiary" / "RingScreen.swift").read_text(encoding="utf-8")

    # Stale Mac summary uses macTitle in screenTitle (never falls back to "Today" when scrolled).
    assert "case .mac:\n            return model.summary.map(macTitle)" in today
    # Widget tap switches source to phone when phone has data.
    assert "if ring.phoneHasData { ring.preferredSource = .ring }" in today
    # Switching or forgetting rings resets device-specific sync state without deleting history.
    assert "resetDeviceSyncState()" in sync_model
    assert "trialPins.triesAnotherRing()" in sync_model
    # Battery measurement timestamp is tracked independently and rendered via BatteryReadingDisplay.
    assert "var batteryAt: Date?" in sync_model
    assert "BatteryReadingDisplay.choose(" in ring_screen
