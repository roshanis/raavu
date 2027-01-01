# RingKit

RingKit is the phone's ring toolkit: the Swift library the Raavu iPhone app uses to sync with the
ring by itself, without the Mac. It holds the packet formats, the guard, the decoders, the database,
the ingest step and the scores. It has no screens. The package's second product, `RingSync`, is the sync
engine: the only code that owns `CBPeripheral`, and it sends only what RingKit's guard allows (see
"RingSync" below).

RingKit uses Foundation only, so it builds and tests on Linux as well as on iOS and macOS:

```sh
swift test --package-path ios/RingKit
```

On Linux, install SQLite's and zlib's headers first (`apt-get install libsqlite3-dev zlib1g-dev`). CI runs the tests on Linux
(`swift` job) and on macOS, and builds the package for the iOS Simulator and runs its tests there
(`ios` job; see `.github/workflows/ci.yml`).

## Modules

Each module has one source of truth. A module is written from that source and checked against it
with synthetic golden files, never from anything else.

| Target | Source of truth | Key rules |
|---|---|---|
| `CSQLite` | — | System library for Linux (`libsqlite3-dev`). Sources write `#if canImport(SQLite3)` / `import SQLite3` / `#else` / `import CSQLite`. Linked only on Linux. |
| `CZlib` | — | System library for Linux (`zlib1g-dev`) used by `RingStore` for gzip compression and verification. On iOS and macOS, `RingStore` links `-lz` directly. |
| `RingTime` | `docs/PROTOCOL.md` §4 | Naive wall-clock minutes. Gregorian calendar at `secondsFromGMT: 0`. `YYYY-MM-DDTHH:MM` and `YYYY-MM-DD`. BCD helpers. Never `Calendar.current`. |
| `RingProtocol` | `docs/PROTOCOL.md` **only** | 16-byte packets; checksum = sum of bytes 0–14 & 0xFF; BCD time; error = `id \| 0x80`; completion markers per command. The settings profile (PROTOCOL.md §5) lives here too. |
| `RingGuard` | the tightened `reference/ring_guard.py` | No raw-bytes API: a closed `RingCommand` enum, a second check of the encoded bytes, exact payload shapes, modes (`.probe`, `.readOnly`, `.owner`, `.live`). |
| `RingDecode` | `parsers.py`, `docs/PARSER-INTERFACE.md`, `docs/DECODER-NOTES.md` | Bounds-checked `Data` view, never traps; `.toNearestOrEven`; `en_US_POSIX`. |
| `RingStore` | `store.py` | store.py's schema and additive migrations, character for character; `withNoDeletes` (no DELETE on `samples` or `raw_packets`, no UPDATE of `raw_packets`); plain INSERT for raw packets with one batch number per reply batch. |
| `RingIngest` | `ingest.py` | All five labels; re-parse replays `raw_packets` in id order, one batch per `batch` number (contiguous `(synced_at, label)` runs for older rows), in one transaction. |
| `RingScores` | `scores.py` (`battery_stats.py`, `note_facts.py` for those parts) | Same results as the Mac on the same rows. |
| `RingKit` | — | Umbrella: `import RingKit` re-exports the seven modules `RingTime` to `RingScores` above; `RingSync`, `RingHealth` and `RingReport` are separate products. `RingHistory` is the thin facade the app uses; `syncSession(at:_:)`, `syncSessionAsync(at:_:)` and `RingLabel(command:requestedAt:)` are the sync engine's glue. |
| `RingSync` | `docs/PROTOCOL.md` and the RingKit API **only** (`NearbyCheckRun`: the Ring nearby design) | The sync engine (a separate product). `RingLink` transport, `SyncEngine` actor, `FakeRing` (Debug builds only, so the tests need Debug, as `swift test` builds them); `CoreBluetoothLink` only under `#if canImport(CoreBluetooth)`. Writes only `GuardedWrite`s; discovers only the UART and V2 services. `NearbyCheckRun` (the app's Ring nearby runs it): connects only through the link iOS already holds and reads the ring's signal strength on the phone; it sends nothing to the ring. |
| `RingHealth` | `docs/PROTOCOL.md` §4, §6.1 and §7.3, `RingTime` and `RingStore`'s rows | A separate product, not in the umbrella. The log of the ring clock sets the phone made: `ClockSet` (the wall second written and the phone's UTC offset, text `YYYY-MM-DDTHH:MM:SS\|-21600`, sign always written, at most 18 hours) and `ClockSetLog` (append, keep the newest 200, parse dropping bad entries, and `recording`, which puts a seed at 12:00:00 of the day the app stored before the log existed in an empty log first, only when that is before the new set). `RingClockMap` turns the ring's wall times into real moments: the log's entries sorted by real moment make segments (an entry with the same offset as the one before it is dropped), the phone's zone rules (`ZoneRules`) cover the time before the first entry, a steps slot read with a segment's offset fits it when it overlaps it, a night when it lies inside it (120 seconds of slack at each edge); exactly one fitting offset places it, otherwise it is left out. `HealthMapping` turns the stored steps slots and each wake day's night into `HealthSample`s (900-second steps samples; an in-bed sample and one per light, deep, REM or awake stage, light as core) with fixed identifiers (`HealthIDs`, prefix `roshiring.`), and says which slots and nights it left as they are. `HealthDevice` holds the device constants "Ring", "Colmi", "R09". `HealthPlan` compares each group in the window (a ring day of steps, a wake day's night) with the ledger: a sample with no ledger row is written with the run stamp (`max(now, high-water + 1)`), one whose start, end or value changed with `max(run stamp, ledger version + 1)`, an equal one not at all (but a night with any sample written is written whole), and a ledger row no longer wanted is deleted; skipped nights and kept slots are left as they are, and nothing the ledger doesn't know is deleted. `HealthKept` is a small file with one date: days up to it get no plan. Delete all my data notes it, and so does a new install before it makes its database (`noteInstall`), because an earlier install may have left entries the ledger can't know. An install from before that rule gets its note at its next export or removal (`decide`). `HealthLedger` keeps what was written in its own SQLite table `health_samples`, apart from the ring's database, marking each group before it is applied and recording it after, each in one transaction. `HealthExporter.run` applies the plans oldest first through a `HealthWriting` writer (the marks, save, delete, then the ledger; a mark has value -1, which no wanted sample has, so after a group stopped half-way, the next run that plans it writes again each of its marked samples still wanted), stores the run stamp, or the largest version the run writes when that is greater, before its first mark, save or delete, stops at the first failure, and leaves a kind that is not allowed alone; `HealthExporter.removeAll` deletes each allowed kind and removes each kind's ledger rows, which stay for an allowed kind whose ledger read or delete failed and for a kind whose ledger removal failed. `FakeHealthWriter` is the in-memory writer the tests use. The app keeps the log's texts in UserDefaults. |
| `RingReport` | the doctor report plan (`docs/IPHONE.md`, "Report for your doctor"), `docs/ACCURACY.md` and RingScores' `DayMetrics` | A separate product, not in the umbrella. `DoctorReport`: a window of 30, 60 or 90 days ending today (`ReportWindow`), one `ReportDay` per day from the app's day metrics (a night only when it is 3 to 16 hours), and per measure (`ReportMetric`: sleep record, resting heart rate (night), night HRV, night SpO2, night skin temperature, steps) the days with data, average, lowest, highest and the two halves compared with a fixed allowance (`ReportSummary`); the usual bedtime and wake time are the middle of the valid nights (`ReportSleepTimes`). Fixed formats with no locale (`ReportFormat`) and fixed texts with no judgement words (`ReportWording`). `ReportSample` makes synthetic reports for tests and pictures. `FHIRReport`: the report as a FHIR R4 (4.0.1) JSON `Bundle` of type `collection`: a `Patient` (with the name only when one was typed), the ring as a `Device`, and one `Observation` per measure and day with data (LOINC codes, UCUM units, the night or the day as `effectivePeriod` with the phone's offset, how the number is made as a note). Night HRV has a local code, not a LOINC one, because the ring does not publish how it works out the value. Identifiers are UUID-shaped (version 8) from a seed and the resource's name; `JSONText` writes the keys in a fixed order, so the same report gives the same bytes. `ReportPDF`: the report as a US Letter PDF (page 1: period, optional name, the wellness note, the summary table and how each number is made; then a daily chart per measure; then every day in a table, newest first; a footer with page numbers on each page), drawn by `PDFDocument`, a small PDF 1.4 writer with the two standard Helvetica fonts in WinAnsiEncoding (characters outside it are written as "?"; the FHIR file keeps the name as typed), lines, rectangles and dots. Same bytes for the same report. `DataExport`: plain daily JSON (`raavu-daily-export`, version 1) and CSV export (`docs/EXPORT.md`), at most 90 days and 256 KB, with no name or identifiers. `AllDaysExport`: every day since the first as one CSV file, each column explained at its end (`docs/EXPORT.md`). `TempExport`: per-request temporary directory writer (removes the folder on failure) and `TempExport.Ticket` so a stale share request removes only its own folder. |

**Not yet implemented** (waiting for shared schema migrations so the Mac and the
phone stay one schema): `raw_packets.source` and `batch_uid`, re-parse grouped by `batch_uid` and
ordered by `(synced_at, id)`, chronological replay for imports and its protected window, the
`clock_sets` and `samples_overlap` tables, the guard's `tx_log`, `sync_runs.host`, and the raw-row rules in CI (no `REPLACE`/`UPDATE` on `raw_packets`).
`phone_imports` exists on the phone only for now (see "History import" below).

Dependencies: `RingProtocol` → `RingTime`; `RingGuard` → `RingProtocol`, `RingTime`; `RingDecode` →
`RingTime`; `RingStore` → `RingTime` (+ `CSQLite` and `CZlib` on Linux); `RingIngest` → `RingDecode`, `RingStore`,
`RingTime`; `RingScores` → `RingStore`, `RingTime`; `RingKit` → all of them; `RingSync` → `RingKit` (+ CoreBluetooth on
Apple platforms); `RingHealth` → `RingStore`, `RingTime`; `RingReport` → `RingScores`, `RingTime`. Each module has its own test target (`RingTimeTests`, `RingProtocolTests`, …, `RingReportTests`), so
module work happens in separate folders.

### RingTime in short

- `RingDay`: a calendar day, `"YYYY-MM-DD"`, `adding(days:)`, `days(since:)`, `weekday` (Monday = 0,
  like Python), `midnight`, BCD date bytes, `timegm`.
- `WallMinute`: a naive wall-clock minute, `"YYYY-MM-DDTHH:MM"` (the database's timestamp form),
  `adding(minutes:)`, `adding(days:)`, `minuteOfDay`, conversion from a real `Date` with a time zone or
  a fixed offset.
- `WallSecond`: the same with seconds, for the ring's clock (six BCD bytes) and clock comparisons.
- `BCD`: one byte ↔ 0…99.
- `RingCalendar.gregorianUTC`: the only `Calendar` RingKit code may use.

All arithmetic is integer arithmetic on days and minutes since 1970-01-01 of the naive clock, so no
result depends on the phone's time zone, locale or calendar settings. Out-of-range values give `nil`;
nothing traps.

### RingProtocol in short

Written from `docs/PROTOCOL.md` only. Its golden file, `Tests/Golden/protocol.json`, comes from
`tools/make_protocol_golden.py`, a separate Python reading of the same document (synthetic values,
seed 7; `tests/test_protocol_golden.py` checks it is current).

- `RingCommand`: the closed set of requests: `.battery`, `.activity(daysAgo: 0...6)`, `.hrLog(day:)`,
  `.hrv(daysAgo: 0...6)`, `.stress`, `.settingsRead(kind)`, `.settingsWrite(setting)`,
  `.setTime(_:language:)`, `.v2(.sleep/.spo2/.temperature)`, `.liveStart(.heartRate/.spo2)`,
  `.liveStop(...)`. `encoded()` gives an `EncodedCommand` (bytes plus `.uartWrite` or `.v2Write`), or
  throws `argumentOutOfRange` for anything PROTOCOL.md does not allow. Both are `package`: only
  RingKit's own modules (RingGuard) can reach the encoder, so app code gets bytes only through
  `PacketGuard.prepare`. No id in `RingCommandID.neverSent` is ever encoded.
- `RingPacket(validating:)`: a received 16-byte packet; wrong length or checksum throws.
  `isErrorReply` is `id & 0x80`.
- `BigDataFrame(validating:)` and `BigDataReassembler`: V2 frames (`BC`, type, LE16 length, LE16
  CRC-16/MODBUS, payload) from notification chunks; a CRC failure is reported as `.corruptFrame`.
- `ReplyTracker` with `CompletionRule`: when a reply is complete. Activity ends on `FF` or index =
  total − 1; the heart-rate log on `FF` or sub-index = header total − 1; stress and HRV on `FF` only
  (`coversWholeDay` says when all 48 slots are in); V2 on a frame of the requested type; single replies
  on the first reply, with set time, settings writes and live stop marked `replyOptional` because
  PROTOCOL.md promises no reply. Where PROTOCOL.md is silent the tracker waits, and the engine's
  timeout ends the wait.
- `RingSetting` and `SettingsProfile`: the §5 settings, their read and write payloads, read-reply
  decoding and the read-back comparison (`unconfirmed(by:)`). `SettingsKnown`: what the phone keeps of them
  between syncs, and whether the next sync gets the profile.
- `RingBLE` and `RingCharacteristic`: service and characteristic UUIDs (protocol constants) and the
  services to discover (never all of them).
- `BatteryStatus`, `LiveReading`, `DeviceEvent`: the battery reply, live readings and unsolicited
  packets.

### RingGuard in short

- `PacketGuard.verdict(bytes, characteristic: uuidString, context:)` (or `on: GuardCharacteristic`) is
  the last check before any write. It returns `.allow` or `.refuse(GuardRefusal)`, whose `kind` and
  `reason` go to the transmit log. `PacketGuard.check(...)` throws the refusal instead. It is pure: no
  I/O and no clock reads, so the caller passes the host clock in.
- Only two characteristics can be written: the UART write `6E400002` and the V2 write `DE5BF72A`
  (full UUIDs, any letter case). Everything else, including the notify characteristics, is refused.
- `ring_guard.py`'s checks in its order (16 bytes, checksum, forbidden ids, allow-list, settings delete,
  settings exactly as recorded), then the planned exact shapes: `03` and `37` empty;
  `43 [0-6] 0F 00 5F 01`; `39` with a u32 0–6; `15` a midnight (wall clock read as UTC) within the last
  8 days of the host's today; `01` valid BCD, language 0 or 1, within ±2 minutes of the host clock and
  only once `historyPulled` is set; `69 01 01` / `69 03 25`; `6A 01 00 00` / `6A 03 00 00`; the three
  V2 frames byte for byte. Unused bytes must be `00`.
- Always refused: `08 FF C9 CA 7F 80` (as in `ring_guard.py`) and `04 0F A1 1E`, settings deletes, and
  every id not on the allow-list, in every context. Among those are `3B` (the setting other apps use for
  ring gestures), `3C`, `02` and `1D`, which `PromiseGuardTests` tries with many payloads.
- `GuardContext` holds the build mode, the marker mode, the host's wall clock and the history flag. The effective mode is `min(build, marker)`: `.probe` (battery `03` only) < `.readOnly` (history, battery,
  settings reads, V2 frames and the live stop `6A`; no `01`, no settings writes) < `.owner` (adds `01`
  and the recorded settings writes) < `.live` (adds the live start `69`).
- Parity: `tools/make_guard_golden.py` runs the current Python `_verdict` over all 256 ids × a payload
  set and writes `Tests/RingGuardTests/Golden/guard-python.json` (synthetic packets only;
  `tests/test_guard_golden.py` fails when it is out of date). The Swift test checks that every packet
  Python refuses is refused here too, that the settings commands and V2 frames agree both ways, and
  that every extra refusal is one of the planned tightenings listed in `GuardGoldenTests`. Both guards refuse every `3B`
  packet, so no Mac tool can send one either.
- `PacketGuard.prepare(_ command: RingCommand, context:)` is the only way outside RingKit to get bytes to
  write (`RingCommand.encoded()` is `package`, and `tests/test_ringkit_rules.py` fails if it is made
  public or called outside RingGuard): it
  encodes the request with RingProtocol, checks the bytes with the guard and returns a `GuardedWrite`
  (bytes, characteristic, full UUID, write kind) that nothing else can make. The sync engine's write
  call takes a `GuardedWrite` only. `PacketGuard.verdict(_ command:context:)` answers without throwing.
  `GuardedWriteTests` checks that every request the plan lists passes in its mode and not below.

### RingDecode in short

`RingDecoder` holds the decoders, one per `parsers.py` function, with the same rules:

| Swift | parsers.py | Returns |
|---|---|---|
| `steps(_:)` | `parse_steps` | `[StepsSlot]` (start, steps, calories, distance in metres) |
| `hrLog(_:day:)`, `stress(_:day:)`, `hrv(_:day:)` | `parse_hr_log`, `parse_stress`, `parse_hrv` | `[TimedValue]` |
| `reassembleBigData(_:)` | `reassemble_bigdata` | `[Data]` complete frames |
| `spo2(_:now:)` | `parse_spo2` | `[TimedValue]`, hourly, halves to even |
| `temperature(_:now:)` | `parse_temperature` | `[TemperatureReading]`, rounded to 0.1 |
| `sleep(_:now:)` | `parse_sleep` | `[SleepSession]` with `[SleepStage]` |
| `pref(_:)` (throws `PrefDecodeError`) | `parse_pref` | `PrefReading` |

`day` and `now` are a `RingDay` (a `WallMinute` also works; only its day is used). Every read goes
through `ByteView`, which returns nil instead of trapping and reads a `Data` slice from its own start.
Only `pref` can fail; the others skip bad packets and return what is left.

Golden files: `tools/make_decode_golden.py` runs `parsers.py` over every case in `tests/vectors/`,
every distinguishing input in `docs/DECODER-NOTES.md` (all 41 rows), hand-made sweeps (every
temperature byte, SpO2 halves, slot lengths, the first and last calendar days, every settings id) and
seeded random inputs, and writes `Tests/RingDecodeTests/Golden/*.json`. The Swift tests must match
them exactly. Run it with `--check` to see whether the stored files are current. The fuzz tests feed
random, truncated and sliced inputs and check that nothing traps.

### RingStore and RingIngest in short

- `RingDatabase(path:)` opens the phone's database: a 30 s busy timeout, then store.py's schema
  (`RingSchema.script`, character for character) and its additive migrations (an old `sleep_stages` is
  kept as `sleep_stages_v1`; `sync_runs.status`, `link_log.hid_devices` and `raw_packets.batch` are added
  when missing). Nothing is ever dropped. The file carries a format number (`PRAGMA user_version`,
  `RingSchema.formatVersion` = 1; an older file is numbered under the write lock). A file in a newer format
  throws `RingSchemaError.newerFormat(found:supported:)`: the format is read inside the migration's
  `BEGIN IMMEDIATE`, before any change, and the connection is closed (SQLite's usual upkeep, a rollback of
  a half-done write or a -wal folded into the file, keeps every committed row). `RingDatabase.openConcurrentReader(path:)` refuses it too, and the app
  treats that refusal like the open's. The check is made at open; a newer version writing the same file
  while it is open is not watched for (the phone's ring.db is private to one copy of the app; on the Mac, different
  versions must not be run against the same database).
- `SQLiteConnection` is the thin SQLite wrapper: prepared statements, one statement per call, values only
  as `SQLValue` bindings. SQL text is a `SQL` value that only a string literal can make (no interpolation),
  so no code can build SQL out of runtime values. `transaction {}` uses `BEGIN IMMEDIATE`, and a savepoint
  when nested; if SQLite rolled the outer transaction back by itself (SQLITE_FULL, IOERR, NOMEM, an
  interrupt), a nested call throws `SQLiteError.transactionLost` rather than committing on its own.
- One connection, `RingDatabase` or `RingHistory` per thread or actor: that is needed for correctness
  (a transaction would take in another thread's writes), so none of them is `Sendable`.
- Writes follow store.py: `addRaw` (plain INSERT, a new batch number per reply batch), `upsertSeries`,
  `upsertSteps`, `upsertSleep` (a new night replaces every night it overlaps or that has its start, with
  its stages), `recordRun` (a failed run never overwrites a successful one of the same minute),
  `addBattery`, `saveNote`. Reads: `series`,
  `sleepForDay`, `syncedOK`, `batteryHistory`, `note(for:)`. store.py's `day_metrics` has
  one port, RingScores' `DayMetrics.compute` (Python's compensated float `sum()`), reached through
  `RingHistory.metrics(for:)`.
- `withNoDeletes {}`: while it runs, any DELETE on `samples` or `raw_packets`, and any UPDATE of
  `raw_packets`, aborts (TEMP triggers, this connection only). Calls may nest; the guard stays until the
  outermost one ends (`deletesBlocked` tells). Every `RingHistory` write runs inside it.
- `RingIngestor(store:decoder:)`: `record(label:packets:at:)` stores the raw reply first and then decodes
  it; `ingest` routes by label (`steps:`, `hr:`, `hrv:`, `stress:`, `big:`; `RingLabel` builds them),
  dropping decoded rows dated more than 1 day (`futureLimitMinutes`) after `at` and quarantining readings
  or nights ending more than 30 days (`pastLimitMinutes`) before `at` into `past_samples` / `past_sleep`
  (`why = "stale"`), while keeping every raw reply verbatim in `raw_packets`;
  `reparse()` rebuilds every derived kind (never battery) by replaying stored batches in id order, in one
  transaction, reporting a bad batch without stopping (but stopping with the error if SQLite rolled the
  transaction back). `keepFrame:` lets the caller skip reassembled V2 frames (skipped ones count under
  `"skipped_frames"`); the default decodes every frame, as ingest.py does.
- A label may end in `@ring+N` or `@ring-N`, a nonzero difference in minutes in steps of 15
  up to 1,560. The link stamps the first packet on the phone clock. The label projects that
  receipt minute onto the ring clock for both the 30-day past and 24-hour future limits
  and for V2 replay. Swift and Python share
  `Tests/Golden/ring-label-endings.json`. The original `held:` batch never decodes. If a later
  activity reply resolves it, the phone appends a dated copy. This can add raw rows but leaves
  the original bytes and the guard against updates intact.
- RingIngest calls the decoders only through the `RingReplyDecoding` protocol. `RingDecodeAdapter` is
  the real one (RingDecode's `RingDecoder` mapped to RingStore's rows), and `RingIngestor(store:)` uses
  it. The re-parse golden below still uses a stand-in decoder, because it checks ingest.py's routing
  and replay rather than the decoders.
- Goldens (synthetic): `Tests/Golden/store_schema.json` (sqlite_master after migration, golden (f)),
  `store_ops.json` (store.py's write rules and reads) and `ingest_reparse.json` (ingest.py's routing and
  batch replay with a stand-in decoder). Regenerate with `tools/make_schema_golden.py`,
  `tools/make_store_golden.py` and `tools/make_reparse_golden.py`; `tests/test_ringkit_store_goldens.py`
  fails when they fall behind store.py or ingest.py.

### History import in short

The phone's first history comes from the Mac's dated backups (`backup_db.sh` writes
`iCloud Drive/Colmi Ring Backups/ring-YYYY-MM-DD.db.gz` when the database changed, earlier `.db`). The app lists that folder, copies the
newest file out with a file coordinator, and imports the copy.

- `MacBackupName.newest(in: names)` picks the newest `ring-YYYY-MM-DD.db.gz` or `ring-YYYY-MM-DD.db` from a folder listing (`.db.gz` wins on the same day) (names
  only, so it is tested without files). It skips today.json, temporary copies (`.ring-….tmp`), other
  names and impossible dates, and recognises iCloud's not-downloaded stand-in `.ring-YYYY-MM-DD.db.icloud`
  (`isCloudPlaceholder`; the downloaded file wins on the same day). `fileName` is the backup's own name.
- `RingDatabase.importHistory(fromBackupAt:now:)` (facade: `RingHistory.importMacBackup(atPath:now:)`)
  returns a `HistoryImportReport`: the file name, its SHA-256, `alreadyImported`, rows per table
  (`ImportCounts`: `source` = `added` + `present` + `conflicts` + `skipped`), `missingTables` (optional
  tables an older backup lacks) and `rowsAdded`. It throws `HistoryImportError` (`cannotRead`,
  `notSQLite`, `newerFormat(found:supported:)`, `damaged`, `notRingDatabase(missing:)`, `sameDatabase`) and
  then writes nothing. The format number is read first (from the file's header), and the file is checked
  before "already imported" is said, so a newer file is refused even when its digest is in the ledger.
  `historyImports()` lists the ledger.
- The source is opened with `SQLiteConnection.openReadOnly(path:)` (URI `mode=ro&immutable=1`: no
  writes, no journal or lock files next to it) and never changed. It must pass `PRAGMA integrity_check`
  and have store.py's tables and columns; `battery_log`, `link_log`, `morning_notes` and the columns
  store.py added later (`sync_runs.status`, `link_log.hid_devices`, `raw_packets.batch`) may be missing and
  read as store.py's defaults.
- Rows go in by store.py's keys (`samples (kind, ts)`, `sync_runs (synced_at)`, `battery_log (ts, source)`,
  `link_log (ts)`, `morning_notes (day)`) with plain INSERTs. A key the phone already has is left alone
  (`present` when the values match, a `conflict` when they do not). A night is added only when no phone
  night has its start or overlaps it, and its stages come with it. Raw replies are copied as whole
  reply batches (grouped like the re-parse) with local ids and a new local batch number each; a batch
  the phone already has is not copied again. Nothing is replaced, updated or deleted; the import runs
  under `withNoDeletes`, in one transaction with its ledger row.
- The ledger `phone_imports (sha256 PRIMARY KEY, imported_at, kind, source_name, counts)` is phone-only:
  store.py does not have it yet, so it is created by the first import and not by `RingDatabase(path:)`,
  and a new database still matches store.py's schema (golden f). `RingSchema.phoneImportsTable` is the
  text in `tools/make_import_golden.py`, which the Mac's Phase A migration will use. Every file is checked
  first (format, then integrity), also one already in the ledger; only then does a digest already in
  the ledger end the import with nothing added.
- RingKit is Foundation-only, so the SHA-256 is its own (`RingSHA256`), checked against `hashlib`.
- Golden: `Tests/Golden/import_history.json` from `tools/make_import_golden.py`: backups made by
  store.py and `demo_data.py` (seed 7) plus made-up raw batches (legacy rows without a batch number, the
  same reply twice), a link log, a note and a failed run; an older-schema backup; an empty one; and one
  whose battery rows were recovered from early logs, to the second and some without a level. The
  scenarios import them into an empty phone and into one with rows of its own (equal and differing
  samples, an identical and an overlapping night, an identical raw batch, same-minute run, note and
  link rows), twice, and as a next-day superset; the recovered battery rows go into an empty phone and
  into one that holds some of them already (one equal, four that differ in level or charging and stay
  as the phone has them). The expected rows come from the generator's
  `reference_import`, a second statement of the rules. `tests/test_ringkit_import_golden.py` fails when
  the file falls behind. Hand-made Swift cases cover an empty file, a text file, a damaged page, a
  failed integrity check, another SQLite database, a missing column, the phone's own file and a failed
  import that rolls back.
- Not yet: `batch_uid` and the chronological replay. Until then a re-parse on the phone replays imported
  batches in id order after the batches the phone already had.

### Phone backups in short

The phone can save a copy of its own database in a folder its owner chose (Ring tab > Settings > Your backups),
when the folder is chosen, when the person taps Back up now and, if they leave that on, once a day after a sync.

- `RingDatabase.writeBackup(toPath:)` (facade: `RingHistory.writeBackup(toPath:)`) copies the database with
  SQLite's online backup (`SQLiteConnection.backup(intoNewFileAt:)`) on its own connection, never as a
  plain file copy, and only reads it. It refuses while the connection is writing (inside `withNoDeletes`
  or a transaction) and when the destination exists, then checks the copy with the import's own check
  (`PRAGMA integrity_check`, tables and columns) and removes it again if that fails.
- `PhoneBackupName` is the twin of `MacBackupName` for `ring-phone-YYYY-MM-DD.db` (24 characters, so the
  two never match each other), with its temporary names (`.ring-phone-YYYY-MM-DD.db.tmp`, then `.1.db.tmp`
  to `.9.db.tmp`: a try takes the first free one, so a leftover never blocks a later try) and iCloud stand-in.
- `PhoneBackupFolder.verdict` decides whose folder it is from the listing and the marker
  `roshi-ring-backups.json` (schema, kind and two random numbers): the Mac's folder and another install's
  folder are refused; a marker still in iCloud is "not readable", never "another owner".
- `PhoneBackupSave` writes into the folder through `PhoneBackupFolderAccess` (the app's coordinated file
  access) and removes nothing there: the marker first when there is none, then the copy under
  its temporary name, its size checked, then a rename. Today's file is replaced only when
  `PhoneBackupRetention.isOwnCopy` says this install wrote it (same folder number, day and size).
- `PhoneBackupComparison`, which the app passes to `PhoneBackupSave.save`, unpacks that earlier file and the
  new copy and compares them row by row: the earlier one is replaced only when the new one lacks nothing of
  it. Past readings and nights count too, and the app compares its own files itself (`filesHeld`). When the
  earlier one can't be opened, or the new one lacks something, it is kept under a set-aside name.
- `PhoneBackupClearing` removes this install's own old copies after a backup, when the app asks for it. Which ones have
  no place any more says `PhoneBackupRetention.pastTheirPlace` (the newest 7 and one a week for 8 weeks stay). The app
  names a keeper, the copy from before the one just saved, once that has left the phone. Each old copy is compared with
  the keeper as above and needs the same key, the marker is read again, and
  `PhoneBackupFolderAccess.remove(_:expecting:while:has:)` checks the bytes of both once more. A copy that holds more,
  has another key or is marked `WrittenCopy.stays` is never removed.
- `RingHistory.importPhoneBackup(atPath:now:)` brings a copy back by the same import, under
  `withNoDeletes`, and records `HistoryImport.phoneBackupKind` ("phone-backup") in the ledger.
- `BackupRecoveryCode` is a backup key as 28 letters and digits to keep: 16 random bytes and a 12-bit check, from
  which the 32-byte key is worked out. `BackupKeyChoice.forNewCopy` says which key locks a new copy: the saved
  code's, or none when that one is gone; without a saved code the key of the first copy, then that of the last, then
  the newest one.
- `PhoneBackupSearch` finds the newest copy in a folder that opens, through `PhoneBackupReading` (the app's
  coordinated file access), and says why newer ones didn't. `PhoneBackupLook` says from when to when a copy goes.
- `PhoneBackupAdoption` writes a new owner into an earlier install's marker, by the same checked swap as a copy. Right
  before a history comes back, `lookAgain` finds out whether another backup was saved there since it was looked into.
- `SleepTimes.add(_:)` and `holdsAll(of:in:)` bring the corrected sleep times of a copy back and compare them.

### RingScores in short

Pure functions over plain structs. RingScores reads no database: the app builds a `DayMetrics` for
each day from its own rows and passes a `(RingDay) -> DayMetrics` function in.

- `DayMetrics.compute(day:sleep:series:)`: `store.day_metrics` from the night's `SleepRecord` and a
  `SeriesReader` (`store.series`: readings of one kind with start ≤ time < end, in time order).
  `SleepRecord.longest(endingOn:in:)` is `store.sleep_for_day`.
- `Scores.daily(day:metricsFor:)`: the Sleep, Activity and Readiness scores with their contributors
  (`Score`, `ReadinessScore` with `calibrating`, `nights` and the HRV and resting heart rate
  `ranges`), the 14-day `Baseline` and the hypnogram. It reads the day and the 34 before it.
  `Scores.sleepScore`, `activityScore`, `readinessScore`, `baseline`, `normalRange` and `kcal` are
  the single steps. `Scores.insights(_:sleepRecord:)` gives the three one-line explanations and
  `Scores.rangeText(_:_:)` the status line under the HRV and resting heart rate contributors
  (`DashboardDay.rangeText`).
- `DayBaseline.compute(day:metricsFor:)`: the 14-day range (mean, SD, days) behind the vitals tiles
  and the trend-chart bands.
- `BatteryStats`: `projection(_:now:)`, `levelLabel`, `linkHoursPerDay`.
- `MorningNote.compute(today:metricsFor:)`: the note's facts, values and local values
  (`NoteBundle`); `plainSentences`, `bodySentence`, `plainText` and `fixedSentence` write the plain
  note. The phone never sends anything for the note.

Every number matches the Mac's bit for bit. That needs Python's own arithmetic, which `PyMath.swift`
copies: `sum()` of floats is compensated (Python 3.12 and later, the version the Mac uses), `round()`
ties to even and rounds to decimals exactly, sums that mix ints and floats follow Python's rules, and
`statistics.median` averages the two middle values. Squares are `x * x` and roots `squareRoot()`, never
`pow()`, because IEEE 754 rounds those correctly everywhere while a C library's `pow()` may be off in
the last bit (Apple's is). The one exception is Readiness's HRV normal
range, which goes through `log` and `exp`: Apple's and Linux's C libraries may round those differently
in the last bit, so its working values match to 1e-12 (relative), and the golden generator refuses
synthetic data where such a difference could change a state, a rounded part, a score or the
one-decimal status line. The goldens in `Tests/RingScoresTests/Golden/` are synthetic (`demo_data`
seed 7, a hand-made month with the edge cases, `long_nights.json` with nights around 9 hours and
little REM, 80 made-up nights for the normal range, a table
of hand-made cases for `normalRange` alone, and `battery_drain.json`, a table of hand-made battery
logs for the drain and `projection`, most of them with readings that carry seconds) and come from `tools/make_scores_golden.py`;
`tests/test_scores_golden.py` fails on the Mac side when they are out of date. That staleness check
(`make_scores_golden.matches`) lets the raw HRV range numbers differ by the same 1e-12, so it gives
the same answer under the Mac's C library as under Linux's, where the files are made.

### RingHistory in short (the facade)

`RingHistory` wires the modules together the way the Mac does: reply packets → RingIngest (with
RingDecode's decoders) → RingStore → RingScores. Its only rules of its own are the no-deletes guard
around every write, skipping V2 frames whose CRC fails, and the sync session's run log.

- `RingHistory(path:)`, `RingHistory(database:decoder:)` or `RingHistory.inMemory()`.
- Writing: `record(_ label: RingLabel, packets:at:)` (or `record(label:packets:at:)` with stored label
  text) stores the reply verbatim and then decodes it, inside `withNoDeletes`; a V2 frame whose
  CRC-16/MODBUS fails is kept raw but not decoded, so one corrupt notification never replaces a stored
  night (`reparse()` skips it the same way, so live and re-parse agree on the phone);
  `recordBattery(percent:charging:at:source:)`.
- Syncing: `syncSession(at:) { session in ... }` (or `syncSessionAsync(at:)` for an `async` body, run on the
  caller's actor, with `withNoDeletesAsync` keeping the guard on across every wait) runs one sync inside
  `withNoDeletes` and logs it with
  `recordRun` ("ok" with the battery and rows per kind, or "failed" with the error, which is rethrown).
  `session.record(command, packets:requestedAt:receivedAt:)` takes the request that was sent and the
  packets its `ReplyTracker` accepted (for a V2 request, every notification chunk in arrival order) and
  stores them under `RingLabel(command:requestedAt:)`: `.activity(n)` → `steps:n`, `.hrLog(day)` →
  `hr:<day>`, `.hrv(n)` → `hrv:<day n back from the request>`, `.stress` → `stress:<request day>`,
  `.v2(.sleep/.spo2/.temperature)` → `big:sleep/spo2/temp`; other requests are not history and return
  nil. `session.recordBattery(percent:charging:at:)` stores a "sync" battery reading for the run. When
  `SyncOptions.trigger` is set (`SyncTrigger`: `.manual`, `.appOpen` / `"open"`, `.automatic` / `"auto"`, `.background`, `.unknown`),
  `SyncEngine` attaches `SyncRunTelemetry` so `sync_runs.notes` JSON records `"v": 1`, `"duration_ms"`,
  `"trigger"`, `"scope"`, and `"packets"` alongside row counts (and `"error"` on failed runs), with no
  timezone or location fields. The packet count includes each accepted reply packet once,
  including retries, date checks and a late clock rejection during the battery read or at
  disconnect. It excludes raw copies, unrelated notifications and discarded queue contents.
  `SyncRunTelemetry.decode(notesJSON:)` returns `nil` for legacy rows.
- Reading: `sleepRecord(for:)` (`store.sleep_for_day`), `metrics(for:)` (`store.day_metrics`, computed
  by RingScores from the stored rows), `report(for:)` → `DayReport` (scores with contributors and
  hypnogram, insights, the 14-day baseline, the plain note and its fixed sentence),
  `batteryReadings(since:)` and `batteryProjection(now:)`.
- `wholeStepDays(from:through:)` → the days whose stored steps are all there will be: a stored `steps:1` to `steps:6` reply
  that lacks no packet (`ActivityReply`), came in after the day was over, and says the same as the stored rows. The Mac
  has no such reader.
- The dashboard (`build_dashboard.build_data`): `dashboardDays(through:count:)` → the last `count` (30)
  calendar days that have data, today always, each a `DashboardDay` (scores, insights, baseline,
  stage totals, the night), read in one pass; `dashboardDay(for:)`; `intraday(for:)` → `DayIntraday`
  (`_intraday`: hr, hrv, spo2, stress and temp from 18:00 the evening before, steps per hour,
  kcal; `overnightHR(night:)` and `lowest(_:)` as the Mac's overnight card picks them);
  `batteryOverview(through:count:now:ringSince:)` → the latest level, its label and the projection (no chart,
  drain rates or link hours; the label is the last known level in the window, without
  the Mac page's fallback to the last sync's level; `ringSince` leaves out the ring before a change);
  `hasReadings()`. The pure parts live in RingScores (`Dashboard.swift`). `DashboardGoldenTests`
  replays e2e.json and compares them with `Golden/dashboard.json` (`tools/make_dashboard_golden.py`,
  three pages of build_data). `BatteryOverviewGoldenTests` replays `Golden/battery_overview.json` (the
  same tool: the battery section of 171 small made-up databases with rows to the second, rows without
  a level, sync runs and stored samples), with the rows stored on the phone and again imported from a
  Mac backup, and states the one difference by choice: where the window holds no known level, the
  Mac's label is the last good sync's level and the phone's is "unknown".
  `tests/test_ringkit_dashboard_golden.py` keeps both files current.
- For Health: `healthRows(window:)` → the "steps" series of the window's days and each day's night
  (`sleepForDay`), read only. RingKit does not depend on RingHealth.
- Day numbers come from RingScores' `DayMetrics.compute` over `RingDatabase.series` and
  `sleepForDay`, which carry Python's arithmetic. `StoreMetricsGoldenTests` checks it against
  `store.day_metrics` on `store_ops.json`, including a night whose mean needs the compensated sum.
- Some type names exist in two modules (`SleepStage`, `SleepSession`, `BatteryReading`, `MorningNote`).
  Code that imports `RingKit` writes them with their module, e.g. `RingScores.SleepStage`.

The end-to-end golden `Tests/RingKitTests/Golden/e2e.json` is synthetic: a made-up fortnight of morning
syncs (160 reply batches, with a skipped sync, a revised night, a "no data" heart-rate day and an
unknown sleep stage). `tools/make_e2e_golden.py` stores and decodes the same batches with the Mac's
`store.add_raw` and `ingest.ingest`, then writes what `store`, `scores`, `note_facts`, `day_baseline`
and `battery_stats` make of them, in the RingScores golden layout. `EndToEndTests` replays the
batches through `RingHistory` and compares every stored row and every number and sentence, both after
the live ingest and after a re-parse. `tests/test_ringkit_e2e_golden.py` fails when the file falls
behind the Python code.

### RingSync in short (the sync engine)

Written only from `docs/PROTOCOL.md`, the iPhone plan's "Sync design" and the RingKit API above, by a
session that did not read the Mac's Bluetooth scripts or any other ring client. `import RingSync` (it
re-exports nothing; import `RingKit` too).

- **`RingLink`** (protocol, `Sendable`): the transport for one sync. `connect(timeout:)`,
  `discover(timeout:)` (the UART and V2 services and their write and notify characteristics, then
  notifications on), `write(_:onlyIf:)` with a last check before transmission, `nextEvent(timeout:) -> RingLinkEvent?` (`.uart(bytes)`,
  `.bigData(chunk)`, `.disconnected(why)`, or nil on timeout), `disconnect()`, `checkSystemHold() -> Bool`.
  `nextArrival` includes receipt time. `disconnectAndDrain` lets the engine check for a rejection already
  behind the closing battery reply.
  Errors are `RingLinkError` (`bluetoothUnavailable`, `bluetoothNotAllowed`, `noPinnedRing`, `ringNotFound`, `heldBySystem`, `ringNotRecognised`,
  `connectTimedOut`, `connectFailed`, `discoveryFailed`, `missingCharacteristic`, `notConnected`,
  `writeFailed`, `notHeldBySystem`). `SyncClock` is the monotonic clock waits are measured with (`SystemSyncClock`, and the
  tests' `VirtualClock`).
- **`RingHeldLink`** (a `RingLink` with `connectHeldOnly(timeout:)`: connects only through the link iOS
  already holds with the pinned ring, never scans, and throws `notHeldBySystem` at once when iOS does not
  hold it, or a Bluetooth error when Bluetooth is off or not allowed, or still not on after up to 5 s) and
  **`RingSignalReading`** (a `RingHeldLink` with `readSignal(timeout:) -> Int?`: one reading
  of the ring's signal strength in dBm, or nil when none came; no command is sent to the ring). They are
  separate protocols, so the sync engine, which takes any `RingLink`, can reach neither. `FakeRing` and
  `CoreBluetoothLink` conform.
- **`SyncEngine`** (actor): `init(link:history:buildMode:settingsWrites:markerMode:wallNow:ringClock:clock:timeouts:onProgress:onClockWrite:onZoneLost:)`,
  `run(_ options: SyncOptions) async -> SyncResult` (never throws), `nonisolated cancel()`, `effectiveMode`.
  Give it its own `RingHistory` (for example opened on the same file); it uses it only inside the actor.
  The guard uses the phone wall clock for a clock set and the evidenced ring day for heart rate.
  One sync, in the plan's order:
  1. live stops `6A 01 00 00` / `6A 03 00 00` when `liveOpen` is set;
  2. battery `03` (unless `readBattery` is off);
  3. the five settings reads; with a `settingsProfile`, owner mode writes the settings the ring reported
     differently and reads them back (a setting whose read failed is never written); below owner mode
     the drift is only reported;
  4. history (`SyncPlan.historyCommands`): for days 0…6 (`.full`) or today (`.todayOnly`,
     `.todayAndYesterday`) activity `43`, the heart-rate log `15` for that day's midnight and HRV `39`; for
     `.todayAndYesterday` then yesterday's activity `43` (days_ago 1) alone; stress `37`; then the V2
     frames: sleep, SpO2 and temperature for `.full`; for a today-only sync the temperature alone, or all
     three when `SyncOptions.rereadNight` is set (last night read again after a morning pull that came
     before the night was over; `SyncResult.reachedRing` says whether the sync got as far as a request
     to the ring, and `nightsRead` how many nights its sleep reply held, 0 when that reply did not come in
     whole, so the app can count the try). In such a today-only sync the sleep and SpO2 requests are
     extras (`SyncPlan.extraCommands`, `SyncStepReport.extra`): a reply of theirs that does not come in
     whole does not make the sync partial, and a silent one is left out of the count of silent requests
     in a row, so as far as the ring's silence goes the sync ends as it would have without them (an extra
     that is answered breaks the row like any answered request). After a silent extra the extras that
     follow are not sent: a ring that is silent on the sleep request is not sent the SpO2 request, so it
     costs the sync one wait (`firstReply`, then `settle`), not two. `.steps(yesterday:)` is activity `43` alone (days_ago 0,
     then 1 when asked); with `SyncOptions.stepsOnly` (no battery reads, no settings, no clock) it is the
     whole sync, and it never counts as the history pull the clock set waits for;
  5. the clock set `01`, only when asked for (`setClock`) and only if the guard passes it: owner mode, and
     the history flag, which is set only when every history request completed (an extra too). In read-only mode the
     guard refuses it, nothing is written, and the step says `.notAllowed(refusal)`;
  6. battery again (unless `readBattery` is off).
- **Travel (issue 206).** The phone loads a hint only for a matching pin with an explicit closed
  flag. Before sending `01` it opens the flag. The log for Health and its two legacy seed keys
  survive independently. A silent write reaches the log, but only a successful closing battery
  read with no queued rejection can settle it. An explicit acknowledgment stays open
  until the link drains and any requested closing read succeeds. With battery reads disabled
  an acknowledgment can settle after draining, while silence leaves the zone open. A write
  that throws after the final check leaves the zone unknown even on a second run of the same
  engine. Each callback starts with the pre-sync log and the flag for another ring. A kept
  clock set clears that flag. A late rejection restores it. A failed try changes neither the
  log nor the binding. Keeping a new ring opens the zone before the first sync.
- Store activity before decoding its slots. A plausible date plus the requested days ago gives
  the ring's day. If that contradicts the hint, drop the hint and defer the set. Until the date
  is settled, prefer heart-rate dates shared by both weeks, then preserve phone coverage. If
  late evidence leaves one hole, a single guarded `15` after history asks for that missing day.
  An incomplete week, a rollover or an unresolved date blocks the set. The clock has a final
  two-minute midnight margin after the link is ready.
- A full pull with consistent dates and no timing uncertainty still has 25 history
  requests. A short pull can also read the earlier phone day’s heart rate with a
  guarded `15` if the ring has moved ahead. Steps-only pulls add no requests.
- A quarter-hour change since the last dated request or a possible midnight with
  two minutes of drift can add a final `43`. Use a day that supplied a date and try
  yesterday if today just became empty. A surprising change gets one repeat and
  must fit a possible midnight. A stale offset cannot veto the phone’s midnight.
  A repeated date can also catch up to the phone’s day in another civil zone.
  A mixed reply supplies no date. If the final check fails or shows no date,
  keep the sync partial and block the clock. A quarter hour alone leaves the
  readings safe. Apply the same third-zone check when deciding what to keep
  raw after a failure. Without a dated reply, conflicting HRV requests for
  one phone date can leave both batches raw.
- Compare each waiting send with midnight at the start of the first observed
  date, allowing two minutes of drift. A fast ring can show tomorrow before
  either clock crosses midnight. A slow ring can answer HRV for the previous
  date just after the projected midnight. Preserve the first sign of a change
  even when the projected clock catches up during the confirming read.
- After a contradiction, use the demonstrated day separately at each receipt
  until another activity reply confirms it. Never advance an inferred offset
  as a clock. At UTC+14 or UTC-12, drift can require one more quarter in the
  replay label, still within its 26-hour limit. An uncertain rollover can repeat
  the affected HRV, stress or V2 request once, followed by another date check.
  A corrupt V2 frame gets one retry on either pass. The sync stays partial.
- After the date check on the recovery pass, two complete R09 temperature
  windows can identify the original day. Require three valid, distinct
  frames in 2, 1, 0 order in each window. The older 1 and 0 blocks must match
  the newer 2 and 1 byte for byte apart from their day numbers, with varied
  nonzero readings in each. Only then use the original window and preceding
  stress or otherwise missing HRV(0) on the previous date.
- Ordinary activity uses one raw batch, stored before decoding. When the date
  or future cutoff is in doubt, store a `held:` batch first. The independently
  replayable copy adds raw storage. If the app stops between the two commits
  the original survives without a decodable copy.
- A readiness wait precedes the actual send. The last data packet ends the dating interval.
  A trailing `FF` has no values. For a reply that spans midnight the original batch stays raw
  and the prefix on the send day is replayed separately. The decoder reads complete V2 frames
  from that prefix. The next pull may no longer contain the oldest temperature day.
- Every request goes through `PacketGuard.prepare(_:context:)` with `GuardContext(buildMode:,
  markerMode: markerMode(), hostNow: hostNow, historyPulled:)`; the marker is read before every
  request, so lowering it takes effect at once. The engine never builds bytes.
- Every reply is followed by RingProtocol's `ReplyTracker` (protocol end markers), with safety nets from
  `SyncTimeouts`: `firstReply` (no packet yet → `.timedOut`), `stall` (packets stopped before the end marker →
  `.stalled`), an overall `request` / `bigDataRequest` limit, `optionalReply` for requests PROTOCOL.md promises
  no reply to (→ `.noReplyNeeded`), `endMarkerGrace` (stress and HRV end once all 48 slots are in, even
  without the `FF`), and `bigDataFrameGap` (temperature comes as one V2 frame per day, days_ago 02, 01 and
  00; the frame for today ends the reply, and once one whole frame is in, a quiet gap of `bigDataFrameGap`,
  3 s like `stall`, ends it `.complete` with the frames so far; a corrupt temperature frame does not end the
  reply early, it fails it only on the frame for today or the quiet gap, so the retry is sent once the ring
  has finished its first answer). After a timeout or stall, or a temperature reply that ended on its quiet
  gap, the engine lets late packets drain (`settle`) into the reply
  that timed out, so they are stored with it and the next request cannot take them (the step keeps its
  `.timedOut` / `.stalled` status); after `maxFailuresInARow` silent requests in a row it ends the sync
  (`.ringStoppedAnswering`). A silent extra neither adds to that row nor breaks it.
- Raw first: each reply (the accepted UART packets, or every V2 chunk) is stored through
  `RingHistory.syncSessionAsync` / `RingSyncSession.record` as soon as it ends, before the next request,
  also when it is partial (timeout, stall, error reply, disconnect, cancel). An error reply (`id | 0x80`)
  is stored raw with the request's reply (the decoders skip it) and reported as `.errorReply(id)`. The
  ring's own notices (device event, packet size, button), which answer no request, are not stored;
  each one that a request's wait reads is counted in `unsolicitedPackets` (one that comes once the
  last request has ended is not read). A reply that comes after its request gave up and settled is no
  longer that request's: its V2 chunks are stored when another V2 request is waiting, in that
  request's batch; they are dropped, neither stored nor counted, while a UART request waits or once
  the last request has ended; a UART packet is dropped unless the waiting request takes it for its
  own. Each batch of V2 chunks is put together on its own, so a frame is decoded (by its type byte)
  only when all of its chunks are in one batch. A V2 frame whose
  CRC fails is stored raw (not decoded) and asked for
  once more (`.corruptFrameRetried`, then the retry's own status).
- The run is logged in `sync_runs`: "ok" when every request the sync needs got what it needed (extras
  are not counted), otherwise "failed" with
  the reason (`SyncFailure`: `connect`, `discovery`, `write`, `disconnected`, `ringStoppedAnswering`,
  `cancelled`, `storage`, `incomplete(failedRequests:)`, `alreadyRunning`). The link is always
  disconnected at the end, also when the task running `run` was cancelled; then `checkSystemHold()` runs,
  except after a cancelled sync (no time for its wait, and the app's own connection is still going away).
- `SyncResult`: `outcome` (`.complete`, `.partial`, `.failed`, `.cancelled`), `failure`, `startedAt`, `mode`,
  `rows` per kind, `battery`, `duration`, `steps` (`SyncStepReport`: command, status, packets, rows, extra),
  `refusals`, `settings`, `settingsDrift`, `settingsUnconfirmed`, `clockSetTo`, `systemHold`, `unsolicitedPackets`, `badPackets`.
  `SyncProgress` (`stage`, `completedRequests`, `plannedRequests`, `fractionComplete`) goes to `onProgress`.
- **`NearbyCheckRun`** (actor; the app's Ring nearby runs it over `CoreBluetoothLink`): Ring nearby's run over any `RingSignalReading`.
  `init(link:clock:connectTimeout:sessionLength:readInterval:quietAfterTimeout:readTimeout:maxMisses:onReading:)`
  with the design's numbers as defaults (20 s, 180 s, 1 s, 3 s, 2 s, 5 misses), `run() async ->
  NearbyCheckResult` (never throws), `nonisolated cancel()`. It calls `connectHeldOnly` (never `connect`,
  `discover` or `write`), then asks for one reading at a time: the next read `readInterval` after the
  previous answer, or `quietAfterTimeout` after a read that timed out, so a late answer finds no read
  waiting. Between reads it waits on `nextEvent`, so a drop ends the run at once, and drops any notification
  that comes. A miss is no answer, an error other than `notConnected`, or a value outside
  `NearbyCheckRun.validRange` (-110 to -1 dBm); `maxMisses` in a row end the run. Before a miss is counted,
  the run looks once, without waiting (`nextEvent(timeout: .zero)`), for a drop already queued: a read that
  ended without a reading just before the link reported a drop then ends the run `linkDropped`, even when
  it would have been the last miss, and is not handed on. Each read's raw value (or nil) goes to
  `onReading` with the time since the run started; nothing is stored. Endings
  (`NearbyCheckEnd`): `timeUp`, `notHeld`, `notReached(error)`, `linkDropped`, `signalUnreadable`,
  `cancelled`, `alreadyRunning`. The link is let go at the end of every run but `alreadyRunning`. The
  numbers repeat RingDiaryCore's `NearbyPolicy` and `SignalTrend.validRange`; `tests/test_ringkit_rules.py`
  checks they are equal.
- **`FakeRing`** (a `RingLink`): answers like a healthy ring with a synthetic week (`SyntheticRing`
  builds every reply from PROTOCOL.md's layouts and checks it with `RingPacket(validating:)` /
  `BigDataFrame(validating:)`), on a `VirtualClock`, so timeouts run instantly. `script(_:_:)` replaces the
  answer to the next matching request with `.uart`, `.bigData`, `.pause` and `.disconnect` steps;
  `connectError`, `discoverError`, `systemHold`, `systemLink`, `ringAdvertising`, `lookalikeAdvertising`, `connectionStalls`, `pinHasIdentifier`,
  `systemLinkReturnsAfter`, `settings`, `emptyActivityDays` and `onWrite` set up the other cases; `writes`,
  `commands`, `clockSetTo`, `connectCount`, `connectsThroughSystemLink`, `connectsByScan`,
  `disconnectCount`, `disconnectsWhileCancelled` and `holdCheckCount` say what happened. `systemLink`
  simulates what the phone's system holds connected: `.pinnedRing` (the ring is paired to the phone; the
  sync goes through that link, no hold is reported, and the link stays after the sync), `.otherRing`
  (another ring is paired; the pinned ring is still reached when it advertises, otherwise the connect
  ends with `.heldBySystem` and the hold is reported) or `.pinnedAndOtherRing`. The fake decides with the
  same `SystemHold.classify`, `SystemHold.isProblem` and `ConnectRoute.plan` as `CoreBluetoothLink`.
  It is also a `RingSignalReading`: `connectHeldOnly` connects only when `ConnectRoute.plan` gives
  `.systemLink` (otherwise `.notHeldBySystem` at once, with no connect counted); `signalAnswers`
  (`FakeSignal`: `.dBm(value, after:)`, `.none`, `.error`, `.drop`; `defaultSignal` when empty) answers
  `readSignal`, with a late answer taken by a read that waits when it comes and dropped otherwise;
  `notify(_:)` sends notifications nobody asked for; `onSignalRead`, `discoverCount`,
  `connectHeldOnlyCount`, `signalReads`, `signalReadTimes` and `overlappingSignalReads` say what happened.
- **`SystemHold`** and **`ConnectRoute`** (platform-free, tested on Linux): `SystemHold.classify(pinID:held:)`
  sorts the `HeldPeripheral`s the system holds into `.pinned(id)` (by the pin's identifier only, also
  when another ring is held too), `.anotherRing` (a ring named `R0…`/`R1…` that is not the pinned one,
  or any such ring when the pin has no identifier) or `.none`. `isProblem(reachedPinnedRing:now:)` is the
  hold detector's rule, and `notFoundError` the error of a connect that never reached the ring.
  `ConnectRoute.plan(pin:hold:)` gives `.systemLink(id)` or `.scan(alsoConnectTo:)`.
- **`CoreBluetoothLink`** (Apple platforms only): a `CBCentralManager` on its own queue, with a restore
  identifier and `willRestoreState` on iOS. The ring asks the device it talks to for a Bluetooth pairing
  (it did with the Mac, and it does with the phone on the first sync), and iOS then keeps its own link to
  it; a paired ring held that way does not advertise. So `connect` first looks for the pinned ring among
  `retrieveConnectedPeripherals(withServices: [UART])` (by this phone's identifier for it, the pin's
  `peripheralID`) and, when it is there, connects to that peripheral (`connect(_:options: nil)`, which
  completes at once for a peripheral the system holds) and goes on as usual. The link never asks for the
  pairing; it uses the one iOS already has. Letting go (`cancelPeripheralConnection`) ends only this app's
  use; iOS keeps its own link, which is expected. Otherwise it connects by this phone's identifier for the
  ring (`retrievePeripherals(withIdentifiers:)`, no options), so the connect completes as soon as iOS
  brings its own link back during the wait (the ring came back into range, Bluetooth came back on, the
  Mac let it go; the ring stops advertising then), and at the same time it scans for service `FEE7` and finds the
  pinned ring by this phone's identifier and, when the pin has one, the address in its manufacturer data (company `0x1234`, then `FE E7`, then the address;
  `RingAdvertisement.address(fromManufacturerData:)`; a pin without an address then keeps the address it
  saw), connects with no options, discovers only the UART
  and V2 services and their four characteristics, turns on the two notifications and writes with
  `writeValue(_:for:type:)` only from a `GuardedWrite` (UART without response, V2 with response, as the
  guard names them). It never reads a characteristic and never asks for pairing.
  `scanForCandidates(duration:)` gives the "choose your ring" list (`RingCandidate`): first the rings iOS
  holds paired to this phone (from `retrieveConnectedPeripherals`, named `R0…`, `R1…`, `COLMI R0…`, `COLMI R1…` or `COLMI Ring …`, seen advertising in the same search, or the pinned
  ring; `RingCandidate.paired`; `pairedToThisPhone`, no address), then the rings seen advertising, nearest first
  (`RingCandidate.merged`). The link saves no choice itself. `RingTryout.choose` puts the
  tapped ring in a `TrialPinStore`, which the link reads, connects and finds the two services, asks once more
  whether the try was stopped, and only then calls the app's `keep`, which saves the ring and starts the first
  sync over the open connection. Any other ending lets the ring go and leaves the saved one. A connection that
  finishes late for the ring chosen before never counts as the tapped ring's (`LinkTarget`). The `RingPin` is
  kept in the app's UserDefaults (`UserDefaultsPinStore`): `address` (optional) and `peripheralID`. A paired ring is pinned by its
  `peripheralID` only; pins saved earlier, with an address, still decode. `RingPin.choice(_:current:)`
  gives `.pin`, `.cannotPin`, or `.confirm` for any ring that `RingPin.isSurely` can't show to be
  the pinned one (the same identifier, and no two known addresses that differ): it may be someone else's ring, so
  the app says "may not be the ring you chose before" and asks first. An equal address alone doesn't skip the
  question. Whether the sync state starts over goes by `RingPin.isSameRing`, for which an equal address is enough. `RingPin.isRing` matches by
  address when both sides have one, otherwise by `peripheralID`; `RingPin.match(in:)` gives `.several`
  when two or more listed rings match, and the app then names them instead of guessing. The sync's search
  is stricter (`RingPin.sighting`): it connects only when this phone's `peripheralID` matches too. The
  address on any other peripheral is a `.lookalike`: skipped, and the connect ends with
  `.ringNotRecognised` if the pinned ring doesn't turn up (`PinnedSearch.timeoutError`); once the pinned
  ring has been seen, a connection that takes too long ends with `.ringNotFound`, so the pin is kept and
  the person tries again. Limits: a pin saved with an address and no identifier has to be chosen again, a pin
  with an identifier only can't recognise a lookalike, `.heldBySystem` comes first, and the connect by
  identifier that runs beside the scan can end it with `.connectFailed`. Nothing about
  the ring is ever in the repository. When iOS holds a ring that is not the pinned one (or the pin has
  no `peripheralID`), another ring is paired to this phone: `connect` still scans (the pinned ring may
  be advertising nearby), but if it does not find it, it fails with `.heldBySystem` instead of
  `.ringNotFound`. `checkSystemHold()` waits about 5 s after the disconnect and reports a hold only in
  that case, and only when the sync did not reach the pinned ring (after a sync that did, it answers
  at once, without the wait); the pinned ring held by iOS is normal
  and never reported. It cannot see a connection held by another device such as the Mac, where the ring
  just doesn't advertise (`.ringNotFound`). A cancelled task gets `false` without asking. `disconnect()` ignores
  task cancellation, so the link always asks the system to let the ring go. `cancelConnectionNow()` (for
  the background-task expiration handler) returns only after the link asked the system to drop the
  connection. When Bluetooth is not on (still starting after a relaunch, or a reset), the system would
  ignore such a request, so the link keeps it and sends it as soon as Bluetooth is on; a connection
  restored at a relaunch reaches `onRingConnected` only then too. When Bluetooth is turned off or not
  allowed, every wait in flight ends at once with that reason; a reset is left to the waits' own
  timeouts. A pending connect that fails is never tried again by the link itself: the app arms it
  again only through its rules. Discovery asks for notifications only on a characteristic that does
  not have them on already (a restored connection can), and ignores callbacks about any other
  peripheral. While iOS still asks for Bluetooth permission, the wait for Bluetooth lasts up to 3 minutes;
  a refusal is `.bluetoothNotAllowed`. Every wait goes through `LinkWaits` (one serial queue, one waiter
  slot per kind of call): a timeout or cancel empties the waiter's slot, so a timed-out connect never keeps
  the pending connect from arming. `armPendingConnect()` asks the system to connect to the pinned
  ring (by this phone's identifier for it, no options) whenever it next comes into range, also across a
  relaunch through state restoration; `onRingConnected` tells the app, which then runs a sync (`connect`
  takes the open connection over) or lets go. `cancelPendingConnect()` withdraws it. With the ring paired
  to the phone, the pending connect completes the moment it is armed (iOS already holds the link). The
  app arms it only while a sync is due, and checks the rules again when it completes, so a ring in range,
  paired or not, is not connected again right after a sync: at most once every 6 hours, never in the
  night hold. `pinnedRingIsPairedToThisPhone` tells the app's Ring section ("Paired to this iPhone"); it
  is nil (can't tell) while Bluetooth is starting and while this app's own connection to the ring is open
  or ended less than `systemHoldDelay` ago, since the system lists that connection too.
  `onBluetoothReady` tells the app when Bluetooth comes on, so it asks again. For Ring nearby it is also a
  `RingSignalReading`: `connectHeldOnly(timeout:)` first clears what the last connection left (as `connect`
  does), then connects only when `ConnectRoute.plan` gives `.systemLink` (the pinned ring iOS holds, the
  same three steps as `connect`'s held route, except that a connection this app has to that ring already,
  from a pending connect that completed or one restored after a relaunch, is used as it is, as `connect`
  does) and otherwise fails at once with `.notHeldBySystem`, never scanning or connecting by identifier;
  `readSignal(timeout:)` asks `readRSSI` on this app's own connection
  (the only such call in all Swift; no command goes to the ring, nothing goes through the guard), parks
  its waiter in the `signal` slot and gives the dBm, or nil on a timeout or an error, and a drop ends a
  read in flight with `.notConnected`; `bluetoothIsPoweredOn` (true; false only when iOS says that
  Bluetooth is off; nil while it is starting or resetting, not allowed or not supported) feeds the app's
  "connected now" line and the lines that ask for Bluetooth; `onBluetoothUnavailable` is called when iOS
  says that Bluetooth can't be used.
- `PretendRingLink`: three pretend rings over `FakeRing`, in real time, which the app uses in place of
  `CoreBluetoothLink` in Debug builds for the Simulator. Not compiled for an iPhone or in Release.
- Tests (`RingSyncTests`, Linux and the iOS Simulator, all synthetic): a full read-only sync, read-only
  refusing the clock set, owner mode setting the clock last (and not at all after an incomplete pull),
  the marker lowering an owner build, every write passing the guard, today-only, last night read again
  in a today-only sync (the night that was cut short is replaced with its stages, also when it keeps
  its start; an empty reply takes no stored night away; a night the ring did not have yet comes in; the
  result says whether the ring was reached and how many nights came back; and the two night requests
  as extras: unanswered, cut or corrupt they leave the sync complete, silent they never end a sync that
  would have gone on without them, a ring that is silent on the sleep request is not sent the SpO2
  request, a sleep reply that comes after its request gave up counts as no night read and is stored
  only while a V2 request waits (with its own request inside the settle time, later with the
  temperature reply, in two batches and not decoded when the end of the settle time cuts it in two,
  and not at all once only UART requests are left), and
  a link that drops during one still ends the sync), live stops, no-data
  replies, settings drift in both modes, a timeout, a stall, stress without its end marker, the ring
  going silent, an error reply, a disconnect mid-sync, a corrupt V2 frame (once and twice), cancel,
  connect and discovery failures, the system hold, the pinned ring paired to the phone (the sync goes
  through the system's link, no hold), another ring paired (refused when the pinned ring doesn't
  advertise, reached by the scan when it does), both paired together, the system's link coming back
  partway through the connect, a pin without an identifier, the `SystemHold` and `ConnectRoute` rules,
  choosing another paired ring never silently, unsolicited and
  broken packets, progress, the wait rules (`ReplyWait`), the synthetic replies, the pin (old and new
  formats, matching by address or identifier, never guessing between two), the Choose my ring list (paired
  rings first, ring names only) and the async sync session; cancelling the task
  that runs a sync (the ring is let go, no hold check), late packets drained into the reply that timed
  out (UART, HRV with its end marker, a V2 frame of another type routed by its type byte), error replies
  stored raw; `LinkWaits` (no stale waiter after a timeout or cancel, a must-run wait in a cancelled
  task, inline `sync` on the queue, the `signal` slot taken only as a reading); and Ring nearby's run (`NearbyCheckRunTests`: the held link only,
  nothing discovered or written, one read in flight, the reads' exact times, a late answer not taken by
  the next read, the 180 s limit, misses, a drop, a drop queued when a read missed, a failed connect,
  cancels in each wait, and the ring always let go). `tests/test_ringkit_rules.py`
  checks the source rules: one `writeValue` call, taking a `GuardedWrite`'s bytes; `discoverServices` only
  with the two service UUIDs; no characteristic reads, no connect options, no pairing API; `retrieveConnectedPeripherals`
  only with the UART service; CoreBluetooth only under `#if canImport`; no network code; no device
  addresses or ring names; the signal read and the held-link connect used only by Ring nearby's run (and
  defined by the phone's link and the fake), which writes and discovers nothing, with the same numbers as
  RingDiaryCore's `NearbyPolicy`; one `readRSSI` call, in `readSignal`, whose answer goes only to the read
  that waits, and a drop ending that read with `notConnected`; a held-only connect that never scans.

## Rules

- **Clean room.** Code that builds or sends ring packets (`RingProtocol`, the settings profile, the
  guard's encoder, `RingSync`) is written only from `docs/PROTOCOL.md` (and the RingKit API), and the guard
  also from `ring_guard.py`.
  Whoever writes it does not open `read_connected.py`, `ring_sync.py`, `ring_check.py`,
  `tools/probe.py`, any other ring client library or any other app's code. The decoders follow the
  project's own `parsers.py` with `docs/PARSER-INTERFACE.md` and `docs/DECODER-NOTES.md`.
- **Never sent.** No RingKit code builds commands `08`, `FF`, `C9`, `CA`, `7F`, `80`, `0F`, `04`, `A1`,
  `1E`, a settings delete, or anything for a firmware-update service. The guard refuses them.
- **Synthetic data only.** Tests and golden files use `tests/vectors/*.json` (synthetic),
  `demo_data.py` (seed 7) and hand-made bytes. Real ring data (`ring.db`, backups, exports, logs,
  `tests/vectors-private/`) never goes into this package, its tests or CI.
- **No identifiers.** No device addresses, Bluetooth identifiers, ring names, personal paths, email
  addresses, team ids or bundle ids in code or tests.
- **No network.** RingKit and RingSync make no network requests.
- **Never pair.** RingSync never asks the system to pair or bond, never discovers every service and never
  reads a characteristic. It may use a link iOS has already paired (the ring asks for the pairing itself);
  it never touches the HID service. The phone ships in read-only mode: no clock set and no settings writes until a
  later, explicit owner step (effective mode = min(build, marker)).
- **Wellness wording.** Any text a person may see describes wellness trends, never health advice.
