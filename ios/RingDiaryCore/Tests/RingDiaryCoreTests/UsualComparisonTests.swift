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

    /// One count at a time under the first score: the nights learned stand in for the days a comparison needs.
    func testTheLinesUnderTheFirstScore() {
        func lines(_ compared: String?, _ learning: String?, _ notCompared: String?, _ days: String?) -> [String?] {
            let l = TodayHeroWording.usualLines(compared: compared, learning: learning, notCompared: notCompared,
                                                learningDays: days)
            return [l.line, l.small]
        }
        XCTAssertEqual(lines(nil, "27 nights", nil, "3 days"), ["27 nights", nil])
        XCTAssertEqual(lines(nil, "27 nights", "not compared", nil), ["27 nights", nil])
        XCTAssertEqual(lines("5 above", "27 nights", nil, nil), ["5 above", "27 nights"])
        XCTAssertEqual(lines("5 above", nil, nil, nil), ["5 above", nil])
        // After the first weeks: why it isn't compared, and after a long break the 7 days again.
        XCTAssertEqual(lines(nil, nil, "not compared", nil), ["not compared", nil])
        XCTAssertEqual(lines(nil, nil, nil, "3 days"), ["3 days", nil])
        XCTAssertEqual(lines(nil, nil, nil, nil), [nil, nil])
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

    // MARK: other parts counted (issue 147). All days are made up.

    private let night: Set<String> = ["resting_hr", "hrv", "temperature", "sleep"]
    private var all: Set<String> { night.union(["activity_balance"]) }

    /// The days before 29 November, the last one yesterday.
    private func scored(_ rows: [(Int?, Set<String>)]) -> [TrendScorePoint] {
        rows.enumerated().map { i, row in
            TrendScorePoint(iso: String(format: "2026-11-%02d", 29 - rows.count + i), score: row.0, parts: row.1)
        }
    }

    private func unlike(_ parts: Set<String>?, _ points: [TrendScorePoint]) -> UsualComparison.Unlike? {
        UsualComparison.unlike(day: "2026-11-29", parts: parts, points: points)
    }

    /// The same night scores 88 with Sleep and 100 without it: no comparison in either direction.
    func testAScoreWithoutItsSleepIsNotCompared() throws {
        let noSleep = all.subtracting(["sleep"])
        let lost = try XCTUnwrap(unlike(noSleep, scored(Array(repeating: (88, all), count: 10))))
        XCTAssertEqual(lost.line, "Different readings counted this time, so not compared")
        XCTAssertEqual(lost.detail, "Previous night doesn't count in this score, as it did on 10 of your last 10 scored days. "
                       + "That alone can move the score, so it is not compared with your usual.")
        let back = try XCTUnwrap(unlike(all, scored(Array(repeating: (100, noSleep), count: 10))))
        XCTAssertTrue(back.detail.hasPrefix("Previous night counts in this score, which it didn't on 10 of"), back.detail)
        // Two parts of the same weight that change places.
        let swap = try XCTUnwrap(unlike(all.subtracting(["hrv"]), scored(Array(repeating: (88, noSleep), count: 10))))
        XCTAssertTrue(swap.detail.contains("HRV balance doesn't count") && swap.detail.contains("Previous night counts"))
    }

    func testDaysWithTheSameReadingsAreCompared() {
        XCTAssertNil(unlike(all, scored(Array(repeating: (88, all), count: 7))))
        // A ring without temperature, and a few odd days among many alike.
        let noTemperature = all.subtracting(["temperature"])
        XCTAssertNil(unlike(noTemperature, scored(Array(repeating: (88, noTemperature), count: 9))))
        XCTAssertNil(unlike(all, scored([(100, ["sleep"]), (100, ["sleep"])] + Array(repeating: (88, all), count: 8))))
        // Fewer than 7 scored days (the learning line says so), and parts that are not known.
        XCTAssertNil(unlike(night, scored(Array(repeating: (88, all), count: 6))))
        XCTAssertNil(unlike(nil, scored(Array(repeating: (88, all), count: 9))))
    }

    private func usual(_ score: Int, _ parts: Set<String>?, _ points: [TrendScorePoint]) -> UsualComparison? {
        UsualComparison.compute(day: "2026-11-29", score: score, parts: parts, points: points)
    }

    /// 14 days at 88 with sleep and 14 at 100 without it: each kind of day has its own usual, never 94.
    func testAnEvenSplitComparesEachWithItsOwn() throws {
        let noSleep = all.subtracting(["sleep"])
        let split = scored((0..<28).map { $0 % 2 == 0 ? (88, all) : (100, noSleep) })
        for (score, parts) in [(88, all), (100, noSleep)] {
            XCTAssertNil(unlike(parts, split))
            let own = try XCTUnwrap(usual(score, parts, split))
            XCTAssertEqual([own.usual, own.delta, own.days, own.scoredDays], [score, 0, 14, 28])
            XCTAssertEqual(own.detail, "Your usual is \(score), the middle of the 14 of your last 28 scored days that were scored like this one. "
                + "Previous night \(score == 88 ? "counts in this score, which it didn't" : "doesn't count in this score, as it did") on 14 of your last 28 scored days.")
        }
        XCTAssertEqual(usual(88, nil, split)?.usual, 94)   // the parts aren't known (Sleep, Activity)
        // One part missing in turn: no day counted all five, whatever each part did on its own (Codex, PR 221).
        let turns = ["hrv", "temperature", "resting_hr"]
        XCTAssertNotNil(unlike(all, scored((0..<9).map { (84 + $0 % 2, all.subtracting([turns[$0 % 3]])) })))
    }

    /// A new person: activity balance first counts on day 8 and takes the same nights from 62 to 73. The line
    /// goes on learning, and compares once days with activity balance make the usual.
    func testActivityBalanceThatStartsToCountIsNoGain() {
        for day in 8...20 {
            let now: Set<String> = ["sleep", "activity_balance"]
            let earlier = scored((1..<day).map { $0 < 8 ? (62, ["sleep"]) : (73, now) })
            let line = unlike(now, earlier)?.line
            if day < 15 {
                XCTAssertEqual(line, day == 8 ? "Different readings counted this time, so not compared"
                                   : "Not compared yet: \(day - 8) of 7 days scored the same way")
                XCTAssertNil(usual(73, now, earlier))
            } else {
                XCTAssertNil(line, "\(day)")
                XCTAssertEqual(usual(73, now, earlier)?.delta, 0)
            }
        }
        // Yesterday's steps are missing: 94 becomes 96 with the same night.
        XCTAssertNotNil(unlike(night, scored(Array(repeating: (94, all), count: 20))))
    }

    /// From day 28 on, HRV and resting heart rate are scored against the normal range: the same nights go from 92 to 99.
    func testANewWayOfScoringIsNoGain() throws {
        let ranged = Set(all.map { ["hrv", "resting_hr"].contains($0) ? ScoreBasis.rangePart($0) : $0 })
        let first = try XCTUnwrap(unlike(ranged, scored(Array(repeating: (92, all), count: 27))))
        XCTAssertEqual(first.line, "Scored in another way than before, so not compared")
        XCTAssertEqual(unlike(ranged, scored(Array(repeating: (92, all), count: 25) + Array(repeating: (99, ranged), count: 3)))?.line,
                       "Not compared yet: 3 of 7 days scored the same way")
        XCTAssertEqual(first.detail, "HRV balance is scored against your usual range now. It was scored another way on 27 of your last 27 scored days. "
                       + "Resting heart rate is scored against your usual range now. It was scored another way on 27 of your last 27 scored days. "
                       + "That alone can move the score, so it is not compared with your usual.")
        // Seven days later the days scored the new way make the usual: no gain, and no best until they are half.
        for n in 7...27 {
            let days = scored((0..<28).map { $0 < 28 - n ? (92, all) : (99, ranged) })
            XCTAssertNil(unlike(ranged, days))
            XCTAssertEqual(usual(99, ranged, days)?.delta, 0)
            XCTAssertEqual(AmbientLook.isPersonalBest(day: "2026-11-29", score: 100, parts: ranged, points: days), n >= 14)
            XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 99, parts: ranged, points: days))
        }
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 99, parts: ranged, points: scored(Array(repeating: (92, all), count: 27))))
        // Back to the 14 days before, after nights without HRV.
        let back = try XCTUnwrap(unlike(all, scored(Array(repeating: (99, all.subtracting(["hrv"]).union([ScoreBasis.rangePart("hrv")])), count: 20))))
        XCTAssertTrue(back.detail.hasPrefix("HRV balance is scored against your last 14 days now. It was scored another way on 20 of"), back.detail)
        // A part that is gone is said as before, whichever way it was scored.
        let lost = try XCTUnwrap(unlike(ranged.subtracting(["sleep"]), scored(Array(repeating: (92, ranged), count: 9))))
        XCTAssertEqual(lost.line, "Different readings counted this time, so not compared")
        XCTAssertTrue(lost.detail.hasPrefix("Previous night doesn't count in this score, as it did on 9 of"), lost.detail)
    }

    private let both: Set<String> = ["sleep_hours", "temperature"]

    /// A Readiness that used both own yardsticks: `score`, and what it would be with the hours alone, the temperature
    /// swing alone and neither.
    private func own(_ score: Int, hours: Int, temperature: Int, neither: Int) -> ScoreBasis {
        ScoreBasis(parts: all, own: both, scoreWithOnly: [both: score, ["sleep_hours"]: hours, ["temperature"]: temperature, []: neither])
    }

    private func days(_ rows: [(Int, ScoreBasis)]) -> [TrendScorePoint] {
        rows.enumerated().map { TrendScorePoint(iso: String(format: "2026-11-%02d", 29 - rows.count + $0), score: $1.0, basis: $1.1) }
    }

    /// Codex's cases on PR 225: from day 15 the night's times are scored against the person's own hours, and the
    /// temperature against their own swing. Only a morning whose score hangs on that waits for days that had it too.
    func testAnOwnYardstickIsNoGain() throws {
        let fixed = ScoreBasis(parts: all)
        let first = days(Array(repeating: (89, fixed), count: 14))
        for (now, text) in [(own(92, hours: 92, temperature: 88, neither: 88),
                             "Previous night's times are scored against your own usual hours now. They were scored against fixed hours"),
                            (own(92, hours: 89, temperature: 92, neither: 89),
                             "Skin temperature is scored against your own usual swing now. It was scored against a fixed one")] {
            let unlike = try XCTUnwrap(UsualComparison.unlike(day: "2026-11-29", basis: now, points: first))
            XCTAssertEqual(unlike.line, "Scored in another way than before, so not compared")
            XCTAssertTrue(unlike.detail.hasPrefix(text + " on 14 of your last 14 scored days. That alone"), unlike.detail)
            XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: 92, basis: now, points: first))
            XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 92, basis: now, points: first))
        }
        // The same score either way: compared at once, with every day.
        let same = own(83, hours: 83, temperature: 83, neither: 83)
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 83, basis: same, points: first)?.delta, -6)
        XCTAssertNil(UsualComparison.unlike(day: "2026-11-29", basis: same, points: first))
        // The count is of days scored like this one.
        let late = own(92, hours: 92, temperature: 88, neither: 88)
        for n in 1...7 {
            let later = days(Array(repeating: (89, fixed), count: 14) + (0..<n).map { (92, $0 % 2 == 0 ? late : same) })
            XCTAssertEqual(UsualComparison.unlike(day: "2026-11-29", basis: late, points: later)?.line,
                           n < 7 ? "Not compared yet: \(n) of 7 days scored the same way" : nil)
        }
    }

    /// Two yardsticks can cancel out, and small ones can add up: what counts is this score under the way each earlier
    /// day was scored.
    func testAnEarlierDayIsLikeThisOneByTheScoreItsOwnWayWouldGive() {
        let fixed = ScoreBasis(parts: all), hours = ScoreBasis(parts: all, own: ["sleep_hours"])
        XCTAssertTrue(own(85, hours: 81, temperature: 89, neither: 85).fits(fixed))
        XCTAssertFalse(own(85, hours: 81, temperature: 89, neither: 85).fits(hours))
        XCTAssertFalse(own(85, hours: 83, temperature: 83, neither: 81).fits(fixed))
        XCTAssertTrue(own(85, hours: 83, temperature: 83, neither: 81).fits(hours))
        XCTAssertEqual(own(85, hours: 83, temperature: 83, neither: 81).ownThatMatter, both)
        XCTAssertEqual(own(85, hours: 81, temperature: 89, neither: 85).ownThatMatter, both)
        XCTAssertEqual(own(85, hours: 84, temperature: 86, neither: 85).ownThatMatter, [])
    }

    private func sleep(_ score: Int, fixed: Int? = nil) -> ScoreBasis {
        ScoreBasis(parts: ["total", "timing"], own: fixed == nil ? [] : ["sleep_hours"],
                   scoreWithOnly: fixed.map { [["sleep_hours"]: score, []: $0] } ?? [[]: score])
    }

    /// Issue 234: 15 equal nights from 16:40 to 00:10. On day 15 the timing is scored against the person's own hours and
    /// the same night gives 100 in place of 90. That is no "10 above usual".
    func testOwnSleepHoursAreNoGainForSleep() {
        let fixed = Array(repeating: (90, sleep(90)), count: 14), now = sleep(100, fixed: 90)
        XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: 100, basis: now, points: days(fixed)))
        // With 7 days of the new way there is a usual again, made of those alone.
        for n in [6, 7] {
            let later = days(fixed + Array(repeating: (100, now), count: n))
            let c = UsualComparison.compute(day: "2026-11-29", score: 96, basis: sleep(96, fixed: 86), points: later)
            XCTAssertEqual(c?.shortLine, n == 7 ? "4 below usual" : nil)
        }
        // Someone who sleeps inside the fixed hours keeps the line all along.
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 93, basis: sleep(93, fixed: 93), points: days(fixed))?.shortLine,
                       "3 above usual")
        // A gap of 3 that is 1 with fixed hours isn't called one.
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 93, basis: sleep(93, fixed: 91), points: days(fixed))?.shortLine,
                       "about usual")
    }

    /// The other way round: when the sleep times vary too much, the fixed hours come back and the same night loses points.
    func testALostYardstickIsNoLoss() throws {
        let before = days(Array(repeating: (100, sleep(100, fixed: 90)), count: 14))
        XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: 90, basis: sleep(90), points: before))
        // 2 points less for the earlier nights by themselves: 3 below the usual is 1 below under the fixed hours.
        let near = days(Array(repeating: (92, sleep(92, fixed: 90)), count: 14))
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 89, basis: sleep(89), points: near)?.shortLine, "about usual")
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 86, basis: sleep(86), points: near)?.shortLine, "6 below usual")

        // Readiness says what changed.
        for (was, text) in [(own(92, hours: 92, temperature: 88, neither: 88),
                             "Previous night's times are scored against fixed hours now. They were scored against your own usual hours"),
                            (own(92, hours: 88, temperature: 92, neither: 88),
                             "Skin temperature is scored against a fixed swing now. It was scored against your own usual one")] {
            let now = ScoreBasis(parts: all, scoreWithOnly: [[]: 88]), points = days(Array(repeating: (92, was), count: 10))
            XCTAssertNil(UsualComparison.compute(day: "2026-11-29", score: 88, basis: now, points: points))
            let unlike = try XCTUnwrap(UsualComparison.unlike(day: "2026-11-29", basis: now, points: points))
            XCTAssertEqual(unlike.line, "Scored in another way than before, so not compared")
            XCTAssertEqual(unlike.detail, text + " on 10 of your last 10 scored days. That alone can move the score, so it is not "
                           + "compared with your usual.")
        }
    }

    /// Codex on PR 245: a change of yardstick that moves the score by a point or two keeps the days, but "2 above usual"
    /// was only that change, and "1 above" was a night that is worse under the same hours.
    func testAPointOrTwoFromTheYardstickAloneIsNoGainOrLoss() throws {
        let fixed = days(Array(repeating: (98, sleep(98)), count: 14))
        for (score, fixedScore, text) in [(100, 98, "about usual"), (99, 97, "about usual"), (100, 99, "2 above usual"),
                                          (97, 96, "1 below usual"), (98, 96, "right at usual")] {
            let c = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: score, basis: sleep(score, fixed: fixedScore), points: fixed))
            XCTAssertEqual(c.shortLine, text, "\(score)")
            XCTAssertEqual(c.standing, .atUsual)
            XCTAssertEqual(c.days, 14)
        }
        // The other way round: the own hours are gone after a break.
        let own = days(Array(repeating: (100, sleep(100, fixed: 98)), count: 13))
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 98, basis: sleep(98), points: own)?.shortLine, "about usual")
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 97, basis: sleep(97), points: own)?.shortLine, "about usual")
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 94, basis: sleep(94), points: own)?.shortLine, "6 below usual")
    }

    /// Codex on PR 245: all 28 days used their own hours, but the sheet counted only the 23 on which that moved the score by
    /// more than 2 points.
    func testALostYardstickIsCountedOnEveryDayThatUsedIt() throws {
        let strong = own(100, hours: 100, temperature: 97, neither: 97), weak = own(97, hours: 97, temperature: 99, neither: 99)
        let points = days(Array(repeating: (100, strong), count: 23) + Array(repeating: (97, weak), count: 5))
        let now = ScoreBasis(parts: all, own: ["temperature"], scoreWithOnly: [["temperature"]: 97, []: 97])
        let unlike = try XCTUnwrap(UsualComparison.unlike(day: "2026-11-29", basis: now, points: points))
        XCTAssertTrue(unlike.detail.contains("against your own usual hours on 28 of your last 28 scored days."), unlike.detail)
        // A yardstick that never moved a score by more than 2 points set no day apart, so it isn't named.
        XCTAssertFalse(unlike.detail.contains("Skin temperature"), unlike.detail)
    }

    /// Antigravity, PR 245: days that count are never named as what set other days apart.
    func testALostYardstickIsNotNamedWhenItsDaysCount() throws {
        let earlier = own(92, hours: 90, temperature: 90, neither: 88)
        // The day left out has the same yardsticks, but no sleep.
        let noSleep = ScoreBasis(parts: all.subtracting(["sleep"]), own: both, scoreWithOnly: earlier.scoreWithOnly)
        let points = days(Array(repeating: (92, earlier), count: 10) + [(92, noSleep)])
        let now = ScoreBasis(parts: all, own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: 90, []: 88])
        let c = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: 90, basis: now, points: points))
        XCTAssertEqual([c.days, c.scoredDays], [10, 11])
        XCTAssertEqual(c.leftOut?.contains("which it didn't on 1 of your last 11 scored days."), true, c.leftOut ?? "nil")
        // The other way round: today has both, and the ten days that count had a fixed temperature swing.
        let hoursOnly = days(Array(repeating: (90, now), count: 10) + [(92, noSleep)])
        let d = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: 92, basis: earlier, points: hoursOnly))
        XCTAssertEqual([d.days, d.scoredDays], [10, 11])
        XCTAssertEqual(d.leftOut?.contains("which it didn't on 1 of your last 11 scored days."), true, d.leftOut ?? "nil")
    }

    /// Codex, round 5: on day 15 the own temperature swing gives 2 points more today, and the 7 days with activity balance
    /// have a usual of 89 where today's way would give them 91. "3 above" was only the change of yardstick.
    func testATwoPointGainAndALowerUsualDontAddUp() throws {
        let start = ScoreBasis(parts: ["hrv", "resting_hr", "sleep"]), fixed = ScoreBasis(parts: all)
        let before = days(Array(repeating: (91, start), count: 7) + [88, 92, 89, 84, 87, 92, 92].map { ($0, fixed) })
        func compare(_ now: ScoreBasis) throws -> UsualComparison {
            try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: now.scoreWithOnly[both], basis: now, points: before))
        }
        let c = try compare(own(92, hours: 90, temperature: 92, neither: 90))
        XCTAssertEqual(c.standing, .atUsual)
        XCTAssertEqual([c.line, c.shortLine], ["Compared with you: about your usual", "about usual"])
        XCTAssertTrue(c.detail.hasPrefix("Your usual is 89, ") && c.detail.hasSuffix("so this one counts as about your usual."), c.detail)
        XCTAssertEqual(AmbientLook.eveningRecap(steps: 6000, readiness: 92, usual: c)?.contains("about your usual"), true)
        // A larger difference holds either way. A small one that turns around under the fixed way (88 against 89) doesn't.
        XCTAssertEqual(try compare(own(94, hours: 92, temperature: 94, neither: 92)).line, "Compared with you: 5 above your usual")
        XCTAssertEqual(try compare(own(90, hours: 88, temperature: 90, neither: 88)).line, "Compared with you: about your usual")
        XCTAssertEqual(try compare(own(90, hours: 90, temperature: 90, neither: 90)).line, "Compared with you: 1 above your usual")
        // The same for a loss.
        XCTAssertEqual(try compare(own(86, hours: 88, temperature: 86, neither: 88)).standing, .atUsual)
        XCTAssertEqual(try compare(own(84, hours: 86, temperature: 84, neither: 86)).standing, .below)
    }

    /// Codex, round 6: when the days of each way of scoring show the same difference by themselves, it is said. More than
    /// half of the days scored one way are enough, because then the others can't change it, whatever they had scored.
    func testMostDaysScoredOneWayAreEnough() throws {
        let fixed = ScoreBasis(parts: all), hours = ScoreBasis(parts: all, own: ["sleep_hours"])
        func today(_ score: Int, neither: Int) -> ScoreBasis {
            ScoreBasis(parts: all, own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: score, []: neither])
        }
        func compare(_ now: ScoreBasis, _ rows: [(Int, ScoreBasis)]) throws -> UsualComparison {
            let score = now.scoreWithOnly[["sleep_hours"]]
            return try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: score, basis: now, points: days(rows)))
        }
        func rows(_ a: Int, _ n: Int, _ b: Int, _ m: Int) -> [(Int, ScoreBasis)] {
            Array(repeating: (a, fixed), count: n) + Array(repeating: (b, hours), count: m)
        }
        let higher = today(92, neither: 91), lower = today(88, neither: 89)
        for turned in [false, true] {
            let up = rows(88, 7, 89, 8), down = rows(92, 7, 91, 8)
            let c = try compare(higher, turned ? up.reversed() : up)
            XCTAssertEqual([c.line, c.standing.rawValue], ["Compared with you: 3 above your usual", "above"])
            XCTAssertFalse(c.detail.contains("less certain"), c.detail)
            XCTAssertEqual(try compare(lower, turned ? down.reversed() : down).line, "Compared with you: 3 below your usual")
        }
        // With half of the days or fewer it can't be told, and by the fixed hours it is only 2.
        for (n, m, standing) in [(1, 13, UsualComparison.Standing.above), (7, 8, .above), (7, 7, .atUsual), (8, 7, .atUsual)] {
            XCTAssertEqual(try compare(higher, rows(89, n, 89, m)).standing, standing, "\(n), \(m)")
            XCTAssertEqual(try compare(lower, rows(91, n, 91, m)).standing, standing == .above ? .below : .atUsual, "\(n), \(m)")
        }
        // Days that don't count for the usual have no say, whatever they show.
        let other = (60, ScoreBasis(parts: ["sleep"]))
        XCTAssertEqual(try compare(higher, Array(repeating: other, count: 5) + rows(88, 7, 89, 8)).standing, .above)
        // A difference of 2 keeps its number.
        XCTAssertEqual(try compare(today(91, neither: 89), rows(88, 7, 89, 8)).line, "Compared with you: 2 above your usual")
    }

    /// Codex, PR 245: nights at 100, then nights at 99 by either way of scoring. As the 28 days move on, fewer and fewer of
    /// them used fixed hours. Once most used the person's own, the line stays the same. At 14 and 14 fixed hours for all
    /// nights give the same score as usual, and what the 14 would score by the own hours isn't known.
    func testASmallRealDifferenceStaysWhileTheFixedNightsRunOut() throws {
        for (usual, usualFixed, now, line) in [(100, 98, 99, "1 below usual"), (90, 92, 91, "1 above usual")] {
            let today = ScoreBasis(parts: ["timing"], own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: now, []: now])
            let own = ScoreBasis(parts: ["timing"], own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: usual, []: usualFixed])
            let fixed = ScoreBasis(parts: ["timing"], scoreWithOnly: [[]: usual])
            for left in 0...14 {
                let points = days(Array(repeating: (usual, fixed), count: left) + Array(repeating: (usual, own), count: 28 - left))
                XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: now, basis: today, points: points)?.shortLine,
                               left < 14 ? line : "about usual", "\(left)")
            }
        }
        // One night that ties by fixed hours doesn't hide what the other 27 show.
        for (score, fixed, before, beforeFixed, line) in [(99, 98, 100, 98, "1 below usual"), (100, 98, 99, 98, "1 above usual")] {
            let points = days([(beforeFixed, sleep(beforeFixed))] + Array(repeating: (before, sleep(before, fixed: beforeFixed)), count: 27))
            XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: score, basis: sleep(score, fixed: fixed), points: points)?.shortLine, line)
        }
    }

    /// Codex, PR 245, round 4: one odd night with fixed hours (87) and 27 with the person's own. Today is 100, or 98 with
    /// fixed hours like the others. The odd night could have been 98 at most, so "1 above" is sure. If it could have been
    /// 100, the middle could be too. The reverse the same way.
    func testANightCountsWithTheScoresItCouldHaveHad() throws {
        for (above, could, line) in [(true, 87...98, "1 above usual"), (true, 87...100, "about usual"),
                                     (false, 76...87, "1 below usual"), (false, 74...87, "about usual")] {
            func turned(_ n: Int) -> Int { above ? n : 174 - n }
            let odd = ScoreBasis(parts: ["total", "timing"], scoreWithOnly: [[]: 87], couldBe: [["sleep_hours"]: could])
            let rows = [(87, odd)] + Array(repeating: (turned(99), sleep(turned(99), fixed: turned(98))), count: above ? 14 : 13)
                + Array(repeating: (turned(100), sleep(turned(100), fixed: turned(98))), count: above ? 13 : 14)
            let c = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: turned(100), basis: sleep(turned(100), fixed: turned(98)),
                                                          points: days(rows)))
            XCTAssertEqual([c.usual, c.days], [turned(99), 28])
            XCTAssertEqual(c.shortLine, line)
        }
    }

    /// Day 18 of a made-up history. Changing the way the earlier days were scored moves the
    /// middle from 86 to 85, even though today's 83 doesn't move at all. Check the reverse too.
    func testTheUsualCanMoveEvenWhenTodayDoesNot() throws {
        let fixed = ScoreBasis(parts: all)
        for above in [false, true] {
            func value(_ n: Int) -> Int { above ? 170 - n : n }
            let rows = [90, 78, 84, 83, 83, 86, 90].map { (value($0), fixed) }
                + [86, 85, 88].map { n in
                    let earlier = value(n == 86 ? 84 : n)
                    return (value(n), own(value(n), hours: earlier, temperature: value(n), neither: earlier))
                }
            let score = above ? 88 : 83
            let now = own(score, hours: score, temperature: score, neither: score)
            let u = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: score, basis: now, points: days(rows)))
            XCTAssertEqual([u.usual, u.days], [above ? 85 : 86, 10])
            XCTAssertEqual(u.standing, .atUsual)
            XCTAssertEqual(u.line, "Compared with you: about your usual")
        }
    }

    /// Only four days have personal hours. Both ways still show three points over the same
    /// eleven days. Don't compare today's fixed score against the mixed middle.
    func testAConsistentComparisonCanConfirmADifferenceBeforeSevenPersonalDays() throws {
        for direction in [-1, 1] {
            let earlier = 85 - direction
            let fixed = ScoreBasis(parts: all)
            let recent = own(85, hours: 85, temperature: earlier, neither: earlier)
            let rows = Array(repeating: (earlier, fixed), count: 4)
                + Array(repeating: (85, fixed), count: 3) + Array(repeating: (85, recent), count: 4)
            let score = 85 + 3 * direction
            let now = own(score, hours: score, temperature: score - direction, neither: score - direction)
            let u = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: score, basis: now, points: days(rows)))
            XCTAssertEqual([u.usual, u.days], [85, 11])
            XCTAssertEqual(u.standing, direction == 1 ? .above : .below)
            XCTAssertEqual(u.line, "Compared with you: 3 \(direction == 1 ? "above" : "below") your usual")
        }
    }

    /// Only the temperature rule changes. Dropping the personal hours too would hide the change. A day that has no score
    /// under personal hours counts against the difference, and is never left out.
    func testKeepTheSettingSharedByBothMethods() {
        let now = own(92, hours: 91, temperature: 92, neither: 90)
        let hours = ScoreBasis(parts: all, own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: 88, []: 89])
        let recent = own(89, hours: 88, temperature: 89, neither: 89)
        let rows = Array(repeating: (88, hours), count: 4) + Array(repeating: (89, recent), count: 6)
        let confirmed = UsualComparison.compute(day: "2026-11-29", score: 92, basis: now, points: days(rows))
        XCTAssertEqual(confirmed?.line, "Compared with you: 3 above your usual")
        // By the temperature alone today is 91, only 2 above.
        let today = own(92, hours: 91, temperature: 91, neither: 90)
        for (n, words) in [(9, "3 above your usual"), (10, "about your usual")] {
            let more = rows + Array(repeating: (89, ScoreBasis(parts: all, own: ["temperature"])), count: n)
            let c = UsualComparison.compute(day: "2026-11-29", score: 92, basis: today, points: days(more))
            XCTAssertEqual(c?.days, 10 + n)
            XCTAssertEqual(c?.line, "Compared with you: " + words)
        }
    }

    func testWhyThisScoreGivesTheComparisonOnce() throws {
        let window = days(Array(repeating: (89, ScoreBasis(parts: all)), count: 7))
        for score in [92, 94] {
            let now = own(score, hours: score, temperature: score - 1, neither: score - 1)
            let u = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: score, basis: now, points: window))
            if score == 92 {
                XCTAssertEqual(u.detailForSheet, u.detail)
                XCTAssertEqual(u.detailForSheet.components(separatedBy: "about your usual").count, 2)
            } else {
                XCTAssertEqual(u.detailForSheet, "\(u.detail) Compared with you: 5 above your usual.")
            }
        }
    }

    /// The note names a fixed value only when its part counts and one of these days used it (issue 252).
    func testTheNoteNamesOnlyTheFixedValuesThatWereUsed() throws {
        // Seven days at 89, then a day at 91 that has `new` as well: 2 points that come from it alone.
        func note(_ parts: Set<String>, before: Set<String> = [], new: String) throws -> String {
            let then = ScoreBasis(parts: parts, own: before, scoreWithOnly: [before: 89])
            let now = ScoreBasis(parts: parts, own: before.union([new]), scoreWithOnly: [before.union([new]): 91, before: 89])
            let u = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: 91, basis: now,
                                                          points: days(Array(repeating: (89, then), count: 7))))
            XCTAssertTrue(u.couldBeTheYardstick, "\(parts)")
            return u.detail
        }
        let hours = "Some days used fixed sleep hours. ", swing = "Some days used a fixed temperature swing. "
        let either = "Some days used fixed sleep hours or a fixed temperature swing. "
        let sleep = "sleep_hours", temperature = "temperature"
        XCTAssertTrue(try note(["total", "timing"], new: sleep).contains(hours))
        XCTAssertTrue(try note(["sleep", "hrv"], new: sleep).contains(hours))
        XCTAssertTrue(try note(["hrv", "temperature"], new: temperature).contains(swing))
        let whole: Set<String> = ["sleep", "hrv", "temperature"]
        XCTAssertTrue(try note(whole, new: sleep).contains(either), "no day had an own temperature swing")
        XCTAssertTrue(try note(whole, new: temperature).contains(either))
        XCTAssertTrue(try note(whole, before: [temperature], new: sleep).contains(hours))
        XCTAssertTrue(try note(whole, before: [sleep], new: temperature).contains(swing))
        // Today alone fell back to a fixed swing, and a day that isn't compared used fixed hours.
        let owned = own(91, hours: 89, temperature: 91, neither: 89)
        let back = ScoreBasis(parts: all, own: [sleep], scoreWithOnly: [[sleep]: 89, []: 89])
        let other = ScoreBasis(parts: ["hrv", "sleep"], scoreWithOnly: [[]: 91])
        let u = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: 89, basis: back,
                                                      points: days([(91, other)] + Array(repeating: (91, owned), count: 7))))
        XCTAssertTrue(u.couldBeTheYardstick)
        XCTAssertTrue(u.detail.contains(swing), u.detail)
        // Nothing is kept where there is no note, so two comparisons that read the same are equal.
        let same = ScoreBasis(parts: ["sleep", "hrv"]), seven = days(Array(repeating: (80, same), count: 7))
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 85, basis: same, points: seven),
                       UsualComparison(usual: 80, delta: 5, days: 7))
    }

    func testAnUncertainComparisonNeverGetsAFourWeekHigh() throws {
        let fixed = ScoreBasis(parts: all, scoreWithOnly: [[]: 89])
        let recent = own(89, hours: 89, temperature: 89, neither: 89)
        let window = days(Array(repeating: (89, fixed), count: 8) + Array(repeating: (89, recent), count: 8))
        let uncertain = own(92, hours: 92, temperature: 91, neither: 91)
        let u = try XCTUnwrap(UsualComparison.compute(day: "2026-11-29", score: 92, basis: uncertain, points: window))
        XCTAssertTrue(u.couldBeTheYardstick)
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 92, basis: uncertain, points: window))
        // A clear high still counts, including a one-point high without uncertainty.
        for (score, neither, high) in [(90, 90, true), (90, 89, false), (93, 92, true)] {
            let now = own(score, hours: score, temperature: neither, neither: neither)
            XCTAssertEqual(AmbientLook.isPersonalBest(day: "2026-11-29", score: score, basis: now, points: window), high, "\(score), \(neither)")
        }
        // 12 of 13 days make "1 above your usual" sure, but the last one could have been as high by the person's own way.
        let most = days([(89, fixed)] + Array(repeating: (89, recent), count: 12)), now = own(90, hours: 90, temperature: 89, neither: 89)
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-29", score: 90, basis: now, points: most)?.line, "Compared with you: 1 above your usual")
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 90, basis: now, points: most))

        // Codex, round 4: a day that the change moved by more than 2 points isn't one of the matching days, but it can have
        // been as high. Here the fixed hours are back: day 51 showed 97 and scores 100 with them, a tie.
        for (withFixed, high) in [(100, false), (99, true)] {
            let points = days([(97, sleep(97, fixed: withFixed))] + Array(repeating: (99, sleep(99)), count: 22)
                              + Array(repeating: (96, sleep(96)), count: 5))
            XCTAssertEqual(AmbientLook.isPersonalBest(day: "2026-11-29", score: 100, basis: sleep(100), points: points), high)
        }
        // And here the own hours have just come in: the 14 nights before them scored 97, as today does with fixed hours.
        for (withFixed, could, high) in [(97, 97...100, false), (97, 97...99, true), (99, 97...100, true)] {
            let before = ScoreBasis(parts: ["total", "timing"], scoreWithOnly: [[]: 97], couldBe: [["sleep_hours"]: could])
            let points = days(Array(repeating: (97, before), count: 14) + Array(repeating: (95, sleep(95, fixed: 95)), count: 14))
            XCTAssertEqual(AmbientLook.isPersonalBest(day: "2026-11-29", score: 100, basis: sleep(100, fixed: withFixed), points: points),
                           high, "\(withFixed), \(could)")
        }
    }

    /// A point of rounding on one morning must not change which days make the usual (Codex, day 22 to 24).
    func testAPointOfRoundingKeepsTheSameDays() {
        let fixed = ScoreBasis(parts: all)
        let window = days(Array(repeating: (92, fixed), count: 14) + Array(repeating: (88, own(88, hours: 88, temperature: 88, neither: 88)), count: 8))
        for neither in [92, 91, 92] {
            let now = own(92, hours: 92, temperature: neither, neither: neither)
            let c = UsualComparison.compute(day: "2026-11-29", score: 92, basis: now, points: window)
            XCTAssertEqual(c?.usual, 92)
            XCTAssertEqual(c?.days, 22)
        }
        // For "Your highest in 4 weeks" even a point has to be the person's own.
        let gain = own(93, hours: 93, temperature: 92, neither: 92)
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 93, basis: gain, points: window))
        XCTAssertTrue(AmbientLook.isPersonalBest(day: "2026-11-29", score: 93, basis: own(93, hours: 93, temperature: 93, neither: 93), points: window))
    }

    /// Days on which the reading didn't count weren't scored against anything.
    func testOnlyDaysThatCountedTheReadingWereScoredAnotherWay() throws {
        let sleepOnly = ScoreBasis(parts: ["sleep"]), fixed = ScoreBasis(parts: all)
        let now = own(87, hours: 83, temperature: 87, neither: 83)
        let first = days(Array(repeating: (90, sleepOnly), count: 3) + Array(repeating: (84, fixed), count: 11))
        let unlike = try XCTUnwrap(UsualComparison.unlike(day: "2026-11-29", basis: now, points: first))
        XCTAssertTrue(unlike.detail.contains("It was scored against a fixed one on 11 of your last 14 scored days."), unlike.detail)
        let late = own(87, hours: 87, temperature: 83, neither: 83), noSleep = ScoreBasis(parts: all.subtracting(["sleep"]))
        let gap = days(Array(repeating: (84, fixed), count: 13) + [(84, noSleep)])
        XCTAssertTrue(try XCTUnwrap(UsualComparison.unlike(day: "2026-11-29", basis: late, points: gap)).detail
            .contains("They were scored against fixed hours on 13 of your last 14 scored days."))
    }

    /// When the days that make the usual change, the sheet says what set the others apart.
    func testTheSheetSaysWhatTheOtherDaysHad() throws {
        let noSleep = all.subtracting(["sleep"])
        let mixed = scored(Array(repeating: (90, all), count: 20) + Array(repeating: (100, noSleep), count: 7))
        XCTAssertEqual(usual(95, noSleep, mixed)?.detail, "Your usual is 100, the middle of the 7 of your last 27 scored days that were "
            + "scored like this one. Previous night doesn't count in this score, as it did on 20 of your last 27 scored days.")
    }

    /// Days outside the window, without a score, and the day itself never count.
    func testOnlyScoredDaysInTheWindowMakeUpTheSeven() {
        let six = scored(Array(repeating: (88, all), count: 6)) + [TrendScorePoint(iso: "2026-11-20", score: 88, parts: night)]
        for extra in [TrendScorePoint(iso: "2026-10-31", score: 88, parts: all), TrendScorePoint(iso: "2026-11-15", score: nil, parts: all),
                      TrendScorePoint(iso: "2026-11-29", score: 88, parts: all)] {
            XCTAssertEqual(unlike(all, six + [extra])?.line, "Not compared yet: 6 of 7 days scored the same way", extra.iso)
        }
        XCTAssertNil(unlike(all, six + [TrendScorePoint(iso: "2026-11-01", score: 88, parts: all)]))
    }
}

/// Most tests only need the parts.
extension TrendScorePoint {
    init(iso: String, score: Int?, parts: Set<String>?) { self.init(iso: iso, score: score, basis: parts.map { ScoreBasis(parts: $0) }) }
}

extension UsualComparison {
    static func compute(day: String, score: Int?, parts: Set<String>?, points: [TrendScorePoint]) -> UsualComparison? {
        compute(day: day, score: score, basis: parts.map { ScoreBasis(parts: $0) }, points: points)
    }

    static func unlike(day: String, parts: Set<String>?, points: [TrendScorePoint]) -> Unlike? {
        unlike(day: day, basis: parts.map { ScoreBasis(parts: $0) }, points: points)
    }
}

extension AmbientLook {
    static func isPersonalBest(day: String, score: Int?, parts: Set<String>?, points: [TrendScorePoint]) -> Bool {
        isPersonalBest(day: day, score: score, basis: parts.map { ScoreBasis(parts: $0) }, points: points)
    }
}
