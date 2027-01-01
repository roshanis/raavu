# Promises

These are the rules Raavu must **always** keep, whatever the ring sends: missing nights, zeros,
negative or silly numbers, odd sleep records. The list combines the first 12 promises with the
proposals of Antigravity (PR 70) and Codex (PR 71) and adds promises for features neither covered;
the repository owner approved it on 2026-12-13.

Use [the scoring rules](SCORES.md) and the test map below together. Tests check examples,
boundaries and generated histories. Matching an ID to a test name shows where to look. It
cannot establish that a screen renders correctly, that spoken text matches it, or that a
provider completed an operation. Run the [device checks](#device-checks) separately.

If a change breaks a tested promise, the test fails and the change cannot merge as it is.
Changing a promise on purpose requires the repository owner's approval in a comment and an
update to this page and its tests in the same pull request (see AGENTS.md).

## The scores (Sleep, Activity, Readiness)

- **S1** Every score, and every part that makes up a score, is a whole number from 0 to 100, or
  left blank. Never negative, never over 100, never "not a number".
- **S2** The same data always gives the same scores and the same nudge.
- **S3** A missing reading is left out of its score. It never counts as a zero, so it never pulls
  the score down. (A night with no sleep record has no Sleep score; a day with no step count has
  no steps part.) A day with 0 steps is a real count, not a missing one, except yesterday's 0
  steps for activity balance, which means the ring was not worn.
- **S4** Readiness waits for enough nights, as the app says:
  - it says it is still learning until one body reading (resting heart rate, HRV or skin
    temperature) has been seen on at least 3 of the 14 days before;
  - activity balance only counts once there are 7 days of steps;
  - with no overnight reading at all, there is no Readiness number;
  - the personal normal range is used only once it has 21 nights in its 28-night window and 3 in
    the last 7, last night one of them.
- **S5** The scores match examples worked out by hand (Sleep 70, Activity 62, Readiness 78; see the
  tests). (That the phone and the Mac give the same numbers is now an internal check, below, not a
  promise: the owner's choice, 2026-12-14.)
- **S6** A resting heart rate, HRV or skin temperature of 0, below 0, or not a real number counts
  as missing everywhere: in the scores, in your usual, in the normal range and in the nudge.
- **S7** A reading from a later day never changes the score or the nudge of an earlier day.
- **S8** Sleep-stage codes the app does not know count as neither sleep nor awake, and the chart
  leaves a gap for them. A night with only unknown codes has no Sleep score.
- **S10** Compared only with you: two people with different usual levels (45 and 72 bpm, 25 and
  80 ms, 35.0 and 36.2 °C, an early sleeper and a night owl) get the same points for the same
  change from their own usual.
- **S11** "Why this score?" shows points that add up exactly to the score, out of 100.
- **S12** The app never tells you to push when it is also telling you to rest: while the
  early-warning nudge shows, or your body signals or Readiness say take it easy, the daily activity
  target never says "Push day" and Readiness never says "Good to go."
- **S13** "Compared with you" uses the median of your own scores on the 28 days before the day
  shown. For Readiness and Sleep, a day counts only if the same parts counted in both scores, because
  a missing part alone can move the score. Where HRV and resting heart rate counted, both days must
  also have scored them in the same way. Either day may use your own sleep hours, your own
  temperature swing or both where the other uses fixed ones. Then the day counts only if neither
  score moves by more than 2 points when just the settings both days share are used. Such a change
  alone is never called a gain or a loss. The day itself never counts, and it needs 7 such days
  first. A day with no step readings at all has no Activity score and is left out: the ring stores
  nothing for such a day, so the app cannot tell 0 steps from a day the ring was not worn.

(There is no S9. It said a 1-unit change never moved a score much, but a score can jump in rare cases;
the owner chose to drop it on 2026-12-13. The jumps are listed in SCORES.md, "Where a score can jump".)

## The early-warning nudge and its notice

- **N1** It never shows before 3 off nights in a row, and never counts more than 14.
- **N2** The line suggesting a chat with your doctor appears from 5 nights in a row, never before.
- **N3** A night and the 7 nights just before it never count in that night's "usual". (A run that
  goes on for more than 8 nights starts to have its oldest nights in the usual of its newest ones;
  the nudge's own tests describe this.)
- **N4** A night that is not off, has no reading or cannot be judged ends the run: the count is
  exactly the off nights in a row up to today.
- **N5** It judges nothing until there are 2 weeks of nights to make a "usual" from.
- **N6** Its words never name an illness, never say "abnormal" and never talk about treatment
  (wellness wording; see SCORES.md, "Early-warning nudge").
- **N7** One kind of reading alone, however far off, never shows the nudge: at least 2 must be off
  on the same night, whether the other readings are missing or sitting steady at your usual.
- **N8** Exactly on the limit counts: 3 bpm higher, 15 % lower HRV and 0.3 °C warmer are all off.
- **N9** Showing or hiding the nudge never changes a score.
- **N10** The early-warning notice is off until you turn it on, shows no numbers or signal names on
  the lock screen, comes only between your wake time and 21:00, and a failed or denied notice
  does not use up the next one.

## Ring safety

- **R1** Every write to the ring passes the allow-list. Power-off, reboot, factory reset and
  settings delete are always refused.
- **R2** History is read before the ring's clock is set, on the phone and the Mac.
- **R3** Sync connects only to your own pinned ring, and refuses rather than guesses.
  On the phone, the search needs this iPhone's own identifier for the ring, and the ring's address too
  when the app has saved it. A device that only carries the address is never connected to. If your own
  ring can't be confirmed, you choose it again by hand.

## Your data

- **D1** The ring's raw replies are saved before they are decoded, and a normal sync never deletes
  a reading.
- **D2** Imports only add, and importing the same file twice changes nothing.
- **D3** A damaged database or a failed backup never replaces the last good backup.
- **D4** When a file is moved or upgraded, the old copy stays until the new one reads back.
- **D5** Temporary copies and exports are removed after sharing, cancelling or a failure, or at
  the next launch.
- **D6** Export files hold no name, ring or device identifier; one row per day; a missing value is left
  empty, never zero. The plain data files hold at most 90 days and 256 KB. "All your days in one file"
  holds every day since your first, so it has no such limit.
- **D7** Restoring a backup only adds history: it never overwrites or deletes, and a locked backup
  without its key is refused with "nothing was changed".
- **D8** Delete all my data, once confirmed, ends with your history, everything else you saved in Raavu and
  its settings gone, or says what is left. Only one date without readings stays in the app, to keep later
  exports away from older entries in Health. Your backup files stay, and so does the key that opens them.
  Until then the app opens nothing and saves nothing new, also after it was stopped half-way,
  so it never deletes anything you added later. If removing from Apple Health does not finish, none of
  your data on the phone is deleted until you choose; sending to Health is off from then on. What is
  in Health then is not changed or removed by a later export, also what Raavu has no record of. If you
  delete the app itself and install it again, it leaves everything in Health up to the day of the new
  install as it is. (Both go by the phone's date, so they hold while that is right.)
- **D9** Once you have saved a recovery code, every backup that starts after that is locked so that this code opens
  it. When its key is gone from the phone, nothing is saved until the key is back or you make a new code, and
  Raavu says so.
- **D10** Raavu deletes a backup only if this phone made it, nobody has changed the file since, and everything in it
  is also in a newer backup that stays there and opens with the same key, apart from answers you have changed
  since. In iCloud Drive that newer one has to be uploaded first. The newest 7 stay, one a week for the 8 weeks
  before them, and every copy from before a restore. With "Back up once a day" off it deletes none. A second backup
  on the same day takes the place of the first only if it has everything in it, with the same answers.

## Privacy

- **P1** The app and the widget have no network code. Data leaves the phone only when you share it
  or turn on a setting, and turning it off stops later transfers.
- **P2** Privacy mode hides readings everywhere: text, charts, colours, animations, notifications,
  VoiceOver and the widget. (The readings are not drawn at all while it is on: a "Readings hidden"
  cover stands in their place.) If iOS refuses both to update the widget and to remove its
  entry, the widget may still show earlier scores, and Settings says so.
- **P3** Diagnostics and the repository's files carry no personal readings or identifiers.
- **P4** Every optional extra is off until you turn it on: sharing, reminders, check-in first,
  Ask Raavu's Apple Intelligence suggestions and the early-warning notice. (The look, Ambient or Plain, is a display choice,
  not an extra: Ambient is the default, the owner's choice on 2026-12-14. It changes no reading and
  sends nothing anywhere.)

## Display

- **V1** Look choices (Plain or Ambient, folded cards, check-in first) never change a score, a sync
  or a stored reading.
- **V2** Colour never carries meaning on its own: every tint has words beside it.
- **V3** Grey text stays readable (4.5:1 contrast), also over the Ambient backdrop.
- **V4** Check-in first never locks the numbers away: Skip always shows them, and so does a
  check-in file that cannot be read.
- **V5** Folded cards remove nothing, and every card still opens.

## Wording

- **W1** Wellness wording everywhere (nudge, notice, check-in, weekly review, overnight sentence,
  doctor report, export notes, Apple Health): no illness names, no "abnormal", no diagnosis or
  treatment.

## Where the checks are

| Promise | Mac (Python) | Phone (Swift) |
|---|---|---|
| S1 to S8, S10, N1 to N9 | `tests/test_promises.py` (random), `tests/test_promises_fixed.py` (each threshold, hand-worked examples) | `PromiseScoreTests` (hand-worked), `PromiseGoldenTests` (same numbers as the Mac), `BodyDriftGoldenTests` (N6) |
| S8 (the chart), S11 to S13 | `tests/test_promises_fixed.py` (S12: the nudge caps Readiness's line) | `PromiseDisplayTests` (RingDiaryCore), `PromiseScoreTests.test_S12_…` (the nudge caps Readiness's line) |
| N10 | — | `DriftNoticeTests` (waking hours, date changes, failed submissions and capped runs) |
| R1 to R3 | `tests/test_promises_safety.py` (random packets, a stand-in ring, the pin) | `PromiseGuardTests` (random packets), `PromiseSyncTests` (FakeRing, the pin) |
| D1 to D7 | `tests/test_promises_safety.py` (D1) | `PromiseIngestTests` (D1), `PromiseRestoreTests` (D2, D7), `SavedEntriesTests.test_D7_…` (tags, check-ins and experiments), `SleepTimesBackupTests.test_D7_…` (corrected sleep times), `PhoneBackupSaveTests.test_D3_…`, `PromiseDataTests` (D4 incl. the read-back, D5 incl. a restore's copies, D7 wording), `PromiseExportTests` (D6, incl. 0 and below left empty) |
| D8 | `tests/test_delete_all.py` (every storage place is covered, every start and save is stopped) | `DeleteAllFlowTests` (a stop at each step, late writes, unknown marks, failures), `HealthExporterTests.test_D8_…` (entries left in Health) |
| D9 | `tests/test_recovery_code.py` (the app locks with the saved code's key and never takes an unreadable keychain for an empty one) | `BackupRecoveryCodeTests.test_D9_…` (another phone's newer key, a key that is gone) |
| D10 | `tests/test_ios_project.py` (one place deletes a copy, after every check, with its bytes read again in the same step) | `PhoneBackupClearingTests.test_D10_…` (ten weeks of daily copies, files of other phones, changed ones, copies that hold more or have another key, nothing for the sake of a copy just saved), `SavedEntriesTests.test_D10_…` (answers changed since), `PhoneBackupsTests.test_D10_…` (after a restore, and only for a copy that has left the phone) |
| P1, P3, P4 | `tests/test_promises_safety.py`, `test_repo_privacy.py` (P3 text patterns and exact binary assets) and `test_release_safety.py` (P1 local packages only; P3 no logging outside `#if DEBUG`, nothing logged as public; Release builds carry no test flags) | `HealthExporterTests.test_P1_…` (production writer, mid-run changes, correction retries and explicit removal) |
| P2 | `tests/test_privacy_mode_switch.py` (Today, Trends and the report preview draw the cover, not the readings) | `PromiseDisplayTests.test_P2_…` (the cover has no number; the widget's entry holds no score; a refused write removes the old scores) |
| V1, V2, V4, V5 | Display wiring tests | `PromiseDisplayTests` (comparison words, skip during loading and day changes, all nine card keys) |
| V3 | `test_ambient_look.py` (four tints, two appearances, 101 opacity samples) | Check rendered text separately |
| W1 | Note and nudge wording tests | `HealthWordingTests`, `DoctorReportWordingTests`, `WeekReviewTests`, `PromiseScoreTests` (including fallback text) |

## Device checks

Use a clean test installation and synthetic data. Record the build, OS version and result for each check.

1. Compare the same day's scores, stored readings and last sync before and after changing Plain/Ambient,
   folding cards and enabling check-in first. No underlying value or sync should change.
2. Turn on grayscale and the largest accessibility text size. Read each legend, point, comparison and
   evening recap without colour. With VoiceOver, open and close all nine cards and reach the same details.
3. In both appearances, measure rendered secondary text over each mood, including disabled and increased
   contrast states. Confirm at least 4.5 to 1 wherever text conveys information.
4. Skip while check-ins load. Confirm the scores remain visible after loading. Advance the test day with
   the app open and check that a new prompt offers Skip. A failed check-in read must reveal the scores.
5. Cover Today and Trends with privacy mode. Inspect the app switcher, spoken actions, widget gallery,
   Lock Screen and existing widgets during refresh. Check transitions and stale timelines for readings.
6. Preview missing-data, report and notification fallbacks. Check the visible
   and spoken words against W1. The automated vocabulary checks can miss new wording.
   Open Ask Raavu with its Apple Intelligence suggestions on and then off: Today's morning note is the
   same plain note both times, and Ask's answers are Raavu's own.
7. Delete all my data, with Apple Health on and then off: stop the app from the switcher during the Health step
   and during the deletion, and open it again. Check the widget, Notification Centre and, after a new sync with
   Health sending on, that entries you left in Health are still there.

## Internal checks (not promises)

- **Phone and Mac agree.** Forty random months (some deliberately odd) and six short ones (where
  Readiness is still learning) are scored on the Mac and saved in
  `ios/RingKit/Tests/RingScoresTests/Golden/promises.json`; the phone's tests score the same months
  and must get the same numbers, parts, "still learning" flag and nudge (`PromiseGoldenTests`,
  `tests/test_promises_fixed.py`). The Mac's Python is the second, independent copy of the maths that
  catches a slip in either. Until 2026-12-14 this was part of promise S5.

The random months come from `tools/make_promise_golden.py`. After a deliberate change to
`reference/scores.py` or `reference/body_drift.py`, run it again so the saved months match, and check the phone's copy
gives the same numbers.
