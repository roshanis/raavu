// Which days' steps are whole (`RingHistory.wholeStepDays`): a reply for a day that was over, with nothing missing, and the
// same steps stored. Made-up replies only.
import Foundation
import XCTest
import RingKit
import RingStore
@testable import RingSync

final class WholeStepDaysTests: XCTestCase {
    private let today = SyncFixture.today
    private var yesterday: RingDay { today.adding(days: -1)! }

    /// The whole days, as days before today.
    private func whole(_ history: RingHistory) throws -> [Int] {
        try history.wholeStepDays(from: today.adding(days: -30)!, through: today).map { today.days(since: $0) }.sorted()
    }

    /// A reply for `ago` days before today, stored as a sync stores it, `minutes` after today's midnight.
    private func record(_ packets: [[UInt8]], ago: Int, at minutes: Int = 450, in history: RingHistory) throws {
        try history.record(.steps(daysAgo: ago), packets: packets, at: today.midnight.adding(minutes: minutes)!)
    }

    private func reply(_ day: RingDay, slots: Int = 3) -> [[UInt8]] { SyntheticRing.activity(day: day, slots: slots) }

    // MARK: Through the engine

    func testEachSyncMakesTheDaysItReadWhole() async throws {
        let cases: [(SyncOptions, [Int])] = [
            (SyncOptions(scope: .full, trigger: .manual), [1, 2, 3, 4, 5, 6]),
            (SyncOptions(scope: .todayAndYesterday, trigger: .manual), [1]),
            (SyncOptions.stepsOnly(yesterday: true, trigger: .appOpen), [1]),
            (SyncOptions(scope: .todayOnly, trigger: .manual), []),
        ]
        for (options, days) in cases {
            let h = try SyncHarness()
            let result = await h.run(options)
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertEqual(try whole(h.history), days, options.scope.label)
            // A sync in the same minute that reads only today takes nothing away.
            _ = await h.run(SyncOptions(scope: .todayOnly, trigger: .manual))
            XCTAssertEqual(try whole(h.history), days, options.scope.label)
            XCTAssertEqual(try h.history.reparse().errors, [])
            XCTAssertEqual(try whole(h.history), days, "after a re-parse")
        }
    }

    func testADayWhoseRequestGotNoAnswerIsNotWhole() async throws {
        let h = try SyncHarness()
        h.fake.script(.activity(daysAgo: 1), [])
        let result = await h.run(SyncOptions(scope: .todayAndYesterday, trigger: .manual))
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(try whole(h.history), [])
        // Another request without an answer takes nothing from the steps.
        let other = try SyncHarness()
        other.fake.script(.stress, [])
        _ = await other.run(SyncOptions(scope: .todayAndYesterday, trigger: .manual))
        XCTAssertEqual(try whole(other.history), [1])
    }

    func testALostPacketLeavesTheDayOutUntilAGoodReply() async throws {
        let h = try SyncHarness()
        var short = reply(yesterday)
        short.remove(at: 2)   // the middle one of three: the last still ends the reply
        h.fake.script(.activity(daysAgo: 1), short.map { .uart($0) })
        // Before it sets the clock, a sync asks again for these two days. Without that it takes what came.
        let result = await h.run(SyncOptions(scope: .todayAndYesterday, setClock: false, trigger: .manual))
        XCTAssertEqual(result.outcome, .complete, "nothing tells the sync that one is missing")
        XCTAssertEqual(try whole(h.history), [])
        _ = await h.run(SyncOptions(scope: .todayAndYesterday, trigger: .manual))
        XCTAssertEqual(try whole(h.history), [1])
    }

    // MARK: What is stored against what the ring said

    /// Read on the evening itself, then not again: more steps may have come after.
    func testAReadOnTheDayItselfDoesNotMakeItWhole() throws {
        let history = try RingHistory.inMemory()
        try record(reply(yesterday), ago: 0, at: -265, in: history)
        try record(reply(today), ago: 0, in: history)
        XCTAssertEqual(try whole(history), [])
        try record(reply(yesterday, slots: 5), ago: 1, in: history)
        XCTAssertEqual(try whole(history), [1])
        XCTAssertEqual(try history.wholeStepDays(from: today, through: today), [], "only the days asked for")
    }

    /// An old month reads its own replies, not all that came since.
    func testOldDaysAreReadWithoutTheRepliesOfLaterMonths() throws {
        let history = try RingHistory.inMemory()
        let old = today.adding(days: -100)!
        try record(reply(old), ago: 1, at: (1 - 100) * 1_440 + 450, in: history)
        try record(reply(yesterday), ago: 1, in: history)
        XCTAssertEqual(try history.wholeStepDays(from: old, through: old), [old])
        XCTAssertEqual(try history.database.rawActivityOfEarlierDays(since: old, before: old.adding(days: 32)!).count, 4)
        XCTAssertEqual(try history.database.rawActivityOfEarlierDays(since: old, before: today.adding(days: 1)!).count, 8)
    }

    /// The ring's clock went back over midnight (a flight west), and the day that was over got more steps.
    func testADayThatOpensAgainWaitsForItsNewEnd() throws {
        let history = try RingHistory.inMemory()
        try record(reply(yesterday), ago: 1, at: -300, in: history)
        XCTAssertEqual(try whole(history), [], "over on the ring, but not where the phone is by then")
        try record(reply(yesterday), ago: 1, at: 30, in: history)
        XCTAssertEqual(try whole(history), [1])
        try record(reply(yesterday, slots: 5), ago: 0, at: -100, in: history)
        XCTAssertEqual(try whole(history), [])
        try record(reply(yesterday, slots: 6), ago: 1, in: history)
        XCTAssertEqual(try whole(history), [1])
    }

    /// A slot that isn't stored, because it can't be right, or that another ring left there.
    func testStoredStepsThatDifferFromTheReplyAreNotWhole() throws {
        let wild = try RingHistory.inMemory()
        var packets = reply(yesterday)
        packets[2][9] = 0xFF; packets[2][10] = 0x7F
        packets[2][15] = UInt8(packets[2][0..<15].reduce(0) { $0 + Int($1) } & 0xFF)
        try record(packets, ago: 1, in: wild)
        XCTAssertEqual(try whole(wild), [])

        let twoRings = try RingHistory.inMemory()
        let evening = yesterday.midnight.adding(minutes: 20 * 60)!
        try twoRings.database.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: evening, value: 409)])
        try record([SyntheticRing.packet(0x43, [0xFF])], ago: 1, in: twoRings)
        XCTAssertEqual(try whole(twoRings), [], "the new ring has no data for that day")
        try record(reply(yesterday), ago: 1, in: twoRings)
        XCTAssertEqual(try whole(twoRings), [])
    }

    /// The packet with a damaged date or slot is an extra one here, so that the packets counted alone look complete.
    func testAPacketWithADamagedDateOrSlotLeavesTheDayOut() throws {
        for (byte, value) in [(2, UInt8(0x13)), (3, 0x32), (4, 96)] {
            let history = try RingHistory.inMemory()
            var packets = reply(yesterday)
            var bad = packets[2]
            bad[byte] = value
            bad[15] = UInt8(bad[0..<15].reduce(0) { $0 + Int($1) } & 0xFF)
            packets.append(bad)
            try record(packets, ago: 1, in: history)
            XCTAssertEqual(try whole(history), [], "byte \(byte)")
            try record(reply(yesterday), ago: 1, in: history)
            XCTAssertEqual(try whole(history), [1], "byte \(byte), after a good reply")
        }
        // And the last of four, with the first slot number that no day has.
        let history = try RingHistory.inMemory()
        var packets = reply(yesterday, slots: 4)
        packets[4][4] = 96
        packets[4][15] = UInt8(packets[4][0..<15].reduce(0) { $0 + Int($1) } & 0xFF)
        try record(packets, ago: 1, in: history)
        XCTAssertEqual(try whole(history), [])
    }

    /// The first ring's whole day stays whole when the next ring has nothing for it. When the next one was worn that day
    /// too, the day holds steps of both, and neither reply is all of it.
    func testAChangeOfRing() throws {
        let history = try RingHistory.inMemory()
        try record(reply(yesterday, slots: 5), ago: 1, at: 450, in: history)
        XCTAssertEqual(try whole(history), [1])
        try record([SyntheticRing.packet(0x43, [0xFF])], ago: 1, at: 600, in: history)
        XCTAssertEqual(try whole(history), [1])

        var next = reply(yesterday, slots: 1)
        next[1][4] = 80   // 20:00, which the first ring's reply doesn't have
        next[1][15] = UInt8(next[1][0..<15].reduce(0) { $0 + Int($1) } & 0xFF)
        try record(next, ago: 1, at: 700, in: history)
        XCTAssertEqual(try whole(history), [])
    }

    /// The zeros are stored but don't count here, so nothing says that the ring was worn.
    func testADayWithoutStepsIsNotWhole() throws {
        let history = try RingHistory.inMemory()
        var packets = reply(yesterday, slots: 5)
        for i in 1..<packets.count {
            packets[i][9] = 0; packets[i][10] = 0
            packets[i][15] = UInt8(packets[i][0..<15].reduce(0) { $0 + Int($1) } & 0xFF)
        }
        try record(packets, ago: 1, in: history)
        XCTAssertEqual(try whole(history), [])
        try record(reply(yesterday), ago: 1, at: 600, in: history)
        XCTAssertEqual(try whole(history), [1])
    }

    /// The replies come along with an import, also those of the Mac's older rows (hex text, no batch number). Where this
    /// phone keeps a slot of its own that says something else, the day isn't whole.
    func testAnImportBringsItsWholeDays() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("whole-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("ring-\(today.iso).db").path
        let backup = try RingHistory(path: path)
        try record(reply(yesterday), ago: 1, in: backup)
        try record(reply(today.adding(days: -2)!), ago: 2, in: backup)
        for row in try backup.database.rawPackets() {
            try backup.database.connection.execute("UPDATE raw_packets SET hex = ?, batch = NULL WHERE id = ?", [.text(row.hex), .integer(row.id)])
        }
        XCTAssertEqual(try whole(backup), [1, 2])
        try backup.database.checkpointWAL()

        let phone = try RingHistory.inMemory()
        let slot = yesterday.midnight.adding(minutes: 28 * 15)!
        try phone.database.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: slot, value: 9)])
        _ = try phone.database.importHistory(fromBackupAt: path, now: today.midnight.adding(minutes: 600)!)
        XCTAssertEqual(try whole(phone), [2])
        XCTAssertEqual(try whole(backup), [1, 2])
    }
}
