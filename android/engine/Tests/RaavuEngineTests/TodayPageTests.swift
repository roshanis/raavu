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

        // Expected base slots for the 30-day sample DB (no drift, no nudges, no bedtime in morning).
        let expectedMorningSlots = ["hero", "night", "Readiness", "Sleep", "Activity", "vitals", "activity", "day"]
        let expectedDaySlots = ["stepsNow", "hero", "day", "activity", "Readiness", "Sleep", "Activity", "night", "vitals"]
        let expectedPastSlots = ["hero", "Readiness", "Sleep", "Activity", "night", "vitals", "activity", "day"]

        // 1. Morning (08:30): Good morning, hero open, night open & NOT foldable, full independent checks.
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
        XCTAssertEqual(morning.slots.map(\.key), expectedMorningSlots, "Exact Morning slot order including Through the day")
        XCTAssertTrue(Set(morning.slots.map(\.key)).isDisjoint(with: leftOutKeys))

        // Exact fold states in Morning: hero non-foldable, night forced open (foldable == false!), others folded.
        let morningSlotMap = Dictionary(uniqueKeysWithValues: morning.slots.map { ($0.key, $0) })
        XCTAssertEqual(morningSlotMap["hero"]?.foldable, false)
        XCTAssertEqual(morningSlotMap["hero"]?.isOpen, true)
        XCTAssertEqual(morningSlotMap["night"]?.foldable, false, "Last night must not offer Show less while Morning holds it open")
        XCTAssertEqual(morningSlotMap["night"]?.isOpen, true)
        for foldedKey in ["Readiness", "Sleep", "Activity", "vitals", "activity", "day"] {
            XCTAssertEqual(morningSlotMap[foldedKey]?.foldable, true, "\(foldedKey) must be foldable")
            XCTAssertEqual(morningSlotMap[foldedKey]?.isOpen, false, "\(foldedKey) starts folded by default")
        }

        // Hero scores + per-score spoken labels (Point 15/24: Readiness names ONLY Readiness, not Sleep/Activity).
        let hero = try XCTUnwrap(morning.hero)
        XCTAssertEqual(hero.scores.map(\.title), ["Readiness", "Sleep", "Activity"])
        let readinessHero = try XCTUnwrap(hero.scores.first(where: { $0.title == "Readiness" }))
        let sleepHero = try XCTUnwrap(hero.scores.first(where: { $0.title == "Sleep" }))
        let activityHero = try XCTUnwrap(hero.scores.first(where: { $0.title == "Activity" }))
        XCTAssertEqual(readinessHero.score, directToday.scores.readiness.score)
        XCTAssertEqual(sleepHero.score, directToday.scores.sleep.score)
        XCTAssertEqual(activityHero.score, directToday.scores.activity.score)
        XCTAssertTrue(activityHero.inProgress)
        XCTAssertTrue(readinessHero.spokenLabel.contains("Readiness"))
        XCTAssertFalse(readinessHero.spokenLabel.contains("Sleep"), "Readiness button label must name only Readiness")
        XCTAssertFalse(readinessHero.spokenLabel.contains("Activity"), "Readiness button label must name only Readiness")
        XCTAssertTrue(sleepHero.spokenLabel.contains("Sleep"))
        XCTAssertTrue(activityHero.spokenLabel.contains("Activity"))

        // Points sheet: only in Hero (Point 21), with Total line and AndroidExplainers.footer (Point 11).
        let leadPoints = try XCTUnwrap(hero.leadPoints)
        XCTAssertEqual(leadPoints.title, "Readiness")
        XCTAssertEqual(leadPoints.score, directToday.scores.readiness.score)
        XCTAssertFalse(leadPoints.totalLine.isEmpty)
        XCTAssertEqual(leadPoints.footer, AndroidExplainers.footer)
        XCTAssertEqual(hero.vitalsStrip.map(\.kind), ["restingHR", "hrv", "temperature", "spo2"])

        // Score cards match direct RingHistory exactly.
        XCTAssertEqual(morning.scoreCards["Readiness"]?.score, directToday.scores.readiness.score)
        XCTAssertEqual(morning.scoreCards["Sleep"]?.score, directToday.scores.sleep.score)
        XCTAssertEqual(morning.scoreCards["Activity"]?.score, directToday.scores.activity.score)

        // Last night card: hypnogram, stages, overnight HR + 14-day average in spokenSummary (Point 1/C9).
        let lastNight = try XCTUnwrap(morning.lastNight)
        XCTAssertTrue(lastNight.hasNight)
        XCTAssertEqual(lastNight.asleepText, Wording.duration(minutes: directAsleepMinutes))
        XCTAssertEqual(lastNight.stages.map(\.stage), DashboardWording.stages)
        let hyp = try XCTUnwrap(lastNight.hypnogram)
        XCTAssertGreaterThanOrEqual(hyp.xTicks.count, 3, "Hypnogram must emit all 2-hour gridlines")
        XCTAssertFalse(lastNight.overnightHR.points.isEmpty)
        XCTAssertNotNil(lastNight.overnightHR.usualMean)
        XCTAssertTrue(
            lastNight.overnightHR.spokenSummary.contains("14-day average"),
            "Overnight HR spoken summary must include the 14-day average: \(lastNight.overnightHR.spokenSummary)"
        )

        // Vitals, Activity, and Through the day (dropping Through the day fails here!).
        XCTAssertEqual(morning.vitals?.rows.map(\.kind), ["restingHR", "hrv", "temperature", "spo2", "stress"])
        let activityCard = try XCTUnwrap(morning.activity)
        XCTAssertTrue(activityCard.hasSteps)
        XCTAssertEqual(activityCard.stepsText, expectedStepsToday)
        let hourlyChart = try XCTUnwrap(activityCard.hourlyChart)
        XCTAssertEqual(hourlyChart.xTicks.map(\.position), [0.0, 6.0, 12.0, 18.0])
        XCTAssertEqual(hourlyChart.nowHour ?? -1, 8.5, accuracy: 0.05)

        let todayStart = todayDay.midnight
        let todayEnd = try XCTUnwrap(todayDay.adding(days: 1)).midnight
        let expectedTodayStress = directTodayIntraday.stress.filter { $0.time >= todayStart && $0.time < todayEnd }.count
        let expectedTodayHrv = directTodayIntraday.hrv.filter { $0.time >= todayStart && $0.time < todayEnd }.count
        let expectedTodayTemp = directTodayIntraday.temp.filter { $0.time >= todayStart && $0.time < todayEnd }.count
        let throughTheDay = try XCTUnwrap(morning.throughTheDay)
        XCTAssertEqual(throughTheDay.series.map(\.title), ["Stress", "HRV", "Skin temperature"])
        XCTAssertEqual(throughTheDay.series[0].points.count, expectedTodayStress)
        XCTAssertEqual(throughTheDay.series[1].points.count, expectedTodayHrv)
        XCTAssertEqual(throughTheDay.series[2].points.count, expectedTodayTemp)
        XCTAssertEqual(morning.explainers.count, AndroidExplainers.Kind.allCases.count)
        XCTAssertEqual(morning.availableDays.count, 30)
        XCTAssertFalse(morning.footerLines.isEmpty)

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
        XCTAssertEqual(day.slots.map(\.key), expectedDaySlots)
        XCTAssertEqual(day.slots.first(where: { $0.key == "night" })?.foldable, true)
        XCTAssertEqual(day.slots.first(where: { $0.key == "night" })?.isOpen, false)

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
        XCTAssertTrue(day.snapshotGeneration > morning.snapshotGeneration)

        // 3. Evening (19:30): This evening, yourDay first with exact YourDayCard fields, hero folds.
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
        XCTAssertEqual(evening.slots.first?.key, "yourDay")
        XCTAssertTrue(evening.slots.contains { $0.key == "day" }, "Through the day must be present in Evening")
        XCTAssertTrue(evening.slots.contains { $0.key == "battery" })
        let yourDay = try XCTUnwrap(evening.yourDay)
        XCTAssertTrue(yourDay.hasReadToday)
        XCTAssertEqual(yourDay.title, TodayMoment.yourDayTitle)
        XCTAssertEqual(yourDay.stepsValue, expectedStepsToday)
        XCTAssertEqual(yourDay.stepsUnit, "steps")
        XCTAssertNil(yourDay.emptyLine)
        XCTAssertEqual(yourDay.activeHoursText, String(expectedActiveHoursToday))
        XCTAssertEqual(yourDay.activeHoursLabel, TodayMoment.hoursLabel(expectedActiveHoursToday))
        XCTAssertTrue(yourDay.activityInProgress)
        XCTAssertEqual(yourDay.activityValue, "…")
        XCTAssertEqual(yourDay.activityLabel, "Activity, in progress")
        XCTAssertNotNil(evening.tonightBattery)
        XCTAssertTrue(evening.snapshotGeneration > day.snapshotGeneration)

        // 4. Night (01:00 on 2026-11-16): dim night page with footer, same evening order when revealed.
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
        XCTAssertEqual(night.nightPage?.title, TodayMoment.nightTitle)
        XCTAssertEqual(night.nightPage?.line, TodayMoment.nightLine)
        XCTAssertEqual(night.nightPage?.wakeLine, "07:30")
        XCTAssertEqual(night.nightPage?.showNumbersLabel, TodayMoment.showNumbers)
        XCTAssertEqual(night.slots.first?.key, "yourDay")
        XCTAssertTrue(night.slots.contains { $0.key == "day" })
        XCTAssertFalse(night.footerLines.isEmpty)
        XCTAssertTrue(night.snapshotGeneration > evening.snapshotGeneration)

        // 5. Past day ("2026-11-15"): fixed order, no moment, canJumpToToday = true, matches directYesterday.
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
        let yStart = yesterdayDay.midnight
        let yEnd = todayDay.midnight
        let expectedYesterdayStress = directYesterdayIntraday.stress.filter { $0.time >= yStart && $0.time < yEnd }.count
        XCTAssertEqual(past.selectedLongDay, DashboardWording.longDay("2026-11-15"))
        XCTAssertEqual(past.slots.map(\.key), expectedPastSlots)
        XCTAssertEqual(past.slots.first(where: { $0.key == "night" })?.foldable, true)
        XCTAssertEqual(past.slots.first(where: { $0.key == "night" })?.isOpen, false)
        XCTAssertEqual(past.scoreCards["Readiness"]?.score, directYesterday.scores.readiness.score)
        XCTAssertEqual(past.scoreCards["Sleep"]?.score, directYesterday.scores.sleep.score)
        XCTAssertEqual(past.scoreCards["Activity"]?.score, directYesterday.scores.activity.score)
        XCTAssertEqual(past.scoreCards["Activity"]?.inProgress, false)
        XCTAssertEqual(past.activity?.stepsText, Wording.steps(directYesterdaySteps))
        XCTAssertEqual(past.throughTheDay?.series.map(\.title), ["Stress", "HRV", "Skin temperature"])
        XCTAssertEqual(past.throughTheDay?.series[0].points.count, expectedYesterdayStress)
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

        // 1. Before today's first step read: dash and explanation ONLY (no unit, no hours/activity pair).
        let unread = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: eveningUnix, momentNowUnixSeconds: eveningUnix,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        ).data)
        let unreadYourDay = try XCTUnwrap(unread.yourDay)
        XCTAssertFalse(unreadYourDay.hasReadToday)
        XCTAssertEqual(unreadYourDay.stepsValue, "–")
        XCTAssertNil(unreadYourDay.stepsUnit)
        XCTAssertEqual(unreadYourDay.emptyLine, TodayMoment.noStepsYet)
        XCTAssertNil(unreadYourDay.paceLine)
        XCTAssertNil(unreadYourDay.activeHoursText)
        XCTAssertNil(unreadYourDay.activeHoursLabel)
        XCTAssertNil(unreadYourDay.activityValue)
        XCTAssertNil(unreadYourDay.activityLabel)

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

    func testAndroidWordingHasNoIPhoneOrUnavailableSettingsReferences() throws {
        // Point 14 / C6: every Android wording override and generated bedtime/shortUsual string must avoid
        // iPhone-only terms ("iPhone", "Control Center") and unavailable Part 4 "Ring tab > Settings".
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
        XCTAssertFalse(shortHint.contains("Ring tab > Settings"), "shortUsualHint must not point to unavailable Settings: \(shortHint)")
        if let bt = page.lastNight?.tonightBedtime {
            XCTAssertFalse(bt.caption.contains("Ring tab > Settings"), "tonightBedtime caption must not point to unavailable Settings: \(bt.caption)")
        }
        if let tonight = page.tonight {
            XCTAssertFalse(tonight.caption.contains("Ring tab > Settings"), "tonight caption must not point to unavailable Settings: \(tonight.caption)")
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
    func testInFlightSyncPublishesEarlyStepsAndReadTimeTogetherAndRequiresLiveWalReader() async throws {
        // Point 5 (C1) + Codex Mutation #3 (live WAL reader):
        // During a first sync at 14:00, once `showsTodayEarly` advances the WAL snapshot while the sync is
        // STILL running (`isSyncing == true`), `Steps so far` and `Activity` MUST agree on both the steps
        // count and the read time — while bypassing `liveController` sees no on-disk `stepsReadAt` yet!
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
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.resetPretendRing()

        // Search and pick the working pretend ring, then pause right when early steps arrive during sync.
        _ = controller.startSearch(timeZone: tz)
        await controller.waitForIdle()
        let works = try XCTUnwrap(controller.statusSnapshot().candidates.first(where: { $0.displayName.contains("(works)") }))
        let chosenID = try XCTUnwrap(UUID(uuidString: works.peripheralID))

        // Capture a TodayPageSnapshot at the exact instant `showsTodayEarly` publishes during the first sync.
        final class EarlyCaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            var live: TodayPageSnapshot?
            var noLive: TodayPageSnapshot?
            private var continuation: CheckedContinuation<Bool, Never>?

            func setContinuation(_ c: CheckedContinuation<Bool, Never>) {
                lock.withLock {
                    if live != nil {
                        c.resume(returning: true)
                    } else {
                        continuation = c
                    }
                }
            }

            func alreadyCaptured() -> Bool { lock.withLock { live != nil } }

            func store(live: TodayPageSnapshot?, noLive: TodayPageSnapshot?) {
                let c: CheckedContinuation<Bool, Never>? = lock.withLock {
                    guard self.live == nil else { return nil }
                    self.live = live
                    self.noLive = noLive
                    let out = continuation
                    continuation = nil
                    return out
                }
                c?.resume(returning: true)
            }

            func timeout() {
                let c: CheckedContinuation<Bool, Never>? = lock.withLock {
                    let out = continuation
                    continuation = nil
                    return out
                }
                c?.resume(returning: false)
            }
        }
        let box = EarlyCaptureBox()
        let storageDirPath = tempDir.path

        // Slow pace so sync remains in flight long enough for our synchronous read right on the early snapshot!
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        controller.setStateObserver { status in
            guard status.isSyncing, status.dataGeneration > 0, !box.alreadyCaptured() else { return }
            let nowSec = Int64(fixed1400.timeIntervalSince1970)
            let liveSnap = TodayPageBuilder.build(
                storageDir: storageDirPath,
                dbPath: dbPath,
                dayISO: "",
                timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec,
                momentNowUnixSeconds: nowSec,
                use24HourClock: true,
                useImperialUnits: false,
                alwaysOpen: false,
                liveController: controller
            ).data
            let noLiveSnap = TodayPageBuilder.build(
                storageDir: storageDirPath,
                dbPath: dbPath,
                dayISO: "",
                timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec,
                momentNowUnixSeconds: nowSec,
                use24HourClock: true,
                useImperialUnits: false,
                alwaysOpen: false,
                liveController: nil
            ).data
            box.store(live: liveSnap, noLive: noLiveSnap)
        }

        _ = controller.chooseRing(peripheralID: chosenID, confirmed: false, timeZone: tz)
        let captured = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            box.setContinuation(cont)
            Task {
                try? await Task.sleep(for: .seconds(15))
                box.timeout()
            }
        }
        _ = controller.cancelSync()
        await controller.waitForIdle()
        controller.setStateObserver(nil)

        XCTAssertTrue(captured, "Expected showsTodayEarly callback during slow pretend-ring sync")
        let live = try XCTUnwrap(box.live)
        XCTAssertNil(live.emptyState)
        XCTAssertTrue(live.showUpdating)
        let liveStepsNow = try XCTUnwrap(live.stepsNow)
        let liveActivity = try XCTUnwrap(live.activity)
        XCTAssertTrue(liveStepsNow.hasReadToday, "Early WAL snapshot must publish in-flight stepsReadAt together with steps")
        XCTAssertNotEqual(liveStepsNow.stepsValue, "–")
        XCTAssertEqual(liveStepsNow.stepsValue, liveActivity.stepsText, "Steps so far and Activity must show the same steps during sync")
        XCTAssertEqual(liveStepsNow.readLine, "Steps read at 14:00")
        XCTAssertNotNil(liveActivity.asOfLine)

        // Contrast against bypassing liveController (Codex Mutation #3): on-disk syncLog.stepsReadAt is still nil
        // during an in-flight first sync, so the non-live path disagrees and cannot satisfy the live check!
        if let noLive = box.noLive {
            XCTAssertFalse(noLive.showUpdating, "Non-live read cannot know sync is running")
            if let noLiveSteps = noLive.stepsNow {
                XCTAssertFalse(noLiveSteps.hasReadToday, "On-disk syncLog has no stepsReadAt yet before sync finishes")
                XCTAssertEqual(noLiveSteps.stepsValue, "–")
            }
        }
    }

    func testSleepTimesNeverMutatedWhileSyncRunsAndReloadWhenIdle() async throws {
        // Point 18: AndroidRingStore must load sleep-times.json on open and NEVER mutate history.sleepTimes
        // while a sync is running, then reload it once idle.
        let dbPath = tempDir.appendingPathComponent("sample-sleeptimes-sync.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let targetDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let baseHistory = try RingHistory(path: dbPath)
        let recorded = try XCTUnwrap(baseHistory.recordedNight(for: targetDay))
        let uncorrectedScore = try baseHistory.dashboardDay(for: targetDay).scores.sleep.score

        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.savePinnedRing(
            RingPin(address: RingAddress(text: "00:FF:00:FF:00:FF"), peripheralID: UUID()),
            phoneBindingTag: "raavu-debug-pretend-ring-binding",
            ringName: "R09 pretend (works)"
        )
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
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.startSync(timeZone: tz)
        XCTAssertTrue(controller.statusSnapshot().isSyncing)

        // Write a sleep correction while sync is actively running.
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
        // Point 7: Verify 30-day dashboardCache accelerates repeated idle reads and measure real latency
        // alone (cold + cached) and during an active sync.
        let dbPath = tempDir.appendingPathComponent("sample-30day-bench.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.savePinnedRing(
            RingPin(address: RingAddress(text: "00:FF:00:FF:FF:FF"), peripheralID: UUID()),
            phoneBindingTag: "raavu-debug-pretend-ring-binding",
            ringName: "R09 pretend (works)"
        )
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

        // Start a slow sync and measure a 30-day read during sync.
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.startSync(timeZone: tz)
        let duringSync = measureMs {
            TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
                use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
                liveController: controller
            ).data
        }
        let duringSnap = try XCTUnwrap(duringSync.snap)
        XCTAssertTrue(duringSnap.showUpdating)
        XCTAssertEqual(duringSnap.availableDays.count, 30)

        _ = controller.cancelSync()
        await controller.waitForIdle()

        print(String(
            format: "BENCHMARK_30DAY_TODAY: cold=%.2fms cached=%.2fms duringSync=%.2fms",
            cold.ms, cached.ms, duringSync.ms
        ))
    }

    func testFirstSyncRunningEmptyStateAndBodyDriftPayload() async throws {
        // 1. First sync running on an empty DB with a saved ring -> preserves FirstSetup guidance + stage detail + footer.
        let emptySyncDb = tempDir.appendingPathComponent("ring-first-sync.db").path
        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.savePinnedRing(
            RingPin(address: RingAddress(text: "00:FF:00:FF:FF:00"), peripheralID: UUID()),
            phoneBindingTag: "raavu-debug-pretend-ring-binding",
            ringName: "R09 pretend (works)"
        )
        let dummyRadio = DummyIdleRadio()
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: emptySyncDb,
            timeZone: tz,
            radio: dummyRadio,
            searchDuration: .milliseconds(50)
        )
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.startSync(timeZone: tz)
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
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ) { _, _, _, _, _, _, _, _, _, _ in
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
    func queryState() -> RadioStateSnapshot {
        RadioStateSnapshot(
            bluetoothSupported: true,
            bluetoothOn: true,
            scanPermissionGranted: true,
            connectPermissionGranted: true,
            phoneBindingTag: "test-binding-tag",
            heldDevices: []
        )
    }
    func startScan(scanID: Int64) -> String? { nil }
    func stopScan(scanID: Int64) {}
    func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { nil }
    func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
    func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? { nil }
    func disconnect(connGen: Int64) {}
}
