import XCTest
@testable import RingDiaryCore

/// The shower of sparkles over the Activity card on a day well past its step target (issue 168).
final class SparkleShowerTests: XCTestCase {
    private func plays(wellPast: Bool = true, isToday: Bool = true, day: String = "2026-12-27", playedDay: String = "",
                       reduceMotion: Bool = false) -> Bool {
        SparkleShower.plays(wellPast: wellPast, isToday: isToday, day: day, playedDay: playedDay,
                            reduceMotion: reduceMotion)
    }

    func testItPlaysOnceADay() {
        XCTAssertTrue(plays())
        XCTAssertTrue(plays(playedDay: "2026-12-26"), "a new day")
        XCTAssertFalse(plays(playedDay: "2026-12-27"), "a second look on the same day")
    }

    func testItStaysAwayOnEarlierDaysBelowTheTargetAndWithReduceMotion() {
        XCTAssertFalse(plays(isToday: false))
        XCTAssertFalse(plays(wellPast: false))
        XCTAssertFalse(plays(reduceMotion: true))
        XCTAssertFalse(plays(day: ""))
    }

    /// Promise S12: no shower for walking more on a day the app says to take it easy, however many steps.
    func testNeverOnADayToTakeItEasy() {
        let easy = [DynamicDailyTarget.forDay(readiness: 60), .forDay(readiness: 90, flagged: true),
                    .forDay(readiness: 90, earlyWarning: true)]
        for target in easy {
            XCTAssertFalse(plays(wellPast: target.isWellPast(steps: 40_000)), target.title)
        }
        XCTAssertTrue(plays(wellPast: DynamicDailyTarget.forDay(readiness: 90).isWellPast(steps: 40_000)))
    }

    func testItStartsAndEndsWithAnEmptyCard() {
        XCTAssertTrue(SparkleShower.sparkles(at: -0.01).isEmpty)
        XCTAssertTrue(SparkleShower.sparkles(at: SparkleShower.seconds).isEmpty)
        XCTAssertTrue(SparkleShower.sparkles(at: .nan).isEmpty)
        XCTAssertTrue(SparkleShower.sparkles(at: .infinity).isEmpty)
        // Nothing vanishes at once: what is left just before the end has almost faded.
        let last = SparkleShower.sparkles(at: SparkleShower.seconds - 0.02).map(\.opacity).max() ?? 0
        XCTAssertLessThan(last, 0.1)
        XCTAssertGreaterThan(SparkleShower.sparkles(at: 1).count, SparkleShower.count / 2, "a shower, not a few")
    }

    func testEverySparkleStaysOnTheCardAndOnlyFalls() {
        var lastY: [Int: Double] = [:]
        for frame in 0...150 {
            for s in SparkleShower.sparkles(at: Double(frame) / 60) {
                XCTAssert((-0.01...1.01).contains(s.x), "\(s)")
                XCTAssert((-0.05...1.02).contains(s.y), "\(s)")
                XCTAssert((0...1).contains(s.opacity), "\(s)")
                XCTAssert((5...20).contains(s.size), "\(s)")
                XCTAssert([0, 1].contains(s.tint), "\(s)")
                if let above = lastY[s.number] { XCTAssertGreaterThan(s.y, above, "\(s)") }
                lastY[s.number] = s.y
            }
        }
        XCTAssertEqual(lastY.count, SparkleShower.count, "every sparkle takes part")
    }

    /// The whole width takes part: a few sparkles in each quarter of the card.
    func testItCoversTheWidthOfTheCard() {
        let x = SparkleShower.sparkles(at: 1).map(\.x)
        for quarter in 0..<4 {
            let from = Double(quarter) / 4
            XCTAssertGreaterThanOrEqual(x.filter { $0 >= from && $0 < from + 0.25 }.count, 4, "quarter \(quarter)")
        }
    }
}
