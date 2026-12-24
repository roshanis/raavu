# Scores, version 2.1

This page describes what `reference/scores.py` computes today (and the phone's port of it, `ios/RingKit/Sources/RingScores`, which must give the same numbers). The rules every score and the early-warning nudge must always keep, and the random-input tests that check them, are in [PROMISES.md](PROMISES.md). Version 2.1 changes the HRV comparison while learning. Recomputing those days can change past Readiness scores. Version 2 changed only the HRV and resting heart rate contributors of Readiness; everything else is as in version 1. The method may change again. The scores are simple heuristics chosen for this project. Nobody has checked whether they mean anything beyond the arithmetic below.

All three scores run from 0 to 100. Each is a weighted mean of a few contributors, each also 0 to 100. If a contributor's inputs are missing, it is left out and the remaining weights are scaled up to fill the gap. If every contributor is missing, the score is empty (shown as no score, not as 0). Scores and contributors are rounded to whole numbers.

"Ramp from A to B" below means: 0 at A, 100 at B, a straight line in between, and clamped to 0 or 100 outside that range. A can be larger than B, in which case lower values score higher.

## Inputs for one day

These come from `store.day_metrics`. For the scores, your usual, the normal range and the early-warning nudge, a resting heart rate, HRV or skin temperature of 0, below 0 or not a real number counts as missing (promise S6), and a night's HRV, skin temperature and SpO2 are the average of its real samples above 0 only. A recorded 0-step day still counts.

- **Night:** the longest sleep session that ended on that day. If there is none, 00:00 to 07:00 of that day is used for the night values.
- **Resting heart rate:** the median of the lowest 3 valid heart-rate readings in the night (protects against a single loose-fit low reading; with 2 readings their mean, with 1 that reading).
- **Night HRV:** the mean of the HRV readings in the night.
- **Night temperature:** the mean skin temperature in the night.
- **Steps:** the sum of all 15-minute step slots of the day. An explicit zero counts in Activity history and the morning note. Missing slots for the entire day give no count. A zero median cannot support a ratio. The separate activity balance rule still excludes yesterday’s zero.
- **Active hours:** the number of clock hours with at least 250 steps.

## Sleep score

Needs a sleep session with at least one recognised sleep stage ("asleep" > 0). "Asleep" is light + deep + REM minutes. Stage codes the decoder does not know are not counted as sleep; a record with no recognised sleep minutes produces no score. On the iPhone the Last night card then says "The ring recorded a session, but the sleep stages could not be read" in place of the stage chart, and when only part of a night had unknown codes it adds how long that part was and that it is not counted as sleep, and the stage chart leaves that part as a gap (`SleepStagesState` in RingDiaryCore). The record is kept unchanged, so a later decoder can read it. "In bed" is the larger of (end minus start) and (asleep + awake minutes).

| Contributor | Weight | How it is scored |
|---|---|---|
| Total sleep | 35 | 100 for 7 to 9 hours asleep. Below 7 hours: ramp from 4 hours (0) to 7 hours (100). Above 9 hours: ramp from 12 hours (0) to 9 hours (100). |
| Efficiency | 15 | Divide confirmed sleep by the full session duration, at least the sum of known sleep and awake minutes. Ramp from 0.70 to 0.90. Unreadable time within that window can lower efficiency without counting as awake. A session with unreadable stages and no confirmed sleep has no score. |
| Deep sleep | 15 | Deep minutes as a share of asleep: ramp from 5% to 16%. |
| REM sleep | 15 | REM minutes as a share of asleep: ramp from 8% to 20%. |
| Restfulness | 10 | Awake minutes: ramp from 90 minutes (0) to 15 minutes (100). |
| Timing | 10 | The midpoint between start and end. Once there are at least 14 usable nights (3 to 16 hours) in the 28 days before with a steady schedule (sample SD under 3 hours after unwrapping across the longest empty gap on the 24-hour clock), 100 within 45 minutes of your own 28-night circular median midpoint, then 30 points off per hour past 45 minutes, down to 0. While learning (or when sleep times are scattered), falls back to 100 between 00:00 and 04:00, minus 30 points per hour outside. |

The sleep stages come from the ring's firmware. This project does not compute them. See [ACCURACY.md](ACCURACY.md).

## Activity score

| Contributor | Weight | How it is scored |
|---|---|---|
| Steps | 60 | Ramp from 0 to 10,000 steps. |
| Movement | 40 | Active hours: ramp from 0 to 10. |

## Readiness score

Readiness has five contributors. Temperature and activity balance compare with a **14-day baseline**: the mean of each value over the 14 days before, once it was recorded on at least 3 of them (steps: at least 7, so one or two quiet first days don't make a normal walk look like a big jump). HRV and resting heart rate compare with a **normal range** once there is enough data, and with the 14-day baseline until then.

The dashboard's vitals tiles and the shaded bands on the trend charts use the 14-day baseline (mean plus or minus one standard deviation), as before. `build_dashboard.py` computes them.

### Normal range (HRV and resting heart rate)

- **Nightly value.** HRV: the natural log of the night's mean HRV. Resting heart rate: the median of the lowest 3 valid heart-rate readings in the night. A night without a value, or with 0, counts as missing. Missing nights are left out, never filled in.
- **7-night average.** The mean of the valid nightly values from the day itself and the 6 days before. Needs last night's value and at least 3 valid nights in those 7.
- **Normal range.** From the 28 days before those 7 (days 7 to 34 before the day): the mean of the valid nightly values, plus or minus half their sample standard deviation. Needs at least 21 valid nights. The half-width is never less than 0.03 on the log scale for HRV (about 3 %) or 1 bpm for resting heart rate.
- **Status.** Below, within or above the range. A value on an edge is within. "Learning" while the data above is not there yet.

| Contributor | Weight | How it is scored |
|---|---|---|
| Resting heart rate | 25 | With a normal range: 100 when the 7-night average is within the range or up to 2 half-widths below it. Above it: 100 minus 20 for each half-width above the top edge, down to 0. More than 2 half-widths below the bottom edge (unusually low for you): 100 minus 10 for each additional half-width below, down to 0, with a ring-fit note. While learning: the version 1 rule, 85 when last night equals the 14-day baseline, 5 points per bpm, clamped to 0 to 100. |
| HRV | 25 | With a normal range: 100 when the 7-night average is within or above it. Below it: 100 minus 20 for each half-width below the bottom edge, down to 0. While learning, start at 85 and add 1.2 points for each percentage point above the 14-day mean or subtract 1.2 for each point below it. Clamp to 0–100. A fall from 25 to 20 ms or from 80 to 64 ms earns 61 points. |
| Temperature | 15 | The size of the difference from your 14-day mean, in either direction: full marks within your personal half-width (the sample standard deviation of up to 28 prior nights once at least 14 exist, excluding outlier nights more than 2 SD from the median, kept between 0.15 °C and 0.50 °C; 0.20 °C while learning), ramping linearly down to 0 at 0.80 °C past that edge. |
| Sleep | 25 | That day's sleep score. (unchanged) |
| Activity balance | 10 | The previous day's steps divided by the steps baseline. 100 for a ratio from 0.6 to 1.5. Outside that band, 100 minus 60 times the distance past the nearer edge (0.6 below, 1.5 above), down to 0, so the score changes smoothly at both edges. Left out when there is no steps baseline (fewer than 7 of the 14 days have steps), or when the previous day had no step data or 0 steps (0 is taken to mean the ring was not worn). |

Under the HRV and resting heart rate contributors, the Mac's dashboard and the phone show one status line (`scores.range_text`), for example "Below your usual range · 7-night average 35.8 ms (usual 42.3–47.3)", or while learning "Learning your usual range: 19 of 28 nights. Until then this compares last night with your 14-day average." (the count is every night recorded in the 35 days, so it moves every morning from the first night; with a night every day the range is ready at 28) What people read says "usual range", not "normal range", so a range made only from the person's own nights never reads as a medical reference range (the wellness wording check of 2026-11-23); this document keeps "normal range" as the method's name. The numbers are rounded to one decimal for display; the status is decided on the unrounded values. When a 7-night average just outside an edge would show the same number as that edge, the edge is rounded towards the inside of the range instead (the low edge up, the high edge down), and if the edge already is that number, the average is rounded away from the range; so a "Below" or "Above" line never shows the average on its edge or inside the range, and each number moves by less than 0.1.

Worked examples (also unit tests): a 28-night baseline alternating 52 and 56 bpm has mean 54.0, sample SD 2.04 and a range of 52.98 to 55.02; a 7-night average of 57.0 is above it by 1.95 half-widths, so resting heart rate scores 61. A baseline alternating 40 and 50 ms gives an HRV range of 42.25 to 47.34 ms; 7 nights with a geometric mean of 35.84 ms are 2.90 half-widths below it, so HRV scores 42.

### Where the method comes from

There is no standard readiness score. The normal-range method is close to the one used in HRV-guided training studies: a 7-day rolling average of log HRV (Plews et al. 2012) compared with the mean ± 0.5 SD of a 28-value reference (Vesterinen et al. 2016; Javaloyes et al. 2019; Nuuttila et al. 2022, which used nightly wrist readings), with at least 3 valid days a week (Plews et al. 2014). HRV4Training uses a similar approach (a 7-day average against a normal range built from the past 60 days, for both HRV and resting heart rate); its exact band is not published, so this is not a copy of it. The minimum half-widths follow the smallest worthwhile changes in Buchheit (2014).

Choices made for this project, not taken from a study:

- the 28-night baseline is taken from the 28 nights before the 7-night window, leaving the current week out (Nuuttila et al. 2022 describe a 4-week rolling average; the sources do not say whether the current week is part of it);
- last night's value is required, and 21 of the 28 nights are needed before a range is used;
- the standard deviation is the sample SD of the daily values;
- HRV is the log of the firmware's nightly mean, not the ln RMSSD of one morning measurement as in the studies;
- full points inside the range, and 20 points per half-width outside it (decision D5 below);
- no penalty for high HRV, and full points for resting heart rate up to 2 half-widths below the normal range; beyond 2 half-widths below, a gentle 10-point-per-half-width taper and a ring-fit note highlight unusually low drops or possible loose-fit readings (5-tier resting heart rate wording: Slightly below, Lower than, Within, Slightly above, Higher than).

**D5: points and advice when a range is flagged.** With 20 points per half-width, a 7-night average just outside the range costs few points, so a day can score 85 or more while HRV is below its range or resting heart rate above it. In the studies such a week is the signal to go easy. So the advice is decided by the flag as well as the score: on a flagged day the insight never says "Good to go."; at 85 or more it says "Go steady today: normal day, don't overreach." (no band word, so it never contradicts the band label beside the score), from 70 to 84 "Fair: normal day, don't overreach." and below 70 "Take it a bit easier today.", followed by what is outside the range. The points per half-width are unchanged.

**D9: the morning note's body rule caps the advice too.** The morning note says "take today a bit easier" when last night's resting heart rate is at least 5 bpm and the skin temperature at least 0.5 °C above their medians over the last 14 valid nights (both, `note_facts` "body_signals"). On that day Readiness's first sentence follows D5: never "Good to go."; at 85 or more "Go steady today: normal day, don't overreach." The rest of the line is unchanged (the weakest contributor, or what is outside the range). The Mac (`build_dashboard`) and the phone (`DashboardDay.compute`, `RingHistory.report`) work out the note's facts for each day to decide this, so the two never disagree on the same page. A value exactly on a limit counts (a tolerance of 0.000000001, as in the nudge), since a night's temperature is an average and its difference from the usual can come out a hair short in binary; temperature samples of 0, below 0 or not a real number are left out of the night, as in the scores.

**D10: the early-warning nudge caps the advice too (promise S12, 2026-12-14).** On a day the early-warning nudge shows ("Consider extra rest today"), Readiness's first sentence follows D5 as well, never "Good to go.", and the daily activity target is at most a Steady day. Before, a person whose normal range was still learning could see the nudge, "Good to go." and "Push day" on the same morning. The Mac (`build_dashboard._ease_off`) and the phone (`DashboardDay.compute`, `RingHistory.report`, which now read the 49 days the nudge needs) decide this the same way.

The ring's HRV number is a nightly mean of the firmware's own HRV values, which are not documented and have not been validated; the studies used RMSSD.

### "Calibrating"

The progress count uses the largest number of valid nights for any one of the three body signals. It never pools nights across signals. The phone refuses summaries containing scores outside 0 to 100. Readiness is marked as calibrating while none of resting heart rate, night HRV and night temperature has a baseline yet, that is, before any of them was recorded on 3 of the previous 14 days. A calibrating Readiness score is still computed from the contributors that are available, usually sleep; when yesterday's activity balance is the only available contributor (no sleep or overnight body signals), Readiness is withheld (no score). The dashboard text says how many of the 3 nights exist so far.

### How much data a Readiness score rests on

On the phone, the Readiness card shows one line under the score when less than 85 % of Readiness's weight had a reading (`ios/RingKit/Sources/RingScores/ScoreConfidence.swift`): from 50 % "Moderate data · Missing HRV and temperature.", under 50 % "Limited data · Only part of the data was recorded (missing ...)". The weights are the table's above. A day without temperature (85 %) or without activity balance (90 %) gets no line, and there is none while Readiness is calibrating, where the calibrating pill says so. It changes no score.

## Corrected sleep times

The ring can start a night while you are still sitting on the couch, or end it after you got up. **Correct the sleep times** on the Last night card (iPhone only) lets you pick a later start or an earlier end, at a time where one of the ring's stages begins or ends (`SleepCorrection`). It can only cut, and at least 1 hour must be left.

- Everything that reads the night then uses the corrected one: the Sleep and Readiness scores, overnight averages, sleep debt and regularity, Trends, Last week, Ask, the doctor report and Apple Health (with the next export). Scores of the days after can change too, because the night is part of their history.
- The ring's rows are not touched. The card says which times the ring recorded, and "Use the ring's times" goes back to them.
- A side you didn't correct follows the ring, so a lie-in that a later sync adds still counts. A correction that no longer fits the stored night is left out.
- A score that changes because of a correction doesn't show as "changed by a newer sync".
- The corrections are in `sleep-times.json` on the phone, not in Your backups' copies.

## Sleep debt and regularity

The iPhone app shows these under "Last night" (`ios/RingKit/Sources/RingScores/SleepBalance.swift`). They are not part of any score.

- **A night's length** is the sleep record from start to end, awake minutes inside it included (the morning note's "in bed" time). Firmware sleep stages are not used. Records shorter than 3 hours or longer than 16 hours are left out.
- **Sleep need** is the middle value (median; the lower of the two middle ones for an even count) of the lengths of the nights in the 4 weeks (28 days) before the last 7 days, kept between 7 and 9 hours. With fewer than 7 such nights it is 8 hours, however many older nights there are.
- **Your own sleep need** (Ring tab > Settings > Mornings > "Your sleep need"): Automatic, or 7 h to 9 h 30 m in 15-minute steps (`SleepBalance.ownNeedChoices`; any other stored value counts as Automatic). A need you set replaces the automatic one everywhere it is used: Sleep debt, Tonight's bedtime and the bedtime the four moments count from. The line under Sleep debt then reads "Measured against your own sleep need of 8 h 30 m a night (Ring tab > Settings > Your sleep need)." Why: your usual night is not always what your body needs; in sleep lab studies, people given room to sleep slept about an hour more than their habit.
- **The short-usual hint**: while the need is Automatic and the usual night (the middle length of the nights in the 4 weeks before the last 7 days, not kept between 7 and 9 hours; from 7 such nights) is under 7 hours, a line says so: "Your usual night lately is 6 h 30 m. That may be less than your body needs: …" and points to the setting. Never with a need you set (`SleepBalance.showsShortUsualHint`).
- **The 14-night picture**: the lengths of the last 14 nights (the day's own night last), with the same rules for a usable night as above, one bar each against a dashed line at the need. One colour for every bar, no red and no total. A night with no record has no bar and is never drawn as 0. It shows once 4 of the 14 nights have a record.
- **Sleep debt** adds up, over the last 7 nights that have a record (the day's own night included), how far each fell short of the need. Long nights do not pay it back. Under 2 hours is low, 2 to 5 hours moderate, over 5 hours high. It needs at least 4 of the 7 nights. Its line never says a few early nights pay it back: the Moderate line says earlier nights keep it from growing. With fewer than 7 recorded nights, the lines and VoiceOver say "the 4 recorded nights of the last 7" (and "4 of the last 7 nights were recorded. Time in bed reached your sleep need on all 4."), never "the last 4 nights", so gaps are not read as a run of nights; the words say time in bed, not time asleep.
- **Regularity** is 0 to 100. It takes the standard deviation of the bedtimes and of the wake times over the same nights (bedtimes counted from noon, wake times from 18:00, so midnight does not split them) and averages the two. 100 at 15 minutes or less, 0 at 90 minutes or more, in a straight line between. 85 or more is "Steady", 70 to 84 "Fairly steady", below 70 "Irregular". It also needs at least 4 nights.
- **The line under Sleep debt** names the need and the nights it comes from: "a need of 7 h 45 m a night (the middle length of your nights in the 4 weeks before the last 7 days, kept between 7 h and 9 h)", or "8 h a night until there are 7 nights in the 4 weeks before the last 7 days". It does not call the need your usual night: the morning note's "your usual" comes from other nights (the latest 14 in the 4 weeks before the day, the mean of the two middle ones for an even count) and is not kept between 7 and 9 hours, so the two can differ on the same page.
- **Tonight's bedtime** (`ios/RingDiaryCore/Sources/RingDiaryCore/TonightBedtime.swift`) is the wake-up time chosen in Settings minus the sleep need above, across midnight when it has to be, rounded down to 5 minutes so the night it leaves on the clock is never shorter than the need: 07:30 less 7h 37m is 23:53, shown as 23:50. The line under it names the need and the wake-up time ("The 7 h 37 m sleep need, counted back from the 07:30 wake-up time in Ring tab > Settings."). It shows on today's page only, once Sleep debt has its 4 nights, and not on a day with the morning note's body-signals sentence, when the note leaves out its own bedtime suggestion too.
  - It never points another way from the page's other bedtime lines. On a day the morning note suggests going to bed around your usual time, that is the page's bedtime line and this one is left out. When the note ("An earlier night tonight may help."), the Sleep card (held back by a short night or low REM on a night of 9 hours or less, or by a "late or irregular bedtime" on any night, with or without "Aim for an earlier bedtime tonight.") or a moderate or high Sleep debt (2 hours or more) says early nights help, it shows only when it is earlier than last night's bedtime, the start of last night's sleep record (with no record there is nothing to compare, and it shows).
  - Sleep debt does not change the time: long nights do not pay debt back, so nothing is added for it.
  - It uses the wake-up time setting, not when you will actually wake. Like every time in the app it is clock time: on the night the clocks go forward an hour, the night it leaves is an hour shorter, in the ring's record and in Sleep debt too (an hour longer when they go back).
  - It is arithmetic on two numbers the app already has, not advice.

## Four moments on Today

Today's page puts first what fits the time of day (`TodayMoment` in RingDiaryCore). It changes only the order, which card starts open, the title and the colour behind the top of the page; no score, sync or stored reading changes, and a past day keeps one fixed order.

- **Bedtime** for the moments is the wake-up time in Settings minus the sleep need from Sleep debt above (8 h until the need is known), the same count as "Tonight's bedtime", rounded down to 5 minutes.
- **Morning**: from the wake-up time to 11:00 (at least an hour, since the wake-up time is never later than 10:00). Title "Good morning". The scores, the check-in, the reminders, the early-warning card, then Last night, opened.
- **Day**: from 11:00 to 18:00. Title "This afternoon". "Steps so far" with "Usually 4,600 by 14:00" (left out while that usual is 0; the mean of the same hours of the 14 days before, weekdays with weekdays where there are 3; see "Weekdays vs weekends, data coverage and step pace"), the day ribbon (below), and "At your usual pace, about 9,100 by tonight." Before today's first read of the steps there is no number, only "Today's steps appear after the next sync."; a read 2 hours old says "pull down to update". Then the early-warning card, the morning's scores as one line ("This morning · Readiness 84 · Sleep 91") that opens on a tap and folds again, then Through the day.
  - **The day ribbon** (after Minard's 1869 map of the march on Moscow, where the band's width is the army): one band from 06:00 to 22:00 whose thickness is the steps in each hour. Today runs above a middle line, up to the end of the last whole hour read ("now"); your usual day runs below it all the way to 22:00, from the same days as the "Usually" line (the mean of each hour). Both halves share one scale. At most two labels: today's busiest hour so far, only when it is on the ribbon and beat your usual for that hour ("1,400 at 12:00"), and your usual day's busiest hour of the whole day, only when it is on the ribbon and still to come ("Usually busiest at 17:00"). An hour is never called busiest when another one was bigger, even one before 06:00 or already past; then there is simply no label. The usual for today's busiest hour is spoken only when it is above 0. Each half has an edge line in a darker ink and a word in the key ("Today, above", "Your usual, below"), so colour is never the only cue. VoiceOver reads one sentence: "5,072 steps by 14:00. Busiest hour today 12:00 to 13:00, 1,400 steps, more than your usual 900. You usually move most from 17:00 to 18:00." It compares you only with your own days. Rules: `TodayMoment.ribbon`, `usualHourly`, `ribbonPoints`, `ribbonSummary`; tests in `TodayMomentTests` and `tests/test_four_moments.py`.
- **Evening**: from 18:00 to 30 minutes after bedtime, past midnight when bedtime is later. Title "This evening". "Your day" (steps, hours with movement, Activity), the early-warning card, "Tonight 23:00 – 06:30" (a window from "Tonight's bedtime" to the wake-up time, shown only when the Last night card shows that line; no countdown), Daily tags opened, the ring's battery ("58% · enough through morning", or the level alone), then the morning's scores as one line.
- **Night**: from 30 minutes after bedtime to the wake-up time. The whole page turns near-black with amber text and no header, scores or charts: "Good night", "Rest well. Everything will be here in the morning." (never a claim that the ring is recording right now), the wake-up time with no countdown, the ring's battery, and "Show today's numbers". That opens the page in the evening's order with "Back to Good night" at the top; leaving the app returns to the night page.
- **No moving cards**: the moment is read when Today opens and when the app comes back to the front, never while the page is being read, so the cards do not move under a finger; the next open shows the new moment.
- **Privacy mode**: no moments. The title, the colour and the night page follow the bedtime, which comes from the sleep need, so with the readings covered the page keeps the one fixed order, the title "Today" and no tint (promise P2).
- **While the page is open** the moment does not change: the clock and the sleep need are read when Today opens, when the app comes back and when another day is chosen (`holdMoment`), so a sync never moves the cards under a reader.
- **Battery line**: "58% · enough through morning" only when the battery card's hours left, minus the time since the last battery reading, still reach the wake-up time; otherwise the level alone. That time is counted on the ring's wall clock on both sides (`WallMinute.age`), so the phone's time zone never changes it. An estimate from the morning never promises the night.
- **Missing steps**: until today's steps were read, "Steps so far" and "Your day" show "–" and "Today's steps appear after the next sync."; a measured 0 is shown as 0.
- **Step chart**: each running total is drawn at the end of its hour (the steps through 13:59 at 14, as "by 14:00" says), today and the usual day alike, and VoiceOver reads the same ("5,072 steps by 14:00, your usual by then 6,031").
- **Colour** (Ambient look only): a tint behind the top of the page, warm amber in the morning, fresh green in the day, dusk violet in the evening, fading out down the page; cards stay opaque. The navigation bar is clear at the top of the page so the colour shows behind the title. The strong colour sits behind the day header (`MomentGlow`): it fills the width, reaches up behind the status bar and the navigation bar, fades out at the header's lower edge and scrolls away with the header, so no other text ever passes over it. On it the title's symbol, its chevron and the date line are in the main ink, which keeps 4.5:1 or more over the colour in light and dark; grey would not. Behind the cards the tint stays faint enough that grey text keeps 4.5:1 or more. A small symbol beside the title (sunrise, sun, sunset) shows the moment without colour too. No tint with Plain, Increase Contrast, Privacy mode or the check-in wait; the night page is dark in both looks.
- Every card of the fixed order is in every moment's order, once (`PromiseDisplayTests.test_V5_noMomentOfTheDayRemovesACard`). With the check-in covering the numbers ("Check in before the score") the page keeps the fixed order. Ring tab > Settings > Display > "Same order all day" turns the moments off.
- Not handled yet: night shifts (wake-up times are 05:00 to 10:00), naps, and travel across time zones.

## Weekly summary

These rules give a weekly summary of the last full week against the 4 weeks before (`ios/RingDiaryCore/Sources/RingDiaryCore/WeekReview.swift`). It is not part of any score, it changes no score, and the Mac's dashboard does not show it. The iPhone app shows it as the "Last week" card at the top of Trends.

- **The week** is the last full Monday-to-Sunday week before today. Today is never in it. It is ready once a sync after Sunday has read Sunday's steps: a complete full pull, or a sync on Monday that read the day before's steps in whole.
- **The 4 weeks before** are the 28 days before that Monday.
- **What counts.** For time asleep and the usual bedtime and wake time, a night counts when its record is 3 to 16 hours long, start to end. Time asleep is light, deep and REM minutes; a night with none of them is left out. A resting heart rate or HRV of 0 counts as missing. A day with 0 steps counts as not worn, for steps and for Activity. Readiness is left out on a day when it was calibrating, or when its HRV or resting heart rate range was still learning, so the two ways of scoring those contributors are never mixed.
- **Averages.** The mean of the days or nights that count, rounded to whole numbers (an exact half away from zero); steps to the nearest 100. When it has a steps average, the week also counts its days with 10,000 steps or more. Regularity is the week's own regularity (see above), with no comparison.
- **How many are needed.** 4 of the 7 days or nights for a weekly average, and 14 of the 28 for a comparison. The summary needs 4 of 7 days with data.
- **About the same.** The two shown numbers are compared. They are "about the same" when they differ by less than a limit. The limit is the larger of a floor and 2 × s × √(1/a + 1/b), rounded up (for steps, up to a multiple of 100), where s is the standard deviation (with n - 1) of the values that counted in the 4 weeks before, and a and b are how many counted in the week and before. The floors are 3 points (scores), 20 minutes (time asleep), 2 bpm (resting heart rate), 3 ms (HRV), and 10% of the earlier value or 100 steps, whichever is more (steps). This is a rough allowance chosen for this project, not a statistical test. It changes only the words.
- **Usual bedtime and wake time** are the middle values of the week's nights (the lower of the two for an even count), counted from noon and from 18:00 so midnight does not split them. They need 4 nights.

The sentences are fixed text chosen from these numbers. They are not advice.

## Cardio load and daily target

The iPhone app's Activity card shows one line under the steps (`ios/RingDiaryCore/Sources/RingDiaryCore/CardioStrain.swift`). It is not part of any score, it changes no score, and the Mac's dashboard does not show it. These are rough numbers chosen for this project, not any other maker's method.

- **Readings and cadence.** The day's own heart rate readings (00:00 to midnight). Readings under 35 or over 220 bpm are left out. The median gap between consecutive readings decides whether coverage is dense (10 minutes or less, e.g. 5-minute logging) or sparse (over 10 minutes, e.g. the ring's default 30-minute logging). The load and aerobic+ minutes are shown only when coverage is dense. Sparser readings can't tell minutes of effort from a single moment, so on such a day, and on a day with fewer than 2 readings or none, the line gives only the target ("Steady day target: 9,000 steps."), or, with no Readiness score for the day, "No step target yet for this day: the target follows the morning's Readiness score."
- **Zones.** Each reading is placed in the heart rate reserve between the 14-day average resting heart rate (else the day's own, else 60 bpm) and a fixed maximum of 185 bpm, the reserve being at least 30 bpm. From 50 % of the reserve it is zone 1, from 60 % zone 2, from 70 % zone 3, from 80 % zone 4 and from 90 % zone 5.
- **Load.** On dense logging days, minutes in zones 1 to 5 count 0.35, 1, 2.1, 3.6 and 5.5 each, and a minute from 30 % to 50 % of the reserve counts 0.12. The load is 21 × (1 - e^(-sum / 95)), to one decimal, so it never passes 21. Under 4 is "Rest", 4 to 9.9 "Light", 10 to 13.9 "Moderate", 14 to 17.9 "High", 18 and up "Peak". The line also gives the minutes in zone 2 and up ("aerobic+").
- **Target.** From the morning's Readiness and body-signal flags: below 70 a Recovery day (6,000 steps, load 4 to 8.5); below 85, when HRV is below its normal range or resting heart rate above it, or when the morning note's body-signals rule fires (D9) or the early-warning nudge shows (D10), a Steady day (9,000 steps, load 10 to 13.5); otherwise a Push day (11,000 steps, load 14 to 17.5). With no Readiness score for the day there is no target (0.5.2, issue 23): the Activity card shows the count and when it was read, with no bar and no "of ... steps", and the line says "No step target yet for this day: the target follows the morning's Readiness score." (`DynamicDailyTarget.forDayIfReady`). The 9,000-step Steady day that `forDay` still returns for no Readiness is never shown. The line shows the load range as listed here, with a half where a bound has one ("load 14 to 17.5"). The steps bar above the line and its "of 9,000 steps" use the same target as the line, so the count, the bar and VoiceOver name one goal; the bar is full from the target up and the count keeps the real number. The Activity score and the Weekly summary's 10,000-step day count still use their fixed 10,000-step reference. The Activity score card's own line names 10,000 as that reference, not a goal ("5,816 steps. The Activity score's steps part is full at 10,000."), the same in the Python reference (`reference/scores.py`). Trends' steps chart draws that reference as a dashed line and its caption calls it the Activity score's fixed reference, not a personal goal.

The line is fixed text chosen from these numbers. It is not advice.

## Overnight heart rate sentence

The iPhone app's Last night card adds one sentence under the overnight heart rate chart (`ios/RingDiaryCore/Sources/RingDiaryCore/OvernightHRCurve.swift`). It is not part of any score, it changes no score, and the Mac's dashboard does not show it. These are rough numbers chosen for this project, not any other maker's method.

- **Readings.** Only the heart rate readings inside the night's sleep record, from its start to its end, both included. Readings under 30 or over 180 bpm are left out. With no sleep record, or a record without sleep stages (the card then says "No sleep recorded"), there is no sentence (with no record the chart still shows the readings before 09:00).
- **The chart's lowest.** The chart draws every reading from the start of the hour the night began to its end, with no bpm limits, and marks the lowest ("Lowest 52 bpm at 03:10", the first of equal ones). The sentence is left out unless that point is inside the sleep record, within 30 to 180 bpm, and the lowest of the readings the sentence uses, so the two never speak of different lowests.
- **Enough readings.** The record must be 3 to 16 hours long, both included, and hold at least 6 readings, at least 2 in each third of it. With one reading every 30 minutes that is most nights; a night with fewer than 2 readings in any third (a gap over most of a third, for example) gets no sentence.
- **Steady.** When the highest reading is at most 3 bpm above the lowest, it names the record's start and end, since the chart also draws the readings from before sleep: "From 23:40 to 07:10 your heart rate stayed between 55 and 58 bpm." A steady night gets no sentence when a reading inside the record is over 180 bpm: the sentence leaves it out, but the chart draws it.
- **Otherwise** it names the first reading, in time, within 2 bpm of the night's lowest, and the third of the night it fell in: "Your heart rate came within 2 bpm of its lowest by 00:45, in the first third of the night." A later reading at most 2 bpm under the one named never moves it. One further under it can, to later in the night and into another third (see ACCURACY.md), because the ring logs heart rate only every 30 minutes.

The sentence describes the readings only. It names no cause and makes no judgement. The chart's caption and the "Lowest 52 bpm at 03:10" line above the chart are unchanged.

## Daily tags

The iPhone app's "Daily tags" card on Today keeps, for each day, which of a fixed list of things happened, and puts the nights after a tag's days next to the other nights (`ios/RingDiaryCore/Sources/RingDiaryCore/DailyTags.swift`). It is not part of any score, it changes no score, and the Mac's dashboard does not show it.

- **Tags.** Late meal, Late caffeine, Alcohol, Workout, Morning walk, Magnesium, Cold shower, Travel, High stress, Rest day and Late screen, or "Nothing to tag" when none of them happened. Tapping a tag ends "Nothing to tag" for that day, and "Nothing to tag" ends the day's tags from the list. A day with nothing tapped has no entry and is not counted at all. On today's page, from midnight to the wake-up time, the card is for yesterday, as the widget shows yesterday then, so an evening's tags tapped after midnight go on that evening; a second line under the prompt says so. The card reads the clock again every minute, so a page that was today's before midnight keeps its own day after it.
- **Where they are kept.** `day-tags.json`, next to the phone's `ring.db`, written whole after each tap. A file that could not be read is never written over: the card says so, with a Try again button. A damaged file, or one written by a newer build, shows an empty list with a notice that the earlier tags could not be read and are kept on the phone. Before the next tap writes a new file, its bytes are kept as `day-tags.json.damaged`, or `day-tags.json.damaged-2` and so on up to `-99` when that name holds other bytes: a copy is never written over, and bytes a copy already holds are not copied again. If no name is free, or the copy cannot be written, the tap is not saved. Tags this build does not know are kept as they are, also when "Nothing to tag" is tapped, and still make the day an entry; the card says how many such tags the day has.
- **The night after.** A day's tags go with the night that ended on the next calendar day: Thursday's tags with the night from Thursday into Friday. A day whose next day has no night (a sleep record of 3 to 16 hours) is left out; it is never paired with a later night, and the resting heart rate a day without a record has (from the readings from 00:00 to 07:00) is not used. Only the nights that ended in the last 30 days count (the trend days), whatever day is shown. The night that ended today counts once a full pull today has read it, by the rule the widget uses: a complete full pull after the wake-up time, or after the end of the night the phone holds. An early read on opening the app that is not the full pull does not count. A full pull in the night (after a day without one) or during a lie-in can read a night that is cut short; it is compared as it is until a later sync reads it again.
- **What is compared.** Time in bed (the night's length, start to end of the sleep record with awake minutes inside it, as for Sleep debt; records shorter than 3 hours or longer than 16 hours are left out) and resting heart rate (0 counts as missing). For each tag, the nights after days with the tag are compared with the nights after the other days with an entry: "Nothing to tag" days, days with only other tags, and days with tags this build does not know.
- **How many are needed.** 7 nights after the tag's days and 14 other nights, for each of the two. A tag shows with each measure that has them: time in bed first, and resting heart rate, which can have fewer nights when a record has no heart rate reading. Until any tag has them, the card says that comparisons use the nights of the last 30 days, that only days with a tap count (a tag, or "Nothing to tag"), the counts needed, how many such days with a night after them there are now, and how many of those each tag has. A tag tapped less than about twice a week may never reach 7 within 30 days.
- **About the same, or not clear.** The two shown averages (whole minutes, whole bpm) are "about the same" when they differ by less than a floor. The floors are 20 minutes and 2 bpm. From the floor up, a difference is named ("longer" or "shorter", "higher" or "lower") only when it is at least a limit, as in the weekly summary: the larger of the floor and 3.5 × s × √(1/a + 1/b), rounded up, where s is the standard deviation (with n - 1) of the other nights, a the tag's nights and b the other nights. Between the floor and the limit the sentence says "not clearly" longer (shorter, higher, lower), followed by "Your other nights vary enough that a gap this size can happen by chance." It is 3.5 rather than the weekly summary's 2 because the card makes many comparisons at once (up to two for each tag). One unusual night among the other nights (a 12-hour night, say) widens the limit, so the card then names fewer differences. This is a rough allowance chosen for this project, not a statistical test.
- **No ranking.** Tags are listed in the card's own order, never by the size of a difference.

The sentences are fixed text chosen from these numbers. They compare a person's own nights, and days differ for many reasons, so they do not show what a tag does. They are not advice.

## Personal experiments

The phone's Trends tab can run an experiment on one Daily tag for 14 or 28 days (`ios/RingDiaryCore/Sources/RingDiaryCore/PersonalExperiments.swift`). It uses the Daily tags rules above: a day counts only with a tap (a tag, or "Nothing to tag"), its night is the one that ends the next morning, and a night counts only from 3 to 16 hours.

- **The two sides.** Nights after days in the experiment's window with its tag, and nights after the other tapped days in the window. Last night counts once it is in.
- **The comparison.** Time in bed and resting heart rate, each as the mean of each side, once both sides have 4 nights. A difference is named only when it is at least 20 minutes (2 bpm) and at least twice the other nights' spread allows (2 × SD × √(1/n₁ + 1/n₂), rounded up); otherwise "about the same" or "within your usual night-to-night variation". From 7 nights on each side the experiment reads "Clear sample", from 4 "Moderate", before that "Gathering nights".
- Every result ends with "Other factors may explain part of this difference." It compares your own nights; it does not show what a habit does. No score changes.

## Weekdays vs weekends, data coverage and step pace

Three phone-only summaries (`ios/RingDiaryCore/Sources/RingDiaryCore/WellnessInsights.swift`). None changes a score.

- **Weekdays vs weekends** (Trends). Nights ending on Saturday or Sunday against nights ending Monday to Friday, in the last 30 days, each night from 3 to 16 hours; from 4 weekday and 2 weekend nights. Bedtime and wake time are each side's middle value (the lower of the two middles for an even count), counted across midnight; length is the mean time asleep when every night has stages, else time in bed. The sentence names a length difference from 15 minutes, and a wake-time difference from 20 minutes (else a bedtime one from 20 minutes).
- **Data coverage** (Trends). For each of the last 7 days: sleep (recorded with a scored night of 3 to 16 hours, partial for a shorter or unscored one), resting heart rate, HRV, temperature (recorded with a reading), steps (recorded above 0, partial at 0).
- **Step pace** (Today's Activity card, today only). Today's steps up to the last whole hour before the steps were read, against the mean of the same hours on the 14 days before that have steps (weekdays or weekend days only when there are 3 of that kind, else all; at least 3 days). "Right on your usual pace" within 150 steps, else ahead or behind, and "on track for" today's steps plus the usual steps of the remaining hours, rounded to 100. Shown when the steps were read from 07:00 to 22:59.

## Morning check-in

Today's page on the phone asks "How did you feel this morning?" with four faces: Poor, Okay, Good, Great (`ios/RingDiaryCore/Sources/RingDiaryCore/MorningCheckIn.swift`). Once answered, the card folds to one line ("This morning: Good") with Change; tapping the chosen face again clears it. From 14 mornings that have both an answer and a Readiness score in the last 30 days, it says on how many they lined up: Poor with Readiness under 75, Okay with 65 to 84, Good with 75 and up, Great with 80 and up. It is never part of a score and is not sent with the morning note. Kept in `morning-checkins.json` next to `ring.db`. With Ring tab > Settings > Display > "Check in before the score" on (off by default), today's page shows this card first and covers its numbers until an answer or "Skip for today" (`CheckInFirst.swift`); the answer and the scores are stored exactly as before.

## Where a score can jump

Most small changes move a score by a point or two, but not all. These are real cases (found in Codex's
review of the promises, 2026-12-13), kept as tests in `tests/test_scores_jumps.py` so they don't change
by accident:

- **Sleep:** the first minute of a stage adds that stage's part. A 5-minute record of light sleep scores
  35; one more minute of deep sleep makes it 50.
- **Readiness, heart rate:** with resting heart rate as the only part, 1 bpm is worth 5 points, and
  rounding can add 1 (usual 72.5: 88 bpm scores 8, 89 bpm scores 2). Once a normal range is set, a narrow
  range makes small changes count more: 55 bpm for 4 weeks, then 57, 57 and 57 scores 80; the same with
  58 today scores 73.
- **Activity:** the step that makes an hour reach 250 steps adds an active hour: 249 steps scores 1,
  250 scores 6.

## Early-warning nudge

iPhone app only, not part of any score. Source of truth: `body_drift.py`; the phone's copy is `ios/RingKit/Sources/RingScores/BodyDrift.swift`, and both are checked against `ios/RingKit/Tests/RingScoresTests/Golden/body_drift.json`.

- **Signals:** for each wake day, the night's resting heart rate, HRV and skin temperature (the same values as the Vitals card).
- **Your usual:** for each signal, the median of its values over the 28 wake days that end 7 days before the day, so the nights of a run never count in their own usual. It needs at least 14 of those 28 nights.
- **Off:** resting heart rate at least 3 bpm above usual; HRV at least 15 % below usual; skin temperature at least 0.3 °C above usual. A value exactly on the limit counts (promise N8: 35.3 °C against a usual of 35.0 °C is off, and so is 22.1 ms against 26 ms); each comparison allows 0.000000001 because sums like 26 × 0.85 are not exact in binary. A night needs at least 2 signals with a value and a usual to be judged, and counts as off when at least 2 signals are off.
- **When it shows:** on a day whose night and the nights just before it are off at least 3 nights in a row (at most 14 are counted). A missing night ends the run. With the 7-day gap, the first possible nudge comes after about 24 nights of readings.
- **What it says:** "Your body seems to be working harder than usual for the last N nights. Consider extra rest today." From 5 nights in a row it adds: "If this continues, a chat with your doctor may help." "What changed" lists the signals off on that night.
- **Wording rules:** fixed sentences only. It names no condition, never calls a value abnormal, gives no treatment advice and changes no score (FDA general wellness guidance, January 2026). Everything is worked out on the phone; nothing is sent anywhere.
- **Optional notice.** Enable Early-warning notice under Ring tab > Settings > Notifications. It starts off. If today has a nudge, the phone requests immediate delivery of “Open the app to see your overnight summary.” A tap opens Today. The app checks the current date, nudge, switch and local time again after iOS answers. It submits from wake time up to but excluding 21:00. iOS controls actual delivery.
- **One notice per run.** Only a successful submission records a receipt. If the app sees a new run of 3 to 13 nights starting after the last receipt, it clears the old receipt before submission. A refusal can then be retried even after the count reaches 14. When the first observation is already capped and a receipt exists, the phone cannot prove a break and suppresses a possible repeat.

## The one-line explanations

`scores.insights` writes one sentence per score for the dashboard:

- Sleep: hours asleep, and the two weakest contributors if they are below 80. When Total sleep is one of them, the sentence says which side the night is on: "short night (6h 10m vs 7h+ target)" under 7 hours, "long night (10h 30m vs 7–9h target)" over 9 hours. "Aim for an earlier bedtime tonight." follows a short night or low REM, and never a night over 9 hours, whichever contributor is low: REM counts as a share of the time asleep, which a long night thins out.
- Readiness: "Good to go." at 85 or more, "Take it a bit easier today." below 70, otherwise "Fair: normal day, don't overreach.", followed by the calibration status, a note that resting heart rate and HRV were not recorded, or the weakest contributor.
- When the 7-night HRV average is below its normal range, or the resting heart rate average above it, that is said instead of the weakest contributor, and at 85 or more the first sentence is "Go steady today: normal day, don't overreach." instead of "Good to go." (decision D5 above); below 85 it is unchanged.
- The same cap applies when the morning note's body rule fires that day (decision D9 above), or the early-warning nudge shows (D10): at 85 or more the first sentence is "Go steady today: normal day, don't overreach."; the rest of the line is unchanged.
- Activity: the step count and the Activity score's fixed 10,000-step reference ("5,816 steps. The Activity score's steps part is full at 10,000."); not a goal for the day.

These sentences are fixed text chosen from the numbers above. They are not advice from anyone qualified to give it.

## References

1. Plews DJ, Laursen PB, Kilding AE, Buchheit M. Heart rate variability in elite triathletes, is variation in variability the key to effective training? A case comparison. *Eur J Appl Physiol.* 2012;112:3729–3741. doi:10.1007/s00421-012-2354-4.
2. Plews DJ, Laursen PB, Le Meur Y, Hausswirth C, Kilding AE, Buchheit M. Monitoring training with heart-rate variability: how much compliance is needed for valid assessment? *Int J Sports Physiol Perform.* 2014;9(5):783–790. doi:10.1123/IJSPP.2013-0455.
3. Vesterinen V, Nummela A, Heikura I, Laine T, Hynynen E, Botella J, Häkkinen K. Individual endurance training prescription with heart rate variability. *Med Sci Sports Exerc.* 2016;48(7):1347–1354. doi:10.1249/MSS.0000000000000910.
4. Javaloyes A, Sarabia JM, Lamberts RP, Moya-Ramon M. Training prescription guided by heart-rate variability in cycling. *Int J Sports Physiol Perform.* 2019. PMID 29809080.
5. Nuuttila OP, Nummela A, Korhonen E, Häkkinen K, Kyröläinen H. Individualized endurance training based on recovery and training status in recreational runners. *Med Sci Sports Exerc.* 2022;54(10):1690–1701. doi:10.1249/MSS.0000000000002968.
6. Manresa-Rocamora A, Sarabia JM, Javaloyes A, Flatt AA, Moya-Ramon M. Heart rate variability-guided training for enhancing cardiac-vagal modulation, aerobic fitness, and endurance performance: a methodological systematic review with meta-analysis. *Int J Environ Res Public Health.* 2021;18:10299. doi:10.3390/ijerph181910299.
7. Buchheit M. Monitoring training status with HR measures: do all roads lead to Rome? *Front Physiol.* 2014;5:73. doi:10.3389/fphys.2014.00073.
8. Altini M, Plews D. What is behind changes in resting heart rate and heart rate variability? A large-scale analysis of longitudinal measurements acquired in free-living. *Sensors.* 2021;21(23):7932. doi:10.3390/s21237932.
9. Altini M. What's your normal range for heart rate variability (HRV)? HRV4Training. https://marcoaltini.substack.com/p/whats-your-normal-range-for-heart
10. Task Force of the European Society of Cardiology and the North American Society of Pacing and Electrophysiology. Heart rate variability: standards of measurement, physiological interpretation and clinical use. *Circulation.* 1996;93(5):1043–1065. doi:10.1161/01.CIR.93.5.1043. (Context only: it standardises how HRV is measured from beat-to-beat intervals, which this ring does not report; it defines no readiness score.)
