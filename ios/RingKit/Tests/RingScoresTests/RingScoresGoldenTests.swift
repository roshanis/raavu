// RingScoresTests: parity with the Mac (parity test plan, part e). The golden files are synthetic
// (demo_data seed 7, a hand-made month, a month of long nights and 80 made-up nights for the normal
// range) and were written by tools/make_scores_golden.py from the Mac's own scores.py,
// build_dashboard.day_baseline, note_facts.py and battery_stats.py. Every number must be equal and
// every sentence identical, byte for byte; only the normal range's HRV numbers (log and exp) match to
// 1e-12 (NormalRangeGoldenTests).
import Foundation
import RingTime
import XCTest
@testable import RingScores
@testable import RingTestSupport

final class RingScoresGoldenTests: XCTestCase {
    static var goldenDir: URL {
        let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
        return TestPaths.resolve(primary: primary, repoRelative: "ios/RingKit/Tests/RingScoresTests/Golden")
    }

    func testDemoGolden() throws { try checkScenario("demo.json", minDays: 20) }

    func testHandmadeGolden() throws { try checkScenario("handmade.json", minDays: 30) }

    /// Nights around 9 hours asleep, most with a low REM share: the Sleep line never ends with "Aim for
    /// an earlier bedtime tonight." after a night over 9 hours, and the bedtime hint follows it.
    func testLongNightsGolden() throws { try checkScenario("long_nights.json", minDays: 12) }

    func testRangeGolden() throws { try checkScenario("range.json", minDays: 45) }

    // MARK: the scenario

    struct Inputs {
        var samples: [String: [Sample]] = [:]
        var sleep: [RingDay: SleepRecord] = [:]
        var battery: [BatteryReading] = []
        var link: [(time: WallMinute, linked: Int?)] = []
    }

    func minute(_ j: GoldenJSON, file: StaticString = #filePath, line: UInt = #line) -> WallMinute {
        guard let s = j.string, let m = WallMinute(iso: s) else {
            XCTFail("bad minute \(j)", file: file, line: line)
            return WallMinute(minutesSince1970: 0)!
        }
        return m
    }

    func loadInputs(_ j: GoldenJSON) -> Inputs {
        var inputs = Inputs()
        for (kind, rows) in j["samples"].object {
            inputs.samples[kind] = rows.array.map { Sample(time: minute($0.array[0]), value: $0.array[1].double ?? .nan) }
        }
        for (dayText, rec) in j["sleep"].object {
            let stages = rec["stages"].array.map {
                SleepStage(start: minute($0.array[0]), stage: $0.array[1].string ?? "", minutes: $0.array[2].int ?? -1)
            }
            inputs.sleep[RingDay(iso: dayText)!] = SleepRecord(start: minute(rec["start"]), end: minute(rec["end"]),
                                                               stages: stages)
        }
        inputs.battery = j["battery"].array.map {
            BatteryReading(time: minute($0.array[0]), percent: $0.array[1].int, charging: $0.array[2].bool)
        }
        inputs.link = j["link"].array.map { (time: minute($0.array[0]), linked: $0.array[1].int) }
        return inputs
    }

    func checkScenario(_ name: String, minDays: Int) throws {
        let data = try Data(contentsOf: Self.goldenDir.appendingPathComponent(name))
        let golden = try GoldenJSON.parse(data)
        XCTAssertTrue(golden["about"].string?.hasPrefix("Synthetic data only") ?? false)
        let inputs = loadInputs(golden["inputs"])
        XCTAssertFalse(inputs.samples.isEmpty)

        let reader: SeriesReader = { kind, start, end in
            (inputs.samples[kind] ?? []).filter { $0.time >= start && $0.time < end }
        }
        var cache: [RingDay: DayMetrics] = [:]
        let metricsFor: (RingDay) -> DayMetrics = { day in
            if let m = cache[day] { return m }
            let m = DayMetrics.compute(day: day, sleep: inputs.sleep[day], series: reader)
            cache[day] = m
            return m
        }

        let days = golden["days"].array
        XCTAssertGreaterThanOrEqual(days.count, minDays)
        for expected in days {
            let day = RingDay(iso: expected["date"].string ?? "")!
            let ctx = "\(name) \(day.iso)"
            let r = Scores.daily(day: day, metricsFor: metricsFor)
            checkMetrics(expected["metrics"], r.metrics, ctx)
            checkScore(expected["sleep"], r.sleep.score, r.sleep.parts, ctx + " sleep")
            checkScore(expected["activity"], r.activity.score, r.activity.parts, ctx + " activity")
            checkScore(expected["readiness"], r.readiness.score, r.readiness.parts, ctx + " readiness")
            XCTAssertEqual(expected["readiness"]["calibrating"].bool, r.readiness.calibrating, ctx)
            XCTAssertEqual(expected["readiness"]["nights"].int, r.readiness.nights, ctx)
            checkRanges(expected, r.readiness, ctx)
            let dash = DashboardDay.compute(day: day, metricsFor: metricsFor)
            XCTAssertEqual(dash.rangeText, DashboardDay.rangeTexts(r.readiness), ctx)
            for kind in NormalRangeKind.allCases {
                checkOptionalString(expected["range_text"][kind.partName], dash.rangeText[kind.partName],
                                    ctx + " range_text " + kind.partName)
            }
            let hyp = expected["hypnogram"].array
            XCTAssertEqual(hyp.count, r.hypnogram.count, ctx)
            for (e, s) in zip(hyp, r.hypnogram) {
                XCTAssertEqual(e.array[0].string, s.start.iso, ctx)
                XCTAssertEqual(e.array[1].string, s.stage, ctx)
                XCTAssertEqual(e.array[2].int, s.minutes, ctx)
            }

            let note = MorningNote.compute(today: day, metricsFor: metricsFor)
            let ins = Scores.insights(r, sleepRecord: inputs.sleep[day], bodySignals: note.facts.bodySignals)
            XCTAssertEqual(expected["insights"]["sleep"].string, ins.sleep, ctx)
            XCTAssertEqual(expected["insights"]["readiness"].string, ins.readiness, ctx)
            XCTAssertEqual(expected["insights"]["activity"].string, ins.activity, ctx)
            // The dashboard's own path (the phone's cards) takes the note's body rule too, and keeps it for
            // the bedtime line.
            XCTAssertEqual(expected["insights"]["readiness"].string, dash.insights.readiness, ctx + " dashboard")
            XCTAssertEqual(dash.bodySignals, note.facts.bodySignals, ctx + " dashboard body_signals")
            XCTAssertEqual(dash.noteSuggestion, note.facts.suggestion, ctx + " dashboard suggestion")
            XCTAssertTrue([NoteFacts.earlierNight, NoteFacts.usualBedtime, "none"].contains(note.facts.suggestion),
                          ctx + " suggestion code")
            // The bedtime hint: the note's suggestion first, then the words of the Sleep line on the same page.
            XCTAssertEqual(expected["insights"]["sleep"].string, dash.insights.sleep, ctx + " dashboard sleep")
            let sleepSays = dash.insights.sleep.contains(Scores.earlierBedtime)
                || dash.insights.sleep.contains(Scores.lateOrIrregularBedtime)
            let hint: BedtimeHint = note.facts.suggestion == NoteFacts.usualBedtime ? .usualTime
                : note.facts.suggestion == NoteFacts.earlierNight || sleepSays ? .earlier : .none
            XCTAssertEqual(dash.bedtimeHint, hint, ctx + " dashboard bedtime hint")

            let base = DayBaseline.compute(day: day, metricsFor: metricsFor)
            let eb = expected["day_baseline"]
            checkStat(eb["resting_hr"], base.restingHR, ctx + " baseline resting_hr")
            checkStat(eb["hrv_night"], base.hrvNight, ctx + " baseline hrv_night")
            checkStat(eb["temp_night"], base.tempNight, ctx + " baseline temp_night")
            checkStat(eb["spo2_night"], base.spo2Night, ctx + " baseline spo2_night")
            checkStat(eb["stress_day"], base.stressDay, ctx + " baseline stress_day")
            XCTAssertEqual(eb.object.count, 5, ctx)

            checkNote(expected["note"], note, ctx + " note")
        }

        let battery = golden["battery"]
        let rates = BatteryStats.drainRates(inputs.battery)
        let er = battery["drain_rates"].array
        XCTAssertEqual(er.count, rates.count, name)
        for (e, r) in zip(er, rates) {
            XCTAssertEqual(e.array[0].string, r.midpoint, name)
            XCTAssertEqual(e.array[1].double, r.percentPerHour, name)
        }
        let projections = battery["projections"].array
        XCTAssertFalse(projections.isEmpty)
        for e in projections {
            let now = minute(e["now"])
            let p = BatteryStats.projection(inputs.battery, now: now)
            let ctx = "\(name) projection \(now.iso)"
            checkDouble(e["rate_pct_per_h"], p.ratePercentPerHour, ctx)
            checkDouble(e["hours_left"], p.hoursLeft, ctx)
            checkDouble(e["days_left"], p.daysLeft, ctx)
            XCTAssertEqual(e["warn"].bool, p.warn, ctx)
        }
        for e in battery["level_labels"].array {
            XCTAssertEqual(e.array[1].string, BatteryStats.levelLabel(e.array[0].int), name)
        }
        let link = BatteryStats.linkHoursPerDay(inputs.link)
        let el = battery["link_hours"].array
        XCTAssertEqual(el.count, link.count, name)
        for (e, l) in zip(el, link) {
            XCTAssertEqual(e.array[0].string, l.day.iso, name)
            XCTAssertEqual(e.array[1].double, l.hours, name)
        }

        let kc = golden["kcal_today"]
        checkDouble(kc["kcal"], Scores.kcal(smallCalories: kc["small_calories"].double), name + " kcal")
        if let today = RingDay(iso: golden["today"].string ?? ""), let next = today.adding(days: 1) {
            let cal = reader("calories", today.midnight, next.midnight).map(\.value)
            checkDouble(kc["small_calories"], cal.isEmpty ? nil : Py.sum(cal), name + " calories")
        } else {
            XCTFail("bad today")
        }
    }

    // MARK: comparisons

    func checkDouble(_ e: GoldenJSON, _ v: Double?, _ ctx: String, file: StaticString = #filePath, line: UInt = #line) {
        if e.isNull {
            XCTAssertNil(v, ctx, file: file, line: line)
        } else {
            XCTAssertEqual(e.double, v, ctx, file: file, line: line)
        }
    }

    func checkInt(_ e: GoldenJSON, _ v: Int?, _ ctx: String, file: StaticString = #filePath, line: UInt = #line) {
        if e.isNull {
            XCTAssertNil(v, ctx, file: file, line: line)
        } else {
            XCTAssertEqual(e.int, v, ctx, file: file, line: line)
        }
    }

    func checkMetrics(_ e: GoldenJSON, _ m: DayMetrics, _ ctx: String) {
        XCTAssertEqual(e["date"].string, m.date.iso, ctx)
        checkInt(e["steps"], m.steps, ctx + " steps")
        checkInt(e["distance_m"], m.distanceM, ctx + " distance_m")
        checkInt(e["active_hours"], m.activeHours, ctx + " active_hours")
        checkDouble(e["resting_hr"], m.restingHR, ctx + " resting_hr")
        checkDouble(e["hrv_night"], m.hrvNight, ctx + " hrv_night")
        checkDouble(e["temp_night"], m.tempNight, ctx + " temp_night")
        checkDouble(e["spo2_night"], m.spo2Night, ctx + " spo2_night")
        checkDouble(e["stress_day"], m.stressDay, ctx + " stress_day")
        XCTAssertEqual(e.object.count, 9, ctx)
    }

    func checkScore(_ e: GoldenJSON, _ score: Int?, _ parts: [ScorePart], _ ctx: String) {
        checkInt(e["score"], score, ctx)
        let ep = e["parts"].array
        XCTAssertEqual(ep.map { $0.array[0].string ?? "" }, parts.map(\.name), ctx)
        XCTAssertEqual(ep.map { $0.array[1].int ?? -999 }, parts.map(\.value), ctx)
    }

    /// readiness["ranges"]: both kinds, with their methods; the status line is checked through
    /// DashboardDay above.
    func checkRanges(_ day: GoldenJSON, _ r: ReadinessScore, _ ctx: String) {
        let e = day["readiness"]["ranges"]
        XCTAssertEqual(e.object.map { $0.0 }, ["hrv", "resting_hr"], ctx)
        guard let ranges = r.ranges else { return XCTFail("no ranges \(ctx)") }
        for kind in NormalRangeKind.allCases {
            checkRangeStatus(e[kind.partName], ranges[kind], kind, ctx + " ranges " + kind.partName)
            XCTAssertEqual(Scores.rangeText(kind, ranges[kind]), day["range_text"][kind.partName].string,
                           ctx + " range_text " + kind.partName)
        }
    }

    func checkStat(_ e: GoldenJSON, _ s: BaselineStat?, _ ctx: String) {
        if e.isNull {
            XCTAssertNil(s, ctx)
            return
        }
        guard let s else { return XCTFail("missing \(ctx)") }
        XCTAssertEqual(e["m"].double, s.mean, ctx)
        XCTAssertEqual(e["sd"].double, s.sd, ctx)
        XCTAssertEqual(e["n"].int, s.count, ctx)
    }

    func checkOptionalString(_ e: GoldenJSON, _ v: String?, _ ctx: String) {
        if e.isNull { XCTAssertNil(v, ctx) } else { XCTAssertEqual(e.string, v, ctx) }
    }

    func checkNote(_ e: GoldenJSON, _ b: NoteBundle, _ ctx: String) {
        let eb = e["bundle"]
        XCTAssertEqual(eb["day"].string, b.day.iso, ctx)
        let f = eb["facts"]
        XCTAssertEqual(f.object.count, 9, ctx)
        XCTAssertEqual(f["data_stage"].string, b.facts.dataStage, ctx)
        XCTAssertEqual(f["last_night"].string, b.facts.lastNight, ctx)
        XCTAssertEqual(f["short_night"].bool, b.facts.shortNight, ctx)
        checkOptionalString(f["night_length_vs_usual"], b.facts.nightLengthVsUsual, ctx + " night_length_vs_usual")
        checkOptionalString(f["bedtime_vs_usual"], b.facts.bedtimeVsUsual, ctx + " bedtime_vs_usual")
        XCTAssertEqual(f["steps_yesterday"].string, b.facts.stepsYesterday, ctx)
        checkOptionalString(f["steps_yesterday_vs_usual"], b.facts.stepsYesterdayVsUsual, ctx + " steps vs usual")
        XCTAssertEqual(f["body_signals"].bool, b.facts.bodySignals, ctx)
        XCTAssertEqual(f["suggestion"].string, b.facts.suggestion, ctx)

        let v = eb["values"]
        let mine: [(String, String?)] = [
            ("bedtime", b.values.bedtime), ("wake_time", b.values.wakeTime), ("night_length", b.values.nightLength),
            ("usual_night_length", b.values.usualNightLength), ("usual_bedtime", b.values.usualBedtime),
            ("steps_yesterday", b.values.stepsYesterday),
        ]
        XCTAssertEqual(v.object.count, mine.filter { $0.1 != nil }.count, ctx + " values")
        for (k, x) in mine { checkOptionalString(v[k], x, ctx + " values " + k) }

        let l = eb["local"]
        XCTAssertEqual(l["baseline_nights"].int, b.local.baselineNights, ctx)
        XCTAssertEqual(l["nights_recorded"].int, b.local.nightsRecorded, ctx)
        XCTAssertEqual(l["nights_recorded_text"].string, b.local.nightsRecordedText, ctx)
        if l["body_inputs"].isNull {
            XCTAssertNil(b.local.bodyInputs, ctx)
        } else if let bi = b.local.bodyInputs {
            XCTAssertEqual(l["body_inputs"]["resting_hr"].double, bi.restingHR, ctx)
            XCTAssertEqual(l["body_inputs"]["resting_hr_usual"].double, bi.restingHRUsual, ctx)
            XCTAssertEqual(l["body_inputs"]["temp_night"].double, bi.tempNight, ctx)
            XCTAssertEqual(l["body_inputs"]["temp_night_usual"].double, bi.tempNightUsual, ctx)
        } else {
            XCTFail("missing body inputs \(ctx)")
        }

        XCTAssertEqual(e["plain_sentences"].string, MorningNote.plainSentences(b), ctx)
        XCTAssertEqual(e["body_sentence"].string, MorningNote.bodySentence(b), ctx)
        XCTAssertEqual(e["plain_text"].string, MorningNote.plainText(b), ctx)
        XCTAssertEqual(e["fixed_sentence"].string, MorningNote.fixedSentence(b), ctx)
    }
}
