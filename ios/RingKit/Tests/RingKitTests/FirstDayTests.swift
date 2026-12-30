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

/// How far the usual range is learned, for the line at the top of Today (issue 240).
final class LearnedNightsTests: XCTestCase {
    /// The line's number on each day from the first on, with the ring worn on the nights `worn` says.
    private func learned(days: Int, worn: (Int) -> Bool) throws -> [Int?] {
        let history = try RingHistory.inMemory()
        let first = RingDay(iso: "2026-09-01")!
        return try (0..<days).map { n in
            let day = first.adding(days: n)!
            // Steps on every day, so the first day is the same whichever nights were worn.
            func add(_ kind: String, _ value: Double, at hours: [Int]) throws {
                try history.database.upsertSeries(kind: kind, rows: hours.map {
                    SeriesPoint(ts: WallMinute(iso: "\(day.iso)T0\($0):30")!, value: value)
                })
            }
            try add("steps", 500, at: [9])
            if worn(n) {
                let start = WallMinute(iso: "\(day.iso)T00:00")!, end = WallMinute(iso: "\(day.iso)T07:00")!
                try history.database.upsertSleep([RingStore.SleepSession(start: start, end: end, stages: [
                    RingStore.SleepStage(start: start, stage: "light", minutes: 420)])])
                try add("hr", 55, at: Array(0..<7))
                try add("hrv", 45, at: Array(0..<7))
            }
            let ranges = try history.dashboardDay(for: day).scores.readiness.ranges
            return try history.learnedNights(ranges, on: day)
        }
    }

    func testItCountsEveryNightAndStopsWhenTheRangeIsKnown() throws {
        XCTAssertEqual(try learned(days: 30) { _ in true }, (1...27).map { $0 } + [nil, nil, nil])
    }

    /// The ring stays off every third night. The count waits on those days, never goes down, and is gone after the
    /// first 35 days, although the range still has too few nights.
    func testItNeverGoesDownAndNeverBecomesACountOfMissedNights() throws {
        let counts = try learned(days: 60) { $0 % 3 != 2 }
        let shown = counts.prefix { $0 != nil }.compactMap { $0 }
        XCTAssertEqual(shown.count, 35)
        XCTAssertEqual(shown, shown.sorted())
        XCTAssertEqual(shown.last, 24)
        XCTAssertTrue(counts.dropFirst(35).allSatisfy { $0 == nil })
    }

    func testNoLineWithoutANight() throws {
        XCTAssertEqual(try learned(days: 3) { _ in false }, [nil, nil, nil])
        XCTAssertNil(try RingHistory.inMemory().learnedNights(nil, on: RingDay(iso: "2026-09-01")!))
    }
}
