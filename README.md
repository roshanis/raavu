<div align="center">

<img src="ios/RingDiary/RingDiary/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="96" height="96" alt="A gold ring frames the sunrise between two green hills">

# Raavu

**Local-first iPhone app for smart rings, with a Python reference toolkit.**
No Ads. No account. No cloud server. No subscription. Raw Bluetooth replies stored before decoding in SQLite.

[![Tests](https://github.com/roshanis/raavu/actions/workflows/ci.yml/badge.svg)](https://github.com/roshanis/raavu/actions/workflows/ci.yml)
![iOS · Swift 5 mode / SwiftUI](https://img.shields.io/badge/iOS-Swift%205%20mode%20%2F%20SwiftUI-0A84FF?logo=swift&logoColor=white)
![macOS · Python 3.11–3.12](https://img.shields.io/badge/macOS-Python%203.11--3.12-3776AB?logo=python&logoColor=white)
![Storage · SQLite](https://img.shields.io/badge/storage-SQLite%20(local--first)-003B57?logo=sqlite&logoColor=white)
[![License · MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

[Quick Start](#quick-start-no-ring-required) · [What's Included](#whats-included) · [Architecture](#architecture) · [Supported Rings](#supported-rings) · [Documentation](#documentation) · [Privacy](#privacy)

</div>

---

## Guiding principles

> **Protect human autonomy and psychological well-being. Raavu must never exploit anxiety, create dependency, encourage compulsive checking or manipulate users into spending more time in the app.**

**Raavu asks first.** It asks you before it looks for patterns in your tags and nights by itself, and before it repeats an experiment. The app does neither yet.

**What's new is shown once.** New people get a short tour of what Raavu can do at the end of setup. People who use Raavu already see what an update added once, under "New in Raavu". A new feature isn't finished until it is in that tour. A test checks it for everything the changelog lists as added, and the review checks that the changelog lists it.

**AI is optional.** Apple Intelligence suggesting Ask Raavu questions is off by default. The morning note the phone writes is always the plain one, from fixed rules (the Apple Intelligence wording was retired in 0.6.0). The [on-device AI principles](docs/ARCHITECTURE.md#on-device-ai-principles) keep scoring independent of AI and let you open Today without waiting for a model.

**Raavu compares each person with their own history.** That applies to resting heart rate, HRV, skin temperature, and sleep patterns. A number is read against your own usual, never against an average of other people.

| Signal | How it compares today ([docs/SCORES.md](docs/SCORES.md)) |
|---|---|
| **Resting heart rate & HRV** | While learning, HRV uses the percentage change from your own 14-day average. Once ready, both signals use your last 7 nights against your own usual range built from the 28 nights before them (using median-of-lowest-3 overnight HR to ignore loose-fit dropouts). |
| **Skin temperature** | Last night against your own 14-day average, using your own 28-night variability (between 0.15 °C and 0.50 °C, excluding outlier nights) once 14 nights exist. |
| **Sleep patterns** | Sleep efficiency uses the whole time in bed. You can correct a night the ring started too early or ended too late; what the ring recorded is kept. The Sleep card flags unreadable stages and distinguishes them from time awake. Sleep timing in the Sleep score compares against your own 28-night circular midpoint once 14 steady nights exist. Sleep need (automatic, or your own in Settings), sleep debt with a 14-night picture, regularity, weekly summary, daily tags, experiments and habits, and early-warning body drift all compare your nights against your other nights. |
| **Still migrating** | The Sleep score still uses fixed targets for duration (7 to 9 hours asleep) and stage shares (deep and REM), and Activity uses 10,000 steps; moving them to your own history is on the roadmap. |

*Naming note:* **Raavu** is the app's name. The Xcode project folders still say `RingDiary`, and a few names stored on phones (the backup key, the backups folder marker, Apple Health sync ids) keep the old spelling so existing data still opens.

---

## Quick start (no ring required)

The checks need no ring and no Bluetooth: they run made-up data through the Python reference copy and compare it with the answer files the iPhone app is tested against.

Requires `git` and Python 3.11 or 3.12 (macOS Xcode Command Line Tools provide `git`; install Python via `brew install python@3.12` or python.org).

```sh
git clone https://github.com/roshanis/raavu.git
cd raavu
python3.12 -m venv .venv
source .venv/bin/activate
pip install -r requirements-dev.txt
python -m pytest
```

Name the virtual environment `.venv` as above (the spare Mac sync calls `.venv/bin/python` directly). The Swift side runs with `swift test --package-path ios/RingKit` and `swift test --package-path ios/RingDiaryCore`. The 3-year performance test always checks sizes and query plans; its time limits apply only with `RAAVU_PERF_STRICT=1 swift test --package-path ios/RingKit`.

---

## The iPhone app is the product

The iPhone app does everything on its own: sync, scores, backups, the report for your doctor. The Python in `reference/` is kept as the **reference copy**: on every pull request the same made-up data runs through the Python and the phone's Swift, and both must give the same answers. A **manual Mac sync** (`./raavu pin`, `./raavu sync`) stays as a frozen spare that can read the ring's last week if the phone app ever cannot. It keeps its backups on the Mac only. No new Mac-only features are being added; the automatic morning sync, the iCloud Drive copy of Mac backups, the `dashboard.html` page, the Mac morning note, the Mac setup check, CSV export and the phone-backup importer were removed (`AGENTS.md` has the list). Building the iPhone app still needs Xcode on a Mac.

## What's included

The iPhone app is the product. The Python reference copy shares its SQLite schema, and cross-language golden tests check identical sentences and matching scores between Python and Swift (within a small floating-point tolerance for log-scale HRV). All readings are consumer-ring estimates for general wellness; see [docs/ACCURACY.md](docs/ACCURACY.md).

| Area | iPhone app (`ios/RingDiary`) | Python reference copy and spare Mac sync (`reference/`, `./raavu`) |
|---|---|---|
| **Bluetooth sync** | Direct CoreBluetooth via `RingKit` with live sync stages and a count ("Reading HRV… 12 of 33"), today and last night read first and shown before the older days come in, pinned ring verification (a device that only copies your ring's address is never connected to; if your own ring can't be confirmed, the app asks you to choose it again; a ring you tap is saved only after the app has connected to it; the first setup asks "Do you have a ring?", then goes one step at a time and says before that tap what the first sync changes on the ring, and that it sends the time after reading the history; a flock of starlings wanders while it looks for the ring and reads it, and gathers into a ring once the ring is ready; without a ring it shows an example morning with made-up numbers), configurable HR interval (`5/10/15/30 min`) and sensor toggles | CoreBluetooth sync via `reference/ring_client.py` with pinned ring (`ring-pin.local.json`), history pulled before clock sync; run by hand (`./raavu sync`) |
| **Write safety** | `RingGuard` allow-lists every outgoing GATT packet and blocks destructive opcodes (`0x08` power-off, `0xFF` reset, settings delete) | `reference/ring_guard.py` has its own allow-list, a little wider than the app's, and logs every TX packet to `logs/ring-tx.log` |
| **Raw-first storage** | Every raw BLE reply saved in SQLite before decoding; stale-clock readings older than 30 days are quarantined in `past_samples` / `past_sleep`, and `RingHistory.reparse()` rebuilds decoded rows offline | `raw_packets` stored first with the same 30-day stale-clock guard; `reference/ring_sync.py --reparse` replays history offline without Bluetooth |
| **Scores & insights** | Today (Readiness as one large number with "Compared with you: 5 above your usual", using at least 7 matching days from the previous 28. If a change in how sleep or temperature counts makes the comparison uncertain, Today says "about your usual" and leaves out the four-week high; Sleep and Activity in a row below it, Sleep compared only with nights that were scored alike, within 2 points; "Why this score?" shows Readiness as points per part; the cards below fold to one line until tapped; an optional "Check in before the score" asks how you feel first and covers the numbers until you answer or skip, and each answer keeps whether it came before or after the score, where Raavu can tell; a Plain or Ambient look, Ambient adding a faint tint and horizon that follow where Readiness stands next to your usual; four moments of the day choose what comes first on today's page and the strong colour behind its title (amber, green, violet): "Good morning" with last night and Readiness, "This afternoon" with your steps and a day ribbon of today hour by hour against your own usual day, "This evening" with the day's recap and tonight's window, and a dark amber page with no numbers at night; the page never rearranges while open, every card is still further down, and "Same order all day" turns it off; once at each time of day starlings, butterflies or water fly into the page's first number, or fireflies into the night's moon, a tap shows the number right away, and a finger held on it lets them fly again; with heart rate logged every 5 or 10 minutes, the Activity card also estimates how long it was raised; Today uses only this iPhone's own ring history), Trends (7d / 30d; under each chart as many dates as fit at your text size, always today, spaced so they never overlap: every day for up to 6 days of history, at most 4 from 7 days; at large text sizes every chart's number column grows so its numbers stay whole, the time labels under the charts thin out instead of running together, and a chart title's value moves under the title; each score row is labelled at both ends of its scale, and today's unfinished Activity and steps are "so far", apart from the finished days, never drawn as a drop), Interactive Daily Timeline, Score Revision History, Weekly Review, Daily Tags (with undo), Experiments and habits (one line on Today opens them; one habit against your own nights: any daily tag, with one question on Today about how much or how late, your steps or bedtime from the last 28 days, or a habit kept every day against the weeks before; the answer goes in steps, such as one drink and two or more, or lighter, usual and bigger days, and says where a change begins; time in bed, resting heart rate, bedtime, HRV, time asleep and how you felt under "Show the numbers"), Morning Check-in, Data Coverage Calendar, Weekend Sleep & Step Pace comparisons, starlings that rise from the step bar, once, on a day well past its target, Early-Warning Drift (with an optional notice, off by default, no numbers on the lock screen), Ask Raavu (sparkles button on Today: questions about your own nights, such as last week's sleep, whether travel or alcohol lines up with shorter nights, and how to sleep better; also what changed in Readiness since yesterday, your sleep and steps against the week before, and your nights after days with more steps, each with "Show the numbers"; answers computed and written by the app for a fixed list of questions, and any other question declined with questions from the list as buttons; Apple Intelligence on the phone may suggest the closest question on the list, but not when the question has no word for sleep, bed or night or asks what to take in one of a few fixed ways, and it never answers or writes anything; "Try with sample nights" is only in Debug builds, so TestFlight builds answer from the tester's own nights) | The same scores, baselines, insights, drift nudge and morning-note wording in Python (`scores.py`, `build_dashboard.build_data`, `note_facts.py`), checked against the Swift; `tools/replay_scores.py` multi-year simulator |
| **Ring battery** | Ring tab: level, and drain and time left once there are 3 hours of readings, with "Charge soon" when it is low | The same drain and time-left rules (`battery_stats.py`) |
| **Display & privacy** | Home Screen & Lock Screen widgets (`RingWidget`, reading a summary shared through Keychain), Privacy Mode (a switch under Ring tab > Settings > Display, no button on Today or Trends; hides readings and warns if the widget may still show earlier scores), App lock (off by default; Face ID, Touch ID or the passcode each time you come back), the same check before sharing a report or your data and before restoring or importing history (an iPhone without a passcode has nothing to check, and saving a locked backup copy doesn't ask), App Store privacy manifests (no tracking, no collected data), size-capped file reads, Metric/Imperial units (the iPhone's Measurement System until you pick), 12- or 24-hour times as the iPhone, Compact dashboard, Hide stress/calories, long-press score comparisons | None (no Mac screens) |
| **Backups & export** | Locked phone backups of the readings, tags, morning check-ins, experiments and corrected sleep times, sealed with an AES-256-GCM key in iCloud Keychain, and a recovery code that opens the copies saved since you have it when the keychain can't (a same-day file is replaced only when its digest proves it is the copy the app wrote, checked in the same step as the swap, and the new copy has everything in it, your tags and answers unchanged; anything else, a copy from before a restore and one from before your tags, check-ins or experiments were damaged on the phone are kept, never overwritten), one a day by itself after a sync while "Back up once a day" is on (Raavu then also clears out its own old copies: the newest 7 stay, one a week for 8 weeks, every copy from before a restore, and every copy that opens with another key or holds something that the newer one beside it lacks, apart from answers you have changed since), restoring from the folder you saved in, during the first setup ("I've used Raavu before") or in Settings, after you have seen from when to when the backup goes, Mac backup import (only on a phone that chose a Mac backups folder before 0.6.0), report for your doctor (30, 60, or 90 days as PDF and FHIR R4, made on the phone and shared only via the share sheet), plain daily data as JSON and CSV for a spreadsheet or AI tool you choose (no name or device details), all your days in one file for any spreadsheet, with every column explained in the file, per-kind Apple Health export (Sleep / Steps) | Compacted (`VACUUM INTO`) & verified `.db.gz` backups in `backups/daily` on the Mac only (skips unchanged days) |
| **Help** | Ring tab > Settings > Setup check looks at the ring, the last sync, overnight logging, the database and your backups. "Send the result" shows the text first, then lets you copy or share it: the app, build and iOS versions, the kind of iPhone, and those five results. No readings, names or ids. About, at the end of Settings, shows the version and build, the release date and what is new, and has "What Raavu can do", a list of its features with where to find each. New people see that list once as a short tour at the end of setup, and an update that adds something shows it once as "New in Raavu" | None |

The optional early-warning notice checks the local date and waking hours again before submission. A failed attempt can retry as the same run reaches 14 nights.

---

## Architecture

```mermaid
flowchart LR
    Ring["Colmi Smart Ring (BLE)"] --> Guard["Write Allow-List\nRingGuard / ring_guard.py"]
    Guard --> Raw["SQLite raw_packets\n(append-only source of truth)"]
    Raw --> Decode["Decoders\nRingDecode / parsers.py\n(cross-language goldens)"]
    Decode --> Tables["SQLite Readings\nsamples · sleep · battery"]
    Tables --> Scores["Personal-Baseline Scoring\nRingScores / scores.py"]
    Scores --> iOS["iPhone App & Widget\n(SwiftUI + HealthKit)"]
    Tables --> Backups["Verified Backups\nEncrypted iOS / Gzipped Mac"]
```

Both the Swift packages (`ios/RingKit`, `ios/RingDiaryCore`) and the Python modules are checked continuously on Linux and macOS CI against shared synthetic golden vectors, and the app itself is built in Debug and Release on every pull request. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Repository layout

```text
raavu                 Spare Mac sync command (pin, sync, backup, settings, probe)
ios/                  Native iPhone app (RingDiary), Swift package (RingKit), core models (RingDiaryCore), and widget (RingWidget)
reference/            Python reference copy (decoders, SQLite store, scores, note wording) and the spare Mac sync
scripts/              Spare Mac sync scripts (ring_sync.sh, backup_db.sh) and autosync_uninstall.sh for old installs
tools/                Golden-file generators, score replay simulator, BLE diagnostics, and screenshot helpers
tests/                Automated Python test suite and synthetic protocol vectors
docs/                 Architecture, protocol, scoring, iPhone, privacy, and accuracy documentation
```

## Use it with your ring

- **On iPhone:** Build and install `ios/RingDiary` with Xcode using a free or paid Apple ID; see [docs/IPHONE.md](docs/IPHONE.md) for the step-by-step guide (no Mac sync required). To see the first setup without a ring, use [the pretend rings in the Simulator](docs/IPHONE.md#trying-the-setup-in-the-simulator).
- **Spare Mac sync (frozen):** Run `./raavu` to see its commands (`pin`, `sync`, `backup`, `settings`, `probe`). Use it only if the phone app cannot sync: the ring keeps about 7 days.

<details>
<summary><strong>Spare Mac sync, step by step</strong></summary>

1. **Install.** Clone the repo and create `.venv` as in [Quick start](#quick-start-no-ring-required), then `pip install -r requirements.txt`. The scripts use zsh and the `sqlite3` tool, which come with every Mac. A script started with `sh` or `bash` restarts itself with zsh, and when `.venv` or `sqlite3` is missing it says what to run instead of stopping with a shell error.
2. **Free the ring.** The ring talks to one device at a time. Close the phone app, or turn off Bluetooth on the phone.
3. **Pin your ring once, by hand.** With the ring next to the Mac and not connected to a phone, run `./raavu pin` and enter the last 4 characters of the ring's advertised name. From then on the sync and the hand-run tools in `tools/` (`probe.py`, `diag.py`, `unpair_ring.py`) connect only to that ring; without a pin they connect to none. `probe.py --name` / `--address` and `diag.py <name>` choose another ring for one run only.
4. **Sync from Terminal.app.** Wear the ring near the Mac and run `./raavu sync`. Allow Bluetooth when macOS prompts, then re-run if needed. A sync:
   - finds the pinned ring (advertising, or an existing macOS link);
   - reads battery and checks logging settings against the Mac's settings (`./raavu settings`, see **Mac settings** below; by default heart rate every 30 min, SpO2, stress, HRV and temperature on), backing up previous settings to `settings-backup-<date>-<time>.json` before writing changes;
   - pulls up to 7 days of history (steps, HR, HRV, stress, SpO2, sleep, temperature) and stores raw replies first in `ring.db`;
   - sets the ring's clock to local wall time *after* pulling history (so stepping the clock backward after travel should not discard the activity counted before it, apart from steps taken in the last seconds), and says when the clock goes back. Right before that it asks again for days that are missing and reads today's and yesterday's activity once more. It leaves the clock alone when those two replies don't look complete or can't be stored. When it finds that a day's activity is still missing, or some readings had no sure date, the sync ends with "SYNC INCOMPLETE" and makes no backup: keep the ring near the Mac and sync again. If the ring answers a repeated request with another day, the sync can miss a day and still report success;
   - writes a verified `.db.gz` backup into `backups/daily` on this Mac. Nothing is copied anywhere else. If the backup cannot be saved, the sync says so and ends with an error. `./raavu backup` makes the same backup on its own; it refuses to run without a `ring.db` that holds readings, so it never replaces a good copy.

   To restore previous ring settings: `.venv/bin/python reference/read_connected.py --restore settings-backup-<date>-<time>.json` (change the Mac's settings with `./raavu settings` as well if you want them kept on future syncs).
5. **Removing an old morning sync.** A Mac that installed the automatic morning sync before it was removed can take it off with `./scripts/autosync_uninstall.sh` (the launchd jobs and `RingSync.app`; data stays).

</details>

<details>
<summary><strong>Where local files live (all git-ignored)</strong></summary>

| What | Where |
|---|---|
| SQLite database | `ring.db` (format number in `PRAGMA user_version`; a build from 0.6.0 checks the format when it opens the database, refuses a file in a higher format than it knows and writes no row to it (SQLite's own upkeep may still run; every committed row is kept). Finish any running sync or reparse before switching builds, and don't run different versions against the same Mac database; a newer app build with the same format opens as usual) |
| Backups (never pruned) | `backups/daily/ring-<date>.db.gz` (decompress with `gunzip -k`) |
| The Mac's settings (`./raavu settings`) | `settings.local.json` |
| The time zone the ring's clock was last set in, and whether a sync still has to set it | `.ring-clock.local.json` |
| Sync & TX guard logs | `logs/`, `sync-*.txt` |
| Ring pin | `ring-pin.local.json` |

Files left by removed features (`dashboard.html`, `today.json`, `exports/`, `morning-note.local.json`, iCloud Drive's `Colmi Ring Backups`) are not touched or deleted.

</details>

<details>
<summary><strong>Mac settings</strong></summary>

`./raavu settings` shows the Mac's settings and changes them, one at a time. They are kept in `settings.local.json` in the project folder; with no file, the defaults below are used.

| Setting | Values | Default | What it does |
|---|---|---|---|
| `heart-rate` | `5`, `10`, ... `60` (minutes), `on`, `off` | on, every 30 minutes | How often the ring measures heart rate by itself |
| `spo2`, `stress`, `hrv`, `temperature` | `on`, `off` | on | Whether the ring measures these by itself |

For example `./raavu settings heart-rate 15` or `./raavu settings spo2 off`; `./raavu settings reset` goes back to the defaults. A wrong value (say `heart-rate 7`) changes nothing and lists the values that work. The ring gets the logging settings at the next Mac sync. These are the Mac's settings only: the iPhone app has its own, on its Ring tab, and whichever syncs last sets the ring. If `settings.local.json` cannot be used (for example after a mistake while editing it by hand, or when it is a link to another file or other users of the Mac can change it), the sync says why, leaves the ring's settings as they are and still reads the history.

</details>

<details>
<summary><strong>Known rough edges (spare Mac sync)</strong></summary>

- macOS can pair with the ring as if it were a mouse and then keep it connected. What triggers this is not established, so it cannot be ruled out. Reading the ring's Bluetooth "Human Interface Device" service may be one cause, so `tools/probe.py` no longer reads that service unless you add `--all`. `tools/unpair_ring.py` removes that pairing (dry run by default; only the pinned ring). It uses an undocumented macOS interface, which Apple can change or remove; when it is missing, the tool prints the steps with Homebrew's `blueutil` instead.
- After a flight the ring can still be on another date than the Mac. The spare Mac sync files sleep, HRV, stress, SpO2 and temperature by the ring's own date, when the ring's activity shows the same date before and after they were read. When that isn't certain, or the ring's date is more than a day from the Mac's, it keeps them raw, says which they are and asks for one more sync, which reads again what the ring still has. That can also happen when midnight passes during a sync. It also says when an answer from the ring did not come in time. When the activity before or after those readings shows no date, for example because the ring was not worn, the Mac's date is used only if the last time this Mac set the ring's clock was in the time zone it is in now, no sync since got as far as the clock without setting it, no date in the activity says otherwise, and midnight is more than an hour away. Two gaps are left: the first sync after a flight can miss a day of heart rate, and the ring gives stress for its current day only, so stress that waits for another sync is lost when that day ends. The [iPhone sync from 0.6.1 on](docs/IPHONE.md) checks the ring's activity dates and can leave uncertain readings out of history.
- The ring's clock is set to local time. Moving it backwards, after travelling west or when daylight saving ends, was seen to make the ring drop that day's activity. The sync therefore reads all history first and sets the clock last, and only when its replies for today and yesterday look complete right before, so what the ring had counted should already be saved in `ring.db` (apart from steps taken in the last seconds, and from a day the ring answered with another day's activity, which the sync doesn't notice yet), and it says so when the clock goes back (it remembers the last time zone in `.ring-clock.local.json`). The ring itself may still start that day's step count again from a lower number; that is inside the ring and cannot be changed from here.
- The scripts in `tools/` are research tools. `reference/read_connected.py --listen-input` also records the Mac's keyboard, mouse and media-key events; it needs two extra Python packages (`.venv/bin/pip install -r requirements-diagnostics.txt`) and the macOS Input Monitoring permission.

</details>

---

## Supported rings

| Model | Hardware / Firmware | Status | Notes |
|---|---|---|---|
| **Colmi R09** | `RT09_V3.1` / `RT09_3.10.22` | Tested | Daily iPhone sync (and the spare Mac sync): sleep, HR, HRV, SpO2, skin temp, stress, steps, battery |
| **Colmi R02 / R06 / R10 / R12** | Colmi UART/V2 family | Untested | Same protocol family; not yet verified on physical hardware |
| **Rebranded Colmi/Yawell clones** | Colmi UART/V2 family | Untested | Hardware reports welcome (strip ring names, MAC/UUIDs, and personal readings before sharing) |

---

## Documentation

| Document | Contents |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Python + Swift module layout and cross-language golden parity tests |
| [docs/IPHONE.md](docs/IPHONE.md) | Building, installing, and using the native iPhone app and widget |
| [docs/FAQ.md](docs/FAQ.md) | Common questions: 10-year storage growth, backups, raw packets, privacy, and supported rings |
| [docs/SCORES.md](docs/SCORES.md) | Exact formulas for Sleep, Readiness, Activity, usual ranges, sleep debt, weekly review, daily tags, and check-ins |
| [docs/PROMISES.md](docs/PROMISES.md) | The 45 rules Raavu must always keep (scores, early-warning nudge, ring safety, your data, privacy, display, wording), the tests that check them, and the promises broken today |
| [docs/CHAOS.md](docs/CHAOS.md) | The chaos loop: a test that attacks the phone's sync and saved data (dropped links, damaged packets, a killed app, a phone clock moved by hours), Ask Raavu, the day ribbon and the database file (format numbers, journals, damaged files), checks twelve rules, and what it found |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Colmi R09 BLE GATT services, UART/V2 framing, and command bytes |
| [docs/EXPORT.md](docs/EXPORT.md) | The plain daily data export (JSON and CSV, version 1): fields, units and limits |
| [docs/PRIVACY.md](docs/PRIVACY.md) | Data locations, iCloud / HealthKit / morning-note disclosures, and what to strip before sharing |
| [docs/ACCURACY.md](docs/ACCURACY.md) | Sensor limitations, firmware sleep-staging caveats, and non-medical scope |
| [docs/FIRMWARE_SPEC.md](docs/FIRMWARE_SPEC.md) | Open/ODM ring firmware specification and GATT blueprint |
| [docs/APP-DESIGN.md](docs/APP-DESIGN.md) | iOS visual system, accessibility, and card conventions |
| [docs/DECODER-NOTES.md](docs/DECODER-NOTES.md) & [docs/PARSER-INTERFACE.md](docs/PARSER-INTERFACE.md) | Edge-case decoder notes and parser contract |
| [docs/PROVENANCE.md](docs/PROVENANCE.md) | Protocol provenance and how the project was built |
| [docs/BUILD-FAQ.md](docs/BUILD-FAQ.md) | Short questions and answers about the app, how it was built with coding agents, the principles, and what went wrong |
| [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) & [AGENTS.md](AGENTS.md) | Vulnerability reporting, guard boundaries, DCO sign-off, three-agent cross-review, and owner-only approval on GitHub for every `.md` change |

---

## Privacy

The [repository privacy checks](docs/PRIVACY.md#repository-checks) flag unreviewed binary files and report text matches without echoing their contents.

Your ring data stays in the iPhone app (and on your Mac, if you use the spare Mac sync). There is no account and no server. A report for your doctor or the file of all your days leaves the phone only when you share it yourself. The iPhone's own backup (iCloud or a computer), if you use one, includes Raavu's data as it does most apps' data. Raavu itself has two explicit exceptions, both off until you turn them on:

1. **Locked phone backups (opt-in):** Only if you choose a backups folder in the iPhone app, it writes encrypted copies of your readings, tags, morning check-ins, experiments and corrected sleep times, sealed with a key in your iCloud Keychain. It also shows you a recovery code to keep: with it the copies open on another Apple account too, or when iCloud Keychain is off. Copies saved before you had the code can still need the key they were locked with. A copy that is only on the iPhone is lost with it, so choose a folder that is also kept somewhere else. With **Back up once a day** on, it saves one by itself after a sync and clears out its own old copies. The phone verifies the saved bytes before replacing a backup or skipping a duplicate.
2. **Apple Health (opt-in):** Choose Sleep, Steps or both in Ring tab > Settings > Apple Health. Turning either off stops new transfers of that kind, even during an export. A request already sent to Health can finish. Remove can delete earlier entries while sending is off. A new install sends only the days after it was installed. A phone already sending can finish interrupted corrections after an update. **Show Apple Watch workouts** in the same place, also off until you turn it on, shows the workouts recorded on your watch on the Activity card. Raavu reads the day's workouts and their heart rate from Health when you open that day's Activity card, shows only the watch's and keeps no copy.

To start over, or before you pass the phone on, use Ring tab > Settings > **Delete all my data**. It deletes your ring history, everything else you saved in Raavu and its settings, and, if you choose it, what it sent to Apple Health. In the app only one date stays, without readings, so that later exports leave older entries in Apple Health alone. Backup files in a folder you chose stay there. The key that opens them stays too, in your iCloud Keychain, or on this iPhone alone when iCloud Keychain is off. So anyone who can use the files and the key, or the files and your recovery code, could bring the history back. Before you pass the phone on, delete those files, forget the ring in iPhone Settings > Bluetooth if it is there, and erase the iPhone (iPhone Settings > General > Transfer or Reset iPhone).

**Your data stays yours.** Ring tab > Settings > Your data makes one file with every day since your first. You can read it without Raavu, and old files keep opening: later versions only add columns at the end ([docs/EXPORT.md](docs/EXPORT.md)). The file leaves the phone only when you share it.

The spare Mac sync sends nothing anywhere: its backups stay in `backups/daily` (but iCloud Desktop & Documents sync uploads `ring.db` if the project folder lives in those folders).

Note that stock Colmi ring firmware has no BLE pairing security, so anyone within Bluetooth range can read history stored on an unconnected ring. Full details in [docs/PRIVACY.md](docs/PRIVACY.md).

The [device checklist](docs/PROMISES.md#device-checks) covers VoiceOver, grayscale, large text, privacy transitions and wording alongside the automated checks.

## Accuracy and limits

After a flight or a daylight saving change, the iPhone checks the ring's date before it counts back to earlier days. If the ring disagrees with the saved time zone, the phone checks the date again. Around midnight it may read some history twice, even if the first activity with a date arrives late. Both answers can be from the same day, even if the ring updates a reading between them. A sync that has to reread history because of midnight reports partial and leaves the ring clock alone. A sync that crosses a quarter hour can also check the date again. If that check fails, the sync reports partial and keeps readings whose dates are clear. It keeps any readings it still cannot date in their original form and leaves the clock alone. A later sync can recover readings only while the ring still has them. Without recorded steps to show the ring's date, or when its replies are late or incomplete, readings can still land a day off or be missing, and readings already saved a day off are not moved. This was tested in simulated syncs, not yet on a real ring after a flight. [Clock changes and limits](docs/ACCURACY.md) explains what happens near midnight.

If the ring's activity reply loses its first packet, that sync saves steps and distance but not calories (the calorie scale is only in that packet), so the calories already saved stay as they were. Readings no body can give (for example a heart rate under 25 or over 230 bpm, or SpO2 over 100 %) are not saved; see [docs/CHAOS.md](docs/CHAOS.md) for the ranges.

An explicit zero-step reading counts in Activity history. A day without step readings stays blank. Readiness shows progress for the signal with the most usable nights. Decoded readings or nights dated more than 1 day ahead of sync are dropped, and stale-clock readings or nights ending more than 30 days before sync (such as a dead-battery clock reset to 2000-01-01) are quarantined in `past_samples` and `past_sleep` while `raw_packets` keeps every raw reply verbatim.

This is not a medical device; it is a personal wellness project. Sleep stages come from the ring's firmware and are not validated against polysomnography, and the ring's HRV and SpO2 values have not been checked against a clinical reference device. All scores are simple, documented estimates, not the algorithms of Oura or any other ring maker. See [docs/ACCURACY.md](docs/ACCURACY.md).

---

## Roadmap

Current release: **0.7.4** (tag `v0.7.4`, 2026-12-29). What each release holds is in [CHANGELOG.md](CHANGELOG.md). Friends and family test it through TestFlight; `tools/testflight_upload.sh` builds the TestFlight copy on a Mac and uploads it only with `--upload` ([docs/IPHONE.md](docs/IPHONE.md#testflight)).

### Shipped on `main`
- Native iPhone app (`RingDiary` + `RingKit` + `RingWidget`) with direct CoreBluetooth sync, configurable sensor logging, Apple Health per-kind switches, Apple Watch workouts on the Activity card (off until you turn them on), daily tags, experiments and habits, morning check-in, dream diary (written or spoken, off until you turn it on), a feature tour for new people and "New in Raavu" after an update, interactive daily timeline, score revision history, weekly review, early-warning drift, privacy mode, metric/imperial units (the iPhone's own Measurement System until you pick), report for your doctor (PDF and FHIR R4), and Ask Raavu (questions about your own nights).
- Locked phone backups (readings, tags, morning check-ins, experiments and corrected sleep times) sealed with an AES-256-GCM key in iCloud Keychain, a recovery code for them, one a day by itself, and restoring in the first setup or in Settings.
- Compacted `ring.db` schema (`WITHOUT ROWID`) and verified `.db.gz` backups with unchanged-day skipping.
- Safer phone file handling: temporary database copies cleaned up, size-capped reads, imports that refuse anything but real tables, and App Store privacy manifests.
- Nights with sleep-stage codes the app can't read yet are shown as such, never as sleep or awake.
- Multi-year synthetic score replay tool (`tools/replay_scores.py`).
- The Mac-only extras removed; the Python stays as the reference copy plus a frozen spare manual sync.
- The `mac/` folder renamed to `reference/`, since it is mostly the copy the phone is tested against.

### Planned / in progress
- Personal baselines for Sleep score (duration and stage shares; timing already compares against your own 28-night midpoint) and Activity targets (replacing fixed defaults).
- Writing ring logging settings from the iPhone without a full sync.

---

## Credits & License

- [colmi_r02_client](https://github.com/tahnok/colmi_r02_client) by Wesley Ellis (MIT): connection layer used until 2026-12; `reference/ring_client.py` now sends the same packets directly.
- [Gadgetbridge](https://gadgetbridge.org/) (AGPL-3.0-or-later): Colmi/Yawell protocol reference (see [docs/PROVENANCE.md](docs/PROVENANCE.md)).
- Built with AI coding agents and tested on physical Colmi R09 hardware.

Released under the [MIT License](LICENSE). Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Colmi and other names are trademarks of their respective owners; this project is not affiliated with or endorsed by any of them.
