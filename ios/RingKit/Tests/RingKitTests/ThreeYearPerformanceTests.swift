// RingKitTests: 3-year (1,095-day) synthetic performance benchmark.
// Builds a deterministic 3-year synthetic SQLite history on disk and times the core user-facing reads
// (cold Today load, 90-day Trends, 365-day Trends), full gzipped/locked backup, and raw-packet reparse,
// catching accidental O(N^2) queries or full-table scans before they reach real multi-year databases.
// Uses synthetic data in temporary files only.
import Foundation
import XCTest
import RingKit
import RingScores
import RingStore
import RingTime
@testable import RingTestSupport

/// Deterministic stand-in sealer so the full backup + lock pipeline runs identically on Linux and macOS CI.
private struct PerfStandInSealer: BackupSealer {
    private func tag(_ key: Data, _ aad: Data, _ body: Data) -> Data {
        var acc = [UInt8](repeating: 0, count: 16)
        var offset = 0
        for chunk in [key, aad, body] {
            for byte in [UInt8](chunk) {
                acc[offset & 15] = acc[offset & 15] &* 31 &+ byte &+ UInt8(offset & 0xFF)
                offset &+= 1
            }
        }
        return Data(acc)
    }

    private func xor(_ input: Data, key: Data) -> Data {
        let src = [UInt8](input)
        let k = [UInt8](key)
        let kc = k.count
        var out = [UInt8](repeating: 0, count: src.count)
        for i in 0..<src.count { out[i] = src[i] ^ k[i % kc] }
        return Data(out)
    }

    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        let out = xor(plain, key: key)
        return out + tag(key, aad, out)
    }

    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        let body = Data(sealed.dropLast(16))
        guard sealed.count >= 16, Data(sealed.suffix(16)) == tag(key, aad, body) else {
            throw BackupLockError.damaged
        }
        return xor(body, key: key)
    }
}

final class ThreeYearPerformanceTests: XCTestCase {
    private static let totalDays = 1_095
    private static let endDay = RingDay(iso: "2026-11-30")!

    private static var fixtureDir: URL!
    private static var dbPath: String!
    private static var populatedSamples = 0
    private static var populatedSleeps = 0

    override class func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-3yr-perf-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fixtureDir = dir
        dbPath = dir.appendingPathComponent("three-year.db").path

        let history = try! RingHistory(path: dbPath)
        let db = history.database
        var sampleCount = 0
        var sleepCount = 0

        try! db.connection.transaction {
            for offset in 0..<totalDays {
                let day = endDay.adding(days: -(totalDays - 1 - offset))!
                let midnight = day.midnight

                // Sleep session (~7.5h) with 4 stages
                let bedShift = (offset * 7) % 45
                let bed = midnight.adding(minutes: -60 - bedShift)!
                let wake = midnight.adding(minutes: 6 * 60 + 30 + (offset * 5) % 30)!
                _ = try db.upsertSleep([RingStore.SleepSession(start: bed, end: wake, stages: [
                    RingStore.SleepStage(start: bed, stage: "light", minutes: 230),
                    RingStore.SleepStage(start: bed.adding(minutes: 230)!, stage: "deep", minutes: 90),
                    RingStore.SleepStage(start: bed.adding(minutes: 320)!, stage: "rem", minutes: 85),
                    RingStore.SleepStage(start: bed.adding(minutes: 405)!, stage: "awake", minutes: 15),
                ])])
                sleepCount += 1

                // HR every 30 min (48/day)
                let hrRows = (0..<48).map { slot in
                    let isNight = slot < 14 || slot >= 44
                    let base = isNight ? 54.0 : 72.0
                    let v = base + Double((slot * 3 + offset) % 15)
                    return SeriesPoint(ts: midnight.adding(minutes: slot * 30)!, value: v)
                }
                _ = try db.upsertSeries(kind: "hr", rows: hrRows)
                sampleCount += hrRows.count

                // Nightly HRV, temp, SpO2 (7/day each)
                let hrvRows = (0..<7).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60 + 10)!, value: Double(36 + (offset + h * 3) % 18))
                }
                let tempRows = (0..<7).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60 + 15)!, value: 35.8 + Double((offset + h) % 6) * 0.1)
                }
                let spo2Rows = (0..<7).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60 + 20)!, value: Double(95 + (offset + h) % 4))
                }
                _ = try db.upsertSeries(kind: "hrv", rows: hrvRows)
                _ = try db.upsertSeries(kind: "temp", rows: tempRows)
                _ = try db.upsertSeries(kind: "spo2", rows: spo2Rows)
                sampleCount += hrvRows.count + tempRows.count + spo2Rows.count

                // Daytime steps, calories, distance (16 hourly slots/day) + stress (12/day)
                let stepRows = (7..<23).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60)!, value: Double(250 + ((offset * 13 + h * 41) % 650)))
                }
                let calRows = (7..<23).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60)!, value: Double(12 + ((offset + h * 3) % 25)))
                }
                let distRows = (7..<23).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60)!, value: Double(180 + ((offset * 7 + h * 29) % 480)))
                }
                let stressRows = (8..<20).map { h in
                    SeriesPoint(ts: midnight.adding(minutes: h * 60 + 30)!, value: Double(25 + ((offset + h * 5) % 40)))
                }
                _ = try db.upsertSeries(kind: "steps", rows: stepRows)
                _ = try db.upsertSeries(kind: "calories", rows: calRows)
                _ = try db.upsertSeries(kind: "distance", rows: distRows)
                _ = try db.upsertSeries(kind: "stress", rows: stressRows)
                sampleCount += stepRows.count + calRows.count + distRows.count + stressRows.count

                // One daily battery reading
                try db.addBattery(ts: midnight.adding(minutes: 8 * 60)!, percent: 30 + (offset * 17) % 70,
                                  charging: false, source: "sync")
            }
        }
        populatedSamples = sampleCount
        populatedSleeps = sleepCount
    }

    override class func tearDown() {
        if let dir = fixtureDir { try? FileManager.default.removeItem(at: dir) }
        fixtureDir = nil
        dbPath = nil
        super.tearDown()
    }

    private func elapsedSeconds(_ work: () throws -> Void) rethrows -> Double {
        let start = Date()
        try work()
        return Date().timeIntervalSince(start)
    }

    /// Whether the time limits are enforced: only with `RAAVU_PERF_STRICT=1` in the environment (a quiet
    /// machine of your own). Shared CI runners and the iOS Simulator are several times slower from one run
    /// to the next (the backup took 3 to 56 s for the same code), so there a time is printed, never asserted.
    /// The row counts, the query plans and the backup size are always checked.
    static func timeLimitsEnforced(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["RAAVU_PERF_STRICT"] == "1"
    }

    private func assertFast(_ seconds: Double, under limit: Double, _ message: @autoclosure () -> String,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard Self.timeLimitsEnforced() else {
            print("ThreeYearPerformanceTests (not enforced, limit \(limit)s): \(message())")
            return
        }
        XCTAssertLessThan(seconds, limit, message(), file: file, line: line)
    }

    func testTimeLimitsAreEnforcedOnlyWhenAskedFor() {
        XCTAssertFalse(Self.timeLimitsEnforced([:]))
        XCTAssertFalse(Self.timeLimitsEnforced(["RAAVU_PERF_STRICT": "0"]))
        XCTAssertFalse(Self.timeLimitsEnforced(["CI": "true"]))
        XCTAssertTrue(Self.timeLimitsEnforced(["RAAVU_PERF_STRICT": "1"]))
    }

    func testThreeYearDatabaseRowCountsAreRealistic() throws {
        XCTAssertEqual(Self.populatedSleeps, 1_095)
        XCTAssertGreaterThan(Self.populatedSamples, 140_000)
        let history = try RingHistory(path: Self.dbPath)
        let stored = try XCTUnwrap(history.database.connection.scalar("SELECT COUNT(*) FROM samples")?.int)
        XCTAssertEqual(stored, Self.populatedSamples)
    }

    /// Deterministic query-plan check (no wall clock): every hot read on a 3-year database must use
    /// its primary key or index (`SEARCH`), never a full-table `SCAN`.
    func testHotQueriesUseIndexesNotFullTableScans() throws {
        let history = try RingHistory(path: Self.dbPath)
        let conn = history.database.connection
        let queries: [(String, SQL, [SQLValue])] = [
            ("series(kind:)",
             "EXPLAIN QUERY PLAN SELECT ts, value FROM samples WHERE kind=? AND ts>=? AND ts<? ORDER BY ts",
             [.text("hr"), .text("2026-11-01T00:00"), .text("2026-12-01T00:00")]),
            ("series(kinds:)",
             "EXPLAIN QUERY PLAN SELECT kind, ts, value FROM samples WHERE kind IN (?,?,?) AND ts>=? AND ts<? ORDER BY kind, ts",
             [.text("hr"), .text("hrv"), .text("steps"), .text("2026-11-01T00:00"), .text("2026-12-01T00:00")]),
            ("sleepSessions(from:to:)",
             "EXPLAIN QUERY PLAN SELECT wake_day, start, end FROM sleep_sessions WHERE wake_day >= ? AND wake_day <= ? ORDER BY wake_day, julianday(end)-julianday(start) DESC, rowid",
             [.text("2026-11-01"), .text("2026-11-30")]),
            ("sleep_stages range",
             "EXPLAIN QUERY PLAN SELECT session, ts, stage, minutes FROM sleep_stages WHERE session >= ? AND session <= ? ORDER BY session, ts",
             [.text("2026-11-01T00:00"), .text("2026-11-30T23:59")]),
        ]
        for (name, sql, bindings) in queries {
            let details = try conn.query(sql, bindings).compactMap { $0.last?.string }
            let joined = details.joined(separator: " | ")
            XCTAssertTrue(details.contains { $0.contains("SEARCH ") }, "\(name) did not use SEARCH: \(joined)")
            XCTAssertFalse(details.contains { $0.hasPrefix("SCAN ") || $0.contains(" SCAN ") },
                           "\(name) performed a full-table SCAN: \(joined)")
        }
    }

    func testColdTodayLoadOnThreeYearHistoryStaysFast() throws {
        var today: DashboardDay?
        var intraday: DayIntraday?
        var balance: RingScores.SleepBalance?
        var drift: BodyDrift?
        let seconds = try elapsedSeconds {
            let history = try RingHistory(path: Self.dbPath)
            today = try history.dashboardDay(for: Self.endDay)
            intraday = try history.intraday(for: Self.endDay)
            balance = try history.sleepBalance(for: Self.endDay)
            drift = try history.bodyDrift(for: Self.endDay)
        }
        XCTAssertNotNil(today?.scores.readiness.score)
        XCTAssertNotNil(today?.scores.sleep.score)
        XCTAssertNotNil(today?.scores.activity.score)
        XCTAssertFalse(intraday?.hr.isEmpty ?? true)
        XCTAssertNotNil(balance)
        XCTAssertNil(drift)   // steady synthetic history should not drift
        // Generous CI ceiling to catch accidental full-table scans without flaking on slow runners.
        assertFast(seconds, under: 2.0,
                   "Cold Today load on 3-year DB took \(String(format: "%.3f", seconds))s")
    }

    func testNinetyDayAndOneYearTrendsStayFastOnThreeYearHistory() throws {
        let history = try RingHistory(path: Self.dbPath)

        var days90: [DashboardDay] = []
        let t90 = try elapsedSeconds {
            days90 = try history.dashboardDays(through: Self.endDay, count: 90)
        }
        XCTAssertEqual(days90.count, 90)
        XCTAssertNotNil(days90.last?.scores.readiness.score)
        assertFast(t90, under: 3.0,
                   "90-day Trends on 3-year DB took \(String(format: "%.3f", t90))s")

        var days365: [DashboardDay] = []
        let t365 = try elapsedSeconds {
            days365 = try history.dashboardDays(through: Self.endDay, count: 365)
        }
        XCTAssertEqual(days365.count, 365)
        XCTAssertNotNil(days365.first?.scores.readiness.score)
        XCTAssertNotNil(days365.last?.scores.readiness.score)
        assertFast(t365, under: 8.0,
                   "365-day Trends on 3-year DB took \(String(format: "%.3f", t365))s")
    }

    /// Finding a month's own step replies among three years of raw replies (`rawActivityOfEarlierDays`). There is no
    /// index for it, so it reads the whole table. A database of its own, so that the backup's size above stays as it is.
    func testStepRepliesOfOneMonthAreFoundFastInThreeYearsOfReplies() throws {
        let history = try RingHistory.inMemory()
        let db = history.database
        let perSync = 60
        try db.connection.transaction {
            for offset in 0..<Self.totalDays {
                let day = Self.endDay.adding(days: -offset)!
                for label in ["steps:0", "steps:1", "hr:\(day.iso)", "big:sleep"] {
                    try db.connection.execute("""
                        INSERT INTO raw_packets (synced_at, label, hex, batch)
                        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
                        SELECT ?, ?, x'43000000000000000000000000000043', ? FROM n
                        """, [.integer(Int64(perSync)), .text("\(day.iso)T07:30"), .text(label), .integer(Int64(offset))])
                }
            }
        }
        let first = Self.endDay.adding(days: -700)!
        var found: [RawPacketRow] = []
        let seconds = try elapsedSeconds {
            found = try db.rawActivityOfEarlierDays(since: first, before: first.adding(days: 32)!)
        }
        XCTAssertEqual(found.count, 32 * perSync)
        XCTAssertEqual(Set(found.map(\.label)), ["steps:1"])
        XCTAssertEqual(Set(found.map { String($0.syncedAt.prefix(10)) }), Set((0..<32).map { first.adding(days: $0)!.iso }))
        assertFast(seconds, under: 0.3,
                   "One month's step replies in 3 years of raw replies took \(String(format: "%.3f", seconds))s")
    }

    func testBackupGzipAndLockOnThreeYearHistoryStaysFastAndCompact() throws {
        let history = try RingHistory(path: Self.dbPath)
        let backupPath = Self.fixtureDir.appendingPathComponent(PhoneBackupName(day: Self.endDay).fileName).path
        let key = Data((0..<32).map { UInt8(($0 * 13 + 7) & 0xFF) })

        var plainCopy: PhoneBackupCopy?
        var lockedCopy: PhoneBackupCopy?
        let seconds = try elapsedSeconds {
            let plain = try history.writeBackup(toPath: backupPath)
            let locked = try BackupLock.lockCopy(plain, key: key, sealer: PerfStandInSealer())
            plainCopy = plain
            lockedCopy = locked
        }

        let plain = try XCTUnwrap(plainCopy)
        let locked = try XCTUnwrap(lockedCopy)
        XCTAssertGreaterThan(plain.bytes, 0)
        // A 3-year compressed backup should stay well under 5 MB.
        XCTAssertLessThan(plain.bytes, 5 * 1024 * 1024, "Compressed 3-year backup was \(plain.bytes) bytes")
        XCTAssertGreaterThan(locked.bytes, plain.bytes)
        // Pure-Swift SHA-256 in debug builds hashes the uncompressed + compressed snapshots (~3s on Apple Silicon).
        assertFast(seconds, under: 25.0,
                   "3-year backup + gzip + lock took \(String(format: "%.3f", seconds))s")

        try? FileManager.default.removeItem(atPath: plain.path)
        try? FileManager.default.removeItem(atPath: locked.path)
    }

    func testReparseOverSyntheticGoldenBatchesStaysFast() throws {
        let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent("e2e.json")
        let golden = TestPaths.resolve(primary: primary, repoRelative: "ios/RingKit/Tests/RingKitTests/Golden/e2e.json")
        let g = try GoldenJSON.parse(try Data(contentsOf: golden))
        let history = try RingHistory.inMemory()
        for batch in g["batches"].array {
            let label = batch.array[0].string ?? ""
            let packets = batch.array[2].array.compactMap { PacketHex.decode($0.string ?? "") }
            let at = try XCTUnwrap(WallMinute(iso: batch.array[1].string ?? ""))
            if let parsed = RingLabel(text: label) {
                try history.record(parsed, packets: packets, at: at)
            }
        }
        var result: ReparseResult?
        let seconds = try elapsedSeconds {
            result = try history.reparse()
        }
        XCTAssertTrue(result?.errors.isEmpty ?? false)
        XCTAssertGreaterThan(result?.totals.values.reduce(0, +) ?? 0, 1_000)
        assertFast(seconds, under: 5.0,
                   "Reparse of synthetic batches took \(String(format: "%.3f", seconds))s")
    }
}
