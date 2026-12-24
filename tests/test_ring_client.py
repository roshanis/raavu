"""Tests for PR 906: local ring_client.py wire-byte parity and removal of colmi_r02_client."""

import ast
import asyncio
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
import pytest

import read_connected as R
import ring_client as C
import ring_guard as G

REPO = Path(__file__).resolve().parent.parent


def test_documented_wire_bytes_exact():
    # Exact documented 16-byte UART packets (docs/PROTOCOL.md).
    assert C.BATTERY_PACKET == bytearray.fromhex("03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03")
    assert C.GET_TODAY_STEPS_PACKET == bytearray.fromhex("43 00 0f 00 5f 01 00 00 00 00 00 00 00 00 00 b2")
    assert C.set_time_packet(datetime(2026, 11, 18, 7, 30, 45, tzinfo=timezone.utc)) == bytearray.fromhex(
        "01 26 11 18 07 30 45 01 00 00 00 00 00 00 00 cd"
    )
    assert C.hr_log_packet(datetime(2026, 11, 18, 12, 34, tzinfo=timezone.utc)) == bytearray.fromhex(
        "15 80 ea fc 6a 00 00 00 00 00 00 00 00 00 00 e5"
    )
    assert C.START_REALTIME_HR_PACKET == bytearray.fromhex("69 01 00 00 00 00 00 00 00 00 00 00 00 00 00 6a")
    assert C.CONTINUE_REALTIME_HR_PACKET == bytearray.fromhex("1e 33 00 00 00 00 00 00 00 00 00 00 00 00 00 51")
    assert C.STOP_REALTIME_HR_PACKET == bytearray.fromhex("6a 01 00 00 00 00 00 00 00 00 00 00 00 00 00 6b")


def test_every_built_packet_passes_ring_guard():
    for pkt in (
        C.BATTERY_PACKET,
        C.GET_TODAY_STEPS_PACKET,
        C.set_time_packet(datetime(2026, 11, 18, 7, 30, 45)),
        C.hr_log_packet(datetime(2026, 11, 18)),
        C.START_REALTIME_HR_PACKET,
        C.CONTINUE_REALTIME_HR_PACKET,
        C.STOP_REALTIME_HR_PACKET,
    ):
        assert len(pkt) == 16
        G.check("uart", pkt)


def test_make_packet_validation():
    with pytest.raises(ValueError):
        C.make_packet(-1)
    with pytest.raises(ValueError):
        C.make_packet(256)
    with pytest.raises(ValueError):
        C.make_packet(0x03, bytes(15))


class _FakeBleak:
    def __init__(self, reply_map, char_values=None):
        self.reply_map = reply_map
        self.char_values = char_values or {}
        self.notify_cb = None
        self.written = []
        self.connected = False
        self.services = self

    def get_service(self, uuid):
        return self if uuid == C.DEVICE_INFO_UUID else None

    def get_characteristic(self, uuid):
        return uuid if uuid in self.char_values else None

    async def connect(self):
        self.connected = True

    async def disconnect(self):
        self.connected = False

    async def start_notify(self, uuid, cb):
        assert uuid == C.UART_TX_UUID
        self.notify_cb = cb

    async def read_gatt_char(self, ch):
        return self.char_values[ch]

    async def write_gatt_char(self, uuid, data, response=None):
        self.written.append((uuid, bytes(data)))
        cmd = data[0]
        for reply in self.reply_map.get(cmd, []):
            self.notify_cb(None, bytearray(reply))



def test_todays_heart_rate_log_is_read_from_a_real_reply(tmp_path, monkeypatch):
    monkeypatch.setattr(G, "LOG", tmp_path / "tx.log")
    first = [0, 0, 0, 0] + [61] + [0] * 8              # the day stamp, then 00:00 to 00:40
    packets = [C.make_packet(0x15, bytearray([0, 3, 5])), C.make_packet(0x15, bytearray([1] + first)),
               C.make_packet(0x15, bytearray([2] + [0] * 3 + [64] + [0] * 9))]
    client = C.Client(SimpleNamespace(address="made-up"))
    client.bleak_client = _FakeBleak({0x15: packets})

    async def run():
        async with client:
            return await client.get_heart_rate_log(datetime(2026, 11, 18, 9, 30))

    log = asyncio.run(run())
    assert log.points == [(datetime(2026, 11, 18, 0, 0), 61), (datetime(2026, 11, 18, 1, 0), 64)]
    assert log.heart_rates_with_times()[0] == (61, datetime(2026, 11, 18, 0, 0))


def test_client_roundtrip_with_tap_and_guard(tmp_path):
    replies = {
        0x03: [C.make_packet(0x03, bytearray([82, 1]))],
        0x01: [C.make_packet(0x01, bytearray([0]))],
        0x15: [C.make_packet(0x15, bytearray([0xFF]))],
    }
    fake = _FakeBleak(
        replies,
        char_values={C.DEVICE_HW_UUID: b"RT09_V3.1\x00", C.DEVICE_FW_UUID: b"RT09_3.10.22"},
    )
    record = tmp_path / "packets.txt"
    client = C.Client(SimpleNamespace(address="00:00:00:00:00:00"), record_to=record)
    client.bleak_client = fake
    R.guard_writes(client.bleak_client)
    tap = R.Tap(client)

    async def run():
        async with client:
            bat = await client.get_battery()
            await client.set_time(datetime(2026, 11, 18, 7, 30, 45))
            info = await client.get_device_info()
            hr_log = await client.get_heart_rate_log(datetime(2026, 11, 18))
            return bat, info, hr_log

    bat, info, hr_log = asyncio.run(run())
    assert bat == C.BatteryInfo(battery_level=82, charging=True)
    assert info == {"hw_version": "RT09_V3.1", "fw_version": "RT09_3.10.22"}
    assert isinstance(hr_log, C.NoData)
    assert len(tap.packets) == 3
    assert len(record.read_text().strip().splitlines()) == 3
    assert not fake.connected


def test_no_python_file_imports_colmi_r02_client():
    skip = {".git", ".venv", "__pycache__", ".pytest_cache"}
    for path in sorted(REPO.rglob("*.py")):
        if any(part in skip or part.startswith(".venv") for part in path.relative_to(REPO).parts):
            continue
        tree = ast.parse(path.read_text(encoding="utf-8"))
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    assert not alias.name.startswith("colmi_r02_client"), path
            elif isinstance(node, ast.ImportFrom):
                assert not (node.module or "").startswith("colmi_r02_client"), path
    assert "colmi_r02_client" not in (REPO / "requirements.txt").read_text(encoding="utf-8")


def test_set_time_does_not_wait_for_a_reply():
    """As colmi_r02_client did: a ring that does not answer set-time must not fail the sync."""
    fake = _FakeBleak({})          # answers nothing
    client = C.Client(SimpleNamespace(address="00:00:00:00:00:00"))
    client.bleak_client = fake

    async def run():
        async with client:
            await asyncio.wait_for(client.set_time(datetime(2026, 11, 18, 7, 30, 45)), 0.5)

    asyncio.run(run())
    assert fake.written == [(C.UART_RX_UUID, bytes(C.set_time_packet(datetime(2026, 11, 18, 7, 30, 45))))]
