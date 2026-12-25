// RingHealthTests: a corrected night in Apple Health. The export replaces the night it sent, and the ring's own times
// bring it back. Synthetic rows only.
import XCTest
import RingHealth
import RingKit

final class SleepTimesExportTests: XCTestCase {
    func testTheNightInHealthFollowsTheCorrectionAndComesBack() async throws {
        let history = try RingHistory.inMemory()
        try history.database.upsertSleep([E.night18, E.night19])
        let ledger = try HealthLedger.inMemory(), writer = FakeHealthWriter(), high = MemoryHighWater()
        var now = E.now
        /// The night of the 18th in Health: each stage's length in minutes, and the time in bed first.
        func export() async throws -> [Int64] {
            now += 60
            let rows = try history.healthRows(window: E.window)
            _ = await HealthExporter.run(rows: HealthSourceRows(window: E.window, steps: rows.steps, nights: rows.nights),
                                         ledger: ledger, writer: writer, highWater: high, map: E.map, zone: E.zone, now: now)
            return writer.samples.filter { $0.syncID.contains(".2026-11-18.") }.map { ($0.end - $0.start) / 60 }
        }
        let sent = try await export()
        XCTAssertEqual(sent.count, 5)
        let other = writer.samples.filter { $0.syncID.contains(".2026-11-19.") }

        history.sleepTimes[E.d18] = SleepCorrection(start: H.m("2026-11-18T01:00"))
        let cut = try await export()
        XCTAssertEqual(cut.first, 300)
        XCTAssertEqual(cut.count, 4, "the stage that was cut away is gone from Health")
        XCTAssertEqual(writer.samples.filter { $0.syncID.contains(".2026-11-19.") }, other)

        history.sleepTimes[E.d18] = nil
        let back = try await export()
        XCTAssertEqual(back, sent)
    }
}
