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
                useImperialUnits: useImperial,
                isSampleData: true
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

            let refSleep = ScoreTrend(
                scores: expectedShown.map { $0.scores.sleep.score },
                labels: expectedLabels,
                inProgress: false
            )
            XCTAssertEqual(scores.rows[1].defaultValueText, refSleep.title(chosen: nil))
            XCTAssertEqual(scores.rows[1].spokenSummary, refSleep.spoken)
            XCTAssertEqual(scores.rows[1].yMin, refSleep.domain.lowerBound)
            XCTAssertEqual(scores.rows[1].yMax, refSleep.domain.upperBound)
            XCTAssertEqual(scores.rows[1].yTicks.map(\.position), refSleep.ticks)
            XCTAssertEqual(scores.rows[1].scrubValueTexts, expectedLabels.map { refSleep.title(chosen: $0) ?? "" })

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

            // Verify all 4 Recovery charts (RHR, HRV, Skin temp in C/F, SpO2) with exact spoken summaries and 14-day RHR bands.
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
            // Independently compute expected 14-day usual bands directly from RingHistory baseline.restingHR.
            var expectedRhrBands: [(dayIndex: Int, low: Double, high: Double, segment: Int)] = []
            var bandSegment = 0
            for (idx, day) in expectedShown.enumerated() {
                if let stat = day.baseline.restingHR {
                    let sd = max(stat.sd, 0.0001)
                    expectedRhrBands.append((idx, stat.mean - sd, stat.mean + sd, bandSegment))
                } else if let prev = expectedRhrBands.last, prev.segment == bandSegment {
                    bandSegment += 1
                }
            }
            XCTAssertFalse(expectedRhrBands.isEmpty, "Expected 14-day usual bands on 30-day sample RHR")
            XCTAssertEqual(rhrChart.bands.count, expectedRhrBands.count)
            for (got, want) in zip(rhrChart.bands, expectedRhrBands) {
                XCTAssertEqual(got.dayIndex, want.dayIndex)
                XCTAssertEqual(got.low, want.low, accuracy: 0.0001)
                XCTAssertEqual(got.high, want.high, accuracy: 0.0001)
                XCTAssertEqual(got.segment, want.segment)
            }

            let hrvChart = snap.recovery[1]
            let refHrvValues = expectedShown.compactMap { $0.scores.metrics.hrvNight }
            XCTAssertEqual(hrvChart.points.map(\.value), refHrvValues)
            XCTAssertEqual(hrvChart.spokenSummary, DashboardWording.rangeSummary(refHrvValues, unit: "ms", decimals: 0))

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

            // Blood oxygen fixed domain spo2Low...100 and exact spoken summary.
            let spo2Chart = snap.recovery[3]
            let refSpo2Values = expectedShown.compactMap { $0.scores.metrics.spo2Night }
            let minSpo2 = refSpo2Values.min() ?? 90.0
            let expectedSpo2Low = min(90.0, (((minSpo2 - 2.0) / 5.0).rounded(.down)) * 5.0)
            XCTAssertEqual(spo2Chart.yMin, expectedSpo2Low)
            XCTAssertEqual(spo2Chart.yMax, 100.0)
            XCTAssertEqual(spo2Chart.yTicks.map(\.position), [expectedSpo2Low, 100.0])
            XCTAssertEqual(spo2Chart.spokenSummary, DashboardWording.rangeSummary(refSpo2Values, unit: "%", decimals: 0))

            // Stress chart fixed 0...100 with ticks [0, 50, 100] and exact spoken summary.
            let stress = try XCTUnwrap(snap.stress)
            let refStressValues = expectedShown.compactMap { $0.scores.metrics.stressDay }
            XCTAssertEqual(stress.yMin, 0.0)
            XCTAssertEqual(stress.yMax, 100.0)
            XCTAssertEqual(stress.yTicks.map(\.position), [0.0, 50.0, 100.0])
            XCTAssertEqual(stress.yTicks.map(\.label), ["0", "50", "100"])
            XCTAssertEqual(stress.spokenSummary, DashboardWording.rangeSummary(refStressValues, unit: "", decimals: 0))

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

        // Empty DB -> no_data_yet (and footer omits chart-info tip when no charts are shown).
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
        XCTAssertEqual(emptySnap.footerLines, [Wording.notMedical])
        XCTAssertFalse(emptySnap.footerLines.joined(separator: " ").contains("Tap the info button next to a chart"))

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
        XCTAssertEqual(newerSnap.footerLines, [Wording.notMedical])

        // Unopenable DB path -> cannot_open_data.
        let badDir = tempDir.appendingPathComponent("is-a-directory", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        let badSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: badDir.path, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(badSnap.emptyState, "cannot_open_data")
        XCTAssertEqual(badSnap.footerLines, [Wording.notMedical])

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

        var fixedCal = Calendar(identifier: .gregorian)
        fixedCal.timeZone = tz
        let fixedNow = try XCTUnwrap(fixedCal.date(from: DateComponents(
            year: 2026, month: 11, day: 16, hour: 8, minute: 30
        )))

        // 1a. Control run WITHOUT cancelChoosing(): once the 250ms first-write gate opens, FakeRing
        //     completes the entire first sync cleanly (`lastSync != nil`, `lastFullSync != nil`).
        //     This proves the radio actually finishes on its own (so omitting cancelChoosing below fails).
        let controlDir = tempDir.appendingPathComponent("cancel-first-sync-control", isDirectory: true)
        try FileManager.default.createDirectory(at: controlDir, withIntermediateDirectories: true)
        let controlDB = controlDir.appendingPathComponent("ring-control.db").path
        let controlRadio = GatedFirstSyncRadio(firstWriteDelayMs: 250)
        let controlController = try AndroidSyncController(
            storageDir: controlDir.path,
            dbPath: controlDB,
            timeZone: tz,
            radio: controlRadio,
            searchDuration: .milliseconds(30),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(20),
            now: { fixedNow }
        )
        controlRadio.controller = controlController
        _ = controlController.startSearch(timeZone: tz)
        await controlController.waitForIdle()
        let controlCandidate = try XCTUnwrap(controlController.statusSnapshot().candidates.first)
        let controlUUID = try XCTUnwrap(UUID(uuidString: controlCandidate.peripheralID))
        _ = controlController.chooseRing(peripheralID: controlUUID, confirmed: false, timeZone: tz)
        await controlController.waitForIdle()
        let afterControl = controlController.statusSnapshot()
        XCTAssertNotNil(afterControl.lastSync, "Control run without cancel must finish the first sync cleanly")
        XCTAssertNotNil(controlController.stateStore.state.syncLog.lastFullSync, "Control run must record a full sync")
        XCTAssertNil(afterControl.syncProblemCode, "Control run must finish without sync errors")

        // 1b. Choose ring on the same gated FakeRing radio and call `cancelChoosing()` as soon as
        //     the first sync reaches its first write (BEFORE the 250ms gate opens). Removing the
        //     `cancelChoosing()` line lets FakeRing complete the sync cleanly and fails these assertions!
        let gatedDir = tempDir.appendingPathComponent("cancel-first-sync-gated", isDirectory: true)
        try FileManager.default.createDirectory(at: gatedDir, withIntermediateDirectories: true)
        let gatedDB = gatedDir.appendingPathComponent("ring-gated.db").path
        let gatedRadio = GatedFirstSyncRadio(firstWriteDelayMs: 250)
        let gatedController = try AndroidSyncController(
            storageDir: gatedDir.path,
            dbPath: gatedDB,
            timeZone: tz,
            radio: gatedRadio,
            searchDuration: .milliseconds(30),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(20),
            now: { fixedNow }
        )
        gatedRadio.controller = gatedController
        _ = gatedController.startSearch(timeZone: tz)
        await gatedController.waitForIdle()
        let gatedCandidate = try XCTUnwrap(gatedController.statusSnapshot().candidates.first)
        let gatedUUID = try XCTUnwrap(UUID(uuidString: gatedCandidate.peripheralID))

        _ = gatedController.chooseRing(peripheralID: gatedUUID, confirmed: false, timeZone: tz)
        let writeStartedDeadline = Date().addingTimeInterval(5)
        while Date() < writeStartedDeadline && !gatedRadio.didStartFirstSyncWrite {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(gatedRadio.didStartFirstSyncWrite, "Expected first sync to reach its first write before cancel")
        XCTAssertTrue(gatedController.statusSnapshot().isSyncing, "Expected first sync to be actively running")

        _ = gatedController.cancelChoosing()
        await gatedController.waitForIdle()
        let afterCancelChoosing = gatedController.statusSnapshot()
        XCTAssertFalse(afterCancelChoosing.isSyncing, "#269 point 6: cancelChoosing() must stop a just-started first sync")
        XCTAssertFalse(afterCancelChoosing.isFinding)
        XCTAssertTrue(afterCancelChoosing.hasRing, "Ring remains saved once tryout reached it")
        XCTAssertNil(afterCancelChoosing.lastSync, "First sync must have been cancelled, not allowed to finish")
        XCTAssertNil(gatedController.stateStore.state.syncLog.lastFullSync, "Cancelled first sync must not record a full sync")
        XCTAssertEqual(afterCancelChoosing.syncProblemCode, "interrupted", "Cancelled first sync must report interrupted")
        XCTAssertGreaterThanOrEqual(gatedRadio.disconnectCount, 1, "Cancelled first sync must disconnect the ring")

        // 2. Start a sync, call forgetRing while syncing -> shows "Wait for the current sync...",
        //    then let the sync finish -> message MUST clear automatically!
        _ = controller.chooseRing(peripheralID: worksUUID, confirmed: false, timeZone: tz)
        await controller.waitForIdle()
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
        XCTAssertEqual(updated.loggingIntervalDescription, RingLoggingPreferences.intervalDescription(10))
        XCTAssertEqual(updated.loggingIntervalChoices.map(\.minutes), [5, 10, 15, 30])
        XCTAssertEqual(
            updated.loggingIntervalChoices.map(\.description),
            RingLoggingPreferences.hrIntervalChoices.map(RingLoggingPreferences.intervalDescription)
        )

        // Apply logging settings to the pretend ring and verify read-back confirmation.
        _ = controller.turnOnLogging(timeZone: tz)
        await controller.waitForIdle()
        let applied = controller.statusSnapshot()
        XCTAssertEqual(applied.loggingIsOn, true)
        XCTAssertEqual(
            applied.loggingSummary,
            "Heart rate every 10 min · SpO2 off · Stress on · HRV on · Temperature on"
        )
        XCTAssertEqual(applied.message, AndroidWording.loggingAppliedMessage(for: updated.loggingPrefs))
        XCTAssertTrue(applied.message?.contains("after your next sync") == true)
        XCTAssertTrue(applied.readingsReceivedText != "–")
        XCTAssertFalse(applied.footerText.contains("iPhone"))
        #endif
    }

    // MARK: - 7. Round 1 review fixes (Blocking 2, 4, 5 & Small S1, S2, S6, S8)

    func testTrendsPartialSyncWithoutStepsReadAtKeepsActivityAndStepsInProgress() throws {
        #if DEBUG
        // Blocking 2: A partial sync at 21:05 with stepsReadAt == nil must NOT mark Activity or
        // Steps as finished (TrendsPageBuilder must use syncLog.stepsReadAt alone, never lastSync).
        let dbPath = tempDir.appendingPathComponent("sample-trends-partial-2105.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let sync2105Sec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 5, timeZoneID: "America/Chicago")
        let sync2105Date = Date(timeIntervalSince1970: Double(sync2105Sec))
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 15, timeZoneID: "America/Chicago")

        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.update { s in
            s.phoneHasData = true
            s.lastSync = StoredLastSync(atUnixSeconds: Double(sync2105Sec), battery: 80, batteryAtUnixSeconds: Double(sync2105Sec), rows: 12)
            s.syncLog = PhoneSyncLog(
                lastGoodSync: sync2105Date,
                lastFullSync: sync2105Date,
                stepsReadAt: nil,
                yesterdaysStepsReadAt: nil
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
        XCTAssertTrue(activityRow.inProgress, "Partial 21:05 sync with nil stepsReadAt must keep Activity in progress")
        XCTAssertEqual(activityRow.todayDotIndex, 6)
        XCTAssertTrue(activityRow.defaultValueText?.hasSuffix("so far") == true)
        XCTAssertEqual(snap.steps?.bars.last?.faded, true, "Partial 21:05 sync with nil stepsReadAt must keep Steps bar faded")
        XCTAssertTrue(snap.steps?.defaultValueText?.contains("so far") == true)
        #endif
    }

    func testAndroidWordingAndExplainerInaccuraciesFixed() {
        // Point 19: Android now uses shared `RingLoggingPreferences.intervalDescription` directly
        // after #273 replaced Cardio load with raised heart rate minutes on Android's Activity card.
        let desc5 = RingLoggingPreferences.intervalDescription(5)
        let desc10 = RingLoggingPreferences.intervalDescription(10)
        let desc15 = RingLoggingPreferences.intervalDescription(15)
        let desc30 = RingLoggingPreferences.intervalDescription(30)
        XCTAssertFalse(desc5.localizedCaseInsensitiveContains("cardio"), "5 min description must not promise Cardio load: \(desc5)")
        XCTAssertFalse(desc10.localizedCaseInsensitiveContains("cardio"), "10 min description must not promise Cardio load: \(desc10)")
        XCTAssertTrue(desc5.contains("minutes with a raised heart rate"), "5 min description should name raised heart rate minutes: \(desc5)")
        XCTAssertTrue(desc10.contains("minutes with a raised heart rate"), "10 min description should name raised heart rate minutes: \(desc10)")
        XCTAssertTrue(desc5.localizedCaseInsensitiveContains("battery"))
        XCTAssertTrue(desc10.localizedCaseInsensitiveContains("battery"))
        XCTAssertFalse(desc15.contains("raised heart rate"), "15 min description must not promise raised heart rate minutes: \(desc15)")
        XCTAssertFalse(desc30.contains("raised heart rate"), "30 min description must not promise raised heart rate minutes: \(desc30)")

        let rhr = AndroidExplainers.payload(for: .restingHeartRate)
        let rhrAllText = rhr.sections.flatMap(\.lines).map(\.text).joined(separator: " ")
        XCTAssertFalse(
            rhrAllText.contains("every 30 minutes, so this is the lowest"),
            "Resting HR explainer must not claim fixed 30 min / single lowest: \(rhrAllText)"
        )
        XCTAssertFalse(
            rhrAllText.contains("interval set in Ring's sensor logging settings"),
            "Resting HR explainer must not imply ring always matches currently chosen UI interval: \(rhrAllText)"
        )
        XCTAssertTrue(
            rhrAllText.contains("Your resting heart rate while you slept, in beats per minute: the middle one of your 3 lowest readings of the night, so one odd low reading does not set it. With only two readings it is their average, and with one it is that reading."),
            "Resting HR explainer must state the exact three-lowest / two-average / single-reading rule: \(rhrAllText)"
        )
        XCTAssertTrue(
            rhrAllText.contains("The ring reads your heart rate at intervals, not all the time, so it can miss your true lowest point."),
            "Resting HR explainer must use the interval-agnostic howSure sentence: \(rhrAllText)"
        )
        XCTAssertFalse(rhrAllText.contains("every 5 to 30 minutes"))

        XCTAssertTrue(AndroidWording.ringFooter.contains("the ring you chose"))
        XCTAssertFalse(AndroidWording.ringFooter.contains("paired to this phone"))

        XCTAssertTrue(AndroidWording.loggingSettingsNote.contains("next sync that isn't steps-only"))
        XCTAssertFalse(AndroidWording.loggingSettingsNote.contains("next full sync"))

        let startupErr = AndroidWording.startupErrorText(code: "configure_failed")
        XCTAssertTrue(startupErr.contains("Pull down to try again."))
        XCTAssertFalse(startupErr.contains("Pull down on Today"))

        let appliedMsg = AndroidWording.loggingAppliedMessage(for: RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: true, stressEnabled: true))
        XCTAssertTrue(appliedMsg.contains("10 minutes"))
        XCTAssertTrue(appliedMsg.contains("after your next sync"))
    }

    func testRingBatteryLastSyncedTextTracksClockZoneAnd12HourWithoutNewSync() throws {
        #if DEBUG
        // Blocking 5: Ring "Synced ..." text must follow the page clock, time zone, 12/24h setting,
        // and locale without waiting for a new SyncStatus.
        let dbPath = tempDir.appendingPathComponent("sample-ring-synced.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let syncAtSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 5, timeZoneID: "America/Chicago")

        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.update { s in
            s.phoneHasData = true
            s.lastSync = StoredLastSync(atUnixSeconds: Double(syncAtSec), battery: 80, batteryAtUnixSeconds: Double(syncAtSec), rows: 42)
        }

        // Same evening in Chicago: 24h vs 12h.
        let sameEvening = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 30, timeZoneID: "America/Chicago")
        let today24 = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/Chicago", nowUnixSeconds: sameEvening, momentNowUnixSeconds: sameEvening,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: true, useImperialUnits: false, alwaysOpen: false, localeID: "en-US"
        ).data)
        let today12 = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/Chicago", nowUnixSeconds: sameEvening, momentNowUnixSeconds: sameEvening,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: false, useImperialUnits: false, alwaysOpen: false, localeID: "en-US"
        ).data)
        XCTAssertEqual(today24.ringBattery?.lastSyncedText, "Synced 21:05")
        XCTAssertEqual(today12.ringBattery?.lastSyncedText, "Synced 9:05\u{00A0}PM")

        // Next morning in Chicago (no new sync!): must become "Synced yesterday ...".
        let nextMorning = try unixSeconds(year: 2026, month: 11, day: 17, hour: 8, minute: 30, timeZoneID: "America/Chicago")
        let nextDay24 = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/Chicago", nowUnixSeconds: nextMorning, momentNowUnixSeconds: nextMorning,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: true, useImperialUnits: false, alwaysOpen: false, localeID: "en-US"
        ).data)
        let nextDay12 = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nextMorning,
            use24HourClock: false, useImperialUnits: false, localeID: "en-US"
        ).data)
        XCTAssertEqual(nextDay24.ringBattery?.lastSyncedText, "Synced yesterday 21:05")
        XCTAssertEqual(nextDay12.ringBattery?.lastSyncedText, "Synced yesterday 9:05\u{00A0}PM")

        // Different time zone (America/New_York, +1 hour) with no new sync: 21:05 CST -> 22:05 EST / 10:05 PM.
        let ny24 = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/New_York", nowUnixSeconds: sameEvening, momentNowUnixSeconds: sameEvening,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: true, useImperialUnits: false, alwaysOpen: false, localeID: "en-US"
        ).data)
        let ny12 = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/New_York", nowUnixSeconds: sameEvening, momentNowUnixSeconds: sameEvening,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: false, useImperialUnits: false, alwaysOpen: false, localeID: "en-US"
        ).data)
        XCTAssertEqual(ny24.ringBattery?.lastSyncedText, "Synced 22:05")
        XCTAssertEqual(ny12.ringBattery?.lastSyncedText, "Synced 10:05\u{00A0}PM")

        // Three days later: US vs UK date order in lastSyncedText.
        let threeDaysLater = try unixSeconds(year: 2026, month: 11, day: 19, hour: 8, minute: 30, timeZoneID: "America/Chicago")
        let usEarlier = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/Chicago", nowUnixSeconds: threeDaysLater, momentNowUnixSeconds: threeDaysLater,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: false, useImperialUnits: false, alwaysOpen: false, localeID: "en-US"
        ).data)
        let gbEarlier = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "",
            timeZoneID: "America/Chicago", nowUnixSeconds: threeDaysLater, momentNowUnixSeconds: threeDaysLater,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: true, useImperialUnits: false, alwaysOpen: false, localeID: "en-GB"
        ).data)
        XCTAssertEqual(usEarlier.ringBattery?.lastSyncedText, "Synced Nov 16 9:05\u{00A0}PM")
        XCTAssertEqual(gbEarlier.ringBattery?.lastSyncedText, "Synced 16 Nov 21:05")
        #endif
    }

    func testTrendsNoTrendsInChosenRangeKeepsRangePickerState() throws {
        // Small S1: When the database has readings, but the 7 chosen days have no trend metrics
        // (e.g. 7 recent stress-only days while 2 older days hold steps), 7-day Trends must return
        // emptyState == "no_trends_in_range" so the 7/30 picker stays visible, and 30-day Trends
        // must reveal those older step bars.
        let dbPath = tempDir.appendingPathComponent("stress-only-7d.db").path
        let history = try RingHistory(path: dbPath)
        let db = history.database
        let endDay = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        try db.connection.transaction {
            // 2 older days (12 and 11 days ago) with steps.
            for back in [12, 11] {
                let day = try XCTUnwrap(endDay.adding(days: -back))
                let ts = try XCTUnwrap(day.midnight.adding(minutes: 10 * 60))
                _ = try db.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: ts, value: 4200)])
            }
            // 7 recent days (2026-11-10 .. 2026-11-16) with stress only (no sleep, scores, steps, or RHR).
            for back in (0..<7).reversed() {
                let day = try XCTUnwrap(endDay.adding(days: -back))
                let ts = try XCTUnwrap(day.midnight.adding(minutes: 12 * 60))
                _ = try db.upsertSeries(kind: "stress", rows: [SeriesPoint(ts: ts, value: 32)])
            }
        }
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 14, minute: 0, timeZoneID: "America/Chicago")

        let snap7 = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(snap7.emptyState, "no_trends_in_range", "7-day empty slice of a populated DB must keep range picker")
        XCTAssertFalse(snap7.hasData)
        XCTAssertEqual(
            snap7.emptyMessage,
            "No trend numbers in the last 7 days with data. Switch to 30 days to see older readings."
        )
        XCTAssertEqual(snap7.footerLines, [Wording.notMedical], "Empty range without charts must omit chart-info footer line")

        let snap30 = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 30,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertNil(snap30.emptyState, "30-day range must reveal the older step days")
        XCTAssertTrue(snap30.hasData)
        XCTAssertEqual(snap30.steps?.bars.count, 2)
        XCTAssertTrue(snap30.footerLines.joined(separator: " ").contains("Tap the info button next to a chart"))

        // DB with ONLY stress across all days (no older trends anywhere) still says "No trends yet".
        let stressOnlyDB = tempDir.appendingPathComponent("stress-only-all.db").path
        let stressHistory = try RingHistory(path: stressOnlyDB)
        try stressHistory.database.connection.transaction {
            for back in (0..<7).reversed() {
                let day = try XCTUnwrap(endDay.adding(days: -back))
                let ts = try XCTUnwrap(day.midnight.adding(minutes: 12 * 60))
                _ = try stressHistory.database.upsertSeries(kind: "stress", rows: [SeriesPoint(ts: ts, value: 30)])
            }
        }
        let allEmptySnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: stressOnlyDB, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false
        ).data)
        XCTAssertEqual(allEmptySnap.emptyState, "no_trends_in_range")
        XCTAssertEqual(allEmptySnap.emptyMessage, "No trends yet. They fill in as the ring records more days.")
        XCTAssertEqual(allEmptySnap.footerLines, [Wording.notMedical])
    }

    func testSetLoggingPreferencesPatchesOnlyChangedFields() throws {
        // Small S2: Updating one logging preference must never clobber another field changed concurrently.
        let dbPath = tempDir.appendingPathComponent("ring-patch-prefs.db").path
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30)
        )
        // Defaults: 30 min, SpO2 on, Stress on (Leftover #11).
        XCTAssertEqual(controller.statusSnapshot().loggingPrefs, .standard)
        XCTAssertEqual(controller.statusSnapshot().loggingPrefs.hrIntervalMinutes, 30)
        let s1 = controller.setLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: nil, stressEnabled: nil)
        XCTAssertEqual(s1.loggingPrefs, RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: true, stressEnabled: true))

        // Rapid second edit touches ONLY SpO2 -> HR must remain 10.
        let s2 = controller.setLoggingPreferences(hrIntervalMinutes: nil, spo2Enabled: false, stressEnabled: nil)
        XCTAssertEqual(s2.loggingPrefs, RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: false, stressEnabled: true))

        // Rapid third edit touches ONLY Stress -> HR remains 10, SpO2 remains false.
        let s3 = controller.setLoggingPreferences(hrIntervalMinutes: nil, spo2Enabled: nil, stressEnabled: false)
        XCTAssertEqual(s3.loggingPrefs, RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: false, stressEnabled: false))

        // JNI sentinel mapping via JNIBridgeCore.handleSetLoggingPreferences (-1 = unchanged, 0 = false, 1 = true).
        let cfg = AndroidSyncRuntime.configure(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZoneID: "America/Chicago",
            radio: DummyIdleRadio(),
            onStateChanged: { _ in }
        )
        XCTAssertTrue(cfg.contains("\"ok\":true"))
        var captured: (Int?, Bool?, Bool?)? = nil
        let okEnv = JNIBridgeEnv(
            exceptionCheck: { false },
            getStringLength: { _ in 0 },
            getStringChars: { _ in nil },
            releaseStringChars: { _, _ in },
            newString: { _, _ in OpaquePointer(bitPattern: 1) }
        )
        _ = JNIBridgeCore.handleSetLoggingPreferences(
            env: okEnv,
            hrIntervalMinutes: -1,
            spo2State: 1,
            stressState: -1,
            dispatch: { hr, spo2, stress in
                captured = (hr, spo2, stress)
                return EngineJNIDispatch.setLoggingPreferences(
                    hrIntervalMinutes: hr,
                    spo2Enabled: spo2,
                    stressEnabled: stress
                )
            }
        )
        XCTAssertNil(captured?.0)
        XCTAssertEqual(captured?.1, true)
        XCTAssertNil(captured?.2)
        let jniJson = EngineJNIDispatch.setLoggingPreferences(
            hrIntervalMinutes: nil,
            spo2Enabled: true,
            stressEnabled: nil
        )
        let decoded = try JSONDecoder().decode(EngineEnvelope<SyncStatusSnapshot>.self, from: Data(jniJson.utf8))
        XCTAssertEqual(
            decoded.data?.loggingPrefs,
            RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: true, stressEnabled: false)
        )
    }

    func testTurnOnLoggingWithMissingPhoneIdentityWhileIdleDoesNotSayWaitForSync() throws {
        // Small S6: When phoneBindingTag is unavailable while idle, turnOnLogging must report the
        // phone identity problem and must NOT set "Wait for the sync to finish".
        final class NoBindingRadio: AndroidRadioTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var writeCount = 0
            func writes() -> Int { lock.withLock { writeCount } }
            func queryState() -> RadioStateSnapshot {
                RadioStateSnapshot(
                    bluetoothSupported: true,
                    bluetoothOn: true,
                    scanPermissionGranted: true,
                    connectPermissionGranted: true,
                    phoneBindingTag: nil,
                    phoneIdentityError: nil,
                    heldDevices: []
                )
            }
            func startScan(scanID: Int64) -> String? { nil }
            func stopScan(scanID: Int64) {}
            func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { nil }
            func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
            func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? {
                lock.withLock { writeCount += 1 }
                return nil
            }
            func disconnect(connGen: Int64) {}
        }
        let dbPath = tempDir.appendingPathComponent("ring-no-binding.db").path
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let radio = NoBindingRadio()
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: radio,
            searchDuration: .milliseconds(30)
        )
        try controller.stateStore.savePinnedRing(
            RingPin(address: nil, peripheralID: UUID()),
            phoneBindingTag: "expected-phone-tag",
            ringName: "R09 Test"
        )

        let snap = controller.turnOnLogging(timeZone: tz)
        XCTAssertFalse(snap.isSyncing)
        XCTAssertEqual(snap.syncProblemText, AndroidRingLink.defaultPhoneIdentityUnavailableMessage)
        XCTAssertNil(snap.message, "Idle phone identity failure must not tell the user to wait for a sync")
        XCTAssertEqual(radio.writes(), 0)
    }

    func testLocaleIdFormatsDatesForUSAndUKLocales() throws {
        #if DEBUG
        // Small S8: Passing Android's locale tag formats Today and Trends dates in US vs UK order.
        let dbPath = tempDir.appendingPathComponent("sample-locale.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 10, minute: 0, timeZoneID: "America/Chicago")
        let usLocale = Locale(identifier: "en-US")
        let gbLocale = Locale(identifier: "en-GB")

        let todayUS = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-15",
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: false, useImperialUnits: false, alwaysOpen: false,
            localeID: "en-US"
        ).data)
        let todayGB = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-15",
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
            heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            localeID: "en-GB"
        ).data)
        XCTAssertEqual(
            todayUS.headerSubtitle,
            DashboardWording.daySubtitle("2026-11-15", today: "2026-11-16", synced: nil, updating: false, locale: usLocale)
        )
        XCTAssertEqual(
            todayGB.headerSubtitle,
            DashboardWording.daySubtitle("2026-11-15", today: "2026-11-16", synced: nil, updating: false, locale: gbLocale)
        )
        XCTAssertTrue(todayUS.selectedLongDay.contains("Nov 15") || todayUS.selectedLongDay.contains("November 15"))
        XCTAssertTrue(todayGB.selectedLongDay.contains("15 Nov") || todayGB.selectedLongDay.contains("15 November"))

        let trendsUS = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: false, useImperialUnits: false, localeID: "en-US"
        ).data)
        let trendsGB = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
            use24HourClock: true, useImperialUnits: false, localeID: "en-GB"
        ).data)
        XCTAssertEqual(trendsUS.dayLabels.last, DashboardWording.shortDate("2026-11-16", locale: usLocale))
        XCTAssertEqual(trendsGB.dayLabels.last, DashboardWording.shortDate("2026-11-16", locale: gbLocale))
        XCTAssertEqual(trendsUS.dayLabels.last, "Nov 16")
        XCTAssertEqual(trendsGB.dayLabels.last, "16 Nov")
        XCTAssertNotEqual(trendsUS.weekReview?.rangeLabel, trendsGB.weekReview?.rangeLabel)

        // Round 2 Blocking 3: Non-English phones (German de-DE, Egyptian Arabic ar-EG / ar-EG-u-nu-arab,
        // and language-only de) must normalize to English + region only (`en-DE`, `en-EG`, `en`) so
        // English day/month names and ASCII digits are always used.
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "en-US"), "en-US")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "en-GB"), "en-GB")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "de-DE"), "en-DE")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "ar-EG"), "en-EG")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "ar-EG-u-nu-arab"), "en-EG")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "ar_EG@numbers=arab"), "en-EG")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "zh-Hans-CN"), "en-CN")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "es-419"), "en-419")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "de"), "en")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "ar-u-nu-arab"), "en")
        XCTAssertEqual(AndroidWording.englishRegionIdentifier(from: "de-x-DE"), "en")

        // Also check October (German "Okt" vs English "Oct", "Mo." vs "Mon") directly on DashboardWording.
        let octLocaleDE = AndroidWording.resolveLocale("de-DE")
        let octLongDE = DashboardWording.longDay("2026-10-12", locale: octLocaleDE)
        XCTAssertTrue(octLongDE.contains("Mon") && octLongDE.contains("Oct") && octLongDE.contains("12"), "Expected English Mon/Oct for de-DE, got: \(octLongDE)")
        XCTAssertFalse(octLongDE.contains("Okt"), "German month leaked into de-DE: \(octLongDE)")

        let octLocaleEG = AndroidWording.resolveLocale("ar-EG-u-nu-arab")
        let octLongEG = DashboardWording.longDay("2026-10-12", locale: octLocaleEG)
        XCTAssertTrue(octLongEG.contains("Mon") && octLongEG.contains("Oct") && octLongEG.contains("12"), "Expected English Mon/Oct and ASCII digits for ar-EG-u-nu-arab, got: \(octLongEG)")
        XCTAssertTrue(octLongEG.unicodeScalars.allSatisfy { $0.isASCII || $0 == "\u{00A0}" }, "Non-ASCII leaked into ar-EG-u-nu-arab: \(octLongEG)")

        for (rawTag, expectedLocaleId) in [
            ("de-DE", "en-DE"),
            ("en-DE", "en-DE"),
            ("ar-EG", "en-EG"),
            ("ar-EG-u-nu-arab", "en-EG"),
            ("en-EG", "en-EG"),
            ("de", "en"),
            ("ar-u-nu-arab", "en")
        ] {
            let expectedLocale = Locale(identifier: expectedLocaleId)
            let todayForeign = try XCTUnwrap(TodayPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16",
                timeZoneID: "America/Chicago", nowUnixSeconds: nowSec, momentNowUnixSeconds: nowSec,
                heldNeedMinutes: nil, holdEmptyNeed: false, use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
                localeID: rawTag
            ).data)
            XCTAssertEqual(todayForeign.selectedLongDay, DashboardWording.longDay("2026-11-16", locale: expectedLocale))
            XCTAssertTrue(
                todayForeign.selectedLongDay.contains("Mon") && todayForeign.selectedLongDay.contains("Nov") && todayForeign.selectedLongDay.contains("16"),
                "Expected English weekday/month and ASCII digits for \(rawTag), got: \(todayForeign.selectedLongDay)"
            )
            XCTAssertTrue(
                todayForeign.selectedLongDay.unicodeScalars.allSatisfy { $0.isASCII || $0 == "\u{00A0}" || $0 == "·" || $0 == "–" },
                "Unexpected non-English characters in Today longDay for \(rawTag): \(todayForeign.selectedLongDay)"
            )

            let trendsForeign = try XCTUnwrap(TrendsPageBuilder.build(
                storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7,
                timeZoneID: "America/Chicago", nowUnixSeconds: nowSec,
                use24HourClock: true, useImperialUnits: false, localeID: rawTag
            ).data)
            let expectedShort = DashboardWording.shortDate("2026-11-16", locale: expectedLocale)
            XCTAssertEqual(trendsForeign.dayLabels.last, expectedShort, "Expected \(expectedLocaleId) day-month label for \(rawTag)")
            XCTAssertTrue(expectedShort.contains("Nov") && expectedShort.contains("16"), "Unexpected shortDate for \(rawTag): \(expectedShort)")
            let weekRange = try XCTUnwrap(trendsForeign.weekReview?.rangeLabel)
            XCTAssertTrue(weekRange.contains("Nov") && weekRange.contains("9") && weekRange.contains("15"), "Unexpected weekRange for \(rawTag): \(weekRange)")
            XCTAssertTrue(
                weekRange.unicodeScalars.allSatisfy { $0.isASCII || $0 == "\u{00A0}" || $0 == "–" },
                "Unexpected non-English characters in weekRange for \(rawTag): \(weekRange)"
            )
        }
        #endif
    }

    func testSetLoggingPreferencesClearsSaveErrorAfterSuccessfulRetry() throws {
        // Round 2 Small #1: After a failed save sets "Could not save logging settings...", a
        // subsequent successful save must clear that error message.
        let stateDir = tempDir.appendingPathComponent("prefs-retry-ro", isDirectory: true)
        let dbDir = tempDir.appendingPathComponent("prefs-retry-db", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path) }

        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let controller = try AndroidSyncController(
            storageDir: stateDir.path,
            dbPath: dbDir.appendingPathComponent("ring.db").path,
            timeZone: tz,
            radio: DummyIdleRadio(),
            searchDuration: .milliseconds(30)
        )

        // Force write failure by making stateDir read-only.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stateDir.path)
        let failed = controller.setLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: nil)
        XCTAssertEqual(failed.message, "Could not save logging settings on this phone. Try again.")
        XCTAssertEqual(failed.loggingPrefs.hrIntervalMinutes, 30)
        XCTAssertTrue(failed.loggingPrefs.spo2Enabled)

        // Restore write permission and retry -> succeeds and clears the save error message.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)
        let recovered = controller.setLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: nil)
        XCTAssertNil(recovered.message, "Successful retry must clear 'Could not save logging settings' message")
        XCTAssertEqual(recovered.loggingPrefs.hrIntervalMinutes, 5)
        XCTAssertFalse(recovered.loggingPrefs.spo2Enabled)
    }

    func testApplyLoggingJudgesAgainstStartingPrefsWhenUserEditsMidSync() async throws {
        #if DEBUG
        // Round 2 Blocking 1: Apply with 5 min + SpO2 off; change HR interval to 15 min while Apply
        // is in flight. All 4 settings for the first request are confirmed by the ring, so the
        // message must confirm the 5 min / SpO2-off request (NOT say "didn't confirm") and note
        // that newer changes still need to be applied, while `loggingIsOn` remains false.
        let dbPath = tempDir.appendingPathComponent("ring-apply-mid-edit.db").path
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

        // Configure initial Apply request: 5 min + SpO2 off (stress on).
        let requestedPrefs = RingLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: true)
        _ = controller.setLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: true)
        // Slow pace briefly so we deterministically edit while the Apply sync is running.
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.turnOnLogging(timeZone: tz)

        let startDeadline = Date().addingTimeInterval(10)
        while Date() < startDeadline && !controller.statusSnapshot().isSyncing {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertTrue(controller.statusSnapshot().isSyncing, "Expected Apply sync to be running")

        // Change HR interval to 15 min while Apply is still running!
        let editedMidSync = controller.setLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: nil, stressEnabled: nil)
        XCTAssertEqual(editedMidSync.loggingPrefs.hrIntervalMinutes, 15)
        XCTAssertFalse(editedMidSync.loggingPrefs.spo2Enabled)

        await controller.waitForIdle()
        let finalSnap = controller.statusSnapshot()
        XCTAssertFalse(finalSnap.isSyncing)
        XCTAssertEqual(finalSnap.loggingPrefs, RingLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: false, stressEnabled: true))
        XCTAssertEqual(finalSnap.loggingIsOn, false, "Newer mid-sync 15 min edit must keep loggingIsOn == false")
        XCTAssertEqual(
            finalSnap.loggingSummary,
            "Heart rate every 5 min · SpO2 off · Stress on · HRV on · Temperature on"
        )
        XCTAssertEqual(
            finalSnap.message,
            AndroidWording.loggingAppliedWithPendingChangesMessage(for: requestedPrefs)
        )
        XCTAssertFalse(finalSnap.message?.contains("didn't confirm") == true)
        XCTAssertTrue(finalSnap.message?.contains("5 minutes") == true)
        XCTAssertTrue(finalSnap.message?.contains("still need to be applied") == true)

        // Round 3 Small #1: Returning saved settings back to the confirmed ones (5 min) drops
        // "Your newer logging changes still need to be applied.".
        let reverted = controller.setLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: nil, stressEnabled: nil)
        XCTAssertEqual(reverted.message, AndroidWording.loggingAppliedMessage(for: requestedPrefs))
        XCTAssertFalse(reverted.message?.contains("still need to be applied") == true)

        // Also check any later change after a pending-changes banner drops the pending suffix.
        _ = controller.setLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: false, stressEnabled: true)
        let secondReq = RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: false, stressEnabled: true)
        _ = controller.turnOnLogging(timeZone: tz)
        let startDeadline2 = Date().addingTimeInterval(10)
        while Date() < startDeadline2 && !controller.statusSnapshot().isSyncing {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertTrue(controller.statusSnapshot().isSyncing)
        _ = controller.setLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: nil, stressEnabled: nil)
        await controller.waitForIdle()
        XCTAssertEqual(
            controller.statusSnapshot().message,
            AndroidWording.loggingAppliedWithPendingChangesMessage(for: secondReq)
        )
        let changedAgain = controller.setLoggingPreferences(hrIntervalMinutes: 30, spo2Enabled: nil, stressEnabled: nil)
        XCTAssertEqual(changedAgain.message, AndroidWording.loggingAppliedMessage(for: secondReq))
        XCTAssertFalse(changedAgain.message?.contains("still need to be applied") == true)
        #endif
    }

    // MARK: - 8. JNI dispatch & pending-exception short-circuiting for new Trends/Ring entry points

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
            dispatch: { _, _, _, _, _, _, _, _, _ in
                dispatchCalled = true
                return "{}"
            }
        )
        XCTAssertNil(res)
        XCTAssertFalse(dispatchCalled)
        #endif
    }

    // MARK: - 9. Leftovers #3 and #4: Data coverage locale date order & explicit isSampleData flag

    func testDataCoverageExplanationsFollowRegionLocaleAndExplicitSampleFlagControlsWeekSettled() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-leftovers-locale.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 10, minute: 0, timeZoneID: "America/Chicago")

        // Leftover #3: Data coverage explanations must follow passed phone region date order ("Nov 16" vs "16 Nov").
        let usSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: false,
            useImperialUnits: false,
            localeID: "en-US",
            isSampleData: true
        ).data)
        let gbSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            useImperialUnits: false,
            localeID: "en-GB",
            isSampleData: true
        ).data)
        let deSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            useImperialUnits: false,
            localeID: "de-DE",
            isSampleData: true
        ).data)
        let usCell = try XCTUnwrap(usSnap.dataCoverage?.rows.first?.cells.last)
        let gbCell = try XCTUnwrap(gbSnap.dataCoverage?.rows.first?.cells.last)
        let deCell = try XCTUnwrap(deSnap.dataCoverage?.rows.first?.cells.last)
        XCTAssertTrue(usCell.explanation.contains("Nov 16"), "US coverage must use month-first date: \(usCell.explanation)")
        XCTAssertTrue(gbCell.explanation.contains("16 Nov"), "UK coverage must use day-first date: \(gbCell.explanation)")
        XCTAssertTrue(deCell.explanation.contains("16. Nov") || deCell.explanation.contains("16 Nov"),
                      "German-region coverage must use English day-first date: \(deCell.explanation)")
        XCTAssertTrue(usSnap.weekReview?.settled == true, "Explicit isSampleData=true settles sample Last week")
        XCTAssertEqual(usSnap.weekReview?.shouldMarkSeen, false, "Sample data must not mark real week seen")

        // Leftover #4: Same standalone DB with explicit isSampleData=false (no ring, no lastSync)
        // must NOT be guessed as sample data — Last week stays unsettled until a real sync settles it!
        let realStandaloneSnap = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            useImperialUnits: false,
            localeID: "en-US",
            isSampleData: false
        ).data)
        XCTAssertEqual(
            realStandaloneSnap.weekReview?.settled,
            false,
            "With explicit isSampleData=false and no sync, Last week must not be falsely treated as settled sample data"
        )
        #endif
    }

    // MARK: - 10. Leftovers #5, #8, #9: SyncStatus 12h/24h + locale and nativeRingBattery direct fetch

    func testSyncStatusAndDirectRingBatteryRespect12hAnd24hClockBeforeAnyPageLoads() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-ring-battery-clock.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        // Last sync at 2026-11-16 14:05 America/Chicago (2:05 PM in 12h, 14:05 in 24h).
        let syncSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 14, minute: 5, timeZoneID: "America/Chicago")
        let nowSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 15, minute: 0, timeZoneID: "America/Chicago")
        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.update { s in
            s.lastSync = StoredLastSync(
                atUnixSeconds: Double(syncSec),
                battery: 88,
                batteryAtUnixSeconds: Double(syncSec),
                rows: 42
            )
        }

        // Leftover #9: Fresh controller configured with use24HourClock=false MUST format
        // statusSnapshot().lastSyncedText in 12-hour style BEFORE any Today/Trends page is ever built!
        let radio = DummyIdleRadio()
        let ctrl = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: tz,
            radio: radio,
            use24HourClock: false,
            locale: AndroidWording.resolveLocale("en-US"),
            now: { Date(timeIntervalSince1970: TimeInterval(nowSec)) }
        )
        let status12 = ctrl.statusSnapshot()
        XCTAssertTrue(
            status12.lastSyncedText.contains("2:05") && status12.lastSyncedText.uppercased().contains("PM"),
            "12-hour controller must format SyncStatus.lastSyncedText in 12h before any page loads: \(status12.lastSyncedText)"
        )
        let status24 = ctrl.statusSnapshot(use24HourClock: true)
        XCTAssertTrue(
            status24.lastSyncedText.contains("14:05"),
            "24-hour statusSnapshot refresh must switch to 14:05: \(status24.lastSyncedText)"
        )

        // Leftovers #5 & #8: Direct RingBatteryBuilder.fetch reads DB battery (fromDatabase=true)
        // and falls back to fromDatabase=false when DB cannot be opened, while keeping 12h/24h accurate.
        let batt12 = try XCTUnwrap(RingBatteryBuilder.fetch(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: false,
            localeID: "en-US"
        ).data)
        XCTAssertTrue(batt12.hasReadings)
        XCTAssertTrue(batt12.fromDatabase)
        XCTAssertTrue(batt12.lastSyncedText.contains("2:05"), "Direct ringBattery fetch must format 12h: \(batt12.lastSyncedText)")

        let missingDb = tempDir.appendingPathComponent("missing-dir/no.db").path
        let fallbackBatt = try XCTUnwrap(RingBatteryBuilder.fetch(
            storageDir: tempDir.path,
            dbPath: missingDb,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: nowSec,
            use24HourClock: true,
            localeID: "en-US"
        ).data)
        XCTAssertFalse(fallbackBatt.fromDatabase, "Unreadable DB fallback must mark fromDatabase=false (Leftover #8)")
        XCTAssertTrue(fallbackBatt.lastSyncedText.contains("14:05"), "Fallback still carries fresh Synced timestamp")
        #endif
    }

    func testTrendsActivityStaysInProgressFromIndexReadWhenNewerPost21SyncFinishesMidRead() throws {
        #if DEBUG
        // Trends must judge today's Activity and Steps from THIS read's `PageData.stepsAsOf`,
        // never from a newer 21:05 sync that lands after the DB read finishes.
        let subDir = tempDir.appendingPathComponent("pagedata-trends", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let dbPath = subDir.appendingPathComponent("sample-pagedata-trends.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)

        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let read1800 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 18, minute: 0, timeZoneID: "America/Chicago"
        )))
        let read1801 = read1800.addingTimeInterval(60)
        let read1802 = read1800.addingTimeInterval(120)
        let read2105 = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 21, minute: 5, timeZoneID: "America/Chicago"
        )))
        let now2110 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 21, minute: 10, timeZoneID: "America/Chicago")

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

        let fromOldRead = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: subDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: now2110,
            use24HourClock: true,
            useImperialUnits: false,
            liveController: controller,
            afterHistoryRead: { attempt in
                let nextRead: Date = (attempt == 0) ? read1801 : (attempt == 1 ? read1802 : read2105)
                _ = try? controller.stateStore.update { s in
                    s.syncLog.stepsReadAt = nextRead
                }
                controller.bumpDataGenerationForTests()
            }
        ).data)
        XCTAssertEqual(fromOldRead.scores?.rows[2].inProgress, true,
                       "Old Trends read must keep Activity in progress when a 21:05 sync lands mid-read")
        XCTAssertEqual(fromOldRead.steps?.bars.last?.faded, true,
                       "Old Trends read must keep today's Steps bar faded when a 21:05 sync lands mid-read")

        let fromNewRead = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: subDir.path,
            dbPath: dbPath,
            rangeDays: 7,
            timeZoneID: "America/Chicago",
            nowUnixSeconds: now2110,
            use24HourClock: true,
            useImperialUnits: false,
            liveController: controller
        ).data)
        XCTAssertEqual(fromNewRead.scores?.rows[2].inProgress, false)
        XCTAssertEqual(fromNewRead.steps?.bars.last?.faded, false)
        #endif
    }
}

/// Test radio backed by a real `FakeRing` that briefly delays the first write of the first sync
/// (`firstWriteDelayMs`), then answers all packets normally so an uncancelled sync finishes cleanly
/// while calling `cancelChoosing()` during the gate aborts the first sync immediately.
private final class GatedFirstSyncRadio: AndroidRadioTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let serial = DispatchQueue(label: "raavu.test.gated.radio")
    weak var controller: AndroidSyncController?
    private let candidateID = UUID()
    private let firstWriteDelayMs: Int
    private let fake = FakeRing(today: RingDay(iso: "2026-11-16")!)
    private var _didStartFirstSyncWrite = false
    private var _disconnectCount = 0
    private var _activeConnGen: Int64?

    init(firstWriteDelayMs: Int = 250) {
        self.firstWriteDelayMs = firstWriteDelayMs
    }

    var didStartFirstSyncWrite: Bool { lock.withLock { _didStartFirstSyncWrite } }
    var disconnectCount: Int { lock.withLock { _disconnectCount } }

    func queryState() -> RadioStateSnapshot {
        RadioStateSnapshot(
            bluetoothSupported: true,
            bluetoothOn: true,
            scanPermissionGranted: true,
            connectPermissionGranted: true,
            phoneBindingTag: "gated-phone-tag",
            phoneIdentityError: nil,
            heldDevices: []
        )
    }

    func startScan(scanID: Int64) -> String? {
        let id = candidateID
        let mfg: [UInt8] = [0x34, 0x12, 0xFE, 0xE7, 0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF]
        serial.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
            self?.controller?.handleRadioEvent(.scanResult(
                scanID: scanID,
                peripheralID: id,
                name: "R09 Gated",
                rssi: -52,
                manufacturerData: mfg
            ))
        }
        return nil
    }

    func stopScan(scanID: Int64) {}

    func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? {
        lock.withLock { _activeConnGen = connGen }
        serial.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
            guard let self else { return }
            let sem = DispatchSemaphore(value: 0)
            Task {
                try? await self.fake.connect(timeout: .seconds(5))
                sem.signal()
            }
            sem.wait()
            self.controller?.handleRadioEvent(.connected(connGen: connGen))
        }
        return nil
    }

    func discover(connGen: Int64, timeoutMs: Int64) -> String? {
        serial.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
            guard let self else { return }
            let sem = DispatchSemaphore(value: 0)
            Task {
                try? await self.fake.discover(timeout: .seconds(5))
                sem.signal()
            }
            sem.wait()
            self.controller?.handleRadioEvent(.discovered(connGen: connGen))
        }
        return nil
    }

    func write(
        connGen: Int64,
        opID: Int64,
        characteristicUUID: String,
        writeKind: RingProtocol.WriteKind,
        bytes: [UInt8],
        timeoutMs: Int64
    ) -> String? {
        let shouldDelay: Bool = lock.withLock {
            let isFirstSyncWrite = !_didStartFirstSyncWrite && (controller?.statusSnapshot().isSyncing == true)
            if isFirstSyncWrite {
                _didStartFirstSyncWrite = true
            }
            return isFirstSyncWrite
        }
        let delayMs = shouldDelay ? firstWriteDelayMs : 1
        serial.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
            guard let self else { return }
            guard self.lock.withLock({ self._activeConnGen == connGen }) else { return }
            self.controller?.handleRadioEvent(.writeCompleted(connGen: connGen, opID: opID, error: nil))
            let hostWall = WallSecond(minute: WallMinute(day: self.fake.today, hour: 8, minute: 30)!, second: 0)!
            let targetChar: RingCharacteristic = (characteristicUUID.uppercased() == RingBLE.uartWrite)
                ? .uartWrite : .v2Write
            let cmd = AndroidSyncTests.decodeCommandForFake(bytes: bytes, char: targetChar, writeKind: writeKind)
            let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
            if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                let sem = DispatchSemaphore(value: 0)
                Task {
                    try? await self.fake.write(guarded)
                    while let ev = try? await self.fake.nextEvent(timeout: .seconds(1)) {
                        guard self.lock.withLock({ self._activeConnGen == connGen }) else { break }
                        switch ev {
                        case .uart(let b):
                            self.controller?.handleRadioPacket(connGen: connGen, channel: .uart, bytes: b)
                        case .bigData(let b):
                            self.controller?.handleRadioPacket(connGen: connGen, channel: .v2, bytes: b)
                        case .disconnected(let why):
                            self.controller?.handleRadioEvent(.disconnected(connGen: connGen, reason: why))
                        }
                    }
                    sem.signal()
                }
                sem.wait()
            }
        }
        return nil
    }

    func disconnect(connGen: Int64) {
        lock.withLock {
            _disconnectCount += 1
            if _activeConnGen == connGen { _activeConnGen = nil }
        }
        serial.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
            guard let self else { return }
            let sem = DispatchSemaphore(value: 0)
            Task {
                await self.fake.disconnect()
                sem.signal()
            }
            sem.wait()
            self.controller?.handleRadioEvent(.disconnected(connGen: connGen, reason: nil))
        }
    }
}
