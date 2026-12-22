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
| C12 | A ring database file whose committed format is newer than this version's is refused as newer, and every committed row of it stays as it was (SQLite's own upkeep may run on the way, as at any open); the reader beside the writer changes none of its bytes; a file of this version's format or older opens with every committed reading and is numbered; a file that can't be opened is never changed; an empty file is refused as a backup. (0.6.0) |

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
- **The phone's zone (round 4, 0.6.0):** the phone's zone changes after it set the ring's clock, so its
  wall clock is 13 hours, 8 hours and a second, 7 or 1 hours behind, or 1, 10, 16 (to its midnight
  exactly, and two seconds before) or 17 hours ahead of, the ring's, from the start of the sync (one draw
  in three) or from a random request on (tallied with "missed" after its name when the sync ends first).
  Several of these move the phone's date off the ring's (finding 6). In one sync in four the phone
  also has no zone kept for the ring, as after a reinstall. The made-up ring keeps only its own
  last seven days of heart-rate log.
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

**Round 4 (0.6.0) adds a loop on the database file** (C12). On the phone (`FormatChaosTests`), 400 files per
run, each with a format number from far below to far above this version's (the smallest and largest numbers
SQLite holds included) and one of ten shapes: closed cleanly; in WAL mode with everything copied back; the
number committed only in a -wal file, with the writer's -shm, without one, or with a -shm of random bytes; a
-wal whose last change, to the number on the other side of this version's, was cut off in the middle of its
commit frame (the test checks that the change's page 1 frame, with the other number, is whole in the copy,
that the -wal no longer ends on a frame boundary, and keeps the -shm from before the change); a crash
mid-commit in rollback mode, where the file's page 1 already holds the other number and the hot journal
holds the committed one (the test checks the journal header, its record count and that its first record is
page 1 with the committed number). So a check that read the wrong page would get the wrong answer whichever
side the file is on. Then random bytes; a file cut short; an empty file. Each is opened as the phone's own
database. A sound file in rollback mode, WAL mode with everything copied back (the file alone), or with its
-wal and -shm, is first also opened as the reader beside the writer, a newer one included (the file alone in WAL mode may be refused as unopenable, since the read-only reader can't make the -wal and -shm a writer keeps; Apple's SQLite does so, never opening a newer file). About half of the
one-file shapes are also imported as a backup into a phone with readings of its own; an empty file must be
refused as a backup. Every open starts from its own copy of the files as they were made. The files hold
heart-rate and stress readings and a raw reply. After the reader, a backup import, a file that could not be
opened and a damaged file that opened, the bytes are compared once that connection is closed; after a
refused newer file, its content is compared instead (format, every sample, every raw reply row whole as typed values, integrity),
since SQLite's own upkeep may change its bytes. A sound file that opens must answer every query. `tests/test_chaos_format.py` opens the same ten
shapes with `store.connect` only, 200 files per run.

## Running it

CI runs 40 rounds (about 6 seconds). For a longer run:

```sh
CHAOS_ROUNDS=2000 CHAOS_SEED=99 swift test --package-path ios/RingKit \
  --filter RingSyncTests.ChaosLoopTests
```

A failure message names the round, the sync and the trouble picked, so the same seed replays it.
The loops without a ring take the same two settings (`CHAOS_ROUNDS=40` gives 2,000 answers, 1,000 sets of
nights, 4,000 ribbons, 400 database files on the phone and 200 in `store.py`):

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
| 5 | 2026-12-21 | A ring database that needs recovery (a hot rollback journal) had its format read from a private, recovered copy, so a newer version's file would never be recovered in place. When that copy could not be made (the temporary folder full or missing), the open went on and recovered the original before refusing it as newer: refused, but changed. The same held in `store.py`. | Overtaken by PR 185's later design: there is no private copy any more. The format is read under the write lock, before anything is changed; SQLite's own upkeep (rolling back a write the newer version left half done, folding a -wal in) may run on the way, as at any open, and keeps every committed row. C12 now checks exactly that: a refused newer file keeps its format and every committed reading, with integrity ok. |
| 6 | 2026-12-21 | With the phone's date different from the ring's, readings are saved a day off. The ring dates its HRV, stress, sleep, SpO2 and temperature only as "days ago" from its own date, and the phone counts back from the phone's date. On the first sync after a flight that moves the date (before that sync sets the ring's clock), last night is saved a day off (before or after, with the move's direction) and today's HRV, stress, SpO2 and temperature on the wrong day, and they stay there. The same happens when the phone's clock moves across midnight during a sync. More effects of the same gap: heart rate was asked for by the phone's days, so one of the ring's days went unread in that sync (22 readings in the test); with the clock moved 17 hours ahead at request 12, the later HRV requests were dated a day on, so two days landed on one date: today's 48 HRV readings were replaced by the day before's reply, dated a day on (the store keeps the replaced ones in past_samples); with it moved 13 hours back at request 10, six of the seven HRV days were dated a day back; and stress (asked for once, before the move) was checked against the moved receipt time, so its readings from 19:30 to 23:30 counted as over a day in the future and were not saved (9 readings). | Fixed for zone changes (issue 191, PR 192): the sync dates by the ring's own wall clock: the phone's, moved by the difference between the UTC offset the phone had when it last wrote this ring's clock and its offset now, both read with the same instant of the phone's clock. With no offset known for sure (first run, reinstall, another ring chosen, a first pin after 0.5.2's Forget, or a clock set the ring never answered), the ring's own date dates the readings: an activity reply's slots carry their date, so a reply for n days ago whose saved slots are all on one date gives the ring's today. Slots ingest leaves out say nothing, nor does a date no zone from UTC-12 to UTC+14 has at that moment. A date match with the phone shows nothing about the next moment (the ring's midnight can come at another time), so each HRV, stress and V2 reply is dated on its own (`RingDateProof`): it lies between two activity replies that showed the same date, or no zone's midnight can lie between it and one (zones are whole quarter hours apart; two minutes are allowed for the ring's clock having drifted). Until then it is held raw ("held:" label), and stored again under its dated label once an activity reply dates it; the last activity request goes out after all of these, so the first and the last one stand around them. Once two replies showed different dates, nothing more is dated in that run. An activity reply's own bytes are stored raw before its date is looked at, then once more under the label for that date. The heart-rate days are asked for once each, counted back from the shown date, and no two requests of one kind follow each other (`SyncPlan.historyCommandsByRingDate`), because the loop found that a reply the ring sent twice, or sent late, was then saved as the next day's. If only the last activity reply shows a date and the days before were counted from another, the sync ends partial. Slots of two possible dates in one reply are a conflict: nothing more is dated in that run and the clock is left alone. When the shown date needs another difference than the assumed one, the label ending is the smallest shift that gives that date; the ring's real zone can be further off. A full pull is whole, and the clock set, only when no quarter hour (two minutes either side) has passed since the pull began, so one activity reply that showed the date dated everything; otherwise the sync ends partial (`ringDateUnknown`), whether or not it was to set the clock, and the next full pull reads the days again. The app keeps each clock set the moment it is written and again when the ring's answer settles it (`RingClockMemory`, which also takes an older app's day and offset into an empty clock-set log at the first write): one the ring took (acknowledged, or the usual no reply, settled after the last request) is logged with its day and offset; one written but unanswered (cancel, disconnect, timeout, or the app stopped) keeps its offset as not known for sure, clears the day, so the next full sync sets the clock again, and goes in the log with a mark, so Apple Health leaves out the slots and nights either offset fits until the next set the ring took (and on through that set's own time when it has the same offset, so a night across it is weighed whole); one the ring rejected, also with an error reply that comes during the closing battery read (the set's step then becomes that error reply and the sync ends partial, so the next sync is a full pull), puts back the previous offset. A second run of the same engine dates by the offset the first left. A known offset is not enough within two minutes of the midnight it gives, because the ring's clock may be that far off: a sync that starts there goes by the ring's date as above, a reply that comes there is held raw, and the clock is not set until the midnight is clear. With a known offset, HRV, stress and V2 replies still wait, held raw, until an activity reply shows the date it gives (or, when none shows any, until the last one is in). When one shows another date, the offset is wrong: it is forgotten at once (`onZoneLost`), also for the next sync if this one is cut off, what waited is dated by the ring's date, no more heart-rate days are asked for, no clock is set, and the next full pull reads everything again. While no offset is known, or only one the ring never took, Apple Health gets nothing; at the clock set the log gets a mark ("<" and the last date the ring can have shown before it), and every day up to it stays out for good, because its real time is not known. The heart-rate days asked for are the ring's last seven, read once connected. If the ring's midnight passes during the pull, the sync ends partial (`ringDateChanged`), the clock is not set, and only a whole full pull can set it (a today-only sync never does), so the next full pull reads the days again on the ring's old clock first. The link asks for the ring's date once more right before the clock set's bytes go out, after any wait for the ring to be ready, and writes nothing if its midnight passed (with no zone known for sure, if one could have passed). A reply's label is dated from just before its request went out; its receipt time (raw_packets.synced_at, still the phone's) is when its first packet reached the Bluetooth link (`RingArrival`), not when the sync got to it. An HRV, stress or V2 reply for which the ring's date differs between the moment before its request went out and the arrival of its last packet is held raw, never decoded, live or on a replay. Its label ends in the ring clock's difference ("@ring+<minutes>" or "@ring-<minutes>", whole quarter hours, at most 26 hours, only when not zero; any other ending is a bad label: the raw reply is kept and a replay reports it; Swift and Python split it by bytes and route on the label before it), so big-data "days ago" count back from the ring's date and the not-in-the-future check allows 24 hours after the receipt time read on the ring's clock; a replay gives the same result. Lost, with no zone known: when no activity reply shows a date (no steps in seven days, or a ring whose clock no phone set), what was held stays raw only once the clock is set, today's stress and the oldest day for good, because the ring does not give them again; the heart-rate days asked for are then the phone's, so with the dates 25 hours apart the ring's two oldest or two newest days can go unread. Of a sync that crossed the ring's midnight, that day's stress and the oldest day can stay raw only the same way. Not covered: a phone clock set by hand when no steps show the ring's date, or a ring's clock more than two minutes off; the Mac's frozen `ingest.day_for`. Tests: `test_finding6_aPhoneZoneOffTheRingsSavesEveryReadingOnItsOwnDate` (12 cases across six distinct zone pairs, either way, both of the phone's midnights, a whole day, mid-sync; every reading and night exactly, the heart-rate days asked for, each stored reply's label and receipt time against its own request and the move, a replay with no error), `test_finding6_noZoneRememberedButAChangeMidSyncIsFollowed`, `test_clockWrite_eachOutcomeAndTheNextSyncDatesRight` (seven ways, the app's kept log, day and offset after both callbacks, then the next sync), `test_receiptIsWhenTheReplyArrived_andAPullAcrossMidnightSetsNoClock`, `test_aFirstPacketInTheSettleWaitIsDatedFromItsArrival`, `test_aV2ReplyAcrossTheRingsMidnightIsHeldRaw`, `test_aReplyAroundTheRingsMidnightIsDatedByItsArrivalOrHeldRaw`, `test_theReceiptTimeIsTheLinksAlsoAfterAWaitInItsQueue`, `test_theClockSetIsNotWrittenOnceTheRingsMidnightPassed`, `test_aSyncAcrossTheRingsMidnightThenTheNextDaysPull`, `test_finding6_aFirstSyncWithNoZoneDatesByTheRingsOwnDate` (the phone's date the ring's, a day ahead or behind, 25 hours apart, on a quarter hour or not: the whole database after the first and the next sync, the ring's seven heart-rate days), `test_finding6_aFirstSyncWhoseFirstActivityShowsNoDate` (refused, stalled, no steps yet, or none at all), `test_finding6_theRingsMidnightWhileBothDatesAgree` (the ring's midnight after each request in turn, then the next sync; the whole database), `test_finding6_noClockSetAfterAWaitPastAQuarterHour`, `test_finding6_anActivityReplyThatIsNotStoredShowsNoDate`, `test_finding6_aNewRingsEmptyRepliesHideNothing`, `test_finding6_noClockSetOverReadingsStillHeld`, `test_finding6_anUnusableKeptOffsetIsNotKnown`, `test_ringDates_fromAnActivityReply`, `test_ringDateProof`, `test_finding6_aDifferentRingDateHoldsForTheRestOfTheRun`, `test_aDriftingRingNearItsMidnightInAKnownZone`, `test_activityThatContradictsAKnownZone`, `test_aLastActivityReplyCutShortSetsNoClock`, `test_aMidnightBeforeTheFirstDateSetsNoClock`, `test_todaysSlotsOfARing25HoursAhead`, `test_noZoneKept_requestsAndProgress`, `test_noZoneKept_aReplySentTwiceIsNotTheNextDays`, `test_noZoneKept_aLateCopyIsNotTheNextDays`, `test_theOrderByTheRingsDate`, `test_aKnownZoneDatesARingWithoutSteps`, `test_aWrongZoneIsForgottenEvenWhenTheSyncIsCutOff`, `test_anActivityReplyIsStoredRawBeforeItsDateIsRead`, `test_twoDatesInOneActivityReplySetNoClock`, `test_aMidnightThatMayHavePassedIsNotAWholePull`, `test_todayIsShownEarlyOnlyOnceItIsWhole`, `testASetTheRingMayHaveTakenLeavesTheTimeUntilTheNextOneOut`, `testANightAcrossTheRetryOfASetTheRingMayHaveTaken`, `test_aTodayOnlySyncSetsNoClock`, `test_noZoneKept_aRejectedOrMissingSetLeavesTheNextSyncRight`, `test_aSecondRunOfTheSameEngineUsesTheZoneTheFirstLeft`, `RingClockMemoryTests`; the made-up ring's heart rate, HRV and SpO2 differ day to day and every check also compares each day with the ring's own values and the full set of dates it holds (`checkOwnDays`), apart from the reference; one sync in four of the loop has no zone kept; `LabelEndingGoldenTests` and `tests/test_future_readings.py` read the same label and 24-hour-edge cases from `ios/RingKit/Tests/Golden/ring-label-endings.json`. |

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

Round 4 (2026-12-21, on the 0.6.0 stack): the database loop on the phone, 400 files (seed 20261221) on
Linux (swift:6.1) and in CI on macOS, and 2,000 files each for seeds 20261221, 7 and 99 on Linux, and in `store.py` 200 files (seed 20261221) and 1,000 files each
for seeds 7 and 99: no newer file opened or a committed row of it changed, no sound file refused by the phone's own (writable) open, no reading
lost or imported wrong, no damaged file changed. One thing a read file can gain beside it is an empty -wal,
or a -shm, next to a WAL-mode file (SQLite can make them on an open, read-only too); an empty -wal holds
nothing, and the check counts an empty -wal or -journal as none. The sync loop with
phone clock moves that keep the date: 40 rounds (seed 20261215) and 400 rounds (seeds 20261215 and 7), all
eight rules held.
