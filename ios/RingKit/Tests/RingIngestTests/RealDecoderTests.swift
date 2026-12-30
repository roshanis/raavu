// RingIngestTests: ingest with the real decoders (RingDecodeAdapter over RingDecode).
// Hand-made reply bytes only, in the layouts docs/PARSER-INTERFACE.md describes. The long
// end-to-end comparison with the Mac is RingKitTests/EndToEndTests.
import Foundation
import XCTest
import RingDecode
import RingTime
@testable import RingIngest
@testable import RingStore

final class RealDecoderTests: XCTestCase {
    private let at = WallMinute(iso: "2026-06-14T07:45")!

    /// A 16-byte reply: id + payload, zero padded, checksum in byte 15.
    private func uart(_ bytes: UInt8...) -> [UInt8] {
        var p = bytes + [UInt8](repeating: 0, count: 15 - bytes.count)
        p.append(UInt8(p.reduce(0) { ($0 + Int($1)) } & 0xFF))
        return p
    }

    private func frame(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        var crc: UInt16 = 0xFFFF
        for b in payload {
            crc ^= UInt16(b)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
        }
        let n = UInt16(payload.count)
        return [0xBC, type, UInt8(n & 0xFF), UInt8(n >> 8), UInt8(crc & 0xFF), UInt8(crc >> 8)] + payload
    }

    func testReadingsDatedInTheFutureAreNotStored() throws {
        // #116: a reading dated more than a day after the reply came from a wrong ring clock. The raw
        // reply is kept, and a re-parse drops it again. As tests/test_future_readings.py.
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store)
        // 300 steps at 08:00 on 2026-06-14 (today), on 2026-06-15 (within a day) and on 2027-06-14.
        let steps = [uart(0x43, 0xF0, 1, 0),
                     uart(0x43, 0x26, 0x06, 0x14, 32, 0, 3, 7, 0, 0x2C, 0x01, 0xFA, 0x00),
                     uart(0x43, 0x26, 0x06, 0x15, 32, 1, 3, 7, 0, 0x2C, 0x01, 0xFA, 0x00),
                     uart(0x43, 0x27, 0x06, 0x14, 32, 2, 3, 7, 0, 0x2C, 0x01, 0xFA, 0x00)]
        // at is 07:45, so 08:00 the next day is 1 day and 15 minutes ahead: dropped too.
        XCTAssertEqual(try ingestor.record(label: "steps:0", packets: steps, at: at).rows, ["steps": 1])
        let all = { try store.connection.query("SELECT ts FROM samples WHERE kind = 'steps' ORDER BY ts") }
        XCTAssertEqual(try all().count, 1)
        _ = try ingestor.reparse()
        XCTAssertEqual(try all().count, 1)
        XCTAssertEqual(try store.connection.query("SELECT id FROM raw_packets").count, steps.count)
        XCTAssertEqual(RingIngestor.notFuture([at, at.adding(minutes: 1440)!, at.adding(minutes: 1441)!],
                                              at: at) { $0 }, [at, at.adding(minutes: 1440)!])
    }

    func testDelayedSyncAfterTenDaysKeepsReadingsAndOvernightSleepOnScreen() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store)
        // Steps 10 days before `at` (2026-06-04T08:00) and today (2026-06-14T08:00).
        let steps = [uart(0x43, 0xF0, 1, 0),
                     uart(0x43, 0x26, 0x06, 0x04, 32, 0, 2, 7, 0, 0x2C, 0x01, 0xFA, 0x00),
                     uart(0x43, 0x26, 0x06, 0x14, 32, 1, 2, 7, 0, 0x2C, 0x01, 0xFA, 0x00)]
        XCTAssertEqual(try ingestor.record(label: "steps:0", packets: steps, at: at).rows, ["steps": 2])
        XCTAssertEqual(try store.connection.query("SELECT ts FROM samples WHERE kind = 'steps' ORDER BY ts"),
                       [[.text("2026-06-04T08:00")], [.text("2026-06-14T08:00")]])
        // Overnight V2 sleep 10 days ago crossing midnight (2026-06-03T23:30 -> 2026-06-04T07:30).
        let sleep10d = frame(0x27, [1, 10, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240])
        XCTAssertEqual(try ingestor.record(label: "big:sleep", packets: [sleep10d], at: at).rows, ["sleep_sessions": 1])
        XCTAssertEqual(try store.connection.query("SELECT start, end FROM sleep_sessions"),
                       [[.text("2026-06-03T23:30"), .text("2026-06-04T07:30")]])
        XCTAssertEqual(try store.connection.query("SELECT COUNT(*) FROM past_samples"), [[.integer(0)]])
        XCTAssertEqual(try store.connection.query("SELECT COUNT(*) FROM past_sleep"), [[.integer(0)]])
    }

    func testOvernightSleepCrossingThirtyDayCutoffStaysWholeWhenEndIsInsideWindow() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store)
        // `at` is 2026-06-14T07:45, so `at - 30d` is 2026-05-15T07:45.
        // Session 1 (daysAgo = 30): 2026-05-14T23:30 -> 2026-05-15T08:00 (start < cutoff, end >= cutoff -> kept).
        let crossing = frame(0x27, [1, 30, 10, 0x82, 0x05, 0xE0, 0x01, 2, 250, 3, 250, 2, 10])
        XCTAssertEqual(try ingestor.record(label: "big:sleep", packets: [crossing], at: at).rows, ["sleep_sessions": 1])
        XCTAssertEqual(try store.connection.query("SELECT start, end FROM sleep_sessions"),
                       [[.text("2026-05-14T23:30"), .text("2026-05-15T08:00")]])
        XCTAssertEqual(try store.connection.query("SELECT COUNT(*) FROM past_sleep"), [[.integer(0)]])

        // Session 2 (daysAgo = 31): 2026-05-13T23:30 -> 2026-05-14T07:30 (end < cutoff -> quarantined in past_sleep).
        let older = frame(0x27, [1, 31, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240])
        XCTAssertEqual(try ingestor.record(label: "big:sleep", packets: [older], at: at).rows, ["sleep_sessions": 0])
        XCTAssertEqual(try store.connection.query("SELECT start, end FROM sleep_sessions"),
                       [[.text("2026-05-14T23:30"), .text("2026-05-15T08:00")]])
        XCTAssertEqual(try store.connection.query("SELECT start, end, why FROM past_sleep"),
                       [[.text("2026-05-13T23:30"), .text("2026-05-14T07:30"), .text("stale")]])
    }

    /// The 07:45 slot of 15 May ends at 08:00, against 30 days before a reply of 14 June.
    func testASlotIsTooOldOnlyOnceItsEndIs() throws {
        for (late, kept) in [(-14, true), (0, true), (1, false)] {
            let store = try RingDatabase.inMemory()
            let ingestor = RingIngestor(store: store)
            let packets = [uart(0x43, 0xF0, 1, 0), uart(0x43, 0x26, 0x05, 0x15, 31, 0, 1, 7, 0, 0x2C, 0x01, 0xFA, 0x00)]
            XCTAssertEqual(try ingestor.record(label: "steps:0", packets: packets, at: at.adding(minutes: 15 + late)!).rows,
                           ["steps": kept ? 1 : 0], "\(late)")
            for _ in 0..<2 {
                XCTAssertEqual(try store.connection.query("SELECT ts FROM samples WHERE kind = 'steps'").count, kept ? 1 : 0)
                XCTAssertEqual(try store.connection.query("SELECT ts FROM past_samples WHERE kind = 'steps'").count, kept ? 0 : 1)
                _ = try ingestor.reparse()
            }
        }
    }

    /// 0 steps is a reading, also from a ring with a wrong clock. Calories are missing, not zero, without the header.
    func testAStaleSlotWithNoStepsIsSetAsideToo() throws {
        let slot = uart(0x43, 0x00, 0x01, 0x01, 32, 0, 1, 0, 0, 0, 0, 0, 0)
        for (packets, kinds) in [([uart(0x43, 0xF0, 1, 0), slot], ["calories", "distance", "steps"]),
                                 ([slot], ["distance", "steps"])] {
            let store = try RingDatabase.inMemory()
            let ingestor = RingIngestor(store: store)
            XCTAssertEqual(try ingestor.record(label: "steps:0", packets: packets, at: at).rows, ["steps": 0])
            let expected = kinds.map { [SQLValue.text($0), .text("2000-01-01T08:00"), .real(0), .text("stale")] }
            for _ in 0..<2 {
                XCTAssertEqual(try store.connection.query("SELECT kind, ts, value, why FROM past_samples ORDER BY kind"),
                               expected)
                XCTAssertEqual(try store.connection.query("SELECT ts FROM samples").count, 0)
                _ = try ingestor.reparse()
            }
        }
    }

    func testStaleYear2000And255DayReadingsAreQuarantinedToPastTablesAndPreservedAcrossReparse() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store)
        // 2026-06-14T08:00 (valid), 2000-01-01T08:00 (dead-battery clock reset), and 2026-05-15T07:45 (it starts exactly 30 days before).
        let steps = [uart(0x43, 0xF0, 1, 0),
                     uart(0x43, 0x26, 0x06, 0x14, 32, 0, 3, 7, 0, 0x2C, 0x01, 0xFA, 0x00),
                     uart(0x43, 0x00, 0x01, 0x01, 32, 1, 3, 7, 0, 0x2C, 0x01, 0xFA, 0x00),
                     uart(0x43, 0x26, 0x05, 0x15, 31, 2, 3, 7, 0, 0x2C, 0x01, 0xFA, 0x00)]
        XCTAssertEqual(try ingestor.record(label: "steps:0", packets: steps, at: at).rows, ["steps": 2])
        let expectedSteps: [[SQLValue]] = [[.text("2026-05-15T07:45")], [.text("2026-06-14T08:00")]]
        XCTAssertEqual(try store.connection.query("SELECT ts FROM samples WHERE kind = 'steps' ORDER BY ts"),
                       expectedSteps)

        // Corrupt 0xFF (255-day) SpO2 and sleep frames: excluded from active tables, quarantined in past tables.
        var spo2Payload: [UInt8] = [0xFF] + [UInt8](repeating: 0, count: 48)
        spo2Payload[1] = 98; spo2Payload[2] = 98
        let spo2 = frame(0x2A, spo2Payload)
        XCTAssertEqual(try ingestor.record(label: "big:spo2", packets: [spo2], at: at).rows, ["spo2": 0])
        XCTAssertEqual(try store.connection.query("SELECT ts FROM samples WHERE kind = 'spo2'").count, 0)

        let staleSleep = frame(0x27, [1, 0xFF, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240])
        XCTAssertEqual(try ingestor.record(label: "big:sleep", packets: [staleSleep], at: at).rows, ["sleep_sessions": 0])
        XCTAssertEqual(try store.connection.query("SELECT start FROM sleep_sessions").count, 0)

        let expectedPastSamples: [[SQLValue]] = [
            [.text("calories"), .text("2000-01-01T08:00"), .real(7), .text("stale")],
            [.text("distance"), .text("2000-01-01T08:00"), .real(250), .text("stale")],
            [.text("spo2"), .text("2025-10-02T00:00"), .real(98), .text("stale")],
            [.text("steps"), .text("2000-01-01T08:00"), .real(300), .text("stale")],
        ]
        let expectedPastSleep: [[SQLValue]] = [
            [.text("2025-10-01T23:30"), .text("2025-10-02T07:30"), .text("stale")],
        ]
        XCTAssertEqual(try store.connection.query("SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts"),
                       expectedPastSamples)
        XCTAssertEqual(try store.connection.query("SELECT start, end, why FROM past_sleep ORDER BY start"),
                       expectedPastSleep)
        let expectedRawCount = steps.count + 2
        XCTAssertEqual(try store.connection.query("SELECT id FROM raw_packets").count, expectedRawCount)

        // Re-parse preserves active tables, past tables, and raw_packets identically.
        let result = try ingestor.reparse()
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(try store.connection.query("SELECT ts FROM samples WHERE kind = 'steps' ORDER BY ts"),
                       expectedSteps)
        XCTAssertEqual(try store.connection.query("SELECT start FROM sleep_sessions").count, 0)
        XCTAssertEqual(try store.connection.query("SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts"),
                       expectedPastSamples)
        XCTAssertEqual(try store.connection.query("SELECT start, end, why FROM past_sleep ORDER BY start"),
                       expectedPastSleep)
        XCTAssertEqual(try store.connection.query("SELECT id FROM raw_packets").count, expectedRawCount)

        // Exact boundary checks for partitionClockWindow: -30d and +1d stay; -30d-1m and +1d+1m drop.
        let exactPast = at.adding(minutes: -RingIngestor.pastLimitMinutes)!
        let tooOld = exactPast.adding(minutes: -1)!
        let exactFuture = at.adding(minutes: RingIngestor.futureLimitMinutes)!
        let tooNew = exactFuture.adding(minutes: 1)!
        let split = RingIngestor.partitionClockWindow([tooOld, exactPast, at, exactFuture, tooNew], at: at,
                                                      pastEnd: { $0 }, futureStart: { $0 })
        XCTAssertEqual(split.kept, [exactPast, at, exactFuture])
        XCTAssertEqual(split.stale, [tooOld])
    }

    func testDefaultIngestorUsesTheRealDecoders() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store)
        XCTAssertTrue(ingestor.decoder is RingDecodeAdapter)

        // steps:0 — header with the calorie-scale flag, then 08:00 on 2026-06-14: 412 steps, 31 x 10 cal, 250 m
        let steps = [uart(0x43, 0xF0, 1, 1), uart(0x43, 0x26, 0x06, 0x14, 32, 0, 1, 31, 0, 0x9C, 0x01, 0xFA, 0x00)]
        let (_, rows) = try ingestor.record(label: "steps:0", packets: steps, at: at)
        XCTAssertEqual(rows, ["steps": 1])
        let t = WallMinute(iso: "2026-06-14T08:00")!
        let next = t.adding(minutes: 15)!
        XCTAssertEqual(try store.series(kind: "steps", start: t, end: next), [SeriesPoint(ts: t, value: 412)])
        XCTAssertEqual(try store.series(kind: "calories", start: t, end: next), [SeriesPoint(ts: t, value: 310)])
        XCTAssertEqual(try store.series(kind: "distance", start: t, end: next), [SeriesPoint(ts: t, value: 250)])

        // hr:2026-06-14 — 5-minute slots; sub-index 1 carries slots 0-8 from byte 6
        let hr = [uart(0x15, 0, 2, 5), uart(0x15, 1, 0, 0, 0, 0, 55, 0, 57)]
        XCTAssertEqual(try ingestor.record(label: "hr:2026-06-14", packets: hr, at: at).rows, ["hr": 2])
        let day0 = WallMinute(iso: "2026-06-14T00:00")!
        XCTAssertEqual(try store.series(kind: "hr", start: day0, end: day0.adding(days: 1)!).map { "\($0.ts.iso)=\($0.value)" },
                       ["2026-06-14T00:00=55.0", "2026-06-14T00:10=57.0"])

        // big:sleep, split into notification-sized chunks: one night, 23:30 the evening before to 00:20
        let sleep = frame(0x27, [1, 0, 8, 0x82, 0x05, 20, 0, 2, 30, 3, 20])
        let chunks = [Array(sleep[0..<7]), Array(sleep[7...])]
        XCTAssertEqual(try ingestor.record(label: "big:sleep", packets: chunks, at: at).rows, ["sleep_sessions": 1])
        let night = try store.sleepForDay(RingDay(iso: "2026-06-14")!)
        XCTAssertEqual(night?.start.iso, "2026-06-13T23:30")
        XCTAssertEqual(night?.end.iso, "2026-06-14T00:20")
        XCTAssertEqual(night?.stages.map { "\($0.start?.iso ?? "-") \($0.stage) \($0.minutes)" },
                       ["2026-06-13T23:30 light 30", "2026-06-14T00:00 deep 20"])

        // big:temp — a 50-byte block for today: 36.5 at 00:00 and 36.6 at 00:30
        let temp = frame(0x25, [0, 0, 165, 166] + [UInt8](repeating: 0, count: 46))
        XCTAssertEqual(try ingestor.record(label: "big:temp", packets: [temp], at: at).rows, ["temp": 2])
        XCTAssertEqual(try store.series(kind: "temp", start: day0, end: day0.adding(days: 1)!).map(\.value), [36.5, 36.6])

        // the stored raw rows replay to the same derived rows
        let before = try store.connection.query("SELECT kind, ts, value FROM samples ORDER BY kind, ts")
        let result = try ingestor.reparse()
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(try store.connection.query("SELECT kind, ts, value FROM samples ORDER BY kind, ts"), before)
    }

    func testAdapterMatchesRingDecoder() {
        let day = RingDay(iso: "2026-06-14")!
        let stress = [uart(0x37, 1, 0x1E, 40, 0, 52)]
        XCTAssertEqual(RingDecodeAdapter().stress(stress, day: day),
                       RingDecoder.stress(stress.map { Data($0) }, day: day).map { SeriesPoint(ts: $0.time, value: Double($0.value)) })
        let spo2 = frame(0x2A, [0, 95, 97, 0, 0, 96, 98])
        XCTAssertEqual(RingDecodeAdapter().spo2(frame: spo2, now: day).map { "\($0.ts.iso)=\($0.value)" },
                       ["2026-06-14T00:00=96.0", "2026-06-14T02:00=97.0"])
        XCTAssertEqual(RingDecodeAdapter().reassembleBigData([Array(spo2[0..<3]), Array(spo2[3...])]), [spo2])
    }
}
