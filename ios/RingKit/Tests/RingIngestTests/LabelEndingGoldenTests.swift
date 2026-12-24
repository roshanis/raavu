// RingIngestTests: the "@ring+<minutes>" / "@ring-<minutes>" label ending (issue 191), read from
// Tests/Golden/ring-label-endings.json, the same cases tests/test_future_readings.py reads, so the phone and
// the reference agree on which endings are good and where the 24-hour and 30-day checks fall. Synthetic data only.
import Foundation
import XCTest
import RingTime
@testable import RingIngest
@testable import RingStore
@testable import RingTestSupport

final class LabelEndingGoldenTests: XCTestCase {
    private func hex(_ text: String) -> [UInt8] {
        stride(from: 0, to: text.count, by: 2).map { i in
            let start = text.index(text.startIndex, offsetBy: i)
            return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    func testEveryEndingIsReadAsTheReferenceReadsIt() throws {
        let cases = try Golden.load("ring-label-endings.json")["endings"].array
        XCTAssertGreaterThan(cases.count, 20)
        for c in cases {
            let label = try XCTUnwrap(c["label"].string)
            if c["bad"] == .bool(true) {
                XCTAssertNil(RingLabel.split(label), label)
                XCTAssertNil(RingLabel(text: label), label)
            } else {
                let parts = try XCTUnwrap(RingLabel.split(label), label)
                let minutes = try XCTUnwrap(c["ring_minutes"].int)
                XCTAssertEqual(parts.ringMinutes ?? 0, minutes, label)
                XCTAssertEqual(parts.base, String(label.prefix { $0 != "@" }), label)
            }
        }
    }

    func testTheTwentyFourHourCheckCountsOnTheRingsClockLiveAndOnReparse() throws {
        let cases = try Golden.load("ring-label-endings.json")["replays"].array
        XCTAssertEqual(cases.count, 6)
        for c in cases {
            let label = try XCTUnwrap(c["label"].string)
            let at = try XCTUnwrap(c["synced_at"].string.flatMap(WallMinute.init(iso:)))
            let packets = c["packets"].array.compactMap(\.string).map(hex)
            let want = c["steps"].array.compactMap(\.string)
            let store = try RingDatabase.inMemory()
            let ingestor = RingIngestor(store: store)
            let steps = { try store.connection.query("SELECT ts FROM samples WHERE kind = 'steps' ORDER BY ts")
                .compactMap { $0.first?.string } }
            XCTAssertEqual(try ingestor.record(label: label, packets: packets, at: at).rows, ["steps": want.count], label)
            XCTAssertEqual(try steps(), want, label)
            _ = try ingestor.reparse()
            XCTAssertEqual(try steps(), want, "\(label): the replay")
        }
    }

    func testThirtyDayLimitOnTheRingClockLiveAndOnReplay() throws {
        let cases = try Golden.load("ring-label-endings.json")["past_replays"].array
        XCTAssertEqual(cases.count, 6)
        for c in cases {
            let label = try XCTUnwrap(c["label"].string)
            let at = try XCTUnwrap(c["synced_at"].string.flatMap(WallMinute.init(iso:)))
            let packets = c["packets"].array.compactMap(\.string).map(hex)
            let store = try RingDatabase.inMemory()
            let ingestor = RingIngestor(store: store)
            try ingestor.record(label: label, packets: packets, at: at)
            for replay in [false, true] {
                if replay { XCTAssertEqual(try ingestor.reparse().errors, []) }
                let db = store.connection
                let kept = try db.query("SELECT ts FROM samples WHERE kind='steps' UNION ALL SELECT end FROM sleep_sessions")
                let past = try db.query("SELECT ts FROM past_samples WHERE kind='steps' UNION ALL SELECT end FROM past_sleep")
                XCTAssertEqual(kept.compactMap { $0.first?.string }, c["kept"].array.compactMap(\.string), label)
                XCTAssertEqual(past.compactMap { $0.first?.string }, c["past"].array.compactMap(\.string), label)
                if label.hasPrefix("held:") {
                    XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM samples")?.int, 0, label)
                    XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM past_samples")?.int, 0, label)
                }
                XCTAssertEqual(try store.connection.scalar("SELECT COUNT(*) FROM raw_packets")?.int, packets.count)
            }
        }
    }

    /// A malformed ending is a bad label: the raw reply is kept, nothing is decoded, and a replay reports it.
    func testABadEndingKeepsTheRawReplyAndIsReported() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store)
        let replay = try Golden.load("ring-label-endings.json")["replays"][0]
        let packets = replay["packets"].array.compactMap(\.string).map(hex)
        let at = WallMinute(iso: "2025-06-20T09:30")!
        let label = "steps:0@2025-06-20T09:30"   // the first try's ending (a time), never released
        XCTAssertThrowsError(try ingestor.ingest(label: label, packets: packets, at: at)) { error in
            XCTAssertEqual(error as? IngestError, .badLabel(label))
        }
        XCTAssertThrowsError(try ingestor.record(label: label, packets: packets, at: at))
        XCTAssertEqual(try store.connection.query("SELECT id FROM raw_packets").count, packets.count)
        XCTAssertEqual(try store.connection.scalar("SELECT COUNT(*) FROM samples")?.int, 0)
        let result = try ingestor.reparse()
        XCTAssertEqual(result.errors.count, 1)
    }
}
