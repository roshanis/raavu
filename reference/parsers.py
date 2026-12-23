# SPDX-License-Identifier: MIT
"""Pure decoders for Colmi ring replies.

The decoders are implemented from docs/PROTOCOL.md. Every function takes raw
bytes and returns plain Python values; nothing does I/O or keeps state.

Two kinds of input exist:
- UART replies: 16-byte packets whose byte 0 is the command id.
- Big-data (V2) frames: 0xBC, type, u16 LE length N, u16 LE CRC, payload.

Except for parse_pref, no function raises on bad input. Short, corrupt or
unrelated packets are skipped and whatever valid data remains is returned.
All datetimes are naive and in the ring's wall-clock time.
"""

from datetime import date, datetime, timedelta
from typing import Iterable, Optional, TypeVar, Union

Packet = Union[bytes, bytearray]
T = TypeVar("T")

STAGES: dict[int, str] = {0x02: "light", 0x03: "deep", 0x04: "rem", 0x05: "awake"}

CMD_HR_LOG = 0x15
CMD_STRESS = 0x37
CMD_HRV = 0x39
CMD_STEPS = 0x43

FRAME_MARKER = 0xBC
FRAME_HEADER_LEN = 6
TYPE_TEMPERATURE = 0x25
TYPE_SLEEP = 0x27
TYPE_SPO2 = 0x2A

NO_DATA = 0xFF
STEPS_HEADER = 0xF0
STEPS_PACKET_LEN = 13  # bytes 0-12; the checksum byte is not needed
SERIES_PACKET_LEN = 15  # bytes 0-14; byte 15 is the checksum, never a value
MINUTES_PER_DAY = 1440
DEFAULT_HR_SLOT_MINUTES = 5
SPO2_BLOCK_LEN = 49  # days_ago + 24 (min, max) pairs
TEMPERATURE_BLOCK_LEN = 50  # days_ago + parameter + 24 (hh:00, hh:30) pairs

# Settings read reply: command id -> (kind, offset of the on/off byte).
PREF_LAYOUT: dict[int, tuple[str, int]] = {
    0x16: ("heart_rate", 2),
    0x2C: ("spo2", 2),
    0x36: ("stress", 2),
    0x38: ("hrv", 2),
    0x3A: ("temperature", 3),
}
HR_INTERVAL_OFFSET = 3


# ---------------------------------------------------------------- helpers


def _midnight(moment: date) -> datetime:
    """00:00 of the calendar day that ``moment`` falls on."""
    return datetime(moment.year, moment.month, moment.day)


def _days_back(moment: date, days: int) -> Optional[datetime]:
    """00:00 of the day ``days`` before ``moment``'s date, or None if unrepresentable."""
    try:
        return _midnight(moment) - timedelta(days=days)
    except OverflowError:
        return None


def _bcd(byte: int) -> Optional[int]:
    """Decode one BCD byte, or None when a nibble is above 9."""
    high, low = byte >> 4, byte & 0x0F
    return None if high > 9 or low > 9 else high * 10 + low


def _u16(data: Packet, offset: int) -> int:
    return data[offset] | data[offset + 1] << 8


def _in_order(rows: dict[datetime, T]) -> list[tuple[datetime, T]]:
    return sorted(rows.items())


# ------------------------------------------------------- activity (0x43)


def _step_row(packet: bytes, scale: Optional[int]) -> Optional[tuple[datetime, int, Optional[int], int]]:
    """Decode one 0x43 data packet into (start, steps, calories, metres), or None.

    With no scale (the reply's header never arrived) calories is None: the raw field could be a tenth
    of the real value, so it is left out rather than guessed."""
    if len(packet) < STEPS_PACKET_LEN or packet[4] >= 96:
        return None
    year, month, day = (_bcd(b) for b in packet[1:4])
    if year is None or month is None or day is None:
        return None
    try:
        midnight = datetime(2000 + year, month, day)
    except ValueError:
        return None
    start = midnight + timedelta(minutes=15 * packet[4])
    calories = None if scale is None else _u16(packet, 7) * scale
    return start, _u16(packet, 9), calories, _u16(packet, 11)


def parse_steps(packets: Iterable[Packet]) -> list[tuple[datetime, int, Optional[int], int]]:
    """0x43 replies -> (slot start, steps, calories, distance_m), one row per slot.

    Calories is None in every row when no header came with the data (a lost or damaged first packet):
    the scale flag is in the header, so the calories could be ten times too small (docs/CHAOS.md)."""
    ours = [bytes(pk) for pk in packets if len(pk) >= 2 and pk[0] == CMD_STEPS and pk[1] != NO_DATA]
    # The scale flag may arrive after the data it applies to.
    headers = [pk for pk in ours if pk[1] == STEPS_HEADER]
    if not headers:
        scale = None
    else:
        scale = 10 if any(len(pk) > 3 and pk[3] == 1 for pk in headers) else 1
    rows: dict[datetime, tuple[int, int, int]] = {}
    for packet in ours:
        if packet[1] == STEPS_HEADER:
            continue
        row = _step_row(packet, scale)
        if row is not None:
            rows.setdefault(row[0], row[1:])
    return [(when, *values) for when, values in _in_order(rows)]


def _sound(packet: bytes) -> bool:
    """Whether a UART packet arrived undamaged: 16 bytes with the right checksum."""
    return len(packet) == 16 and packet[15] == sum(packet[:15]) & 0xFF


def steps_dates(packets: Iterable[Packet]) -> set[date]:
    """The ring's dates in the undamaged data packets of 0x43 replies, whole or not."""
    return {when.date() for when, *_ in parse_steps(pk for pk in map(bytes, packets) if _sound(pk))}


def steps_reply_complete(packets: Iterable[Packet]) -> bool:
    """Whether `packets` are one whole 0x43 reply: either the "no data" packet, or a header and every data
    packet it was cut into (docs/PROTOCOL.md 6.1). The same packet received twice counts once.

    parse_steps keeps what it can from a cut-off reply. This says whether anything is missing or doesn't
    belong: no reply, an error reply, a header alone, a lost or damaged packet, a packet of another day
    (a late one from the request before can fill a gap) or two packets for one slot all give False."""
    ours = [bytes(pk) for pk in packets]
    if not ours or any(pk[0] != CMD_STEPS or not _sound(pk) for pk in ours):
        return False
    if any(pk[1] == NO_DATA for pk in ours):
        return all(pk[1] == NO_DATA for pk in ours)
    data = {pk for pk in ours if pk[1] != STEPS_HEADER}
    if len(set(ours)) - len(data) != 1 or any(_step_row(pk, None) is None for pk in data):
        return False  # no header or two that disagree, or a date or slot that can't be right
    if len({pk[1:4] for pk in data}) != 1 or len({pk[4] for pk in data}) != len(data):
        return False
    # Every packet gives the same total, and each place from 0 to total - 1 is filled once.
    return {pk[6] for pk in data} == {len(data)} and {pk[5] for pk in data} == set(range(len(data)))


# ------------------------------------- slot series: HR, stress and HRV


def _read_series(
    packets: Iterable[Packet], command: int, first_offset: int
) -> tuple[dict[int, int], Optional[int], bool]:
    """Collect one slot-indexed series.

    Sub-index 1 carries values from ``first_offset`` to byte 14; each later
    sub-index carries 13 values from byte 2. Returns the first valid value per
    slot index, the last non-zero header byte 3, and whether a 0xFF packet came.
    """
    first_count = SERIES_PACKET_LEN - first_offset
    values: dict[int, int] = {}
    header_minutes: Optional[int] = None
    saw_end = False
    for packet in packets:
        if len(packet) < 2 or packet[0] != command:
            continue
        sub = packet[1]
        if sub == NO_DATA:
            saw_end = True
        elif sub == 0:
            if len(packet) > 3 and packet[3]:
                header_minutes = packet[3]
        elif len(packet) >= SERIES_PACKET_LEN:
            offset, slot = (first_offset, 0) if sub == 1 else (2, first_count + 13 * (sub - 2))
            for i, value in enumerate(packet[offset:SERIES_PACKET_LEN]):
                if value not in (0, NO_DATA):
                    values.setdefault(slot + i, value)
    return values, header_minutes, saw_end


def _place(values: dict[int, int], day: date, slot_minutes: int) -> list[tuple[datetime, int]]:
    """Turn slot indexes into timestamps, dropping slots that start at or after 24:00."""
    midnight = _midnight(day)
    return [
        (midnight + timedelta(minutes=index * slot_minutes), value)
        for index, value in sorted(values.items())
        if index * slot_minutes < MINUTES_PER_DAY
    ]


def parse_hr_log(packets: Iterable[Packet], day: date) -> list[tuple[datetime, int]]:
    """0x15 replies for ``day`` -> (slot start, bpm)."""
    values, header_minutes, saw_end = _read_series(packets, CMD_HR_LOG, 6)
    if saw_end:
        return []
    return _place(values, day, header_minutes or DEFAULT_HR_SLOT_MINUTES)


def parse_stress(packets: Iterable[Packet], day: date) -> list[tuple[datetime, int]]:
    """0x37 replies -> (30-minute slot start, stress 1-100)."""
    return _place(_read_series(packets, CMD_STRESS, 3)[0], day, 30)


def parse_hrv(packets: Iterable[Packet], day: date) -> list[tuple[datetime, int]]:
    """0x39 replies -> (30-minute slot start, HRV in ms)."""
    return _place(_read_series(packets, CMD_HRV, 3)[0], day, 30)


# ------------------------------------------------------- big-data frames


def reassemble_bigdata(chunks: Iterable[Packet]) -> list[bytes]:
    """Join notification payloads and cut them into complete frames."""
    stream = bytearray()
    for chunk in chunks:
        stream.extend(chunk)
    frames: list[bytes] = []
    position = 0
    while True:
        start = stream.find(FRAME_MARKER, position)
        if start < 0 or start + FRAME_HEADER_LEN > len(stream):
            return frames
        end = start + FRAME_HEADER_LEN + _u16(stream, start + 2)
        if end > len(stream):
            return frames
        frames.append(bytes(stream[start:end]))
        position = end


def _payload(frame: Packet, frame_type: int) -> Optional[bytes]:
    """The payload of a frame of the given type, as far as it is present; else None."""
    if len(frame) < FRAME_HEADER_LEN or frame[1] != frame_type:
        return None
    return bytes(frame[FRAME_HEADER_LEN:FRAME_HEADER_LEN + _u16(frame, 2)])


def parse_spo2(frame: Packet, now: date) -> list[tuple[datetime, int]]:
    """0x2A frame -> (hour start, mean of min and max %)."""
    payload = _payload(frame, TYPE_SPO2) or b""
    readings: dict[datetime, int] = {}
    for block in range(0, len(payload), SPO2_BLOCK_LEN):
        days_ago = payload[block]
        midnight = _days_back(now, days_ago)
        pairs = payload[block + 1:block + SPO2_BLOCK_LEN]
        for hour, (low, high) in enumerate(zip(pairs[0::2], pairs[1::2])):
            if midnight is not None and low and high:
                readings.setdefault(midnight + timedelta(hours=hour), round((low + high) / 2))
        if days_ago == 0:  # today's block is the last one
            break
    return _in_order(readings)


def parse_temperature(frame: Packet, now: date) -> list[tuple[datetime, float]]:
    """0x25 frame -> (hh:00 or hh:30, degrees C rounded to 0.1)."""
    payload = _payload(frame, TYPE_TEMPERATURE)
    if payload is None or len(payload) < TEMPERATURE_BLOCK_LEN:
        return []
    readings: dict[datetime, float] = {}
    for block in range(0, len(payload), TEMPERATURE_BLOCK_LEN):
        midnight = _days_back(now, payload[block])
        # Byte block+1 is the parameter byte; each value after it is one half hour.
        for half_hour, value in enumerate(payload[block + 2:block + TEMPERATURE_BLOCK_LEN]):
            if midnight is not None and value:
                when = midnight + timedelta(minutes=30 * half_hour)
                readings.setdefault(when, round(value / 10 + 20, 1))
    return _in_order(readings)


def _sleep_session(
    days_ago: int, start_minute: int, end_minute: int, stage_bytes: bytes, now: date
) -> Optional[dict]:
    """Build one session, or None when its days fall outside datetime's range."""
    end_day = _days_back(now, days_ago)
    start_day = _days_back(now, days_ago + (start_minute > end_minute))
    if end_day is None or start_day is None:
        return None
    start = start_day + timedelta(minutes=start_minute)
    stages: list[tuple[datetime, str, int]] = []
    cursor = start
    for code, minutes in zip(stage_bytes[0::2], stage_bytes[1::2]):
        if not minutes:
            continue
        stages.append((cursor, STAGES.get(code, f"0x{code:02X}"), minutes))
        try:
            cursor += timedelta(minutes=minutes)
        except OverflowError:
            break  # later stages would start after datetime.max
    return {"start": start, "end": end_day + timedelta(minutes=end_minute), "stages": stages}


def parse_sleep(frame: Packet, now: date) -> list[dict]:
    """0x27 frame -> sessions {start, end, stages: [(start, stage, minutes)]}."""
    payload = _payload(frame, TYPE_SLEEP)
    if not payload:
        return []
    sessions: list[dict] = []
    position = 1
    for _ in range(payload[0]):
        if position + 2 > len(payload):
            break
        days_ago, length = payload[position], payload[position + 1]
        record_end = position + 2 + length  # L counts from the start-minute field
        if length < 4 or record_end > len(payload):
            break
        start_minute, end_minute = _u16(payload, position + 2), _u16(payload, position + 4)
        if start_minute >= MINUTES_PER_DAY or end_minute >= MINUTES_PER_DAY:
            break
        session = _sleep_session(days_ago, start_minute, end_minute, payload[position + 6:record_end], now)
        if session is not None:
            sessions.append(session)
        position = record_end
    return sorted(sessions, key=lambda session: session["start"])


# --------------------------------------------------------------- settings


def parse_pref(packet: Packet) -> dict:
    """Decode a logging-settings read reply; raise ValueError if it is not one."""
    if not packet or packet[0] not in PREF_LAYOUT:
        raise ValueError("not a settings reply")
    kind, flag_offset = PREF_LAYOUT[packet[0]]
    needed = HR_INTERVAL_OFFSET if kind == "heart_rate" else flag_offset
    if len(packet) <= needed:
        raise ValueError("settings reply too short")
    result: dict = {"kind": kind, "enabled": packet[flag_offset] == 1}
    if kind == "heart_rate":
        result["interval_min"] = packet[HR_INTERVAL_OFFSET]
    return result
