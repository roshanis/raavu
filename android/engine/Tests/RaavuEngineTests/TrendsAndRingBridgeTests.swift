import Foundation
import XCTest
import RingDiaryCore
import RingHealth
import RingKit
import RingScores
import RingStore
import RingSync
import RingTime
@testable import RaavuEngine
@testable import RaavuEngineJNI

final class TrendsAndRingBridgeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-trends-ring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        AndroidSyncRuntime.resetForTests()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func unixSeconds(
        year: Int, month: Int, day: Int, hour: Int, minute: Int, timeZoneID: String
    ) throws -> Int64 {
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone(timeZoneID))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = try XCTUnwrap(cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        )))
        return Int64(date.timeIntervalSince1970)
    }

    private final class DummyIdleRadio: AndroidRadioTransport, @unchecked Sendable {
        func queryState() -> RadioStateSnapshot {
            RadioStateSnapshot(
                bluetoothSupported: true,
                bluetoothOn: true,
                scanPermissionGranted: true,
                connectPermissionGranted: true,
                phoneBindingTag: "test-trends-binding-tag",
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

    // MARK: - 1. Independent exact comparison for 7-day, 30-day, imperial units, Weekend sleep, Data coverage, Last week, Battery

    func testTrends7DayAnd30DayMatchIndependentRingHistoryExactly() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-trends-exact.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 14, minute: 0, timeZoneID: "America/Chicago")
        let nowDate = Date(timeIntervalSince1970: TimeInterval(nowSec))

        // Build independent reference from RingHistory directly.
        let history = try RingHistory(path: dbPath)
        let todayDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let refDays = try history.dashboardDays(through: todayDay)
        let refMinute = try XCTUnwrap(WallMinute(instant: nowDate, timeZone: tz))
        let refBattery = try history.batteryOverview(through: todayDay, now: refMinute, ringSince: nil)

        for (rangeDays, useImperial) in [(7, false), (30, false), (7, true)] {
            let env = TrendsPageBuilder.build(
                storageDir: tempDir.path,
                dbPath: dbPath,
                rangeDays: rangeDays,
                timeZoneID: "America/Chicago",
                nowUnixSeconds: nowSec,
                use24HourClock: true,
                useImperialUnits: useImperial
            )
            let snap = try XCTUnwrap(env.data, "Expected TrendsPageSnapshot for range=\(rangeDays), imperial=\(useImperial)")
            XCTAssertNil(snap.emptyState)
            XCTAssertTrue(snap.hasData)
            XCTAssertEqual(snap.todayIso, "2026-11-16")
            XCTAssertEqual(snap.rangeDays, rangeDays)
            XCTAssertEqual(snap.headerTitle, "Trends")
            XCTAssertEqual(
                snap.headerSubtitle,
                rangeDays == 7 ? "The last 7 days with data" : "The last 30 days with data"
            )

            let expectedShown = Array(refDays.suffix(rangeDays))
            let expectedLabels = expectedShown.map { DashboardWording.shortDate($0.date.iso) }
            XCTAssertEqual(snap.dayLabels, expectedLabels)

            // Verify Scores rows independently via RingDiaryCore.ScoreTrend (sample DB has no stepsReadAt -> activity in progress).
            let scores = try XCTUnwrap(snap.scores)
            XCTAssertFalse(scores.allEmpty)
            XCTAssertEqual(scores.title, "Scores")
            XCTAssertEqual(scores.caption, DashboardWording.Caption.scoresTrend)
            XCTAssertEqual(scores.rows.map(\.title), ["Readiness", "Sleep", "Activity"])

            let refReadiness = ScoreTrend(
                scores: expectedShown.map { $0.scores.readiness.score },
                labels: expectedLabels,
                inProgress: false
            )
            XCTAssertEqual(scores.rows[0].defaultValueText, refReadiness.title(chosen: nil))
            XCTAssertEqual(scores.rows[0].spokenSummary, refReadiness.spoken)
            XCTAssertEqual(scores.rows[0].yMin, refReadiness.domain.lowerBound)
            XCTAssertEqual(scores.rows[0].yMax, refReadiness.domain.upperBound)
            XCTAssertEqual(scores.rows[0].yTicks.map(\.position), refReadiness.ticks)
            XCTAssertEqual(scores.rows[0].scrubValueTexts, expectedLabels.map { refReadiness.title(chosen: $0) ?? "" })

            let refActivity = ScoreTrend(
                scores: expectedShown.map { $0.scores.activity.score },
                labels: expectedLabels,
                inProgress: expectedShown.last?.scores.activity.score != nil
            )
            XCTAssertTrue(scores.rows[2].inProgress)
            XCTAssertEqual(scores.rows[2].defaultValueText, refActivity.title(chosen: nil))
            XCTAssertTrue(scores.rows[2].defaultValueText?.hasSuffix("so far") == true)
            XCTAssertEqual(scores.rows[2].todayDotValue, refActivity.todayDot)
            XCTAssertEqual(scores.rows[2].spokenSummary, refActivity.spoken)
            XCTAssertTrue(scores.rows[2].showsXAxis)

            // Verify all 4 Recovery charts (RHR, HRV, Skin temp in C/F, SpO2).
            XCTAssertEqual(snap.recovery.map(\.title), [
                "Resting heart rate",
                "HRV",
                "Skin temperature",
                "Blood oxygen estimate",
            ])
            let rhrChart = snap.recovery[0]
            let refRhrValues = expectedShown.compactMap { $0.scores.metrics.restingHR }
            XCTAssertEqual(rhrChart.points.map(\.value), refRhrValues)
            XCTAssertEqual(rhrChart.spokenSummary, DashboardWording.rangeSummary(refRhrValues, unit: "bpm", decimals: 0))
            XCTAssertFalse(rhrChart.bands.isEmpty, "Expected 14-day usual bands on 30-day sample RHR")

            let tempChart = snap.recovery[2]
            let units: UnitSystem = useImperial ? .imperial : .metric
            let refTempValues = expectedShown.compactMap { d in
                d.scores.metrics.tempNight.map { UnitFormatting.temperatureValue(celsius: $0, system: units) }
            }
            XCTAssertEqual(tempChart.points.count, refTempValues.count)
            for (got, want) in zip(tempChart.points.map(\.value), refTempValues) {
                XCTAssertEqual(got, want, accuracy: 0.001)
            }
            let tempUnit = UnitFormatting.temperatureUnit(system: units)
            XCTAssertTrue(tempChart.defaultValueText?.contains(tempUnit) == true)
            XCTAssertEqual(
                tempChart.spokenSummary,
                DashboardWording.rangeSummary(refTempValues, unit: tempUnit, decimals: 1)
            )

            // Blood oxygen fixed domain spo2Low...100.
            let spo2Chart = snap.recovery[3]
            let minSpo2 = expectedShown.compactMap { $0.scores.metrics.spo2Night }.min() ?? 90.0
            let expectedSpo2Low = min(90.0, (((minSpo2 - 2.0) / 5.0).rounded(.down)) * 5.0)
            XCTAssertEqual(spo2Chart.yMin, expectedSpo2Low)
            XCTAssertEqual(spo2Chart.yMax, 100.0)
            XCTAssertEqual(spo2Chart.yTicks.map(\.position), [expectedSpo2Low, 100.0])

            // Stress chart fixed 0...100 with ticks [0, 50, 100].
            let stress = try XCTUnwrap(snap.stress)
            XCTAssertEqual(stress.yMin, 0.0)
            XCTAssertEqual(stress.yMax, 100.0)
            XCTAssertEqual(stress.yTicks.map(\.position), [0.0, 50.0, 100.0])
            XCTAssertEqual(stress.yTicks.map(\.label), ["0", "50", "100"])

            // Steps chart via StepsTrendDays.
            let steps = try XCTUnwrap(snap.steps)
            let refSteps = StepsTrendDays(
                steps: expectedShown.map { $0.scores.metrics.steps },
                labels: expectedLabels,
                inProgress: true
            )
            XCTAssertEqual(steps.defaultValueText, refSteps.title(chosen: nil))
            XCTAssertEqual(steps.spokenSummary, refSteps.spoken)
            XCTAssertEqual(steps.goalSteps, 10_000.0)
            XCTAssertEqual(steps.bars.last?.faded, true)

            // Weekend sleep comparison (30-day window).
            let weekend = try XCTUnwrap(snap.weekendSleep)
            let refTiming: [SleepTimingDay] = refDays.compactMap { d in
                guard let n = d.night else { return nil }
                let stageMap = Dictionary(d.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: { _, last in last })
                let asleep = (stageMap["light"] ?? 0) + (stageMap["deep"] ?? 0) + (stageMap["rem"] ?? 0)
                return SleepTimingDay(
                    iso: d.date.iso,
                    bedtimeMinute: n.start.minuteOfDay,
                    wakeMinute: n.end.minuteOfDay,
                    inBedMinutes: n.lengthMinutes,
                    asleepMinutes: asleep > 0 ? asleep : nil
                )
            }
            let refWeekend = try XCTUnwrap(WeekendSleepComparison.compute(days: refTiming))
            XCTAssertEqual(weekend.summaryLine, refWeekend.summaryLine)
            XCTAssertEqual(weekend.weekdayBedtime, refWeekend.weekdayBedtime)
            XCTAssertEqual(weekend.weekendBedtime, refWeekend.weekendBedtime)
            XCTAssertEqual(weekend.weekdayWake, refWeekend.weekdayWake)
            XCTAssertEqual(weekend.weekendWake, refWeekend.weekendWake)

            // Data coverage (7-day grid).
            let cov = try XCTUnwrap(snap.dataCoverage)
            XCTAssertEqual(cov.dayHeaders.count, 7)
            XCTAssertEqual(cov.rows.count, CoverageMetric.allCases.count)
            XCTAssertEqual(cov.rows.flatMap(\.cells).count, 35)
            XCTAssertTrue(cov.summaryLine.contains("of 35 readings recorded"))

            // Last week card (Mon 2026-11-09 to Sun 2026-11-15).
            let week = try XCTUnwrap(snap.weekReview)
            XCTAssertEqual(week.weekStart, "2026-11-09")
            XCTAssertEqual(week.weekEnd, "2026-11-15")
            XCTAssertTrue(week.settled)
            XCTAssertTrue(week.enoughDays)
            XCTAssertEqual(week.mainRows.map(\.id), ["readiness", "sleep", "activity"])
            XCTAssertGreaterThanOrEqual(week.moreRows.count, 5)
            XCTAssertEqual(week.caption, WeekReviewWording.caption)

            // Battery payload matches BatteryWording directly.
            let batt = try XCTUnwrap(snap.ringBattery)
            XCTAssertTrue(batt.hasReadings)
            let refLeft = BatteryWording.timeLeft(
                hoursLeft: refBattery.projection.hoursLeft,
                daysLeft: refBattery.projection.daysLeft
            )
            XCTAssertEqual(batt.timeLeftValue, refLeft.value)
            XCTAssertEqual(batt.timeLeftUnit, refLeft.unit)
            XCTAssertEqual(
                batt.projectionLine,
                BatteryWording.projection(
                    rate: refBattery.projection.ratePercentPerHour,
                    hoursLeft: refBattery.projection.hoursLeft,
                    daysLeft: refBattery.projection.daysLeft,
                    warn: refBattery.projection.warn
                )
            )
            XCTAssertEqual(batt.warn, refBattery.projection.warn)

            // Footer lines match TrendsScreen.swift exactly.
            XCTAssertEqual(snap.footerLines, [
                "These are estimates from a consumer ring. Tap the info button next to a chart to see how it is worked out.",
                Wording.notMedical,
            ])
        }
        #endif
    }

    // MARK: - 2. Activity & Steps finish at 21:00+ and stay "so far" before 21:00

    func testTrendsActivityAndStepsFinishAfter2100ReadTime() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-trends-2100.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 15, timeZoneID: "America/Chicago")
        let readAt2105 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 21, minute: 5, timeZoneID: "America/Chicago"
        )))

        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.update { s in
            s.phoneHasData = true
            s.syncLog = PhoneSyncLog(
                lastGoodSync: readAt2105,
                lastFullSync: readAt2105,
                stepsReadAt: readAt2105,
                yesterdaysStepsReadAt: readAt2105
            )
        }

        let snap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            useImperialUnits: false
        ).data)
        let activityRow = try XCTUnwrap(snap.scores?.rows[2])
        XCTAssertFalse(activityRow.inProgress, "Activity read at 21:05 must be finished")
        XCTAssertNil(activityRow.todayDotIndex)
        XCTAssertFalse(activityRow.defaultValueText?.contains("so far") == true)
        XCTAssertEqual(snap.steps?.bars.last?.faded, false, "Steps bar read at 21:05 must not be faded")
        XCTAssertFalse(snap.steps?.defaultValueText?.contains("so far") == true)
        #endif
    }

    // MARK: - 3. WeekReview settled / waiting / notEnough / markWeekSeen

    func testWeekReviewWaitingSettledAndMarkWeekSeenPersistence() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-week-settled.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 30, timeZoneID: "America/Chicago")
        let sundayEvening = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 15, hour: 20, minute: 0, timeZoneID: "America/Chicago"
        )))
        let mondayMorning = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 7, minute: 30, timeZoneID: "America/Chicago"
        )))

        // 1. Last full sync was Sunday evening -> week ending 2026-11-15 is NOT settled yet.
        let store = try AndroidStateStore(storageDir: tempDir.path)
        try store.update { s in
            s.phoneHasData = true
            s.ringName = "R09 Test"
            s.pinnedRing = RingPin(address: nil, peripheralID: UUID())
            s.phoneBindingTag = "test-trends-binding-tag"
            s.syncLog = PhoneSyncLog(lastGoodSync: sundayEvening, lastFullSync: sundayEvening)
        }
        let waitingSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        let waitingWeek = try XCTUnwrap(waitingSnap.weekReview)
        XCTAssertFalse(waitingWeek.settled, "Sunday 20:00 sync must leave week ending Sunday unsettled")
        XCTAssertEqual(waitingWeek.waitingText, WeekReviewWording.waiting)
        XCTAssertFalse(waitingWeek.shouldMarkSeen)

        // 2. Full sync on Monday morning -> week IS settled and shouldMarkSeen == true.
        try store.update { s in
            s.syncLog = PhoneSyncLog(lastGoodSync: mondayMorning, lastFullSync: mondayMorning)
        }
        let settledSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        let settledWeek = try XCTUnwrap(settledSnap.weekReview)
        XCTAssertTrue(settledWeek.settled)
        XCTAssertTrue(settledWeek.enoughDays)
        XCTAssertTrue(settledWeek.shouldMarkSeen)

        // 3. Mark week seen via runtime JSON dispatch -> persisted and shouldMarkSeen becomes false.
        let markJson = EngineJNIDispatch.markWeekSeen(storageDir: tempDir.path, weekEnd: settledWeek.weekEnd)
        XCTAssertTrue(markJson.contains("\"saved\":true"), "Expected markWeekSeen to save: \(markJson)")
        let afterSeenSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(afterSeenSnap.weekReview?.shouldMarkSeen, false)
        #endif
    }

    // MARK: - 4. Empty & error states and zero iPhone/deferred-feature wording

    func testTrendsEmptyStatesAndAndroidWordingCleanliness() throws {
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        // Empty DB -> no_data_yet.
        let emptyDB = tempDir.appendingPathComponent("empty.db").path
        _ = try RingHistory(path: emptyDB)
        let emptySnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: emptyDB, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(emptySnap.emptyState, "no_data_yet")
        XCTAssertFalse(emptySnap.hasData)
        XCTAssertEqual(emptySnap.emptyMessage, "No trends yet. They fill in as the ring records more days.")

        // Newer state schema -> newer_version.
        let newerDir = tempDir.appendingPathComponent("newer", isDirectory: true)
        try FileManager.default.createDirectory(at: newerDir, withIntermediateDirectories: true)
        try #"{"schemaVersion":999}"#.write(
            to: newerDir.appendingPathComponent(AndroidStateStore.defaultFileName),
            atomically: true,
            encoding: .utf8
        )
        let newerSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: newerDir.path, dbPath: emptyDB, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(newerSnap.emptyState, "newer_version")
        XCTAssertTrue(newerSnap.syncProblemText?.contains("newer version") == true)

        // Unopenable DB path -> cannot_open_data.
        let badDir = tempDir.appendingPathComponent("is-a-directory", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        let badSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: badDir.path, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(badSnap.emptyState, "cannot_open_data")

        // Android wording contains zero iPhone/iOS or deferred-feature strings.
        let wordingStrings = [
            AndroidWording.bluetoothOff,
            AndroidWording.bluetoothNotAllowed,
            AndroidWording.anotherRingPaired,
            AndroidWording.ringNotRecognised,
            AndroidWording.noRingChosen,
            AndroidWording.ringFooter,
            AndroidWording.loggingSettingsNote,
            AndroidWording.startupErrorText(code: "configure_failed"),
            AndroidWording.startupErrorText(code: "newer_format"),
        ]
        for s in wordingStrings {
            XCTAssertFalse(s.localizedCaseInsensitiveContains("iPhone"), "Unexpected iPhone wording: \(s)")
            XCTAssertFalse(s.localizedCaseInsensitiveContains("Control Center"), "Unexpected iOS Control Center wording: \(s)")
            XCTAssertFalse(s.localizedCaseInsensitiveContains("Ring nearby"), "Unexpected deferred Ring nearby wording: \(s)")
        }
        // Plain startup error must never expose raw error codes.
        let plainErr = AndroidWording.startupErrorText(code: "state_store_error")
        XCTAssertFalse(plainErr.contains("state_store_error"))
    }

    // MARK: - 5. Part 2 review fixes: cancelChoosing stops first sync (#269 pt 6), forget message clears after sync

    func testCancelChoosingStopsJustStartedFirstSyncAndForgetMessageClearsWhenSyncEnds() async throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("ring-part2-fixes.db").path
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30)
        )
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.resetPretendRing()
        _ = controller.startSearch(timeZone: tz)
        await controller.waitForIdle()
        let works = try XCTUnwrap(controller.statusSnapshot().candidates.first { $0.displayName.contains("(works)") })
        let worksUUID = try XCTUnwrap(UUID(uuidString: works.peripheralID))

        // 1. Choose ring on slow pace, wait until the first sync HAS STARTED (`isSyncing == true`),
        //    then call `cancelChoosing()` (#269, point 6) -> MUST stop the first sync cleanly!
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.chooseRing(peripheralID: worksUUID, confirmed: false, timeZone: tz)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline && !controller.statusSnapshot().isSyncing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(controller.statusSnapshot().isSyncing, "Expected first sync to have started after choosing")
        _ = controller.cancelChoosing()
        await controller.waitForIdle()
        let afterCancelChoosing = controller.statusSnapshot()
        XCTAssertFalse(afterCancelChoosing.isSyncing, "#269 point 6: cancelChoosing() must stop a just-started first sync")
        XCTAssertFalse(afterCancelChoosing.isFinding)

        // 2. Start a sync, call forgetRing while syncing -> shows "Wait for the current sync...",
        //    then let the sync finish -> message MUST clear automatically!
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.startSync(timeZone: tz)
        let waitDeadline = Date().addingTimeInterval(10)
        while Date() < waitDeadline && !controller.statusSnapshot().isSyncing {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if controller.statusSnapshot().isSyncing {
            let refused = controller.forgetRing(timeZone: tz)
            XCTAssertEqual(refused.message, "Wait for the current sync to finish before forgetting the ring.")
            await controller.waitForIdle()
            let finished = controller.statusSnapshot()
            XCTAssertNil(
                finished.message,
                "'Wait for the current sync to finish before forgetting the ring.' must clear when that sync ends"
            )
        } else {
            // Even on very fast machines, reproduce deterministically on slow pace and cancel cleanly.
            _ = controller.setPretendRingMode(enabled: true, fastPace: false)
            _ = controller.startSync(timeZone: tz)
            let d2 = Date().addingTimeInterval(10)
            while Date() < d2 && !controller.statusSnapshot().isSyncing {
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            XCTAssertTrue(controller.statusSnapshot().isSyncing)
            let refused = controller.forgetRing(timeZone: tz)
            XCTAssertEqual(refused.message, "Wait for the current sync to finish before forgetting the ring.")
            _ = controller.cancelSync()
            await controller.waitForIdle()
            XCTAssertNil(controller.statusSnapshot().message)
        }
        #endif
    }

    // MARK: - 6. Sensor logging preferences + turnOnLogging profile write & read-back

    func testSetLoggingPreferencesAndTurnOnLoggingWriteAndVerifyProfile() async throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("ring-logging.db").path
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30)
        )
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.resetPretendRing()
        _ = controller.startSearch(timeZone: tz)
        await controller.waitForIdle()
        let works = try XCTUnwrap(controller.statusSnapshot().candidates.first { $0.displayName.contains("(works)") })
        let worksUUID = try XCTUnwrap(UUID(uuidString: works.peripheralID))
        _ = controller.chooseRing(peripheralID: worksUUID, confirmed: false, timeZone: tz)
        await controller.waitForIdle()

        // Change HR interval to 10 min and turn off SpO2.
        let updated = controller.setLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: false, stressEnabled: true)
        XCTAssertEqual(updated.loggingPrefs.hrIntervalMinutes, 10)
        XCTAssertFalse(updated.loggingPrefs.spo2Enabled)
        XCTAssertTrue(updated.loggingPrefs.stressEnabled)
        XCTAssertEqual(updated.loggingIsOn, false)
        XCTAssertEqual(updated.loggingButtonLabel, "Apply logging settings to ring")
        XCTAssertEqual(updated.loggingIntervalLabel, RingLoggingPreferences.intervalShortLabel(10))
        XCTAssertEqual(updated.loggingIntervalChoices.map(\.minutes), [5, 10, 15, 30])

        // Apply logging settings to the pretend ring and verify read-back confirmation.
        _ = controller.turnOnLogging(timeZone: tz)
        await controller.waitForIdle()
        let applied = controller.statusSnapshot()
        XCTAssertEqual(applied.loggingIsOn, true)
        XCTAssertEqual(
            applied.loggingSummary,
            "Heart rate every 10 min · SpO2 off · Stress on · HRV on · Temperature on"
        )
        XCTAssertEqual(applied.message, updated.loggingPrefs.appliedMessage)
        XCTAssertTrue(applied.readingsReceivedText != "–")
        XCTAssertFalse(applied.footerText.contains("iPhone"))
        #endif
    }

    // MARK: - 7. JNI dispatch & pending-exception short-circuiting for new Trends/Ring entry points

    func testNewTrendsAndRingJNIBridgeDispatchAndExceptionSafety() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-jni-trends.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 10, minute: 0, timeZoneID: "America/Chicago")

        let json = EngineJNIDispatch.trendsPage(
            storageDir: tempDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            useImperialUnits: false
        )
        XCTAssertTrue(json.contains("\"ok\":true"), "Expected trendsPage JSON ok: \(json.prefix(200))")
        XCTAssertTrue(json.contains("\"headerTitle\":\"Trends\""))

        // Pending JNI exception must short-circuit without invoking dispatch.
        var dispatchCalled = false
        let throwingEnv = JNIBridgeEnv(
            exceptionCheck: { true },
            getStringLength: { _ in 0 },
            getStringChars: { _ in nil },
            releaseStringChars: { _, _ in },
            newString: { _, _ in nil }
        )
        let res = JNIBridgeCore.handleTrendsPage(
            env: throwingEnv,
            storageDir: nil,
            dbPath: nil,
            rangeDays: 7,
            timeZoneId: nil,
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            useImperialUnits: false,
            dispatch: { _, _, _, _, _, _, _ in
                dispatchCalled = true
                return "{}"
            }
        )
        XCTAssertNil(res)
        XCTAssertFalse(dispatchCalled)
        #endif
    }
}
