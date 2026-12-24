// RingIngestTests: ingest.py's routing and batch replay, compared over made-up raw rows.
// Golden: Tests/Golden/ingest_reparse.json, written by tools/make_reparse_golden.py (synthetic only).
import Foundation
import XCTest
import RingTime
@testable import RingIngest
@testable import RingStore
@testable import RingTestSupport

final class ReparseGoldenTests: XCTestCase {
    private func loadStore(_ golden: JSON) throws -> RingDatabase {
        let store = try RingDatabase.inMemory()
        for r in golden["raw"].array {
            try store.connection.execute(
                "INSERT INTO raw_packets (id, synced_at, label, hex, batch) VALUES (?,?,?,?,?)",
                [.integer(Int64(try XCTUnwrap(r[0].int))), .text(try XCTUnwrap(r[1].string)),
                 .text(try XCTUnwrap(r[2].string)), .text(try XCTUnwrap(r[3].string)),
                 r[4].int.map { SQLValue.integer(Int64($0)) } ?? SQLValue.null])
        }
        for r in golden["before"].array {
            try store.connection.execute("INSERT INTO samples VALUES (?,?,?)",
                                         [.text(try XCTUnwrap(r[0].string)), .text(try XCTUnwrap(r[1].string)),
                                          .real(try XCTUnwrap(r[2].double))])
        }
        return store
    }

    func testBatchesAreGroupedLikeIngestPy() throws {
        let golden = try Golden.load("ingest_reparse.json")
        let store = try loadStore(golden)
        let batches = try RingIngestor.rawBatches(in: store)
        let got: [JSON] = batches.map { b -> JSON in
            JSON.array([JSON.string(b.label), JSON.string(b.syncedAt),
                        JSON.array((b.packets ?? []).map { JSON.string(PacketHex.encode($0)) })])
        }
        XCTAssertEqual(JSON.array(got), golden["batches"])
    }

    func testReparseLeavesTheSameRowsAsIngestPy() throws {
        let golden = try Golden.load("ingest_reparse.json")
        let store = try loadStore(golden)
        let result = try RingIngestor(store: store, decoder: StandInDecoder()).reparse()

        let totals = JSON.object(result.totals.mapValues { JSON.number(Double($0)) })
        XCTAssertEqual(totals, golden["totals"])
        // Only "label@synced_at" is compared: the text after it is host-specific.
        let prefixes = result.errors.map { error -> JSON in
            let head = error.split(separator: " ").first.map(String.init) ?? ""
            return JSON.string(head.hasSuffix(":") ? String(head.dropLast()) : head)
        }
        XCTAssertEqual(JSON.array(prefixes), golden["errors"])

        let queries: [String: SQL] = [
            "samples": "SELECT kind, ts, value FROM samples ORDER BY kind, ts",
            "sleep_sessions": "SELECT start, end, wake_day FROM sleep_sessions ORDER BY start",
            "sleep_stages": "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts",
            "past_samples": "SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts, value",
            "past_sleep": "SELECT start, end, wake_day, stages, why FROM past_sleep ORDER BY start, end, stages",
        ]
        for (name, sql) in queries {
            XCTAssertEqual(Golden.rows(try store.connection.query(sql)), golden["tables"][name], name)
        }
        // Raw rows are never touched by a re-parse.
        XCTAssertEqual(try store.rawPackets().count, golden["raw"].array.count)

        // A second re-parse gives the same rows.
        _ = try RingIngestor(store: store, decoder: StandInDecoder()).reparse()
        for (name, sql) in queries {
            XCTAssertEqual(Golden.rows(try store.connection.query(sql)), golden["tables"][name], name)
        }
    }

    /// #127: rows with no raw reply behind them are rebuilt away, and stay in the past tables (as
    /// tests/test_keep_every_night.py checks for ingest.py).
    func testARebuildKeepsEveryReadingAndNightItDrops() throws {
        let store = try RingDatabase.inMemory()
        let t = try XCTUnwrap(WallMinute(iso: "2026-11-14T03:00"))
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t, value: 55), SeriesPoint(ts: t.adding(minutes: 5)!, value: 0)])
        let start = try XCTUnwrap(WallMinute(iso: "2026-11-13T23:00"))
        try store.upsertSleep([SleepSession(start: start, end: try XCTUnwrap(WallMinute(iso: "2026-11-14T07:00")), stages: [
            SleepStage(start: nil, stage: "light", minutes: 300), SleepStage(start: nil, stage: "deep", minutes: 180)])])
        for _ in 0..<2 {
            _ = try RingIngestor(store: store, decoder: StandInDecoder()).reparse()
            XCTAssertEqual(try store.connection.query("SELECT kind, ts, value, why FROM past_samples"),
                           [[.text("hr"), .text("2026-11-14T03:00"), .real(55), .text("rebuild")]])
            XCTAssertEqual(try store.connection.query("SELECT start, end, stages, why FROM past_sleep"),
                           [[.text("2026-11-13T23:00"), .text("2026-11-14T07:00"),
                             .text("2026-11-13T23:00|light|300;2026-11-14T04:00|deep|180"), .text("rebuild")]])
            XCTAssertEqual(try store.connection.scalar("SELECT COUNT(*) FROM sleep_sessions")?.int, 0)
        }
    }
}
