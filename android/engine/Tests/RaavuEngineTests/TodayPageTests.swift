import Foundation
import RingDiaryCore
import RingKit
import RingScores
import RingStore
import RingSync
import RingTime
import XCTest
@testable import RaavuEngine
@testable import RaavuEngineJNI

final class TodayPageTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-today-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        AndroidSyncRuntime.resetForTests()
    }

    override func tearDownWithError() throws {
        AndroidSyncRuntime.resetForTests()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func unixSeconds(year: Int, month: Int, day: Int, hour: Int, minute: Int, timeZoneID: String) throws -> Int64 {
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone(timeZoneID))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = try XCTUnwrap(cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: 0
        )))
        return Int64(date.timeIntervalSince1970)
    }

    func testTodayPageMatchesIndependentExpectationsAcrossAllFourMomentsAndPastDay() throws {
        let dbPath = tempDir.appendingPathComponent("sample-today-moments.db").path
        let seeded = SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16")
        XCTAssertTrue(seeded.ok, "Expected sample seed to succeed: \(String(describing: seeded.error))")

        // Record today's steps read at 13:30 so Day & Evening moment cards have read steps + ribbon.
        let store = try AndroidStateStore(storageDir: tempDir.path)
        let stepsReadUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 13, minute: 30, timeZoneID: "America/Chicago")
        let syncAtUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 7, minute: 42, timeZoneID: "America/Chicago")
        try store.update { s in
            s.wakeMinute = 7 * 60 + 30
            s.phoneHasData = true
            s.lastSync = StoredLastSync(atUnixSeconds: Double(syncAtUnix), battery: 78, batteryAtUnixSeconds: Double(syncAtUnix), rows: 120)
            s.syncLog = PhoneSyncLog(
                lastGoodSync: Date(timeIntervalSince1970: Double(syncAtUnix)),
                lastFullSync: Date(timeIntervalSince1970: Double(syncAtUnix)),
                stepsReadAt: Date(timeIntervalSince1970: Double(stepsReadUnix)),
                yesterdaysStepsReadAt: Date(timeIntervalSince1970: Double(syncAtUnix))
            )
        }

        // Direct RingHistory ground truth (independent of TodayPageBuilder).
        let history = try RingHistory(path: dbPath)
        let todayDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let yesterdayDay = try XCTUnwrap(RingDay(iso: "2026-11-15"))
        let directToday = try history.dashboardDay(for: todayDay)
        let directYesterday = try history.dashboardDay(for: yesterdayDay)
        let directTodayIntraday = try history.intraday(for: todayDay)
        let directYesterdayIntraday = try history.intraday(for: yesterdayDay)
        let directTodaySteps = directTodayIntraday.stepsHourly?.reduce(0, +) ?? 0
        let directYesterdaySteps = directYesterdayIntraday.stepsHourly?.reduce(0, +) ?? 0
        let expectedStepsToday = try XCTUnwrap(Wording.steps(directTodaySteps))
        let expectedActiveHoursToday = try XCTUnwrap(directTodayIntraday.stepsHourly?.filter { $0 > 0 }.count)
        let directAsleepMinutes = (directToday.night?.stages ?? [])
            .filter { $0.minutes > 0 && ($0.stage == "light" || $0.stage == "deep" || $0.stage == "rem") }
            .map(\.minutes).reduce(0, +)

        let leftOutKeys: Set<String> = ["checkin", "experiments", "timeline", "tags"]

        // Expected exact slots for the 30-day sample DB across all moments and past day.
        let expectedMorningSlots = ["hero", "night", "Readiness", "Sleep", "Activity", "vitals", "activity", "day"]
        let expectedDaySlots = ["stepsNow", "hero", "day", "activity", "Readiness", "Sleep", "Activity", "night", "vitals"]
        let expectedEveningSlots = ["yourDay", "lightsOut", "battery", "hero", "day", "activity", "Readiness", "Sleep", "Activity", "night", "vitals"]
        let expectedPastSlots = ["hero", "Readiness", "Sleep", "Activity", "night", "vitals", "activity", "day"]

        let todayStart = todayDay.midnight
        let todayEnd = try XCTUnwrap(todayDay.adding(days: 1)).midnight
        let yStart = yesterdayDay.midnight
        let yEnd = todayDay.midnight
        let directYesterdayAsleep = (directYesterday.night?.stages ?? [])
            .filter { $0.minutes > 0 && ($0.stage == "light" || $0.stage == "deep" || $0.stage == "rem") }
            .map(\.minutes).reduce(0, +)

        // Independent helpers computing displayed numbers, units, and times directly from RingHistory
        // (never calling TodayPageBuilder) so bogus values ("999", "00:00 to 00:01", "As of 00:01",
        // "latest 999") fail immediately across Morning, Day, Evening, revealed Night, and Yesterday.
        func hhmm(_ wm: WallMinute) -> String {
            String(format: "%02d:%02d", wm.hour, wm.minute)
        }
        func expectedInBed(_ night: SleepRecord) -> String {
            let mins = night.end.minutes(since: night.start)
            let h = mins / 60
            let m = mins % 60
            let dur = m == 0 ? "\(h)\u{00A0}h" : "\(h)\u{00A0}h\u{00A0}\(String(format: "%02d", m))\u{00A0}m"
            return "\(hhmm(night.start)) → \(hhmm(night.end)) · \(dur) in bed"
        }
        func expectedVitalRows(from entry: DashboardDay) throws -> [(kind: String, label: String, value: String, unit: String)] {
            let m = entry.scores.metrics
            return [
                ("restingHR", "Resting heart rate", String(Int(try XCTUnwrap(m.restingHR).rounded())), "bpm"),
                ("hrv", "HRV (night)", String(Int(try XCTUnwrap(m.hrvNight).rounded())), "ms"),
                ("temperature", "Skin temperature", String(format: "%.1f", try XCTUnwrap(m.tempNight)), "°C"),
                ("spo2", "Blood oxygen estimate (night)", String(Int(try XCTUnwrap(m.spo2Night).rounded())), "%"),
                ("stress", "Stress (day)", String(Int(try XCTUnwrap(m.stressDay).rounded())), ""),
            ]
        }

        // Independent card verifier checked on EVERY page (Morning, Day, Evening, dim/revealed Night, Yesterday)
        // verifying exact slot order, fold states, hero & detail scores, every displayed vital number & unit,
        // Last night in-bed line & asleep duration & overnight HR, Activity steps & "As of" time & details,
        // and Through the day exact point counts, latest values, and timestamps.
        func verifyAllCards(
            _ page: TodayPageSnapshot,
            label: String,
            expectedSlots: [String],
            expectedNightForcedOpen: Bool,
            directEntry: DashboardDay,
            directIntraday: DayIntraday,
            dayStart: WallMinute,
            dayEnd: WallMinute,
            expectedSteps: String,
            expectedAsleepMinutes: Int,
            expectedActivityInProgress: Bool,
            expectedActivityAsOf: String?
        ) throws {
            XCTAssertEqual(page.slots.map(\.key), expectedSlots, "\(label): exact ordered slot list must match")
            XCTAssertTrue(Set(page.slots.map(\.key)).isDisjoint(with: leftOutKeys), "\(label): no deferred slots allowed")

            let slotMap = Dictionary(uniqueKeysWithValues: page.slots.map { ($0.key, $0) })
            XCTAssertEqual(slotMap["hero"]?.foldable, false, "\(label): hero is never a FoldCard")
            XCTAssertEqual(slotMap["hero"]?.isOpen, true, "\(label): hero slot is open")
            XCTAssertEqual(slotMap["night"]?.foldable, !expectedNightForcedOpen, "\(label): night foldable rule")
            XCTAssertEqual(slotMap["night"]?.isOpen, expectedNightForcedOpen, "\(label): night default open state")
            for foldedKey in ["Readiness", "Sleep", "Activity", "vitals", "activity", "day"] {
                let s = try XCTUnwrap(slotMap[foldedKey], "\(label): missing slot \(foldedKey)")
                XCTAssertTrue(s.foldable, "\(label): \(foldedKey) must be foldable")
                XCTAssertFalse(s.isOpen, "\(label): \(foldedKey) starts folded")
                XCTAssertEqual(s.title, CardFolding.title(foldedKey), "\(label): \(foldedKey) title")
                XCTAssertNotNil(s.foldedSpoken, "\(label): \(foldedKey) needs folded TalkBack text")
            }

            let expectedVitals = try expectedVitalRows(from: directEntry)

            // Hero card: all 3 scores, labels, points sheet, and exact vitals strip numbers & units.
            let h = try XCTUnwrap(page.hero, "\(label): hero must be present")
            XCTAssertEqual(h.scores.map(\.title), ["Readiness", "Sleep", "Activity"], "\(label): hero score titles")
            let rHero = try XCTUnwrap(h.scores.first(where: { $0.title == "Readiness" }))
            let sHero = try XCTUnwrap(h.scores.first(where: { $0.title == "Sleep" }))
            let aHero = try XCTUnwrap(h.scores.first(where: { $0.title == "Activity" }))
            XCTAssertEqual(rHero.score, directEntry.scores.readiness.score, "\(label): hero Readiness score")
            XCTAssertEqual(sHero.score, directEntry.scores.sleep.score, "\(label): hero Sleep score")
            XCTAssertEqual(aHero.score, directEntry.scores.activity.score, "\(label): hero Activity score")
            XCTAssertEqual(rHero.displayValue, String(directEntry.scores.readiness.score!), "\(label): hero Readiness display")
            XCTAssertEqual(sHero.displayValue, String(directEntry.scores.sleep.score!), "\(label): hero Sleep display")
            let expectedActivityHeroDisplay = expectedActivityInProgress
                ? expectedSteps
                : String(directEntry.scores.activity.score!)
            XCTAssertEqual(aHero.displayValue, expectedActivityHeroDisplay, "\(label): hero Activity display")
            XCTAssertEqual(aHero.stepsSoFarText, expectedActivityInProgress ? expectedSteps : nil, "\(label): hero Activity stepsSoFarText")
            XCTAssertEqual(aHero.inProgress, expectedActivityInProgress, "\(label): hero Activity inProgress")
            XCTAssertTrue(rHero.spokenLabel.contains("Readiness") && !rHero.spokenLabel.contains("Sleep") && !rHero.spokenLabel.contains("Activity"))
            XCTAssertTrue(sHero.spokenLabel.contains("Sleep"))
            XCTAssertTrue(aHero.spokenLabel.contains("Activity"))
            let lp = try XCTUnwrap(h.leadPoints, "\(label): hero leadPoints")
            XCTAssertEqual(lp.title, "Readiness")
            XCTAssertEqual(lp.score, directEntry.scores.readiness.score)
            XCTAssertFalse(lp.rows.isEmpty)
            XCTAssertEqual(lp.totalLine, "\(directEntry.scores.readiness.score!) of 100 points")
            XCTAssertEqual(lp.footer, AndroidExplainers.footer)
            XCTAssertEqual(h.vitalsStrip.map(\.kind), ["restingHR", "hrv", "temperature", "spo2"], "\(label): hero vitals strip")
            for (stripRow, exp) in zip(h.vitalsStrip, expectedVitals.prefix(4)) {
                XCTAssertEqual(stripRow.valueText, exp.value, "\(label): hero vitalsStrip[\(exp.kind)] displayed value")
                XCTAssertEqual(stripRow.unitText, exp.unit, "\(label): hero vitalsStrip[\(exp.kind)] unit")
            }

            // All 3 score detail cards: exact scores, band labels, folded summaries, contributors.
            for (title, expectedScore, expectInProgress) in [
                ("Readiness", directEntry.scores.readiness.score, false),
                ("Sleep", directEntry.scores.sleep.score, false),
                ("Activity", directEntry.scores.activity.score, expectedActivityInProgress),
            ] {
                let card = try XCTUnwrap(page.scoreCards[title], "\(label): scoreCards[\(title)] missing")
                let expectedLabel = expectInProgress ? "In progress" : Wording.band(try XCTUnwrap(expectedScore)).rawValue
                XCTAssertEqual(card.title, title, "\(label): \(title) card title")
                XCTAssertEqual(card.score, expectedScore, "\(label): \(title) detail score must match RingHistory")
                XCTAssertEqual(card.inProgress, expectInProgress, "\(label): \(title) detail inProgress")
                XCTAssertEqual(card.label, expectedLabel, "\(label): \(title) band label")
                XCTAssertFalse(card.insight.isEmpty, "\(label): \(title) insight non-empty")
                XCTAssertFalse(card.shownContributors.isEmpty, "\(label): \(title) contributors non-empty")
                XCTAssertEqual(
                    slotMap[title]?.foldedSummary,
                    CardFolding.scoreSummary(score: expectedScore, label: expectedLabel, inProgress: expectInProgress),
                    "\(label): \(title) folded summary"
                )
            }

            // Last night card: exact in-bed line, asleep duration, stages, hypnogram spans & spoken, overnight HR + 14-day avg.
            let ln = try XCTUnwrap(page.lastNight, "\(label): lastNight missing")
            let directNight = try XCTUnwrap(directEntry.night, "\(label): direct night")
            XCTAssertTrue(ln.hasNight, "\(label): lastNight.hasNight")
            XCTAssertEqual(ln.inBedLine, expectedInBed(directNight), "\(label): exact in-bed window & duration")
            XCTAssertEqual(ln.asleepText, Wording.duration(minutes: expectedAsleepMinutes), "\(label): asleep duration")
            XCTAssertEqual(ln.stages.map(\.stage), DashboardWording.stages, "\(label): sleep stage order")
            let nightHR = directIntraday.overnightHR(night: directNight)
            let lowestNightHR = try XCTUnwrap(DayIntraday.lowest(nightHR))
            let hyp = try XCTUnwrap(ln.hypnogram, "\(label): hypnogram")
            XCTAssertGreaterThanOrEqual(hyp.xTicks.count, 3)
            let domainLo = ([directNight.start, directNight.end] + nightHR.map(\.time)).min()!
            let directRawStages = directNight.stages.map(\.stage)
            let directStartsSec = directNight.stages.map { Double($0.start.minutes(since: domainLo)) * 60.0 }
            let directEndsSec = directNight.stages.map { s -> Double in
                let endM = s.start.adding(minutes: s.minutes) ?? s.start
                return Double(endM.minutes(since: domainLo)) * 60.0
            }
            let directDrawnIndices = SleepStagesState.drawnSpans(directRawStages)
            XCTAssertFalse(directDrawnIndices.isEmpty, "\(label): fixture night must have drawn sleep spans")
            XCTAssertEqual(hyp.spans.count, directDrawnIndices.count, "\(label): hypnogram span count")
            for (span, idx) in zip(hyp.spans, directDrawnIndices) {
                let expectedStartMin = directStartsSec[idx] / 60.0
                let expectedEndMin = SleepStagesState.drawnEnd(
                    idx,
                    stages: directRawStages,
                    starts: directStartsSec,
                    ends: directEndsSec
                ) / 60.0
                XCTAssertEqual(span.stage, directRawStages[idx], "\(label): hypnogram span[\(idx)] stage")
                XCTAssertEqual(span.startMinute, expectedStartMin, accuracy: 0.001, "\(label): hypnogram span[\(idx)] start")
                XCTAssertEqual(
                    span.drawnEndMinute - span.startMinute,
                    expectedEndMin - expectedStartMin,
                    accuracy: 0.001,
                    "\(label): hypnogram span[\(idx)] length"
                )
            }
            var directStageTotals: [String: Int] = [:]
            for s in directNight.stages where s.minutes > 0 {
                directStageTotals[s.stage, default: 0] += s.minutes
            }
            let expectedHypSpoken = "Asleep \(Wording.duration(minutes: expectedAsleepMinutes) ?? "–"). " +
                DashboardWording.stages.map { st in
                    "\(DashboardWording.stageLabel(st)) \(Wording.duration(minutes: max(0, directStageTotals[st] ?? 0)) ?? "–")"
                }.joined(separator: ", ")
            XCTAssertFalse(hyp.spokenSummary.isEmpty, "\(label): hypnogram spokenSummary non-empty")
            XCTAssertEqual(hyp.spokenSummary, expectedHypSpoken, "\(label): hypnogram spokenSummary")
            if let balance = ln.sleepBalance {
                XCTAssertFalse(balance.spokenSummary.isEmpty, "\(label): sleepBalance spokenSummary non-empty")
                if let picture = balance.picture {
                    XCTAssertFalse(picture.spokenSummary.isEmpty, "\(label): sleepBalance picture spokenSummary non-empty")
                }
            }
            let expectedLowestHRText = "Lowest \(Int(lowestNightHR.value.rounded()))\u{00A0}bpm at \(hhmm(lowestNightHR.time))"
            XCTAssertEqual(
                ln.overnightHR.valueText,
                expectedLowestHRText,
                "\(label): lowest overnight HR value & time"
            )
            XCTAssertFalse(ln.overnightHR.points.isEmpty)
            XCTAssertNotNil(ln.overnightHR.usualMean)
            XCTAssertFalse(ln.overnightHR.spokenSummary.isEmpty, "\(label): overnightHR spokenSummary non-empty")
            XCTAssertTrue(ln.overnightHR.spokenSummary.contains(expectedLowestHRText), "\(label): overnightHR spokenSummary contains lowest HR")
            XCTAssertTrue(ln.overnightHR.spokenSummary.contains("14-day average"), "\(label): overnightHR 14-day average")

            // Readings (Vitals) card: all 5 vitals with exact displayed numbers, units, and labels.
            let vt = try XCTUnwrap(page.vitals, "\(label): Readings (vitals) card missing")
            XCTAssertFalse(vt.allMissing, "\(label): vitals must not be allMissing")
            XCTAssertEqual(vt.rows.map(\.kind), expectedVitals.map(\.kind), "\(label): vitals row order")
            for (row, exp) in zip(vt.rows, expectedVitals) {
                XCTAssertEqual(row.label, exp.label, "\(label): vital \(exp.kind) label")
                XCTAssertEqual(row.valueText, exp.value, "\(label): vital \(exp.kind) displayed number")
                XCTAssertEqual(row.unitText, exp.unit, "\(label): vital \(exp.kind) displayed unit")
                XCTAssertTrue(row.spoken.contains(exp.value), "\(label): vital \(exp.kind) spoken contains displayed value")
            }

            // Activity card: exact steps, "As of" read time, details line, and hourly chart ticks.
            let act = try XCTUnwrap(page.activity, "\(label): activity card missing")
            XCTAssertTrue(act.hasSteps, "\(label): activity.hasSteps")
            XCTAssertEqual(act.stepsText, expectedSteps, "\(label): activity.stepsText")
            XCTAssertEqual(act.asOfLine, expectedActivityAsOf, "\(label): exact Activity steps read time")
            XCTAssertEqual(
                act.detailsLine,
                UnitFormatting.activityDetails(
                    distanceM: directEntry.scores.metrics.distanceM,
                    kcal: directIntraday.kcal,
                    activeHours: directEntry.scores.metrics.activeHours,
                    system: .metric
                ),
                "\(label): exact Activity details line"
            )
            let hc = try XCTUnwrap(act.hourlyChart, "\(label): hourlyChart")
            XCTAssertEqual(hc.xTicks.map(\.position), [0.0, 6.0, 12.0, 18.0])
            let directHourly = try XCTUnwrap(directIntraday.stepsHourly, "\(label): direct hourly steps")
            var expectedHourlySpoken = DashboardWording.busiestHour(directHourly)
            if expectedActivityAsOf != nil, let nowHour = hc.nowHour,
               DashboardWording.unsyncedSpan(readHour: 13.5, nowHour: nowHour) != nil {
                expectedHourlySpoken += ". " + DashboardWording.notSyncedSince("13:30")
            }
            XCTAssertFalse(hc.spokenSummary.isEmpty, "\(label): hourlyChart spokenSummary non-empty")
            XCTAssertEqual(hc.spokenSummary, expectedHourlySpoken, "\(label): hourlyChart spokenSummary")

            // Through the day card: all 3 daytime series with exact counts, latest values, clocks, and spoken summaries.
            let dayStress = directIntraday.stress.filter { $0.time >= dayStart && $0.time < dayEnd }
            let dayHrv = directIntraday.hrv.filter { $0.time >= dayStart && $0.time < dayEnd }
            let dayTemp = directIntraday.temp.filter { $0.time >= dayStart && $0.time < dayEnd }
            let lastStress = try XCTUnwrap(dayStress.last)
            let lastHrv = try XCTUnwrap(dayHrv.last)
            let lastTemp = try XCTUnwrap(dayTemp.last)
            let ttd = try XCTUnwrap(page.throughTheDay, "\(label): throughTheDay missing")
            XCTAssertEqual(ttd.series.map(\.title), ["Stress", "HRV", "Skin temperature"], "\(label): throughTheDay series")
            XCTAssertEqual(ttd.series[0].points.count, dayStress.count, "\(label): Stress point count")
            XCTAssertEqual(ttd.series[1].points.count, dayHrv.count, "\(label): HRV point count")
            XCTAssertEqual(ttd.series[2].points.count, dayTemp.count, "\(label): Skin temp point count")
            XCTAssertEqual(ttd.series[0].latestText, "latest \(Int(lastStress.value.rounded()))", "\(label): Stress latest value")
            XCTAssertEqual(ttd.series[0].points.last?.clock, hhmm(lastStress.time), "\(label): Stress latest clock")
            XCTAssertFalse(ttd.series[0].spokenSummary.isEmpty, "\(label): Stress spokenSummary non-empty")
            XCTAssertEqual(
                ttd.series[0].spokenSummary,
                DashboardWording.rangeSummary(dayStress.map(\.value), unit: "", decimals: 0),
                "\(label): Stress spokenSummary"
            )
            XCTAssertEqual(ttd.series[1].latestText, "latest \(Int(lastHrv.value.rounded()))\u{00A0}ms", "\(label): HRV latest value")
            XCTAssertEqual(ttd.series[1].points.last?.clock, hhmm(lastHrv.time), "\(label): HRV latest clock")
            XCTAssertFalse(ttd.series[1].spokenSummary.isEmpty, "\(label): HRV spokenSummary non-empty")
            XCTAssertEqual(
                ttd.series[1].spokenSummary,
                DashboardWording.rangeSummary(dayHrv.map(\.value), unit: "ms", decimals: 0),
                "\(label): HRV spokenSummary"
            )
            XCTAssertEqual(ttd.series[2].latestText, String(format: "latest %.1f\u{00A0}°C", lastTemp.value), "\(label): Skin temp latest value")
            XCTAssertEqual(ttd.series[2].points.last?.clock, hhmm(lastTemp.time), "\(label): Skin temp latest clock")
            XCTAssertFalse(ttd.series[2].spokenSummary.isEmpty, "\(label): Skin temp spokenSummary non-empty")
            XCTAssertEqual(
                ttd.series[2].spokenSummary,
                DashboardWording.rangeSummary(dayTemp.map(\.value), unit: "°C", decimals: 1),
                "\(label): Skin temp spokenSummary"
            )

            // Explainers (10 kinds) and wellness footer.
            XCTAssertEqual(page.explainers.count, AndroidExplainers.Kind.allCases.count, "\(label): explainers count")
            XCTAssertEqual(AndroidExplainers.Kind.allCases.count, 10)
            XCTAssertEqual(page.availableDays.count, 30, "\(label): 30 available days")
            XCTAssertFalse(page.footerLines.isEmpty, "\(label): footerLines")
        }

        // 1. Morning (08:30): Good morning, hero open, night open & NOT foldable, verified against directToday.
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 30, timeZoneID: "America/Chicago")
        let morningEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: morningUnix,
            momentNowUnixSeconds: morningUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        )
        let morning = try XCTUnwrap(morningEnv.data)
        XCTAssertNil(morning.emptyState)
        XCTAssertEqual(morning.todayIso, "2026-11-16")
        XCTAssertEqual(morning.selectedIso, "2026-11-16")
        XCTAssertEqual(morning.selectedLongDay, DashboardWording.longDay("2026-11-16"))
        XCTAssertTrue(morning.use24HourClock)
        XCTAssertFalse(morning.sqliteVersion.isEmpty)
        XCTAssertEqual(morning.moment, "morning")
        XCTAssertEqual(morning.headerTitle, "Good morning")
        XCTAssertEqual(morning.momentSymbol, "sunrise")
        XCTAssertEqual(morning.momentGlow, "morning")
        XCTAssertFalse(morning.nightPageDefault)
        XCTAssertFalse(morning.heroFolds)
        XCTAssertEqual(morning.activity?.hourlyChart?.nowHour ?? -1, 8.5, accuracy: 0.05)
        try verifyAllCards(
            morning, label: "Morning",
            expectedSlots: expectedMorningSlots,
            expectedNightForcedOpen: true,
            directEntry: directToday,
            directIntraday: directTodayIntraday,
            dayStart: todayStart,
            dayEnd: todayEnd,
            expectedSteps: expectedStepsToday,
            expectedAsleepMinutes: directAsleepMinutes,
            expectedActivityInProgress: true,
            expectedActivityAsOf: "As of 13:30"
        )

        // 2. Day (14:00): This afternoon, stepsNow first with exact steps & active hours & ribbon, hero folds.
        let dayUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 14, minute: 0, timeZoneID: "America/Chicago")
        let dayEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: dayUnix,
            momentNowUnixSeconds: dayUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        )
        let day = try XCTUnwrap(dayEnv.data)
        XCTAssertEqual(day.moment, "day")
        XCTAssertEqual(day.headerTitle, "This afternoon")
        XCTAssertEqual(day.momentSymbol, "sun.max")
        XCTAssertTrue(day.heroFolds)
        XCTAssertEqual(day.morningFoldLine, "Readiness \(directToday.scores.readiness.score!) · Sleep \(directToday.scores.sleep.score!)")
        try verifyAllCards(
            day, label: "Day",
            expectedSlots: expectedDaySlots,
            expectedNightForcedOpen: false,
            directEntry: directToday,
            directIntraday: directTodayIntraday,
            dayStart: todayStart,
            dayEnd: todayEnd,
            expectedSteps: expectedStepsToday,
            expectedAsleepMinutes: directAsleepMinutes,
            expectedActivityInProgress: true,
            expectedActivityAsOf: "As of 13:30"
        )

        // Exact Steps so far verification (Codex's 999,999 steps mutation fails immediately!).
        let stepsNow = try XCTUnwrap(day.stepsNow)
        XCTAssertEqual(stepsNow.title, TodayMoment.stepsNowTitle)
        XCTAssertTrue(stepsNow.hasReadToday)
        XCTAssertEqual(stepsNow.stepsValue, expectedStepsToday)
        XCTAssertEqual(stepsNow.activeHoursText, String(expectedActiveHoursToday))
        XCTAssertEqual(stepsNow.activeHoursLabel, TodayMoment.hoursLabel(expectedActiveHoursToday))
        XCTAssertEqual(stepsNow.readLine, "Steps read at 13:30")
        let ribbon = try XCTUnwrap(stepsNow.ribbon)
        XCTAssertEqual(ribbon.axisLabels.map(\.position), [6.0, 10.0, 14.0, 18.0, 22.0])
        XCTAssertFalse(ribbon.todayPoints.isEmpty)
        XCTAssertFalse(ribbon.usualPoints.isEmpty)
        XCTAssertFalse(ribbon.spokenSummary.isEmpty, "Day steps ribbon spokenSummary must be non-empty")
        XCTAssertTrue(day.snapshotGeneration > morning.snapshotGeneration)

        // 3. Evening (19:30): This evening, verified against directToday (including Your day, Tonight, Battery).
        let eveningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 19, minute: 30, timeZoneID: "America/Chicago")
        let eveningEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: eveningUnix,
            momentNowUnixSeconds: eveningUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        )
        let evening = try XCTUnwrap(eveningEnv.data)
        XCTAssertEqual(evening.moment, "evening")
        XCTAssertEqual(evening.headerTitle, "This evening")
        XCTAssertEqual(evening.momentSymbol, "sunset")
        XCTAssertTrue(evening.heroFolds)
        XCTAssertEqual(evening.morningFoldLine, "Readiness \(directToday.scores.readiness.score!) · Sleep \(directToday.scores.sleep.score!)")
        try verifyAllCards(
            evening, label: "Evening",
            expectedSlots: expectedEveningSlots,
            expectedNightForcedOpen: false,
            directEntry: directToday,
            directIntraday: directTodayIntraday,
            dayStart: todayStart,
            dayEnd: todayEnd,
            expectedSteps: expectedStepsToday,
            expectedAsleepMinutes: directAsleepMinutes,
            expectedActivityInProgress: true,
            expectedActivityAsOf: "As of 13:30"
        )
        func verifyYourDay(_ yourDay: TodayYourDayPayload, label: String) {
            XCTAssertTrue(yourDay.hasReadToday, "\(label): yourDay.hasReadToday")
            XCTAssertEqual(yourDay.title, TodayMoment.yourDayTitle, "\(label): yourDay.title")
            XCTAssertEqual(yourDay.stepsValue, expectedStepsToday, "\(label): yourDay.stepsValue")
            XCTAssertEqual(yourDay.stepsUnit, "steps", "\(label): yourDay.stepsUnit")
            XCTAssertNil(yourDay.emptyLine, "\(label): yourDay.emptyLine")
            XCTAssertEqual(yourDay.activeHoursText, String(expectedActiveHoursToday), "\(label): yourDay.activeHoursText")
            XCTAssertEqual(yourDay.activeHoursLabel, TodayMoment.hoursLabel(expectedActiveHoursToday), "\(label): yourDay.activeHoursLabel")
            XCTAssertTrue(yourDay.activityInProgress, "\(label): yourDay.activityInProgress")
            XCTAssertEqual(yourDay.activityValue, "…", "\(label): yourDay.activityValue")
            XCTAssertEqual(yourDay.activityLabel, "Activity, in progress", "\(label): yourDay.activityLabel")
        }

        verifyYourDay(try XCTUnwrap(evening.yourDay), label: "Evening")
        let eveningTonight = try XCTUnwrap(evening.tonight)
        XCTAssertTrue(eveningTonight.bedWindow.hasSuffix("– 07:30"), "Evening tonight window must end at wake 07:30: \(eveningTonight.bedWindow)")
        XCTAssertTrue(eveningTonight.caption.contains("Ring tab > Settings"), "Part 4a restores Settings pointer: \(eveningTonight.caption)")
        let eveningBattery = try XCTUnwrap(evening.tonightBattery)
        let chicagoTZ = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let eveningNowWall = try XCTUnwrap(WallMinute(instant: Date(timeIntervalSince1970: Double(eveningUnix)), timeZone: chicagoTZ))
        let directEveningBattery = try history.batteryOverview(through: todayDay, now: eveningNowWall)
        let expectedEveningBatteryLine = try XCTUnwrap(TodayMoment.batteryLine(
            percent: directEveningBattery.lastPercent,
            hoursLeft: directEveningBattery.projection.hoursLeft,
            minutesSinceReading: directEveningBattery.lastReadingTime.map { eveningNowWall.minutes(since: $0) },
            minutesToWake: TodayMoment.minutesUntil(7 * 60 + 30, from: 19 * 60 + 30)
        ))
        XCTAssertEqual(eveningBattery.line, expectedEveningBatteryLine, "Evening battery line must match history.batteryOverview")
        XCTAssertTrue(evening.snapshotGeneration > day.snapshotGeneration)

        // 4. Night (01:00 on 2026-11-16): dim night page and revealed-card values verified against directToday.
        let nightUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 1, minute: 0, timeZoneID: "America/Chicago")
        let nightEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nightUnix,
            momentNowUnixSeconds: nightUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        )
        let night = try XCTUnwrap(nightEnv.data)
        XCTAssertEqual(night.moment, "night")
        XCTAssertTrue(night.nightPageDefault)
        XCTAssertTrue(night.heroFolds)
        XCTAssertEqual(night.nightPage?.title, TodayMoment.nightTitle)
        XCTAssertEqual(night.nightPage?.line, TodayMoment.nightLine)
        XCTAssertEqual(night.nightPage?.wakeLine, "07:30")
        XCTAssertEqual(night.nightPage?.showNumbersLabel, TodayMoment.showNumbers)
        XCTAssertEqual(night.backToNightLabel, TodayMoment.backToNight)
        XCTAssertEqual(night.morningFoldLine, "Readiness \(directToday.scores.readiness.score!) · Sleep \(directToday.scores.sleep.score!)")
        try verifyAllCards(
            night, label: "Revealed Night",
            expectedSlots: expectedEveningSlots,
            expectedNightForcedOpen: false,
            directEntry: directToday,
            directIntraday: directTodayIntraday,
            dayStart: todayStart,
            dayEnd: todayEnd,
            expectedSteps: expectedStepsToday,
            expectedAsleepMinutes: directAsleepMinutes,
            expectedActivityInProgress: true,
            expectedActivityAsOf: "As of 13:30"
        )
        verifyYourDay(try XCTUnwrap(night.yourDay), label: "Revealed Night")
        XCTAssertEqual(night.tonight?.bedWindow, eveningTonight.bedWindow)
        let nightNowWall = try XCTUnwrap(WallMinute(instant: Date(timeIntervalSince1970: Double(nightUnix)), timeZone: chicagoTZ))
        let directNightBattery = try history.batteryOverview(through: todayDay, now: nightNowWall)
        let expectedNightBatteryLine = try XCTUnwrap(TodayMoment.batteryLine(
            percent: directNightBattery.lastPercent,
            hoursLeft: directNightBattery.projection.hoursLeft,
            minutesSinceReading: directNightBattery.lastReadingTime.map { nightNowWall.minutes(since: $0) },
            minutesToWake: TodayMoment.minutesUntil(7 * 60 + 30, from: 1 * 60 + 0)
        ))
        XCTAssertEqual(night.tonightBattery?.line, expectedNightBatteryLine, "Revealed Night battery line must match history.batteryOverview")
        XCTAssertEqual(night.nightPage?.batteryLine, expectedNightBatteryLine, "Dim Night battery line must match history.batteryOverview")
        XCTAssertTrue(night.snapshotGeneration > evening.snapshotGeneration)

        // 5. Past day ("2026-11-15"): fixed order, no moment, canJumpToToday = true, verified against directYesterday.
        let pastEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "2026-11-15",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: dayUnix,
            momentNowUnixSeconds: dayUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        )
        let past = try XCTUnwrap(pastEnv.data)
        XCTAssertNil(past.moment)
        XCTAssertFalse(past.isToday)
        XCTAssertTrue(past.canJumpToToday)
        XCTAssertEqual(past.headerTitle, "Yesterday")
        XCTAssertEqual(past.selectedLongDay, DashboardWording.longDay("2026-11-15"))
        try verifyAllCards(
            past, label: "Yesterday (2026-11-15)",
            expectedSlots: expectedPastSlots,
            expectedNightForcedOpen: false,
            directEntry: directYesterday,
            directIntraday: directYesterdayIntraday,
            dayStart: yStart,
            dayEnd: yEnd,
            expectedSteps: try XCTUnwrap(Wording.steps(directYesterdaySteps)),
            expectedAsleepMinutes: directYesterdayAsleep,
            expectedActivityInProgress: false,
            expectedActivityAsOf: nil
        )

        // Point 4 (hold empty sleep need = "none"): at 00:15 with wake 07:30, the 30-day DB has a
        // ~430 min sleep need (bedtime ~00:20 -> night starts ~00:50 -> 00:15 is "evening").
        // When `holdEmptyNeed == true` (mirroring iPhone `momentNeedDay == today` with `momentNeed == nil`),
        // Swift holds "none" (8h default -> bedtime 23:30 -> night starts 00:00 -> 00:15 stays "night")!
        let earlyAfterMidnightUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 0, minute: 15, timeZoneID: "America/Chicago")
        let unheldNeedPage = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: earlyAfterMidnightUnix, momentNowUnixSeconds: earlyAfterMidnightUnix,
            heldNeedMinutes: nil, holdEmptyNeed: false,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(unheldNeedPage.moment, "evening", "With live ~430 min sleep need, 00:15 is still evening")
        XCTAssertNotNil(unheldNeedPage.momentSleepNeedMinutes)

        let heldEmptyNeedPage = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: earlyAfterMidnightUnix, momentNowUnixSeconds: earlyAfterMidnightUnix,
            heldNeedMinutes: nil, holdEmptyNeed: true,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(heldEmptyNeedPage.moment, "night", "Point 4: holdEmptyNeed must keep 'none' (8h default -> night at 00:15) even after a sleep need arrives")
        XCTAssertNil(heldEmptyNeedPage.momentSleepNeedMinutes)
    }

    func testYourDayBeforeFirstReadSingularStepAndFinalizedEveningActivity() throws {
        let dbPath = tempDir.appendingPathComponent("your-day-edges.db").path
        let history = try RingHistory(path: dbPath)
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let bed = try XCTUnwrap(day.midnight.adding(minutes: -60))
        let wake = try XCTUnwrap(bed.adding(minutes: 420))
        _ = try history.database.upsertSleep([
            RingStore.SleepSession(start: bed, end: wake, stages: [
                RingStore.SleepStage(start: bed, stage: "light", minutes: 240),
                RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 240)), stage: "deep", minutes: 90),
                RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 330)), stage: "rem", minutes: 90),
            ])
        ])
        _ = try history.database.upsertSeries(kind: "steps", rows: [
            SeriesPoint(ts: try XCTUnwrap(day.midnight.adding(minutes: 9 * 60)), value: 1)
        ])

        let eveningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 19, minute: 30, timeZoneID: "America/Chicago")

        // 1. Addition B: Before today's first step read, keep the dash and explanation sentence AND
        // ALWAYS show the MomentPair ("hours with movement" with "–" when unknown + Activity), as
        // MomentCards.swift:250-281 does on iPhone!
        let emptyStepsDb = tempDir.appendingPathComponent("your-day-empty-steps.db").path
        let emptyStepsHistory = try RingHistory(path: emptyStepsDb)
        _ = try emptyStepsHistory.database.upsertSleep([
            RingStore.SleepSession(start: bed, end: wake, stages: [
                RingStore.SleepStage(start: bed, stage: "light", minutes: 240),
                RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 240)), stage: "deep", minutes: 90),
                RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 330)), stage: "rem", minutes: 90),
            ])
        ])
        let unreadUnknownHours = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: emptyStepsDb, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: eveningUnix, momentNowUnixSeconds: eveningUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let unreadYourDay = try XCTUnwrap(unreadUnknownHours.yourDay)
        XCTAssertFalse(unreadYourDay.hasReadToday)
        XCTAssertEqual(unreadYourDay.stepsValue, "–")
        XCTAssertNil(unreadYourDay.stepsUnit)
        XCTAssertEqual(unreadYourDay.emptyLine, TodayMoment.noStepsYet)
        XCTAssertNil(unreadYourDay.paceLine)
        XCTAssertEqual(unreadYourDay.activeHoursText, "–", "Addition B: unknown active hours shows '–' before first read")
        XCTAssertEqual(unreadYourDay.activeHoursLabel, "hours with movement")
        XCTAssertTrue(unreadYourDay.activityInProgress)
        XCTAssertEqual(unreadYourDay.activityValue, "…")
        XCTAssertEqual(unreadYourDay.activityLabel, "Activity, in progress")

        // 2. Read at 19:00 with exactly 1 step: singular "step", Activity in progress ("…").
        let store = try AndroidStateStore(storageDir: tempDir.path)
        let readAt19 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 19, minute: 0, timeZoneID: "America/Chicago")
        try store.update { s in
            s.syncLog = PhoneSyncLog(
                lastGoodSync: Date(timeIntervalSince1970: Double(readAt19)),
                lastFullSync: Date(timeIntervalSince1970: Double(readAt19)),
                stepsReadAt: Date(timeIntervalSince1970: Double(readAt19)),
                yesterdaysStepsReadAt: nil
            )
        }
        let oneStepPage = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: eveningUnix, momentNowUnixSeconds: eveningUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let oneStep = try XCTUnwrap(oneStepPage.yourDay)
        XCTAssertTrue(oneStep.hasReadToday)
        XCTAssertEqual(oneStep.stepsValue, "1")
        XCTAssertEqual(oneStep.stepsUnit, "step")
        XCTAssertEqual(oneStep.activeHoursText, "0")
        XCTAssertEqual(oneStep.activeHoursLabel, "hours with movement")
        XCTAssertTrue(oneStep.activityInProgress)
        XCTAssertEqual(oneStep.activityValue, "…")
        XCTAssertEqual(oneStep.activityLabel, "Activity, in progress")

        // 2b. One active hour (>= 250 steps in a single hour): plural "steps", singular "1 hour with movement".
        _ = try history.database.upsertSeries(kind: "steps", rows: [
            SeriesPoint(ts: try XCTUnwrap(day.midnight.adding(minutes: 9 * 60)), value: 300)
        ])
        let oneActiveHourPage = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: eveningUnix, momentNowUnixSeconds: eveningUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let oneActiveHour = try XCTUnwrap(oneActiveHourPage.yourDay)
        XCTAssertEqual(oneActiveHour.stepsValue, "300")
        XCTAssertEqual(oneActiveHour.stepsUnit, "steps")
        XCTAssertEqual(oneActiveHour.activeHoursText, "1")
        XCTAssertEqual(oneActiveHour.activeHoursLabel, "hour with movement")

        // 3. Read after 21:00 (21:15): Activity is finalized (no longer "…" / in progress).
        let readAt2115 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 15, timeZoneID: "America/Chicago")
        let evening2130 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 30, timeZoneID: "America/Chicago")
        try store.update { s in
            s.syncLog.stepsReadAt = Date(timeIntervalSince1970: Double(readAt2115))
        }
        let finalEvening = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: evening2130, momentNowUnixSeconds: evening2130,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let finalYourDay = try XCTUnwrap(finalEvening.yourDay)
        XCTAssertFalse(finalYourDay.activityInProgress)
        XCTAssertEqual(finalYourDay.activityLabel, "Activity")
        XCTAssertNotEqual(finalYourDay.activityValue, "…")
    }

    func testCorrectedSleepTimesMatchIPhoneScoresAndExposeReadOnlyRecordedNotice() throws {
        let dbPath = tempDir.appendingPathComponent("sample-corrected-sleep.db").path
        let seeded = SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16")
        XCTAssertTrue(seeded.ok)

        let targetDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let baseHistory = try RingHistory(path: dbPath)
        let recorded = try XCTUnwrap(baseHistory.recordedNight(for: targetDay))
        let uncorrectedDay = try baseHistory.dashboardDay(for: targetDay)

        // Cut 2 hours off the start of the night (simulating ring starting sleep too early).
        let cutStart = try XCTUnwrap(recorded.start.adding(minutes: 120))
        var times = SleepTimes()
        times[targetDay] = SleepCorrection(start: cutStart, end: nil)
        let sleepTimesURL = tempDir.appendingPathComponent(SleepTimes.fileName)
        try times.write(to: sleepTimesURL)

        // Direct iPhone RingHistory ground truth with sleepTimes applied.
        let expectedHistory = try RingHistory(path: dbPath)
        expectedHistory.sleepTimes = times
        let expectedDay = try expectedHistory.dashboardDay(for: targetDay)

        // Sanity check: cutting 2 hours of sleep actually changes the Sleep score!
        XCTAssertNotEqual(uncorrectedDay.scores.sleep.score, expectedDay.scores.sleep.score)

        // Verify TodayPageBuilder matches iPhone corrected scores and shows read-only recorded times notice.
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")
        let todayEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "2026-11-16",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: morningUnix,
            momentNowUnixSeconds: morningUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: true
        )
        let page = try XCTUnwrap(todayEnv.data)
        XCTAssertEqual(page.scoreCards["Sleep"]?.score, expectedDay.scores.sleep.score)
        XCTAssertEqual(page.scoreCards["Readiness"]?.score, expectedDay.scores.readiness.score)
        XCTAssertEqual(page.scoreCards["Activity"]?.score, expectedDay.scores.activity.score)

        let expectedNotice = SleepTimesWording.corrected(
            from: try XCTUnwrap(WallClock.shown(recorded.start.iso)),
            to: try XCTUnwrap(WallClock.shown(recorded.end.iso))
        )
        XCTAssertEqual(page.lastNight?.correctedLine, expectedNotice)

        // Verify EngineBridge.dayScores also applies sleep-times.json identically.
        let dayScoresEnv = EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        let scores = try XCTUnwrap(dayScoresEnv.data)
        XCTAssertEqual(scores.sleep, expectedDay.scores.sleep.score)
        XCTAssertEqual(scores.readiness, expectedDay.scores.readiness.score)

        // Damaged sleep-times.json must NOT crash; falls back safely to the ring's uncorrected times.
        try Data("{corrupt".utf8).write(to: sleepTimesURL)
        let fallbackEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "2026-11-16",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: morningUnix,
            momentNowUnixSeconds: morningUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: true
        )
        let fallback = try XCTUnwrap(fallbackEnv.data)
        XCTAssertEqual(fallback.scoreCards["Sleep"]?.score, uncorrectedDay.scores.sleep.score)
        XCTAssertNil(fallback.lastNight?.correctedLine)
    }

    func testAllEmptyErrorStatesAndDaySelectionFallbacksProduceNoMadeUpNumbers() throws {
        let nowUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        // 1. No ring yet, empty DB (footer lines present!).
        let emptyDb = tempDir.appendingPathComponent("empty-no-ring.db").path
        let noRing = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: emptyDb,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(noRing.emptyState, "no_ring")
        XCTAssertEqual(noRing.emptyActionLabel, FirstSetup.haveRing)
        XCTAssertNil(noRing.hero)
        XCTAssertTrue(noRing.slots.isEmpty)
        XCTAssertFalse(noRing.footerLines.isEmpty, "Empty pages must include the footer disclaimer")

        // 2. Ring saved, no data yet (footer lines present!).
        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.savePinnedRing(RingPin(address: RingAddress(text: "00:FF:00:FF:00:FF"), peripheralID: UUID()), phoneBindingTag: "tag-1", ringName: "R09")
        let noDataYet = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: emptyDb,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(noDataYet.emptyState, "no_data_yet")
        XCTAssertFalse(noDataYet.emptySpinning)
        XCTAssertNil(noDataYet.hero)
        XCTAssertFalse(noDataYet.footerLines.isEmpty)

        // 3. Calibrating (< 3 nights) -> honest calibrating pill & vitals calibrating banner.
        let calDb = tempDir.appendingPathComponent("calibrating.db").path
        let calHistory = try RingHistory(path: calDb)
        let d1 = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let bed = try XCTUnwrap(d1.midnight.adding(minutes: -60))
        let wake = try XCTUnwrap(bed.adding(minutes: 420))
        _ = try calHistory.database.upsertSleep([
            RingStore.SleepSession(start: bed, end: wake, stages: [
                RingStore.SleepStage(start: bed, stage: "light", minutes: 240),
                RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 240)), stage: "deep", minutes: 90),
                RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 330)), stage: "rem", minutes: 90),
            ])
        ])
        _ = try calHistory.database.upsertSeries(kind: "hr", rows: [
            SeriesPoint(ts: try XCTUnwrap(d1.midnight.adding(minutes: 60)), value: 55),
            SeriesPoint(ts: try XCTUnwrap(d1.midnight.adding(minutes: 120)), value: 53),
            SeriesPoint(ts: try XCTUnwrap(d1.midnight.adding(minutes: 180)), value: 54),
        ])
        let calibrating = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: calDb,
            dayISO: "2026-11-16",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertNil(calibrating.emptyState)
        XCTAssertNotNil(calibrating.hero?.calibratingShort)
        XCTAssertTrue(calibrating.vitals?.allCalibrating == true)
        XCTAssertNotNil(calibrating.vitals?.calibratingBanner)

        // 4a. Point 3: Requesting a future day (2026-11-17 when today is 2026-11-16) or an unlisted day
        // falls back to today (2026-11-16) via DayNavigation.selection and never appends invalid days!
        let futureReq = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: calDb, dayISO: "2026-11-17", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix, momentNowUnixSeconds: nowUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(futureReq.selectedIso, "2026-11-16")
        XCTAssertFalse(futureReq.availableDays.contains { $0.iso == "2026-11-17" })

        let unlistedReq = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: calDb, dayISO: "2026-10-01", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix, momentNowUnixSeconds: nowUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(unlistedReq.selectedIso, "2026-11-16")
        XCTAssertFalse(unlistedReq.availableDays.contains { $0.iso == "2026-10-01" })

        // 4b. Day without data in an existing populated DB (today is now 2026-11-17, no data on 2026-11-17).
        let nov17Unix = try unixSeconds(year: 2026, month: 11, day: 17, hour: 9, minute: 0, timeZoneID: "America/Chicago")
        let dayWithoutData = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: calDb,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nov17Unix,
            momentNowUnixSeconds: nov17Unix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertNil(dayWithoutData.emptyState)
        XCTAssertEqual(dayWithoutData.selectedIso, "2026-11-17")
        XCTAssertFalse(dayWithoutData.hasData)
        XCTAssertNil(dayWithoutData.scoreCards["Readiness"]?.score)
        XCTAssertNil(dayWithoutData.scoreCards["Sleep"]?.score)
        XCTAssertFalse(dayWithoutData.lastNight?.hasNight ?? true)
        XCTAssertTrue(dayWithoutData.vitals?.allMissing ?? false)
        XCTAssertFalse(dayWithoutData.activity?.hasSteps ?? true)
        XCTAssertFalse(dayWithoutData.footerLines.isEmpty)

        // 5. Data from a newer version (PRAGMA user_version = 99).
        let newerDb = tempDir.appendingPathComponent("newer-version.db").path
        let newerHistory = try RingHistory(path: newerDb)
        try newerHistory.database.connection.execute("PRAGMA user_version = 99")
        let newer = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: newerDb,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(newer.emptyState, "newer_version")
        XCTAssertFalse(newer.emptySpinning)
        XCTAssertTrue(newer.emptyMessage?.contains("newer version") == true)
        XCTAssertFalse(newer.footerLines.isEmpty)

        // 6. Database can't be opened (directory path).
        let cannotOpen = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: tempDir.path,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(cannotOpen.emptyState, "cannot_open_data")
        XCTAssertFalse(cannotOpen.emptySpinning)
        XCTAssertNil(cannotOpen.hero)
        XCTAssertFalse(cannotOpen.footerLines.isEmpty)
    }

    func testHeldSleepNeedKeepsMomentBoundaryAcrossSyncChanges() throws {
        // Seed 14 nights of 9 h sleep so sleep balance computes a ~540-minute sleep need (bedtime 22:30 -> night at 23:00).
        let dbPath = tempDir.appendingPathComponent("held-need.db").path
        let history = try RingHistory(path: dbPath)
        let endDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        try history.database.connection.transaction {
            for offset in 0..<14 {
                guard let day = endDay.adding(days: -(13 - offset)) else { continue }
                let bed = try XCTUnwrap(day.midnight.adding(minutes: -120)) // 22:00
                let wake = try XCTUnwrap(bed.adding(minutes: 540))         // 07:00 (9 h)
                _ = try history.database.upsertSleep([
                    RingStore.SleepSession(start: bed, end: wake, stages: [
                        RingStore.SleepStage(start: bed, stage: "light", minutes: 300),
                        RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 300)), stage: "deep", minutes: 120),
                        RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 420)), stage: "rem", minutes: 120),
                    ])
                ])
            }
        }
        let store = try AndroidStateStore(storageDir: tempDir.path)
        try store.update { $0.wakeMinute = 7 * 60 + 30 } // 07:30 wake

        // At 23:30:
        // - With heldNeedMinutes = 480 (8 h -> bedtime 23:30 -> night at 00:00): still Evening!
        // - With heldNeedMinutes = nil (re-read on Today appearance -> 9 h need -> bedtime 22:30 -> night at 23:00): Night!
        let at2330 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 23, minute: 30, timeZoneID: "America/Chicago")

        let held = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: at2330, momentNowUnixSeconds: at2330, heldNeedMinutes: 480,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(held.moment, "evening")
        XCTAssertFalse(held.nightPageDefault)
        XCTAssertEqual(held.momentSleepNeedMinutes, 480)

        let fresh = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: at2330, momentNowUnixSeconds: at2330, heldNeedMinutes: nil,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(fresh.moment, "night")
        XCTAssertTrue(fresh.nightPageDefault)
        XCTAssertEqual(fresh.momentSleepNeedMinutes, 540)
    }

    func testReadingsCalibrationBannerJudgesByBaselineMeansNotCurrentDayValues() throws {
        // 6 prior nights with resting HR = 56 bpm -> restingHR has a 14-day mean, even when today has ONLY stress.
        let dbPath = tempDir.appendingPathComponent("calibration-means.db").path
        let history = try RingHistory(path: dbPath)
        let today = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        try history.database.connection.transaction {
            for back in 1...6 {
                guard let d = today.adding(days: -back) else { continue }
                let bed = try XCTUnwrap(d.midnight.adding(minutes: -60))
                let wake = try XCTUnwrap(bed.adding(minutes: 420))
                _ = try history.database.upsertSleep([
                    RingStore.SleepSession(start: bed, end: wake, stages: [
                        RingStore.SleepStage(start: bed, stage: "light", minutes: 420)
                    ])
                ])
                _ = try history.database.upsertSeries(kind: "hr", rows: [
                    SeriesPoint(ts: try XCTUnwrap(d.midnight.adding(minutes: 120)), value: 56),
                    SeriesPoint(ts: try XCTUnwrap(d.midnight.adding(minutes: 180)), value: 56),
                ])
            }
            // Today has ONLY a stress reading (no sleep/RHR yet).
            _ = try history.database.upsertSeries(kind: "stress", rows: [
                SeriesPoint(ts: try XCTUnwrap(today.midnight.adding(minutes: 10 * 60)), value: 42)
            ])
        }
        let nowUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 10, minute: 30, timeZoneID: "America/Chicago")
        let page = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix, momentNowUnixSeconds: nowUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let vitals = try XCTUnwrap(page.vitals)
        XCTAssertFalse(vitals.allMissing)
        XCTAssertFalse(vitals.allCalibrating, "An existing restingHR 14-day mean must prevent the general calibrating banner")
        XCTAssertNil(vitals.calibratingBanner)
    }

    func testZeroSdBaselineHasMinimumWidthAndNextMidnightSampleExcluded() throws {
        // Point 22: 7 identical nights (raw SD == 0) must still produce a real usual band (min SD = 0.0001),
        // and a sample at exact next midnight (2026-11-17T00:00) must NOT appear in 2026-11-16's Through the day.
        let dbPath = tempDir.appendingPathComponent("zero-sd-midnight.db").path
        let history = try RingHistory(path: dbPath)
        let today = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let tomorrow = try XCTUnwrap(RingDay(iso: "2026-11-17"))
        try history.database.connection.transaction {
            for back in 1...7 {
                guard let d = today.adding(days: -back) else { continue }
                let bed = try XCTUnwrap(d.midnight.adding(minutes: -60))
                let wake = try XCTUnwrap(bed.adding(minutes: 420))
                _ = try history.database.upsertSleep([
                    RingStore.SleepSession(start: bed, end: wake, stages: [
                        RingStore.SleepStage(start: bed, stage: "light", minutes: 420)
                    ])
                ])
                _ = try history.database.upsertSeries(kind: "hr", rows: [
                    SeriesPoint(ts: try XCTUnwrap(d.midnight.adding(minutes: 120)), value: 55),
                    SeriesPoint(ts: try XCTUnwrap(d.midnight.adding(minutes: 180)), value: 55),
                ])
            }
            // Today: RHR = 58 (3 bpm above identical 55 bpm baseline -> should be notable / above usual!).
            let bed = try XCTUnwrap(today.midnight.adding(minutes: -60))
            let wake = try XCTUnwrap(bed.adding(minutes: 420))
            _ = try history.database.upsertSleep([
                RingStore.SleepSession(start: bed, end: wake, stages: [
                    RingStore.SleepStage(start: bed, stage: "light", minutes: 420)
                ])
            ])
            _ = try history.database.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: try XCTUnwrap(today.midnight.adding(minutes: 120)), value: 58),
                SeriesPoint(ts: try XCTUnwrap(today.midnight.adding(minutes: 180)), value: 58),
            ])
            // Stress at 14:00 today AND exact next midnight 2026-11-17T00:00.
            _ = try history.database.upsertSeries(kind: "stress", rows: [
                SeriesPoint(ts: try XCTUnwrap(today.midnight.adding(minutes: 14 * 60)), value: 40),
                SeriesPoint(ts: tomorrow.midnight, value: 95),
            ])
        }

        let nowUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 15, minute: 0, timeZoneID: "America/Chicago")
        let page = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix, momentNowUnixSeconds: nowUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)

        // Verify zero-SD baseline still flagged +3 bpm above usual (not dropped as nil band).
        let rhrRow = try XCTUnwrap(page.vitals?.rows.first(where: { $0.kind == "restingHR" }))
        XCTAssertFalse(rhrRow.isCalibrating)
        XCTAssertEqual(rhrRow.tone, "notable", "Zero-SD baseline must use min SD 0.0001 so +3 bpm is outside the band")
        XCTAssertEqual(rhrRow.arrowDirection, "up")

        // Verify exact next midnight sample (95) was excluded from 2026-11-16's Through the day!
        let stressSeries = try XCTUnwrap(page.throughTheDay?.series.first(where: { $0.title == "Stress" }))
        XCTAssertEqual(stressSeries.points.count, 1)
        XCTAssertEqual(stressSeries.points[0].y, 40, accuracy: 0.001)
        XCTAssertTrue(stressSeries.latestText.contains("40"))
        XCTAssertFalse(stressSeries.latestText.contains("95"))
    }

    func testAndroidWordingHasNoIPhoneOrUnavailableSettingsReferences() async throws {
        // Point 14 / C6 + Point 5 + Addition D: every Android wording override, paired candidate note,
        // and generated bedtime/shortUsual string must avoid iPhone-only terms ("iPhone", "Control Center"),
        // phone-specific Settings paths for Bluetooth-off, and unavailable Part 4 "Ring tab > Settings".
        XCTAssertEqual(
            AndroidWording.bluetoothOff,
            "Bluetooth is off. Turn it on in Quick Settings or in Android's Settings."
        )
        let allProblems: [SyncProblem] = [
            .bluetoothOff, .bluetoothNotAllowed, .anotherRingPaired,
            .ringNotRecognised, .noRingChosen, .notFound, .partial,
            .interrupted, .cannotOpenData, .dataFromNewerVersion
        ]
        for problem in allProblems {
            let text = try XCTUnwrap(AndroidWording.syncProblemText(for: problem))
            XCTAssertFalse(text.contains("iPhone"), "\(problem) must not mention iPhone: \(text)")
            XCTAssertFalse(text.contains("Control Center"), "\(problem) must not mention Control Center: \(text)")
            XCTAssertFalse(text.contains("Ring tab > Settings"), "\(problem) must not mention unavailable Settings: \(text)")
        }

        // Point 5: candidateNote routes through AndroidWording ("Paired to this phone", never "iPhone").
        XCTAssertEqual(AndroidWording.candidateNote(paired: true, chosen: nil), "Paired to this phone")
        XCTAssertEqual(AndroidWording.candidateNote(paired: true, chosen: true), "Paired to this phone · the ring you chose before")
        XCTAssertEqual(AndroidWording.candidateNote(paired: true, chosen: false), "Paired to this phone · may not be the ring you chose before")
        XCTAssertEqual(AndroidWording.candidateNote(paired: false, chosen: true), "The ring you chose before")
        XCTAssertNil(AndroidWording.candidateNote(paired: false, chosen: nil))

        // Live bonded R09 candidate through AndroidSyncController.startSearch must show "Paired to this phone".
        let bondedDir = tempDir.appendingPathComponent("bonded-wording-check", isDirectory: true)
        try FileManager.default.createDirectory(at: bondedDir, withIntermediateDirectories: true)
        let bondedID = UUID()
        let bondedRadio = DummyIdleRadio(heldDevices: [
            RadioHeldDevice(peripheralID: bondedID, name: "R09 Bonded", isConnected: false, isBonded: true)
        ])
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let bondedCtrl = try AndroidSyncController(
            storageDir: bondedDir.path,
            dbPath: bondedDir.appendingPathComponent("ring.db").path,
            timeZone: tz,
            radio: bondedRadio,
            searchDuration: .milliseconds(30)
        )
        _ = bondedCtrl.startSearch(timeZone: tz)
        await bondedCtrl.waitForIdle()
        let bondedCandidate = try XCTUnwrap(bondedCtrl.statusSnapshot().candidates.first(where: { $0.peripheralID == bondedID.uuidString }))
        XCTAssertTrue(bondedCandidate.pairedToThisPhone)
        XCTAssertEqual(bondedCandidate.subtitle, "Paired to this phone")
        XCTAssertFalse(bondedCandidate.subtitle?.contains("iPhone") == true)

        let tapLine = AndroidWording.tapYourRing(.standard)
        XCTAssertFalse(tapLine.contains("iPhone"), "tapYourRing must say phone, not iPhone: \(tapLine)")
        XCTAssertTrue(tapLine.contains("this phone's"))

        // Short usual sleep (< 7h, 14 nights of 6h) triggers both tonightBedtime caption and shortUsualHint.
        let dbPath = tempDir.appendingPathComponent("short-usual-wording.db").path
        let history = try RingHistory(path: dbPath)
        let endDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        try history.database.connection.transaction {
            for offset in 0..<14 {
                guard let d = endDay.adding(days: -(13 - offset)) else { continue }
                let bed = try XCTUnwrap(d.midnight.adding(minutes: 60))   // 01:00
                let wake = try XCTUnwrap(bed.adding(minutes: 360))       // 07:00 (6 h)
                _ = try history.database.upsertSleep([
                    RingStore.SleepSession(start: bed, end: wake, stages: [
                        RingStore.SleepStage(start: bed, stage: "light", minutes: 360)
                    ])
                ])
            }
        }
        let eveningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 19, minute: 30, timeZoneID: "America/Chicago")
        let page = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: eveningUnix, momentNowUnixSeconds: eveningUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let shortHint = try XCTUnwrap(page.lastNight?.sleepBalance?.shortUsualHint)
        XCTAssertTrue(shortHint.contains("Ring tab > Settings"), "Part 4a restores Settings pointer in shortUsualHint: \(shortHint)")
        if let bt = page.lastNight?.tonightBedtime {
            XCTAssertTrue(bt.caption.contains("Ring tab > Settings"), "Part 4a restores Settings pointer in tonightBedtime: \(bt.caption)")
        }
        if let tonight = page.tonight {
            XCTAssertTrue(tonight.caption.contains("Ring tab > Settings"), "Part 4a restores Settings pointer in tonight: \(tonight.caption)")
        }
    }

    func testCardFoldTogglePersistsAtomicallyAcrossFreshStateReload() throws {
        let dbPath = tempDir.appendingPathComponent("sample-fold.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        let t1 = try XCTUnwrap(TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "Readiness").data)
        XCTAssertTrue(t1.isOpen)
        XCTAssertEqual(t1.openCards, ["Readiness"])

        let t2 = try XCTUnwrap(TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "vitals").data)
        XCTAssertTrue(t2.isOpen)
        XCTAssertEqual(t2.openCards, ["Readiness", "vitals"])

        let freshStore = try AndroidStateStore(storageDir: tempDir.path)
        XCTAssertEqual(freshStore.state.openCards, "Readiness,vitals")

        let page = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: morningUnix,
            momentNowUnixSeconds: morningUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(page.slots.first(where: { $0.key == "Readiness" })?.isOpen, true)
        XCTAssertEqual(page.slots.first(where: { $0.key == "vitals" })?.isOpen, true)
        XCTAssertEqual(page.slots.first(where: { $0.key == "Sleep" })?.isOpen, false)

        let t3 = try XCTUnwrap(TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "Readiness").data)
        XCTAssertFalse(t3.isOpen)
        XCTAssertEqual(t3.openCards, ["vitals"])
    }

    func testMidnightRolloverAndTimeZoneChangeUpdateTodayAndMoment() throws {
        let dbPath = tempDir.appendingPathComponent("sample-clock.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-17").ok)

        let instantUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 23, minute: 30, timeZoneID: "UTC")

        let chicago = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: instantUnix, momentNowUnixSeconds: instantUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(chicago.todayIso, "2026-11-16")
        XCTAssertEqual(chicago.moment, "day")

        let kolkata = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "Asia/Kolkata",
            nowUnixSeconds: instantUnix, momentNowUnixSeconds: instantUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(kolkata.todayIso, "2026-11-17")
        XCTAssertEqual(kolkata.moment, "night")
        XCTAssertTrue(kolkata.nightPageDefault)

        let beforeMidnight = try unixSeconds(year: 2026, month: 11, day: 16, hour: 23, minute: 55, timeZoneID: "America/Chicago")
        let afterMidnight = try unixSeconds(year: 2026, month: 11, day: 17, hour: 0, minute: 5, timeZoneID: "America/Chicago")
        let pBefore = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: beforeMidnight, momentNowUnixSeconds: beforeMidnight,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let pAfter = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: afterMidnight, momentNowUnixSeconds: afterMidnight,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(pBefore.todayIso, "2026-11-16")
        XCTAssertEqual(pAfter.todayIso, "2026-11-17")
    }

    func testActivityLineNamesTheMinutesOfRaisedHeartRate() throws {
        // Made-up readings from 08:00 to 09:00, four of them high: 40 minutes when read every 10,
        // none when read every 30. Today (`soFar: true`) names the time of the last reading
        // ("by 09:00"); an earlier day (`soFar: false`) omits it.
        for (gap, todayMinutes, earlierMinutes) in [
            (10, "Heart rate raised for 40\u{00A0}m by 09:00, high for 40\u{00A0}m of it. ",
             "Heart rate raised for 40\u{00A0}m, high for 40\u{00A0}m of it. "),
            (30, nil, nil),
        ] {
            let dbPath = tempDir.appendingPathComponent("raised-\(gap).db").path
            let history = try RingHistory(path: dbPath)
            let start = try XCTUnwrap(RingDay(iso: "2026-11-16")?.midnight.adding(minutes: 480))
            try history.database.connection.transaction {
                _ = try history.database.upsertSteps([
                    RingStore.StepRow(start: start, steps: 3000, calories: 9000, distance: 2100)
                ])
                _ = try history.database.upsertSeries(kind: "hr", rows: [72, 72, 150, 150, 150, 150, 72].enumerated().map {
                    SeriesPoint(ts: try XCTUnwrap(start.adding(minutes: $0 * gap)), value: $1)
                })
            }
            let todayNow = try unixSeconds(year: 2026, month: 11, day: 16, hour: 12, minute: 0, timeZoneID: "America/Chicago")
            let todayPage = try XCTUnwrap(TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
                nowUnixSeconds: todayNow, momentNowUnixSeconds: todayNow,
                use24HourClock: true, useImperialUnits: false, alwaysOpen: false
            ).data)
            // Today: names the last reading's time ("by 09:00") via `DailyTargetWording.line(..., soFar: true)`.
            let todayLine = try XCTUnwrap(todayPage.activity?.targetLine)
            XCTAssertTrue(todayLine.hasPrefix((todayMinutes ?? "") + DailyTargetWording.noTargetLine), todayLine)
            XCTAssertEqual(todayLine.contains("Heart rate raised"), todayMinutes != nil, todayLine)
            XCTAssertEqual(todayLine.contains("by 09:00"), todayMinutes != nil, todayLine)

            // Earlier day (looking back at 2026-11-16 on 2026-11-17): omits "by 09:00" (`soFar: false`).
            let nextDayNow = try unixSeconds(year: 2026, month: 11, day: 17, hour: 12, minute: 0, timeZoneID: "America/Chicago")
            let earlierPage = try XCTUnwrap(TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
                nowUnixSeconds: nextDayNow, momentNowUnixSeconds: nextDayNow,
                use24HourClock: true, useImperialUnits: false, alwaysOpen: false
            ).data)
            let earlierLine = try XCTUnwrap(earlierPage.activity?.targetLine)
            XCTAssertTrue(earlierLine.hasPrefix((earlierMinutes ?? "") + DailyTargetWording.noTargetLine), earlierLine)
            XCTAssertEqual(earlierLine.contains("Heart rate raised"), earlierMinutes != nil, earlierLine)
            XCTAssertFalse(earlierLine.contains("by 09:00"), "Earlier day must not name 'by 09:00': \(earlierLine)")
        }
    }

    func testActivityStaysInProgressFromPageReadWhenNewerPost21SyncFinishesMidRead() throws {
        // Activity stays "In progress" by the read that the page came from (`PageData.stepsAsOf`),
        // NOT by a newer 21:05 sync that lands after the page's DB read began.
        let subDir = tempDir.appendingPathComponent("pagedata-today", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let dbPath = subDir.appendingPathComponent("sample-pagedata-today.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)

        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let read1800 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 18, minute: 0, timeZoneID: "America/Chicago"
        )))
        let read2105 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 21, minute: 5, timeZoneID: "America/Chicago"
        )))
        let now2110 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 10, timeZoneID: "America/Chicago")

        // Verify PageData.stepsAsOf(in:) matches PageData.stepsAsOf for current zone and explicit zone.
        XCTAssertEqual(PageData(version: 1, stepsReadAt: read1800).stepsAsOf(in: tz), "2026-11-16T18:00")
        XCTAssertEqual(PageData(version: 2, stepsReadAt: read2105).stepsAsOf(in: tz), "2026-11-16T21:05")
        XCTAssertEqual(
            PageData(version: 1, stepsReadAt: read1800).stepsAsOf(in: .current),
            PageData(version: 1, stepsReadAt: read1800).stepsAsOf
        )

        let controller = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            now: { read1800 }
        )
        try controller.stateStore.update { s in
            s.phoneHasData = true
            s.syncLog = PhoneSyncLog(
                lastGoodSync: read1800,
                lastFullSync: read1800,
                stepsReadAt: read1800,
                yesterdaysStepsReadAt: read1800
            )
        }

        // Simulate a newer 21:05 sync finishing right after the DB read returns on every retry:
        // attempt 0 reads 18:00 (then sync bumps to 18:01), attempt 1 reads 18:01 (then bumps to 18:02),
        // attempt 2 reads 18:02 (then the post-21:00 sync at 21:05 commits!). The page built from
        // attempt 2's 18:02 read MUST stay "In progress" and "As of 18:02", never jumping to 21:05!
        let read1801 = read1800.addingTimeInterval(60)
        let read1802 = read1800.addingTimeInterval(120)
        let pageFromOldRead = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: subDir.path,
            dbPath: dbPath,
            dayISO: "2026-11-16",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: now2110,
            momentNowUnixSeconds: now2110,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: true,
            liveController: controller,
            afterHistoryRead: { attempt in
                let nextRead: Date = (attempt == 0) ? read1801 : (attempt == 1 ? read1802 : read2105)
                _ = try? controller.stateStore.update { s in
                    s.syncLog.stepsReadAt = nextRead
                }
                controller.bumpDataGenerationForTests()
            }
        ).data)

        let heroActivity = try XCTUnwrap(pageFromOldRead.hero?.scores.first(where: { $0.title == "Activity" }))
        XCTAssertTrue(heroActivity.inProgress, "Old page read must keep Activity hero in progress even after a 21:05 sync lands")
        XCTAssertEqual(heroActivity.band, "In progress")
        let oldActivityCard = try XCTUnwrap(pageFromOldRead.scoreCards["Activity"])
        XCTAssertTrue(oldActivityCard.inProgress)
        XCTAssertEqual(oldActivityCard.label, "In progress")
        XCTAssertEqual(pageFromOldRead.yourDay?.activityInProgress, true)
        XCTAssertEqual(pageFromOldRead.activity?.asOfLine, "As of 18:02")

        // Once a fresh page read starts AFTER the 21:05 sync, Activity becomes final ("As of 21:05").
        let pageFromNewRead = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: subDir.path,
            dbPath: dbPath,
            dayISO: "2026-11-16",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: now2110,
            momentNowUnixSeconds: now2110,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: true,
            liveController: controller
        ).data)
        let finalHeroActivity = try XCTUnwrap(pageFromNewRead.hero?.scores.first(where: { $0.title == "Activity" }))
        XCTAssertFalse(finalHeroActivity.inProgress)
        XCTAssertNotEqual(finalHeroActivity.band, "In progress")
        let finalActivityCard = try XCTUnwrap(pageFromNewRead.scoreCards["Activity"])
        XCTAssertFalse(finalActivityCard.inProgress)
        XCTAssertNotEqual(finalActivityCard.label, "In progress")
        XCTAssertEqual(pageFromNewRead.yourDay?.activityInProgress, false)
        XCTAssertEqual(pageFromNewRead.activity?.asOfLine, "As of 21:05")
    }

    func test12HourClockAndImperialUnitsFormatThroughSwiftOnly() throws {
        let dbPath = tempDir.appendingPathComponent("sample-units.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        let page = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningUnix, momentNowUnixSeconds: morningUnix,
            use24HourClock: false, useImperialUnits: true, alwaysOpen: true
        ).data)

        XCTAssertFalse(page.use24HourClock)
        let tempVital = try XCTUnwrap(page.vitals?.rows.first(where: { $0.kind == "temperature" }))
        XCTAssertEqual(tempVital.unitText, "°F")
        XCTAssertTrue(page.activity?.detailsLine?.contains(" mi") == true, "Expected imperial miles in \(String(describing: page.activity?.detailsLine))")
        let inBed = try XCTUnwrap(page.lastNight?.inBedLine)
        XCTAssertTrue(inBed.contains("AM") || inBed.contains("PM"), "Expected 12-hour clock in \(inBed)")
    }

    #if DEBUG
    /// Waits for `controller` (in pretend-ring mode) to reach a matching status snapshot during an
    /// active sync, failing cleanly if the sync ends early or times out.
    private func waitForSyncCondition(
        controller: AndroidSyncController,
        timeout: Duration = .seconds(15),
        predicate: @escaping @Sendable (SyncStatusSnapshot) -> Bool,
        action: @escaping @Sendable () -> Void
    ) async -> SyncStatusSnapshot? {
        final class WaitBox: @unchecked Sendable {
            private let lock = NSLock()
            private var matched: SyncStatusSnapshot?
            private var done = false
            private var cont: CheckedContinuation<SyncStatusSnapshot?, Never>?

            func setContinuation(_ c: CheckedContinuation<SyncStatusSnapshot?, Never>) {
                lock.withLock {
                    if done {
                        c.resume(returning: matched)
                    } else {
                        cont = c
                    }
                }
            }

            func resolve(_ snap: SyncStatusSnapshot?) {
                let c: CheckedContinuation<SyncStatusSnapshot?, Never>? = lock.withLock {
                    guard !done else { return nil }
                    done = true
                    matched = snap
                    let out = cont
                    cont = nil
                    return out
                }
                c?.resume(returning: snap)
            }
        }
        let box = WaitBox()
        controller.setStateObserver { status in
            if predicate(status) {
                box.resolve(status)
            } else if !status.isSyncing && status.syncProblemCode != nil {
                box.resolve(nil)
            }
        }
        action()
        let result = await withCheckedContinuation { (c: CheckedContinuation<SyncStatusSnapshot?, Never>) in
            box.setContinuation(c)
            Task {
                try? await Task.sleep(for: timeout)
                box.resolve(nil)
            }
        }
        controller.setStateObserver(nil)
        return result
    }

    /// Finds and returns the real working pretend ring's peripheral ID via `startSearch` (never random UUIDs).
    private func findWorkingPretendRingID(
        controller: AndroidSyncController,
        timeZone: TimeZone
    ) async throws -> UUID {
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.resetPretendRing()
        _ = controller.startSearch(timeZone: timeZone)
        await controller.waitForIdle()
        let works = try XCTUnwrap(controller.statusSnapshot().candidates.first(where: { $0.displayName.contains("(works)") }))
        return try XCTUnwrap(UUID(uuidString: works.peripheralID))
    }

    func testInFlightSyncPublishesEarlyStepsAndReadTimeTogetherAndRequiresLiveWalReader() async throws {
        // Point 5 (C1) + Point 7 (live WAL reader mutation):
        // During a real working pretend-ring sync at 14:00:
        // 1. At `showsTodayEarly` while `isSyncing == true`, `Steps so far` and `Activity` agree on both
        //    steps and read time ("Steps read at 14:00").
        // 2. While the sync continues to a later stage (holding the `showsTodayEarly` WAL snapshot and
        //    refusing idle `sleep-times.json` reloads), `liveController` reads the held WAL snapshot
        //    whereas bypassing `liveController.readTodayHistorySync` (`TodayPageBuilder.swift:172`)
        //    reads fresh disk state and diverges immediately!
        let dbPath = tempDir.appendingPathComponent("ring-early-steps.db").path
        let dummyRadio = DummyIdleRadio()
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixed1400 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 14, minute: 0, timeZoneID: "America/Chicago"
        )))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: dummyRadio,
            searchDuration: .milliseconds(30),
            now: { fixed1400 }
        )
        let chosenID = try await findWorkingPretendRingID(controller: controller, timeZone: tz)
        let nowSec = Int64(fixed1400.timeIntervalSince1970)
        let targetDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))

        // Slow pace so the real pretend-ring transfer stays in flight through both checks.
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        let earlyStatus = await waitForSyncCondition(
            controller: controller,
            predicate: { $0.isSyncing && $0.syncProblemCode == nil && $0.dataGeneration > 0 }
        ) {
            _ = controller.chooseRing(peripheralID: chosenID, confirmed: false, timeZone: tz)
        }
        XCTAssertNotNil(earlyStatus, "Expected showsTodayEarly during real pretend-ring transfer")

        let liveEarly = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertTrue(controller.statusSnapshot().isSyncing, "Sync must still be running after early read")
        XCTAssertNil(liveEarly.emptyState)
        XCTAssertTrue(liveEarly.showUpdating)
        let liveStepsNow = try XCTUnwrap(liveEarly.stepsNow)
        let liveActivity = try XCTUnwrap(liveEarly.activity)
        XCTAssertTrue(liveStepsNow.hasReadToday, "Early WAL snapshot must publish in-flight stepsReadAt together with steps")
        XCTAssertNotEqual(liveStepsNow.stepsValue, "–")
        XCTAssertEqual(liveStepsNow.stepsValue, liveActivity.stepsText, "Steps so far and Activity must agree during sync")
        XCTAssertEqual(liveStepsNow.readLine, "Steps read at 14:00")
        XCTAssertNotNil(liveActivity.asOfLine)

        // While sync is still paused/running on its held WAL snapshot, write a sleep-times.json correction
        // for the just-synced night. A live WAL reader read MUST stay on its held snapshot (uncorrected),
        // whereas bypassing `liveController.readTodayHistorySync` (`TodayPageBuilder.swift:172`) opens a
        // fresh standalone reader that sees the new disk correction and diverges!
        let diskHistory = try RingHistory(path: dbPath)
        let recordedNight = try XCTUnwrap(diskHistory.recordedNight(for: targetDay))
        var times = SleepTimes()
        times[targetDay] = SleepCorrection(start: try XCTUnwrap(recordedNight.start.adding(minutes: 120)), end: nil)
        try times.write(to: tempDir.appendingPathComponent(SleepTimes.fileName))

        let liveDuringTransfer = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: true,
            liveController: controller
        ).data)
        let standaloneDiskRead = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: true,
            liveController: nil
        ).data)
        XCTAssertTrue(controller.statusSnapshot().isSyncing, "Sync must still be running after WAL comparison")
        XCTAssertNil(controller.statusSnapshot().syncProblemCode)

        XCTAssertNil(
            liveDuringTransfer.lastNight?.correctedLine,
            "Held live WAL reader must not see new sleep-times.json while sync runs (bypassing liveController.readTodayHistorySync fails here!)"
        )
        XCTAssertNotNil(
            standaloneDiskRead.lastNight?.correctedLine,
            "Fresh standalone disk read sees the new sleep-times.json immediately"
        )
        XCTAssertNotEqual(
            liveDuringTransfer.scoreCards["Sleep"]?.score,
            standaloneDiskRead.scoreCards["Sleep"]?.score,
            "Held WAL snapshot reader and fresh disk read must differ while sync is active"
        )
        XCTAssertFalse(standaloneDiskRead.showUpdating)
        if let noLiveSteps = standaloneDiskRead.stepsNow {
            XCTAssertFalse(noLiveSteps.hasReadToday, "On-disk syncLog has no stepsReadAt yet before sync finishes")
            XCTAssertEqual(noLiveSteps.stepsValue, "–")
        }

        _ = controller.cancelSync()
        await controller.waitForIdle()
    }

    func testStoreCacheResetsOnEarlyPublicationAndSyncCompletion() async throws {
        // Point 7: Seed through 2026-11-14 (so BOTH 2026-11-15 and 2026-11-16 start empty), warm
        // `AndroidRingStore.dashboardCache` before a real working pretend-ring sync, then assert:
        // 1. Mid-sync after `showsTodayEarly`, 2026-11-16 reflects today's newly published readings
        //    while 2026-11-15 is still empty (fails if `dataChanged()` in `showStoredSoFar()` is removed).
        // 2. After sync completion, 2026-11-15 reflects the older-day readings downloaded after
        //    `showsTodayEarly` (fails if `dataChanged()` in `AndroidRingStore.sync` defer is removed).
        let dbPath = tempDir.appendingPathComponent("sample-cache-reset.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-14").ok)

        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixed1400 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 14, minute: 0, timeZoneID: "America/Chicago"
        )))
        let nowSec = Int64(fixed1400.timeIntervalSince1970)
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30),
            now: { fixed1400 }
        )

        // Warm `dashboardCache` before sync: both 2026-11-16 and 2026-11-15 start empty.
        let beforeToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertFalse(beforeToday.hasData, "2026-11-16 starts empty before sync")
        XCTAssertNil(beforeToday.scoreCards["Sleep"]?.score)

        let worksID = try await findWorkingPretendRingID(controller: controller, timeZone: tz)
        // Re-warm cache immediately before sync begins.
        _ = TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        )

        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        let earlyStatus = await waitForSyncCondition(
            controller: controller,
            predicate: { $0.isSyncing && $0.syncProblemCode == nil && $0.dataGeneration > 0 }
        ) {
            _ = controller.chooseRing(peripheralID: worksID, confirmed: false, timeZone: tz)
        }
        XCTAssertNotNil(earlyStatus, "Expected showsTodayEarly during working pretend-ring sync")

        // Read mid-sync right after `showsTodayEarly`: 2026-11-16 MUST now be populated (catches missing
        // `showStoredSoFar` cache reset!) while 2026-11-15's steps & Activity score have NOT been
        // downloaded yet in the mid-sync cache!
        let midToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        let midYesterday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-15", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertTrue(controller.statusSnapshot().isSyncing, "Sync must still be running at early read")
        XCTAssertTrue(midToday.hasData, "showStoredSoFar() cache reset must expose today's early data")
        XCTAssertNotNil(midToday.scoreCards["Sleep"]?.score, "Early sync must surface Sleep score after cache reset")
        XCTAssertEqual(midYesterday.activity?.hasSteps, false, "2026-11-15 steps are not downloaded yet at showsTodayEarly")
        XCTAssertNil(midYesterday.scoreCards["Activity"]?.score, "2026-11-15 Activity score is nil before second half of sync")

        // Let the sync run to completion (downloads older days' steps/HR/etc. including 2026-11-15).
        await controller.waitForIdle()
        let doneStatus = controller.statusSnapshot()
        XCTAssertFalse(doneStatus.isSyncing)
        XCTAssertNil(doneStatus.syncProblemCode, "Working pretend-ring sync must finish cleanly: \(String(describing: doneStatus.syncProblemText))")

        // Read 2026-11-15 after sync completes: MUST now have steps & Activity score (catches missing
        // end-of-sync `dataChanged()` at AndroidRingStore.swift:314!).
        let afterYesterday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-15", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertEqual(afterYesterday.activity?.hasSteps, true, "End-of-sync cache reset must expose newly synced 2026-11-15 steps")
        XCTAssertNotNil(afterYesterday.scoreCards["Activity"]?.score, "End-of-sync cache reset must expose 2026-11-15 Activity score")
    }

    func testCancelledSyncKeepsPriorReadTimeBeforeEarlyStepsAndKeepsNewReadTimeAfterEarlySteps() async throws {
        // Addition E: Verify Today's steps read time after a cancelled sync both BEFORE today's steps arrive
        // (keeps prior 13:00 read time) and AFTER `showsTodayEarly` publishes today's steps (keeps 14:00).
        let dbPath = tempDir.appendingPathComponent("sample-cancel-readtime.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)

        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let yesterdaySync = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 15, hour: 20, minute: 0, timeZoneID: "America/Chicago"
        )))
        let prior1300 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 13, minute: 0, timeZoneID: "America/Chicago"
        )))
        let sync1400 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 14, minute: 0, timeZoneID: "America/Chicago"
        )))
        let nowSec = Int64(sync1400.timeIntervalSince1970)

        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.update { s in
            s.phoneHasData = true
            // Keep lastFullSync on yesterday so the sync plans a multi-day pull where showsTodayEarly fires.
            s.syncLog = PhoneSyncLog(
                lastGoodSync: prior1300,
                lastFullSync: yesterdaySync,
                stepsReadAt: prior1300,
                yesterdaysStepsReadAt: yesterdaySync
            )
        }

        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30),
            now: { sync1400 }
        )
        let worksID = try await findWorkingPretendRingID(controller: controller, timeZone: tz)

        // 1. Cancel BEFORE today's steps arrive (right as Checking ring settings starts, dataGeneration == 0).
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        let preStepsStatus = await waitForSyncCondition(
            controller: controller,
            predicate: {
                $0.isSyncing && $0.syncProblemCode == nil && $0.dataGeneration == 0 &&
                    ($0.syncStageLabel?.contains("Checking") == true)
            }
        ) {
            _ = controller.chooseRing(peripheralID: worksID, confirmed: false, timeZone: tz)
        }
        XCTAssertNotNil(preStepsStatus, "Expected pre-steps Checking stage on working pretend ring")
        _ = controller.cancelSync()
        await controller.waitForIdle()

        let afterEarlyCancel = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertEqual(
            afterEarlyCancel.stepsNow?.readLine,
            "Steps read at 13:00",
            "Sync cancelled before today's steps arrived must keep the prior 13:00 read time"
        )

        // 2. Cancel AFTER today's steps arrive (`showsTodayEarly` advanced dataGeneration > 0).
        let genBefore = controller.statusSnapshot().dataGeneration
        let postStepsStatus = await waitForSyncCondition(
            controller: controller,
            predicate: { $0.isSyncing && $0.syncProblemCode == nil && $0.dataGeneration > genBefore }
        ) {
            _ = controller.startSync(timeZone: tz)
        }
        XCTAssertNotNil(postStepsStatus, "Expected showsTodayEarly on second sync")
        XCTAssertTrue(controller.statusSnapshot().isSyncing)
        _ = controller.cancelSync()
        await controller.waitForIdle()

        let afterLateCancel = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertEqual(
            afterLateCancel.stepsNow?.readLine,
            "Steps read at 14:00",
            "Sync cancelled after today's steps arrived must keep the new 14:00 read time"
        )
        // Round 3 follow-up: Verify the late cancel genuinely interrupted transfer before full completion.
        let lateCancelSnap = controller.statusSnapshot()
        XCTAssertNil(
            lateCancelSnap.lastSync,
            "Cancelled multi-day sync must not record a completed lastSync"
        )
        XCTAssertEqual(
            controller.todaySyncContext().syncLog.lastFullSync,
            yesterdaySync,
            "Cancelled multi-day sync must keep prior lastFullSync instead of advancing to full completion"
        )
    }

    func testReadinessNightsMatchesEngineNotAvailableDayCount() throws {
        // Round 2 follow-up: readinessNights reflects Readiness baseline nights, not availableDays.count.
        let dbPath = tempDir.appendingPathComponent("sample-nights.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 30, timeZoneID: "America/Chicago")

        let engineScores = try XCTUnwrap(EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago").data)
        let page = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        XCTAssertEqual(page.readinessNights, engineScores.nights)
        XCTAssertNotEqual(page.readinessNights, page.availableDays.count, "Sample history has more available days than Readiness baseline window")
    }

    func testSleepTimesNeverMutatedWhileSyncRunsAndReloadWhenIdle() async throws {
        // Point 18 + Point 6: Pin the REAL working pretend ring, wait until an active transfer stage
        // (`Checking` / `Reading` with positive fraction), write sleep-times.json, read Today, assert
        // sync is STILL running with no error after the read and sleepTimes was not mutated, then cancel
        // and verify the idle read picks up the correction.
        let dbPath = tempDir.appendingPathComponent("sample-sleeptimes-sync.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let targetDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let baseHistory = try RingHistory(path: dbPath)
        let recorded = try XCTUnwrap(baseHistory.recordedNight(for: targetDay))
        let uncorrectedScore = try baseHistory.dashboardDay(for: targetDay).scores.sleep.score

        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedMorning = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago"
        )))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30),
            now: { fixedMorning }
        )
        let worksID = try await findWorkingPretendRingID(controller: controller, timeZone: tz)
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        let transferStatus = await waitForSyncCondition(
            controller: controller,
            predicate: {
                $0.isSyncing && $0.syncProblemCode == nil &&
                    ($0.syncFraction ?? 0) > 0 &&
                    ($0.syncStageLabel?.contains("Checking") == true || $0.syncStageLabel?.contains("Reading") == true)
            }
        ) {
            _ = controller.chooseRing(peripheralID: worksID, confirmed: false, timeZone: tz)
        }
        XCTAssertNotNil(transferStatus, "Expected real pretend ring to reach active transfer stage")
        XCTAssertTrue(controller.statusSnapshot().isSyncing)

        // Write a sleep correction while the working transfer is actively running.
        let cutStart = try XCTUnwrap(recorded.start.adding(minutes: 120))
        var times = SleepTimes()
        times[targetDay] = SleepCorrection(start: cutStart, end: nil)
        let sleepTimesURL = tempDir.appendingPathComponent(SleepTimes.fileName)
        try times.write(to: sleepTimesURL)

        let nowSec = Int64(fixedMorning.timeIntervalSince1970)
        let duringSync = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: true,
            liveController: controller
        ).data)
        let statusAfterRead = controller.statusSnapshot()
        XCTAssertTrue(statusAfterRead.isSyncing, "Working transfer must STILL be running after the Today read")
        XCTAssertNil(statusAfterRead.syncProblemCode, "Working transfer must not have errored: \(String(describing: statusAfterRead.syncProblemText))")
        XCTAssertNil(duringSync.lastNight?.correctedLine, "Must not reload/mutate sleepTimes while a sync runs")
        XCTAssertEqual(duringSync.scoreCards["Sleep"]?.score, uncorrectedScore)

        _ = controller.cancelSync()
        await controller.waitForIdle()

        // Now idle: next Today read reloads sleep-times.json safely!
        let afterSync = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: true,
            liveController: controller
        ).data)
        XCTAssertNotNil(afterSync.lastNight?.correctedLine, "Idle read must pick up the new sleep-times.json")
        XCTAssertNotEqual(afterSync.scoreCards["Sleep"]?.score, uncorrectedScore)
    }

    func testThirtyDayTodayReadCachingAndLatencyBenchmark() async throws {
        // Point 7 + Point 6: Measure 30-day Today page read latency cold, cached, and DURING an active
        // transfer of the real working pretend ring (verified still syncing with no error after the read).
        let dbPath = tempDir.appendingPathComponent("sample-30day-bench.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30),
            now: { Date(timeIntervalSince1970: Double(nowSec)) }
        )

        func measureMs(_ block: () -> TodayPageSnapshot?) -> (ms: Double, snap: TodayPageSnapshot?) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let snap = block()
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            return (dt, snap)
        }

        let cold = measureMs {
            TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
                use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
                liveController: controller
            ).data
        }
        let cached = measureMs {
            TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
                use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
                liveController: controller
            ).data
        }
        let coldSnap = try XCTUnwrap(cold.snap)
        let cachedSnap = try XCTUnwrap(cached.snap)
        XCTAssertEqual(coldSnap.availableDays.count, 30)
        XCTAssertEqual(cachedSnap.scoreCards["Readiness"]?.score, coldSnap.scoreCards["Readiness"]?.score)

        // Pin the REAL working pretend ring and wait until it reaches an active transfer stage (`Reading` / `Checking`).
        let worksID = try await findWorkingPretendRingID(controller: controller, timeZone: tz)
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        let transferStatus = await waitForSyncCondition(
            controller: controller,
            predicate: {
                $0.isSyncing && $0.syncProblemCode == nil &&
                    ($0.syncFraction ?? 0) > 0 &&
                    ($0.syncStageLabel?.contains("Checking") == true || $0.syncStageLabel?.contains("Reading") == true)
            }
        ) {
            _ = controller.chooseRing(peripheralID: worksID, confirmed: false, timeZone: tz)
        }
        let stageBefore = try XCTUnwrap(transferStatus?.syncStageLabel, "Expected active transfer stage on real pretend ring")

        let duringSync = measureMs {
            TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
                use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
                liveController: controller
            ).data
        }
        let statusAfter = controller.statusSnapshot()
        XCTAssertTrue(statusAfter.isSyncing, "Real pretend-ring transfer must STILL be running after timed read")
        XCTAssertNil(statusAfter.syncProblemCode, "Real pretend-ring transfer must not fail: \(String(describing: statusAfter.syncProblemText))")

        let duringSnap = try XCTUnwrap(duringSync.snap)
        XCTAssertTrue(duringSnap.showUpdating)
        XCTAssertEqual(duringSnap.availableDays.count, 30)

        _ = controller.cancelSync()
        await controller.waitForIdle()

        print(String(
            format: "BENCHMARK_30DAY_TODAY: cold=%.2fms cached=%.2fms duringSync=%.2fms stage='%@'",
            cold.ms, cached.ms, duringSync.ms, stageBefore
        ))
    }

    func testFirstSyncRunningEmptyStateAndBodyDriftPayload() async throws {
        // 1. First sync running on an empty DB using the REAL working pretend ring -> preserves FirstSetup guidance + stage detail + footer.
        let emptySyncDb = tempDir.appendingPathComponent("ring-first-sync.db").path
        let dummyRadio = DummyIdleRadio()
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: emptySyncDb,
            timeZone: tz,
            radio: dummyRadio,
            searchDuration: .milliseconds(50)
        )
        let worksID = try await findWorkingPretendRingID(controller: controller, timeZone: tz)
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        let transferStatus = await waitForSyncCondition(
            controller: controller,
            predicate: {
                $0.isSyncing && $0.syncProblemCode == nil &&
                    $0.dataGeneration == 0 &&
                    ($0.syncStageLabel?.contains("Checking") == true)
            }
        ) {
            _ = controller.chooseRing(peripheralID: worksID, confirmed: false, timeZone: tz)
        }
        XCTAssertNotNil(transferStatus, "Expected active pre-data transfer stage on empty DB")
        XCTAssertTrue(controller.statusSnapshot().isSyncing)

        let nowUnix = Int64(Date().timeIntervalSince1970)
        let firstSync = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: emptySyncDb,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false,
            liveController: controller
        ).data)
        XCTAssertTrue(controller.statusSnapshot().isSyncing)
        XCTAssertNil(controller.statusSnapshot().syncProblemCode)
        XCTAssertEqual(firstSync.emptyState, "first_sync_running")
        XCTAssertTrue(firstSync.emptySpinning)
        XCTAssertTrue(
            firstSync.emptyMessage?.contains("Keep it close to the phone.") == true,
            "First sync must preserve 'Keep it close to the phone.' guidance: \(String(describing: firstSync.emptyMessage))"
        )
        XCTAssertFalse(firstSync.footerLines.isEmpty)
        XCTAssertNil(firstSync.hero)
        _ = controller.cancelSync()
        await controller.waitForIdle()

        // 2. BodyDrift: 25 steady baseline nights + 5 drifted nights -> full BodyDriftCard payload including doctor line!
        let driftDb = tempDir.appendingPathComponent("drift-test.db").path
        let driftHistory = try RingHistory(path: driftDb)
        let endDay = try XCTUnwrap(RingDay(iso: "2026-11-30"))
        try driftHistory.database.connection.transaction {
            for offset in 0..<35 {
                guard let day = endDay.adding(days: -(34 - offset)) else { continue }
                let midnight = day.midnight
                let isDriftNight = offset >= 30
                let bed = try XCTUnwrap(midnight.adding(minutes: -60))
                let wake = try XCTUnwrap(bed.adding(minutes: 420))
                _ = try driftHistory.database.upsertSleep([
                    RingStore.SleepSession(start: bed, end: wake, stages: [
                        RingStore.SleepStage(start: bed, stage: "light", minutes: 240),
                        RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 240)), stage: "deep", minutes: 90),
                        RingStore.SleepStage(start: try XCTUnwrap(bed.adding(minutes: 330)), stage: "rem", minutes: 90),
                    ])
                ])
                let rhr = isDriftNight ? 62.0 : 52.0
                let hrv = isDriftNight ? 30.0 : 50.0
                let temp = isDriftNight ? 36.8 : 36.2
                let hrRows = (1...5).compactMap { h in midnight.adding(minutes: h * 60).map { SeriesPoint(ts: $0, value: rhr) } }
                let hrvRows = (1...5).compactMap { h in midnight.adding(minutes: h * 60 + 10).map { SeriesPoint(ts: $0, value: hrv) } }
                let tempRows = (1...5).compactMap { h in midnight.adding(minutes: h * 60 + 15).map { SeriesPoint(ts: $0, value: temp) } }
                _ = try driftHistory.database.upsertSeries(kind: "hr", rows: hrRows)
                _ = try driftHistory.database.upsertSeries(kind: "hrv", rows: hrvRows)
                _ = try driftHistory.database.upsertSeries(kind: "temp", rows: tempRows)
            }
        }
        let driftUnix = try unixSeconds(year: 2026, month: 11, day: 30, hour: 9, minute: 0, timeZoneID: "America/Chicago")
        let driftPage = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: driftDb,
            dayISO: "2026-11-30",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: driftUnix,
            momentNowUnixSeconds: driftUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        let drift = try XCTUnwrap(driftPage.drift, "Expected BodyDrift payload after 5 drifted nights")
        XCTAssertEqual(drift.title, "Your last few nights")
        XCTAssertEqual(drift.whatChangedTitle, "What changed")
        XCTAssertEqual(drift.comparisonNote, "Compared with your own usual from the 4 weeks before. Not a medical device.")
        XCTAssertTrue(drift.headline.contains("5 nights"))
        XCTAssertNotNil(drift.doctorLine, "5+ drifted nights must include the doctor line")
        XCTAssertGreaterThanOrEqual(drift.signals.count, 2)
        XCTAssertTrue(driftPage.slots.contains { $0.key == "drift" })
    }
    #endif

    func testJNIBridgeTodayPageAndToggleFoldRejectEmbeddedNulAndPendingException() {
        let nulToday = TodayPageBuilder.build(
            storageDir: tempDir.path + "\u{0000}x",
            dbPath: tempDir.appendingPathComponent("a.db").path,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: 0,
            momentNowUnixSeconds: 0,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        )
        XCTAssertFalse(nulToday.ok)
        XCTAssertEqual(nulToday.error?.code, "invalid_path")

        let nulToggle = TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "Readiness\u{0000}")
        XCTAssertFalse(nulToggle.ok)
        XCTAssertEqual(nulToggle.error?.code, "invalid_path")

        var dispatched = false
        let pendingEnv = JNIBridgeEnv(
            exceptionCheck: { true },
            getStringLength: { _ in 0 },
            getStringChars: { _ in nil },
            releaseStringChars: { _, _ in },
            newString: { _, _ in nil }
        )
        XCTAssertNil(JNIBridgeCore.handleTodayPage(
            env: pendingEnv,
            storageDir: nil,
            dbPath: nil,
            dayIso: nil,
            timeZoneId: nil,
            nowUnixSeconds: 0,
            momentNowUnixSeconds: 0,
            heldNeedMinutes: nil,
            holdEmptyNeed: true,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ) { _, _, _, _, _, _, _, _, _, _, _, _, _, _ in
            dispatched = true
            return "{}"
        })
        XCTAssertNil(JNIBridgeCore.handleToggleCardFold(env: pendingEnv, storageDir: nil, cardKey: nil) { _, _ in
            dispatched = true
            return "{}"
        })
        XCTAssertFalse(dispatched, "Pending JNI exception must short-circuit before calling dispatch")
    }
}

private final class DummyIdleRadio: AndroidRadioTransport, @unchecked Sendable {
    private let heldDevices: [RadioHeldDevice]

    init(heldDevices: [RadioHeldDevice] = []) {
        self.heldDevices = heldDevices
    }

    func queryState() -> RadioStateSnapshot {
        RadioStateSnapshot(
            bluetoothSupported: true,
            bluetoothOn: true,
            scanPermissionGranted: true,
            connectPermissionGranted: true,
            phoneBindingTag: "test-binding-tag",
            heldDevices: heldDevices
        )
    }
    func startScan(scanID: Int64) -> String? { nil }
    func stopScan(scanID: Int64) {}
    func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { nil }
    func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
    func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? { nil }
    func disconnect(connGen: Int64) {}
}
