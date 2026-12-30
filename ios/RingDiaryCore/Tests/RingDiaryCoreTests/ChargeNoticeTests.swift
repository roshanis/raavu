import XCTest
@testable import RingDiaryCore

/// The evening's charge reminder (#313): when it comes, when it stays away, and what it says.
final class ChargeNoticeTests: XCTestCase {
    private var chicago: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()

    private func at(_ iso: String, _ calendar: Calendar? = nil) -> Date {
        WallClock.date(iso, timeZone: (calendar ?? chicago).timeZone)!
    }

    private func plan(now: String = "2026-12-30T14:15", percent: Int = 18, day: String = "2026-12-30", minute: Int = 14 * 60 + 10,
                      charging: Bool? = false, rate: Double? = nil) -> ChargeNotice.Plan? {
        ChargeNotice.plan(now: at(now), percent: percent, readDay: day, readMinute: minute, charging: charging,
                          ratePerHour: rate, calendar: chicago)
    }

    func testALowRingIsSaidAtEightThatEvening() {
        let due = plan()
        XCTAssertEqual(due?.date, at("2026-12-30T20:00"))
        XCTAssertEqual(due?.id, "charge-2026-12-30")
        XCTAssertEqual(due?.body, "Your ring was low at the last sync: 18% at 14:10.")
        XCTAssertEqual(plan(percent: 20)?.body, "Your ring was low at the last sync: 20% at 14:10.")
        XCTAssertNil(plan(percent: 21))   // without a drain estimate the level read counts as it is
        XCTAssertNil(plan(percent: 100))
    }

    /// The level can be hours old by the evening: what the ring has probably lost since then counts, and the words say
    /// that it is a guess.
    func testARingThatIsProbablyLowByThen() {
        // 14:10 to 20:00 at 2% an hour is 11.7%.
        XCTAssertEqual(plan(percent: 31, rate: 2)?.body, "Your ring may be low by now: 31% at 14:10.")
        XCTAssertNil(plan(percent: 32, rate: 2))
        // Read just before 20:00, next to nothing is lost.
        XCTAssertNil(plan(now: "2026-12-30T19:56", percent: 22, minute: 19 * 60 + 55, rate: 5))
        // A drain that makes no sense never lifts the level.
        XCTAssertEqual(plan(percent: 20, rate: -4)?.body, "Your ring was low at the last sync: 20% at 14:10.")
    }

    func testNoneWhenTheRingWasLastSeenCharging() {
        XCTAssertNil(plan(percent: 5, charging: true))
        XCTAssertNotNil(plan(percent: 5, charging: nil))   // the ring didn't say
    }

    /// One reading gives at most one, on its own day: none at once, none the next evening, none twice.
    func testItBelongsToTheDayOfTheReading() {
        XCTAssertNotNil(plan(now: "2026-12-30T19:59"))
        XCTAssertNil(plan(now: "2026-12-30T20:00"))
        XCTAssertNil(plan(now: "2026-12-30T21:30", minute: 21 * 60 + 20))   // read after 20:00
        XCTAssertNil(plan(now: "2026-12-31T09:00"))   // yesterday's reading
        XCTAssertNil(plan(now: "2026-12-31T00:05", minute: 23 * 60 + 50))
        // The next reading replaces it: the same id on the same day.
        XCTAssertEqual(plan(now: "2026-12-30T19:40", percent: 9, minute: 19 * 60 + 30)?.id, plan()?.id)
        XCTAssertNil(plan(day: "not a day"))
    }

    /// 20:00 of the phone's own day, whatever its calendar and also when the clock changed that day.
    func testTheTimeInOtherCalendarsAndOnAClockChange() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        let there = ChargeNotice.plan(now: at("2026-12-30T14:15", buddhist), percent: 10, readDay: "2026-12-30", readMinute: 850,
                                      charging: nil, ratePerHour: nil, calendar: buddhist)
        XCTAssertEqual(there?.date, at("2026-12-30T20:00", buddhist))
        XCTAssertEqual(there?.id, "charge-2026-12-30")
        XCTAssertEqual(plan(now: "2027-03-14T14:15", day: "2027-03-14")?.date, at("2027-03-14T20:00"))
        XCTAssertEqual(plan(now: "2026-11-01T14:15", day: "2026-11-01")?.date, at("2026-11-01T20:00"))
    }

    /// Whoever taps it finds Today's own note about charging there: it comes inside that note's hours and never calls a
    /// ring low that the note doesn't.
    func testItAgreesWithTodaysNote() {
        XCTAssertTrue((SmartNudgePolicy.eveningStartMinute..<SmartNudgePolicy.eveningEndMinute).contains(ChargeNotice.minute))
        for percent in 0...100 where plan(percent: percent) != nil {
            XCTAssertEqual(SmartNudgePolicy.evaluate(nowMinute: ChargeNotice.minute, wakeMinute: 450, batteryPercent: percent).map(\.kind),
                           [.chargeBeforeBed], "\(percent)")
        }
    }

    func testTheWords() {
        XCTAssertEqual(ChargeNotice.title, "Raavu")
        XCTAssertEqual(ChargeNotice.footer,
                       "Comes at 20:00 if your ring is probably down to 20% or less by then, going by that day's last sync.")
        for prefix in [MorningReminder.idPrefix, WeekReminder.idPrefix, DreamNotice.idPrefix, DriftNotice.idPrefix, AppExpiry.warningIDPrefix] {
            XCTAssertFalse(prefix.hasPrefix(ChargeNotice.idPrefix) || ChargeNotice.idPrefix.hasPrefix(prefix), prefix)
        }
    }
}
