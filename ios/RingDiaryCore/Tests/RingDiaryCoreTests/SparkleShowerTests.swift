import XCTest
@testable import RingDiaryCore

/// The shower of sparkles over the Activity card on a day well past its step target (issue 168).
final class SparkleShowerTests: XCTestCase {
    private typealias Moment = SparkleShower.Moment

    private func moment(day: String = "2026-12-27", isToday: Bool = true, wellPast: Bool = true,
                        reduceMotion: Bool = false, inSight: Bool = true, complete: Bool = true) -> Moment {
        Moment(day: day, isToday: isToday, wellPast: wellPast, reduceMotion: reduceMotion, inSight: inSight,
               complete: complete)
    }

    /// The card as it changes, one moment after the other: how often a shower starts, and whether one is in the air
    /// at the end of each. The same steps as the Activity card's. Each moment lasts a second, or as long as `lasting` says.
    private func follow(_ moments: [Moment], lasting: [Double] = [], playedDay: String = "")
        -> (starts: Int, inTheAir: [Bool]) {
        var played = playedDay, running = false, starts = 0, air: [Bool] = []
        for (i, now) in moments.enumerated() {
            if !now.goesOn(playedDay: played) { running = false }
            if now.starts(playedDay: played), (i < lasting.count ? lasting[i] : 1) >= SparkleShower.settles {
                played = now.day
                running = true
                starts += 1
            }
            air.append(running)
        }
        return (starts, air)
    }

    func testItPlaysOnceADay() {
        XCTAssertTrue(moment().starts(playedDay: ""))
        XCTAssertTrue(moment().starts(playedDay: "2026-12-26"), "a new day")
        XCTAssertFalse(moment().starts(playedDay: "2026-12-27"), "a second look on the same day")
        XCTAssertEqual(follow([moment(), moment(inSight: false), moment()]).starts, 1)
        // A flight west over midnight: the 27th comes again, and the 26th too. A wrongly set clock left a day in June.
        XCTAssertFalse(moment(day: "2026-12-27").starts(playedDay: "2026-12-28"))
        XCTAssertFalse(moment(day: "2026-12-26").starts(playedDay: "2026-12-28"))
        XCTAssertTrue(moment().starts(playedDay: "2027-06-01"))
    }

    func testItStaysAwayOnEarlierDaysBelowTheTargetAndWithReduceMotion() {
        for quiet in [moment(isToday: false), moment(wellPast: false), moment(reduceMotion: true), moment(day: "")] {
            XCTAssertFalse(quiet.starts(playedDay: ""), "\(quiet)")
            XCTAssertFalse(quiet.goesOn(playedDay: quiet.day), "\(quiet)")
        }
    }

    /// Promise S12: no shower for walking more on a day the app says to take it easy, however many steps.
    func testNeverOnADayToTakeItEasy() {
        let easy = [DynamicDailyTarget.forDay(readiness: 60), .forDay(readiness: 90, flagged: true),
                    .forDay(readiness: 90, earlyWarning: true)]
        for target in easy {
            XCTAssertFalse(moment(wellPast: target.isWellPast(steps: 40_000)).starts(playedDay: ""), target.title)
        }
        let push = DynamicDailyTarget.forDay(readiness: 90)
        XCTAssertTrue(moment(wellPast: push.isWellPast(steps: 40_000)).starts(playedDay: ""))
    }

    /// Promise S12: a sync that brings the advice to take it easy, or a higher target, ends a running shower at once,
    /// and it doesn't come back that day.
    func testASyncThatChangesTheAdviceEndsIt() {
        let before = DynamicDailyTarget.forDay(readiness: 84), steps = 10_800
        XCTAssertTrue(before.isWellPast(steps: steps))
        for after in [DynamicDailyTarget.forDay(readiness: 85, earlyWarning: true), .forDay(readiness: 84, flagged: true),
                      .forDay(readiness: 60), .forDay(readiness: 85)] {
            XCTAssertFalse(after.isWellPast(steps: steps), after.title)
            let day = follow([moment(), moment(wellPast: after.isWellPast(steps: steps)), moment()])
            XCTAssertEqual(day.inTheAir, [true, false, false], after.title)
            XCTAssertEqual(day.starts, 1)
        }
    }

    /// Part way through a sync the older days can be missing, and with them that advice: the shower waits.
    func testItWaitsForTheEndOfASync() {
        let quiet = follow([moment(complete: false), moment(wellPast: false)])
        XCTAssertEqual(quiet.starts, 0, "the whole read says to take it easy")
        XCTAssertEqual(follow([moment(complete: false), moment()]).inTheAir, [false, true])
        XCTAssertEqual(follow([moment(), moment(complete: false)]).inTheAir, [true, true], "a later sync doesn't cut it off")
    }

    /// Behind App lock, on another tab or scrolled away, the day's one shower isn't used up.
    func testItWaitsUntilSomeoneSeesIt() {
        let day = follow([moment(wellPast: false, inSight: false), moment(inSight: false), moment(inSight: false), moment()])
        XCTAssertEqual(day.inTheAir, [false, false, false, true])
        XCTAssertEqual(day.starts, 1)
        XCTAssertEqual(follow([moment(), moment(inSight: false)]).inTheAir, [true, true], "scrolling on doesn't cut it off")
    }

    /// A sync's last page can bring a line of its own above the card, and push the sparkle's line off the screen in the
    /// same update: the card hears of the whole page a frame before it hears that the line is gone.
    func testItWaitsWhenTheNewPagePushesTheLineAway() {
        let day = follow([moment(complete: false), moment(), moment(inSight: false), moment()], lasting: [1, 0.02, 5, 1])
        XCTAssertEqual(day.inTheAir, [false, false, false, true])
        XCTAssertEqual(day.starts, 1)
        XCTAssert((0.1...0.5).contains(SparkleShower.settles), "longer than a few frames, too short to notice")
    }

    func testAnotherDayOrReduceMotionEndsIt() {
        XCTAssertFalse(moment(day: "2026-12-28").goesOn(playedDay: "2026-12-27"), "today itself has turned")
        let yesterday = moment(day: "2026-12-26", isToday: false)
        XCTAssertEqual(follow([moment(), yesterday, moment()]).inTheAir, [true, false, false])
        XCTAssertEqual(follow([yesterday, moment()]).inTheAir, [false, true], "from yesterday's card to today's")
        XCTAssertEqual(follow([moment(), moment(reduceMotion: true)]).inTheAir, [true, false])
    }

    /// Two and a half seconds, and in the middle all 60 are there to see, each somewhere else.
    func testAllOfThemAreThereInTheMiddle() {
        XCTAssertEqual(SparkleShower.seconds, 2.5)
        let middle = SparkleShower.sparkles(at: 1.1)
        XCTAssertEqual(middle.count, 60)
        XCTAssertEqual(Set(middle.map { "\($0.x) \($0.y)" }).count, 60)
        XCTAssertEqual(Set(middle.map(\.tint)), [0, 1])
        for sparkle in middle {
            XCTAssertGreaterThan(sparkle.size, 5)
            XCTAssertGreaterThan(sparkle.opacity, 0)
        }
        XCTAssertGreaterThan(middle.filter { $0.opacity > 0.5 }.count, 40)
        XCTAssertGreaterThan(SparkleShower.sparkles(at: 2.0).count, 5, "still falling near the end")
    }

    func testItStartsAndEndsWithAnEmptyCard() {
        XCTAssertTrue(SparkleShower.sparkles(at: -0.01).isEmpty)
        XCTAssertTrue(SparkleShower.sparkles(at: SparkleShower.seconds).isEmpty)
        XCTAssertTrue(SparkleShower.sparkles(at: .nan).isEmpty)
        XCTAssertTrue(SparkleShower.sparkles(at: .infinity).isEmpty)
    }

    /// None pops up or vanishes at once: each is almost clear in its first and last frame, and full in between.
    func testEachFadesInAndOut() {
        var seen: [Int: [Double]] = [:]
        for frame in 0...1_000 {
            for s in SparkleShower.sparkles(at: Double(frame) / 400) { seen[s.number, default: []].append(s.opacity) }
        }
        XCTAssertEqual(seen.count, 60)
        for (number, opacity) in seen {
            XCTAssertLessThan(opacity.first ?? 1, 0.05, "\(number)")
            XCTAssertLessThan(opacity.last ?? 1, 0.05, "\(number)")
            XCTAssertEqual(opacity.max() ?? 0, 1, accuracy: 0.001, "\(number)")
        }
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
