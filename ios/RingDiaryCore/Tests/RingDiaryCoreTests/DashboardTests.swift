import Foundation
import XCTest
@testable import RingDiaryCore

final class DashboardWordingTests: XCTestCase {
    let en = Locale(identifier: "en_GB")

    func testDayTitles() {
        XCTAssertEqual(DashboardWording.dayTitle("2026-11-16", today: "2026-11-16", locale: en), "Today")
        XCTAssertEqual(DashboardWording.dayTitle("2026-11-15", today: "2026-11-16", locale: en), "Yesterday")
        // The weekday, day and month in the locale's own order and punctuation ("Sat 14 Nov", "Sat, 14 Nov").
        let older = DashboardWording.dayTitle("2026-11-14", today: "2026-11-16", locale: en)
        for part in ["Sat", "14", "Nov"] { XCTAssertTrue(older.contains(part), older) }
        XCTAssertEqual(DashboardWording.dayTitle("2026-03-01", today: "2026-03-02", locale: en), "Yesterday")
        XCTAssertEqual(DashboardWording.longDay("not a day", locale: en), "not a day")
        // The same answers again (the formatters are made once and kept), and another locale's order.
        XCTAssertEqual(DashboardWording.dayTitle("2026-11-14", today: "2026-11-16", locale: en), older)
        let us = DashboardWording.longDay("2026-11-14", locale: Locale(identifier: "en_US"))
        for part in ["Sat", "14", "Nov"] { XCTAssertTrue(us.contains(part), us) }
    }

    func testTrendLabels() {
        let label = DashboardWording.shortDate("2026-11-09", locale: en)
        XCTAssertTrue(label.contains("9") && label.contains("Nov"), label)
        XCTAssertFalse(label.contains("Mon"), label)
        XCTAssertEqual(DashboardWording.shortDate("bad", locale: en), "bad")
        let seven = (1...7).map { "d\($0)" }
        XCTAssertEqual(DashboardWording.axisLabels(seven, count: 7), seven)
        let thirty = (1...30).map { "d\($0)" }
        let picked = DashboardWording.axisLabels(thirty, count: 6)
        XCTAssertEqual(picked.count, 6)
        XCTAssertEqual(picked.first, "d1")
        XCTAssertEqual(picked.last, "d30")
        XCTAssertEqual(DashboardWording.axisLabels([], count: 6), [])
    }

    func testContributorLabelsAndTones() {
        XCTAssertEqual(DashboardWording.partLabel("total"), "Total sleep")
        XCTAssertEqual(DashboardWording.partLabel("resting_hr"), "Resting heart rate")
        XCTAssertEqual(DashboardWording.partLabel("activity_balance"), "Activity balance")
        XCTAssertEqual(DashboardWording.partLabel("movement"), "Move every hour")
        // The same name as the vitals tile and the charts: the ring measures skin temperature.
        XCTAssertEqual(DashboardWording.partLabel("temperature"), "Skin temperature")
        XCTAssertEqual(DashboardWording.partLabel("temperature"), VitalKind.temperature.label)
        XCTAssertEqual(DashboardWording.partLabel("new_part"), "new_part")
        XCTAssertEqual(DashboardWording.partTone(80), .good)
        XCTAssertEqual(DashboardWording.partTone(79), .fair)
        XCTAssertEqual(DashboardWording.partTone(60), .fair)
        XCTAssertEqual(DashboardWording.partTone(59), .low)
    }

    func testScoreLabels() {
        XCTAssertEqual(DashboardWording.scoreLabel(88), "Good")
        XCTAssertEqual(DashboardWording.scoreLabel(nil), "No score yet")
        XCTAssertEqual(DashboardWording.scoreLabel(40, activityToday: true, hour: 14), "In progress")
        XCTAssertEqual(DashboardWording.scoreLabel(40, activityToday: true, hour: 21), "Low")
        // "In progress" is muted, never in the Low colour of a partial day's score (as on the Mac).
        XCTAssertEqual(DashboardWording.scoreBand(40, activityToday: true, hour: 9),
                       DashboardWording.ScoreLabel(text: "In progress", muted: true))
        XCTAssertEqual(DashboardWording.scoreBand(40, activityToday: true, hour: 22),
                       DashboardWording.ScoreLabel(text: "Low", muted: false))
        XCTAssertEqual(DashboardWording.scoreBand(40), DashboardWording.ScoreLabel(text: "Low", muted: false))
        XCTAssertEqual(DashboardWording.scoreBand(40, inProgress: true),
                       DashboardWording.ScoreLabel(text: "In progress", muted: true))
        XCTAssertEqual(DashboardWording.scoreBand(40, inProgress: false),
                       DashboardWording.ScoreLabel(text: "Low", muted: false))
        XCTAssertEqual(DashboardWording.calibrating(nights: 1),
                       "Calibrating: 1 of 3 nights so far. Until then Readiness is a rough estimate.")
        XCTAssertTrue(DashboardWording.calibrating(nights: 9).hasPrefix("Calibrating: 3 of 3"))
    }

    func testTodayIsFinalOnlyOnceItsStepsWereReadAfter21() {
        let today = "2026-11-16"
        func inProgress(_ read: String?) -> Bool {
            DashboardWording.activityInProgress(day: today, today: today, stepsReadAt: read)
        }
        XCTAssertEqual(DashboardWording.dayEndHour, 21)
        // The audit's example: last sync 19:35, looked at at 22:30. Still so far, whatever the clock says.
        XCTAssertTrue(inProgress("2026-11-16T19:35"))
        XCTAssertTrue(inProgress("2026-11-16T07:42"))
        XCTAssertTrue(inProgress("2026-11-16T20:59"))
        // Read at or after 21:00 today: the whole day.
        XCTAssertFalse(inProgress("2026-11-16T21:00"))
        XCTAssertFalse(inProgress("2026-11-16T23:40"))
        // Never read, read yesterday, or not a time: so far.
        XCTAssertTrue(inProgress(nil))
        XCTAssertTrue(inProgress("2026-11-15T22:10"))
        XCTAssertTrue(inProgress("2026-11-16"))
        XCTAssertTrue(inProgress("garbage"))
        // A past day is never in progress.
        XCTAssertFalse(DashboardWording.activityInProgress(day: "2026-11-15", today: today, stepsReadAt: nil))
        XCTAssertFalse(DashboardWording.activityInProgress(day: "2026-11-15", today: today,
                                                           stepsReadAt: "2026-11-16T07:42"))
        // The band follows it.
        XCTAssertEqual(DashboardWording.scoreBand(40, inProgress: inProgress("2026-11-16T19:35")).text, "In progress")
        XCTAssertEqual(DashboardWording.scoreBand(40, inProgress: inProgress("2026-11-16T21:05")).text, "Low")
    }

    func testStepsAsOfWording() {
        XCTAssertEqual(DashboardWording.stepsAsOf("07:42"), "As of 07:42")
        XCTAssertEqual(DashboardWording.stepsAsOf("7:42 AM"), "As of 7:42 AM")
        XCTAssertEqual(DashboardWording.notSyncedSince("07:42"), "Not synced since 07:42.")
        XCTAssertEqual(DashboardWording.notSyncedSince("7:42 AM"), "Not synced since 7:42 AM.")
        XCTAssertEqual(DashboardWording.stepsPerHourShaded,
                       "Steps in each hour of the day. Moving a little every hour counts towards Activity. Shaded: not synced yet.")
        for text in [DashboardWording.stepsAsOf("07:42"), DashboardWording.notSyncedSince("07:42"),
                     DashboardWording.stepsPerHourShaded] {
            for word in ["diagnos", "disease", "illness", "treat", "symptom", "medical"] {
                XCTAssertFalse(text.lowercased().contains(word), text)
            }
        }
    }

    func testAsOfShowsOnlyOnTodaysCardForATodaysRead() {
        let today = "2026-11-16"
        // Read today: today's card shows it.
        XCTAssertTrue(DashboardWording.stepsAsOfShown(readDay: today, day: today, today: today))
        // Read yesterday (steps read at 23:50, looked at after midnight): nothing on today's card.
        XCTAssertFalse(DashboardWording.stepsAsOfShown(readDay: "2026-11-15", day: today, today: today))
        // Never read: nothing.
        XCTAssertFalse(DashboardWording.stepsAsOfShown(readDay: nil, day: today, today: today))
        // A past day never shows it, even for a read on that day.
        XCTAssertFalse(DashboardWording.stepsAsOfShown(readDay: "2026-11-15", day: "2026-11-15", today: today))
        XCTAssertFalse(DashboardWording.stepsAsOfShown(readDay: today, day: "2026-11-15", today: today))
    }

    func testTheUnsyncedSpanRunsFromTheReadToNow() {
        // The sample: read at 07:42, now 08:15.
        let span = DashboardWording.unsyncedSpan(readHour: 7.7, nowHour: 8.25)
        XCTAssertEqual(span?.lowerBound, 7.7)
        XCTAssertEqual(span?.upperBound, 8.25)
        // Read just now, or (a clock that moved back) after now: nothing to shade.
        XCTAssertNil(DashboardWording.unsyncedSpan(readHour: 8.25, nowHour: 8.25))
        XCTAssertNil(DashboardWording.unsyncedSpan(readHour: 9, nowHour: 8.25))
    }

    func testStages() {
        XCTAssertEqual(DashboardWording.stages.map(DashboardWording.stageLabel), ["Deep", "REM", "Light", "Awake"])
        XCTAssertEqual(DashboardWording.stageLabel("0x07"), "Other")
        let deep = DashboardWording.stageLine("deep", minutes: 78, asleep: 341)
        XCTAssertEqual(deep.text, "23% · target 16%+")
        XCTAssertEqual(DashboardWording.stageLine("rem", minutes: 60, asleep: 400).text, "15% · target 20%+")
        XCTAssertEqual(DashboardWording.stageLine("light", minutes: 248, asleep: 400).text, "62% · target \(gapped("3 h"))+")
        XCTAssertEqual(DashboardWording.stageLine("awake", minutes: 7, asleep: 400).text, "2% · target under \(gapped("30 m"))")
        XCTAssertEqual(DashboardWording.shortDuration(7), gapped("7 m"))
        XCTAssertEqual(DashboardWording.shortDuration(0), gapped("0 m"))
        XCTAssertEqual(DashboardWording.shortDuration(60), gapped("1 h"))
        XCTAssertEqual(DashboardWording.shortDuration(65), gapped("1 h 05 m"))
        XCTAssertEqual(DashboardWording.shortDuration(389), gapped("6 h 29 m"))
        // Deep and REM are a share of the time asleep, from where the Sleep score gives full marks (16%
        // and 20%), on short and long nights alike (made-up nights).
        XCTAssertTrue(deep.onTarget)
        XCTAssertTrue(DashboardWording.stageLine("deep", minutes: 58, asleep: 360).onTarget)   // 16% of a 6h night
        XCTAssertFalse(DashboardWording.stageLine("deep", minutes: 60, asleep: 540).onTarget)  // 11% of a 9h night
        XCTAssertFalse(DashboardWording.stageLine("rem", minutes: 60, asleep: 400).onTarget)   // 15%
        XCTAssertTrue(DashboardWording.stageLine("rem", minutes: 78, asleep: 390).onTarget)    // 20% of 6h 30m
        XCTAssertFalse(DashboardWording.stageLine("rem", minutes: 90, asleep: 540).onTarget)   // 17% of a 9h night
        // Judged on the whole percent the line shows, so "16% · target 16%+" always has the tick.
        let window: [(stage: String, minutes: Int, asleep: Int, shown: Int, tick: Bool)] = [
            ("deep", 64, 400, 16, true), ("deep", 63, 400, 16, true), ("deep", 62, 400, 16, true),
            ("deep", 61, 400, 15, false), ("deep", 65, 420, 15, false), ("deep", 66, 420, 16, true),
            ("deep", 67, 420, 16, true), ("rem", 79, 400, 20, true), ("rem", 78, 400, 20, true),
            ("rem", 77, 400, 19, false), ("rem", 81, 420, 19, false), ("rem", 82, 420, 20, true),
            ("rem", 84, 420, 20, true),
            // An exact half rounds away from zero, as everywhere in the app: 16.5% shows as 17%.
            ("deep", 66, 400, 17, true), ("rem", 82, 400, 21, true),
        ]
        for c in window {
            let line = DashboardWording.stageLine(c.stage, minutes: c.minutes, asleep: c.asleep)
            XCTAssertEqual(line.text, "\(c.shown)% · target " + (c.stage == "deep" ? "16%+" : "20%+"))
            XCTAssertEqual(line.onTarget, c.tick, "\(c.stage) \(c.minutes) of \(c.asleep)")
        }
        // Light: at least 3h, with no upper end (the Sleep score does not judge Light).
        XCTAssertFalse(DashboardWording.stageLine("light", minutes: 179, asleep: 400).onTarget)
        XCTAssertTrue(DashboardWording.stageLine("light", minutes: 180, asleep: 400).onTarget)
        XCTAssertTrue(DashboardWording.stageLine("light", minutes: 301, asleep: 450).onTarget)
        XCTAssertTrue(DashboardWording.stageLine("light", minutes: 320, asleep: 480).onTarget)
        // Awake: under 30m, as its text says, so exactly 30 minutes has no tick.
        XCTAssertTrue(DashboardWording.stageLine("awake", minutes: 29, asleep: 400).onTarget)
        XCTAssertFalse(DashboardWording.stageLine("awake", minutes: 30, asleep: 400).onTarget)
        XCTAssertFalse(DashboardWording.stageLine("awake", minutes: 31, asleep: 400).onTarget)
        // No time asleep: no share, so Deep and REM have no tick.
        XCTAssertEqual(DashboardWording.stageLine("light", minutes: 0, asleep: 0).text, "target \(gapped("3 h"))+")
        XCTAssertEqual(DashboardWording.stageLine("deep", minutes: 0, asleep: 0).text, "target 16%+")
        XCTAssertFalse(DashboardWording.stageLine("deep", minutes: 0, asleep: 0).onTarget)
        XCTAssertFalse(DashboardWording.stageLine("rem", minutes: 0, asleep: 0).onTarget)
        XCTAssertEqual(DashboardWording.sleepWindow(start: "2026-11-15T23:10", end: "2026-11-16T07:02"), "23:10 → 07:02")
        XCTAssertNil(DashboardWording.sleepWindow(start: "bad", end: "2026-11-16T07:02"))
        XCTAssertEqual(DashboardWording.lowestHeartRate(52, at: "2026-11-16T03:10"), "Lowest 52\u{00A0}bpm at 03:10")
    }

    func testActivityLines() {
        XCTAssertEqual(DashboardWording.activityDetails(distanceM: 6210, kcal: 2140.4, activeHours: 7),
                       "6.21 km · about 2,140 kcal (estimate) · 7 active hours")
        XCTAssertEqual(DashboardWording.activityDetails(distanceM: nil, kcal: nil, activeHours: 1), "1 active hour")
        // An exact half rounds up, as the Mac's toFixed(2) does: 1125 m is 1.13 km.
        XCTAssertEqual(DashboardWording.activityDetails(distanceM: 1125, kcal: nil, activeHours: 0),
                       "1.13 km · 0 active hours")
        var hourly = [Int](repeating: 0, count: 24)
        hourly[12] = 1240
        hourly[9] = 300
        XCTAssertEqual(DashboardWording.busiestHour(hourly), "1,540 steps. Most in the hour from 12:00: 1,240")
        XCTAssertEqual(DashboardWording.busiestHour([Int](repeating: 0, count: 24)), "No steps recorded")
    }

    func testNumbers() {
        XCTAssertEqual(DashboardWording.number(36.44, decimals: 1), "36.4")
        XCTAssertEqual(DashboardWording.number(-0.04, decimals: 1), "0.0")
        XCTAssertEqual(DashboardWording.number(nil, decimals: 0), "–")
        XCTAssertEqual(DashboardWording.number(.nan, decimals: 0), "–")
        // Exact halves round away from zero, like the Mac's toFixed and Math.round.
        XCTAssertEqual(DashboardWording.number(52.5, decimals: 0), "53")
        XCTAssertEqual(DashboardWording.number(-0.5, decimals: 0), "-1")
        XCTAssertEqual(DashboardWording.number(22.5, decimals: 0), "23")
        XCTAssertEqual(DashboardWording.number(1.125, decimals: 2), "1.13")
        XCTAssertEqual(DashboardWording.number(0.25, decimals: 1), "0.3")
        XCTAssertEqual(DashboardWording.number(-0.4, decimals: 0), "0")
        XCTAssertEqual(DashboardWording.number(12.345, decimals: -5), "12")
        XCTAssertEqual(DashboardWording.axisLabels(["a", "b", "c"], count: 1), ["c"])
        XCTAssertEqual(DashboardWording.axisLabels(["a", "b", "c"], count: 0), [])
        XCTAssertEqual(DashboardWording.axisLabels(["a", "b", "c"], count: -2), [])
        XCTAssertEqual(DashboardWording.rangeSummary([52, 48, 61, 55], unit: "bpm"),
                       "Lowest 48 bpm, highest 61 bpm, latest 55 bpm")
        XCTAssertEqual(DashboardWording.rangeSummary([], unit: "bpm"), "No readings")
    }

    func testWellnessWordingOnly() {
        let words = ["diagnos", "disease", "illness", "treat", "symptom", "medical advice", "doctor", "infection"]
        var texts = [DashboardWording.Caption.hypnogram, DashboardWording.Caption.overnightHR,
                     DashboardWording.Caption.vitals, DashboardWording.Caption.stepsPerHour,
                     DashboardWording.Caption.stress, DashboardWording.Caption.hrv,
                     DashboardWording.Caption.temperature, DashboardWording.Caption.weekStrip,
                     DashboardWording.Caption.scoresTrend, DashboardWording.Caption.restingHRTrend,
                     DashboardWording.Caption.hrvTrend, DashboardWording.Caption.tempTrend,
                     DashboardWording.Caption.spo2Trend, DashboardWording.Caption.stressTrend,
                     DashboardWording.Caption.stepsTrend, DashboardWording.Caption.batteryLevel,
                     DashboardWording.Caption.batteryDrain, DashboardWording.Caption.batteryNights]
        texts += VitalKind.allCases.flatMap { [$0.label, $0.why, $0.calibrating] }
        texts += ["charging", "rose", "after-charge", "low", "short", "other"].map { BatteryWording.nightReason($0) }
        texts += [BatteryWording.nightSpoken(day: "Tue 17 Nov", start: "22:41", end: "07:35", startPercent: 92,
                                             endPercent: 55, rate: nil, reason: "charging")]
        texts += [Freshness.olderBy(days: 5).macNote(phoneHasData: true)!,
                  Freshness.olderBy(days: 1).macNote(phoneHasData: true)!,
                  Freshness.olderBy(days: 5).macNote(phoneHasData: false)!,
                  BatteryWording.projection(rate: 1, hoursLeft: 20, daysLeft: 0.8, warn: true)]
        texts += DashboardWording.readinessMethod
        // The Last night card's bedtime line and overnight heart rate sentence.
        texts += [TonightBedtime.title]
        texts += [465, 480].compactMap {
            TonightBedtime.line(wakeMinute: 450, needMinutes: $0, debtMinutes: 60, bodySignals: false, advice: .none,
                                lastBedISO: nil)?.caption
        }
        texts += [OvernightHRCurve.sentence(.steady(low: 55, high: 58), from: "23:40", to: "07:10"),
                  OvernightHRCurve.sentence(.steady(low: 55, high: 55), from: "23:40", to: "07:10")]
        texts += (0...2).map {
            OvernightHRCurve.sentence(.nearLowest(clock: "01:30", third: $0), from: "23:40", to: "07:10")
        }
        for t in texts {
            XCTAssertFalse(t.isEmpty)
            for w in words { XCTAssertFalse(t.lowercased().contains(w), "\(t) contains \(w)") }
        }
    }

    /// A flagged contributor is always shown, first, even when its bar is high; then the weakest of the rest.
    func testShownContributors() {
        let parts: [(name: String, value: Int)] = [("resting_hr", 100), ("hrv", 88), ("temperature", 70),
                                                   ("sleep", 62), ("activity_balance", 100)]
        XCTAssertEqual(DashboardWording.shownContributors(parts, flagged: []), ["sleep", "temperature"])
        XCTAssertEqual(DashboardWording.shownContributors(parts, flagged: ["hrv"]), ["hrv", "sleep"])
        XCTAssertEqual(DashboardWording.shownContributors(parts, flagged: ["hrv", "resting_hr"]), ["resting_hr", "hrv"])
        XCTAssertEqual(DashboardWording.shownContributors(parts, flagged: ["sleep"]), ["sleep", "temperature"])
        // ties keep the Mac's order; a flagged name that is not a contributor is ignored
        let tied: [(name: String, value: Int)] = [("a", 50), ("b", 40), ("c", 40)]
        XCTAssertEqual(DashboardWording.shownContributors(tied, flagged: ["hrv"]), ["b", "c"])
        XCTAssertEqual(DashboardWording.shownContributors([], flagged: ["hrv"]), [])
    }

    func testReadinessMethodAndCaptions() {
        XCTAssertEqual(DashboardWording.readinessMethodTitle, "How Readiness works")
        XCTAssertEqual(DashboardWording.readinessMethod.count, 2)
        let note = DashboardWording.readinessMethod.joined(separator: " ")
        for name in ["Plews", "Vesterinen", "Javaloyes", "Nuuttila", "HRV4Training", "not a medical test",
                     "usual range", "14-day average", "similar to the approach of the HRV4Training app",
                     "Unlike the studies, HRV above your range and resting heart rate below it are not counted",
                     "at 85 or more it says Go steady today instead"] {
            XCTAssertTrue(note.contains(name), name)
        }
        // A similar approach, not a copy: HRV4Training's exact band is not published.
        XCTAssertFalse(note.contains("follows the method"))
        for w in ["overtrain", "recovered", "strain", "sick"] { XCTAssertFalse(note.lowercased().contains(w), w) }
        XCTAssertEqual(DashboardWording.Caption.restingHRTrend,
                       "Lowest heart rate each night. The shaded band is your 14-day range.")
        XCTAssertEqual(DashboardWording.Caption.hrvTrend,
                       "Average heart rate variability each night. The shaded band is your 14-day range.")
        XCTAssertEqual(DashboardWording.Caption.tempTrend,
                       "Average skin temperature each night. The shaded band is your 14-day range.")
        XCTAssertEqual(DashboardWording.Caption.hrv,
                       "Heart rate variability through this day. Readiness uses its 7-night average against your "
                       + "usual range.")
    }
}

final class VitalComparisonTests: XCTestCase {
    func testTheMacsRule() {
        // Resting heart rate 3 bpm under a 14-day average of 55 (spread 2): better.
        XCTAssertEqual(VitalComparison.compare(.restingHR, value: 52, mean: 55, sd: 2),
                       VitalComparison(text: "3 bpm below your 14-day average 55", tone: .better))
        // Within max(1, sd / 2): steady.
        XCTAssertEqual(VitalComparison.compare(.restingHR, value: 55.6, mean: 55, sd: 0.4).tone, .steady)
        XCTAssertEqual(VitalComparison.compare(.hrv, value: 50, mean: 44, sd: 4),
                       VitalComparison(text: "6 ms above your 14-day average 44", tone: .better))
        XCTAssertEqual(VitalComparison.compare(.hrv, value: 38, mean: 44, sd: 4).tone, .notable)
        XCTAssertEqual(VitalComparison.compare(.stress, value: 50, mean: 38, sd: 3),
                       VitalComparison(text: "12 above your 14-day average 38", tone: .notable))
        // Temperature: any change of 0.2 °C or more is notable, either way.
        XCTAssertEqual(VitalComparison.compare(.temperature, value: 36.2, mean: 36.5, sd: 0.1),
                       VitalComparison(text: "0.3 °C below your 14-day average 36.5", tone: .notable))
        XCTAssertEqual(VitalComparison.compare(.temperature, value: 36.8, mean: 36.5, sd: 0.1).tone, .notable)
        XCTAssertEqual(VitalComparison.compare(.temperature, value: 36.5, mean: 36.45, sd: 0.1).tone, .steady)
        // A tiny difference never shows as 0 or -0.
        XCTAssertEqual(VitalComparison.compare(.spo2, value: 95.8, mean: 96.1, sd: 0.5).text,
                       "Same as your 14-day average 96")
        XCTAssertEqual(VitalComparison.compare(.hrv, value: 42, mean: 42, sd: 3).text,
                       "Same as your 14-day average 42")
        XCTAssertEqual(VitalComparison.compare(.temperature, value: 36.52, mean: 36.5, sd: 0.1).text,
                       "Same as your 14-day average 36.5")
        // A percentage has no space before its sign, as "97%".
        XCTAssertEqual(VitalComparison.compare(.spo2, value: 98, mean: 96, sd: 0.5).text,
                       "2% above your 14-day average 96")
        // An exact half rounds away from zero, as on the Mac: resting heart rate 52 against nights of
        // 52, 52, 53 and 53 (average 52.5) is "1 bpm below your 14-day average 53", never "Same as your 14-day average 52".
        XCTAssertEqual(VitalComparison.compare(.restingHR, value: 52, mean: 52.5, sd: 0.5),
                       VitalComparison(text: "1 bpm below your 14-day average 53", tone: .steady))
        // 0.25 °C is an exact half at one decimal: "0.3", as the Mac's toFixed(1).
        XCTAssertEqual(VitalComparison.compare(.temperature, value: 36.75, mean: 36.5, sd: 0.1).text,
                       "0.3 °C above your 14-day average 36.5")
    }

    func testCalibratingAndMissing() {
        XCTAssertEqual(VitalComparison.compare(.hrv, value: 44, mean: nil, sd: nil),
                       VitalComparison(text: "Calibrating: needs 3 nights in 14 days", tone: .none))
        // Stress is a daytime value: it counts days, not nights.
        XCTAssertEqual(VitalComparison.compare(.stress, value: 40, mean: nil, sd: nil),
                       VitalComparison(text: "Calibrating: needs 3 days with readings in 14", tone: .none))
        XCTAssertEqual(VitalComparison.compare(.hrv, value: nil, mean: 44, sd: 3),
                       VitalComparison(text: "No data", tone: .none))
    }

    func testKinds() {
        XCTAssertEqual(VitalKind.allCases.count, 5)
        // "Your 14-day average", never "usual": the Readiness card on the same page says "usual range".
        XCTAssertEqual(VitalKind.restingHR.why, "Lower than your 14-day average often means rested.")
        XCTAssertEqual(VitalKind.hrv.why, "Higher than your 14-day average often means rested.")
        XCTAssertEqual(VitalKind.temperature.why,
                       "Skin on your finger, not body temperature. Closest to your 14-day average is best.")
        for kind in VitalKind.allCases {
            for t in [kind.why, kind.calibrating, VitalComparison.compare(kind, value: 50, mean: 45, sd: 2).text,
                      VitalComparison.compare(kind, value: 45, mean: 45, sd: 2).text,
                      VitalComparison.spoken(kind, value: 50, mean: nil, sd: nil),
                      VitalComparison.short(kind, value: 45, mean: 45) ?? ""] {
                XCTAssertFalse(t.lowercased().contains("usual"), t)
                XCTAssertFalse(t.lowercased().contains("recovered"), t)
            }
        }
        XCTAssertEqual(VitalKind.temperature.decimals, 1)
        XCTAssertEqual(VitalKind.restingHR.unit, "bpm")
        XCTAssertEqual(VitalKind.stress.unit, "")
    }
}

/// The vitals strip under Today's score rings.
final class VitalStripWordingTests: XCTestCase {
    func testTheStripsColumns() {
        XCTAssertEqual(VitalKind.strip, [.restingHR, .hrv, .temperature, .spo2])
        XCTAssertEqual(VitalKind.strip.map(\.shortLabel), ["Resting HR", "HRV", "Skin temp", "SpO2"])
        XCTAssertEqual(VitalKind.strip.map(\.unit), ["bpm", "ms", "°C", "%"])
        XCTAssertEqual(VitalKind.strip.map(\.spokenName),
                       ["Resting heart rate", "Heart rate variability", "Skin temperature", "Blood oxygen estimate"])
    }

    func testShortComparison() {
        XCTAssertEqual(VitalComparison.short(.restingHR, value: 52, mean: 55), "↓3")
        XCTAssertEqual(VitalComparison.short(.hrv, value: 47.4, mean: 45), "↑2")
        XCTAssertEqual(VitalComparison.short(.spo2, value: 98, mean: 96), "↑2")
        XCTAssertEqual(VitalComparison.short(.temperature, value: 36.2, mean: 36.5), "↓0.3")
        // A tiny difference is "same", never "0", "↑0" or "-0", as the card's "Same as your 14-day average".
        XCTAssertEqual(VitalComparison.short(.spo2, value: 95.8, mean: 96.1), "same")
        XCTAssertEqual(VitalComparison.short(.hrv, value: 42, mean: 42), "same")
        XCTAssertEqual(VitalComparison.short(.temperature, value: 36.52, mean: 36.5), "same")
        // The same rounding as the card: an exact half rounds away from zero.
        XCTAssertEqual(VitalComparison.short(.restingHR, value: 52, mean: 52.5), "↓1")
        XCTAssertEqual(VitalComparison.short(.temperature, value: 36.75, mean: 36.5), "↑0.3")
        // No value, or no 14-day average yet (calibrating): nothing at all.
        XCTAssertNil(VitalComparison.short(.hrv, value: nil, mean: 44))
        XCTAssertNil(VitalComparison.short(.hrv, value: 44, mean: nil))
    }

    func testShortAgreesWithTheCard() {
        // Wherever the card says "Same as your 14-day average", the strip says "same"; elsewhere both name the
        // same rounded difference.
        for kind in VitalKind.strip {
            for value in stride(from: 30.0, through: 60.0, by: 0.05) {
                let mean = 45.0
                let card = VitalComparison.compare(kind, value: value, mean: mean, sd: 2).text
                let short = VitalComparison.short(kind, value: value, mean: mean)!
                if card.hasPrefix("Same as") {
                    XCTAssertEqual(short, "same", "\(kind) \(value)")
                } else {
                    let number = String(short.dropFirst())
                    XCTAssertTrue(card.hasPrefix(number + kind.unitSuffix + " "), "\(kind) \(value): \(card) / \(short)")
                    XCTAssertEqual(short.hasPrefix("↑"), card.contains("above"), "\(kind) \(value)")
                }
            }
        }
    }

    func testOneSpokenSentencePerColumn() {
        XCTAssertEqual(VitalComparison.spoken(.restingHR, value: 52, mean: 55, sd: 2),
                       "Resting heart rate 52 bpm, 3 bpm below your 14-day average 55.")
        XCTAssertEqual(VitalComparison.spoken(.hrv, value: 42, mean: 42, sd: 3),
                       "Heart rate variability 42 ms, same as your 14-day average 42.")
        XCTAssertEqual(VitalComparison.spoken(.temperature, value: 36.8, mean: 36.5, sd: 0.1),
                       "Skin temperature 36.8 °C, 0.3 °C above your 14-day average 36.5.")
        XCTAssertEqual(VitalComparison.spoken(.spo2, value: 97.3, mean: nil, sd: nil),
                       "Blood oxygen estimate 97%, still learning your 14-day average.")
        XCTAssertEqual(VitalComparison.spoken(.spo2, value: nil, mean: 96, sd: 0.5), "Blood oxygen estimate, no reading yet.")
        let words = ["diagnos", "disease", "illness", "treat", "symptom", "medical advice", "doctor", "infection"]
        for kind in VitalKind.allCases {
            for t in [kind.shortLabel, kind.spokenName, VitalComparison.spoken(kind, value: nil, mean: nil, sd: nil),
                      VitalComparison.spoken(kind, value: 40, mean: nil, sd: nil)] {
                XCTAssertFalse(t.isEmpty)
                for w in words { XCTAssertFalse(t.lowercased().contains(w), "\(t) contains \(w)") }
            }
        }
    }
}

final class BatteryWordingTests: XCTestCase {
    func testTimeLeft() {
        XCTAssertTrue(BatteryWording.timeLeft(hoursLeft: nil, daysLeft: nil) == ("–", ""))
        XCTAssertTrue(BatteryWording.timeLeft(hoursLeft: 37.6, daysLeft: 1.6) == ("38", "h"))
        XCTAssertTrue(BatteryWording.timeLeft(hoursLeft: 98.7, daysLeft: 4.1) == ("4.1", "days"))
        // As the Mac's Math.round: 22.5 hours is "23".
        XCTAssertTrue(BatteryWording.timeLeft(hoursLeft: 22.5, daysLeft: 0.9) == ("23", "h"))
    }

    func testProjection() {
        XCTAssertEqual(BatteryWording.projection(rate: 0.79, hoursLeft: 98.7, daysLeft: 4.1, warn: false),
                       "About 4.1 days left at the recent rate of 0.8% an hour (an estimate from the last 48 hours).")
        XCTAssertEqual(BatteryWording.projection(rate: 2.5, hoursLeft: 20, daysLeft: 0.8, warn: true),
                       "Charge soon. About 20 hours left at the recent rate of 2.5% an hour (an estimate from the last 48 hours).")
        XCTAssertTrue(BatteryWording.projection(rate: nil, hoursLeft: nil, daysLeft: nil, warn: false)
            .hasPrefix("No estimate yet"))
        XCTAssertTrue(BatteryWording.projection(rate: 0, hoursLeft: nil, daysLeft: nil, warn: false)
            .contains("hasn't run down"))
    }

    func testAFullRingThatDrainsFastGetsThePlainEstimate() {
        // The Ring tab after a full charge with a fast drain: 100% at 4.7% an hour. RingKit's projection
        // leaves warn off there (only 25% or less, or under 12 hours, warns), so the sentence is the
        // plain estimate with no "Charge soon".
        let line = BatteryWording.projection(rate: 4.7, hoursLeft: 21.3, daysLeft: 0.9, warn: false)
        XCTAssertEqual(line, "About 21 hours left at the recent rate of 4.7% an hour (an estimate from the last 48 hours).")
        XCTAssertFalse(line.contains("Charge soon"))
        XCTAssertTrue(BatteryWording.timeLeft(hoursLeft: 21.3, daysLeft: 0.9) == ("21", "h"))
        // 11 hours left does warn.
        XCTAssertEqual(BatteryWording.projection(rate: 4.7, hoursLeft: 11, daysLeft: 0.5, warn: true),
                       "Charge soon. About 11 hours left at the recent rate of 4.7% an hour (an estimate from the last 48 hours).")
    }

    func testTheLevelLineBreaksOnlyAfterAWholeDayWithoutAReading() {
        func at(_ day: Int, _ hour: Int) -> Date { Date(timeIntervalSince1970: Double(20_000 + day) * 86_400 + Double(hour) * 3600) }
        XCTAssertEqual(BatteryWording.levelSegments([]), [])
        XCTAssertEqual(BatteryWording.levelSegments([at(0, 8)]), [0])
        // 47 hours, but two days in a row: one line. 25 hours with a whole day missing between: two.
        XCTAssertEqual(BatteryWording.levelSegments([at(0, 0), at(1, 23)]), [0, 0])
        XCTAssertEqual(BatteryWording.levelSegments([at(0, 23), at(2, 0)]), [0, 1])
        XCTAssertEqual(BatteryWording.levelSegments([at(0, 8), at(0, 9), at(1, 8), at(8, 8), at(9, 8), at(12, 1)]),
                       [0, 0, 0, 1, 1, 2])
        // Never a break inside a day, whatever the hours.
        XCTAssertEqual(Set(BatteryWording.levelSegments((0..<24).map { at(3, $0) })), [0])
    }

    func testTheLatestLevelSaysChargeSoonUnlessItIsCharging() {
        XCTAssertEqual(BatteryWording.latestLevel(76, chargeSoon: false), "latest 76%")
        XCTAssertEqual(BatteryWording.latestLevel(10, chargeSoon: true), "latest 10% · charge soon")
        // VoiceOver hears the same hint: the title itself is hidden from it.
        let plain = DashboardWording.rangeSummary([40, 10], unit: "%")
        XCTAssertEqual(BatteryWording.levelValueSpoken([40, 10], chargeSoon: false), plain)
        XCTAssertEqual(BatteryWording.levelValueSpoken([40, 10], chargeSoon: true), plain + ". Charge soon.")
    }

    func testTheLevelChartSpeaksTheDaysItCovers() {
        let gb = Locale(identifier: "en_GB")
        XCTAssertEqual(BatteryWording.levelSpoken(from: "2026-11-27T08:00", to: "2026-12-17T07:40", locale: gb),
                       "Battery level, 27 Nov to 17 Dec")
        XCTAssertEqual(BatteryWording.levelSpoken(from: "2026-12-17T07:00", to: "2026-12-17T07:40", locale: gb),
                       "Battery level, 17 Dec")
        XCTAssertEqual(BatteryWording.levelSpoken(from: nil, to: nil), "Battery level")
    }

    func testANightIsNamedByItsMorning() {
        XCTAssertEqual(BatteryWording.nightTitle("2026-11-17", locale: Locale(identifier: "en_US")),
                       "Night to " + DashboardWording.longDay("2026-11-17", locale: Locale(identifier: "en_US")))
    }

    func testNightReasons() {
        XCTAssertEqual(BatteryWording.nightReason("charging"), "On the charger that night")
        XCTAssertEqual(BatteryWording.nightReason("rose"), "Level rose, so no rate")
        XCTAssertEqual(BatteryWording.nightReason("after-charge"), "Charged just before")
        XCTAssertEqual(BatteryWording.nightReason("low"), "Too low to measure")
        XCTAssertEqual(BatteryWording.nightReason("short"), "Too short for a rate")
        XCTAssertEqual(BatteryWording.nightReason("something new"), "No rate")
    }

    func testNightResultAndLevels() {
        XCTAssertEqual(BatteryWording.nightResult(rate: 4.16, reason: nil), "4.2 %/h")
        XCTAssertEqual(BatteryWording.nightResult(rate: 0.0, reason: nil), "0.0 %/h")
        // exact halves round away from zero, as everywhere on the dashboard
        XCTAssertEqual(BatteryWording.nightResult(rate: 0.25, reason: nil), "0.3 %/h")
        XCTAssertEqual(BatteryWording.nightResult(rate: nil, reason: "rose"), "Level rose, so no rate")
        XCTAssertEqual(BatteryWording.nightResult(rate: nil, reason: nil), "No rate")
        XCTAssertEqual(BatteryWording.nightLevels(start: 92, end: 55), "92% → 55%")
        XCTAssertFalse(BatteryWording.nightLevels(start: 92, end: 55).contains("\u{2014}"))
    }

    /// The chart's own points: a gap starts a new segment, and the lone reading between two gaps is a dot.
    func testLevelPointsBreakAtAGapAndKeepALoneReading() {
        let day = 86_400.0
        let readings: [(time: Date, value: Double)] = [(0.3, 80), (1.3, 60), (4.3, 45), (7.3, 90), (7.5, 88)].map {
            (time: Date(timeIntervalSince1970: $0.0 * day), value: $0.1)
        }
        let points = BatteryWording.levelPoints(readings)
        XCTAssertEqual(points.map(\.value), [80, 60, 45, 90, 88])
        XCTAssertEqual(points.map(\.time), readings.map(\.time))
        XCTAssertEqual(points.map(\.segment), [0, 0, 1, 2, 2])
        XCTAssertEqual(BatteryWording.levelPoints([]), [])
    }

    func testNightSpoken() {
        XCTAssertEqual(BatteryWording.nightSpoken(day: "Tue 17 Nov", start: "22:41", end: "07:35", startPercent: 92,
                                                  endPercent: 55, rate: 4.16, reason: nil),
                       "Tue 17 Nov. 22:41 to 07:35. 92% to 55%. 4.2% per hour.")
        XCTAssertEqual(BatteryWording.nightSpoken(day: "Tue 17 Nov", start: "22:41", end: "07:35", startPercent: 92,
                                                  endPercent: 100, rate: nil, reason: "charging"),
                       "Tue 17 Nov. 22:41 to 07:35. 92% to 100%. No rate: on the charger that night.")
        // without both clock texts the times are left out
        XCTAssertEqual(BatteryWording.nightSpoken(day: "Tue 17 Nov", start: nil, end: "07:35", startPercent: 40,
                                                  endPercent: 30, rate: nil, reason: "short"),
                       "Tue 17 Nov. 40% to 30%. No rate: too short for a rate.")
        // A reason that says "no rate" itself is not said twice.
        for (reason, spoken) in [("rose", "Level rose, so no rate"), ("something new", "No rate")] {
            XCTAssertEqual(BatteryWording.nightSpoken(day: "Tue 17 Nov", start: "22:41", end: "07:35", startPercent: 40,
                                                      endPercent: 60, rate: nil, reason: reason),
                           "Tue 17 Nov. 22:41 to 07:35. 40% to 60%. \(spoken).")
        }
    }
}

final class DesignPassWordingTests: XCTestCase {
    let en = Locale(identifier: "en_GB")

    func testDaySubtitle() {
        let today = DashboardWording.daySubtitle("2026-11-16", today: "2026-11-16", synced: "07:42", updating: false,
                                                 locale: en)!
        XCTAssertTrue(today.hasSuffix(" · synced 07:42"), today)
        for part in ["Mon", "16", "Nov"] { XCTAssertTrue(today.contains(part), today) }
        let busy = DashboardWording.daySubtitle("2026-11-16", today: "2026-11-16", synced: "07:42", updating: true,
                                                locale: en)!
        XCTAssertTrue(busy.hasSuffix(" · updating…"), busy)
        // Yesterday: the date, never a sync time (that belongs to today).
        let yesterday = DashboardWording.daySubtitle("2026-11-15", today: "2026-11-16", synced: "07:42",
                                                     updating: true, locale: en)!
        XCTAssertFalse(yesterday.contains("·"), yesterday)
        XCTAssertTrue(yesterday.contains("15"), yesterday)
        // An older day's title already is the date: nothing to repeat.
        XCTAssertNil(DashboardWording.daySubtitle("2026-11-14", today: "2026-11-16", synced: nil, updating: false,
                                                  locale: en))
    }

    func testCalibratingShort() {
        let tail = " · Readiness is a rough estimate until then"
        XCTAssertEqual(DashboardWording.calibratingShort(nights: 2), "Calibrating · 2 of 3 nights" + tail)
        XCTAssertEqual(DashboardWording.calibratingShort(nights: 9), "Calibrating · 3 of 3 nights" + tail)
        XCTAssertEqual(DashboardWording.calibratingShort(nights: -1), "Calibrating · 0 of 3 nights" + tail)
        // The visible pill keeps the honest words too.
        XCTAssertTrue(DashboardWording.calibratingShort(nights: 1).contains("estimate"))
        // The full sentence (what VoiceOver reads) keeps the honest words.
        XCTAssertTrue(DashboardWording.calibrating(nights: 2).contains("Calibrating"))
        XCTAssertTrue(DashboardWording.calibrating(nights: 2).contains("estimate"))
    }

    func testFirstSentence() {
        let a = DashboardWording.firstSentence("Your ring's sleep record last night was 7h 10m. Steps came to 6.5 thousand.")
        XCTAssertEqual(a.first, "Your ring's sleep record last night was 7h 10m.")
        XCTAssertEqual(a.rest, "Steps came to 6.5 thousand.")
        let b = DashboardWording.firstSentence("  One sentence with 6.5 in it.  ")
        XCTAssertEqual(b.first, "One sentence with 6.5 in it.")
        XCTAssertEqual(b.rest, "")
        XCTAssertEqual(DashboardWording.firstSentence("Rested? Yes. Good.").first, "Rested?")
    }

    func testBusiestTitle() {
        var hours = Array(repeating: 0, count: 24)
        XCTAssertNil(DashboardWording.busiestTitle(hours))
        hours[10] = 962
        hours[15] = 400
        XCTAssertEqual(DashboardWording.busiestTitle(hours), "busiest 10:00 · 962")
        hours[17] = 1_240
        XCTAssertEqual(DashboardWording.busiestTitle(hours), "busiest 17:00 · 1,240")
    }

    func testNoteAuthorNamesNoModel() {
        let note = TodaySummary.Note(day: "2026-11-15", text: "A note.", author: "claude", newerData: false)
        XCTAssertEqual(Wording.noteAuthor(note), "Written on your Mac")
        XCTAssertFalse(Wording.noteAuthor(note).contains("Claude"))
    }
}

final class MacFallbackTests: XCTestCase {
    func testTheMacStoppedNote() {
        XCTAssertNil(Freshness.today.macNote(phoneHasData: true))
        // A day or two old, with no ring data on the phone: the usual line (the Mac still syncs).
        XCTAssertEqual(Freshness.olderBy(days: 1).macNote(phoneHasData: false), Freshness.olderBy(days: 1).message)
        XCTAssertEqual(Freshness.olderBy(days: 2).macNote(phoneHasData: false), Freshness.olderBy(days: 2).message)
        // With ring data on the phone, the phone syncs the ring: never the Mac's 08:00 promise.
        XCTAssertEqual(Freshness.olderBy(days: 1).macNote(phoneHasData: true),
                       "This is your Mac's summary from yesterday. This phone syncs the ring now: tap Show this phone's data for the latest.")
        XCTAssertEqual(Freshness.olderBy(days: 2).macNote(phoneHasData: true),
                       "This is your Mac's summary from 2 days ago. This phone syncs the ring now: tap Show this phone's data for the latest.")
        for days in 1...9 {
            XCTAssertFalse(Freshness.olderBy(days: days).macNote(phoneHasData: true)!.contains("08:00"))
            XCTAssertTrue(Freshness.olderBy(days: days).macNote(phoneHasData: true)!.contains("tap " + Freshness.showPhoneData))
        }
        // Older than 2 days: the Mac stopped syncing.
        XCTAssertEqual(Freshness.olderBy(days: 3).macNote(phoneHasData: true),
                       "Your Mac stopped syncing the ring: its last summary is from 3 days ago. This phone syncs the ring now: tap Show this phone's data for the latest.")
        XCTAssertTrue(Freshness.olderBy(days: 9).macNote(phoneHasData: false)!.contains("the Ring tab"))
        XCTAssertNil(Freshness.unknown.macNote(phoneHasData: true))
    }
}

final class DayNavigationTests: XCTestCase {
    let days = ["2026-11-10", "2026-11-12", "2026-11-16"]

    func testSelection() {
        XCTAssertEqual(DayNavigation.selection(nil, in: days), "2026-11-16")
        XCTAssertEqual(DayNavigation.selection("2026-11-12", in: days), "2026-11-12")
        XCTAssertEqual(DayNavigation.selection("2026-11-11", in: days), "2026-11-16")
        XCTAssertNil(DayNavigation.selection(nil, in: []))
    }

    func testMove() {
        XCTAssertEqual(DayNavigation.move(from: "2026-11-16", by: -1, in: days), "2026-11-12")
        XCTAssertEqual(DayNavigation.move(from: "2026-11-12", by: 1, in: days), "2026-11-16")
        XCTAssertNil(DayNavigation.move(from: "2026-11-16", by: 1, in: days))
        XCTAssertNil(DayNavigation.move(from: "2026-11-10", by: -1, in: days))
        XCTAssertNil(DayNavigation.move(from: "2026-11-11", by: 1, in: days))
    }
}
