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

    /// Codex: the dates are the same before and after the morning sync (every period but last week ends with last
    /// night); before it, the answer says last night isn't counted yet.
    func testPeriodsHaveTheSameDatesBeforeAndAfterTheSync() {
        for period in AskPeriod.allCases {
            let before = AskRaavu.range(period, today: today, lastNightIn: false, locale: en)!
            let after = AskRaavu.range(period, today: today, lastNightIn: true, locale: en)!
            XCTAssertEqual(before.days, after.days, "\(period)")
            XCTAssertEqual(before.name, after.name, "\(period)")
        }
        let seven = AskRaavu.range(.last7Days, today: today, lastNightIn: false, locale: en)!
        XCTAssertEqual(IsoDay.iso(seven.days.lowerBound), "2026-12-10")
        XCTAssertEqual(IsoDay.iso(seven.days.upperBound), today)
        XCTAssertEqual(seven.days.count, 7)
        let month = AskRaavu.range(.last30Days, today: today, lastNightIn: false, locale: en)!
        XCTAssertEqual(month.days.count, 30)
        XCTAssertEqual(IsoDay.iso(month.days.upperBound), today)
        let b = AskRaavu.range(.thisWeek, today: today, lastNightIn: true, locale: en)!
        XCTAssertEqual(IsoDay.iso(b.days.lowerBound), "2026-12-14")
        XCTAssertEqual(IsoDay.iso(b.days.upperBound), today)
        // The counts: 30 nights in, 29 of them before the sync, with the pending sentence.
        let pre = AskRaavu.facts(for: .sleep(.last30Days), nights: nights(), tags: DayTagLog(), today: today,
                                 lastNightIn: false, locale: en)
        XCTAssertTrue(pre.lines[0].contains("29 nights counted") && pre.plain.contains(AskRaavu.pendingLine), pre.plain)
        let post = AskRaavu.facts(for: .sleep(.last30Days), nights: nights(), tags: DayTagLog(), today: today,
                                  lastNightIn: true, locale: en)
        XCTAssertTrue(post.lines[0].contains("30 nights counted") && !post.plain.contains(AskRaavu.pendingLine),
                      post.plain)
    }

    // MARK: sleep

    func testLastWeeksAverageAgainstTheOtherNights() {
        let ns = nights { k, n in
            let d = IsoDay.days(self.day(k))!
            if (IsoDay.days("2026-12-07")!...IsoDay.days("2026-12-13")!).contains(d) { n.asleepMinutes = 390 }
        }
        let f = AskRaavu.facts(for: .sleep(.lastWeek), nights: ns, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(f.lines[0].contains("7 nights counted"), f.plain)
        XCTAssertTrue(sp(f.plain).contains("Average time asleep: 6 h 30 m, out of 8 h in bed."), f.plain)
        XCTAssertTrue(sp(f.plain).contains("Average bedtime 23:00. Average wake-up 07:00."), f.plain)
        XCTAssertTrue(sp(f.plain).contains("other 23 nights"), f.plain)
        XCTAssertTrue(sp(f.plain).contains("30 m less sleep than usual"), f.plain)
    }

    func testAboutTheSameUnderTenMinutes() {
        let f = AskRaavu.facts(for: .sleep(.last7Days), nights: nights(), tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).hasSuffix("so about the same."), f.plain)
    }

    func testRewordingAnOpenAnswerUsesTheNewClock() {
        let previous = ClockText.style
        defer { ClockText.style = previous }
        let input = nights()
        func answer() -> String {
            AskRaavu.facts(for: .sleep(.thisWeek), nights: input, tags: DayTagLog(), today: today,
                           lastNightIn: true, locale: en).plain.replacingOccurrences(of: "\u{00a0}", with: " ")
        }
        ClockText.style = .hours24
        let original = answer()
        XCTAssertTrue(original.contains("Average bedtime 23:00. Average wake-up 07:00."))
        ClockText.style = .hours12
        XCTAssertTrue(answer().contains("Average bedtime 11:00 PM. Average wake-up 7:00 AM."))
        ClockText.style = .hours24
        XCTAssertEqual(answer(), original)
    }

    func testBedtimesAroundMidnightAverageNearMidnight() {
        XCTAssertEqual(AskRaavu.meanClock([23 * 60 + 30, 30]), 0)
        XCTAssertEqual(AskRaavu.meanClock([22 * 60, 23 * 60]), 22 * 60 + 30)
        XCTAssertNil(AskRaavu.meanClock([]))
        // Codex: wake-ups around noon average to noon, not midnight; times spread round the clock have no mean.
        XCTAssertEqual(AskRaavu.meanClock([11 * 60 + 50, 12 * 60 + 10]), 12 * 60)
        XCTAssertEqual(AskRaavu.meanClock([23 * 60 + 50, 10]), 0)
        XCTAssertEqual(AskRaavu.meanClock([6 * 60 + 30, 7 * 60 + 30]), 7 * 60)
        XCTAssertNil(AskRaavu.meanClock([0, 720]))
    }

    /// Codex: a bedtime that averages is shown even when the wake-ups don't, and the other way round.
    func testBedtimeAndWakeUpStandOnTheirOwn() {
        let week = [AskNight(day: day(-1), asleepMinutes: 300, inBedMinutes: 360, bedtimeMinute: 22 * 60,
                             wakeMinute: 2 * 60, restingHR: nil),
                    AskNight(day: day(0), asleepMinutes: 300, inBedMinutes: 360, bedtimeMinute: 22 * 60,
                             wakeMinute: 14 * 60, restingHR: nil)]
        let f = AskRaavu.facts(for: .sleep(.thisWeek), nights: week, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(f.plain.contains("Average bedtime 22:00."), f.plain)
        XCTAssertTrue(f.plain.contains("Wake-ups were spread too widely"), f.plain)
        let other = week.map { n -> AskNight in
            var m = n; m.bedtimeMinute = n.day == day(0) ? 3 * 60 : 15 * 60; m.wakeMinute = 7 * 60; return m
        }
        let g = AskRaavu.facts(for: .sleep(.thisWeek), nights: other, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(g.plain.contains("Average wake-up 07:00."), g.plain)
        XCTAssertTrue(g.plain.contains("Bedtimes were spread too widely"), g.plain)
    }

    func testNoNightsSaysSo() {
        let f = AskRaavu.facts(for: .sleep(.lastWeek), nights: [], tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("there are no nights to count"), f.plain)
    }

    /// Codex: before the morning sync, last night is pending, not missing.
    func testLastNightNotSyncedYetIsSaidSo() {
        for period in [AskPeriod.lastNight, .thisWeek, .last7Days, .last30Days] {
            let empty = AskRaavu.facts(for: .sleep(period), nights: [], tags: DayTagLog(), today: today,
                                       lastNightIn: false, locale: en)
            XCTAssertTrue(empty.plain.contains(AskRaavu.pendingLine), "\(period) \(empty.plain)")
            XCTAssertFalse(empty.plain.contains("there are no nights to count"), "\(period)")
            // #183: a period with earlier nights says it has none of them too. Last night alone has none.
            XCTAssertEqual(empty.plain.contains("there are no earlier nights to count"), period != .lastNight, empty.plain)
        }
        // On a Monday, this week is last night only.
        let monday = AskRaavu.facts(for: .sleep(.thisWeek), nights: [], tags: DayTagLog(), today: "2026-12-14",
                                    lastNightIn: false, locale: en)
        XCTAssertFalse(monday.plain.contains("earlier nights"), monday.plain)
        XCTAssertTrue(monday.plain.contains(AskRaavu.pendingLine), monday.plain)
        let week = AskRaavu.facts(for: .sleep(.lastWeek), nights: [], tags: DayTagLog(), today: today,
                                  lastNightIn: false, locale: en)
        XCTAssertFalse(week.plain.contains(AskRaavu.pendingLine))
        let month = AskRaavu.facts(for: .sleep(.last30Days), nights: nights(), tags: DayTagLog(), today: today,
                                   lastNightIn: false, locale: en)
        XCTAssertTrue(month.plain.contains(AskRaavu.pendingLine), month.plain)
    }

    /// Codex: a night can be recorded and still be left out (a nap, here 2 h 40 min in bed), so an answer without
    /// a usable night must not say that nothing was recorded.
    func testARecordedNightThatIsLeftOutIsNotCalledUnrecorded() {
        let short = AskNight(day: "2026-12-14", asleepMinutes: 140, inBedMinutes: 160, bedtimeMinute: 23 * 60,
                             wakeMinute: 100, restingHR: 58)
        for nights in [[short], []] {
            for lastNightIn in [false, true] {
                let f = AskRaavu.facts(for: .sleep(.thisWeek), nights: nights, tags: DayTagLog(), today: "2026-12-15",
                                       lastNightIn: lastNightIn, locale: en)
                XCTAssertFalse(f.plain.contains("recorded"), f.plain)
                XCTAssertTrue(f.plain.contains(lastNightIn ? "there are no nights to count"
                                                           : "there are no earlier nights to count"), f.plain)
            }
        }
    }

    func testUnusableNightsAreLeftOut() {
        let ns = nights { k, n in if k == 0 { n.inBedMinutes = 90 } }
        let f = AskRaavu.facts(for: .sleep(.lastNight), nights: ns, tags: DayTagLog(), today: today,
                               lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("there are no nights to count"), f.plain)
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

    /// Codex: bedtimes either side of noon (11:50, 12:10) average to 12:00 and sit 10 minutes either side of
    /// it, in the sleep answer and the ideas alike: no "moves around" idea for them.
    func testTheSpreadUsesTheSameClockAverage() {
        let ns = nights { k, n in n.bedtimeMinute = k % 2 == 0 ? 11 * 60 + 50 : 12 * 60 + 10; n.wakeMinute = 20 * 60 }
        XCTAssertEqual(AskRaavu.clockSpread(ns.compactMap(\.bedtimeMinute)), 10)
        let tips = AskRaavu.facts(for: .improveSleep, nights: ns, tags: DayTagLog(), today: today, lastNightIn: true,
                                  locale: en)
        XCTAssertFalse(tips.lines.contains(AskTips.regularBedtime), tips.plain)
        let sleep = AskRaavu.facts(for: .sleep(.last30Days), nights: ns, tags: DayTagLog(), today: today,
                                   lastNightIn: true, locale: en)
        XCTAssertTrue(sleep.plain.contains("Average bedtime 12:00."), sleep.plain)
        XCTAssertEqual(AskRaavu.clockSpread([23 * 60 + 50, 10, 23 * 60 + 50, 10]), 12)
        XCTAssertNil(AskRaavu.clockSpread([0, 720]))
    }

    /// Codex: bedtimes alternating 22:00 and 10:00 have no clock average; neither answer may call them regular.
    func testBedtimesRoundTheClockAreNeverCalledRegular() {
        let ns = (-13...0).map { k in
            AskNight(day: day(k), asleepMinutes: 450, inBedMinutes: 480,
                     bedtimeMinute: k % 2 == 0 ? 22 * 60 : 10 * 60, wakeMinute: k % 2 == 0 ? 6 * 60 : 18 * 60,
                     restingHR: nil)
        }
        let tips = AskRaavu.facts(for: .improveSleep, nights: ns, tags: DayTagLog(), today: today, lastNightIn: true,
                                  locale: en)
        XCTAssertFalse(tips.plain.contains("regular bedtimes"), tips.plain)
        XCTAssertTrue(tips.plain.contains("too widely around the clock to say how regular"), tips.plain)
        let sleep = AskRaavu.facts(for: .sleep(.last30Days), nights: ns, tags: DayTagLog(), today: today,
                                   lastNightIn: true, locale: en)
        XCTAssertTrue(sleep.plain.contains("Bedtimes were spread too widely"), sleep.plain)
        // Close pairs either side of midnight are regular and say so.
        let close = nights { k, n in n.bedtimeMinute = k % 2 == 0 ? 23 * 60 + 50 : 10 }
        let steady = AskRaavu.facts(for: .improveSleep, nights: close, tags: DayTagLog(), today: today,
                                    lastNightIn: true, locale: en)
        XCTAssertTrue(steady.plain.contains("with regular bedtimes"), steady.plain)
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

    /// All four findings at once: bedtimes as `bedtime` says, short nights, Late meal before every second
    /// night with less time in bed (on weekdays and weekends alike), and late weekend wake-ups.
    func allFour(bedtime: @escaping (Int) -> Int) -> AskFacts {
        func isWeekend(_ k: Int) -> Bool { IsoDay.weekday(days: IsoDay.days(day(k))!) >= 5 }
        let ns = nights { k, n in
            n.bedtimeMinute = bedtime(k)
            n.asleepMinutes = 330
            if isWeekend(k) { n.wakeMinute = 10 * 60 }
            if k % 2 == 0 { n.inBedMinutes = 360 }
        }
        var log = DayTagLog()
        for k in -30...(-1) {
            if (k + 1) % 2 == 0 { log.toggle(.lateMeal, on: day(k)) } else { log.toggleNothing(on: day(k)) }
        }
        return AskRaavu.facts(for: .improveSleep, nights: ns, tags: log, today: today, lastNightIn: true, locale: en)
    }

    /// #183: six lines at most, and a finding never without its tip.
    func testAFindingIsNeverShownWithoutItsTip() {
        let tips = [("Your bedtime moves around", AskTips.regularBedtime), ("nights had under", AskTips.earlierBedtime),
                    ("After days you tagged", AskTips.tagWeek(.lateMeal)), ("On weekends", AskTips.weekendWake)]
        // Bedtimes right round the clock (a finding of one line, with no tip), and bedtimes that move around.
        let spread = allFour { (($0 + 30) % 4) * 360 }
        let moving = allFour { $0 % 2 == 0 ? 22 * 60 : 60 }
        XCTAssertTrue(spread.plain.contains("too widely around the clock"), spread.plain)
        XCTAssertEqual(spread.lines.count, 5, spread.plain)
        XCTAssertEqual(moving.lines.count, 6, moving.plain)
        for f in [spread, moving] {
            XCTAssertTrue(f.lines.contains(AskTips.tagWeek(.lateMeal)), f.plain)
            for (finding, tip) in tips {
                let at = f.lines.firstIndex { sp($0).contains(finding) }
                XCTAssertEqual(at.map { $0 + 1 }, f.lines.firstIndex(of: tip), "\(finding): \(f.plain)")
            }
        }
    }

    func testFewNightsWaitForSeven() {
        let f = AskRaavu.facts(for: .improveSleep, nights: Array(nights().suffix(3)), tags: DayTagLog(),
                               today: today, lastNightIn: true, locale: en)
        XCTAssertTrue(sp(f.plain).contains("3 nights in the last 30 days count for this."), f.plain)
    }

    func testTipsKeepTheWellnessWording() {
        let tips = [AskTips.regularBedtime, AskTips.earlierBedtime, AskTips.weekendWake, AskTips.steady]
            + TagKind.allCases.map(AskTips.tagWeek)
        // Parts of words about health, causes or danger.
        let banned = ["diagnos", "disease", "disorder", "illness", "sick", "symptom", "medic", "treat", "cure",
                      "therap", "doctor", "clinic", "condition", "dangerous", "harmful", "warning", "worr", "caus",
                      "due to", "leads to", "damag", "unhealthy"]
        for tip in tips {
            let lower = tip.lowercased()
            for word in banned { XCTAssertFalse(lower.contains(word), "\(tip) has \(word)") }
        }
    }

    // MARK: the model's reply

    func testAPeriodOrTagThatDoesNotExistIsUnreadableNotTheNearestLabel() {
        XCTAssertEqual(AskRaavu.sorted(of: "sleep next_year"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: "sleep tomorrow"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: "tag pizza"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: "sleep"), .unreadable)
        XCTAssertEqual(AskRaavu.sorted(of: ""), .unreadable)
        XCTAssertNil(AskRaavu.label(of: "sleep next_year"))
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
        // The tags of 0.7.1 are only on the list of fixed questions: the instructions were tried on a Mac as they are.
        let new = ["tag morning_sunlight", "tag evening_walk", "tag reading_before_bed", "tag evening_meditation"]
        XCTAssertEqual(all.map(\.label).filter { !AskRaavu.sortInstructions.contains(" = " + $0 + "\n") }, new)
        XCTAssertTrue(AskRaavu.sortInstructions.contains(" = none\n"))
    }

    // MARK: which nights Ask answers from

    func testWithoutSamplesAskUsesExactlyThePhonesNightsEvenWhenSparse() {
        // Two distinctive nights and one tag: nothing like the sample data.
        let own = [AskNight(day: "2026-12-10", asleepMinutes: 123, inBedMinutes: 130, bedtimeMinute: 1, wakeMinute: 131,
                            restingHR: 77),
                   AskNight(day: "2026-12-15", asleepMinutes: 321, inBedMinutes: 330, bedtimeMinute: 2, wakeMinute: 332,
                            restingHR: 78)]
        var tags = DayTagLog()
        tags.toggle(.workout, on: "2026-12-09")
        for lastNightIn in [false, true] {
            let input = AskRaavu.inputs(sample: false, today: today, nights: own, tags: tags, lastNightIn: lastNightIn)
            XCTAssertEqual(input.nights, own)
            XCTAssertEqual(input.tags, tags)
            XCTAssertEqual(input.lastNightIn, lastNightIn)
        }
        let none = AskRaavu.inputs(sample: false, today: today, nights: [], tags: DayTagLog(), lastNightIn: false)
        XCTAssertEqual(none.nights, [])
        XCTAssertEqual(none.tags, DayTagLog())
    }

    func testSamplesReplaceEverythingAndSwitchingBackGivesThePhonesOwnAgain() {
        let own = [AskNight(day: "2026-12-15", asleepMinutes: 321, inBedMinutes: 330, bedtimeMinute: 2, wakeMinute: 332,
                            restingHR: 78)]
        var tags = DayTagLog()
        tags.toggle(.workout, on: "2026-12-14")
        let sample = AskRaavu.inputs(sample: true, today: today, nights: own, tags: tags, lastNightIn: false)
        XCTAssertEqual(sample.nights, AskRaavu.sampleNights(today: today))
        XCTAssertEqual(sample.tags, AskRaavu.sampleTags(days: AskRaavu.sampleDays(today: today)))
        XCTAssertTrue(sample.lastNightIn)
        XCTAssertFalse(sample.nights.contains(own[0]))
        let back = AskRaavu.inputs(sample: false, today: today, nights: own, tags: tags, lastNightIn: false)
        XCTAssertEqual(back.nights, own)
        XCTAssertEqual(back.tags, tags)
        XCTAssertFalse(back.lastNightIn)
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
