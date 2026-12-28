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

    func testTodayPageMatchesDirectEngineAcrossAllFourMomentsAndPastDay() throws {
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

        // Direct RingHistory ground truth.
        let history = try RingHistory(path: dbPath)
        let directToday = try history.dashboardDay(for: XCTUnwrap(RingDay(iso: "2026-11-16")))
        let directYesterday = try history.dashboardDay(for: XCTUnwrap(RingDay(iso: "2026-11-15")))

        let leftOutKeys: Set<String> = ["checkin", "experiments", "timeline", "tags"]

        // 1. Morning (08:30): Good morning, hero open, night open by default, scores match direct RingHistory.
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
        XCTAssertEqual(morning.moment, "morning")
        XCTAssertEqual(morning.headerTitle, "Good morning")
        XCTAssertEqual(morning.momentSymbol, "sunrise")
        XCTAssertFalse(morning.nightPageDefault)
        XCTAssertFalse(morning.heroFolds)
        XCTAssertEqual(morning.slots.first?.key, "hero")
        XCTAssertTrue(morning.slots.first(where: { $0.key == "night" })?.isOpen == true, "Last night must auto-open in Morning")
        XCTAssertFalse(morning.slots.first(where: { $0.key == "Readiness" })?.isOpen == true, "Readiness starts folded by default")
        XCTAssertTrue(Set(morning.slots.map(\.key)).isDisjoint(with: leftOutKeys), "Left-out 0.7.5 slots must never appear")

        // Exact score parity with direct RingHistory.
        XCTAssertEqual(morning.scoreCards["Readiness"]?.score, directToday.scores.readiness.score)
        XCTAssertEqual(morning.scoreCards["Sleep"]?.score, directToday.scores.sleep.score)
        XCTAssertEqual(morning.scoreCards["Activity"]?.score, directToday.scores.activity.score)
        XCTAssertEqual(morning.hero?.scores.first(where: { $0.title == "Readiness" })?.score, directToday.scores.readiness.score)
        XCTAssertEqual(morning.hero?.scores.first(where: { $0.title == "Sleep" })?.score, directToday.scores.sleep.score)
        XCTAssertEqual(morning.hero?.scores.first(where: { $0.title == "Activity" })?.inProgress, true)
        XCTAssertNotNil(morning.hero?.leadPoints)
        XCTAssertEqual(morning.hero?.vitalsStrip.count, 4)
        XCTAssertEqual(morning.vitals?.rows.count, 5)
        XCTAssertNotNil(morning.lastNight?.hypnogram)
        XCTAssertEqual(morning.lastNight?.stages.count, 4)
        XCTAssertFalse(morning.lastNight?.overnightHR.points.isEmpty ?? true)
        XCTAssertNotNil(morning.activity?.hourlyChart)
        XCTAssertEqual(morning.throughTheDay?.series.count, 3)
        XCTAssertEqual(morning.explainers.count, AndroidExplainers.Kind.allCases.count)
        XCTAssertEqual(morning.availableDays.count, 30)

        // 2. Day (14:00): This afternoon, stepsNow first with DayRibbon, hero folds.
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
        XCTAssertEqual(day.slots.first?.key, "stepsNow")
        XCTAssertNotNil(day.stepsNow?.ribbon, "Expected DayRibbon with 30 days of step history and 13:30 read")
        XCTAssertFalse(day.stepsNow?.ribbon?.todayPoints.isEmpty ?? true)
        XCTAssertTrue(day.snapshotGeneration > morning.snapshotGeneration)

        // 3. Evening (19:30): This evening, yourDay first, tonight & battery slots, hero folds.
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
        XCTAssertNotNil(evening.yourDay)
        XCTAssertNotNil(evening.tonightBattery)
        XCTAssertTrue(evening.snapshotGeneration > day.snapshotGeneration)

        // 4. Night (00:30 on 2026-11-16, between bedtime+30 and 07:30 wake): dim night page!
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
        XCTAssertEqual(night.nightPage?.wakeLine, "07:30")
        XCTAssertEqual(night.nightPage?.showNumbersLabel, TodayMoment.showNumbers)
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
        XCTAssertEqual(past.slots.first?.key, "hero")
        XCTAssertEqual(past.scoreCards["Readiness"]?.score, directYesterday.scores.readiness.score)
        XCTAssertEqual(past.scoreCards["Sleep"]?.score, directYesterday.scores.sleep.score)
        XCTAssertEqual(past.scoreCards["Activity"]?.score, directYesterday.scores.activity.score)
        XCTAssertEqual(past.scoreCards["Activity"]?.inProgress, false)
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

    func testAllEmptyAndErrorStatesProduceNoMadeUpNumbers() throws {
        let nowUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        // 1. No ring yet, empty DB.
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

        // 2. Ring saved, no data yet.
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

        // 4. Day without data in an existing populated DB (next day 2026-11-17).
        let dayWithoutData = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: calDb,
            dayISO: "2026-11-17",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertNil(dayWithoutData.emptyState)
        XCTAssertFalse(dayWithoutData.hasData)
        XCTAssertNil(dayWithoutData.scoreCards["Readiness"]?.score)
        XCTAssertNil(dayWithoutData.scoreCards["Sleep"]?.score)
        XCTAssertFalse(dayWithoutData.lastNight?.hasNight ?? true)
        XCTAssertTrue(dayWithoutData.vitals?.allMissing ?? false)
        XCTAssertFalse(dayWithoutData.activity?.hasSteps ?? true)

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
    }

    func testCardFoldTogglePersistsAtomicallyAcrossFreshStateReload() throws {
        let dbPath = tempDir.appendingPathComponent("sample-fold.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        // Open Readiness and vitals.
        let t1 = try XCTUnwrap(TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "Readiness").data)
        XCTAssertTrue(t1.isOpen)
        XCTAssertEqual(t1.openCards, ["Readiness"])

        let t2 = try XCTUnwrap(TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "vitals").data)
        XCTAssertTrue(t2.isOpen)
        XCTAssertEqual(t2.openCards, ["Readiness", "vitals"])

        // Fresh state store reload sees the exact persisted cards.
        let freshStore = try AndroidStateStore(storageDir: tempDir.path)
        XCTAssertEqual(freshStore.state.openCards, "Readiness,vitals")

        // TodayPageBuilder honors persisted open state.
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

        // Toggle Readiness closed again.
        let t3 = try XCTUnwrap(TodayPageBuilder.toggleCardFold(storageDir: tempDir.path, cardKey: "Readiness").data)
        XCTAssertFalse(t3.isOpen)
        XCTAssertEqual(t3.openCards, ["vitals"])
    }

    func testMidnightRolloverAndTimeZoneChangeUpdateTodayAndMoment() throws {
        let dbPath = tempDir.appendingPathComponent("sample-clock.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-17").ok)

        // 2026-11-16 23:30 UTC:
        // - In America/Chicago (UTC-6): 2026-11-16 17:30 -> Day moment, today = 2026-11-16.
        // - In Asia/Kolkata (UTC+5:30): 2026-11-17 05:00 -> Night moment, today = 2026-11-17.
        let instantUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 23, minute: 30, timeZoneID: "UTC")

        let chicago = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: instantUnix,
            momentNowUnixSeconds: instantUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(chicago.todayIso, "2026-11-16")
        XCTAssertEqual(chicago.moment, "day")

        let kolkata = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "Asia/Kolkata",
            nowUnixSeconds: instantUnix,
            momentNowUnixSeconds: instantUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ).data)
        XCTAssertEqual(kolkata.todayIso, "2026-11-17")
        XCTAssertEqual(kolkata.moment, "night")
        XCTAssertTrue(kolkata.nightPageDefault)

        // Midnight rollover in America/Chicago: 23:55 -> 00:05 advances todayIso.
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
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "2026-11-16",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: morningUnix,
            momentNowUnixSeconds: morningUnix,
            use24HourClock: false,
            useImperialUnits: true,
            alwaysOpen: true
        ).data)

        let tempVital = try XCTUnwrap(page.vitals?.rows.first(where: { $0.kind == "temperature" }))
        XCTAssertEqual(tempVital.unitText, "°F")
        XCTAssertTrue(page.activity?.detailsLine?.contains(" mi") == true, "Expected imperial miles in \(String(describing: page.activity?.detailsLine))")
        let inBed = try XCTUnwrap(page.lastNight?.inBedLine)
        XCTAssertTrue(inBed.contains("AM") || inBed.contains("PM"), "Expected 12-hour clock in \(inBed)")
    }

    func testConcurrentWalReadKeepsTodayWorkingDuringActiveSync() async throws {
        let dbPath = tempDir.appendingPathComponent("ring-wal-sync.db").path
        let dummyRadio = DummyIdleRadio()
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: dummyRadio,
            searchDuration: .milliseconds(50)
        )
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.resetPretendRing()

        // First search + choose + finish a sync so the DB holds data.
        _ = controller.startSearch(timeZone: tz)
        await controller.waitForIdle()
        let works = try XCTUnwrap(controller.statusSnapshot().candidates.first(where: { $0.displayName.contains("(works)") }))
        _ = controller.chooseRing(peripheralID: try XCTUnwrap(UUID(uuidString: works.peripheralID)), confirmed: false, timeZone: tz)
        await controller.waitForIdle()
        XCTAssertTrue(controller.statusSnapshot().hasData)

        // Start a slower sync and read Today concurrently while `isSyncing == true`.
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.startSync(timeZone: tz)
        XCTAssertTrue(controller.statusSnapshot().isSyncing)

        let nowUnix = Int64(Date().timeIntervalSince1970)
        let duringSyncEnv = TodayPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix,
            momentNowUnixSeconds: nowUnix,
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false,
            liveController: controller
        )
        let duringSync = try XCTUnwrap(duringSyncEnv.data)
        XCTAssertNil(duringSync.emptyState, "Today must keep showing stored data during an active sync via WAL reader")
        XCTAssertTrue(duringSync.showUpdating)
        XCTAssertNotNil(duringSync.hero)

        _ = controller.cancelSync()
        await controller.waitForIdle()
    }

    func testFirstSyncRunningEmptyStateAndBodyDriftPayload() async throws {
        // 1. First sync running on an empty DB with a saved ring -> emptyState == "first_sync_running".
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
        XCTAssertNil(firstSync.hero)
        _ = controller.cancelSync()
        await controller.waitForIdle()

        // 2. BodyDrift: 25 steady baseline nights + 4 nights with elevated RHR, lower HRV, warmer temp -> drift card appears!
        let driftDb = tempDir.appendingPathComponent("drift-test.db").path
        let driftHistory = try RingHistory(path: driftDb)
        let endDay = try XCTUnwrap(RingDay(iso: "2026-11-30"))
        try driftHistory.database.connection.transaction {
            for offset in 0..<35 {
                guard let day = endDay.adding(days: -(34 - offset)) else { continue }
                let midnight = day.midnight
                let isDriftNight = offset >= 31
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
        let drift = try XCTUnwrap(driftPage.drift, "Expected BodyDrift payload after 4 drifted nights")
        XCTAssertTrue(drift.headline.contains("4 nights"))
        XCTAssertGreaterThanOrEqual(drift.signals.count, 2)
        XCTAssertTrue(driftPage.slots.contains { $0.key == "drift" })
    }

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
            use24HourClock: true,
            useImperialUnits: false,
            alwaysOpen: false
        ) { _, _, _, _, _, _, _, _, _ in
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
