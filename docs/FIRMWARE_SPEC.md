# Raavu Ring Firmware Specification (v1 Draft)

This document defines the firmware requirements for a future custom or ODM-commissioned smart ring running with Raavu. Retail off-the-shelf Colmi rings (`R02`/`R06`/`R09`) run closed-source factory firmware that Raavu reads over the legacy BLE protocol in [PROTOCOL.md](PROTOCOL.md). Every requirement below directly addresses a concrete limitation observed on stock firmware (documented in [PROTOCOL.md](PROTOCOL.md) and [ACCURACY.md](ACCURACY.md)).

Nothing in this document changes the commands sent to existing retail rings.

---

## Design Goals

1. **Privacy & user ownership first**: encrypted local BLE transport, zero required vendor cloud, transparent raw-ish epochs so scoring and sleep staging stay open and auditable on the user's device.
2. **Data integrity over guesswork**: monotonic UTC timestamps, explicit on-finger wear flags, and per-sample signal quality indices (SQI) so the app never mistakes missing or loose-fit data for physiological readings.
3. **Multi-day battery without sacrificing overnight or workout fidelity**: accelerometer-gated adaptive PPG sampling, BLE 5.x 247-byte MTU framing, and sequence-cursor delta sync.

---

## 1. Monotonic UTC Clock & Timezone Safety

- **Problem on stock rings**: Command `0x01` stores a naive local wall clock; crossing timezones shifts slots, daylight saving changes distort sleep times, and setting the clock backward can wipe the current day's steps.
- **Requirement**:
  - Maintain an internal monotonic **UTC Unix timestamp** (`uint32` or `uint64` seconds) driven by a 32.768 kHz crystal oscillator (drift <= 20 ppm).
  - Store timezone offset (`int16` minutes from UTC) separately as a lightweight event record whenever the host updates it; never rewrite or discard buffered sensor records on clock or timezone updates.
  - Reject or clamp backward clock adjustments larger than 60 seconds unless accompanied by a monotonic sequence rollover marker, preserving all buffered history.

## 2. Compact Overnight Epochs (Phone-Side Sleep Staging)

- **Problem on stock rings**: Black-box firmware sleep staging cannot be audited, validated, or improved once shipped.
- **Requirement**:
  - Store fixed-interval **1-minute** (preferred) or **5-minute** overnight epochs whenever rest/sleep motion thresholds trigger, recording:
    - `utc_ts` (`uint32`, epoch start)
    - `motion_count` (`uint16`, 3-axis accelerometer activity count)
    - `motion_peak` (`uint8`, peak acceleration bin)
    - `hr_median_bpm` (`uint8`, `0` = invalid/unworn)
    - `rmssd_ms_x10` (`uint16`, `0` = invalid/motion-rejected)
    - `skin_temp_c_x100` (`int16`, `0.01 °C` resolution)
    - `sqi` (`uint8`, 0..100 optical signal quality)
    - `flags` (`uint8`, bitfield: worn, charging, rest-detected, elevated-motion)
  - Storage cost: ~14 bytes/min -> ~6.7 KB per 8-hour night (~94 KB for 14 nights), fitting easily inside standard 512 KB - 4 MB SPI NOR flash.
  - Support **multiple sleep episodes per 24 hours** (including daytime naps >= 20 min) tagged with unique `session_id`s rather than collapsing to one overnight record.

## 3. Accelerometer-Gated Adaptive PPG Sampling

- **Problem on stock rings**: Fixed 30-minute HR logging is too sparse to count minutes with a raised heart rate and blurs overnight resting HR timing; fixed 5-minute 24/7 polling cuts battery life sharply.
- **Requirement**:
  - Run the ultra-low-power 3-axis accelerometer continuously (25-50 Hz) to gate optical PPG sampling across three states:
    - **Active / workout** (sustained elevated motion or elevated HR >= 60% reserve): sample PPG every **1 to 5 minutes** (or continuous burst mode on user request).
    - **Overnight / rest** (low motion, worn on finger): sample PPG every **5 to 10 minutes** for sharp resting HR nadir timing and overnight HRV.
    - **Sedentary awake**: sample PPG every **15 to 30 minutes** to conserve battery.
  - Record the actual sampling mode and interval in each sample header so the host never guesses duration from sample counts.

## 4. Standard RMSSD HRV & Signal Quality Index (SQI)

- **Problem on stock rings**: `0x39` reports an undocumented 30-minute HRV value that is not verified as RMSSD, and loose-fit readings are indistinguishable from clean readings.
- **Requirement**:
  - Measure optical inter-beat intervals (IBI) over 60-second stationary windows gated by accelerometer stillness.
  - Filter ectopic / motion-artifact beats (e.g., IBI outside 300-2000 ms or > 20% beat-to-beat jump) and compute standard **RMSSD** (`sqrt(mean((IBI[i+1] - IBI[i])^2))`) in tenths of a millisecond.
  - Emit `valid_beat_count` and `sqi` (0..100) alongside every HR and HRV record; discard or flag windows with `sqi < 50`.

## 5. Explicit On-Finger Wear Detection

- **Problem on stock rings**: Off-finger periods look like `0 steps` or missing HR, and a ring sitting near reflective surfaces can produce phantom PPG readings.
- **Requirement**:
  - Use infrared proximity / PPG DC-baseline reflectance plus accelerometer micro-motion to maintain a binary `worn` state.
  - Report `worn_minutes` (`0..15`) in every 15-minute activity slot so the host cleanly distinguishes *ring off finger* from *sedentary awake*.
  - Suppress optical PPG retries while off-finger or on the charger to save battery.

## 6. High-Resolution Skin Temperature (`0.01 °C`)

- **Problem on stock rings**: `0x25` quantizes temperature to `0.1 °C` every 30 minutes, which is coarse relative to `0.2 - 0.5 °C` overnight physiological shifts.
- **Requirement**:
  - Sample an NTC thermistor or digital skin-temperature sensor bonded thermally to the inner shell at **`0.01 °C`** resolution (`int16` in hundredths of a degree Celsius).
  - Log every **5 to 10 minutes** overnight while `worn == true`, skipping the first 5 minutes after placing the ring on the finger to allow thermal equilibration.

## 7. Incremental Delta Sync (BLE 5.x, 247-Byte MTU, 14-Day Buffer)

- **Problem on stock rings**: Tiny 16-byte UART packets re-fetch whole days on every sync, Stress (`0x37`) keeps only today, and history holds ~7 days.
- **Requirement**:
  - Expose a dedicated Raavu GATT Sync Service supporting **BLE 5.x Data Length Extension (DLE)** and **247-byte ATT MTU** (244-byte payload per notification).
  - Assign every stored telemetry record a monotonic `uint64` **sequence number (`seq_id`)**.
  - Provide a single delta-sync request: `READ_SINCE(last_seq_id, max_records)` returning framed, CRC-32-checked batches of new records across all metrics (steps, HR, HRV, temperature, SpO2, stress, epochs, battery events) in chronological order.
  - Buffer at least **14 full days** uniformly across every metric in circular flash storage.

## 8. Calibrated Battery Telemetry

- **Problem on stock rings**: `0x03` reports a coarse, nonlinear percentage that drops quickly right after charging and flattens near low charge.
- **Requirement**:
  - Report:
    - `voltage_mv` (`uint16`, open-circuit / rest-compensated battery voltage in millivolts)
    - `soc_pct_x10` (`uint16`, 0..1000 = 0.0% to 100.0%, temperature-compensated lookup or fuel-gauge IC)
    - `charge_state` (`uint8`: `0 = discharging`, `1 = charging`, `2 = charge_complete`, `3 = fault`)
    - `charge_cycles` (`uint16`, lifetime full-equivalent cycles for battery health diagnostics)
  - Log one battery telemetry point automatically every 60 minutes plus on charger-attach and charger-detach events.

## 9. Clean GATT-Only Advertising (No HID Bonding Trap)

- **Problem on stock rings**: Advertising HID-over-GATT causes macOS and occasionally iOS to pair the ring as a Bluetooth mouse, interfering with background health syncs.
- **Requirement**:
  - Advertise **GATT wellness services only** (Device Information `0x180A`, Battery `0x180F`, and Raavu Sync Service) by default.
  - Keep any touch/gesture HID-over-GATT profile strictly disabled at the factory and opt-in only via an explicit user setting.
  - Use consistent advertising intervals (e.g., 500-1000 ms idle, 100 ms briefly after charger removal) so iOS background reconnection stays fast and low-power.

## 10. Link Security & Signed OTA Firmware Updates

- **Problem on stock rings**: Unencrypted custom UART characteristics allow nearby BLE listeners to read health packets or write settings without authentication.
- **Requirement**:
  - Require **BLE LE Secure Connections** (bonding + AES-CCM link encryption) on all telemetry and configuration characteristics.
  - Support **cryptographically signed DFU/OTA** (e.g., Ed25519 or ECDSA P-256 signature verified by an immutable bootloader with A/B dual-bank rollback on boot failure).
  - Expose firmware version, bootloader version, hardware revision, and protocol version over standard DIS (`0x180A`) characteristics.

---

## Reference GATT Service Blueprint (Draft)

| Service / Characteristic | Properties | Purpose |
|---|---|---|
| `Device Information (0x180A)` | Read | Hardware revision (`2A27`), Firmware revision (`2A26`), Protocol version |
| `Battery Service (0x180F)` | Read, Notify | Standard battery level + custom telemetry characteristic (`voltage_mv`, `soc_pct_x10`, `charge_state`) |
| `Raavu Control` | Write, Indicate (encrypted) | Time sync (UTC + tz offset), sensor profile config, `READ_SINCE(seq_id)`, factory reset |
| `Raavu Data Stream` | Notify (encrypted, 247 MTU) | Framed, CRC-32-checked binary record batches streamed in `seq_id` order |
| `Raavu DFU` | Write, Notify (encrypted) | Dual-bank signed firmware image transfer & activation |

---

## Minimum Acceptance Test Matrix (Before Production Sign-Off)

1. **Timezone & DST travel**: Advance and retard host clock by +/- 12 hours and across DST boundaries; verify zero dropped activity slots and monotonic UTC timestamps.
2. **14-day offline buffer**: Disconnect ring for 14 days under standard adaptive profile, reconnect, verify full delta sync completes in < 15 seconds with zero CRC errors.
3. **Off-finger rejection**: Place ring on desk and dark fabric for 8 hours; verify `worn_minutes == 0` and zero false sleep sessions or HR readings.
4. **Adaptive workout transition**: Simulate 45 minutes of sustained elevated motion + HR; verify automatic switch to <= 5-minute PPG cadence and return to sedentary cadence after rest.
5. **macOS / iOS pairing hygiene**: Pair ring on macOS and iOS; verify OS never classifies the ring as a HID mouse/pointer device.
6. **Power-fail OTA rollback**: Interrupt power at 50% and 95% of DFU transfer; verify bootloader cleanly boots previous bank with zero history loss.
