# Security policy

## Reporting a problem

Please report security problems privately. On the repository's GitHub page, open the **Security** tab and choose **Report a vulnerability**. Do not open a public issue for a security problem.

Do not include health readings, your ring's name or address, or home-folder paths in the report. See [docs/PRIVACY.md](docs/PRIVACY.md).

This is a hobby project maintained in spare time. There is no promised response time, but we aim to reply within two weeks. Only the latest code on `main` is supported.

Please give us a reasonable time to fix a problem before you talk about it in public.

## In scope

The code in this repository, for example:

- a way to make the scripts write something to the ring that the write guard should have refused;
- a way for the sync to delete or damage stored data;
- anything that sends data off the phone or the computer, other than what docs/PRIVACY.md describes (the phone's backups folder and Apple Health, both off until switched on);
- problems in the Mac scripts (`scripts/`), such as a backup that could replace a good copy;
- in the iPhone app: a way to make it write something to the ring that its guard (`ios/RingKit/Sources/RingGuard`) should have refused, to read its stored readings from outside the app, or to make it send data anywhere other than the places described in docs/PRIVACY.md (Apple Health, a backup folder the user chooses, and manual shares from Report for your doctor, Share plain data or All your days in one file; Ask Raavu's optional Apple Intelligence suggestions run on-device and send nothing);
- a secret, health reading or device identifier committed to this repository by mistake.

Problems in macOS, in the ring's firmware or in dependencies belong with their makers. You are welcome to tell us about them too.

## Known limit of the hardware

The ring has no pairing security. While it is not connected, anyone within Bluetooth range with suitable software can connect to it and read the history it stores. This is a property of the ring, with any app. This project cannot fix it.

## The write guard

`reference/ring_guard.py` is the single check for every packet this project's Python code writes to the ring with a GATT write. `reference/read_connected.py` (`guard_writes`) replaces the Bluetooth library's low-level write function with one that calls the guard first, so every write made through `reference/ring_client.py` or `bleak` is checked too. Every packet, sent or refused, is appended to `logs/ring-tx.log`.

The guard refuses:

- any write to a characteristic other than the UART write characteristic and the big-data (V2) write characteristic;
- a UART packet that is not exactly 16 bytes, or whose last byte is not the correct checksum;
- these UART commands, by name: `0x08` (power off), `0xFF` (factory reset), `0xC9` and `0xCA` (unknown, firmware), `0x7F` (unknown), `0x80` (error-flag id);
- any other UART command that is not on the allow-list;
- a "delete" operation (`0x03`) on the heart-rate, SpO2, stress and HRV settings commands (`0x16`, `0x2C`, `0x36`, `0x38`), and on the temperature setting (`0x3A` with byte 2 = `0x03`, the form `3A 03 03`);
- any other packet for one of those five settings commands that is not exactly a read or a write that `docs/PROTOCOL.md` records. A read is the recorded read request with `00` in every other payload byte. A write carries the recorded write operation, one of the two on/off values recorded for that setting and, for heart rate, an interval of 5 to 60 minutes in steps of 5, with `00` in every other payload byte;
- any big-data request other than the three exact history requests (SpO2, sleep, temperature).

The UART allow-list:

| Id | Use |
|---|---|
| `0x01` | set time |
| `0x03` | battery |
| `0x15` | heart-rate log |
| `0x16` | heart-rate setting |
| `0x1E` | real-time keep-alive |
| `0x2C` | SpO2 setting |
| `0x36` | stress setting |
| `0x37` | stress history |
| `0x38` | HRV setting |
| `0x39` | HRV history |
| `0x3A` | temperature setting |
| `0x43` | activity history |
| `0x69` | real-time start |
| `0x6A` | real-time stop |

Limits of the guard:

- It covers the Python code paths in this repository that connect through `reference/read_connected.py` or call `guard_writes` (`reference/ring_sync.py`, `reference/read_connected.py`, `reference/ring_client.py`, `tools/diag.py`, `tools/probe.py`).
- `tools/unpair_ring.py` writes nothing to the ring, but it changes the Mac's Bluetooth pairings.
- It checks GATT writes only. Subscribing to notifications, which macOS does by writing a small setting on the ring, is not checked. `reference/read_connected.py` and `tools/probe.py` subscribe to every characteristic that offers notifications.
- For a UART command that is not one of the five settings commands, it checks which command the packet uses, its length and its checksum, not the values in it. For example, it does not check the date in a set-time packet or the day number in a history request.

In addition, while a sync runs, the database refuses any delete from the `samples` and `raw_packets` tables (`store.no_deletes`), so a sync can only add or update readings and raw replies there. Sleep sessions are the exception: when the ring sends a night again, the sync replaces the stored session that overlaps it or has the same start. The raw replies are kept, so `reference/ring_sync.py --reparse` (and `RingHistory.reparse()` on iPhone) can rebuild them.
