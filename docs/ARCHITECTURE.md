# Architecture

## The code on one page

Raavu is an iPhone app. It asks the ring for what it recorded, keeps every reply on the phone, and works out the scores there.

**What happens in a sync, in order**

| Step | In plain words | Where |
|---|---|---|
| 1. Ask | The app sends the ring a request, such as "last night's sleep". Only requests on a fixed list can leave the phone. | `RingSync` sends, `RingGuard` holds the list |
| 2. Keep | Every reply is saved as it came, before anything reads it. | `RingIngest`, `RingStore` (the file `ring.db`) |
| 3. Read | The bytes become heart rate, steps, sleep stages and temperature. | `RingDecode` |
| 4. Score | Sleep, Readiness and Activity are worked out, next to your own earlier days. | `RingScores` |
| 5. Show | Today, Trends and the Ring tab draw it. | `RingDiary` (the screens), `RingDiaryCore` (their words and rules) |

**Where to look when you want to change something**

| You want to change | Start in |
|---|---|
| The Today page | `TodayView.swift`, with its cards in `DashboardCards.swift` and the order of the day in `TodayMoment.swift` |
| Trends | `TrendsScreen.swift` |
| The first setup | `SetupView.swift`, with its steps and words in `FirstSetup.swift` |
| The flock of starlings | `FlockView.swift` draws it; where each bird is, and when it moves, is in `Flock.swift`, and the shape of the flock while it flies in `SwarmBody.swift` |
| What flies into Today's first number | `ArrivalView.swift` draws it; when each plays is in `Arrival.swift`, when the number shows is in `Landing.swift`, and where every butterfly, stroke of water and firefly is in `Butterflies.swift`, `Water.swift` and `Fireflies.swift`. Like the starlings, each swarm is one body (`SwarmBody.swift`) |
| The feature tour and "New in Raavu" | `FeatureTour.swift` (the features, one entry each), `FeatureTourViews.swift` |
| The Ring tab and Settings | `RingScreen.swift`, `SettingsPage.swift` |
| How a score is worked out | `Scores.swift`, explained in [SCORES.md](SCORES.md) |
| "Compared with you" | `UsualComparison.swift` |
| When and how the phone syncs | `RingSyncModel.swift` (when), `SyncEngine.swift` (how) |
| What Ask Raavu can answer | `AskQuestions.swift` (the questions), `AskRaavu.swift` and `AskCompare.swift` (the answers) |
| The widget | `RingWidget`, drawn by `WidgetFaces.swift` |
| Apple Health, backups, the doctor report, the file of all days | `RingHealth`, `PhoneBackup.swift`, `RingReport`, `AllDaysExport.swift` |
| Deleting everything | `DeleteAll.swift` (what and in which order), `DeleteAllRun.swift` (doing it) |

**The four parts of the repository**

- `ios/RingKit`: the ring, the database and the scores. No screens, so it is tested on any computer.
- `ios/RingDiaryCore`: the words and rules of the screens. No screens either, tested the same way.
- `ios/RingDiary`: the app you see, and its widget. Built only on a Mac.
- `reference`: the same reading and scoring in Python. The iPhone's results are checked against it. It also runs the spare sync on a Mac.

**Three rules that hold everywhere.** The ring gets only requests on the list. Readings are added and never overwritten without keeping the old one. Nothing leaves the phone unless you send it. [PROMISES.md](PROMISES.md) has all of them, each with its test.

The rest of this page has the details.

## In more detail

Raavu is a local-first native SwiftUI iPhone app for Colmi smart rings, paired with a Python reference copy and spare manual Mac sync that share one SQLite database format and are verified to match through cross-language golden tests.

## System overview

```text
                       Colmi Smart Ring (BLE)
                      /                      \
       CoreBluetooth (bleak)            CoreBluetooth (RingSync)
            /                                        \
   +--------------------+                   +----------------------+
   | Python reference + |                   |    iPhone (Swift)    |
   | spare Mac sync     |                   |    (the product)     |
   +--------------------+                   +----------------------+
   | ring_pin.py        |                   | RingGuard            |
   | ring_guard.py      |  allow-list       | RingProtocol         |
   | read_connected.py  |  every GATT write | RingDecode           |
   | ring_sync.py       |                   | RingIngest           |
   | parsers.py         |                   | RingStore (SQLite)   |
   | ingest.py          |                   | RingScores           |
   | store.py (SQLite)  |                   | RingHealth (Health)  |
   | scores.py          |                   | RingReport (PDF/CSV) |
   | body_drift.py      |                   | RingDiaryCore        |
   | note_facts.py      |                   | RingDiary (SwiftUI)  |
   | build_dashboard.py |                   | RingWidget (Keychain)|
   | backup_db.sh       |                   +----------------------+
   +--------------------+                             |
            |                                         |
            v                                         v
     ring.db + backups/                     ring.db + chosen folder
     (ring-YYYY-MM-DD.db.gz,                (ring-phone-YYYY-MM-DD.db.gz,
      on the Mac only)                       roshi-ring-backups.json)
```

## Which side is the product

The iPhone app is the product and works without a Mac. The Python side is kept as the executable reference that the Swift is checked against (see "Cross-language golden parity" below) and as a frozen spare manual sync (`./raavu sync`). The Mac-only extras (automatic morning sync, `RingSync.app`, the iCloud Drive copy of Mac backups, `dashboard.html`, the Mac morning note, `doctor.py`, CSV export, the phone-backup importer) were removed; `AGENTS.md` lists which file is which.

## Core design principles

1. **Raw replies first.** Both `ring_sync.py` (Python) and `RingIngestor` (Swift) write every raw Bluetooth reply into `raw_packets` before decoding it into `samples` and `sleep_sessions`. Running `--reparse` (or `RingHistory.reparse()`) rebuilds all derived rows offline whenever a decoder improves.
2. **Allow-listed writes only.** Every outgoing GATT write passes through `ring_guard.py` (Python) or `RingGuard` (Swift). Writes outside the allow-list (history and battery reads, the clock, the logging settings, live heart rate) are refused; on the Mac every packet, sent or refused, is logged to `logs/ring-tx.log`.
3. **Append-only during sync and import.** `store.py` and `RingDatabase` wrap syncs and imports in a no-delete guard (`withNoDeletes`) so raw replies and prior readings cannot be deleted accidentally.
4. **No network requests in the iPhone app.** Automated tests verify that the iOS app makes no network requests. Data leaves the phone only through explicit, opt-in Apple OS boundaries: a user-chosen backups folder (which can belong to a cloud service), Apple Health, or a manual iOS share sheet action (Report for your doctor / Share plain data / All your days in one file).
5. **Single source of truth via golden files.** Python is the executable reference for packet decoding, database rules, history import, scores, body drift, dashboard day metrics, and plain morning-note wording. Swift modules mirror those rules and are checked against generated JSON fixtures on every CI run.
6. **Protect human autonomy and psychological well-being.** Raavu must never exploit anxiety, create dependency, encourage compulsive checking or manipulate users into spending more time in the app.
7. **Ask first.** Raavu asks before it looks for patterns in someone's tags and nights by itself, and before it repeats an experiment. Until they say yes, it does neither. This holds with and without AI. Comparing the tags a person tapped, or an experiment they opened, is not such a search. Neither feature exists yet ([#251](https://github.com/roshanis/raavu/issues/251)).
8. **Show what's new, once.** A change that adds something a person can see or use shows it to new people and to people who use Raavu already. It adds an entry to `FeatureTour.swift`, and its line under "Added" in `CHANGELOG.md` names that entry; `tests/test_feature_tour.py` fails when a line there names none. Whether a new feature has a line there is for the review. New people see the whole tour once, at the end of setup. Others see what an update brought once, under "New in Raavu". The list stays in Settings. It is never repeated, never a notification or a badge, and it turns nothing on.

### On-device AI principles

These rules apply to every AI feature in the Raavu iPhone app.

1. **All ring data stays on the device.** AI processes readings and derived data locally. Nothing goes to a remote model.
2. **No external AI API keys.** The app never uses one or asks you to supply one.
3. **No recurring AI inference costs.** Running AI must incur no per-request or subscription fees.
4. **AI never generates or changes numerical scores.** Raavu calculates each score using the [scoring rules](SCORES.md). AI may explain the result.
5. **No medical diagnoses.** All wording follows the [general wellness rules](PROMISES.md#wording).
6. **Fall back automatically.** If Apple Intelligence is unavailable, disabled or fails, Raavu uses its built-in rules. The morning note the phone writes is always the plain version (its Apple Intelligence wording was retired in 0.6.0). For Ask Raavu, nothing changes but the "Did you mean" button: a typed question is answered only when it is on the fixed list, with or without AI.
7. **Show the dashboard without waiting for AI.** Today displays the available data and plain note immediately.
8. **Protect [human autonomy and psychological well-being](#core-design-principles).** A morning note must never use worry or suspense to get someone to check again.

See [Privacy](PRIVACY.md) for the separate choices you control about backups, Apple Health and sharing.

## Repository layout

| Path | Role |
|---|---|
| `reference/read_connected.py`, `reference/ring_pin.py`, `reference/ring_guard.py`, `reference/ring_sync.py` | macOS BLE discovery, pinning, write guard, and sync loop |
| `reference/parsers.py`, `reference/ingest.py`, `reference/store.py` | Packet decoders, raw-packet replay, and SQLite schema/queries |
| `reference/scores.py`, `reference/body_drift.py`, `reference/battery_stats.py`, `reference/note_facts.py` | Sleep / Readiness / Activity scores, multi-night drift nudge, battery stats, plain note facts |
| `reference/build_dashboard.py` | The dashboard's numbers (`build_data`, `day_baseline`, `today_payload`), the reference for the phone's Today and Trends |
| `scripts/ring_sync.sh`, `scripts/backup_db.sh`, `reference/settings.py`, `reference/raavu.py` | The spare manual sync, its verified gzipped local backups, its logging settings and the `./raavu` command |
| `ios/RingKit/` | Cross-platform Swift package (builds and tests on both Linux CI and macOS/iOS): `RingTime`, `RingProtocol`, `RingGuard`, `RingDecode`, `RingStore`, `RingIngest`, `RingScores`, `RingSync`, `RingHealth`, `RingReport` |
| `ios/RingDiaryCore/` | Pure Swift core for the iPhone app: Today's short summary, wording rules, backup state, tags, weekly review, widget snapshot |
| `ios/RingDiary/` | SwiftUI iPhone app (`RingDiary`) and home-screen widget extension (`RingWidget`) |
| `tools/make_*_golden.py` | Generators and `--check` verifiers for cross-language golden fixtures |
| `tests/` | Python unit, property (Hypothesis), doc-rule, and iOS project-rule tests |

## Cross-language golden parity

Generator scripts under `tools/` keep Python and Swift aligned without duplicating test logic by hand. The main ones:

| Generator | Verifies parity for |
|---|---|
| `tools/make_protocol_golden.py` | Outgoing BLE command bytes and packet checksums |
| `tools/make_guard_golden.py` | Write allow-list decisions (`ring_guard.py` <-> `RingGuard`) |
| `tools/make_decode_golden.py` | UART and V2 BigData packet decoding (`parsers.py` <-> `RingDecode`) |
| `tools/make_store_golden.py` | SQLite schema and upsert/dedup semantics (`store.py` <-> `RingStore`) |
| `tools/make_schema_golden.py` | Exact SQLite `CREATE TABLE` / index schema parity (`store.py` <-> `RingStore`) |
| `tools/make_reparse_golden.py` | Offline raw-packet replay parity (`ingest.py` <-> `RingIngest`) |
| `tools/make_import_golden.py` | Add-only history import and conflict counting (`HistoryImport`) |
| `tools/make_scores_golden.py` | Daily Sleep / Readiness / Activity scores and the plain morning note (`scores.py`, `note_facts.py` <-> `RingScores`) |
| `tools/make_drift_golden.py` | Multi-night body-drift early-warning nudge (`body_drift.py` <-> `RingScores`) |
| `tools/make_promise_golden.py` | 40 random made-up months through the scores and the nudge, with the promises in `docs/PROMISES.md` checked on both sides |
| `tools/make_dashboard_golden.py` | Dashboard day metrics, trends, and battery overview |
| `tools/make_e2e_golden.py` | End-to-end raw packet ingest -> SQLite -> scores replay |
| `tools/make_today_fixture.py` | Fixture for the short summary's shape, the same in Python and Swift |

Run every parity check locally with:

```sh
for s in tools/make_*_golden.py; do .venv/bin/python "$s" --check; done
swift test --package-path ios/RingKit
swift test --package-path ios/RingDiaryCore
.venv/bin/python -m pytest -q
```

## Database and backup storage

- `ring.db` uses `WITHOUT ROWID` on `samples(kind, ts)` (removing redundant primary-key index storage) and stores `raw_packets.hex` as compact binary `BLOB`s while staying backward-compatible with legacy hex-text rows.
- `ThreeYearPerformanceTests` (`ios/RingKit/Tests/RingKitTests/ThreeYearPerformanceTests.swift`) builds a 1,095-day synthetic SQLite database once per test run to verify `EXPLAIN QUERY PLAN` index usage (no full-table scans) and time cold Today, 90-day and 365-day Trends, backup + gzip + lock, and `reparse()`. The row counts, query plans and backup size are always checked. The time limits are enforced only with `RAAVU_PERF_STRICT=1` (run it on a quiet machine of your own); on shared CI runners and the iOS Simulator the times are printed, not asserted, because the same code runs several times slower from one run to the next there.
- Backups are never plain file copies: the Mac uses `sqlite3 ... "VACUUM INTO ..."`, checks `PRAGMA integrity_check`, compresses deterministically with `gzip -n`, verifies with `gzip -t`, and skips writing when unchanged. The iPhone uses `sqlite3_backup_init`, checks integrity and ring tables, streams gzip via `zlib`, verifies the decompressed SHA-256, seals the archive with AES-256-GCM using a 256-bit key in iCloud Keychain (`BackupLock`; since 0.7.6 a new key is made from a recovery code of 28 letters and digits to keep, `BackupRecoveryCode`), and writes atomically through a temporary name.
