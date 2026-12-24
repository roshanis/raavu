# Colmi ring BLE protocol: data-format reference

A description of the bytes on the wire, written as facts about the format. It
contains no code. Protocol knowledge comes from Gadgetbridge and colmi_r02_client
and was confirmed against captures from a Colmi R09. All example values in this
document are illustrative, not real readings.

Conventions: bytes are written in hex. "u16 LE" / "u32 LE" mean unsigned
little-endian integers. Offsets are zero-based from the first byte of a packet
(or of a payload, where stated).

---

## 1. Transport

| Service | Characteristic | Direction | Use |
|---|---|---|---|
| `6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E` ("UART") | `6E400002-…` | host → ring, write without response | 16-byte commands |
| | `6E400003-…` | ring → host, notify | 16-byte replies and unsolicited events |
| `DE5BF728-D711-4E47-AF26-65E3012A5DC7` ("V2") | `DE5BF72A-…` | host → ring, write | variable-length "big data" requests |
| | `DE5BF729-…` | ring → host, notify | variable-length "big data" replies |
| `0000180A-…` (Device Information) | `2A27` | read | hardware revision string, e.g. `RT09_V3.1` |
| | `2A26` | read | firmware revision string, form `RT09_<version>_<yymmdd>` |

The ring also exposes a HID-over-GATT service (pointer and consumer-control
reports). Nothing in this project reads it. On macOS, discovering it can lead
the OS to bond the ring as a Bluetooth mouse (see §9).

## 2. UART framing

Every UART packet in either direction is **exactly 16 bytes**:

| Offset | Meaning |
|---|---|
| 0 | command id |
| 1 – 14 | payload; unused bytes are 0x00 |
| 15 | checksum: the sum of bytes 0–14, keeping only the low 8 bits |

A reply carries the same command id as its request. A reply whose command id
has the high bit set (id | 0x80) signals an error. Several replies can follow
one request; each history type below defines how the sequence starts and ends.

## 3. Big-data framing (V2 service)

Requests and replies share one header:

| Offset | Meaning |
|---|---|
| 0 | 0xBC (frame marker) |
| 1 | data type: 0x25 temperature, 0x27 sleep, 0x2A SpO2 |
| 2 – 3 | payload length N, u16 LE |
| 4 – 5 | CRC-16/MODBUS of the payload, u16 LE |
| 6 – (6+N−1) | payload |

A reply frame can arrive split across several notifications. Concatenate
notifications in arrival order. The frame is complete once 6 + N bytes have
arrived; any further bytes start a new frame (again beginning with 0xBC).
Always route a reply by its byte 1, not by which request was sent last: a late
reply can arrive while a different request is outstanding.

## 4. Ring clock and time mapping

- **Set time, command 0x01.** Payload bytes 1–7: year − 2000, month, day, hour,
  minute, second, each one **BCD**-encoded byte, then a language byte
  (1 = English, 0 = Chinese).
- The ring keeps a naive wall clock with no time-zone knowledge. Every
  timestamp, day boundary and slot index in the history data is relative to
  whatever wall time was last written. This project writes local wall time, so
  all history is local time.
- Writing UTC instead shifts every slot by the UTC offset, so steps logged at
  14:00 local show up at 20:00 for a UTC−6 user.
- Moving the clock backwards was observed to discard the current day's
  activity data.
- "days_ago" parameters and fields count calendar days back from the ring's
  current date: 0 = today. The ring keeps about 7 days of history.

## 5. Status and settings (UART)

### Battery (0x03)
Request: no payload. Reply byte 1 = charge percent (0–100). Byte 2 = 1 when on
the charger, 0 otherwise.

### Logging settings
Each background-logging feature has a read form and a write form. A write may
be answered by a short acknowledgement that carries no settings, so verify by
reading back.

| Feature | Command | Read request payload | Reply fields | Write request payload |
|---|---|---|---|---|
| Heart rate | 0x16 | `01` | byte 2: 1 = on, 2 = off; byte 3: interval in minutes | `02, (1 on / 2 off), minutes` |
| SpO2 | 0x2C | `01` | byte 2: 1 = on, 0 = off | `02, (1 / 0)` |
| Stress | 0x36 | `01` | byte 2: 1 = on, 0 = off | `02, (1 / 0)` |
| HRV | 0x38 | `01` | byte 2: 1 = on, 0 = off | `02, (1 / 0)` |
| Temperature | 0x3A | `03, 01` | byte 1 = 0x03; byte 3: 1 = on, 0 = off | `03, 02, (1 / 0)` |

The heart-rate interval accepted by companion apps is 5–60 minutes in steps of
5. On the R09 the HR read reply also carried 0x05 in byte 4; its meaning is
unknown. The SpO2 read reply carried 0x1E in byte 3; also unknown.

## 6. History over UART

### 6.1 Activity: steps, calories, distance (0x43)
Request payload: `days_ago, 0F, 00, 5F, 01`.

Reply sequence:
- **No data:** a single reply with byte 1 = 0xFF.
- **Header:** byte 1 = 0xF0. Byte 3 is a calorie-scale flag: when it is 1, the
  calorie field in data packets must be multiplied by 10. With the flag set,
  the resulting magnitude matches small calories (1 kcal = 1000). Byte 2 is a
  count; its exact meaning isn't confirmed.
- **Data packets:** one per 15-minute slot that has activity.

| Offset | Meaning |
|---|---|
| 1, 2, 3 | year − 2000, month, day, each in BCD |
| 4 | slot index within the day, 0–95; slot k starts at k × 15 minutes after 00:00 |
| 5 | this packet's index, 0-based |
| 6 | total number of data packets |
| 7 – 8 | calories, u16 LE (apply the header's scale flag) |
| 9 – 10 | steps, u16 LE |
| 11 – 12 | distance in metres, u16 LE |

The sequence is complete when byte 5 = byte 6 − 1. Dates come from the packets
themselves, not from the request. A non-BCD date byte or a slot index ≥ 96
means the packet is corrupt.

### 6.2 Heart-rate log (0x15)
Request payload: a u32 LE count of seconds since 1970-01-01 00:00 for the
requested day's 00:00 in ring wall-clock time. Treat the wall clock as if it
were UTC when computing this.

Replies (byte 1 = sub-index):
- 0xFF: no data for that day.
- 0x00: header. Byte 2 = total number of packets in the reply sequence. Byte 3
  = slot length in minutes (observed: 5).
- 0x01: bytes 2–5 hold a u32 LE timestamp, then bytes 6–14 hold the first
  **9** slot values.
- 0x02 and up: bytes 2–14 hold the next **13** slot values each.

Slot values are beats per minute; 0 = no reading. Slot i (counting from 0
across all data packets) is at 00:00 + i × slot length. Each packet's position
in the day follows from its sub-index, so a lost packet must not shift the
slots after it. A day has at most 1440 / slot-length slots; ignore values
beyond that. The last packet has sub-index = header byte 2 − 1.

### 6.3 Stress (0x37) and HRV (0x39)
- Stress request: no payload; always returns today.
- HRV request: payload = days_ago as u32 LE.

Both use the same reply layout, with byte 1 = sub-index:
- 0x00: header (byte 2 = a count; not needed for decoding).
- 0xFF: no data, or end of data.
- 0x01: byte 2 is a parameter (observed 0x1E = 30, matching the slot
  minutes). Bytes 3–14 hold **12** values.
- 0x02 and up: bytes 2–14 hold **13** values each.

Values form a series of **30-minute slots from 00:00** of the day: packet 1
covers slots 0–11, packet 2 slots 12–24, packet 3 slots 25–37, packet 4 slots
38–50. Slots at or beyond 24:00 don't exist (only the first 48 matter).
- Stress values: 1–100.
- HRV values: milliseconds.
- 0 means no reading. 0xFF is invalid.

## 7. History over V2 (big data)

All three requests use a 1-byte payload:

| Data | Request bytes |
|---|---|
| SpO2 | `BC 2A 01 00 FF 00 FF` |
| Sleep | `BC 27 01 00 FF 00 FF` |
| Temperature | `BC 25 01 00 3E 81 02` |

### 7.1 SpO2 (0x2A)
The payload is a series of day blocks, oldest first:
- `days_ago` (1 byte)
- then 24 hourly pairs `(min %, max %)` for hours 00–23

The block with days_ago = 0 is the last one; the payload may also simply end.
A pair with a zero means no reading for that hour. A sensible hourly value is
the mean of min and max. An empty reply has payload length 0.

### 7.2 Skin temperature (0x25)
Payload: a series of day blocks:
- `days_ago` (1 byte)
- one parameter byte (observed 0x1E)
- 24 hourly pairs `(value at hh:00, value at hh:30)`

The R09 (firmware RT09) answers the request with one frame per day: three
separate 0x25 frames, each with a 50-byte payload holding one day block, in
the order days_ago 02, 01, 00. Each frame's own days_ago gives its day, counted
back from when the reply arrived. Keep every 0x25 frame that arrives for the
request, not only the first; the frame with days_ago 00 is the last one. A
reply that holds several day blocks in one frame decodes the same way.

Temperature in °C = value / 10 + 20, a resolution of 0.1 °C over 20.0–45.5 °C.
A zero means no reading. A payload shorter than 50 bytes means no data: the
empty reply observed was the 2-byte payload `00 1E`.

### 7.3 Sleep (0x27)
- Payload byte 0 = number of day records that follow. 0 means no sleep data
  (an empty reply is the 1-byte payload `00`).
- Each record:

| Field | Size | Meaning |
|---|---|---|
| days_ago | 1 | day the session **ended** on |
| L | 1 | record length in bytes, counted from the start-minute field: 4 + 2 × (number of stages) |
| start | u16 LE | sleep start, minute of day 0–1439 |
| end | u16 LE | wake time, minute of day 0–1439 |
| stages | (L − 4) / 2 pairs | `(stage code, duration in minutes)` in time order |

- If start > end, the session began on the previous calendar day.
- Stage codes: 0x02 light, 0x03 deep, 0x04 REM, 0x05 awake. Treat any other
  code as unknown, not as sleep.
- Stage start times are cumulative from the session start. A zero-minute pair
  carries no time.
- Durations normally add up to about end − start.
- Minute values ≥ 1440, or a record extending past the payload end, indicate
  corruption.
- Recent nights are re-sent on every request and may be revised, so the start
  can move by a few minutes.

## 8. Live readings and events (UART)

| Purpose | Bytes |
|---|---|
| Start real-time heart rate | `69, 01, 01`; the Mac tool sends `69, 01, 00` |
| Keep it running (send if no reading for ~2 s) | `1E, 33` |
| Stop real-time heart rate | `6A, 01, 00, 00` |
| Start / stop real-time SpO2 | `69, 03, 25` / `6A, 03, 00, 00` |

- Readings arrive as 0x69 packets: byte 1 = kind (1 HR, 3 SpO2), byte 2 =
  error code (0 = OK), byte 3 = value.
- Error 1 was observed when the ring was on its charger or not worn.
- Always send the stop. Otherwise the optical sensor may keep running.

Unsolicited packets seen on the UART notify characteristic:
- 0x73 (device event): byte 1 = event kind.
  - 0x0C: battery update, byte 2 = percent, byte 3 = charging.
  - 0x01: new HR data available.
  - 0x03: new SpO2 data.
  - 0x04: new step data.
  - 0x12: live activity.
- 0x2F: packet-size indicator, sent around connection time (byte 1 observed
  0xF4 = 244).
- 0x02: button / gesture event on models that have one. Never observed on the
  R09, even while tapping.

Commands this project never sends: 0x08 (power off) and 0xFF (factory reset).

## 9. Quirks seen on the R09

- **Advertising:** service UUID 0xFEE7, plus manufacturer data under company
  id 0x1234 whose bytes are FE E7 followed by the device's MAC address. The
  name has the form `R09_XXXX`. A new R09 (December 2026, box marked "Ring 2")
  names itself `COLMI Ring 2`; its name doesn't tell the model.
- **macOS HID bond:** if a host discovers every GATT service, macOS may bond
  the ring as a HID mouse and keep reconnecting it. While held this way, the
  ring stops advertising. A host app can still use the link by asking the OS
  for already-connected peripherals that offer the UART service.
- **Slow first connection:** after a long idle period, a connection can take
  about 40 s to finish service discovery. Later ones take under 1 s.
- **One central at a time:** while the vendor phone app holds the ring, other
  hosts can't use it.
- **Calorie magnitudes:** these imply small calories after the ×10 scale (see
  §6.1).
- **Battery gauge:** the percentage is coarse near the ends of its range.
  Readings taken right after charging can drop quickly at first.
