import Foundation
import RaavuEngine
import RaavuEngineJNI
import RingDiaryCore
import RingIngest
import RingKit
import RingStore
import RingTime
import XCTest

final class RaavuEngineTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-engine-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    private func decodeEnvelope<T: Decodable & Equatable>(
        _ type: T.Type,
        from json: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> EngineEnvelope<T> {
        let data = try XCTUnwrap(json.data(using: .utf8), file: file, line: line)
        return try JSONDecoder().decode(EngineEnvelope<T>.self, from: data)
    }

    private func utcDate(_ iso: String, file: StaticString = #filePath, line: UInt = #line) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try XCTUnwrap(formatter.date(from: iso), "Invalid ISO timestamp: \(iso)", file: file, line: line)
    }

    func testEngineInfoReturnsVersionAndSQLiteVersion() throws {
        let envelope = try decodeEnvelope(EngineInfoPayload.self, from: EngineJNIDispatch.engineInfo())
        XCTAssertTrue(envelope.ok)
        XCTAssertNil(envelope.error)
        let info = try XCTUnwrap(envelope.data)
        XCTAssertEqual(info.engineVersion, EngineBridge.engineVersion)
        XCTAssertFalse(info.sqliteVersion.isEmpty)
        #if DEBUG
        XCTAssertTrue(info.sampleDataEnabled)
        #else
        XCTAssertFalse(info.sampleDataEnabled)
        #endif
    }

    func testDayScoresRejectsInvalidInputsAsErrorValues() throws {
        let emptyPath = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: "   ", dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        )
        XCTAssertFalse(emptyPath.ok)
        XCTAssertEqual(emptyPath.error?.code, "invalid_path")

        let dbPath = tempDir.appendingPathComponent("sample-invalid-day.db").path
        let badDay = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "not-a-date", timeZoneID: "America/Chicago")
        )
        XCTAssertFalse(badDay.ok)
        XCTAssertEqual(badDay.error?.code, "invalid_day")

        let unknownZoneForToday = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "", timeZoneID: "Mars/Olympus")
        )
        XCTAssertFalse(unknownZoneForToday.ok)
        XCTAssertEqual(unknownZoneForToday.error?.code, "invalid_timezone")

        let unknownZoneWithExplicitDay = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "Mars/Olympus")
        )
        XCTAssertFalse(unknownZoneWithExplicitDay.ok)
        XCTAssertEqual(unknownZoneWithExplicitDay.error?.code, "invalid_timezone")

        let emptyZoneForToday = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "", timeZoneID: "   ")
        )
        XCTAssertFalse(emptyZoneForToday.ok)
        XCTAssertEqual(emptyZoneForToday.error?.code, "invalid_timezone")

        let directoryAsDB = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: tempDir.path, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        )
        XCTAssertFalse(directoryAsDB.ok)
        XCTAssertEqual(directoryAsDB.error?.code, "database_error")
    }

    func testDayScoresReportsNewerSchemaFormatWithoutCrashing() throws {
        let dbPath = tempDir.appendingPathComponent("sample-newer.db").path
        let conn = try SQLiteConnection(path: dbPath)
        try conn.execute("PRAGMA user_version = 999")

        let response = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        )
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error?.code, "newer_format")
        XCTAssertTrue(response.error?.message.contains("Nothing was changed") ?? false)
    }

    func testEmptyDatabaseReturnsNoDataAndNilScores() throws {
        let dbPath = tempDir.appendingPathComponent("sample-empty.db").path
        let response = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        )
        XCTAssertTrue(response.ok)
        let data = try XCTUnwrap(response.data)
        XCTAssertEqual(data.day, "2026-11-16")
        XCTAssertFalse(data.hasData)
        XCTAssertNil(data.sleep)
        XCTAssertNil(data.readiness)
        XCTAssertNil(data.activity)
        XCTAssertTrue(data.calibrating)
        XCTAssertEqual(data.nights, 0)
    }

    /// Verifies that an empty day resolves using the caller's explicit IANA time zone across winter
    /// (CST, UTC-6), summer (CDT, UTC-5), and half-hour offset zones (Asia/Kolkata UTC+5:30 and
    /// America/St_Johns UTC-3:30 / UTC-2:30).
    func testEmptyDayISOResolvesUsingExplicitTimeZoneAcrossDSTAndHalfHourOffsets() throws {
        let dbPath = tempDir.appendingPathComponent("sample-tz.db").path

        // 05:30Z in January is 23:30 the previous day in America/Chicago (CST = UTC-6).
        let winterInstant = try utcDate("2026-01-15T05:30:00Z")
        let chicagoWinter = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            now: winterInstant
        )
        XCTAssertTrue(chicagoWinter.ok)
        XCTAssertEqual(chicagoWinter.data?.day, "2026-01-14")

        // 05:30Z in July is 00:30 the same day in America/Chicago (CDT = UTC-5).
        // A fixed CST (-6) zone would wrongly return 2026-07-14.
        let summerInstant = try utcDate("2026-07-15T05:30:00Z")
        let chicagoSummer = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/Chicago",
            now: summerInstant
        )
        XCTAssertTrue(chicagoSummer.ok)
        XCTAssertEqual(chicagoSummer.data?.day, "2026-07-15")

        // Asia/Kolkata (fixed UTC+05:30): 18:29Z -> 23:59 same day; 18:31Z -> 00:01 next day.
        let kolkataBeforeMidnight = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "Asia/Kolkata",
            now: try utcDate("2026-07-15T18:29:00Z")
        )
        XCTAssertTrue(kolkataBeforeMidnight.ok)
        XCTAssertEqual(kolkataBeforeMidnight.data?.day, "2026-07-15")

        let kolkataAfterMidnight = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "Asia/Kolkata",
            now: try utcDate("2026-07-15T18:31:00Z")
        )
        XCTAssertTrue(kolkataAfterMidnight.ok)
        XCTAssertEqual(kolkataAfterMidnight.data?.day, "2026-07-16")

        // America/St_Johns (half-hour + DST: UTC-3:30 in winter, UTC-2:30 in summer).
        let stJohnsWinter = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/St_Johns",
            now: try utcDate("2026-01-15T03:15:00Z")
        )
        XCTAssertTrue(stJohnsWinter.ok)
        XCTAssertEqual(stJohnsWinter.data?.day, "2026-01-14")

        let stJohnsSummer = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "America/St_Johns",
            now: try utcDate("2026-07-15T03:15:00Z")
        )
        XCTAssertTrue(stJohnsSummer.ok)
        XCTAssertEqual(stJohnsSummer.data?.day, "2026-07-15")

        // Also exercise the live JNI dispatch wrapper with an explicit IANA zone.
        let chicagoZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let expectedNow = try XCTUnwrap(WallMinute(instant: Date(), timeZone: chicagoZone)?.ringDay.iso)
        let liveResponse = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago")
        )
        XCTAssertTrue(liveResponse.ok)
        XCTAssertEqual(liveResponse.data?.day, expectedNow)
    }

    #if DEBUG
    func testSampleDatabaseRejectsUnsafeFileNames() throws {
        let realName = tempDir.appendingPathComponent("ring.db").path
        let refused = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: realName, dayISO: "2026-11-16")
        )
        XCTAssertFalse(refused.ok)
        XCTAssertEqual(refused.error?.code, "unsafe_sample_name")
        XCTAssertFalse(FileManager.default.fileExists(atPath: realName))

        let badDay = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(
                dbPath: tempDir.appendingPathComponent("sample-bad.db").path,
                dayISO: "2026-99-99"
            )
        )
        XCTAssertFalse(badDay.ok)
        XCTAssertEqual(badDay.error?.code, "invalid_day")
    }

    func testSampleDatabaseScoresMatchDirectRingHistoryAndDashboardDataRules() throws {
        let dbPath = tempDir.appendingPathComponent("sample-raavu-part1.db").path
        let seeded = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: dbPath, dayISO: SampleDatabase.defaultDayISO)
        )
        XCTAssertTrue(seeded.ok, "seed failed: \(String(describing: seeded.error))")
        XCTAssertEqual(seeded.data?.day, SampleDatabase.defaultDayISO)
        XCTAssertEqual(seeded.data?.daysPopulated, SampleDatabase.sampleDays)

        let bridgeResponse = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(
                dbPath: dbPath,
                dayISO: SampleDatabase.defaultDayISO,
                timeZoneID: "America/Chicago"
            )
        )
        XCTAssertTrue(bridgeResponse.ok)
        let bridge = try XCTUnwrap(bridgeResponse.data)

        // Compare directly against RingHistory + RingDiaryCore (same logic as PhoneRingStore + DashboardData).
        let history = try RingHistory(path: dbPath)
        let day = try XCTUnwrap(RingDay(iso: SampleDatabase.defaultDayISO))
        let direct = try history.dashboardDay(for: day)

        XCTAssertTrue(bridge.hasData)
        XCTAssertFalse(bridge.calibrating)
        XCTAssertEqual(bridge.sleep, direct.scores.sleep.score)
        XCTAssertEqual(bridge.readiness, direct.scores.readiness.score)
        XCTAssertEqual(bridge.activity, direct.scores.activity.score)
        // Exact deterministic reference scores verified against both Mac Swift and reference/build_dashboard.py.
        XCTAssertEqual(bridge.sleep, 97)
        XCTAssertEqual(bridge.readiness, 99)
        XCTAssertEqual(bridge.activity, 92)
        XCTAssertNotNil(bridge.sleep)
        XCTAssertNotNil(bridge.readiness)
        XCTAssertNotNil(bridge.activity)
        for score in [bridge.sleep!, bridge.readiness!, bridge.activity!] {
            XCTAssertTrue((0...100).contains(score), "score out of bounds: \(score)")
        }

        // Exact wording parity with DashboardData.swift (Wording.spacedDurations + DashboardWording.activityInsight).
        XCTAssertEqual(bridge.sleepInsight, Wording.spacedDurations(direct.insights.sleep))
        XCTAssertEqual(bridge.readinessInsight, Wording.spacedDurations(direct.insights.readiness))
        XCTAssertEqual(
            bridge.activityInsight,
            Wording.spacedDurations(DashboardWording.activityInsight(direct.insights.activity))
        )

        // Determinism check (promise S2): re-seeding and re-scoring produces identical numbers.
        let secondPath = tempDir.appendingPathComponent("sample-raavu-part1-repeat.db").path
        _ = EngineJNIDispatch.seedSampleDatabase(dbPath: secondPath, dayISO: SampleDatabase.defaultDayISO)
        let repeatResponse = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(
                dbPath: secondPath,
                dayISO: SampleDatabase.defaultDayISO,
                timeZoneID: "America/Chicago"
            )
        )
        XCTAssertEqual(repeatResponse.data, bridge)
    }

    func testProbeRuntimeExercisesTimeZoneFilesDefaultsAndBackgroundWork() throws {
        let suiteName = "raavu.engine.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let key = "raavu.test.sentinel"
        let first = EngineBridge.probeRuntime(storageDir: tempDir.path, defaults: defaults, sentinelKey: key)
        XCTAssertTrue(first.ok)
        let firstData = try XCTUnwrap(first.data)
        XCTAssertFalse(firstData.sqliteVersion.isEmpty)
        XCTAssertFalse(firstData.timeZoneIdentifier.isEmpty)
        XCTAssertTrue(firstData.storageDirectoryWritable)
        XCTAssertTrue(firstData.userDefaultsRoundTrip)
        XCTAssertFalse(firstData.userDefaultsSawPriorSentinel)
        XCTAssertTrue(firstData.backgroundTaskCompleted)
        XCTAssertTrue(firstData.backgroundRanOffCallerThread)
        XCTAssertTrue(firstData.swiftConcurrencyActorCompleted)
        XCTAssertTrue(firstData.swiftConcurrencyRanOffCallerThread)

        let second = EngineBridge.probeRuntime(storageDir: tempDir.path, defaults: defaults, sentinelKey: key)
        XCTAssertEqual(second.data?.userDefaultsSawPriorSentinel, true)

        // Also exercise the JSON dispatch entry point.
        let dispatchEnvelope = try decodeEnvelope(
            RuntimeProbePayload.self,
            from: EngineJNIDispatch.probeRuntime(storageDir: tempDir.path)
        )
        XCTAssertTrue(dispatchEnvelope.ok)
        XCTAssertEqual(dispatchEnvelope.data?.storageDirectoryWritable, true)
        XCTAssertEqual(dispatchEnvelope.data?.swiftConcurrencyActorCompleted, true)
    }
    #endif

    private func goldenURL(_ fileName: String) -> URL {
        let primary = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // RaavuEngineTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // engine
            .deletingLastPathComponent() // android
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("ios/RingKit/Tests/RingKitTests/Golden")
            .appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: primary.path) { return primary }
        if let root = ProcessInfo.processInfo.environment["RAAVU_TEST_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root)
                .appendingPathComponent("ios/RingKit/Tests/RingKitTests/Golden")
                .appendingPathComponent(fileName)
        }
        return primary
    }

    /// Replays the repository's existing synthetic e2e.json dataset into a disk SQLite database and
    /// verifies EngineBridge matches every day in dashboard.json (the Mac+iPhone shared golden data).
    func testBridgeMatchesExistingDashboardGoldenDataset() throws {
        let e2eData = try Data(contentsOf: goldenURL("e2e.json"))
        let e2eObj = try XCTUnwrap(JSONSerialization.jsonObject(with: e2eData) as? [String: Any])
        let batches = try XCTUnwrap(e2eObj["batches"] as? [[Any]])
        let batteryRows = try XCTUnwrap(e2eObj["battery_log"] as? [[Any]])

        let dbPath = tempDir.appendingPathComponent("sample-golden-dashboard.db").path
        let history = try RingHistory(path: dbPath)
        for batch in batches {
            let label = try XCTUnwrap(RingLabel(text: try XCTUnwrap(batch[0] as? String)))
            let at = try XCTUnwrap(WallMinute(iso: try XCTUnwrap(batch[1] as? String)))
            let hexList = try XCTUnwrap(batch[2] as? [String])
            let packets = try hexList.map { try XCTUnwrap(PacketHex.decode($0)) }
            try history.record(label, packets: packets, at: at)
        }
        for row in batteryRows {
            let at = try XCTUnwrap(WallMinute(iso: try XCTUnwrap(row[0] as? String)))
            let percent = try XCTUnwrap(row[1] as? Int)
            let charging = row[2] as? Bool
            let source = try XCTUnwrap(row[3] as? String)
            try history.recordBattery(percent: percent, charging: charging, at: at, source: source)
        }

        let dashData = try Data(contentsOf: goldenURL("dashboard.json"))
        let dashObj = try XCTUnwrap(JSONSerialization.jsonObject(with: dashData) as? [String: Any])
        let pages = try XCTUnwrap(dashObj["pages"] as? [[String: Any]])
        XCTAssertEqual(pages.count, 3)

        var checkedDays = 0
        var seenDays = Set<String>()
        for page in pages {
            let days = try XCTUnwrap(page["days"] as? [[String: Any]])
            for dayObj in days {
                let iso = try XCTUnwrap(dayObj["date"] as? String)
                if !seenDays.insert(iso).inserted { continue }

                let response = try decodeEnvelope(
                    DayScoresPayload.self,
                    from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: iso, timeZoneID: "America/Chicago")
                )
                XCTAssertTrue(response.ok, "bridge failed on \(iso): \(String(describing: response.error))")
                let got = try XCTUnwrap(response.data)

                let sleepObj = try XCTUnwrap(dayObj["sleep"] as? [String: Any])
                let readinessObj = try XCTUnwrap(dayObj["readiness"] as? [String: Any])
                let activityObj = try XCTUnwrap(dayObj["activity"] as? [String: Any])
                let insightsObj = try XCTUnwrap(dayObj["insights"] as? [String: Any])

                XCTAssertEqual(got.day, iso)
                XCTAssertEqual(got.sleep, sleepObj["score"] as? Int, "\(iso) sleep")
                XCTAssertEqual(got.readiness, readinessObj["score"] as? Int, "\(iso) readiness")
                XCTAssertEqual(got.activity, activityObj["score"] as? Int, "\(iso) activity")
                XCTAssertEqual(got.calibrating, readinessObj["calibrating"] as? Bool, "\(iso) calibrating")
                XCTAssertEqual(got.nights, readinessObj["nights"] as? Int, "\(iso) nights")

                let wantSleepInsight = Wording.spacedDurations(try XCTUnwrap(insightsObj["sleep"] as? String))
                let wantReadinessInsight = Wording.spacedDurations(try XCTUnwrap(insightsObj["readiness"] as? String))
                let wantActivityInsight = Wording.spacedDurations(
                    DashboardWording.activityInsight(try XCTUnwrap(insightsObj["activity"] as? String))
                )
                XCTAssertEqual(got.sleepInsight, wantSleepInsight, "\(iso) sleep insight")
                XCTAssertEqual(got.readinessInsight, wantReadinessInsight, "\(iso) readiness insight")
                XCTAssertEqual(got.activityInsight, wantActivityInsight, "\(iso) activity insight")
                checkedDays += 1
            }
        }
        XCTAssertGreaterThanOrEqual(checkedDays, 18)
    }
}
