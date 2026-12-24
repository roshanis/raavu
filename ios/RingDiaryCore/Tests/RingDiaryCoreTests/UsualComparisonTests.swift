import XCTest
@testable import RingDiaryCore

final class UsualComparisonTests: XCTestCase {
    private func points(_ scores: [Int?], endingBefore day: Int = 29, month: String = "2026-11") -> [TrendScorePoint] {
        // The last score is the day before `day`.
        scores.enumerated().map { i, s in
            TrendScorePoint(iso: String(format: "\(month)-%02d", day - scores.count + i), score: s)
        }
    }

    func testAboveBelowAndAtUsual() {
        let pts = points([70, 75, 79, 79, 80, 82, 90])
        let above = UsualComparison.compute(day: "2026-11-29", score: 84, points: pts)
        XCTAssertEqual(above?.usual, 79)
        XCTAssertEqual(above?.delta, 5)
        XCTAssertEqual(above?.days, 7)
        XCTAssertEqual(above?.standing, .above)
        XCTAssertEqual(above?.line, "Compared with you: 5 above your usual")
        XCTAssertEqual(above?.shortLine, "5 above usual")
        XCTAssertEqual(above?.detail, "Your usual is 79, the middle of your last 7 scored days.")

        let below = UsualComparison.compute(day: "2026-11-29", score: 71, points: pts)
        XCTAssertEqual(below?.standing, .below)
        XCTAssertEqual(below?.line, "Compared with you: 8 below your usual")

        let same = UsualComparison.compute(day: "2026-11-29", score: 79, points: pts)
        XCTAssertEqual(same?.standing, .atUsual)
        XCTAssertEqual(same?.line, "Compared with you: right at your usual")
    }

    func testNearTheUsualKeepsTheExactWordsButNoTint() {
        let pts = points([79, 79, 79, 79, 79, 79, 79])
        let near = UsualComparison.compute(day: "2026-11-29", score: 81, points: pts)
        XCTAssertEqual(near?.standing, .atUsual)
        XCTAssertEqual(near?.line, "Compared with you: 2 above your usual")
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 82, points: pts)?.standing, .above)
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 76, points: pts)?.standing, .below)
    }

    func testTheDayItselfAndLaterDaysNeverCount() {
        var pts = points([80, 80, 80, 80, 80, 80, 80])
        pts.append(TrendScorePoint(iso: "2026-11-29", score: 10))
        pts.append(TrendScorePoint(iso: "2026-11-30", score: 10))
        let c = UsualComparison.compute(day: "2026-11-29", score: 10, points: pts)
        XCTAssertEqual(c?.usual, 80)
        XCTAssertEqual(c?.days, 7)
    }

    func testDaysOlderThanTheWindowNeverCount() {
        // 28 days of 80 right before the day, and older days of 20 that must be ignored.
        var pts: [TrendScorePoint] = []
        for d in 1...31 { pts.append(TrendScorePoint(iso: String(format: "2026-10-%02d", d), score: 20)) }
        for d in 1...28 { pts.append(TrendScorePoint(iso: String(format: "2026-11-%02d", d), score: 80)) }
        let c = UsualComparison.compute(day: "2026-11-29", score: 80, points: pts)
        XCTAssertEqual(c?.usual, 80)
        XCTAssertEqual(c?.days, 28)
    }

    func testMissingScoresAreSkippedAndTooFewGivesNothing() {
        let six = points([80, nil, 80, 80, nil, 80, 80, 80])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: 84, points: six))
        XCTAssertEqual(UsualComparison.learningLine(day: "2026-11-29", points: six), "Learning your usual: 6 of 7 days")
        let seven = points([80, nil, 80, 80, 80, 80, 80, 80])
        XCTAssertNotNil(UsualComparison.compute(day: "2026-11-29", score: 84, points: seven))
        XCTAssertNil(UsualComparison.learningLine(day: "2026-11-29", points: seven))
        XCTAssertEqual(UsualComparison.learningLine(day: "2026-11-29", points: []), "Learning your usual: 0 of 7 days")
    }

    func testNoScoreOrUnreadableDayGivesNothing() {
        let pts = points([80, 80, 80, 80, 80, 80, 80])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: nil, points: pts))
        XCTAssertNil(UsualComparison.compute(day: "not a day", score: 80, points: pts))
    }

    func testMedianOfAnEvenCountRoundsHalfUp() {
        XCTAssertEqual(UsualComparison.median([70, 81]), 76)
        XCTAssertEqual(UsualComparison.median([70, 80]), 75)
        XCTAssertEqual(UsualComparison.median([3, 1, 2]), 2)
    }

    func testWordingStaysWellness() {
        let pts = points([70, 75, 79, 79, 80, 82, 90])
        for score in [40, 79, 99] {
            let c = UsualComparison.compute(day: "2026-11-29", score: score, points: pts)!
            for text in [c.line, c.shortLine, c.detail] {
                let lower = text.lowercased()
                for banned in ["normal", "diagnos", "treat", "healthy", "abnormal", "—"] {
                    XCTAssertFalse(lower.contains(banned), text)
                }
            }
        }
    }

    func testThreeScoredDaysReadAsLearning() {
        let three = points([80, 82, 84])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: 84, points: three))
        XCTAssertEqual(UsualComparison.learningLine(day: "2026-11-29", points: three), "Learning your usual: 3 of 7 days")
    }

    func testOnlyDaysWhoseWholeWindowWasReadAreCompared() {
        // 30 calendar days ending today are read: today and yesterday have their 28 earlier days in hand.
        XCTAssertTrue(UsualComparison.windowIsLoaded(day: "2026-11-29", today: "2026-11-29", loadedDays: 30))
        XCTAssertTrue(UsualComparison.windowIsLoaded(day: "2026-11-28", today: "2026-11-29", loadedDays: 30))
        XCTAssertFalse(UsualComparison.windowIsLoaded(day: "2026-11-27", today: "2026-11-29", loadedDays: 30))
        XCTAssertFalse(UsualComparison.windowIsLoaded(day: "2026-11-04", today: "2026-11-29", loadedDays: 30))
        // A later day than today, or an unreadable one, is never compared.
        XCTAssertFalse(UsualComparison.windowIsLoaded(day: "2026-11-30", today: "2026-11-29", loadedDays: 30))
        XCTAssertFalse(UsualComparison.windowIsLoaded(day: "x", today: "2026-11-29", loadedDays: 30))
        // With more days read, older days are compared too.
        XCTAssertTrue(UsualComparison.windowIsLoaded(day: "2026-11-01", today: "2026-11-29", loadedDays: 58))
    }

    func testStepsSoFarReplaceAnActivityScoreOnlyWhileInProgress() {
        XCTAssertEqual(TodayHeroWording.stepsSoFar(inProgress: true, steps: 1240), "1,240")
        XCTAssertEqual(TodayHeroWording.stepsSoFar(inProgress: true, steps: 0), "0")
        XCTAssertNil(TodayHeroWording.stepsSoFar(inProgress: false, steps: 1240))
        XCTAssertNil(TodayHeroWording.stepsSoFar(inProgress: true, steps: nil))
        XCTAssertNil(TodayHeroWording.stepsSoFar(inProgress: true, steps: -1))
        XCTAssertEqual(TodayHeroWording.stepsSoFarCaption, "steps so far")
        XCTAssertEqual(TodayHeroWording.spokenStepsSoFar(title: "Activity", steps: "1,240"),
                       "Activity in progress, 1,240 steps so far")
    }

    // MARK: a score that rests on other readings (issue 147)

    private let all: Set<String> = ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"]

    private func days(_ inputs: [Set<String>]) -> [TrendScorePoint] {
        inputs.enumerated().map { i, had in
            TrendScorePoint(iso: String(format: "2026-11-%02d", 29 - inputs.count + i), score: 88, inputs: had)
        }
    }

    private func change(_ inputs: Set<String>?, _ points: [TrendScorePoint], day: String = "2026-11-29") -> UsualComparison.InputChange? {
        UsualComparison.inputChange(day: day, inputs: inputs, points: points)
    }

    func testAScoreWithoutItsSleepIsNotCompared() throws {
        let points = days(Array(repeating: all, count: 10))
        XCTAssertNil(change(all, points))
        let one = try XCTUnwrap(change(all.subtracting(["sleep"]), points))
        XCTAssertEqual(one.line, "Not compared: sleep not counted")
        XCTAssertEqual(one.detail, "Sleep isn't counted in this score. It counted on 10 of your last 10 scored days. That "
            + "alone can move the score, so it is not compared with your usual.")
        let two = try XCTUnwrap(change(all.subtracting(["hrv", "temperature"]), points))
        XCTAssertEqual(two.missing.map(\.name), ["HRV", "skin temperature"])
        XCTAssertEqual(two.line, "Not compared: different readings counted")
        XCTAssertTrue(two.detail.contains(" Skin temperature isn't counted in this score."))
    }

    /// The reverse, and two readings of equal weight that change places: the covered weight alone would hide it.
    func testAReadingThatComesBackAndASwapAreNotCompared() throws {
        let noSleep = days(Array(repeating: all.subtracting(["sleep"]), count: 8))
        let back = try XCTUnwrap(change(all, noSleep))
        XCTAssertEqual(back.missing, [])
        XCTAssertEqual(back.line, "Not compared: different readings counted")
        XCTAssertTrue(back.detail.hasPrefix("Sleep is counted in this score. It counted on only 0 of your last 8 scored days."))
        let swap = try XCTUnwrap(change(all.subtracting(["hrv"]), noSleep))
        XCTAssertEqual(swap.missing.map(\.name), ["HRV"])
        XCTAssertEqual(swap.added.map(\.name), ["sleep"])
    }

    /// Four days at 88 with sleep and four at 100 without it: the usual is 94, true for neither kind of day.
    func testAnEvenSplitIsNotComparedInEitherDirection() throws {
        let noSleep = all.subtracting(["sleep"])
        let split = days((0..<8).map { $0 % 2 == 0 ? all : noSleep })
        XCTAssertEqual(try XCTUnwrap(change(noSleep, split)).missing, [.init(name: "sleep", days: 4)])
        XCTAssertEqual(try XCTUnwrap(change(all, split)).added, [.init(name: "sleep", days: 4)])
        let most = days((0..<9).map { $0 % 2 == 0 ? all : noSleep })   // 5 of 9 with sleep
        XCTAssertNil(change(all, most))
        XCTAssertNotNil(change(noSleep, most))
    }

    /// A new person wearing the ring every night: activity balance first counts on day 8, and the line shows then.
    func testANewPersonIsComparedFromTheEighthDay() {
        let noBalance = all.subtracting(["activity_balance"])
        for day in 8...20 {
            let earlier = days((1..<day).map { $0 < 8 ? noBalance : all })
            XCTAssertNil(change(all, earlier), "day \(day)")
        }
    }

    /// Right after a sync the trend rows can hold the day's new score while the page still shows the old one. The parts
    /// of the score on the page decide, never the day's own row.
    func testTheDaysOwnRowNeverDecides() {
        let points = days(Array(repeating: all, count: 7)) + [TrendScorePoint(iso: "2026-11-29", score: 88, inputs: all)]
        XCTAssertEqual(change(all.subtracting(["sleep"]), points)?.line, "Not compared: sleep not counted")
        XCTAssertNil(change(all, points))
    }

    func testAReadingTheRingNeverGivesAndAFewOddDaysChangeNothing() {
        let noTemperature = all.subtracting(["temperature"])
        XCTAssertNil(change(noTemperature, days(Array(repeating: noTemperature, count: 9))))
        XCTAssertNil(change(all, days([["sleep"], ["sleep"], ["sleep"]] + Array(repeating: all, count: 5))))
        // Different odd nights: no day matches exactly, but each reading counted on most of them.
        XCTAssertNil(change(all, days([all.subtracting(["hrv"]), all.subtracting(["hrv", "temperature"]), noTemperature,
                                       all.subtracting(["resting_hr"]), all, all, all, all])))
        // Too few days for a usual, inputs not known, or days outside the window: nothing to say.
        XCTAssertNil(change(["sleep"], days(Array(repeating: all, count: 6))))
        XCTAssertNil(change(nil, days(Array(repeating: all, count: 9))))
        XCTAssertNil(change(["sleep"], days(Array(repeating: all, count: 9)), day: "2026-12-29"))
        XCTAssertNil(change(["sleep"], points(Array(repeating: 80, count: 9))))
    }
}
