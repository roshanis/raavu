"""Minimal async BLE client and 16-byte UART packet helpers for Colmi rings.

Implements only the documented Colmi UART framing and commands from docs/PROTOCOL.md
using `bleak` directly, removing the `colmi_r02_client` dependency so the Mac scripts
install and run on Python 3.11, 3.12, 3.13 and newer.
"""
from __future__ import annotations

import asyncio
import calendar
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from bleak import BleakClient

import parsers as P

UART_RX_UUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
UART_TX_UUID = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"
DEVICE_INFO_UUID = "0000180A-0000-1000-8000-00805F9B34FB"
DEVICE_HW_UUID = "00002A27-0000-1000-8000-00805F9B34FB"
DEVICE_FW_UUID = "00002A26-0000-1000-8000-00805F9B34FB"


def _bcd(value: int) -> int:
    if not 0 <= value <= 99:
        raise ValueError(f"BCD value out of range: {value}")
    return ((value // 10) << 4) | (value % 10)


def make_packet(command: int, subdata: bytearray | bytes | None = None) -> bytearray:
    """Build a 16-byte Colmi UART packet with modulo-256 checksum (docs/PROTOCOL.md section 2)."""
    if not 0 <= command <= 255:
        raise ValueError(f"command byte out of range: {command}")
    pkt = bytearray(16)
    pkt[0] = command
    if subdata:
        if len(subdata) > 14:
            raise ValueError(f"subdata too long ({len(subdata)} > 14 bytes)")
        pkt[1 : 1 + len(subdata)] = subdata
    pkt[15] = sum(pkt[:15]) & 0xFF
    return pkt


BATTERY_PACKET = make_packet(0x03)
GET_TODAY_STEPS_PACKET = make_packet(0x43, bytearray([0x00, 0x0F, 0x00, 0x5F, 0x01]))
START_REALTIME_HR_PACKET = make_packet(0x69, bytearray([0x01, 0x00]))
CONTINUE_REALTIME_HR_PACKET = make_packet(0x1E, bytearray([0x33]))
STOP_REALTIME_HR_PACKET = make_packet(0x6A, bytearray([0x01, 0x00, 0x00]))


def set_time_packet(target: datetime) -> bytearray:
    """Build UART 0x01 set-time packet using BCD wall-clock fields (docs/PROTOCOL.md section 4)."""
    sub = bytearray([
        _bcd(target.year - 2000),
        _bcd(target.month),
        _bcd(target.day),
        _bcd(target.hour),
        _bcd(target.minute),
        _bcd(target.second),
        0x01,  # English
    ])
    return make_packet(0x01, sub)


def hr_log_packet(target: datetime) -> bytearray:
    """Build UART 0x15 heart-rate log request for `target`'s calendar midnight (docs/PROTOCOL.md section 6.2)."""
    epoch = calendar.timegm((target.year, target.month, target.day, 0, 0, 0, 0, 0, 0))
    return make_packet(0x15, epoch.to_bytes(4, "little"))


@dataclass(frozen=True)
class BatteryInfo:
    battery_level: int
    charging: bool


class NoData:
    """Marker returned when the ring reports no stored readings for the requested day."""


@dataclass
class HeartRateLog:
    points: list[tuple[datetime, int]]

    def heart_rates_with_times(self) -> list[tuple[int, datetime]]:
        return [(hr, ts) for ts, hr in self.points]


class Client:
    """Thin async wrapper around `bleak.BleakClient` for the Colmi UART and Device Info services."""

    def __init__(self, device_or_address, record_to: Path | None = None):
        self.bleak_client = BleakClient(device_or_address)
        self.record_to = Path(record_to) if record_to is not None else None
        self._record_file = None
        self._queues: dict[int, asyncio.Queue[bytes]] = {}

    async def __aenter__(self) -> Client:
        await self.connect()
        return self

    async def __aexit__(self, *exc) -> bool:
        await self.disconnect()
        return False

    async def connect(self) -> None:
        if self.record_to is not None:
            self._record_file = self.record_to.open("a", encoding="utf-8")
        await self.bleak_client.connect()
        await self.bleak_client.start_notify(UART_TX_UUID, self._handle_tx)

    async def disconnect(self) -> None:
        try:
            await self.bleak_client.disconnect()
        finally:
            if self._record_file is not None:
                self._record_file.close()
                self._record_file = None

    def _handle_tx(self, _characteristic, data: bytearray) -> None:
        raw = bytes(data)
        if self._record_file is not None:
            self._record_file.write(raw.hex(" ") + "\n")
            self._record_file.flush()
        if not raw:
            return
        cmd = raw[0] & 0x7F
        queue = self._queues.get(cmd)
        if queue is not None:
            queue.put_nowait(raw)

    async def send_packet(self, packet: bytes | bytearray) -> None:
        await self.bleak_client.write_gatt_char(UART_RX_UUID, packet, response=False)

    async def _request_one(self, cmd: int, packet: bytes | bytearray, timeout: float = 5.0) -> bytes:
        queue: asyncio.Queue[bytes] = asyncio.Queue()
        self._queues[cmd] = queue
        try:
            await self.send_packet(packet)
            return await asyncio.wait_for(queue.get(), timeout)
        finally:
            self._queues.pop(cmd, None)

    async def get_battery(self, timeout: float = 5.0) -> BatteryInfo:
        reply = await self._request_one(0x03, BATTERY_PACKET, timeout=timeout)
        return BatteryInfo(battery_level=int(reply[1]), charging=bool(reply[2]))

    async def set_time(self, target: datetime) -> None:
        """Sends the set-time packet without waiting for a reply, as colmi_r02_client did: a ring
        that does not answer it must not fail a sync whose history is already stored."""
        await self.send_packet(set_time_packet(target))

    async def get_device_info(self) -> dict[str, str]:
        info: dict[str, str] = {}
        svc = self.bleak_client.services.get_service(DEVICE_INFO_UUID)
        if svc is None:
            return info
        for key, uuid in (("hw_version", DEVICE_HW_UUID), ("fw_version", DEVICE_FW_UUID)):
            ch = svc.get_characteristic(uuid)
            if ch is not None:
                data = await self.bleak_client.read_gatt_char(ch)
                info[key] = bytes(data).decode("utf-8", errors="replace").strip("\x00")
        return info

    async def get_heart_rate_log(self, target: datetime, timeout: float = 10.0) -> HeartRateLog | NoData:
        queue: asyncio.Queue[bytes] = asyncio.Queue()
        self._queues[0x15] = queue
        packets: list[bytes] = []
        try:
            await self.send_packet(hr_log_packet(target))
            expected_total: int | None = None
            loop = asyncio.get_running_loop()
            deadline = loop.time() + timeout
            while loop.time() < deadline:
                wait = min(1.5, max(0.05, deadline - loop.time()))
                try:
                    pkt = await asyncio.wait_for(queue.get(), wait)
                except asyncio.TimeoutError:
                    break
                packets.append(pkt)
                if len(pkt) >= 2 and pkt[1] == 0xFF:
                    return NoData()
                if len(pkt) >= 3 and pkt[1] == 0x00:
                    expected_total = pkt[2]
                elif expected_total is not None and len(pkt) >= 2 and pkt[1] >= expected_total - 1:
                    break
        finally:
            self._queues.pop(0x15, None)
        points = P.parse_hr_log(packets, target.date())
        if not points:
            return NoData()
        return HeartRateLog(points=points)

    async def get_realtime_heart_rate(self, readings_wanted: int = 6, timeout: float = 45.0) -> list[int] | None:
        queue: asyncio.Queue[bytes] = asyncio.Queue()
        self._queues[0x69] = queue
        values: list[int] = []
        loop = asyncio.get_running_loop()
        deadline = loop.time() + timeout
        try:
            await self.send_packet(START_REALTIME_HR_PACKET)
            while len(values) < readings_wanted and loop.time() < deadline:
                try:
                    pkt = await asyncio.wait_for(queue.get(), min(2.0, max(0.05, deadline - loop.time())))
                except asyncio.TimeoutError:
                    await self.send_packet(CONTINUE_REALTIME_HR_PACKET)
                    continue
                if len(pkt) >= 4 and pkt[1] == 0x01 and pkt[2] == 0x00 and pkt[3] > 0:
                    values.append(int(pkt[3]))
                elif len(pkt) >= 3 and pkt[2] != 0x00:
                    return None
        finally:
            self._queues.pop(0x69, None)
            try:
                await self.send_packet(STOP_REALTIME_HR_PACKET)
            except Exception:  # noqa: BLE001 - link may already be gone
                pass
        return values or None
