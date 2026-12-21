# The chaos loop

The chaos loop is a test that tries to break the phone's sync and saved data on purpose, then
checks that a short list of rules still holds. Since 0.5.0 it also attacks Ask Raavu and the day ribbon,
which read that data. It runs a made-up ring (`FakeRing`, synthetic data
only) against the real sync engine and a real database file, many times over, with a fixed random
seed so every failure can be replayed.

The idea comes from running a service on a staging copy and attacking it for weeks before launch.
Raavu has no server, so the "service" here is the path from the ring to the screen: the Bluetooth
sync, the decoders, the database on the phone and the numbers on Today.

Test: `ios/RingKit/Tests/RingSyncTests/ChaosLoopTests.swift`.

## The rules

| # | Rule |
|---|---|
| C1 | A reading the phone has saved is never lost. A value replaced by a later sync is kept in `past_samples`, a replaced night in `past_sleep`. |
| C2 | Nothing is made up: every saved reading and night is one the ring really holds, and no reading a body cannot give is saved. |
| C3 | The database file is never damaged (`PRAGMA integrity_check`), also in the copy a killed app leaves behind. |
| C4 | Every sync ends in bounded time and lets go of the ring. |
| C5 | Ring safety: settings are never written, and the clock is set only after every history read came back whole (promise R2). |
| C6 | Today's numbers can always be worked out: no error, and every score is 0 to 100 or blank. |
| C7 | It heals: one plain sync after the trouble leaves every reading a never-troubled phone has. |
| C8 | The sync's progress never goes back (the "12 of 33" count and the bar), "today stored" comes at most once and only in the morning's full pull, and Today is shown early only when today's steps came in whole: the steps it shows then are the steps it shows when the sync ends. (0.5.0) |
| C9 | Ask Raavu's answer check stops every worded answer that brings in a word, number, unit, "not" or picture the facts do not hold, and lets through every answer made only of the facts' own words and numbers and the fixed word list. (0.5.0) |
| C10 | Ask Raavu's facts can always be worked out and say nothing untrue on their face, whatever the nights hold: no minus number, every clock a real time, never more time asleep than in bed, a night count no bigger than the period, at most six lines. (0.5.0) |
| C11 | The day ribbon is drawn or left out cleanly, whatever the hours hold: no minus hour, a "busiest" label only on the biggest hour, the band in order from 06:00, one scale for both halves, and a spoken sentence with the real total and real times. (0.5.0) |
| C12 | A ring database file whose committed format is newer than this version's is refused as newer, and none of its bytes (the file, its -wal and its -journal) change; a file of this version's format or older opens with every committed reading and is numbered; a file that can't be opened is never changed; nothing is left in the temporary folder. (0.6.0) |

## The trouble

Before most syncs the loop picks one or more of these at random:

- **The ring:** drops the link partway through a reply; stops answering partway through; sends a
  packet whose checksum (or a frame whose CRC) is wrong; sends random bytes; sends the whole reply
  twice; answers with an error; sends packets nobody asked for in the middle of a reply; answers
  slowly but correctly; sends a big-data frame in the wrong order; cannot be reached at all.
- **The ring's firmware (round 2):** packets that pass every checksum but carry nonsense: heart
  rates of 0 to 3 and 240 to 255, HRV and stress of 255, SpO2 of 255 %, skin temperature of 45.5 °C,
  65,535 steps and 65 km in one quarter hour, a night whose stages add up to 17 times its length,
  and an activity slot dated 2099 inside an otherwise healthy reply.
- **The phone's clock (round 4, 0.6.0):** the phone's clock is 1, 10, 13 or 24 hours ahead of or
  behind the ring's, from the start of the sync or from a random request on (a flight to another time
  zone before the sync sets the ring's clock, the clock put right by the network, daylight saving). The
  made-up ring keeps only its own last seven days of heart-rate log, so a phone whose date differs asks
  for a day it does not have.
- **The phone:** the app goes to the background (the sync is cancelled at a random request); the
  app is killed (the database files are copied as they are at that moment and opened as the next
  launch would open them); the app is closed and opened again between syncs.

Each round is a new phone with 2 to 6 troubled syncs, then one plain sync to check C7. Since round 3
(2026-12-18) each troubled sync is one of the phone's own kinds, picked at random: the morning's full
pull, a today-only sync (also reading last night again, or yesterday's steps), or a steps-only read.

**Round 3 (0.5.0) adds three loops with no ring in them:**

- **Ask Raavu's answer check** (`AskCheckChaosTests`, C9): 2,000 made-up "worded answers" per run, built
  from four sets of facts (one with a month in French), the fixed word list and the facts' numbers with
  their units. Two in three carry one poison: a word in another script (Russian, Japanese, Hindi,
  Malayalam, Greek, Arabic, Korean), a Latin-looking word that is not ASCII (full-width letters, accents,
  look-alike letters), a health word, a new number, a number with another unit, a "not", or a picture.
- **Ask Raavu's facts** (`AskRibbonChaosTests`, C10): 1,000 sets of up to 45 nights around a random day,
  with missing values, nights longer asleep than in bed, bedtimes out of range, the same night twice,
  bad dates and days outside the window, random Daily tags, every question, five locales.
- **The day ribbon** (`AskRibbonChaosTests`, C11): 4,000 sets of hours with minus steps, 30,000-step
  hours, wrong lengths and "now" from before midnight to past 22:00.

**Round 4 (0.6.0) adds a loop on the database file** (`FormatChaosTests` on the phone, `tests/test_chaos_format.py`
for `store.py`, C12): 400 files per run (200 for `store.py`), each with a format number from far below to far
above this version's (the smallest and largest numbers SQLite holds included) and a random shape: closed
cleanly, in WAL mode with everything copied back, the number committed only in a -wal file (with the
writer's -shm, without one, or with a -shm of random bytes), a torn -wal tail with another number never
committed, a hot rollback journal over a spilled change to another number, random bytes, a file cut short,
an empty file. Each is opened as the phone's own database, as the reader beside the writer, and (when it is
one file) as a backup to import.

## Running it

CI runs 40 rounds (about 6 seconds). For a longer run:

```sh
CHAOS_ROUNDS=2000 CHAOS_SEED=99 swift test --package-path ios/RingKit \
  --filter RingSyncTests.ChaosLoopTests
```

A failure message names the round, the sync and the trouble picked, so the same seed replays it.
The three loops without a ring take the same two settings (`CHAOS_ROUNDS=40` gives 2,000 answers,
1,000 sets of nights and 4,000 ribbons):

```sh
CHAOS_ROUNDS=400 swift test --package-path ios/RingKit --filter RingScoresTests.AskCheckChaosTests
CHAOS_ROUNDS=400 swift test --package-path ios/RingDiaryCore --filter AskRibbonChaosTests
CHAOS_ROUNDS=400 swift test --package-path ios/RingKit --filter RingStoreTests.FormatChaosTests
CHAOS_ROUNDS=400 python -m pytest tests/test_chaos_format.py
```

## What it found

| # | Date | Finding | Fix |
|---|---|---|---|
| 1 | 2026-12-15 | When the first packet of an activity reply (its header) was lost or damaged, the data packets were read without the header's calorie-scale flag, so calories were saved **ten times too small**, and they replaced the right values. They stayed wrong until a later whole sync of that day, and a day that had left the ring's 7-day window stayed wrong for good. Steps and distance were right. | A reply with no header now saves steps and distance but leaves calories out, so the stored calories stay as they were (`RingDecoder.steps`, `parsers.parse_steps`, DECODER-NOTES row 11). Tests: `ChaosLoopTests.test_finding1_…`, `tests/test_chaos_calories.py`. |

| 2 | 2026-12-15 | Readings no body can give were saved whenever the ring sent them with a right checksum: a heart rate of 1 (which could become the night's resting heart rate and move Readiness), SpO2 of 255 %, skin temperature of 45.5 °C (which could set off the early-warning nudge), 65,535 steps in 15 minutes, and a 17-hour night inside a 1-hour window. | An app filtering rule: saving now leaves out readings outside wide fixed ranges (heart rate 25 to 230 bpm, HRV 1 to 300 ms, stress 0 to 100, SpO2 50 to 100 %, skin temperature 20 to 42 °C, per 15 minutes at most 6,000 steps and 10 km) and nights whose stages add up to more than 24 hours or more than twice the night's length plus an hour. The ranges are the app's choice: the tests show which values are left out, not that every one of them is a firmware fault. The raw reply is still kept, so a re-parse can bring a reading back if a range is ever widened (`RingIngestor.plausible`, `ingest.PLAUSIBLE`). Tests: `ChaosLoopTests.test_finding2_…`, `tests/test_chaos_plausible.py`. |

| 3 | 2026-12-18 | Ask Raavu's answer check read only ASCII letters as words, so a word with none in it passed: a worded answer could carry "бессонница" (insomnia), "失眠", a word in Malayalam or Hindi, "ｉｎｓｏｍｎｉａ" in full-width letters, or a 💊, next to the facts' own numbers. A typed question in another language could well get its answer in that language, and the check's promise that the model cannot bring in a word about health or turn the facts round did not hold for it. Before the fix, 441 of the loop's 612 answers with such a word or picture passed (seed 20261218); the other poisons (health words, new numbers, wrong units, "not") were all stopped. | A word with a letter outside ASCII, and any picture or symbol (also punctuation drawn as an emoji, such as "‼️", "⁉️" or "#️⃣", found in Codex's review), now passes only when the facts hold it whole (a month in the phone's own language, such as "déc."), else the answer fails as a new word and the plain facts show (`AskCheck.otherWords`, `AskCheck.symbols`). Tests: `AskCheckChaosTests`. |
| 4 | 2026-12-18 | Ask Raavu used nights with more time asleep than in bed, so an answer could read "Time asleep: 9 h, out of 6 h in bed". The ring's stages can add up to more than the night's length, and the store keeps such a night when the stages are up to twice its length plus an hour (finding 2's range). | Ask Raavu leaves such a night out of every answer: the sleep figures, the Daily tag comparisons and the ideas for sleeping better (`AskRaavu.consistent`, applied before any answer is worked out; Codex's review found the first fix covered only the sleep figures). A night with time in bed but no time asleep is kept for the tag comparisons. The night stays saved and the other screens are unchanged. Tests: `AskRibbonChaosTests.test_finding4_…` (both). |

| 5 | 2026-12-21 | A ring database that needs recovery (a hot rollback journal) has its format read from a private, recovered copy, so a newer version's file is never recovered in place. When that copy could not be made (the temporary folder full or missing), the open went on to the read/write connection, which recovered the original (played the journal back and removed it) and only then refused it as newer: refused, but changed. The same held in `store.py`. | When the private copy can't be made or recovered, the file is not opened at all and nothing changes: on the phone a `SQLiteError` (SQLITE_CANTOPEN, "could not be opened", tried again at the next open, not "saved by a newer version"), in `store.py` `sqlite3.OperationalError`. A copy SQLite finds is not a database, or damaged, still goes on to the read/write open, which reports it as before (`RingDatabase.probeCopy`, `store._probe_copy`). Tests: `FormatChaosTests.test_C12_newerFileNeedingRecoveryWhenNoCopyCanBeMade`, `tests/test_chaos_format.py::test_finding5_…`. |
| 6 | 2026-12-21 | With the phone's date different from the ring's, readings were saved a day off. The ring dates its HRV, stress, sleep, SpO2 and temperature only as "days ago" from its own date, and the phone counted back from the phone's date. On the first sync after a flight (before that sync sets the ring's clock), last night was saved on the night before, and today's HRV, stress, SpO2 and temperature on the wrong day; they stayed there, as extra readings, after the next syncs. The same happened when the phone's clock moved during a sync across midnight. Seed 20261215: 13 broken rules in 40 rounds once the loop moved the phone's clock. | The sync reads the ring's own date from its activity reply for today (the first history reply of every sync; each slot carries the ring's date) and counts the "days ago" replies back from it. Only a date the phone's or one day either side counts, so a stray slot (2099) never moves the dates. Their times are the phone's clock at the start of the sync plus the time the sync has run, so a phone clock that moves during the sync does not move them (`RingDayOffset`, `SyncEngine.store`). When the ring has no steps today yet, there is no date to read and the phone's is used, as before. The Mac's spare sync (`ingest.day_for`) still counts from the Mac's date. Tests: `ChaosLoopTests.test_finding6_…` (both). |

**Known gap: a slot dated years back is saved.** A slot dated 2099 is left out (ingest already drops
anything more than a day in the future, and `test_futureDateSlot_…` checks it reaches raw storage
first). A slot dated 2001 is saved: ingest has no past-date limit yet. PR 136 adds one (30 days);
until it lands, `test_pastDateSlot_…_knownGap` checks the packet reaches raw storage and then skips,
and the loop does not send past dates. An earlier version of this page said neither date was saved:
the test then put both odd packets where the first one ended the reply, so the 2001 packet never
reached ingest (found in Codex's review).

After the fixes, runs of 40 rounds (seed 20261215), 400 rounds (seed 7) and 2,000 rounds (seed 99),
2,440 rounds in all, each with 2 to 6 troubled syncs, then 300 rounds (seed 11) and 2,000 rounds
(seed 2026) with round 2's nonsense added, found nothing else: no lost reading, no
damaged file, no hung sync, no clock set after an incomplete pull and no broken Today.

Round 3 (2026-12-18, after findings 3 and 4 were fixed): the sync loop with every kind of sync and C8,
40 rounds (seed 20261215) and 1,000 rounds (seed 2026); the answer check, 2,000 answers (seed 20261218)
and 20,000 (seed 99); Ask's facts and the ribbon, 1,000 and 10,000 sets of nights, 4,000 and 40,000
ribbons. Nothing else broke: the progress count never went back, Today was never shown early without
today's whole steps, and the ribbon held every rule. Also checked once outside the tests: 20,000 sets of
Ask facts in eight locales, each copied whole as the answer, all pass the check (so the fix never hides a
plain copy of the facts).

Round 4 (2026-12-21, on the 0.6.0 stack, after findings 5 and 6 were fixed): the database loop, 400 files
(seed 20261221) and 2,000 files each for seeds 20261221, 7 and 99 on the phone, and 2,000 files each for seeds
7, 99 and 2026 in `store.py`: no newer file opened or changed, no sound file refused, no reading lost, no
damaged file opened and written to, nothing left in the temporary folder. The one thing a refused file gains
is an empty -wal beside a WAL-mode file, which holds nothing (SQLite makes it on any open, read-only too).
The sync loop with phone clock moves: 40 rounds (seed 20261215), 400 rounds (seed 7) and 1,000 rounds
(seed 2026), all eight rules held.
