// RingKitTests: the sync engine's glue. Labels from requests, the no-deletes guard on every live write,
// the run log, and V2 frames whose CRC fails. Hand-made bytes only.
import Foundation
import XCTest
@testable import RingKit
import RingStore

/// A decoder that notes, on every call, whether the no-deletes guard is on and whether a DELETE on
/// samples is refused (it adds a row of its own first: delete triggers fire only for rows that exist),
/// then decodes with tiny made-up rules (byte 1 = slot, byte 2 = value).
final class GuardProbeDecoder: RingReplyDecoding {
    var database: RingDatabase?
    private(set) var guardOn: [Bool] = []
    private(set) var deleteRefused: [Bool] = []

    private func probe() {
        guard let database else { return }
        guardOn.append(database.deletesBlocked)
        let row: [SQLValue] = [.text("guard-probe"), .text("2000-01-01T00:00"), .real(0)]
        _ = try? database.connection.execute("INSERT OR REPLACE INTO samples VALUES (?,?,?)", row)
        deleteRefused.append((try? database.connection.execute("DELETE FROM samples WHERE kind = ?",
                                                               [row[0]])) == nil)
    }

    private func series(_ packets: [[UInt8]], _ day: RingDay, slotMinutes: Int) -> [SeriesPoint] {
        packets.compactMap { p -> SeriesPoint? in
            guard p.count >= 3, let ts = day.midnight.adding(minutes: slotMinutes * Int(p[1])) else { return nil }
            return SeriesPoint(ts: ts, value: Double(p[2]))
        }
    }

    func steps(_ packets: [[UInt8]]) -> [StepRow] { probe(); return [] }
    func heartRateLog(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        probe()
        return series(packets, day, slotMinutes: 5)
    }
    func hrv(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        probe()
        return series(packets, day, slotMinutes: 30)
    }
    func stress(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        probe()
        return series(packets, day, slotMinutes: 30)
    }
    func reassembleBigData(_ chunks: [[UInt8]]) -> [[UInt8]] { probe(); return [] }
    func spo2(frame: [UInt8], now: RingDay) -> [SeriesPoint] { [] }
    func temperature(frame: [UInt8], now: RingDay) -> [SeriesPoint] { [] }
    func sleep(frame: [UInt8], now: RingDay) -> [RingStore.SleepSession] { [] }
}

final class SyncSessionTests: XCTestCase {
    let day = RingDay(iso: "2026-11-10")!
    let at = WallMinute(iso: "2026-11-10T08:00")!

    // MARK: labels

    func testEveryHistoryRequestHasItsLabel() throws {
        func text(_ command: RingCommand, _ time: WallMinute) -> String? {
            RingLabel(command: command, requestedAt: time)?.text
        }
        let late = WallMinute(iso: "2026-11-10T23:59")!
        let justAfterMidnight = WallMinute(iso: "2026-11-11T00:01")!
        XCTAssertEqual(text(.activity(daysAgo: 0), at), "steps:0")
        XCTAssertEqual(text(.activity(daysAgo: 6), at), "steps:6")
        XCTAssertNil(text(.activity(daysAgo: 7), at))
        XCTAssertNil(text(.activity(daysAgo: -1), at))
        XCTAssertEqual(text(.hrLog(day: RingDay(iso: "2026-11-08")!), at), "hr:2026-11-08")
        // HRV and stress count back from the request time (ingest.day_for).
        XCTAssertEqual(text(.hrv(daysAgo: 0), late), "hrv:2026-11-10")
        XCTAssertEqual(text(.hrv(daysAgo: 1), justAfterMidnight), "hrv:2026-11-10")
        XCTAssertEqual(text(.hrv(daysAgo: 6), at), "hrv:2026-11-04")
        XCTAssertNil(text(.hrv(daysAgo: 7), at))
        XCTAssertEqual(text(.stress, late), "stress:2026-11-10")
        XCTAssertEqual(text(.stress, justAfterMidnight), "stress:2026-11-11")
        XCTAssertEqual(BigDataType.allCases.compactMap { text(.v2($0), at) }.sorted(),
                       ["big:sleep", "big:spo2", "big:temp"])
        XCTAssertEqual(text(.v2(.temperature), at), "big:temp")

        let time = try XCTUnwrap(WallSecond(iso: "2026-11-10T08:00:00"))
        let notHistory: [RingCommand] = [.battery, .settingsRead(.heartRate), .setTime(time, language: .english),
                                         .liveStart(.heartRate), .liveStop(.spo2)]
        for command in notHistory {
            XCTAssertNil(RingLabel(command: command, requestedAt: at), "\(command)")
        }
        // A label made from a request reads back as itself, so a re-parse routes it the same way.
        let commands: [RingCommand] = [.activity(daysAgo: 3), .hrLog(day: day), .hrv(daysAgo: 2), .stress, .v2(.sleep)]
        for command in commands {
            let label = try XCTUnwrap(RingLabel(command: command, requestedAt: at))
            XCTAssertEqual(RingLabel(text: label.text), label)
        }
    }

    // MARK: the no-deletes guard

    func testRecordRunsUnderTheNoDeletesGuard() throws {
        let probe = GuardProbeDecoder()
        let history = RingHistory(database: try RingDatabase.inMemory(), decoder: probe)
        probe.database = history.database
        try history.record(.heartRate(day), packets: [[0x15, 0x0C, 0x3C]], at: at)
        try history.record(label: "stress:2026-11-10", packets: [[0x37, 0x01, 0x20]], at: at)
        XCTAssertEqual(probe.guardOn, [true, true])
        XCTAssertEqual(probe.deleteRefused, [true, true])
        XCTAssertFalse(history.database.deletesBlocked)
        // The guard is gone afterwards: a re-parse may delete derived rows again.
        XCTAssertEqual(try history.reparse().errors, [])
    }

    // MARK: sync sessions

    func testSyncSessionStoresRepliesUnderTheirLabelsAndLogsTheRun() throws {
        let probe = GuardProbeDecoder()
        let history = RingHistory(database: try RingDatabase.inMemory(), decoder: probe)
        probe.database = history.database
        let start = WallMinute(iso: "2026-11-10T23:58")!
        let late = WallMinute(iso: "2026-11-11T00:01")!
        let batches = try history.syncSession(at: start) { session -> Int in
            XCTAssertTrue(history.database.deletesBlocked)
            try session.recordBattery(percent: 81, charging: false, at: start)
            XCTAssertNil(try session.record(.battery, packets: [[0x03, 0x51]], requestedAt: start, receivedAt: start))
            let hrv = try session.record(.hrv(daysAgo: 0), packets: [[0x39, 0x01, 40], [0x39, 0x02, 42]],
                                         requestedAt: start, receivedAt: late)
            XCTAssertEqual(hrv?.rows, ["hrv": 2])
            XCTAssertThrowsError(try history.database.connection.execute("DELETE FROM raw_packets"))
            try session.record(.hrLog(day: RingDay(iso: "2026-11-09")!), packets: [[0x15, 0x03, 0x3C]],
                               requestedAt: start, receivedAt: late)
            return session.batches
        }
        XCTAssertEqual(batches, 2)
        // The HRV request went out before midnight, so its reply is dated by the request time.
        XCTAssertEqual(try history.database.rawPackets().map(\.label), ["hrv:2026-11-10", "hrv:2026-11-10", "hr:2026-11-09"])
        XCTAssertEqual(probe.guardOn, [true, true])
        XCTAssertEqual(probe.deleteRefused, [true, true])
        XCTAssertFalse(history.database.deletesBlocked)
        XCTAssertEqual(try history.database.connection.query("SELECT synced_at, battery, notes, status FROM sync_runs"),
                       [[.text("2026-11-10T23:58"), .integer(81), .text("{\"hr\": 1, \"hrv\": 2}"), .text("ok")]])
        XCTAssertEqual(try history.database.batteryHistory().map(\.source), ["sync"])
    }

    func testAFailedSyncIsLoggedAndItsSessionCloses() throws {
        let history = try RingHistory.inMemory()
        struct Lost: Error {}
        var kept: RingSyncSession?
        XCTAssertThrowsError(try history.syncSession(at: at) { session -> Void in
            kept = session
            session.battery = 64
            throw Lost()
        })
        XCTAssertEqual(try history.database.connection.query("SELECT battery, notes, status FROM sync_runs"),
                       [[.integer(64), .text("{\"error\": \"Lost()\"}"), .text("failed")]])
        let session = try XCTUnwrap(kept)
        XCTAssertThrowsError(try session.record(.stress, packets: [[0x37, 0xFF]], requestedAt: at, receivedAt: at)) {
            XCTAssertEqual($0 as? SyncSessionError, .closed)
        }
        XCTAssertFalse(history.database.deletesBlocked)
        XCTAssertTrue(try history.database.rawPackets().isEmpty)
    }

    func testRunNotesAreWrittenAsPythonJSON() {
        XCTAssertEqual(RingSyncSession.jsonString("plain"), "\"plain\"")
        XCTAssertEqual(RingSyncSession.jsonString("a \"b\" \\ c\n\t"), "\"a \\\"b\\\" \\\\ c\\n\\t\"")
        XCTAssertEqual(RingSyncSession.jsonString("caf\u{e9} \u{1}"), "\"caf\\u00e9 \\u0001\"")
        XCTAssertEqual(RingSyncSession.jsonString("\u{1F600}"), "\"\\ud83d\\ude00\"")
    }

    // MARK: V2 frames whose CRC fails

    /// A V2 sleep frame (docs/PROTOCOL.md §3, §7): one night from 23:00 to 06:30, two stages.
    func sleepFrame(secondStageMinutes: UInt8) -> [UInt8] {
        let payload: [UInt8] = [1, 0, 8, 0x64, 0x05, 0x86, 0x01, 0x02, 60, 0x03, secondStageMinutes]
        let crc = RingChecksum.crc16Modbus(payload)
        return [0xBC, 0x27, UInt8(payload.count), 0, UInt8(crc & 0xFF), UInt8(crc >> 8)] + payload
    }

    func stages(_ history: RingHistory) throws -> [[SQLValue]] {
        try history.database.connection.query("SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY ts")
    }

    func testACorruptSleepFrameNeverReplacesAStoredNight() throws {
        let history = try RingHistory.inMemory()   // the real decoders
        let good = sleepFrame(secondStageMinutes: 30)
        var bad = sleepFrame(secondStageMinutes: 90)
        bad[4] = good[4]   // the CRC of the frame that was sent: one payload byte changed on the way
        bad[5] = good[5]
        XCTAssertNotNil(try? BigDataFrame(validating: good))
        XCTAssertNil(try? BigDataFrame(validating: bad))

        let first = try history.record(.big("sleep"), packets: [Array(good[0..<8]), Array(good[8...])], at: at)
        XCTAssertEqual(first.rows, ["sleep_sessions": 1])
        let night = try stages(history)
        XCTAssertEqual(night.count, 2)
        XCTAssertEqual(try history.sleepRecord(for: day)?.start.iso, "2026-11-09T23:00")

        let second = try history.record(.big("sleep"), packets: [Array(bad[0..<8]), Array(bad[8...])], at: at)
        XCTAssertEqual(second.rows, ["skipped_frames": 1])
        XCTAssertEqual(try stages(history), night)
        XCTAssertEqual(try history.database.rawPackets().count, 4)   // the corrupt reply is still kept raw

        // The phone's re-parse skips it too, so it gives the same rows as the live sync.
        XCTAssertEqual(try history.reparse().errors, [])
        XCTAssertEqual(try stages(history), night)

        // RingIngestor's default is ingest.py's behaviour (every frame decoded), which would have
        // replaced the night.
        XCTAssertEqual(try history.ingestor.ingest(label: "big:sleep", packets: [bad], at: at), ["sleep_sessions": 1])
        XCTAssertNotEqual(try stages(history), night)
    }

    // MARK: whole days of steps

    private func log(_ history: RingHistory, _ at: String, scope: String, status: String = "ok", whole: String? = nil) throws {
        let notes = #"{"duration_ms": 9, "packets": 5, "scope": "\#(scope)", "trigger": "manual", "v": 1"#
            + (whole.map { #", "whole_step_days": [\#($0)]"# } ?? "") + "}"
        try history.database.recordRun(ts: WallMinute(iso: at)!, status: status, battery: nil, notesJSON: notes)
    }

    private func whole(_ history: RingHistory) throws -> [String] {
        try history.wholeStepDays(from: RingDay(iso: "2026-12-01")!, through: RingDay(iso: "2026-12-31")!).map(\.iso).sorted()
    }

    func testOnlyTheLogOfThatDayMakesItsStepsWhole() throws {
        let history = try RingHistory.inMemory()
        // Read on the evening of the 23rd, then on the 24th while yesterday's request got no answer.
        try log(history, "2026-12-23T19:35", scope: "today", whole: "")
        try log(history, "2026-12-24T07:30", scope: "today_and_yesterday", status: "failed", whole: "")
        XCTAssertEqual(try whole(history), [])
        // A full pull weeks later says nothing about days it didn't read.
        try log(history, "2026-12-31T07:30", scope: "full", whole: #""2026-12-25", "2026-12-29", "2026-12-30""#)
        XCTAssertEqual(try whole(history), ["2026-12-25", "2026-12-29", "2026-12-30"])
    }

    func testARunLoggedBeforeThisSaysItByEndingWell() throws {
        let history = try RingHistory.inMemory()
        try log(history, "2026-12-10T07:30", scope: "full")
        try log(history, "2026-12-12T07:30", scope: "steps_and_yesterday")
        try log(history, "2026-12-20T07:30", scope: "full", status: "failed")
        try log(history, "2026-12-21T07:30", scope: "today")
        try history.database.recordRun(ts: WallMinute(iso: "2026-12-22T07:30")!, status: "ok", battery: 80, notesJSON: #"{"steps": 96}"#)
        XCTAssertEqual(try whole(history), (4...9).map { "2026-12-0\($0)" } + ["2026-12-11", "2026-12-21"])
        // Without a word on what was read, a run that didn't end well stands for nothing.
        try history.database.recordRun(ts: WallMinute(iso: "2026-12-25T07:30")!, status: "failed", battery: nil, notesJSON: #"{"error": "gone"}"#)
        XCTAssertFalse(try whole(history).contains("2026-12-24"))
    }

    /// While a sync runs, also once it has shown today, its log isn't written: the day before isn't whole yet.
    func testNothingIsWholeBeforeTheSyncHasEnded() throws {
        let history = try RingHistory.inMemory()
        try history.syncSession(at: WallMinute(iso: "2026-12-24T07:30")!) { session in
            session.telemetry = SyncRunTelemetry(durationMs: 1, trigger: .manual, scope: "full", packets: 1, wholeStepDays: ["2026-12-23"])
            XCTAssertEqual(try whole(history), [])
        }
        XCTAssertEqual(try whole(history), ["2026-12-23"])
    }

    /// Every day of the file of all days, also one with a sleep record and nothing else, wherever it stands.
    func testDaysWithoutAReadingAreKeptWhenAskedFor() throws {
        let history = try RingHistory.inMemory()
        let start = WallMinute(iso: "2026-12-05T23:00")!, end = WallMinute(iso: "2026-12-06T07:00")!
        try history.database.upsertSleep([RingStore.SleepSession(start: start, end: end, stages: [])])
        let last = RingDay(iso: "2026-12-10")!
        XCTAssertEqual(try history.dashboardDays(through: last, count: 10).map(\.date.iso), ["2026-12-10"])
        let all = try history.dashboardDays(through: last, count: 10, keepEmpty: true)
        XCTAssertEqual(all.map(\.date.iso), (1...10).map { $0 < 10 ? "2026-12-0\($0)" : "2026-12-10" })
        let alone = try history.dashboardDays(through: RingDay(iso: "2026-12-06")!, count: 1)
        XCTAssertEqual(all[5], alone[0])
    }
}
