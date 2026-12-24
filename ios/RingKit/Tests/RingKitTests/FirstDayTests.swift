// RingKitTests: the first day in the database, for the file of all days. Synthetic rows only.
import XCTest
import RingKit

final class FirstDayTests: XCTestCase {
    func testTheFirstDayIsTheEarliestReadingOrNight() throws {
        let history = try RingHistory.inMemory()
        XCTAssertNil(try history.firstDay())
        let start = WallMinute(iso: "2026-11-01T23:00")!, end = WallMinute(iso: "2026-11-02T07:00")!
        try history.database.upsertSleep([RingStore.SleepSession(start: start, end: end, stages: [
            RingStore.SleepStage(start: start, stage: "light", minutes: 480)])])
        XCTAssertEqual(try history.firstDay()?.iso, "2026-11-02")
        try history.database.connection.execute("INSERT INTO samples (kind, ts, value) VALUES ('steps', '2026-10-30T10:00', 120)")
        XCTAssertEqual(try history.firstDay()?.iso, "2026-10-30")
        // A ring whose clock was never set starts in the past: that is no first day.
        try history.database.connection.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2000-01-01T00:05', 60)")
        XCTAssertEqual(try history.firstDay()?.iso, "2026-10-30")
    }
}
