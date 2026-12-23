# `parsers` module: interface contract

The rest of the project relies on the `parsers` module exposing exactly the
names below. Byte layouts are described in [PROTOCOL.md](PROTOCOL.md). The
module must be **pure**: no I/O, no Bluetooth, no database, no global state.

## Conventions

- **Packets** are `bytes` (callers may also pass `bytearray`). UART packets are
  normally 16 bytes, but **any length**, including empty, must be tolerated.
- **Datetimes** are naive `datetime.datetime` in ring wall-clock time. Results
  have second and microsecond 0.
- **Ordering:** results are returned in chronological order of the timestamps
  they carry, except where stated.
- **Never raise on bad input.** Short, truncated, corrupt, out-of-range or
  unrelated packets are skipped. The function returns whatever valid data
  remains, or `[]`. This is part of the contract: the fuzz tests feed random
  bytes and fail on any exception.

## UART history

| Function | Arguments | Returns |
|---|---|---|
| `parse_steps(packets)` | iterable of 0x43 reply packets | `list[tuple[datetime, int steps, int calories, int distance_m]]`, one per 15-minute slot |
| `steps_reply_complete(packets)` | the 0x43 replies to one request | `bool`: nothing is missing |
| `steps_dates(packets)` | 0x43 replies, whole or not | `set[date]`: the dates in the undamaged data packets |
| `parse_hr_log(packets, day)` | 0x15 replies; `day`: any datetime on the requested day | `list[tuple[datetime, int bpm]]` |
| `parse_stress(packets, day)` | 0x37 replies; `day` as above | `list[tuple[datetime, int]]`, 30-minute slots |
| `parse_hrv(packets, day)` | 0x39 replies; `day` as above | `list[tuple[datetime, int ms]]`, 30-minute slots |

Required behaviour:
- **Foreign packets:** packets whose byte 0 isn't the function's command are
  ignored.
- **parse_steps:**
  - The date comes from the packet's BCD bytes. Slot k starts at 00:00 + 15k
    minutes.
  - `calories` already has the header's ×10 scale applied when the flag is
    set.
  - A packet with a non-BCD date or a slot ≥ 96 is skipped.
  - A 0xFF "no data" reply gives `[]`.
- **steps_reply_complete:**
  - True for a 0xFF "no data" reply with nothing else, and for a header with
    every data packet from 0 to total − 1 (PROTOCOL.md §6.1), in any order. An
    exact repeat of a packet is allowed.
  - False for no reply, an error reply (0xC3), a header alone, two headers that
    differ, a missing or damaged packet, packets of two dates, or two packets
    for one slot. Unlike the other functions, it checks length and checksum,
    and a foreign packet makes it False.
- **parse_hr_log:**
  - Slot length comes from the header (default 5 if absent).
  - Each value's slot is fixed by its packet's sub-index, so a missing packet
    leaves a gap. A duplicated packet doesn't add rows.
  - Values of 0 and 0xFF are dropped. Slots at or after 24:00 are dropped.
  - Any 0xFF sub-index packet means the whole result is `[]`.
- **parse_stress / parse_hrv:**
  - Values of 0 and 0xFF are dropped, as are slots at or after 24:00.
  - Header (sub 0) and end (sub 0xFF) packets carry no values.
- The `day` argument contributes only its date. Its time of day is ignored.

## Big data (V2)

| Function | Arguments | Returns |
|---|---|---|
| `reassemble_bigdata(chunks)` | iterable of notification payloads in arrival order | `list[bytes]` of complete frames (header + payload), in order |
| `parse_spo2(frame, now)` | one frame; `now` = when the reply arrived | `list[tuple[datetime, int percent]]`, hourly |
| `parse_temperature(frame, now)` | one frame; `now` as above | `list[tuple[datetime, float °C]]`, at :00 and :30, rounded to 0.1 |
| `parse_sleep(frame, now)` | one frame; `now` as above | `list[dict]` with keys `start`, `end` (datetime) and `stages` |

Required behaviour:
- **reassemble_bigdata:**
  - Concatenates the chunks and splits them into frames using the length
    field.
  - An incomplete trailing frame is not returned.
  - Bytes that can't start a frame (first byte isn't 0xBC) are discarded.
- **Frame type:** each `parse_*` returns `[]` when the frame's type byte isn't
  its own (0x2A SpO2, 0x25 temperature, 0x27 sleep). Callers rely on this to
  route frames safely.
- **Days:** `days_ago` is counted back from `now`'s date.
- **parse_spo2:** each hour's value is the mean of min and max, rounded with
  Python's `round()` (halves go to the even number, so 96.5 → 96). Hours with
  a zero are dropped.
- **parse_temperature:** a payload shorter than 50 bytes gives `[]`.
- **parse_sleep:**
  - `stages` is `list[tuple[datetime start, str stage, int minutes]]`, where
    stage is `"light"`, `"deep"`, `"rem"` or `"awake"`, or `"0xNN"` for an
    unknown code.
  - Zero-minute stages are omitted. Stage starts are cumulative from the
    session start.
  - `start` falls on the previous day when start-minute > end-minute.
  - A record with minute values ≥ 1440, or one running past the payload end,
    stops parsing. Records already parsed are kept.

## Settings

| Function | Arguments | Returns |
|---|---|---|
| `parse_pref(packet)` | one settings read reply (0x16, 0x2C, 0x36, 0x38 or 0x3A) | `{"kind": "heart_rate"/"spo2"/"stress"/"hrv"/"temperature", "enabled": bool}`, plus `"interval_min": int` for heart rate |

`parse_pref` is the one function that raises `ValueError`, and only for a
packet that isn't a settings reply. It is used only by tests and diagnostics.

## Constant

- `STAGES: dict[int, str]`, which must be `{0x02: "light", 0x03: "deep", 0x04: "rem", 0x05: "awake"}`.

## Callers

| Caller | Uses |
|---|---|
| `ingest.py` (live sync and `ring_sync.py --reparse`) | all `parse_*` except `parse_pref`, plus `reassemble_bigdata` |
| `ring_sync.py` | `reassemble_bigdata`, to detect when a V2 reply is complete; `steps_reply_complete` and `steps_dates`, before it sets the ring's clock |
| `tests/test_parsers.py`, `tests/test_adversarial_*.py`, `tests/test_vectors.py` | every function except the two for `ring_sync.py` |

`tests/vectors/*.json` hold synthetic input/expected-output pairs for every
function except `steps_reply_complete` and `steps_dates` (`tests/test_ring_sync_incomplete.py`). `tests/vectors-private/`, when present locally, holds the same for
real captures. It is git-ignored and never published. A replacement module is
acceptable when `pytest` passes with both sets present.
