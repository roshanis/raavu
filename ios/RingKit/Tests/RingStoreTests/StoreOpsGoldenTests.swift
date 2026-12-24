// RingStoreTests: the store.py rules, replayed from a script of synthetic writes.
// Golden: Tests/Golden/store_ops.json, written by tools/make_store_golden.py (synthetic only).
import Foundation
import XCTest
import RingTime
@testable import RingStore
@testable import RingTestSupport

final class StoreOpsGoldenTests: XCTestCase {
    private func minute(_ value: JSON) throws -> WallMinute {
        try XCTUnwrap(value.string.flatMap(WallMinute.init(iso:)), "not a minute: \(value)")
    }

    private func day(_ text: String) throws -> RingDay {
        try XCTUnwrap(RingDay(iso: text))
    }

    /// Replays the golden's script; returns add_raw's batch numbers.
    private func replay(_ ops: [JSON], into store: RingDatabase) throws -> [Int64] {
        var batches: [Int64] = []
        for op in ops {
            switch op["op"].string ?? "" {
            case "series":
                let rows = try op["rows"].array.map { SeriesPoint(ts: try minute($0[0]), value: try XCTUnwrap($0[1].double)) }
                try store.upsertSeries(kind: try XCTUnwrap(op["kind"].string), rows: rows)
            case "steps":
                try store.upsertSteps(try op["rows"].array.map {
                    StepRow(start: try minute($0[0]), steps: try XCTUnwrap($0[1].int),
                            calories: try XCTUnwrap($0[2].int), distance: try XCTUnwrap($0[3].int))
                })
            case "sleep":
                try store.upsertSleep(try op["sessions"].array.map { s in
                    SleepSession(start: try minute(s["start"]), end: try minute(s["end"]),
                                 stages: try s["stages"].array.map { st -> SleepStage in
                                     let start: WallMinute? = st[0].isNull ? nil : WallMinute(iso: st[0].string ?? "")
                                     return SleepStage(start: start, stage: try XCTUnwrap(st[1].string),
                                                       minutes: try XCTUnwrap(st[2].int))
                                 })
                })
            case "raw":
                let packets = try op["packets"].array.map { try XCTUnwrap(PacketHex.decode(try XCTUnwrap($0.string))) }
                batches.append(try store.addRaw(syncedAt: try minute(op["synced_at"]),
                                                label: try XCTUnwrap(op["label"].string), packets: packets))
            case "run":
                try store.recordRun(ts: try minute(op["ts"]), status: try XCTUnwrap(op["status"].string),
                                    battery: op["battery"].int, notesJSON: try XCTUnwrap(op["notes_json"].string))
            case "battery":
                try store.addBattery(ts: try minute(op["ts"]), percent: try XCTUnwrap(op["percent"].int),
                                     charging: op["charging"].bool, source: try XCTUnwrap(op["source"].string))
            case "note":
                let r = op["row"]
                try store.saveNote(MorningNote(
                    day: try day(try XCTUnwrap(r["day"].string)), createdAt: try minute(r["created_at"]),
                    facts: try XCTUnwrap(r["facts"].string), noteValues: try XCTUnwrap(r["note_values"].string),
                    plain: try XCTUnwrap(r["plain"].string), fixed: try XCTUnwrap(r["fixed"].string),
                    source: try XCTUnwrap(r["source"].string), aiText: r["ai_text"].string,
                    reason: try XCTUnwrap(r["reason"].string), sent: r["sent"].string,
                    sentInstructions: r["sent_instructions"].string, sentAt: r["sent_at"].string))
            default:
                XCTFail("unknown op \(op)")
            }
        }
        return batches
    }

    private func sleepJSON(_ s: SleepSession?) -> JSON {
        guard let s else { return .null }
        return .object([
            "start": .string(s.start.iso), "end": .string(s.end.iso),
            "stages": .array(s.stages.map { st -> JSON in
                JSON.array([.string(st.start?.iso ?? ""), .string(st.stage), .number(Double(st.minutes))])
            }),
        ])
    }

    private func optional(_ v: Int?) -> JSON { v.map { JSON.number(Double($0)) } ?? JSON.null }
    private func optional(_ v: Double?) -> JSON { v.map { JSON.number($0) } ?? JSON.null }

    func testScriptLeavesTheSameRowsAsStorePy() throws {
        let golden = try Golden.load("store_ops.json")
        let store = try RingDatabase.inMemory()
        let batches = try replay(golden["ops"].array, into: store)
        XCTAssertEqual(JSON.array(batches.map { JSON.number(Double($0)) }), golden["raw_batches"])

        let queries: [String: SQL] = [
            "samples": "SELECT kind, ts, value FROM samples ORDER BY kind, ts",
            "past_samples": "SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts, value",
            "past_sleep": "SELECT start, end, wake_day, stages, why FROM past_sleep ORDER BY start, end, stages",
            "sleep_sessions": "SELECT start, end, wake_day FROM sleep_sessions ORDER BY start",
            "sleep_stages": "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts",
            "raw_packets": "SELECT id, synced_at, label, hex, batch FROM raw_packets ORDER BY id",
            "sync_runs": "SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at",
            "battery_log": "SELECT ts, percent, charging, source FROM battery_log ORDER BY ts, source",
            "morning_notes": """
                SELECT day, created_at, facts, note_values, plain, fixed, source, ai_text, reason, \
                sent, sent_instructions, sent_at FROM morning_notes ORDER BY day
                """,
        ]
        XCTAssertEqual(Set(queries.keys), Set(golden["tables"].object.keys))
        for (name, sql) in queries {
            XCTAssertEqual(Golden.rows(try store.connection.query(sql)), golden["tables"][name], name)
        }
    }

    func testReadsMatchStorePy() throws {
        let golden = try Golden.load("store_ops.json")
        let store = try RingDatabase.inMemory()
        _ = try replay(golden["ops"].array, into: store)

        for q in golden["series"].array {
            let got = try store.series(kind: try XCTUnwrap(q[0].string), start: try minute(q[1]), end: try minute(q[2]))
            XCTAssertEqual(JSON.array(got.map { JSON.array([JSON.string($0.ts.iso), JSON.number($0.value)]) }), q[3], "\(q[0])")
        }
        for (text, expected) in golden["sleep_for_day"].object {
            XCTAssertEqual(sleepJSON(try store.sleepForDay(try day(text))), expected, text)
        }
        // day_metrics is checked through RingHistory.metrics(for:) in RingKitTests/StoreMetricsGoldenTests.
        for q in golden["synced_ok_since"].array {
            XCTAssertEqual(try store.syncedOK(since: try minute(q[0])), q[1].bool, "\(q[0])")
        }
        for q in golden["battery_history"].array {
            let since: WallMinute? = q[0].isNull ? nil : WallMinute(iso: q[0].string ?? "")
            let got = try store.batteryHistory(since: since).map { r -> JSON in
                .array([.string(r.ts), optional(r.percent), r.charging.map { JSON.bool($0) } ?? JSON.null, .string(r.source)])
            }
            XCTAssertEqual(JSON.array(got), q[1], "\(q[0])")
        }
        let note = try XCTUnwrap(try store.note(for: try day("2026-11-10")))
        XCTAssertEqual(note.plain, "A calm night.")
        XCTAssertEqual(note.source, "plain")
        XCTAssertNil(note.aiText)
        XCTAssertNil(try store.note(for: try day("2026-11-11")))
    }
}
