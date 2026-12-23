// RingIngestTests: labels, the live path (store raw first, then decode) and re-parse safety.
// Hand-made bytes only; the stand-in decoder's rules are in StandInDecoder.swift.
import Foundation
import XCTest
import RingTime
@testable import RingIngest
@testable import RingStore

final class IngestTests: XCTestCase {
    private let at = WallMinute(iso: "2026-11-10T08:00")!
    private let day = RingDay(iso: "2026-11-10")!

    func testModuleNamesItsSourceOfTruth() {
        XCTAssertEqual(RingIngestModule.sourceOfTruth, "ingest.py")
    }

    func testLabelsRoundTrip() {
        let labels: [RingLabel] = [.steps(daysAgo: 3), .heartRate(day), .hrv(day), .stress(day), .big("sleep")]
        XCTAssertEqual(labels.map(\.text), ["steps:3", "hr:2026-11-10", "hrv:2026-11-10", "stress:2026-11-10", "big:sleep"])
        for label in labels {
            XCTAssertEqual(RingLabel(text: label.text), label)
        }
        XCTAssertNil(RingLabel(text: "hr:not-a-day"))
        XCTAssertNil(RingLabel(text: "steps:-1"))
        XCTAssertNil(RingLabel(text: "battery"))
        XCTAssertEqual(RingLabel(text: "hr:2026-11-10T13:45"), .heartRate(day))
        XCTAssertEqual(RingLabel.kind(of: "big:spo2"), "big")
        XCTAssertEqual(RingLabel.kind(of: "steps"), "steps")
        XCTAssertEqual(RingLabel.kind(of: ""), "")
    }

    /// Issue 191: a label may end in "@ring+<minutes>" / "@ring-<minutes>", how far the ring's clock was
    /// ahead of the phone's. The good and bad endings both sides agree on are in LabelEndingGoldenTests.
    func testALabelCarriesTheRingClocksDifferenceWhenItIsNotZero() {
        XCTAssertEqual(RingLabel.text("hrv:2026-11-10", ringMinutes: 1020), "hrv:2026-11-10@ring+1020")
        XCTAssertEqual(RingLabel.text("hrv:2026-11-10", ringMinutes: -780), "hrv:2026-11-10@ring-780")
        XCTAssertEqual(RingLabel.text("big:sleep", ringMinutes: 0), "big:sleep")
        for bad in [7, 1575, -1575, Int.max, Int.min] { XCTAssertNil(RingLabel.text("big:sleep", ringMinutes: bad), "\(bad)") }
        for label: RingLabel in [.steps(daysAgo: 3), .heartRate(day), .hrv(day), .stress(day), .big("sleep")] {
            for minutes in [-1560, -60, 15, 345, 1560] {
                let text = RingLabel.text(label.text, ringMinutes: minutes)!
                XCTAssertEqual(RingLabel(text: text), label, text)
                XCTAssertEqual(RingLabel.base(text), label.text)
                XCTAssertEqual(RingLabel.split(text)?.ringMinutes, minutes)
                XCTAssertEqual(RingLabel.kind(of: text), RingLabel.kind(of: label.text))
            }
        }
        XCTAssertEqual(RingLabel.day(in: "hr:2026-11-10@ring+60"), day)
        XCTAssertNil(RingLabel.split("big:sleep")?.ringMinutes)
        XCTAssertNil(RingLabel.split("big:sleep@not-a-difference"))
        XCTAssertNil(RingLabel.day(in: "hr:2026-11-10@2026-11-11T01:30"))
    }

    func testDayForCountsBackFromTheRequestTime() {
        let late = WallMinute(iso: "2026-11-10T23:59")!
        XCTAssertEqual(RingLabel.dayFor(daysAgo: 0, at: late), day)
        XCTAssertEqual(RingLabel.dayFor(daysAgo: 1, at: late)?.iso, "2026-11-09")
        XCTAssertEqual(RingLabel.dayFor(daysAgo: 10, at: WallMinute(iso: "2026-03-05T00:10")!)?.iso, "2026-02-23")
    }

    func testRecordStoresRawThenRows() throws {
        let store = try RingDatabase.inMemory()
        let decoder = StandInDecoder()
        let ingestor = RingIngestor(store: store, decoder: decoder)
        let result = try ingestor.record(label: RingLabel.heartRate(day).text,
                                         packets: [[0x15, 0x0C, 0x3C], [0x15, 0x0D, 0x3E]], at: at)
        XCTAssertEqual(result.batch, 1)
        XCTAssertEqual(result.rows, ["hr": 2])
        XCTAssertEqual(try store.rawPackets().map(\.hex), ["15 0c 3c", "15 0d 3e"])
        XCTAssertEqual(try store.series(kind: "hr", start: day.midnight, end: day.midnight.adding(days: 1)!)
            .map { "\($0.ts.iso)=\($0.value)" }, ["2026-11-10T01:00=60.0", "2026-11-10T01:05=62.0"])
    }

    func testBadLabelKeepsTheRawReply() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store, decoder: StandInDecoder())
        XCTAssertThrowsError(try ingestor.record(label: "hr:yesterday", packets: [[0x15, 0x01, 0x50]], at: at)) {
            XCTAssertEqual($0 as? IngestError, .badLabel("hr:yesterday"))
        }
        XCTAssertEqual(try store.rawPackets().map(\.label), ["hr:yesterday"])
        XCTAssertTrue(try store.connection.query("SELECT * FROM samples").isEmpty)
    }

    func testUnknownLabelWritesNothing() throws {
        let store = try RingDatabase.inMemory()
        let decoder = StandInDecoder()
        let rows = try RingIngestor(store: store, decoder: decoder).ingest(label: "battery", packets: [[0x03, 0x50]], at: at)
        XCTAssertEqual(rows, [:])
        XCTAssertTrue(decoder.calls.isEmpty)
    }

    func testBigDataRoutesByFrameType() throws {
        let store = try RingDatabase.inMemory()
        let decoder = StandInDecoder()
        let rows = try RingIngestor(store: store, decoder: decoder).ingest(label: "big:all", packets: [
            [0xBC, 0x2A, 0x00, 0x01, 0x60],          // SpO2
            [0xBC, 0x25, 0x00, 0x02, 0x21],          // temperature (33.5, inside RingIngestor.plausible)
            [0xBC, 0x27, 0x01, 0x8A, 0x1E, 0x3C],    // sleep
            [0xBC, 0x31, 0x00, 0x00, 0x00],          // another type: ignored
            [0xBC],                                  // too short to be a frame: dropped by reassembly
        ], at: at)
        XCTAssertEqual(rows, ["spo2": 1, "temp": 1, "sleep_sessions": 1])
        XCTAssertEqual(decoder.calls.map(\.0), ["reassemble", "spo2", "temp", "sleep"])
        // Days count back from `at`'s day.
        XCTAssertEqual(try store.connection.query("SELECT kind, ts, value FROM samples ORDER BY kind"), [
            [.text("spo2"), .text("2026-11-10T01:00"), .real(96)],
            [.text("temp"), .text("2026-11-10T01:00"), .real(33.5)],
        ])
        XCTAssertEqual(try store.sleepForDay(day)?.start.iso, "2026-11-09T23:00")
    }

    func testReparseInsideNoDeletesChangesNothing() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store, decoder: StandInDecoder())
        try ingestor.record(label: "hr:2026-11-10", packets: [[0x15, 0x0C, 0x3C]], at: at)
        try store.upsertSeries(kind: "battery", rows: [SeriesPoint(ts: at, value: 70)])
        XCTAssertThrowsError(try store.withNoDeletes { try ingestor.reparse() })
        XCTAssertEqual(try store.connection.scalar("SELECT COUNT(*) FROM samples")?.int, 2)
        XCTAssertFalse(store.connection.inTransaction)
    }

    func testReparseStopsWhenSQLiteRollsItsTransactionBack() throws {
        let store = try RingDatabase.inMemory()
        let decoder = RollbackDecoder()
        let ingestor = RingIngestor(store: store, decoder: decoder)
        try ingestor.record(label: "hr:2026-11-10", packets: [[0x15, 0x0C, 0x3C]], at: at)
        try ingestor.record(label: "hr:2026-11-11", packets: [[0x15, 0x0D, 0x3E]], at: at)
        let query: SQL = "SELECT kind, ts, value FROM samples ORDER BY kind, ts"
        let before = try store.connection.query(query)
        XCTAssertEqual(before.count, 2)
        decoder.connection = store.connection
        XCTAssertThrowsError(try ingestor.reparse()) { error in
            XCTAssertEqual((error as? SQLiteError)?.isTransactionLost, true, "\(error)")
        }
        XCTAssertFalse(store.connection.inTransaction)
        // Nothing the replay decoded after the rollback was written: the old rows are all there is.
        XCTAssertEqual(try store.connection.query(query), before)
    }

    func testFrameFilterSkipsFramesAndCountsThem() throws {
        let store = try RingDatabase.inMemory()
        let decoder = StandInDecoder()
        let rows = try RingIngestor(store: store, decoder: decoder).ingest(label: "big:all", packets: [
            [0xBC, 0x2A, 0x00, 0x01, 0x60],
            [0xBC, 0x27, 0x01, 0x8A, 0x1E, 0x3C],
        ], at: at, keepFrame: { $0[1] != 0x27 })
        XCTAssertEqual(rows, ["spo2": 1, "skipped_frames": 1])
        XCTAssertNil(try store.sleepForDay(day))
    }

    func testUnreadableRawRowIsReportedAndReplayGoesOn() throws {
        let store = try RingDatabase.inMemory()
        try store.connection.execute("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)",
                                     [.text("2026-11-10T08:00"), .text("hr:2026-11-10"), .text("zz"), .integer(1)])
        try store.connection.execute("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)",
                                     [.text("2026-11-10T08:00"), .text("hrv:2026-11-10"), .text("39 06 28"), .integer(2)])
        let result = try RingIngestor(store: store, decoder: StandInDecoder()).reparse()
        XCTAssertEqual(result.totals, ["hrv": 1])
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertTrue(result.errors[0].hasPrefix("hr:2026-11-10@2026-11-10T08:00: "), result.errors[0])
    }

    func testReparseKeepsBatteryAndRebuildsDerivedKinds() throws {
        XCTAssertEqual(RingIngestor.derivedKinds,
                       ["steps", "calories", "distance", "hr", "hrv", "stress", "spo2", "temp"])
        let store = try RingDatabase.inMemory()
        for kind in RingIngestor.derivedKinds + ["battery"] {
            try store.upsertSeries(kind: kind, rows: [SeriesPoint(ts: at, value: 1)])
        }
        let result = try RingIngestor(store: store, decoder: StandInDecoder()).reparse()
        XCTAssertEqual(result, ReparseResult(totals: [:], errors: []))
        XCTAssertEqual(try store.connection.query("SELECT kind FROM samples"), [[.text("battery")]])
    }
}
