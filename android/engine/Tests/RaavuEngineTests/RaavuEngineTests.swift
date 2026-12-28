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

        // Blank zone is also rejected when an explicit date is supplied (consistent contract).
        let emptyZoneWithExplicitDay = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "   ")
        )
        XCTAssertFalse(emptyZoneWithExplicitDay.ok)
        XCTAssertEqual(emptyZoneWithExplicitDay.error?.code, "invalid_timezone")

        let directoryAsDB = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: tempDir.path, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        )
        XCTAssertFalse(directoryAsDB.ok)
        XCTAssertEqual(directoryAsDB.error?.code, "database_error")
    }

    func testDayScoresRejectsEmbeddedNulWithoutTouchingTargetFile() throws {
        let protectedFile = tempDir.appendingPathComponent("test-only.db")
        let sentinel = Data("sentinel-must-survive".utf8)
        try sentinel.write(to: protectedFile)

        let nulPath = protectedFile.path + "\u{0}/sample-one.db"
        let response = try decodeEnvelope(
            DayScoresPayload.self,
            from: EngineJNIDispatch.dayScores(dbPath: nulPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        )
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error?.code, "invalid_path")
        XCTAssertEqual(try Data(contentsOf: protectedFile), sentinel)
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

    /// Verifies fixed-offset Java/Android time zones like `GMT+05:30` and `GMT-06:00` resolve
    /// identically on macOS, Linux, and Android instead of returning `invalid_timezone`.
    func testFixedOffsetTimeZonesResolveCleanlyAndRejectInvalidOffsets() throws {
        let dbPath = tempDir.appendingPathComponent("sample-fixed-tz.db").path

        // 18:29Z -> 23:59 same day in GMT+05:30; 18:31Z -> 00:01 next day in GMT+05:30.
        let beforeMidnight = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "GMT+05:30",
            now: try utcDate("2026-07-15T18:29:00Z")
        )
        XCTAssertTrue(beforeMidnight.ok)
        XCTAssertEqual(beforeMidnight.data?.day, "2026-07-15")

        let afterMidnight = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "GMT+05:30",
            now: try utcDate("2026-07-15T18:31:00Z")
        )
        XCTAssertTrue(afterMidnight.ok)
        XCTAssertEqual(afterMidnight.data?.day, "2026-07-16")

        // GMT-06:00 at 05:30Z -> 23:30 previous day.
        let minusSix = EngineBridge.dayScores(
            dbPath: dbPath,
            dayISO: "",
            timeZoneID: "GMT-06:00",
            now: try utcDate("2026-07-15T05:30:00Z")
        )
        XCTAssertTrue(minusSix.ok)
        XCTAssertEqual(minusSix.data?.day, "2026-07-14")

        // Verify exact secondsFromGMT across canonical fixed-offset formats.
        let validCases: [(String, Int)] = [
            ("GMT", 0),
            ("UTC", 0),
            ("GMT+00:00", 0),
            ("GMT-00:00", 0),
            ("GMT+05:30", 5 * 3600 + 30 * 60),
            ("GMT+5:30", 5 * 3600 + 30 * 60),
            ("GMT+0530", 5 * 3600 + 30 * 60),
            ("GMT-06:00", -6 * 3600),
            ("GMT+14:00", 14 * 3600),
            ("GMT-12:00", -12 * 3600),
            ("GMT+18:00", 18 * 3600),
            ("GMT-18:00", -18 * 3600),
            ("UTC+05:30", 5 * 3600 + 30 * 60),
            ("UTC-03:30", -(3 * 3600 + 30 * 60)),
            ("GMT+5", 5 * 3600),
        ]
        for (id, expectedSeconds) in validCases {
            let zone = EngineBridge.resolveTimeZone(id)
            XCTAssertNotNil(zone, "Expected \(id) to resolve")
            XCTAssertEqual(zone?.secondsFromGMT(), expectedSeconds, "Wrong offset for \(id)")
        }

        // Reject out-of-range, malformed, or NUL-containing offset strings.
        let invalidCases = [
            "",
            "   ",
            "GMT+18:01",
            "GMT-18:01",
            "GMT+19:00",
            "GMT+05:60",
            "GMT+05:3",
            "GMT+05:30extra",
            "GMT05:30",
            "GMT+",
            "GMT+05:30\u{0}",
            "Mars/Olympus",
        ]
        for bad in invalidCases {
            XCTAssertNil(EngineBridge.resolveTimeZone(bad), "Expected \(bad.debugDescription) to be rejected")
            let res = EngineBridge.dayScores(dbPath: dbPath, dayISO: "", timeZoneID: bad)
            XCTAssertFalse(res.ok, "Expected dayScores to reject \(bad.debugDescription)")
            XCTAssertEqual(res.error?.code, "invalid_timezone")
        }
    }

    /// Verifies JNIBridgeCore distinguishes failed string reads from empty strings, leaves pending
    /// JNI exceptions untouched, and returns nil immediately with zero subsequent JNI or engine calls.
    func testJNIBridgeStopsImmediatelyOnStringReadFailureWithPendingException() {
        final class FakeJString {
            let units: [UInt16]
            let failChars: Bool
            var released = 0
            init(_ text: String, failChars: Bool = false) {
                self.units = Array(text.utf16)
                self.failChars = failChars
            }
        }

        final class MockJNI {
            var exceptionPending = false
            var calls: [String] = []
            var createdStrings: [String] = []
            private var retained: [FakeJString] = []

            func handle(_ text: String, failChars: Bool = false) -> OpaquePointer {
                let box = FakeJString(text, failChars: failChars)
                retained.append(box)
                return OpaquePointer(Unmanaged.passUnretained(box).toOpaque())
            }

            func makeEnv() -> JNIBridgeEnv {
                JNIBridgeEnv(
                    exceptionCheck: { [self] in exceptionPending },
                    getStringLength: { [self] ptr in
                        calls.append("getStringLength")
                        let box = Unmanaged<FakeJString>.fromOpaque(UnsafeRawPointer(ptr)).takeUnretainedValue()
                        return Int32(box.units.count)
                    },
                    getStringChars: { [self] ptr in
                        calls.append("getStringChars")
                        let box = Unmanaged<FakeJString>.fromOpaque(UnsafeRawPointer(ptr)).takeUnretainedValue()
                        if box.failChars {
                            exceptionPending = true
                            return nil
                        }
                        let copy = UnsafeMutablePointer<UInt16>.allocate(capacity: max(1, box.units.count))
                        for i in 0..<box.units.count { copy[i] = box.units[i] }
                        return UnsafePointer(copy)
                    },
                    releaseStringChars: { [self] ptr, chars in
                        calls.append("releaseStringChars")
                        let box = Unmanaged<FakeJString>.fromOpaque(UnsafeRawPointer(ptr)).takeUnretainedValue()
                        box.released += 1
                        UnsafeMutablePointer(mutating: chars).deallocate()
                    },
                    newString: { [self] ptr, len in
                        calls.append("newString")
                        let str: String
                        if let ptr, len > 0 {
                            str = String(decoding: UnsafeBufferPointer(start: ptr, count: Int(len)), as: UTF16.self)
                        } else {
                            str = ""
                        }
                        createdStrings.append(str)
                        return handle(str)
                    }
                )
            }
        }

        // Case 1: GetStringChars fails on dbPath -> return nil immediately, no further JNI or dispatch calls.
        do {
            let jni = MockJNI()
            let badPath = jni.handle("ignored-path", failChars: true)
            let day = jni.handle("2026-11-16")
            let zone = jni.handle("America/Chicago")
            var dispatched = false
            let result = JNIBridgeCore.handleDayScores(
                env: jni.makeEnv(),
                dbPath: badPath,
                dayIso: day,
                timeZoneId: zone
            ) { _, _, _ in
                dispatched = true
                return "{}"
            }
            XCTAssertNil(result)
            XCTAssertTrue(jni.exceptionPending, "pending JNI exception must remain set")
            XCTAssertFalse(dispatched, "engine must not be dispatched after JNI string read failure")
            XCTAssertEqual(jni.calls, ["getStringLength", "getStringChars"])
            XCTAssertTrue(jni.createdStrings.isEmpty)
        }

        // Case 2: GetStringChars fails on timeZoneId (3rd arg) -> 1st & 2nd released cleanly, no NewString/dispatch.
        do {
            let jni = MockJNI()
            let path = jni.handle("/tmp/a.db")
            let day = jni.handle("2026-11-16")
            let badZone = jni.handle("America/Chicago", failChars: true)
            var dispatched = false
            let result = JNIBridgeCore.handleDayScores(
                env: jni.makeEnv(),
                dbPath: path,
                dayIso: day,
                timeZoneId: badZone
            ) { _, _, _ in
                dispatched = true
                return "{}"
            }
            XCTAssertNil(result)
            XCTAssertTrue(jni.exceptionPending)
            XCTAssertFalse(dispatched)
            XCTAssertFalse(jni.calls.contains("newString"))
            XCTAssertEqual(jni.calls.filter { $0 == "releaseStringChars" }.count, 2)
        }

        // Case 3: null jstring and empty jstring return "" without failure; UTF-16 NBSP & emoji round-trip cleanly.
        do {
            let jni = MockJNI()
            let empty = jni.handle("")
            let nbspAndEmoji = jni.handle("6\u{00A0}h\u{00A0}50\u{00A0}m \u{1F4A4}")
            var seen: (String, String, String)?
            let out = JNIBridgeCore.handleDayScores(
                env: jni.makeEnv(),
                dbPath: nil,
                dayIso: empty,
                timeZoneId: nbspAndEmoji
            ) { p, d, z in
                seen = (p, d, z)
                return #"{"ok":true}"#
            }
            XCTAssertNotNil(out)
            XCTAssertFalse(jni.exceptionPending)
            XCTAssertEqual(seen?.0, "")
            XCTAssertEqual(seen?.1, "")
            XCTAssertEqual(seen?.2, "6\u{00A0}h\u{00A0}50\u{00A0}m \u{1F4A4}")
            XCTAssertEqual(jni.createdStrings, [#"{"ok":true}"#])
        }

        #if DEBUG
        // Case 4: GetStringChars fails on seedSampleDatabase's dayIso -> must NOT run destructive default-day seed.
        do {
            let jni = MockJNI()
            let existing = tempDir.appendingPathComponent("sample-keep.db")
            let sentinel = Data("do-not-overwrite".utf8)
            XCTAssertNoThrow(try sentinel.write(to: existing))

            let path = jni.handle(existing.path)
            let badDay = jni.handle("2026-11-16", failChars: true)
            let out = JNIBridgeCore.handleSeedSampleDatabase(
                env: jni.makeEnv(),
                dbPath: path,
                dayIso: badDay
            )
            XCTAssertNil(out)
            XCTAssertTrue(jni.exceptionPending)
            XCTAssertFalse(jni.calls.contains("newString"))
            XCTAssertEqual(try? Data(contentsOf: existing), sentinel)
        }
        #endif
    }

    #if DEBUG
    func testSampleDatabaseRejectsUnsafeFileNamesAndInsufficientDateRange() throws {
        let realName = tempDir.appendingPathComponent("ring.db").path
        let refused = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: realName, dayISO: "2026-11-16")
        )
        XCTAssertFalse(refused.ok)
        XCTAssertEqual(refused.error?.code, "unsafe_sample_name")
        XCTAssertFalse(FileManager.default.fileExists(atPath: realName))

        let badDayPath = tempDir.appendingPathComponent("sample-bad.db").path
        let badDay = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: badDayPath, dayISO: "2026-99-99")
        )
        XCTAssertFalse(badDay.ok)
        XCTAssertEqual(badDay.error?.code, "invalid_day")
        XCTAssertFalse(FileManager.default.fileExists(atPath: badDayPath))

        // Insufficient date range: 0001-01-01 and 0001-01-30 cannot fit 30 full days with pre-midnight sleep.
        for earlyDay in ["0001-01-01", "0001-01-30"] {
            let earlyPath = tempDir.appendingPathComponent("sample-\(earlyDay).db").path
            let res = try decodeEnvelope(
                SampleSeedPayload.self,
                from: EngineJNIDispatch.seedSampleDatabase(dbPath: earlyPath, dayISO: earlyDay)
            )
            XCTAssertFalse(res.ok, "expected \(earlyDay) to be refused")
            XCTAssertEqual(res.error?.code, "invalid_day")
            XCTAssertFalse(FileManager.default.fileExists(atPath: earlyPath))
        }
    }

    func testSampleDatabaseRejectsEmbeddedNulDirectoriesAndSymlinksWithoutDestroyingExistingData() throws {
        let fm = FileManager.default

        // 1. Embedded NUL byte: "test-only.db\0/sample-one.db" must fail and leave test-only.db untouched.
        let protectedFile = tempDir.appendingPathComponent("test-only.db")
        let sentinel = Data("sentinel-bytes-preserved".utf8)
        try sentinel.write(to: protectedFile)
        let nulRes = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(
                dbPath: protectedFile.path + "\u{0}/sample-one.db",
                dayISO: "2026-11-16"
            )
        )
        XCTAssertFalse(nulRes.ok)
        XCTAssertEqual(nulRes.error?.code, "invalid_path")
        XCTAssertEqual(try Data(contentsOf: protectedFile), sentinel)

        // 2. Directory at main sample path: must refuse and preserve folder and its contents.
        let sampleDir = tempDir.appendingPathComponent("sample-folder.db", isDirectory: true)
        try fm.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        let insideDirFile = sampleDir.appendingPathComponent("keep.txt")
        try sentinel.write(to: insideDirFile)
        let dirRes = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: sampleDir.path, dayISO: "2026-11-16")
        )
        XCTAssertFalse(dirRes.ok)
        XCTAssertEqual(dirRes.error?.code, "unsafe_sample_path")
        XCTAssertEqual(try Data(contentsOf: insideDirFile), sentinel)

        // 3. Regular file at main path + directory at -wal side path: pre-check must refuse BEFORE deleting main file.
        let mainFile = tempDir.appendingPathComponent("sample-with-wal-dir.db")
        try sentinel.write(to: mainFile)
        let walDir = URL(fileURLWithPath: mainFile.path + "-wal", isDirectory: true)
        try fm.createDirectory(at: walDir, withIntermediateDirectories: true)
        let walInner = walDir.appendingPathComponent("keep.txt")
        try sentinel.write(to: walInner)
        let walDirRes = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: mainFile.path, dayISO: "2026-11-16")
        )
        XCTAssertFalse(walDirRes.ok)
        XCTAssertEqual(walDirRes.error?.code, "unsafe_sample_path")
        XCTAssertEqual(try Data(contentsOf: mainFile), sentinel, "main file must survive when side path is a directory")
        XCTAssertEqual(try Data(contentsOf: walInner), sentinel)

        // 4. Symlink at main sample path: must refuse and preserve both symlink and target file.
        let symlinkPath = tempDir.appendingPathComponent("sample-link.db")
        try fm.createSymbolicLink(atPath: symlinkPath.path, withDestinationPath: protectedFile.path)
        let symRes = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: symlinkPath.path, dayISO: "2026-11-16")
        )
        XCTAssertFalse(symRes.ok)
        XCTAssertEqual(symRes.error?.code, "unsafe_sample_path")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: symlinkPath.path), protectedFile.path)
        XCTAssertEqual(try Data(contentsOf: protectedFile), sentinel)

        // 5. Regular file at main path + dangling symlink at -shm side path: must refuse and preserve both.
        let mainFile2 = tempDir.appendingPathComponent("sample-with-shm-link.db")
        try sentinel.write(to: mainFile2)
        let danglingShm = mainFile2.path + "-shm"
        try fm.createSymbolicLink(atPath: danglingShm, withDestinationPath: "/nonexistent/raavu/target")
        let shmLinkRes = try decodeEnvelope(
            SampleSeedPayload.self,
            from: EngineJNIDispatch.seedSampleDatabase(dbPath: mainFile2.path, dayISO: "2026-11-16")
        )
        XCTAssertFalse(shmLinkRes.ok)
        XCTAssertEqual(shmLinkRes.error?.code, "unsafe_sample_path")
        XCTAssertEqual(try Data(contentsOf: mainFile2), sentinel)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: danglingShm), "/nonexistent/raavu/target")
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
