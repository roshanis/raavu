// RingKitTests: importing a Mac backup through the facade, then reading the day back with the
// phone's own scores. Hand-made values only.
import Foundation
import XCTest
import RingKit
import RingStore

final class HistoryImportFacadeTests: XCTestCase {
    func testImportedNightAndHeartRateAreReadBack() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A backup made with the store's own schema, as the Mac's backup_db.sh copies ring.db.
        let backup = dir.appendingPathComponent("ring-2026-11-15.db").path
        let start = try XCTUnwrap(WallMinute(iso: "2026-11-14T23:30"))
        let end = try XCTUnwrap(WallMinute(iso: "2026-11-15T06:30"))
        do {
            let mac = try RingDatabase(path: backup)
            try mac.upsertSleep([RingStore.SleepSession(start: start, end: end, stages: [
                RingStore.SleepStage(start: start, stage: "light", minutes: 240),
                RingStore.SleepStage(start: nil, stage: "deep", minutes: 180),
            ])])
            try mac.upsertSeries(kind: "hr", rows: (0..<14).map {
                SeriesPoint(ts: start.adding(minutes: 30 * $0)!, value: Double(60 - $0 % 5))
            })
            try mac.addRaw(syncedAt: try XCTUnwrap(WallMinute(iso: "2026-11-15T08:00")), label: "steps:0",
                           packets: [[0x43, 0xFF]])
            try mac.recordRun(ts: try XCTUnwrap(WallMinute(iso: "2026-11-15T08:00")), status: "ok", battery: 80,
                              notesJSON: "{}")
        }

        let history = try RingHistory.inMemory()
        let now = try XCTUnwrap(WallMinute(iso: "2026-11-16T07:30"))
        let report = try history.importPhoneBackup(atPath: backup, now: now)
        XCTAssertFalse(report.alreadyImported)
        XCTAssertEqual(report.sourceName, "ring-2026-11-15.db")
        XCTAssertEqual(report.tables["sleep_sessions"]?.added, 1)
        XCTAssertEqual(report.tables["sleep_stages"]?.added, 2)
        XCTAssertEqual(report.tables["samples"]?.added, 14)
        XCTAssertEqual(report.tables["raw_packets"]?.added, 1)
        XCTAssertEqual(report.tables["sync_runs"]?.added, 1)
        XCTAssertEqual(report.rowsAdded, 19)
        XCTAssertFalse(history.database.deletesBlocked)

        let day = try XCTUnwrap(RingDay(iso: "2026-11-15"))
        XCTAssertNotNil(try history.sleepRecord(for: day))
        XCTAssertEqual(try history.metrics(for: day).restingHR, 56)

        let again = try history.importPhoneBackup(atPath: backup, now: now)
        XCTAssertTrue(again.alreadyImported)
        XCTAssertEqual(again.sha256, report.sha256)
        XCTAssertEqual(again.rowsAdded, 0)
        XCTAssertEqual(try history.database.historyImports().count, 1)
    }

    /// A synthetic temperature frame (docs/PROTOCOL.md §7.2): one day block, days_ago, parameter 0x1E and
    /// 48 half-hour values, with its CRC-16/MODBUS.
    static func temperatureFrame(daysAgo: UInt8) -> [UInt8] {
        var payload: [UInt8] = [daysAgo, 0x1E]
        for i in 0..<48 { payload.append(UInt8(150 + Int(daysAgo) + i % 10)) }
        let crc = RingChecksum.crc16Modbus(payload)
        var bytes: [UInt8] = [0xBC, 0x25, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)]
        bytes.append(UInt8(crc & 0xFF))
        bytes.append(UInt8(crc >> 8))
        return bytes + payload
    }

    func testAMacBackupWithThreeTemperatureFramesGivesAllThreeDays() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-import-temp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // The R09 answers the temperature request with three frames, days_ago 02, 01 and 00; the Mac
        // stores each as its own big:temp raw row and decodes all three.
        let at = try XCTUnwrap(WallMinute(iso: "2026-11-16T08:00"))
        let frames = [UInt8(2), 1, 0].map { Self.temperatureFrame(daysAgo: $0) }
        let backup = dir.appendingPathComponent("ring-2026-11-16.db").path
        do {
            let mac = try RingDatabase(path: backup)
            let stored = try RingIngestor(store: mac, decoder: RingDecodeAdapter())
                .record(label: "big:temp", packets: frames, at: at)
            XCTAssertEqual(stored.rows, ["temp": 144])
        }

        let history = try RingHistory.inMemory()
        let report = try history.importPhoneBackup(atPath: backup, now: try XCTUnwrap(WallMinute(iso: "2026-11-16T09:00")))
        XCTAssertEqual(report.tables["raw_packets"]?.added, 3)
        XCTAssertEqual(report.tables["samples"]?.added, 144)

        func temps(_ day: String) throws -> [SeriesPoint] {
            let d = try XCTUnwrap(RingDay(iso: day))
            return try history.database.series(kind: "temp", start: d.midnight, end: try XCTUnwrap(d.adding(days: 1)).midnight)
        }
        let days = ["2026-11-14", "2026-11-15", "2026-11-16"]
        let imported = try days.map { try temps($0) }
        XCTAssertEqual(imported.map(\.count), [48, 48, 48])
        XCTAssertEqual(imported[0].first?.value, 35.2)   // days_ago 02: 152 / 10 + 20
        XCTAssertEqual(imported[2].first?.value, 35.0)   // days_ago 00: 150 / 10 + 20

        // The phone decodes the imported raw rows itself: a re-parse gives the same three days.
        let reparse = try history.reparse()
        XCTAssertEqual(reparse.errors, [])
        XCTAssertEqual(reparse.totals["temp"], 144)
        XCTAssertEqual(try days.map { try temps($0) }, imported)

        // The same frames stored as three separate reply batches, with no decoded rows in the backup,
        // decode the same way on the phone.
        let rawOnly = dir.appendingPathComponent("ring-2026-11-17.db").path
        do {
            let mac = try RingDatabase(path: rawOnly)
            for frame in frames {
                try mac.addRaw(syncedAt: at, label: "big:temp", packets: [frame])
            }
        }
        let phone = try RingHistory.inMemory()
        let second = try phone.importPhoneBackup(atPath: rawOnly, now: try XCTUnwrap(WallMinute(iso: "2026-11-17T09:00")))
        XCTAssertEqual(second.tables["raw_packets"]?.added, 3)
        XCTAssertEqual(try phone.reparse().totals["temp"], 144)
        for (day, expected) in zip(days, imported) {
            let d = try XCTUnwrap(RingDay(iso: day))
            let got = try phone.database.series(kind: "temp", start: d.midnight, end: try XCTUnwrap(d.adding(days: 1)).midnight)
            XCTAssertEqual(got, expected, day)
        }
    }
}
