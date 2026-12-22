// The ring clock policy, the app-expiry warnings and the sleep debt wording. Synthetic dates only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class RingClockPolicyTests: XCTestCase {
    func testSetsOnceADayInAFullSync() {
        let never = RingClockPolicy(lastSetDay: nil, lastSetOffset: nil)
        XCTAssertTrue(never.shouldSet(full: true, today: "2026-11-18", offset: -21_600))
        XCTAssertFalse(never.shouldSet(full: false, today: "2026-11-18", offset: -21_600))

        let today = RingClockPolicy(lastSetDay: "2026-11-18", lastSetOffset: -21_600)
        XCTAssertFalse(today.shouldSet(full: true, today: "2026-11-18", offset: -21_600))
        XCTAssertTrue(today.shouldSet(full: true, today: "2026-11-19", offset: -21_600))
    }

    func testSetsAtOnceWhenTheOffsetChanges() {
        // Daylight saving starts: -6 h becomes -5 h on the same day.
        let p = RingClockPolicy(lastSetDay: "2027-03-14", lastSetOffset: -21_600)
        XCTAssertTrue(p.shouldSet(full: true, today: "2027-03-14", offset: -18_000))
        XCTAssertFalse(p.shouldSet(full: false, today: "2027-03-14", offset: -18_000))
    }

    /// The next whole sync is a full pull after a zone change either way, and only then: not with no set known, and
    /// not after a set that got no answer, whose offset is kept without its day.
    func testAZoneChangeAsksForAFullPull() {
        let p = RingClockPolicy(lastSetDay: "2027-03-14", lastSetOffset: -21_600)
        XCTAssertTrue(p.zoneChanged(offset: -18_000))
        XCTAssertTrue(p.zoneChanged(offset: 39_600))
        XCTAssertFalse(p.zoneChanged(offset: -21_600))
        XCTAssertFalse(RingClockPolicy(lastSetDay: nil, lastSetOffset: nil).zoneChanged(offset: 0))
        XCTAssertFalse(RingClockPolicy(lastSetDay: nil, lastSetOffset: 3600).zoneChanged(offset: 3600))
    }

    func testDayTextUsesTheGivenZone() {
        let instant = ISO8601DateFormatter().date(from: "2026-11-18T03:30:00Z")!
        XCTAssertEqual(RingClockPolicy.dayText(instant, timeZone: TimeZone(identifier: "America/Chicago")!), "2026-11-17")
        XCTAssertEqual(RingClockPolicy.dayText(instant, timeZone: TimeZone(identifier: "UTC")!), "2026-11-18")
    }
}

final class AppExpiryWarningTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testTwoWarningsBeforeAnEveningExpiry() {
        // Stops opening Sunday 22 Nov 21:54 Central.
        let exp = date("2026-11-23T03:54:00Z")
        let w = AppExpiry.warnings(expiration: exp, now: date("2026-11-18T12:00:00Z"), calendar: calendar)
        XCTAssertEqual(w.map(\.date), [date("2026-11-22T00:00:00Z"), date("2026-11-22T15:00:00Z")])  // Sat 18:00, Sun 09:00
        XCTAssertEqual(w.map(\.id), ["app-expiry-day-before", "app-expiry-same-day"])
        XCTAssertEqual(w[0].body, "Raavu stops opening tomorrow at 21:54. Plug your phone into your Mac "
                       + "so it can be installed again. Your data stays.")
        XCTAssertTrue(w[1].body.hasPrefix("Raavu stops opening today at 21:54."))
    }

    func testOnlyFutureWarnings() {
        let exp = date("2026-11-23T03:54:00Z")
        let late = AppExpiry.warnings(expiration: exp, now: date("2026-11-22T01:00:00Z"), calendar: calendar)
        XCTAssertEqual(late.map(\.id), ["app-expiry-same-day"])
        XCTAssertEqual(AppExpiry.warnings(expiration: exp, now: date("2026-11-23T04:00:00Z"), calendar: calendar), [])
        XCTAssertEqual(AppExpiry.warnings(expiration: nil, calendar: calendar), [])
    }

    func testNoMorningWarningForAnEarlyExpiry() {
        // Stops opening at 09:30 Central: 09:00 is less than an hour before, so only the evening before.
        let exp = date("2026-11-22T15:30:00Z")
        let w = AppExpiry.warnings(expiration: exp, now: date("2026-11-18T12:00:00Z"), calendar: calendar)
        XCTAssertEqual(w.map(\.id), ["app-expiry-day-before"])
    }
}

final class SleepBalanceWordingTests: XCTestCase {
    func testDebtWords() {
        XCTAssertEqual(SleepBalanceWording.debtValue(0), "None")
        XCTAssertEqual(SleepBalanceWording.debtValue(45), gapped("45 m"))
        XCTAssertEqual(SleepBalanceWording.debtValue(200), gapped("3 h 20 m"))
        XCTAssertNil(SleepBalanceWording.debtValue(nil))
        XCTAssertEqual(SleepBalanceWording.debtCaption(debt: nil, nights: 2, need: 480, needIsPersonal: false),
                       "Needs sleep from 4 of the last 7 nights (2 so far).")
        XCTAssertEqual(SleepBalanceWording.debtCaption(debt: 110, nights: 7, need: 465, needIsPersonal: true),
                       "Low: a little short over the last 7 nights. Measured against a need of \(gapped("7 h 45 m")) a night "
                       + "(the middle length of your nights in the 4 weeks before the last 7 days, kept between \(gapped("7 h")) "
                       + "and \(gapped("9 h"))).")
        // A need held at 7h for someone whose nights are shorter: never called their usual.
        XCTAssertFalse(SleepBalanceWording.debtCaption(debt: 300, nights: 7, need: 420, needIsPersonal: true)
            .contains("usual"))
        XCTAssertTrue(SleepBalanceWording.debtCaption(debt: 400, nights: 7, need: 480, needIsPersonal: false)
            .hasSuffix("Measured against \(gapped("8 h")) a night until there are 7 nights in the 4 weeks before the last 7 days."))
    }

    func testRegularityWords() {
        XCTAssertEqual(SleepBalanceWording.regularityValue(92), "92 · Steady")
        XCTAssertEqual(SleepBalanceWording.regularityValue(70), "70 · Fairly steady")
        XCTAssertEqual(SleepBalanceWording.regularityValue(43), "43 · Irregular")
        XCTAssertNil(SleepBalanceWording.regularityValue(nil))
        XCTAssertEqual(SleepBalanceWording.regularityCaption(score: 43, spread: 58, nights: 5),
                       "Your bedtime and wake time moved by about \(gapped("58 m")) over the 5 recorded nights of the last 7. "
                       + "Going to bed and getting up at the same times helps sleep.")
        XCTAssertEqual(SleepBalanceWording.spoken(debt: 0, regularity: 92, nights: 7),
                       "Over the last 7 nights, no sleep debt. Regularity 92, steady.")
    }

    func testModerateAndHighNeverPromisePayback() {
        let moderate = SleepBalanceWording.debtCaption(debt: 200, nights: 7, need: 480, needIsPersonal: false)
        XCTAssertTrue(moderate.hasPrefix("Moderate: 2 to 5 hours short over the last 7 nights. Earlier nights keep it from growing."))
        let high = SleepBalanceWording.debtCaption(debt: 400, nights: 6, need: 480, needIsPersonal: false)
        XCTAssertTrue(high.hasPrefix("High: over 5 hours short over the 6 recorded nights of the last 7."))
        for text in [moderate, high] {
            XCTAssertFalse(text.contains("pay"))
        }
    }

    func testOwnNeedCaption() {
        XCTAssertEqual(SleepBalanceWording.debtCaption(debt: 0, nights: 7, need: 510, needIsPersonal: true, needIsOwn: true),
                       "Time in bed reached your sleep need on each of the last 7 nights. Measured against your own sleep need of "
                       + "\(gapped("8 h 30 m")) a night (Ring tab > Your sleep need).")
        XCTAssertEqual(SleepBalanceWording.needChoice(nil), "Automatic")
        XCTAssertEqual(SleepBalanceWording.needChoice(495), gapped("8 h 15 m"))
        XCTAssertTrue(SleepBalanceWording.ownNeedFooter.contains("about an hour more than their habit"))
        // The need moves the night moment (30 minutes after bedtime), never the evening's 18:00.
        XCTAssertTrue(SleepBalanceWording.ownNeedFooter.hasSuffix("the time Today turns to night."))
        XCTAssertFalse(SleepBalanceWording.ownNeedFooter.contains("evening"))
    }

    func testShortUsualHint() {
        let hint = SleepBalanceWording.shortUsualHint(usual: 390)
        XCTAssertTrue(hint.hasPrefix("Your usual night lately is \(gapped("6 h 30 m")). That may be less than your body needs"))
        XCTAssertTrue(hint.hasSuffix("You can set your own sleep need in the Ring tab."))
    }

    func testPictureWords() {
        let nights: [Int?] = [nil, 450, 390, 500, nil, 480, 470, 350, 420, 480, 495, 455, 510, 465]
        XCTAssertEqual(SleepBalanceWording.pictureSpoken(nights, need: 480),
                       "Last 14 nights: 12 recorded, 7 shorter than your sleep need of \(gapped("8 h")). "
                       + "Shortest \(gapped("5 h 50 m")), longest \(gapped("8 h 30 m")).")
        XCTAssertEqual(SleepBalanceWording.pictureSpoken([nil, nil], need: 480), "Last 2 nights: none recorded.")
        XCTAssertTrue(SleepBalanceWording.pictureCaption(need: 480).contains("dashed line is your sleep need"))
        XCTAssertEqual(SleepBalanceWording.pictureTitle, "Last 14 nights")
    }

    /// Codex review of PR 174: 4 recorded nights out of 7 (today and 4 to 6 days back) are never "the last 4
    /// nights", in the debt line, regularity or VoiceOver.
    func testPartialWeekIsNeverAStreak() {
        XCTAssertEqual(SleepBalanceWording.debtCaption(debt: 0, nights: 4, need: 480, needIsPersonal: true, needIsOwn: true),
                       "4 of the last 7 nights were recorded. Time in bed reached your sleep need on all 4. "
                       + "Measured against your own sleep need of \(gapped("8 h")) a night (Ring tab > Your sleep need).")
        XCTAssertTrue(SleepBalanceWording.debtCaption(debt: 90, nights: 4, need: 480, needIsPersonal: false)
            .hasPrefix("Low: a little short over the 4 recorded nights of the last 7."))
        XCTAssertEqual(SleepBalanceWording.regularityCaption(score: 100, spread: 10, nights: 4),
                       "Your bedtime and wake time stayed within about 15 minutes over the 4 recorded nights of the last 7.")
        XCTAssertEqual(SleepBalanceWording.spoken(debt: 90, regularity: 100, nights: 4),
                       "Over the 4 recorded nights of the last 7, sleep debt \(gapped("1 h 30 m")). Regularity 100, steady.")
        for text in [SleepBalanceWording.debtCaption(debt: 0, nights: 4, need: 480, needIsPersonal: false),
                     SleepBalanceWording.spoken(debt: 0, regularity: 90, nights: 4)] {
            XCTAssertFalse(text.contains("last 4 nights"), text)
            XCTAssertFalse(text.contains("each of"), text)
        }
    }
}

