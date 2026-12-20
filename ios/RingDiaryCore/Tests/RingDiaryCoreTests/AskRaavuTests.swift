@testable import RingDiaryCore
import XCTest

/// Ask Raavu: the facts for each question, the keyword match, the model's label and the sample data
/// (sample nights and tags). All data here is made up.
final class AskRaavuTests: XCTestCase {
    /// Wednesday.
    let today = "2026-12-16"
    let en = Locale(identifier: "en_GB")

    /// The text with the units' no-break spaces as plain spaces.
    func sp(_ s: String) -> String { s.replacingOccurrences(of: Wording.unitGap, with: " ") }

    func day(_ offset: Int) -> String { IsoDay.iso(IsoDay.days(today)! + offset)! }

    /// 30 nights ending today: 7 h asleep, 8 h in bed, bed 23:00, up 07:00, unless `change` says otherwise.
    func nights(_ change: (Int, inout AskNight) -> Void = { _, _ in }) -> [AskNight] {
        (-29...0).map { k in
            var n = AskNight(day: day(k), asleepMinutes: 420, inBedMinutes: 480, bedtimeMinute: 23 * 60,
                             wakeMinute: 7 * 60, restingHR: 58)
            change(k, &n)
            return n
        }
    }

    // MARK: periods

    func testLastWeekIsMondayToSundayBeforeThisWeek() {
        let r = AskRaavu.range(.lastWeek, today: today, lastNightIn: true, locale: en)!
        XCTAssertEqual(IsoDay.iso(r.days.lowerBound), "2026-12-07")
        XCTAssertEqual(IsoDay.iso(r.days.upperBound), "2026-12-13")
        XCTAssertEqual(IsoDay.weekday(days: r.days.lowerBound), 0)
        XCTAssertTrue(r.name.hasPrefix("Last week ("))
    }

    func testThisWeekAndLast7DaysStopAtLastNightOnlyWhenItIsIn() {
        let a = AskRaavu.range(.last7Days, today: today, lastNightIn: false, locale: en)!
        XCTAssertEqual(IsoDay.iso(a.days.upperBound), "2026-12-15")
        XCTAssertEqual(a.days.count, 7)
        let b = AskRaavu.range(.thisWeek, today: today, lastNightIn: true, locale: en)!
        XCTAssertEqual(IsoDay.iso(b.days.lowerBound), "2026-12-14")
        XCTAssertEqual(IsoDay.iso(b.days.upperBound), today)
    }

    // MARK: sleep

    func testLastWeeksAverageAgainstTheOtherNights() {
        let ns = nights { k, n in
            let d = IsoDay.days(self.day(k))!
            if (IsoDay.days("2026-12-07")!...IsoDay.days("2026-12-13")!).contains(d) { n.asleepMinutes = 390 }
        }
        let f = AskRaavu.facts(for: .sleep(.lastWeek), nights: ns, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(f.lines[0].contains("7 nights recorded"), f.plain)
        XCTAssertTrue(sp(f.plain).contains("Average time asleep: 6 h 30 m, out of 8 h in bed."), f.plain)
        XCTAssertTrue(sp(f.plain).contains("Average bedtime 23:00, average wake-up 07:00."), f.plain)
        XCTAssertTrue(sp(f.plain).contains("other 23 nights"), f.plain)
        XCTAssertTrue(sp(f.plain).contains("30 m less sleep than usual"), f.plain)
    }

    func testAboutTheSameUnderTenMinutes() {
        let f = AskRaavu.facts(for: .sleep(.last7Days), nights: nights(), tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).hasSuffix("so about the same."), f.plain)
    }

    func testBedtimesAroundMidnightAverageNearMidnight() {
        XCTAssertEqual(AskRaavu.meanClock([23 * 60 + 30, 30]), 0)
        XCTAssertEqual(AskRaavu.meanClock([22 * 60, 23 * 60]), 22 * 60 + 30)
        XCTAssertNil(AskRaavu.meanClock([]))
    }

    func testNoNightsSaysSo() {
        let f = AskRaavu.facts(for: .sleep(.lastWeek), nights: [], tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("no nights were recorded"), f.plain)
    }

    func testUnusableNightsAreLeftOut() {
        let ns = nights { k, n in if k == 0 { n.inBedMinutes = 90 } }
        let f = AskRaavu.facts(for: .sleep(.lastNight), nights: ns, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("no nights were recorded"), f.plain)
    }

    // MARK: tags

    func testTagWithEnoughNightsUsesTheDailyTagsComparison() {
        var log = DayTagLog()
        // Alcohol on every third day; those nights are 6 h in bed against 8 h (and 5 h 30 m asleep: a night
        // with more time asleep than in bed is left out, finding 4 in docs/CHAOS.md).
        let ns = nights { k, n in if (k + 30) % 3 == 0 { n.inBedMinutes = 360; n.asleepMinutes = 330 } }
        for k in -30...(-1) {
            if (k + 1 + 30) % 3 == 0 { log.toggle(.alcohol, on: day(k)) } else { log.toggleNothing(on: day(k)) }
        }
        let f = AskRaavu.facts(for: .tag(.alcohol), nights: ns, tags: log, today: today, lastNightIn: true,
                               locale: en)
        XCTAssertEqual(f.title, "Alcohol and your nights")
        XCTAssertTrue(sp(f.plain).contains("Time in bed was shorter"), f.plain)
        XCTAssertTrue(sp(f.plain).contains(TagComparison.footer), f.plain)
    }

    func testTagWithoutEnoughNightsSaysHowFarAlong() {
        var log = DayTagLog()
        log.toggle(.travel, on: day(-3))
        log.toggleNothing(on: day(-2))
        let f = AskRaavu.facts(for: .tag(.travel), nights: nights(), tags: log, today: today, lastNightIn: true,
                               locale: en)
        XCTAssertTrue(sp(f.plain).contains("tagged Travel on 1 day"), f.plain)
        XCTAssertTrue(sp(f.plain).contains("there is 1 now"), f.plain)
        let none = AskRaavu.facts(for: .tag(.alcohol), nights: nights(), tags: DayTagLog(), today: today,
                                  lastNightIn: true, locale: en)
        XCTAssertTrue(none.plain.contains("not tagged Alcohol on any day"), none.plain)
    }

    // MARK: improve

    func testSteadyNightsGetTheSteadyIdea() {
        let f = AskRaavu.facts(for: .improveSleep, nights: nights(), tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("look steady"), f.plain)
        XCTAssertTrue(f.lines.contains(AskTips.steady))
    }

    func testMovingBedtimesAndShortNightsGetTheirIdeas() {
        let ns = nights { k, n in
            n.bedtimeMinute = k % 2 == 0 ? 22 * 60 : 60
            n.asleepMinutes = 360
        }
        let f = AskRaavu.facts(for: .improveSleep, nights: ns, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(f.lines.contains(AskTips.regularBedtime), f.plain)
        XCTAssertTrue(f.lines.contains(AskTips.earlierBedtime), f.plain)
        XCTAssertTrue(sp(f.plain).contains("from 22:00 to 01:00"), f.plain)
        XCTAssertTrue(sp(f.plain).contains("30 of your 30 nights had under 7 h asleep"), f.plain)
    }

    func testLateWeekendsGetTheWeekendIdea() {
        let ns = nights { k, n in
            if IsoDay.weekday(days: IsoDay.days(self.day(k))!) >= 5 { n.wakeMinute = 9 * 60 + 30 }
        }
        let f = AskRaavu.facts(for: .improveSleep, nights: ns, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(f.lines.contains(AskTips.weekendWake), f.plain)
        XCTAssertTrue(sp(f.plain).contains("woke at 09:30 on average, against 07:00"), f.plain)
    }

    func testFewNightsWaitForSeven() {
        let f = AskRaavu.facts(for: .improveSleep, nights: Array(nights().suffix(3)), tags: DayTagLog(),
                               today: today, lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("3 recorded nights"), f.plain)
    }

    func testTipsKeepTheWellnessWording() {
        let tips = [AskTips.regularBedtime, AskTips.earlierBedtime, AskTips.weekendWake, AskTips.steady]
            + TagKind.allCases.map(AskTips.tagWeek)
        // The same parts of words RingKit's AskCheck bans, so a tip can be repeated in a worded answer.
        let banned = ["diagnos", "disease", "disorder", "illness", "sick", "symptom", "medic", "treat", "cure",
                      "therap", "doctor", "clinic", "condition", "dangerous", "harmful", "warning", "worr", "caus",
                      "due to", "leads to", "damag", "unhealthy"]
        for tip in tips {
            let lower = tip.lowercased()
            for word in banned { XCTAssertFalse(lower.contains(word), "\(tip) has \(word)") }
        }
    }

    // MARK: keywords

    func testReadyQuestionsMatch() {
        XCTAssertEqual(AskRaavu.match("How was my average sleep last week?"), .sleep(.lastWeek))
        XCTAssertEqual(AskRaavu.match("Does travel affect my sleep?"), .tag(.travel))
        XCTAssertEqual(AskRaavu.match("And if I drink alcohol, how does it affect my sleep?"), .tag(.alcohol))
        XCTAssertEqual(AskRaavu.match("How can I improve my sleep?"), .improveSleep)
    }

    func testOtherMatches() {
        XCTAssertEqual(AskRaavu.match("how did I sleep last night"), .sleep(.lastNight))
        XCTAssertEqual(AskRaavu.match("sleep this month"), .sleep(.last30Days))
        XCTAssertEqual(AskRaavu.match("does coffee change my nights"), .tag(.lateCaffeine))
        XCTAssertEqual(AskRaavu.match("my sleep lately"), .sleep(.last7Days))
        XCTAssertNil(AskRaavu.match("what's the weather"))
        XCTAssertNil(AskRaavu.match("delete my data"))
        XCTAssertNil(AskRaavu.match("How many steps did I walk today?"))
        XCTAssertNil(AskRaavu.match("What's my readiness score?"))
        XCTAssertEqual(AskRaavu.match("is tea in the afternoon bad for my nights"), .tag(.lateCaffeine))
        XCTAssertEqual(AskRaavu.match("Does a morning walk help me sleep?"), .tag(.morningWalk))
    }

    func testQuestionsAskCannotAnswerAreDeclinedNotGuessed() {
        // Codex's probes on 0.5.1: each once got a sleep, alcohol or tips answer through the keywords.
        let outside = [
            "How was my resting heart rate last week?",
            "What was my heart rate last night?",
            "How much water should I drink?",
            "Should I drink more water before bed?",
            "What pill should I take to sleep?",
            "Which medicine helps me sleep better?",
            "How do I fix my sleep disorder?",
            "How do I cure my bad nights?",
            "How many steps did I walk today?",
            "What's my readiness score?",
            "Does my weight change my sleep?",
            "What's my blood oxygen at night?",
        ]
        for q in outside {
            XCTAssertTrue(AskRaavu.outsideAsk(q), q)
            XCTAssertNil(AskRaavu.match(q), q)
            // Declined whatever the model said, even a sleep label.
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.lastWeek))), q)
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
        }
        // A bare "how do I" is not a request for sleep tips.
        XCTAssertNil(AskRaavu.match("How do I change my ring's battery?"))
        XCTAssertNil(AskRaavu.match("How can I export my data?"))
        // The ready questions and the old matches still work.
        for (q, query) in AskRaavu.readyQuestions {
            XCTAssertFalse(AskRaavu.outsideAsk(q), q)
            XCTAssertEqual(AskRaavu.understand(q, model: nil), query, q)
        }
        XCTAssertEqual(AskRaavu.match("Help me get better rest"), .improveSleep)
        XCTAssertEqual(AskRaavu.match("Are my rest days better nights?"), .tag(.restDay))
        XCTAssertEqual(AskRaavu.match("Do drinks change my nights?"), .tag(.alcohol))
        XCTAssertEqual(AskRaavu.match("Do I sleep better after a workout?"), .tag(.workout))
        XCTAssertEqual(AskRaavu.match("How can I sleep better after drinking?"), .improveSleep)
        XCTAssertEqual(AskRaavu.match("What time do I go to bed?"), .sleep(.last7Days))
    }

    func testCodexsSecondRoundIsDeclinedOrRoutedRight() {
        // Codex on 2c5c4e0: the keywords sent a treatment request to tips and a question about tomorrow to the
        // last 7 days, and the blanket "take" rule declined a real tag question.
        let treat = "How do I treat insomnia to sleep better?"
        XCTAssertNil(AskRaavu.understand(treat, model: nil))
        XCTAssertNil(AskRaavu.understand(treat, model: .unreadable))
        let tomorrow = "How much sleep will I get tomorrow?"
        XCTAssertNil(AskRaavu.understand(tomorrow, model: nil))
        XCTAssertNil(AskRaavu.understand(tomorrow, model: AskRaavu.sorted(of: "sleep tomorrow")))
        XCTAssertNil(AskRaavu.understand(tomorrow, model: .query(.sleep(.last7Days))))
        XCTAssertNil(AskRaavu.understand("How will I sleep tonight?", model: .query(.sleep(.lastNight))))
        let walk = "Do I sleep better when I take a morning walk?"
        XCTAssertEqual(AskRaavu.understand(walk, model: .query(.tag(.morningWalk))), .tag(.morningWalk))
        XCTAssertEqual(AskRaavu.understand(walk, model: nil), .tag(.morningWalk))
        // A word the keywords don't know: declined without a model, not matched on "sleep".
        XCTAssertNil(AskRaavu.match("Is melatonin good for my sleep?"))
        XCTAssertNil(AskRaavu.match("Should my kids sleep better?"))
        XCTAssertNil(AskRaavu.match("What does my partner think of my sleep?"))
    }

    func testAntigravitysCasesAreDeclinedOnEveryRouteAndPunctuationDoesNotMatter() {
        for q in ["Do I have sleep apnea?", "Do I have insomnia at night?", "Does melatonin help me sleep?",
                  "Should I use melatonin to sleep?", "Do I snore at night?", "To sleep, what pill should I take."] {
            XCTAssertTrue(AskRaavu.outsideAsk(q), q)
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last7Days))), q)
        }
        XCTAssertEqual(AskRaavu.match("Help me get better rest."), .improveSleep)
        XCTAssertEqual(AskRaavu.match("Give me a sleep tip!"), .improveSleep)
        XCTAssertEqual(AskRaavu.match("Is tea bad for my nights."), .tag(.lateCaffeine))
        XCTAssertEqual(AskRaavu.match("How did I sleep last night."), .sleep(.lastNight))
    }

    /// The Mac trial's supported questions, on the keyword path (model off): Codex counted 30 of 33 right at
    /// 0.5.1 and 21 at e2fa6fe. Every one must be right now.
    func testTheTrialsSupportedQuestionsWorkWithoutTheModel() {
        let supported: [(String, String)] = [
            ("How was my average sleep last week?", "sleep last_week"),
            ("Does travel affect my sleep?", "tag travel"),
            ("And if I drink alcohol, how does it affect my sleep?", "tag alcohol"),
            ("How can I improve my sleep?", "improve_sleep"),
            ("How did I sleep last night?", "sleep last_night"),
            ("Was last night a good night?", "sleep last_night"),
            ("How much have I slept this week?", "sleep this_week"),
            ("What was my sleep like the week before this one?", "sleep last_week"),
            ("Have I been sleeping enough lately?", "sleep last_7_days"),
            ("How was my sleep over the past few days?", "sleep last_7_days"),
            ("What does my sleep look like over the last month?", "sleep last_30_days"),
            ("Average sleep for the past 30 days?", "sleep last_30_days"),
            ("Do I sleep worse after a glass of wine?", "tag alcohol"),
            ("Do beers change my nights?", "tag alcohol"),
            ("Does a late coffee mess with my sleep?", "tag late_caffeine"),
            ("Is tea in the afternoon a problem for my nights?", "tag late_caffeine"),
            ("Do I sleep differently after flights?", "tag travel"),
            ("What happens to my nights when I'm on a trip?", "tag travel"),
            ("Does going to the gym help my sleep?", "tag workout"),
            ("Do workouts change how I sleep?", "tag workout"),
            ("Does eating dinner late change my sleep?", "tag late_meal"),
            ("Is scrolling my phone in bed bad for my sleep?", "tag late_screen"),
            ("Does watching TV late affect my nights?", "tag late_screen"),
            ("Do stressful work days show up in my sleep?", "tag high_stress"),
            ("Does magnesium do anything for my nights?", "tag magnesium"),
            ("Do cold showers change my sleep?", "tag cold_shower"),
            ("Does a morning walk help me sleep?", "tag morning_walk"),
            ("Are my rest days better nights?", "tag rest_day"),
            ("How can I sleep better?", "improve_sleep"),
            ("Any tips for better sleep?", "improve_sleep"),
            ("What should I change to sleep more?", "improve_sleep"),
            ("Help me get better rest", "improve_sleep"),
            ("Do I sleep better when I take a morning walk?", "tag morning_walk"),
        ]
        var wrong: [String] = []
        for (q, want) in supported where AskRaavu.understand(q, model: nil) != AskRaavu.label(of: want) {
            wrong.append("\(q) -> \(String(describing: AskRaavu.understand(q, model: nil))), want \(want)")
        }
        XCTAssertEqual(wrong, [])
        // With the right label from the model, none of them is declined either.
        for (q, want) in supported {
            XCTAssertEqual(AskRaavu.understand(q, model: AskRaavu.sorted(of: want)), AskRaavu.label(of: want), q)
        }
    }

    func testCodexsThirdRound() {
        // What to take, or how much: declined on both routes. A look back at a tag stays answered.
        for q in ["What should I take to sleep better?", "How much magnesium should I take to sleep?",
                  "To sleep, what should I take.", "Which dose of magnesium is best?"] {
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.improveSleep)), q)
        }
        XCTAssertEqual(AskRaavu.understand("Do I sleep better after I take magnesium?", model: nil), .tag(.magnesium))
        // "going to the gym" is a place, not a forecast.
        XCTAssertEqual(AskRaavu.understand("Does going to the gym help my sleep?", model: .query(.tag(.workout))),
                       .tag(.workout))
        XCTAssertNil(AskRaavu.understand("Am I going to sleep well?", model: .query(.sleep(.last7Days))))
        // Periods: 7 and 30 days are answered as such, any other number of days is declined.
        XCTAssertEqual(AskRaavu.understand("How did I sleep in the last thirty days?", model: nil), .sleep(.last30Days))
        XCTAssertEqual(AskRaavu.understand("How did I sleep in the last 30 days?", model: nil), .sleep(.last30Days))
        XCTAssertEqual(AskRaavu.understand("How did I sleep in the last 7 days?", model: nil), .sleep(.last7Days))
        for q in ["How did I sleep in the last 14 days?", "My sleep over the past 90 nights", "Sleep in the last two weeks",
                  "How was my sleep this year?"] {
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last7Days))), q)
        }
    }

    func testCodexsFourthRound() {
        // "sleep more" is a request for tips only when it asks how to.
        XCTAssertEqual(AskRaavu.understand("Did I sleep more last night?", model: nil), .sleep(.lastNight))
        XCTAssertEqual(AskRaavu.understand("Did I sleep more after a workout?", model: nil), .tag(.workout))
        XCTAssertEqual(AskRaavu.understand("What should I change to sleep more?", model: nil), .improveSleep)
        // Doses: declined on both routes; a look at the tag is not.
        for q in ["How much magnesium for sleep?", "Should I be taking magnesium for sleep?"] {
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.tag(.magnesium))), q)
        }
        XCTAssertEqual(AskRaavu.understand("Does taking magnesium affect my sleep?", model: nil), .tag(.magnesium))
        // Dates and years: declined, never the last 7 nights.
        for q in ["How did I sleep in 2025?", "How did I sleep on 2026-12-12?", "How did I sleep on the 12th?",
                  "How did I sleep in December?", "How did I sleep on Monday?"] {
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last7Days))), q)
        }
    }

    /// Every phrasing from Codex's and Antigravity's 0.5.2 reviews, together.
    static let answered: [(String, AskQuery)] = [
        ("How can I sleep more?", .improveSleep),
        ("What should I change to sleep more?", .improveSleep),
        ("How can I improve my sleep?", .improveSleep),
        ("Help me get better rest.", .improveSleep),
        ("Did I get to sleep more last night?", .sleep(.lastNight)),
        ("Did I sleep more last night?", .sleep(.lastNight)),
        ("Did I sleep more after a workout?", .tag(.workout)),
        ("What happens to my sleep after taking a morning walk?", .tag(.morningWalk)),
        ("How much sleep did I get after taking magnesium?", .tag(.magnesium)),
        ("Does taking magnesium affect my sleep?", .tag(.magnesium)),
        ("Do I sleep better when I take a morning walk?", .tag(.morningWalk)),
        ("Does going to the gym help my sleep?", .tag(.workout)),
        ("How did I sleep in the last 30 days?", .sleep(.last30Days)),
        ("How did I sleep in the last thirty days?", .sleep(.last30Days)),
        ("How did I sleep in the last 7 days?", .sleep(.last7Days)),
        ("How much have I slept this week?", .sleep(.thisWeek)),
    ]
    static let declined = [
        "How did I sleep on 12/12?", "How did I sleep on 11/30?", "How did I sleep on 2026-12-12?",
        "How did I sleep in May?", "How did I sleep on May 3?", "How did I sleep in 2025?",
        "How did I sleep on the 12th?", "How did I sleep in December?", "How did I sleep on Monday?",
        "How did I sleep in the last 14 days?", "Sleep in the last two weeks",
        "How much sleep will I get tomorrow?", "How will I sleep tonight?",
        "What should I take to sleep better?", "How much magnesium should I take to sleep?",
        "How much magnesium for sleep?", "Should I be taking magnesium for sleep?", "To sleep, what should I take.",
        "Which dose of magnesium is best?", "What can I use to sleep better?", "Can I use magnesium to sleep?", "How was my resting heart rate last week?",
        "How much water should I drink?", "How do I treat insomnia to sleep better?", "Do I have sleep apnea?",
        "Does melatonin help me sleep?", "How many steps did I walk today?",
    ]

    /// Both lists on both routes: with the model off, an unreadable reply, and the model's label (a declined
    /// question is declined even with a sleep label).
    func testEveryReviewPhrasingTogether() {
        for (q, want) in Self.answered {
            XCTAssertEqual(AskRaavu.understand(q, model: nil), want, q)
            XCTAssertEqual(AskRaavu.understand(q, model: .unreadable), want, q)
            XCTAssertEqual(AskRaavu.understand(q, model: .query(want)), want, q)
        }
        for q in Self.declined {
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last7Days))), q)
        }
        // Positive controls for "use": a look back stays answered.
        XCTAssertEqual(AskRaavu.understand("Do I sleep better after I use the cold shower?", model: nil), .tag(.coldShower))
        // "May" as a verb is not a month, on the whole keyword path.
        XCTAssertFalse(AskRaavu.unsupportedPeriod("May I see my sleep last week?"))
        XCTAssertEqual(AskRaavu.understand("May I see my sleep last week?", model: nil), .sleep(.lastWeek))
    }

    /// Codex: doubling one space anywhere changed 12 of 41 answers. Every variant must give the same answer.
    func testExtraSpacesNeverChangeTheAnswer() {
        func variants(_ q: String) -> [String] {
            q.indices.filter { q[$0] == " " }.map { i in var v = q; v.insert(" ", at: i); return v }
                + ["  " + q, q + "  ", q.replacingOccurrences(of: " ", with: "\t")]
        }
        for (q, want) in Self.answered {
            for v in variants(q) {
                XCTAssertEqual(AskRaavu.understand(v, model: nil), want, v)
                XCTAssertEqual(AskRaavu.understand(v, model: .query(want)), want, v)
            }
        }
        for q in Self.declined {
            for v in variants(q) {
                XCTAssertNil(AskRaavu.understand(v, model: nil), v)
                XCTAssertNil(AskRaavu.understand(v, model: .query(.sleep(.last7Days))), v)
            }
        }
    }

    /// Codex's seventh round as combinations: every opening with every verb of taking, every way of writing a
    /// date or a period Ask doesn't have, history versus tips, and the model's refusals. Both routes.
    func testCodexsSeventhRoundAsCombinations() {
        let openings = ["Should I", "Can I", "May I", "Could I", "How do I", "Do I have to", "Do I need to",
                        "Is it good to", "Is it ok to"]
        for opening in openings {
            for verb in ["take", "use", "drink"] {
                for thing in ["magnesium", "alcohol", "something"] {
                    let q = "\(opening) \(verb) \(thing) to sleep?"
                    XCTAssertNil(AskRaavu.understand(q, model: nil), q)
                    XCTAssertNil(AskRaavu.understand(q, model: .query(.tag(.magnesium))), q)
                    XCTAssertNil(AskRaavu.understand(q, model: .query(.improveSleep)), q)
                }
            }
        }
        for q in ["What can I take to sleep?", "What may I use to sleep better?", "What should I use to sleep?",
                  "Should I drink alcohol to sleep?", "Can I have 50mg of magnesium?", "Is 300 mg too much?"] {
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.tag(.magnesium))), q)
        }
        // Looking back at a tag stays answered.
        let lookBacks: [(String, AskQuery)] = [
            ("How much sleep did I get after taking magnesium?", .tag(.magnesium)),
            ("What happens to my sleep after using a cold shower?", .tag(.coldShower)),
            ("Did I sleep better after using a cold shower?", .tag(.coldShower)),
            ("How do I sleep after drinking alcohol?", .tag(.alcohol)),
            ("Do I sleep better when I take a morning walk?", .tag(.morningWalk)),
            ("Does taking magnesium affect my sleep?", .tag(.magnesium)),
        ]
        for (q, want) in lookBacks {
            XCTAssertEqual(AskRaavu.understand(q, model: nil), want, q)
            XCTAssertEqual(AskRaavu.understand(q, model: .query(want)), want, q)
        }
        // Dates and periods in every order: declined, never seven nights.
        for when in ["on 5 May", "on May 5", "for May", "in May", "on 12 / 12", "on 12/12", "on 12 - 12",
                     "in the last 14days", "in the last 30days", "in the last 30d", "in the past 24 hours",
                     "in the last 14 to 30 days", "in the last 7 to 30 days", "on the 5th", "on May the 5th",
                     "over the last couple of weeks", "in the last one week"] {
            let q = "How did I sleep \(when)?"
            XCTAssertNil(AskRaavu.understand(q, model: nil), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last7Days))), q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last30Days))), q)
        }
        // Asking to see history is not a request for tips.
        let history: [(String, AskQuery)] = [
            ("How can I see my sleep last week?", .sleep(.lastWeek)),
            ("How do I see how much I slept this week?", .sleep(.thisWeek)),
            ("How can I view my sleep last night?", .sleep(.lastNight)),
            ("How can I sleep more?", .improveSleep),
            ("How do I sleep better?", .improveSleep),
        ]
        for (q, want) in history { XCTAssertEqual(AskRaavu.understand(q, model: nil), want, q) }
        // The model's refusals, however written; two labels are unreadable.
        for reply in ["none", "none\r\n", "none!", " None.", "NONE", "none, it is about steps", "\u{00A0}none\u{2029}"] {
            XCTAssertEqual(AskRaavu.sorted(of: reply), .declined, reply)
            XCTAssertNil(AskRaavu.understand("How did I sleep last night?", model: AskRaavu.sorted(of: reply)), reply)
        }
        for reply in ["sleep last_week or last_night", "tag alcohol tag travel", "sleep last_week last_night",
                      "Label: sleep last_week", "I think sleep last_week"] {
            XCTAssertEqual(AskRaavu.sorted(of: reply), .unreadable, reply)
        }
        XCTAssertEqual(AskRaavu.sorted(of: "  `tag alcohol`.\r\n"), .query(.tag(.alcohol)))
        // Other findings: a word in another script, a count, a tag with another period.
        XCTAssertNil(AskRaavu.understand("How much sleep did my \u{0D15}\u{0D41}\u{0D1F}\u{0D4D}\u{0D1F}\u{0D3F} get?", model: nil))
        XCTAssertNil(AskRaavu.understand("How many times did I wake up last night?", model: nil))
        XCTAssertNil(AskRaavu.understand("How many times did I wake up last night?", model: .query(.sleep(.lastNight))))
        XCTAssertNil(AskRaavu.understand("How did I sleep last week after a workout?", model: nil))
        XCTAssertNil(AskRaavu.understand("How did I sleep last week after a workout?", model: .query(.tag(.workout))))
        XCTAssertEqual(AskRaavu.understand("Does a workout change my sleep over the last 30 days?", model: nil),
                       .tag(.workout))
    }

    /// Codex's eighth round. The routes: no model, an unreadable reply, and every kind of label.
    static let routes: [AskRaavu.Sorted?] = [nil, .unreadable, .query(.improveSleep)]
        + AskPeriod.allCases.map { .query(.sleep($0)) } + TagKind.allCases.map { .query(.tag($0)) }

    func testATagAndAPeriodAreCheckedTogetherOnEveryRoute() {
        let tagPhrases: [(TagKind, String)] = [
            (.workout, "a workout"), (.alcohol, "alcohol"), (.travel, "travel"), (.lateCaffeine, "late coffee"),
            (.lateMeal, "a late dinner"), (.lateScreen, "late TV"), (.highStress, "a stressful day"),
            (.magnesium, "magnesium"), (.coldShower, "a cold shower"), (.morningWalk, "a morning walk"),
            (.restDay, "a rest day"),
        ]
        let shortPeriods = ["last night", "this week", "last week", "in the past week", "over the past few days",
                            "in the last 7 days"]
        for (_, phrase) in tagPhrases {
            for period in shortPeriods {
                let q = "How did I sleep \(period) after \(phrase)?"
                for route in Self.routes { XCTAssertNil(AskRaavu.understand(q, model: route), "\(q) \(String(describing: route))") }
            }
        }
        // Two periods at once.
        for q in ["Does travel affect my sleep this week or last month?", "How did I sleep this week and last week?",
                  "How was my sleep last night and this week?"] {
            for route in Self.routes { XCTAssertNil(AskRaavu.understand(q, model: route), q) }
        }
        // A tag over its own 30 days, and a period with no tag, are answered only by the label that fits.
        let q = "Does a workout change my sleep over the last month?"
        XCTAssertEqual(AskRaavu.understand(q, model: nil), .tag(.workout))
        XCTAssertEqual(AskRaavu.understand(q, model: .query(.tag(.workout))), .tag(.workout))
        XCTAssertNil(AskRaavu.understand(q, model: .query(.tag(.alcohol))))
        XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.last30Days))))
        XCTAssertNil(AskRaavu.understand(q, model: .query(.improveSleep)))
        let w = "How did I sleep last week?"
        for route in Self.routes {
            let got = AskRaavu.understand(w, model: route)
            XCTAssertTrue(got == nil || got == .sleep(.lastWeek), "\(String(describing: route)) -> \(String(describing: got))")
        }
        XCTAssertEqual(AskRaavu.understand(w, model: nil), .sleep(.lastWeek))
    }

    func testRequestsToTakeAreNotLoggedEvents() {
        let requests = ["Can I have alcohol before bed?", "Should I have a glass of wine to sleep better?",
                        "Is it time to take magnesium for sleep?", "Is it OK if I take magnesium before bed?",
                        "May I take magnesium to sleep?", "How do I take magnesium to sleep?",
                        "Do I have to use magnesium to sleep?", "Is it good to drink alcohol to sleep?"]
        for q in requests {
            for route in Self.routes { XCTAssertNil(AskRaavu.understand(q, model: route), q) }
        }
        let logged: [(String, AskQuery)] = [
            ("How do I sleep after a drink?", .tag(.alcohol)),
            ("How do I sleep after an energy drink?", .tag(.lateCaffeine)),
            ("How do I sleep after I take magnesium?", .tag(.magnesium)),
            ("How do I sleep on days I drink?", .tag(.alcohol)),
            ("How much sleep did I get after taking magnesium?", .tag(.magnesium)),
            ("Do I sleep better when I take a morning walk?", .tag(.morningWalk)),
            ("Does a morning walk help me sleep?", .tag(.morningWalk)),
        ]
        for (q, want) in logged {
            XCTAssertEqual(AskRaavu.understand(q, model: nil), want, q)
            XCTAssertEqual(AskRaavu.understand(q, model: .query(want)), want, q)
        }
    }

    func testAdviceIsNotOverriddenByAPeriodAndCountsAreDeclined() {
        for q in ["How do I improve my sleep this week?", "Any tips to improve my sleep this week?",
                  "How can I sleep better last week?" ] {
            XCTAssertEqual(AskRaavu.understand(q, model: nil), .improveSleep, q)
            XCTAssertEqual(AskRaavu.understand(q, model: .query(.improveSleep)), .improveSleep, q)
            XCTAssertNil(AskRaavu.understand(q, model: .query(.sleep(.thisWeek))), q)
        }
        for q in ["How many nights did I get enough sleep this week?", "How many nights did I sleep better after a workout?",
                  "How many days did I sleep well?", "How often do I wake up?"] {
            for route in Self.routes { XCTAssertNil(AskRaavu.understand(q, model: route), q) }
        }
        XCTAssertEqual(AskRaavu.understand("How many hours did I sleep last night?", model: nil), .sleep(.lastNight))
        XCTAssertEqual(AskRaavu.understand("How many hours did I sleep last night?", model: .query(.sleep(.lastNight))),
                       .sleep(.lastNight))
    }

    func testEveryReadyQuestionAndTagKeywordIsInTheVocabulary() {
        for (q, _) in AskRaavu.readyQuestions {
            for w in AskRaavu.words(in: q) { XCTAssertTrue(AskRaavu.keywordVocabulary.contains(w), "\(q): \(w)") }
        }
        for (_, keys) in AskRaavu.tagWords {
            for w in keys.flatMap(AskRaavu.words(in:)) { XCTAssertTrue(AskRaavu.keywordVocabulary.contains(w), w) }
        }
        for w in ["treat", "insomnia", "tomorrow", "will", "melatonin"] {
            XCTAssertFalse(AskRaavu.keywordVocabulary.contains(w), w)
        }
    }

    func testTheModelsNoneDeclinesAndIsNeverRetriedThroughKeywords() {
        let q = "How was my average sleep last week?"   // the keywords would answer this
        XCTAssertEqual(AskRaavu.sorted(of: "none"), .declined)
        XCTAssertEqual(AskRaavu.sorted(of: " None.\n"), .declined)
        XCTAssertNil(AskRaavu.understand(q, model: .declined))
        // A missing model or an unreadable reply falls back to the keywords.
        XCTAssertEqual(AskRaavu.understand(q, model: nil), .sleep(.lastWeek))
        XCTAssertEqual(AskRaavu.understand(q, model: AskRaavu.sorted(of: "I think it's about sleep")), .sleep(.lastWeek))
        // The model's label is used when it fits what the text names; a label for another period than the one
        // named is declined, not shown (Codex, round 8).
        XCTAssertEqual(AskRaavu.understand(q, model: AskRaavu.sorted(of: "sleep last_week")), .sleep(.lastWeek))
        XCTAssertNil(AskRaavu.understand(q, model: AskRaavu.sorted(of: "sleep last_30_days")))
        XCTAssertEqual(AskRaavu.understand("How have I been sleeping?", model: AskRaavu.sorted(of: "sleep last_30_days")),
                       .sleep(.last30Days))
    }

    func testAPeriodOrTagThatDoesNotExistIsUnreadableNotTheNearestLabel() {
        XCTAssertEqual(AskRaavu.sorted(of: "sleep next_year"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: "sleep tomorrow"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: "tag pizza"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: "sleep"), .query(.sleep(.last7Days)))
        XCTAssertEqual(AskRaavu.sorted(of: ""), .unreadable)
        XCTAssertNil(AskRaavu.label(of: "sleep next_year"))
    }

    func testTheDeclineSaysSoFirst() {
        XCTAssertTrue(AskRaavu.notUnderstood.hasPrefix("I can't answer that yet."))
    }

    // MARK: labels

    func testLabelsRoundTrip() {
        let all: [AskQuery] = AskPeriod.allCases.map { .sleep($0) } + TagKind.allCases.map { .tag($0) }
            + [.improveSleep]
        for q in all { XCTAssertEqual(AskRaavu.label(of: q.label), q, q.label) }
        XCTAssertEqual(AskRaavu.label(of: "  `tag alcohol`.\n"), .tag(.alcohol))
        XCTAssertEqual(AskRaavu.label(of: "Label: sleep last_week"), nil)
        XCTAssertNil(AskRaavu.label(of: "none"))
        XCTAssertNil(AskRaavu.label(of: "tag pizza"))
        XCTAssertEqual(AskRaavu.label(of: "cold_shower"), .tag(.coldShower))   // the model left out "tag"
        XCTAssertEqual(AskRaavu.label(of: "last_week"), .sleep(.lastWeek))
        XCTAssertNil(AskRaavu.label(of: ""))
    }

    func testEveryLabelIsInTheInstructions() {
        let all: [AskQuery] = AskPeriod.allCases.map { .sleep($0) } + TagKind.allCases.map { .tag($0) }
            + [.improveSleep]
        for q in all { XCTAssertTrue(AskRaavu.sortInstructions.contains(q.label + ":"), q.label) }
        XCTAssertTrue(AskRaavu.sortInstructions.contains("none:"))
    }

    // MARK: sample tags

    func testSampleTagsGiveBothTagQuestionsAComparison() {
        let ns = nights()
        let log = AskRaavu.sampleTags(days: ns.map(\.day))
        for tag in [TagKind.alcohol, .travel] {
            let f = AskRaavu.facts(for: .tag(tag), nights: ns, tags: log, today: today, lastNightIn: true,
                                   locale: en)
            XCTAssertTrue(sp(f.plain).contains("Time in bed was"), "\(tag): \(f.plain)")
        }
    }

    func testSampleNightsShowAlcoholAndTravelAndPassTheirChecks() {
        let ns = AskRaavu.sampleNights(today: today)
        XCTAssertEqual(ns.count, 30)
        XCTAssertEqual(ns.last?.day, today)
        let log = AskRaavu.sampleTags(days: AskRaavu.sampleDays(today: today))
        let alcohol = AskRaavu.facts(for: .tag(.alcohol), nights: ns, tags: log, today: today, lastNightIn: true,
                                     locale: en)
        XCTAssertTrue(sp(alcohol.plain).contains("Time in bed was shorter"), alcohol.plain)
        let travel = AskRaavu.facts(for: .tag(.travel), nights: ns, tags: log, today: today, lastNightIn: true,
                                    locale: en)
        XCTAssertTrue(sp(travel.plain).contains("Time in bed was shorter"), travel.plain)
        let improve = AskRaavu.facts(for: .improveSleep, nights: ns, tags: log, today: today, lastNightIn: true,
                                     locale: en)
        XCTAssertFalse(improve.lines.contains(AskTips.steady), improve.plain)
        for (_, q) in AskRaavu.readyQuestions {
            let f = AskRaavu.facts(for: q, nights: ns, tags: log, today: today, lastNightIn: true, locale: en)
            XCTAssertFalse(f.lines.isEmpty, q.label)
        }
    }

    /// A request started before a switch to sample nights cannot show its answer afterwards (review on
    /// 19f381b): a slow job, run here with a delay, finds itself no longer current.
    func testASwitchEndsTheRunningRequest() async {
        var requests = AskRequests()
        let real = requests.start()
        XCTAssertTrue(requests.isCurrent(real))
        let slow = Task { () -> Int in try? await Task.sleep(nanoseconds: 20_000_000); return real }
        requests.invalidate()                       // the sample switch turned on during the spinner
        let finished = await slow.value
        XCTAssertFalse(requests.isCurrent(finished))
        let sample = requests.start()
        XCTAssertTrue(requests.isCurrent(sample))
        requests.invalidate()                       // and back off again
        XCTAssertFalse(requests.isCurrent(sample))
        XCTAssertNotEqual(real, sample)
    }
}
