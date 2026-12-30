// SleepBalance: sleep debt and regularity over 7 nights (docs/SCORES.md "Sleep debt and regularity").
// Expected values worked out by hand and with Python's statistics.pstdev. Synthetic data only.
import RingTime
import XCTest
@testable import RingScores

final class SleepBalanceTests: XCTestCase {
    private let day = RingDay(iso: "2026-11-17")!

    /// A night that ended on `back` days before `day`, going to bed at hour:minute (on the evening before,
    /// or on that day itself when the hour is before noon) and lasting `minutes`.
    private func night(_ back: Int, bed hour: Int, _ minute: Int, minutes: Int) -> (RingDay, SleepRecord) {
        let end = day.adding(days: -back)!
        let bedDay = hour < 12 ? end : end.adding(days: -1)!
        let start = WallMinute(day: bedDay, hour: hour, minute: minute)!
        return (end, SleepRecord(start: start, end: start.adding(minutes: minutes)!, stages: []))
    }

    private func balance(_ nights: [(RingDay, SleepRecord)]) -> SleepBalance {
        let byDay = Dictionary(nights, uniquingKeysWith: { a, _ in a })
        return SleepBalance.compute(day: day) { byDay[$0] }
    }

    func testSevenShortSteadyNightsWithTheDefaultNeed() {
        let b = balance((0..<7).map { night($0, bed: 23, 0, minutes: 420) })
        XCTAssertEqual(b.nights, 7)
        XCTAssertEqual(b.needMinutes, 480)
        XCTAssertFalse(b.needIsPersonal)
        XCTAssertEqual(b.debtMinutes, 420)          // 7 nights x 1 h short of 8 h
        XCTAssertEqual(b.regularity, 100)
        XCTAssertEqual(b.spreadMinutes, 0)
    }

    func testTooFewNightsGivesNoNumbers() {
        let b = balance((0..<3).map { night($0, bed: 23, 0, minutes: 420) })
        XCTAssertEqual(b.nights, 3)
        XCTAssertNil(b.debtMinutes)
        XCTAssertNil(b.regularity)
        XCTAssertNil(b.spreadMinutes)
    }

    func testPersonalNeedAndMidnightBedtimes() {
        var nights = (7..<17).map { night($0, bed: 23, 0, minutes: 450) }   // 10 earlier nights of 7h 30m
        nights += [night(0, bed: 23, 0, minutes: 450), night(1, bed: 23, 30, minutes: 400),
                   night(2, bed: 0, 30, minutes: 500), night(3, bed: 22, 30, minutes: 390),
                   night(4, bed: 23, 0, minutes: 450)]
        let b = balance(nights)
        XCTAssertEqual(b.nights, 5)
        XCTAssertTrue(b.needIsPersonal)
        XCTAssertEqual(b.needMinutes, 450)
        XCTAssertEqual(b.debtMinutes, 110)          // 50 + 60; the long night does not pay it back
        // Bedtimes from noon 660, 690, 750, 630, 660 (sd 40.69); wakes from 18:00 750, 730, 890, 660, 750
        // (sd 74.73); spread 57.71; regularity (90 - 57.71) / 75 * 100 = 43.05.
        XCTAssertEqual(b.spreadMinutes, 58)
        XCTAssertEqual(b.regularity, 43)
    }

    func testNeedIsKeptBetweenSevenAndNineHours() {
        var short = (7..<15).map { night($0, bed: 1, 0, minutes: 360) }
        short += (0..<4).map { night($0, bed: 23, 0, minutes: 480) }
        XCTAssertEqual(balance(short).needMinutes, 420)
        XCTAssertEqual(balance(short).debtMinutes, 0)

        var long = (7..<15).map { night($0, bed: 21, 0, minutes: 600) }
        long += (0..<4).map { night($0, bed: 23, 0, minutes: 480) }
        XCTAssertEqual(balance(long).needMinutes, 540)
        XCTAssertEqual(balance(long).debtMinutes, 240)
    }

    /// The need comes from the nights in the 4 weeks before the last 7 days (7 to 34 days back), as the line
    /// under Sleep debt says: older nights, however many, do not count.
    func testTheNeedComesFromTheFourWeeksBeforeTheLastSevenDays() {
        let recent = (0..<7).map { night($0, bed: 23, 0, minutes: 480) }
        // Back after a break: 40 nights from 40 to 79 days back, none since until this week. The default need.
        let old = balance(recent + (40..<80).map { night($0, bed: 23, 0, minutes: 450) })
        XCTAssertFalse(old.needIsPersonal)
        XCTAssertEqual(old.needMinutes, 480)
        // 7 nights from 28 to 34 days back are enough; 6 of them and one 35 days back are not.
        let edge = balance(recent + (28..<35).map { night($0, bed: 23, 0, minutes: 450) })
        XCTAssertTrue(edge.needIsPersonal)
        XCTAssertEqual(edge.needMinutes, 450)
        XCTAssertFalse(balance(recent + (29..<36).map { night($0, bed: 23, 0, minutes: 450) }).needIsPersonal)
        // 7 nights from 7 to 13 days back are enough too (the last 7 days' own nights never count: see
        // testSevenShortSteadyNightsWithTheDefaultNeed).
        XCTAssertTrue(balance(recent + (7..<14).map { night($0, bed: 23, 0, minutes: 450) }).needIsPersonal)
    }

    func testShortRecordsAreLeftOut() {
        var nights = (0..<4).map { night($0, bed: 23, 0, minutes: 480) }
        nights.append(night(4, bed: 14, 0, minutes: 90))    // a 1h 30m record does not count as a night
        XCTAssertEqual(balance(nights).nights, 4)
    }

    func testHighDebtAndLooseTimes() {
        let nights = [night(0, bed: 21, 0, minutes: 300), night(1, bed: 2, 0, minutes: 300),
                      night(2, bed: 21, 0, minutes: 300), night(3, bed: 2, 0, minutes: 300)]
        let b = balance(nights)
        XCTAssertEqual(b.debtMinutes, 720)
        XCTAssertEqual(b.spreadMinutes, 150)        // bedtimes and wakes 5 h apart: sd 150 each
        XCTAssertEqual(b.regularity, 0)
    }

    func testClockMinutesWrapAtTheAnchor() {
        XCTAssertEqual(ClockMinutes.since(720, 720), 0)
        XCTAssertEqual(ClockMinutes.since(720, 23 * 60 + 30), 690)
        XCTAssertEqual(ClockMinutes.since(720, 30), 750)
        XCTAssertEqual(ClockMinutes.since(720, 719), 1439)
        XCTAssertEqual(ClockMinutes.since(1080, 7 * 60), 780)
    }

    // MARK: own sleep need, the usual night and the 14-night picture

    private func balance(_ nights: [(RingDay, SleepRecord)], ownNeed: Int?) -> SleepBalance {
        let byDay = Dictionary(nights, uniquingKeysWith: { a, _ in a })
        return SleepBalance.compute(day: day, ownNeed: ownNeed) { byDay[$0] }
    }

    func testOwnNeedReplacesTheAutomaticNeedAndTheDebtFollowsIt() {
        var nights = (7..<17).map { night($0, bed: 23, 0, minutes: 450) }   // usual 7 h 30 m
        nights += (0..<7).map { night($0, bed: 23, 0, minutes: 450) }
        let auto = balance(nights, ownNeed: nil)
        XCTAssertEqual(auto.needMinutes, 450)
        XCTAssertFalse(auto.needIsOwn)
        XCTAssertEqual(auto.debtMinutes, 0)
        let own = balance(nights, ownNeed: 510)                              // 8 h 30 m
        XCTAssertEqual(own.needMinutes, 510)
        XCTAssertTrue(own.needIsOwn)
        XCTAssertEqual(own.debtMinutes, 7 * 60)                              // 7 nights x 1 h short
        XCTAssertEqual(own.usualMinutes, 450)
        XCTAssertEqual(own.regularity, auto.regularity)                      // regularity does not use the need
    }

    func testOwnNeedOffTheListIsAutomatic() {
        XCTAssertNil(SleepBalance.ownNeed(nil))
        XCTAssertNil(SleepBalance.ownNeed(0))
        XCTAssertNil(SleepBalance.ownNeed(400))      // under 7 h
        XCTAssertNil(SleepBalance.ownNeed(600))      // over 9 h 30 m
        XCTAssertNil(SleepBalance.ownNeed(487))      // not a 15-minute step
        XCTAssertEqual(SleepBalance.ownNeed(420), 420)
        XCTAssertEqual(SleepBalance.ownNeed(570), 570)
        XCTAssertEqual(SleepBalance.ownNeedChoices.first, 420)
        XCTAssertEqual(SleepBalance.ownNeedChoices.last, 570)
        XCTAssertEqual(SleepBalance.ownNeedChoices.count, 11)
        let b = balance((0..<7).map { night($0, bed: 23, 0, minutes: 420) }, ownNeed: 999)
        XCTAssertFalse(b.needIsOwn)
        XCTAssertEqual(b.needMinutes, SleepBalance.defaultNeed)
    }

    func testShortUsualHintOnlyWhileAutomaticAndUnderSevenHours() {
        var nights = (7..<17).map { night($0, bed: 23, 30, minutes: 390) }   // usual 6 h 30 m
        nights += (0..<7).map { night($0, bed: 23, 30, minutes: 390) }
        let auto = balance(nights, ownNeed: nil)
        XCTAssertEqual(auto.usualMinutes, 390)
        XCTAssertEqual(auto.needMinutes, 420)                                // kept at the 7 h floor
        XCTAssertTrue(auto.showsShortUsualHint)
        XCTAssertFalse(balance(nights, ownNeed: 480).showsShortUsualHint)    // set by the person: no hint
        let steady = (7..<17).map { night($0, bed: 23, 0, minutes: 420) }    // usual exactly 7 h
        XCTAssertFalse(balance(steady, ownNeed: nil).showsShortUsualHint)
        let fewEarlier = (0..<7).map { night($0, bed: 23, 0, minutes: 300) } // no usual yet
        XCTAssertNil(balance(fewEarlier, ownNeed: nil).usualMinutes)
        XCTAssertFalse(balance(fewEarlier, ownNeed: nil).showsShortUsualHint)
    }

    func testPictureHasFourteenNightsOldestFirstWithGapsAsNil() {
        var nights: [(RingDay, SleepRecord)] = []
        for back in 0..<14 where back != 3 && back != 10 {
            nights.append(night(back, bed: 23, 0, minutes: 400 + back))
        }
        nights.append(night(20, bed: 23, 0, minutes: 480))                   // outside the picture
        let b = balance(nights, ownNeed: nil)
        XCTAssertEqual(b.pictureNights.count, 14)
        XCTAssertEqual(b.pictureNights.first ?? nil, 413)                    // 13 nights back, oldest first
        XCTAssertEqual(b.pictureNights.last ?? nil, 400)                     // the day's own night last
        XCTAssertNil(b.pictureNights[13 - 3] as Int?)
        XCTAssertNil(b.pictureNights[13 - 10] as Int?)
    }

    func testPictureLeavesOutNightsTooShortOrTooLong() {
        let nights = [night(0, bed: 23, 0, minutes: 170), night(1, bed: 20, 0, minutes: 17 * 60),
                      night(2, bed: 23, 0, minutes: 450)]
        let b = balance(nights, ownNeed: nil)
        XCTAssertNil(b.pictureNights[13] as Int?)
        XCTAssertNil(b.pictureNights[12] as Int?)
        XCTAssertEqual(b.pictureNights[11], 450)
        XCTAssertEqual(b.pictureNights.compactMap { $0 }, [450])
        XCTAssertNil(b.debtMinutes)                                          // too few nights still gives no debt
    }

    /// Codex review of PR 174: 4 nights out of 7, not in a row (today and 4 to 6 days back).
    func testFourNonconsecutiveNightsWithZeroAndNonzeroDebt() {
        let met = [0, 4, 5, 6].map { night($0, bed: 23, 0, minutes: 480) }
        let b = balance(met, ownNeed: 480)
        XCTAssertEqual(b.nights, 4)
        XCTAssertEqual(b.debtMinutes, 0)
        XCTAssertEqual(b.pictureNights.suffix(7).map { $0 != nil }, [true, true, true, false, false, false, true])
        let short = [night(0, bed: 23, 0, minutes: 420), night(4, bed: 23, 0, minutes: 480),
                     night(5, bed: 23, 0, minutes: 450), night(6, bed: 23, 0, minutes: 480)]
        let s = balance(short, ownNeed: 480)
        XCTAssertEqual(s.nights, 4)
        XCTAssertEqual(s.debtMinutes, 90)        // 60 + 30; the missing nights count as nothing, not as short
    }
}

