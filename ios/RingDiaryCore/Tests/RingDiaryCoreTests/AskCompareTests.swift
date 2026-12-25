@testable import RingDiaryCore
import XCTest

/// Ask Raavu's four comparisons (issue 151). All data here is made up.
final class AskCompareTests: XCTestCase {
    /// Wednesday.
    let today = "2026-12-16"
    let en = Locale(identifier: "en_GB")
    var t: Int { IsoDay.days(today)! }

    func sp(_ s: String) -> String { s.replacingOccurrences(of: Wording.unitGap, with: " ") }

    /// 30 days ending today: 7 h asleep, 6,000 steps (none for today), unless `change` says otherwise.
    func days(_ change: (Int, inout AskNight) -> Void = { _, _ in }) -> [AskNight] {
        (-29...0).map { k in
            var n = AskNight(day: IsoDay.iso(t + k)!, asleepMinutes: 420, inBedMinutes: 480, bedtimeMinute: 23 * 60,
                             wakeMinute: 7 * 60, restingHR: 58, steps: k == 0 ? nil : 6_000)
            change(k, &n)
            return n
        }
    }

    /// The answer with "Tue, 15 Dec" as "Tue 15 Dec": Linux and Apple's systems write the date differently.
    func ask(_ topic: AskTopic, _ nights: [AskNight], lastNightIn: Bool = true) -> AskFacts {
        var f = AskRaavu.facts(for: AskQuery(topic: topic), nights: nights, tags: DayTagLog(), today: today,
                               lastNightIn: lastNightIn, locale: en)
        func plain(_ s: String) -> String {
            s.replacingOccurrences(of: #"\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun), "#, with: "$1 ", options: .regularExpression)
        }
        f.lines = f.lines.map(plain)
        f.numbers = f.numbers.map(plain)
        return f
    }

    func readiness(_ score: Int, _ parts: [(name: String, value: Int)], own: Set<String> = [],
                   with: [Set<String>: Int] = [:], range: Bool = false) -> AskReadiness {
        AskReadiness(points: ScorePoints.compute(score: score, parts: parts)!,
                     basis: ScoreBasis(parts: Set(parts.map { range && $0.name == "hrv" ? ScoreBasis.rangePart("hrv") : $0.name }),
                                       own: own, scoreWithOnly: with))
    }

    // MARK: Readiness since yesterday

    func testTheReadinessChangeIsSharedOutOverItsParts() {
        // Weights 25, 25 and 25: a third of the points each.
        let now = readiness(90, [("resting_hr", 100), ("hrv", 70), ("sleep", 100)])
        let then = readiness(80, [("resting_hr", 100), ("hrv", 100), ("sleep", 40)])
        let f = ask(.readiness, days { k, n in if k == 0 { n.readiness = now }; if k == -1 { n.readiness = then } })
        XCTAssertEqual(f.lines[0], "Readiness is 90 today, 10 more than yesterday's 80 (Tue 15 Dec).")
        XCTAssertEqual(f.lines[1], "What moved most: previous night (20 more), HRV balance (10 fewer).")
        XCTAssertEqual(f.lines.count, 2)
        XCTAssertEqual(f.numbers.count, 3)
        XCTAssertTrue(f.numbers.contains("Previous night: 33 of 33 points today, 13 of 33 yesterday"), "\(f.numbers)")
    }

    func testReadinessScoredInAnotherWayIsNotCompared() {
        let full = readiness(88, [("resting_hr", 100), ("hrv", 100), ("sleep", 64)])
        func lines(_ now: AskReadiness, _ then: AskReadiness) -> [String] {
            ask(.readiness, days { k, n in if k == 0 { n.readiness = now }; if k == -1 { n.readiness = then } }).lines
        }
        // The same morning without a sleep record scores 100: no gain is claimed, and no part is named as the reason.
        let without = lines(readiness(100, [("resting_hr", 100), ("hrv", 100)]), full)
        XCTAssertEqual(without, ["Readiness is 100 today and was 88 yesterday (Tue 15 Dec), but the two were not scored alike.",
                                 "Previous night counted yesterday and not today.",
                                 "That alone can move the score, so Raavu doesn't compare them."])
        XCTAssertTrue(lines(full, readiness(100, [("resting_hr", 100), ("hrv", 100)])).contains("Previous night counts today and didn't yesterday."))
        XCTAssertTrue(lines(readiness(88, [("resting_hr", 100), ("hrv", 100), ("sleep", 64)], range: true), full)
            .contains("HRV balance is scored in another way today than yesterday."))
        // The person's own sleep hours move this score by 9 points, on either of the two days.
        let own = readiness(88, [("resting_hr", 100), ("hrv", 100), ("sleep", 64)], own: ["sleep_hours"],
                            with: [["sleep_hours"]: 88, []: 79])
        let fixed = readiness(79, [("resting_hr", 100), ("hrv", 100), ("sleep", 37)], with: [[]: 79])
        for l in [lines(own, fixed), lines(fixed, own)] {
            XCTAssertTrue(l.contains("One of them uses more of your own history than the other."), "\(l)")
        }
        // Moving it by 2 or less, they are compared, and the answer says that some of it can come from that.
        let near = readiness(88, [("resting_hr", 100), ("hrv", 100), ("sleep", 64)], own: ["sleep_hours"],
                             with: [["sleep_hours"]: 88, []: 87])
        XCTAssertTrue(lines(near, fixed)[0].hasPrefix("Readiness is 88 today, 9 more than"))
        XCTAssertTrue(lines(near, fixed).last!.hasPrefix("Up to 2 points of this can come from how"))
        // With another yardstick on each of the two days, each can move its own score by 2.
        let other = readiness(84, [("resting_hr", 100), ("hrv", 100), ("sleep", 52)], own: ["temperature"],
                              with: [["temperature"]: 84, []: 85])
        XCTAssertTrue(lines(near, other).last!.hasPrefix("Up to 4 points of this can come from how"), "\(lines(near, other))")
    }

    func testReadinessThatIsMissingOrUnchangedSaysSo() {
        let r = readiness(88, [("resting_hr", 100), ("hrv", 100), ("sleep", 64)])
        XCTAssertEqual(ask(.readiness, days()).lines, ["There is no Readiness for today yet."])
        XCTAssertEqual(ask(.readiness, days { k, n in if k == 0 { n.readiness = r } }).lines,
                       ["Readiness is 88 today. Yesterday has none, so there is nothing to compare it with."])
        XCTAssertEqual(ask(.readiness, days(), lastNightIn: false).lines,
                       ["There is no Readiness for today yet. " + AskRaavu.pendingLine])
        XCTAssertEqual(ask(.readiness, days { _, n in n.readiness = r }, lastNightIn: false).lines,
                       ["Today's Readiness isn't compared yet. " + AskRaavu.pendingLine])
        XCTAssertEqual(ask(.readiness, days { _, n in n.readiness = r }).lines,
                       ["Readiness is 88 today, the same as yesterday (Tue 15 Dec).", "Every part gave the same points."])
    }

    // MARK: against the week before

    func testSleepIsComparedOverTheSameWeekdays() {
        let f = ask(.sleepWeek, days { k, n in if k > -7 { n.asleepMinutes = 450 }; if k == -9 { n.asleepMinutes = nil } })
        XCTAssertEqual(f.lines[0], "Nights that ended Thu 10 Dec to Wed 16 Dec, each next to the same weekday a week earlier.")
        XCTAssertEqual(sp(f.lines[1]), "Estimated time asleep: 7 h 30 m on average, 30 m longer than the week before (7 h).")
        // k = -9 pairs with k = -2: both nights of that weekday are left out.
        XCTAssertEqual(f.lines[2], "1 weekday is left out, because one of the two nights is missing, or was under 3 or over 16 hours.")
        XCTAssertEqual(f.numbers.count, 6)
        XCTAssertEqual(sp(f.numbers.last!), "Wed 16 Dec: 7 h 30 m; Wed 9 Dec: 7 h")
        // One weekend night each week must never meet a weekday night.
        for n in f.numbers {
            let two = n.components(separatedBy: "; ").map { $0.prefix(3) }
            XCTAssertEqual(two[0], two[1], n)
        }
        // Before the morning's sync the week ends a day earlier, still seven nights.
        let before = ask(.sleepWeek, days(), lastNightIn: false)
        XCTAssertTrue(before.lines[0].contains("Wed 9 Dec to Tue 15 Dec"), before.lines[0])
        XCTAssertTrue(before.lines[1].contains("about the same as the week before"), before.lines[1])
        XCTAssertEqual(before.lines.last, AskRaavu.pendingLine)
        // A damaged night (longer asleep than in bed) counts as missing.
        XCTAssertEqual(ask(.sleepWeek, days { k, n in if k == 0 { n.asleepMinutes = 500 } }).numbers.count, 6)
    }

    func testStepsLeaveTodayOut() {
        let f = ask(.stepsWeek, days { k, n in n.steps = k == 0 ? 90_000 : k >= -7 ? 5_000 : 7_500 })
        XCTAssertEqual(f.lines, ["Wed 9 Dec to Tue 15 Dec, each next to the same weekday a week earlier.",
                                 "Steps a day: 5,000 on average, 2,500 fewer than the week before (7,500).",
                                 "Today isn't counted: it isn't over yet."])
        XCTAssertTrue(ask(.stepsWeek, days { k, n in if k >= -7 { n.steps = 6_499 } }).lines[1].contains("about the same"))
        XCTAssertTrue(ask(.stepsWeek, days { k, n in if k >= -7 { n.steps = 6_500 } }).lines[1].contains("500 more than"))
    }

    func testFewerThanFourWeekdaysAreNotCompared() {
        for topic in [AskTopic.sleepWeek, .stepsWeek] {
            func facts(_ have: Int) -> AskFacts {
                ask(topic, days { k, n in
                    let last = topic == .sleepWeek ? 0 : -1
                    if k > last - 7, k <= last - have { n.asleepMinutes = nil; n.steps = nil }
                })
            }
            XCTAssertTrue(facts(3).lines[0].contains("3 of 7 weekdays have both"), facts(3).plain)
            XCTAssertTrue(facts(3).lines[1].contains("once 4 do"), facts(3).plain)
            XCTAssertTrue(facts(4).lines[1].contains("on average"), facts(4).plain)
            XCTAssertTrue(facts(4).plain.contains("3 weekdays are left out"), facts(4).plain)
        }
    }

    /// A day the ring hasn't sent to its end has no steps here (`RingHistory.wholeStepDays`), so it moves neither answer.
    /// So does a day with 0 steps: the ring wasn't worn.
    func testADayNotReadToItsEndIsLeftOutOfBothStepAnswers() {
        for left in [nil, 0] {
            let week = ask(.stepsWeek, days { k, n in n.steps = k == -1 ? left : 8_000 })
            XCTAssertEqual(week.lines[1], "Steps a day: 8,000 on average, about the same as the week before (8,000).")
            XCTAssertEqual(week.lines[2], "1 weekday is left out, because one of the two days is missing, has no steps or wasn't read to its end.")
            XCTAssertEqual(week.numbers.count, 6)
        }
        let sleep = ask(.stepsSleep, days { k, n in n.steps = k == -1 ? nil : (-k - 1) / 7 % 2 == 0 ? 9_000 : 5_000 })
        XCTAssertFalse(sleep.numbers.contains { $0.contains("Tue 15 Dec") }, "\(sleep.numbers)")
        XCTAssertGreaterThan(sleep.numbers.count, 10)
    }

    // MARK: steps and the night after

    func testEachDayOfStepsMeetsTheNightThatFollowed() {
        // More steps every second week, and only the night that ends the next morning is longer.
        let f = ask(.stepsSleep, days { k, n in
            let week = (-k - 1) / 7
            if k < 0 { n.steps = week % 2 == 0 ? 9_000 : 5_000 }
            if (-k) / 7 % 2 == 0 { n.asleepMinutes = 450 }   // the night after day k - 1
        })
        XCTAssertTrue(f.lines[0].hasPrefix("In the last 30 days, 14 pairs of the same weekday were at least 1,000 steps apart"), f.lines[0])
        XCTAssertEqual(f.lines[1], "The night after the day with more steps was longer in 14, shorter in 0 and within 10 minutes in 0.")
        XCTAssertEqual(sp(f.lines[2]), "Average time asleep: 7 h 30 m after the days with more steps, 7 h after the others.")
        XCTAssertTrue(f.lines[3].contains("doesn't show that the steps made the difference"))
        XCTAssertEqual(f.numbers.count, 14)
        XCTAssertTrue(f.numbers.allSatisfy { sp($0).contains("9,000 steps, then 7 h 30 m asleep") }, "\(f.numbers)")
    }

    func testPairsNeedAThousandStepsAndAreChosenBySteps() {
        let mon = IsoDay.days("2026-11-23")!
        let steps = [mon: 5_000, mon + 7: 5_999, mon + 14: 6_100, mon + 21: 5_100]
        let nights = Dictionary(uniqueKeysWithValues: steps.keys.map { ($0 + 1, 400) })
        let pairs = AskRaavu.stepPairs(steps: steps, asleep: nights, through: t - 1)
        // 5,000 and 5,999 are too close; 5,999 and 6,100 as well; 6,100 and 5,100 are a pair.
        XCTAssertEqual(pairs.map { [$0.high, $0.low] }, [[mon + 14, mon + 21]])
        // A day without its night is not used, and the days round it can still pair up.
        XCTAssertEqual(AskRaavu.stepPairs(steps: steps, asleep: nights.filter { $0.key != mon + 15 }, through: t - 1).count, 0)
        XCTAssertEqual(AskRaavu.stepPairs(steps: steps.merging([mon + 21: 7_500]) { $1 }, asleep: nights.filter { $0.key != mon + 15 },
                                          through: t - 1).map { [$0.high, $0.low] }, [[mon + 21, mon + 7]])
        // The 30 days count today, so the day before the first of them is out.
        for (first, pairs) in [(t - 30, 0), (t - 29, 1)] {
            XCTAssertEqual(AskRaavu.stepPairs(steps: [first: 9_000, first + 7: 5_000], asleep: [first + 1: 400, first + 8: 400],
                                              through: t - 1).count, pairs)
        }
        XCTAssertTrue(ask(.stepsSleep, days()).lines[0].contains(" 0 pairs of the same weekday were"))
        XCTAssertTrue(ask(.stepsSleep, days()).lines[1].contains("from 4 pairs on"))
    }

    // MARK: the questions

    func testTheComparisonsAreAskedInWordsAndNeverSuggested() {
        for (topic, questions) in AskQuestions.comparisons {
            for q in questions { XCTAssertEqual(AskQuestions.answer(q + "?"), AskQuery(topic: topic), q) }
            XCTAssertEqual(AskRaavu.sorted(of: topic.rawValue), .unreadable)
            XCTAssertFalse(AskRaavu.sortInstructions.contains(topic.rawValue))
        }
        XCTAssertEqual(Set(AskQuestions.comparisons.map(\.0)), Set(AskTopic.comparisons))
        // Their words don't widen what the model may be asked about.
        XCTAssertFalse(AskQuestions.listWords.contains("steps") || AskQuestions.listWords.contains("readiness"))
        for q in ["Do steps cause longer sleep?", "Will more steps help me sleep?", "How did I sleep after 10,000 steps?",
                  "Did my heart rate change since yesterday?", "Why is my Readiness low?"] {
            XCTAssertNil(AskQuestions.answer(q), q)
        }
    }

    func testTheSampleNightsAnswerAllFour() {
        let nights = AskRaavu.sampleNights(today: today)
        for topic in AskTopic.comparisons {
            let f = ask(topic, nights)
            XCTAssertGreaterThanOrEqual(f.numbers.count, topic == .readiness ? 3 : AskRaavu.minPairs, "\(topic) \(f.plain)")
            for word in ["because of your steps", "you should", "healthy", "normal"] { XCTAssertFalse(f.plain.lowercased().contains(word)) }
        }
    }
}
