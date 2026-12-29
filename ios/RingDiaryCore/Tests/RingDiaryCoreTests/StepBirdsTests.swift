import XCTest
@testable import RingDiaryCore

/// The starlings that rise from the step bar on a day well past its step target (issues 168 and 274).
final class StepBirdsTests: XCTestCase {
    private typealias Moment = StepBirds.Moment

    private func moment(day: String = "2026-12-27", isToday: Bool = true, wellPast: Bool = true,
                        moves: Bool = true, inSight: Bool = true, complete: Bool = true) -> Moment {
        Moment(day: day, isToday: isToday, wellPast: wellPast, moves: moves, inSight: inSight,
               complete: complete)
    }

    /// The card as it changes, one moment after the other: how often a flight starts, and whether one is in the air
    /// at the end of each. The same steps as the Activity card's. Each moment lasts a second, or as long as `lasting` says.
    private func follow(_ moments: [Moment], lasting: [Double] = [], playedDay: String = "")
        -> (starts: Int, inTheAir: [Bool]) {
        var played = playedDay, running = false, starts = 0, air: [Bool] = []
        for (i, now) in moments.enumerated() {
            if !now.goesOn(playedDay: played) { running = false }
            if now.starts(playedDay: played), (i < lasting.count ? lasting[i] : 1) >= StepBirds.settles {
                played = now.day
                running = true
                starts += 1
            }
            air.append(running)
        }
        return (starts, air)
    }

    func testTheyFlyOnceADay() {
        XCTAssertTrue(moment().starts(playedDay: ""))
        XCTAssertTrue(moment().starts(playedDay: "2026-12-26"), "a new day")
        XCTAssertFalse(moment().starts(playedDay: "2026-12-27"), "a second look on the same day")
        XCTAssertEqual(follow([moment(), moment(inSight: false), moment()]).starts, 1)
        // A flight west over midnight: the 27th comes again, and the 26th too. A wrongly set clock left a day in June.
        XCTAssertFalse(moment(day: "2026-12-27").starts(playedDay: "2026-12-28"))
        XCTAssertFalse(moment(day: "2026-12-26").starts(playedDay: "2026-12-28"))
        XCTAssertTrue(moment().starts(playedDay: "2027-06-01"))
    }

    func testTheyStayAwayOnEarlierDaysBelowTheTargetAndWithReduceMotion() {
        for quiet in [moment(isToday: false), moment(wellPast: false), moment(moves: false), moment(day: "")] {
            XCTAssertFalse(quiet.starts(playedDay: ""), "\(quiet)")
            XCTAssertFalse(quiet.goesOn(playedDay: quiet.day), "\(quiet)")
        }
    }

    /// Promise S12: no birds for walking more on a day the app says to take it easy, however many steps.
    func testNeverOnADayToTakeItEasy() {
        let easy = [DynamicDailyTarget.forDay(readiness: 60), .forDay(readiness: 90, flagged: true),
                    .forDay(readiness: 90, earlyWarning: true)]
        for target in easy {
            XCTAssertFalse(moment(wellPast: target.isWellPast(steps: 40_000)).starts(playedDay: ""), target.title)
        }
        let push = DynamicDailyTarget.forDay(readiness: 90)
        XCTAssertTrue(moment(wellPast: push.isWellPast(steps: 40_000)).starts(playedDay: ""))
    }

    /// Promise S12: a sync that brings the advice to take it easy, or a higher target, ends a running flight at once,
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

    /// Part way through a sync the older days can be missing, and with them that advice: the birds wait.
    func testItWaitsForTheEndOfASync() {
        let quiet = follow([moment(complete: false), moment(wellPast: false)])
        XCTAssertEqual(quiet.starts, 0, "the whole read says to take it easy")
        XCTAssertEqual(follow([moment(complete: false), moment()]).inTheAir, [false, true])
        XCTAssertEqual(follow([moment(), moment(complete: false)]).inTheAir, [true, true], "a later sync doesn't cut it off")
    }

    /// Behind App lock, on another tab or scrolled away, the day's one flight isn't used up.
    func testItWaitsUntilSomeoneSeesIt() {
        let day = follow([moment(wellPast: false, inSight: false), moment(inSight: false), moment(inSight: false), moment()])
        XCTAssertEqual(day.inTheAir, [false, false, false, true])
        XCTAssertEqual(day.starts, 1)
        XCTAssertEqual(follow([moment(), moment(inSight: false)]).inTheAir, [true, true], "scrolling on doesn't cut it off")
    }

    /// A sync's last page can bring a line of its own above the card, and push the line off the screen in the
    /// same update: the card hears of the whole page a frame before it hears that the line is gone.
    func testItWaitsWhenTheNewPagePushesTheLineAway() {
        let day = follow([moment(complete: false), moment(), moment(inSight: false), moment()], lasting: [1, 0.02, 5, 1])
        XCTAssertEqual(day.inTheAir, [false, false, false, true])
        XCTAssertEqual(day.starts, 1)
        XCTAssert((0.1...0.5).contains(StepBirds.settles), "longer than a few frames, too short to notice")
    }

    func testAnotherDayOrReduceMotionEndsIt() {
        XCTAssertFalse(moment(day: "2026-12-28").goesOn(playedDay: "2026-12-27"), "today itself has turned")
        let yesterday = moment(day: "2026-12-26", isToday: false)
        XCTAssertEqual(follow([moment(), yesterday, moment()]).inTheAir, [true, false, false])
        XCTAssertEqual(follow([yesterday, moment()]).inTheAir, [false, true], "from yesterday's card to today's")
        XCTAssertEqual(follow([moment(), moment(moves: false)]).inTheAir, [true, false])
    }

    /// They rise from the bar, fly, land on it again and are gone: about eight seconds, once a day.
    func testTheyRiseFromTheBarAndLandOnItAgain() {
        let flight = StepBirds.flight
        XCTAssertTrue(flight.rises)
        XCTAssert((6...9).contains(flight.seconds), "\(flight.seconds)")
        var flock = Flock(count: 300, shape: .bar(long: 3.6, thick: 0.1), wide: 2)
        flock.settle(gathered: true)
        func onTheBar() -> Double {
            Double(flock.birds.filter { abs($0.y) < 0.1 && abs($0.x) < 1.85 }.count) / 300
        }
        XCTAssertEqual(onTheBar(), 1)
        var inTheAir = 1.0, elapsed = 0.0
        while elapsed < flight.lands {
            flock.fly(1.0 / 30, gathering: flight.gathers(at: elapsed))
            elapsed += 1.0 / 30
            inTheAir = min(inTheAir, onTheBar())
        }
        XCTAssertLessThan(inTheAir, 0.5)
        XCTAssertGreaterThan(onTheBar(), 0.97)
        XCTAssertEqual(flight.strength(at: 0, flown: 0), 0)
        XCTAssertEqual(flight.strength(at: 3, flown: 3), 1)
        XCTAssertEqual(flight.strength(at: flight.seconds, flown: flight.seconds), 0)
    }
}
