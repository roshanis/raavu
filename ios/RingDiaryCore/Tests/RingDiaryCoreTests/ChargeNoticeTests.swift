import XCTest
@testable import RingDiaryCore

/// The evening's charge reminder (#313): when it comes, when it stays away, what it says and what changes at iOS.
final class ChargeNoticeTests: XCTestCase {
    private func calendar(_ zone: String, _ kind: Calendar.Identifier = .gregorian) -> Calendar {
        var c = Calendar(identifier: kind)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private lazy var chicago = calendar("America/Chicago")

    private func at(_ iso: String, _ zone: String = "America/Chicago") -> Date {
        WallClock.date(iso, timeZone: TimeZone(identifier: zone)!)!
    }

    /// Read at 14:10 and planned at 14:15, unless said otherwise.
    private func plan(now: String = "2026-12-30T14:15", percent: Int = 18, read: String = "2026-12-30T14:10",
                      charging: Bool = false, rate: Double? = nil) -> ChargeNotice.Plan? {
        ChargeNotice.plan(now: at(now), reading: .init(at: at(read), percent: percent, charging: charging, ratePerHour: rate),
                          calendar: chicago)
    }

    func testALowRingIsSaidAtEightThatEvening() {
        let due = plan()
        XCTAssertEqual(due?.date, at("2026-12-30T20:00"))
        XCTAssertEqual(due?.id, "charge-2026-12-30")
        XCTAssertEqual(due?.body, "Your ring may be low. Its battery was last read at 14:10.")
        XCTAssertEqual(plan(percent: 20)?.body, "Your ring may be low. Its battery was last read at 14:10.")
        XCTAssertNil(plan(percent: 21))   // without a drain estimate the level counts as it was read
        XCTAssertNil(plan(percent: 100))
    }

    /// The level can be hours old by the evening: what the ring has probably lost since then counts.
    func testARingThatIsProbablyLowByThen() {
        // 14:10 to 20:00 at 2% an hour is 11.7%.
        XCTAssertEqual(plan(percent: 31, rate: 2)?.body, "Your ring may be low. Its battery was last read at 14:10.")
        XCTAssertNil(plan(percent: 32, rate: 2))
        // Read just before 20:00, next to nothing is lost.
        XCTAssertNil(plan(now: "2026-12-30T19:56", percent: 22, read: "2026-12-30T19:55", rate: 5))
        // A drain that makes no sense never lifts the level.
        for rate in [-4, .infinity, .nan] { XCTAssertEqual(plan(percent: 20, rate: rate)?.body, "Your ring may be low. Its battery was last read at 14:10.") }
    }

    func testNoneWhenTheRingWasLastSeenChargingOrWasNeverRead() {
        XCTAssertNil(plan(percent: 5, charging: true))
        XCTAssertNil(ChargeNotice.plan(now: at("2026-12-30T14:15"), reading: nil, calendar: chicago))
    }

    func testItNeedsAReadingFromToday() {
        XCTAssertNotNil(plan(now: "2026-12-30T19:59"))
        XCTAssertNil(plan(now: "2026-12-30T20:00"))
        XCTAssertNil(plan(now: "2026-12-30T21:30", read: "2026-12-30T21:20"))
        XCTAssertNil(plan(now: "2026-12-31T09:00"))   // yesterday's
        XCTAssertNil(plan(now: "2026-12-30T14:15", read: "2026-12-30T14:20"))   // the phone's clock went back since
        XCTAssertNotNil(plan(now: "2026-12-30T00:30", read: "2026-12-30T00:20"))
    }

    /// The same words for every level and drain, so they can stand on the Lock Screen with Privacy mode on (P2).
    func test_P2_theWordsTellNoLevel() {
        let bodies = Set((0...100).flatMap { p in [nil, 3].compactMap { plan(percent: p, rate: $0)?.body } })
        XCTAssertEqual(bodies, ["Your ring may be low. Its battery was last read at 14:10."])
    }

    /// After a flight west the later reading has the earlier clock time. The one measured last counts, by its instant.
    func testAFlightWest() {
        let central = at("2026-12-30T16:59")
        let charging = ChargeNotice.Reading(at: at("2026-12-30T16:30"), percent: 19, charging: true)
        XCTAssertNil(ChargeNotice.plan(now: central, reading: charging, calendar: chicago))
        // Read in New York at 16:50, planned in Chicago: the phone's clock now, for the hour and in the words.
        let low = ChargeNotice.Reading(at: at("2026-12-30T16:50", "America/New_York"), percent: 18, charging: false)
        let due = ChargeNotice.plan(now: central, reading: low, calendar: chicago)
        XCTAssertEqual(due?.date, at("2026-12-30T20:00"))
        XCTAssertEqual(due?.body, "Your ring may be low. Its battery was last read at 15:50.")
    }

    /// 20:00 of the phone's own day, whatever its calendar and also when the clock changed that day. The drain counts the
    /// hours that really pass.
    func testTheTimeInOtherCalendarsAndOnAClockChange() {
        let buddhist = calendar("Asia/Bangkok", .buddhist)
        let there = ChargeNotice.plan(now: at("2026-12-30T14:15", "Asia/Bangkok"),
                                      reading: .init(at: at("2026-12-30T14:10", "Asia/Bangkok"), percent: 10, charging: false),
                                      calendar: buddhist)
        XCTAssertEqual(there?.date, at("2026-12-30T20:00", "Asia/Bangkok"))
        XCTAssertEqual(there?.id, "charge-2026-12-30")
        // 00:30 to 20:00 is 18.5 hours when the clock goes forward and 20.5 when it goes back.
        XCTAssertEqual(plan(now: "2027-03-14T00:40", percent: 38, read: "2027-03-14T00:30", rate: 1)?.date, at("2027-03-14T20:00"))
        XCTAssertNil(plan(now: "2027-03-14T00:40", percent: 39, read: "2027-03-14T00:30", rate: 1))
        XCTAssertEqual(plan(now: "2026-11-01T00:40", percent: 40, read: "2026-11-01T00:30", rate: 1)?.date, at("2026-11-01T20:00"))
        XCTAssertNil(plan(now: "2026-11-01T00:40", percent: 41, read: "2026-11-01T00:30", rate: 1))
    }

    // MARK: what changes at iOS

    /// iOS and the app's note of the last id, as `RingSyncModel.planChargeNotice` uses them.
    private struct Center {
        var pending = ["week-2027-01-04": "Tap to see your week"]
        var planned: String?
        var refuses = false

        mutating func apply(_ plan: ChargeNotice.Plan?) {
            let changes = ChargeNotice.changes(plan, pending: Array(pending.keys), planned: planned)
            for id in changes.remove { pending[id] = nil }
            if let id = planned, changes.remove.contains(id) { planned = nil }
            guard let next = changes.add, !refuses else { return }
            pending[next.id] = next.body
            planned = next.id
        }

        var ours: [String: String] { pending.filter { $0.key.hasPrefix(ChargeNotice.idPrefix) } }
    }

    func testALaterReadingReplacesItAndAChargedRingLosesIt() {
        var center = Center()
        center.apply(plan())
        XCTAssertEqual(center.ours, ["charge-2026-12-30": "Your ring may be low. Its battery was last read at 14:10."])
        center.apply(plan(now: "2026-12-30T19:40", percent: 9, read: "2026-12-30T19:30"))
        XCTAssertEqual(center.ours, ["charge-2026-12-30": "Your ring may be low. Its battery was last read at 19:30."])
        center.apply(plan(now: "2026-12-30T19:50", percent: 12, read: "2026-12-30T19:45", charging: true))
        XCTAssertEqual(center.ours, [:])
        // Off the charger too early: it comes after all.
        center.apply(plan(now: "2026-12-30T19:58", percent: 14, read: "2026-12-30T19:57"))
        XCTAssertEqual(center.ours, ["charge-2026-12-30": "Your ring may be low. Its battery was last read at 19:57."])
        XCTAssertEqual(center.pending["week-2027-01-04"], "Tap to see your week")
    }

    /// iOS refusing the new one leaves the one that waits.
    func testAFailedReplacementLosesNothing() {
        var center = Center()
        center.apply(plan())
        center.refuses = true
        center.apply(plan(now: "2026-12-30T19:40", percent: 9, read: "2026-12-30T19:30"))
        XCTAssertEqual(center.ours, ["charge-2026-12-30": "Your ring may be low. Its battery was last read at 14:10."])
    }

    func testAtMostOneADayAlsoWhenAFlightWestBringsTheEveningAgain() {
        var center = Center()
        let read = ChargeNotice.Reading(at: at("2026-12-30T14:10"), percent: 18, charging: false)
        center.apply(ChargeNotice.plan(now: at("2026-12-30T14:15"), reading: read, calendar: calendar("America/New_York")))
        XCTAssertEqual(center.ours.count, 1)
        center.pending["charge-2026-12-30"] = nil   // it came at 20:00 in New York
        center.apply(plan(now: "2026-12-30T19:11"))
        XCTAssertEqual(center.ours, [:])
        // It hadn't come yet when the phone landed: it waits for 20:00 there.
        center = Center()
        center.apply(plan())
        center.apply(plan(now: "2026-12-30T19:11"))
        XCTAssertEqual(center.ours.count, 1)
        // The next day has its own.
        center.pending["charge-2026-12-30"] = nil
        center.apply(plan(now: "2026-12-31T14:15", read: "2026-12-31T14:10"))
        XCTAssertEqual(Array(center.ours.keys), ["charge-2026-12-31"])
    }

    /// The reading outlives the app, with what it needs.
    func testTheReadingIsKept() throws {
        let reading = ChargeNotice.Reading(at: at("2026-12-30T14:10"), percent: 31, charging: false, ratePerHour: 2)
        XCTAssertEqual(try JSONDecoder().decode(ChargeNotice.Reading.self, from: JSONEncoder().encode(reading)), reading)
    }

    /// It comes inside the hours of Today's own note, and a level it calls low is low for that note too. For a level that is
    /// only probably low by then the note has its own rule.
    func testALowLevelIsLowForTodaysNoteToo() {
        XCTAssertTrue((SmartNudgePolicy.eveningStartMinute..<SmartNudgePolicy.eveningEndMinute).contains(ChargeNotice.minute))
        for percent in 0...100 where plan(percent: percent) != nil {
            XCTAssertEqual(SmartNudgePolicy.evaluate(nowMinute: ChargeNotice.minute, wakeMinute: 450, batteryPercent: percent).map(\.kind),
                           [.chargeBeforeBed], "\(percent)")
        }
    }

    func testTheWords() {
        XCTAssertEqual(ChargeNotice.title, "Raavu")
        XCTAssertEqual(ChargeNotice.footer,
                       "Comes at 20:00 if your ring is probably down to 20% or less by then, going by that day's last battery reading.")
        for prefix in [MorningReminder.idPrefix, WeekReminder.idPrefix, DreamNotice.idPrefix, DriftNotice.idPrefix, AppExpiry.warningIDPrefix] {
            XCTAssertFalse(prefix.hasPrefix(ChargeNotice.idPrefix) || ChargeNotice.idPrefix.hasPrefix(prefix), prefix)
        }
    }
}
