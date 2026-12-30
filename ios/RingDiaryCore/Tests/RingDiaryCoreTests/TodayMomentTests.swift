import XCTest
@testable import RingDiaryCore

final class TodayMomentTests: XCTestCase {
    private func at(_ h: Int, _ m: Int = 0, wake: Int = 6 * 60 + 30, need: Int? = 8 * 60) -> TodayMoment.Moment? {
        TodayMoment.moment(minuteOfDay: h * 60 + m, wakeMinute: wake, needMinutes: need)
    }

    func testTheFourMomentsThroughOneDay() {
        // Wake-up 06:30, an 8 h need: bed at 22:30, night from 23:00.
        XCTAssertEqual(at(0, 0), .night)
        XCTAssertEqual(at(4, 59), .night)
        XCTAssertEqual(at(5, 0), .morning)
        XCTAssertEqual(at(6, 30), .morning)
        XCTAssertEqual(at(10, 59), .morning)
        XCTAssertEqual(at(11, 0), .day)
        XCTAssertEqual(at(11, 15), .day)
        XCTAssertEqual(TodayMoment.dayMinute, 11 * 60)
        XCTAssertEqual(at(17, 59), .day)
        XCTAssertEqual(at(18, 0), .evening)
        XCTAssertEqual(at(22, 59), .evening)
        XCTAssertEqual(at(23, 0), .night)
        XCTAssertEqual(at(23, 59), .night)
    }

    func testEveryMinuteOfTheDayHasAMomentForEveryWakeUpChoiceAndNeed() {
        for wake in AutoSyncPolicy.wakeChoices {
            for need in [nil, 420, 480, 540] {
                var seen = Set<TodayMoment.Moment>()
                for minute in 0..<1440 {
                    let m = TodayMoment.moment(minuteOfDay: minute, wakeMinute: wake, needMinutes: need)
                    XCTAssertNotNil(m)
                    seen.insert(m!)
                    // Morning from 05:00 to 11:00 whatever the wake-up time, and never at another hour.
                    XCTAssertEqual(m == .morning, (5 * 60..<11 * 60).contains(minute), "\(wake) \(minute)")
                    XCTAssertEqual(m == .day, (TodayMoment.dayMinute..<TodayMoment.eveningMinute).contains(minute))
                    if (4 * 60..<5 * 60).contains(minute) { XCTAssertEqual(m, .night, "\(wake) \(minute)") }
                }
                XCTAssertEqual(seen, Set(TodayMoment.Moment.allCases), "wake \(wake) need \(String(describing: need))")
            }
        }
    }

    func testALateBedtimeKeepsTheEveningPastMidnight() {
        // Wake-up 10:00 and a 9 h need: bed at 01:00, so 01:29 is still evening.
        XCTAssertEqual(at(1, 29, wake: 600, need: 540), .evening)
        XCTAssertEqual(at(1, 30, wake: 600, need: 540), .night)
        XCTAssertEqual(at(4, 59, wake: 600, need: 540), .night)
        XCTAssertEqual(at(5, 0, wake: 600, need: 540), .morning)
    }

    /// The owner: "Morning can be any time after five am when the app is opened". The page said "Good night" until the wake-up
    /// time in Settings, 07:30 unless changed. No wake-up time is earlier than 05:00, so nobody's morning starts later than it did.
    func testMorningStartsAtFiveBeforeAnyWakeUpTime() {
        XCTAssertEqual(TodayMoment.morningMinute, 5 * 60)
        XCTAssertEqual(AutoSyncPolicy.wakeChoices.min(), TodayMoment.morningMinute)
        XCTAssertEqual(TodayMoment.title(at(5, 10, wake: AutoSyncPolicy.defaultWakeMinute)), "Good morning")
    }

    /// The iPhone app left on Today in the evening and opened again on a new day: the day list still calls yesterday today, and
    /// its scores must not stand under "Good morning" (Codex's review of PR 286). Before 05:00 the evening before goes on.
    func testYesterdaysPageIsOverOnceTheMorningStarts() {
        for minute in 0..<1440 {
            XCTAssertEqual(TodayMoment.isOver(today: "2026-11-16", clockDay: "2026-11-17", minuteOfDay: minute),
                           minute >= 5 * 60, "\(minute)")
            XCTAssertFalse(TodayMoment.isOver(today: "2026-11-16", clockDay: "2026-11-16", minuteOfDay: minute))
        }
        // No minute with "Good morning" on it can show the page of the day before.
        for wake in AutoSyncPolicy.wakeChoices {
            for minute in 0..<1440 where at(0, minute, wake: wake) == .morning {
                XCTAssertTrue(TodayMoment.isOver(today: "2026-11-16", clockDay: "2026-11-17", minuteOfDay: minute))
            }
        }
        // After a flight west the clock is back on the day before.
        XCTAssertTrue(TodayMoment.isOver(today: "2026-11-17", clockDay: "2026-11-16", minuteOfDay: 20 * 60))
    }

    /// The iPhone app's first open of the morning on that page asks the ring for last night, also before the wake-up time. Once a
    /// morning: after one from 04:00 on that reached the ring, the next opens before the wake-up time don't (`SmartWakeSync`).
    func testTheFirstOpenAtFiveAsksForLastNight() throws {
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        func time(_ text: String) throws -> Date { try XCTUnwrap(WallClock.date(text, timeZone: chicago.timeZone)) }
        let evening = try time("2026-11-19T21:51"), five = try time("2026-11-20T05:00")
        let log = PhoneSyncLog(lastGoodSync: evening, lastFullSync: try time("2026-11-19T10:10"), lastAttempt: evening,
                               stepsReadAt: evening)
        for wake in AutoSyncPolicy.wakeChoices {
            let policy = AutoSyncPolicy.forWake(wake, calendar: chicago)
            XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: log, now: five, night: .missing), .sync, "\(wake)")
            XCTAssertTrue(policy.scope(log, now: five) == .full || SmartWakeSync.shouldReadNight(
                policy: policy, log: log, now: five, night: .missing, userActive: true), "\(wake)")
        }
    }

    func testAnEarlyBedtimeNeverCutsIntoTheDay() {
        // Wake-up 05:00 with a 9 h need: bed at 20:00, night from 20:30; the day still ends at 18:00.
        XCTAssertEqual(at(17, 59, wake: 300, need: 540), .day)
        XCTAssertEqual(at(20, 29, wake: 300, need: 540), .evening)
        XCTAssertEqual(at(20, 30, wake: 300, need: 540), .night)
    }

    func testUnknownNeedUsesEightHours() {
        XCTAssertEqual(TodayMoment.bedtimeMinute(wakeMinute: 390, needMinutes: nil), 22 * 60 + 30)
        XCTAssertEqual(TodayMoment.bedtimeMinute(wakeMinute: 390, needMinutes: 0), 22 * 60 + 30)
        XCTAssertEqual(TodayMoment.bedtimeMinute(wakeMinute: 390, needMinutes: 450), 23 * 60)
    }

    func testAPastDayOrTheSwitchKeepsTheFixedOrder() {
        XCTAssertNil(TodayMoment.moment(minuteOfDay: nil, wakeMinute: 390, needMinutes: 480))
        XCTAssertNil(TodayMoment.moment(minuteOfDay: 14 * 60, wakeMinute: 390, needMinutes: 480, sameOrderAllDay: true))
        XCTAssertEqual(TodayMoment.order(nil), TodayMoment.fixedOrder)
        XCTAssertFalse(TodayMoment.heroFolds(nil))
        XCTAssertFalse(TodayMoment.nightOpens(nil))
    }

    func testNoCardIsRemovedInAnyMoment() {
        let fixed = Set(TodayMoment.fixedOrder)
        for moment in TodayMoment.Moment.allCases {
            let order = TodayMoment.order(moment)
            XCTAssertEqual(order.count, Set(order).count, "a card twice in \(moment)")
            XCTAssertTrue(fixed.isSubset(of: Set(order)), "\(moment) drops \(fixed.subtracting(order))")
        }
        // The folding cards are the same set as CardFolding's.
        let folding = Set(CardFolding.cards.map(\.key))
        XCTAssertTrue(folding.isSubset(of: Set(TodayMoment.fixedOrder.map(\.rawValue))))
    }

    func testWhatComesFirst() {
        XCTAssertEqual(TodayMoment.order(.morning).prefix(6), [.hero, .checkin, .nudges, .drift, .experiments, .night])
        XCTAssertEqual(TodayMoment.order(.day).first, .stepsNow)
        // An early-warning card stays right under the moment's own first card.
        XCTAssertEqual(TodayMoment.order(.day).prefix(3), [.stepsNow, .drift, .hero])
        XCTAssertEqual(TodayMoment.order(.evening).prefix(6), [.yourDay, .drift, .lightsOut, .experiments, .tags, .battery])
        // The line that opens Experiments and habits is above every folding card, all day.
        let folding = Set(CardFolding.cards.map(\.key))
        for order in [TodayMoment.fixedOrder] + TodayMoment.Moment.allCases.map({ TodayMoment.order($0) }) {
            XCTAssertEqual(order.first { $0 == .experiments || folding.contains($0.rawValue) }, .experiments)
        }
        XCTAssertEqual(TodayMoment.order(.night), TodayMoment.order(.evening))
        XCTAssertTrue(TodayMoment.nightOpens(.morning))
        XCTAssertFalse(TodayMoment.heroFolds(.morning))
        XCTAssertTrue(TodayMoment.heroFolds(.day) && TodayMoment.heroFolds(.evening))
    }

    func testWording() {
        XCTAssertEqual(TodayMoment.morningLine(readiness: 84, sleep: 91), "Readiness 84 · Sleep 91")
        XCTAssertEqual(TodayMoment.morningLine(readiness: nil, sleep: 91), "Sleep 91")
        XCTAssertNil(TodayMoment.morningLine(readiness: nil, sleep: nil))
        XCTAssertEqual(TodayMoment.paceLine(usualByNow: 4_600, throughHour: 13), "Usually 4,600 by 14:00")
        XCTAssertNil(TodayMoment.paceLine(usualByNow: 0, throughHour: 6))
        XCTAssertEqual(TodayMoment.trackLine(projected: 9_100), "At your usual pace, about 9,100 by tonight.")
        XCTAssertEqual(TodayMoment.bedWindow(bedMinute: 23 * 60, wakeMinute: 390), "23:00 – 06:30")
        XCTAssertEqual(TodayMoment.wakeLine(wakeMinute: 390), "06:30")
        XCTAssertEqual(TodayMoment.minutesUntil(390, from: 23 * 60 + 40), 410)
        XCTAssertEqual(TodayMoment.readLine(readMinute: 14 * 60 + 5, now: 14 * 60 + 10), "Steps read at 14:05")
        XCTAssertEqual(TodayMoment.readLine(readMinute: 7 * 60 + 42, now: 14 * 60 + 10),
                       "Steps read at 07:42 · pull down to update")
        XCTAssertEqual([nil, 0, 1, 2].map(TodayMoment.hoursLabel),
                       ["hours with movement", "hours with movement", "hour with movement", "hours with movement"])
        // Calm words only: nothing ahead, behind, on track, a deadline or a live recording.
        for text in [TodayMoment.paceLine(usualByNow: 100, throughHour: 9) ?? "", TodayMoment.trackLine(projected: 100),
                     TodayMoment.nightLine, TodayMoment.noStepsYet, TodayMoment.bedWindow(bedMinute: 0, wakeMinute: 1)] {
            for word in ["ahead", "behind", "on track", "Lights out", "recording", "must", "should"] {
                XCTAssertFalse(text.lowercased().contains(word.lowercased()), "\(text) has \(word)")
            }
        }
    }

    func testBatteryLine() {
        XCTAssertEqual(TodayMoment.batteryLine(percent: 58, hoursLeft: 30, minutesSinceReading: 20, minutesToWake: 410),
                       "58% · enough through morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 8, hoursLeft: 5, minutesSinceReading: 0, minutesToWake: 410), "8%")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 62, hoursLeft: nil, minutesSinceReading: 0, minutesToWake: 410), "62%")
        XCTAssertNil(TodayMoment.batteryLine(percent: nil, hoursLeft: 30, minutesSinceReading: 0, minutesToWake: 410))
    }

    /// Codex's case on PR 162: 22% at 10:00 with 11 hours left runs out at 21:00. At 22:00, with a 06:30
    /// wake-up (510 minutes away), the old estimate must not promise the morning.
    func testAnOldBatteryEstimateNeverPromisesTheMorning() {
        XCTAssertEqual(TodayMoment.batteryLine(percent: 22, hoursLeft: 11, minutesSinceReading: 12 * 60,
                                               minutesToWake: 510), "22%")
        // The same estimate, fresh, is still short of the morning; a long one, 12 hours old, still covers it.
        XCTAssertEqual(TodayMoment.batteryLine(percent: 22, hoursLeft: 11, minutesSinceReading: 0, minutesToWake: 510)
                       , "22% · enough through morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 30, minutesSinceReading: 12 * 60,
                                               minutesToWake: 510), "60% · enough through morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 20, minutesSinceReading: 12 * 60,
                                               minutesToWake: 510), "60%")
        // The reading's age unknown, or a reading later than "now": the level alone.
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 30, minutesSinceReading: nil, minutesToWake: 60), "60%")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 30, minutesSinceReading: -5, minutesToWake: 60), "60%")
    }

    func testStepsNeverReadAreADashNotAZero() {
        XCTAssertEqual(TodayMoment.stepsValue(steps: nil, read: false), "–")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 0, read: false), "–")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 4_200, read: false), "–")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 0, read: true), "0")       // a measured zero stays
        XCTAssertEqual(TodayMoment.stepsValue(steps: nil, read: true), "0")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 10_390, read: true), "10,390")
    }

    /// The sample afternoon: lunch walk at 12:00, usual busy hour at 17:00, read through 13:59.
    private func sampleRibbon() -> TodayMoment.Ribbon {
        var today = Array(repeating: 0, count: 24)
        for (h, v) in [6: 80, 7: 420, 8: 610, 9: 380, 10: 450, 11: 700, 12: 1_400, 13: 1_032] { today[h] = v }
        var usual = Array(repeating: 0, count: 24)
        for (h, v) in [6: 150, 7: 500, 8: 600, 9: 450, 10: 500, 11: 650, 12: 900, 13: 800, 14: 600, 15: 700,
                       16: 800, 17: 1_100, 18: 900, 19: 700, 20: 500, 21: 300, 22: 150] { usual[h] = v }
        today[15] = 9_999   // after the last hour read: never drawn
        return TodayMoment.ribbon(todayHourly: today, usualHourly: usual, throughHour: 13)!
    }

    func testRibbonKeepsTodayToTheHoursReadAndTheUsualAllDay() {
        let r = sampleRibbon()
        XCTAssertEqual(r.today.count, 14)
        XCTAssertEqual(r.today.reduce(0, +), 5_072)
        XCTAssertEqual(r.usual.count, 24)
        XCTAssertEqual(r.todayPeak, 12)
        XCTAssertEqual(r.usualPeakAhead, 17)
        XCTAssertEqual(r.scale, 1_400)
        XCTAssertEqual(TodayMoment.ribbonPeakLabel(r), "1,400 at 12:00")
        XCTAssertEqual(TodayMoment.ribbonAheadLabel(r), "Usually busiest at 17:00")
        XCTAssertNil(TodayMoment.ribbon(todayHourly: Array(repeating: 0, count: 23), usualHourly: r.usual, throughHour: 13))
        XCTAssertNil(TodayMoment.ribbon(todayHourly: Array(repeating: 0, count: 24), usualHourly: r.usual, throughHour: 5))
    }

    func testRibbonLabelsOnlyWhenTheyHaveSomethingToSay() {
        // Today's biggest hour is labelled only when it beat the usual for that hour; a quiet day gets no label.
        var quiet = Array(repeating: 0, count: 24)
        quiet[9] = 200
        let usual = Array(repeating: 0, count: 6) + Array(repeating: 500, count: 18)
        let r = TodayMoment.ribbon(todayHourly: quiet, usualHourly: usual, throughHour: 13)!
        XCTAssertNil(r.todayPeak)
        XCTAssertNil(TodayMoment.ribbonPeakLabel(r))
        // An empty day: no peak, and no "0 at 06:00".
        let empty = TodayMoment.ribbon(todayHourly: Array(repeating: 0, count: 24), usualHourly: usual, throughHour: 13)!
        XCTAssertNil(empty.todayPeak)
        // Ties go to the earlier hour: a flat usual day's busiest hour is 06:00, already past, so no label.
        XCTAssertNil(r.usualPeakAhead)
        var bump = usual
        bump[15] = 900
        XCTAssertEqual(TodayMoment.ribbon(todayHourly: quiet, usualHourly: bump, throughHour: 13)!.usualPeakAhead, 15)
        // The usual's busiest hour is labelled only while it is still to come.
        let late = TodayMoment.ribbon(todayHourly: quiet, usualHourly: bump, throughHour: 21)!
        XCTAssertNil(late.usualPeakAhead)
        XCTAssertNil(TodayMoment.ribbonAheadLabel(late))
    }

    func testRibbonNeverCallsAnHourBusiestWhenAnotherWasBigger() {
        // Codex's review: the usual peaks at 08:00 (already past), so 17:00 is not "usually busiest".
        var usual = Array(repeating: 0, count: 24)
        usual[8] = 2_100
        usual[17] = 450
        var today = Array(repeating: 0, count: 24)
        today[10] = 310
        let r = TodayMoment.ribbon(todayHourly: today, usualHourly: usual, throughHour: 13)!
        XCTAssertNil(r.usualPeakAhead)
        XCTAssertNil(TodayMoment.ribbonAheadLabel(r))
        XCTAssertEqual(r.todayPeak, 10)
        XCTAssertEqual(TodayMoment.ribbonSummary(r),
                       "310 steps by 14:00. Busiest hour today 10:00 to 11:00, 310 steps.")
        // Today's busiest hour was 05:00, before the ribbon starts: 10:00 is not called busiest.
        today[5] = 1_600
        let early = TodayMoment.ribbon(todayHourly: today, usualHourly: usual, throughHour: 13)!
        XCTAssertNil(early.todayPeak)
        XCTAssertNil(TodayMoment.ribbonPeakLabel(early))
        XCTAssertEqual(TodayMoment.ribbonSummary(early), "1,910 steps by 14:00.")
    }

    func testRibbonPointsRunFromSixToNow() {
        let r = sampleRibbon()
        let mine = TodayMoment.ribbonPoints(r.today, throughHour: r.throughHour)
        XCTAssertEqual(mine.first?.x, 6)
        XCTAssertEqual(mine.first?.steps, 80)
        XCTAssertEqual(mine[1].x, 6.5)
        XCTAssertEqual(mine.last?.x, 14)          // "now" is the end of the last hour read
        XCTAssertEqual(mine.last?.steps, 1_032)
        XCTAssertEqual(mine.count, 10)
        let usual = TodayMoment.ribbonPoints(r.usual, throughHour: TodayMoment.ribbonHours.upperBound)
        XCTAssertEqual(usual.last?.x, 22)
        XCTAssertEqual(usual.count, 18)
        XCTAssertTrue(TodayMoment.ribbonPoints([1, 2, 3], throughHour: 2).isEmpty)
    }

    func testRibbonSummaryForVoiceOver() {
        XCTAssertEqual(TodayMoment.ribbonSummary(sampleRibbon()),
                       "5,072 steps by 14:00. Busiest hour today 12:00 to 13:00, 1,400 steps, more than your usual 900. "
                       + "You usually move most from 17:00 to 18:00.")
        let usual = Array(repeating: 0, count: 6) + Array(repeating: 500, count: 18)
        var quiet = Array(repeating: 0, count: 24)
        quiet[9] = 200
        XCTAssertEqual(TodayMoment.ribbonSummary(TodayMoment.ribbon(todayHourly: quiet, usualHourly: usual, throughHour: 21)!),
                       "200 steps by 22:00.")
    }

    func testTitlesAndSymbols() {
        XCTAssertEqual(TodayMoment.title(.morning), "Good morning")
        XCTAssertEqual(TodayMoment.title(.day), "This afternoon")
        XCTAssertEqual(TodayMoment.title(.evening), "This evening")
        XCTAssertNil(TodayMoment.title(.night))
        XCTAssertNil(TodayMoment.title(nil))
        XCTAssertEqual([.morning, .day, .evening].map(TodayMoment.symbol), ["sunrise", "sun.max", "sunset"])
        XCTAssertNil(TodayMoment.symbol(.night))
    }

    func testUsualDayHourByHour() {
        // 2026-12-15 is a Tuesday. Three weekdays with 100, 200 and 300 steps an hour from 08:00, one weekend
        // day with far more.
        func day(_ iso: String, _ v: Int) -> HourlyStepDay {
            HourlyStepDay(iso: iso, hourly: (0..<24).map { (8..<20).contains($0) ? v : 0 })
        }
        let days = [day("2026-12-14", 100), day("2026-12-11", 200), day("2026-12-10", 300)]
            + [HourlyStepDay(iso: "2026-12-13", hourly: Array(repeating: 1000, count: 24))]
        let usual = TodayMoment.usualHourly(todayISO: "2026-12-15", history: days)!
        XCTAssertEqual(usual.count, 24)
        XCTAssertEqual(usual[7], 0)
        XCTAssertEqual(usual[8], 200)      // the mean of the three weekdays; the weekend day is left out
        XCTAssertEqual(usual[19], 200)
        XCTAssertEqual(usual[20], 0)
        XCTAssertNil(TodayMoment.usualHourly(todayISO: "2026-12-15", history: Array(days.prefix(2))))
        // Today's own row is never part of its usual.
        XCTAssertNil(TodayMoment.usualHourly(todayISO: "2026-12-14", history: Array(days.prefix(3))))
    }
}
