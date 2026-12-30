import Foundation
import XCTest
@testable import RingDiaryCore

// The phone sync's rules, without Bluetooth: the 6-hour rule, the morning preference, the scope of a
// pull, the 08:30 reminder and which summary the Today screen shows. Times are made up.

private let tz = TimeZone(identifier: "America/Chicago")!

private func cal() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

private func t(_ text: String) -> Date {
    WallClock.date(text, timeZone: tz)!
}

private let policy = AutoSyncPolicy(calendar: cal())

final class AutoSyncRuleTests: XCTestCase {
    func testTheFirstSyncIsDueAtOnceInTheDay() {
        XCTAssertTrue(policy.isDue(PhoneSyncLog(), now: t("2026-11-16T09:00")))
        XCTAssertEqual(policy.nextAutoSync(PhoneSyncLog(), now: t("2026-11-16T09:00")), t("2026-11-16T09:00"))
    }

    func testAtMostOnceEverySixHours() {
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T08:00"), lastFullSync: t("2026-11-16T08:00"))
        XCTAssertFalse(policy.isDue(log, now: t("2026-11-16T08:05")))
        XCTAssertFalse(policy.isDue(log, now: t("2026-11-16T13:59")))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T09:00")), t("2026-11-16T14:00"))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-16T14:00")))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-16T18:30")))
    }

    // #116: the ring hands over stress for the current day only, so one evening read may come early.
    func testOneEveningReadWhenTheGapWouldRunPastTheEvening() {
        // Last sync at 19:30: six hours later is 01:30, past the window (22:30 to 23:30), so 22:30.
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T19:30"), lastFullSync: t("2026-11-16T07:30"))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T20:00")), t("2026-11-16T22:30"))
        XCTAssertFalse(policy.isDue(log, now: t("2026-11-16T22:29")))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-16T22:30")))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-16T23:29")))
        // Once it ran, the next one waits for the morning as before.
        let after = PhoneSyncLog(lastGoodSync: t("2026-11-16T22:40"), lastFullSync: t("2026-11-16T07:30"))
        XCTAssertEqual(policy.nextAutoSync(after, now: t("2026-11-16T22:45")), t("2026-11-17T07:30"))
    }

    func testNoEveningReadWhenTheGapEndsInsideTheEvening() {
        // Last sync at 17:00: six hours later is 23:00, inside the window, so the gap stands.
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T17:00"), lastFullSync: t("2026-11-16T07:30"))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T18:00")), t("2026-11-16T23:00"))
        // Last sync at 22:35, inside the window: nothing more that evening.
        let late = PhoneSyncLog(lastGoodSync: t("2026-11-16T22:35"), lastFullSync: t("2026-11-16T07:30"))
        XCTAssertEqual(policy.nextAutoSync(late, now: t("2026-11-16T23:00")), t("2026-11-17T07:30"))
    }

    func testNoEveningReadAfterTheWindowOrInTheNight() {
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T19:00"), lastFullSync: t("2026-11-16T07:30"))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T23:35")), t("2026-11-17T07:30"))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-17T02:00")), t("2026-11-17T07:30"))
    }

    func testAnEarlyWakeTimeEndsTheEveningSooner() {
        // Wake at 05:00: the evening read must end 6 hours before, at 23:00.
        let early = AutoSyncPolicy.forWake(5 * 60, calendar: cal())
        XCTAssertEqual(early.eveningEnd(on: t("2026-11-16T12:00")), t("2026-11-16T23:00"))
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T18:00"), lastFullSync: t("2026-11-16T05:00"))
        XCTAssertEqual(early.nextAutoSync(log, now: t("2026-11-16T19:00")), t("2026-11-16T22:30"))
        XCTAssertEqual(early.nextAutoSync(log, now: t("2026-11-16T23:10")), t("2026-11-17T05:00"))
        // A failed try still waits its 30 minutes.
        var failed = log
        failed.lastAttempt = t("2026-11-16T22:31")
        failed.lastAttemptFailed = true
        XCTAssertEqual(early.nextAutoSync(failed, now: t("2026-11-16T22:35")), t("2026-11-17T05:00"))
        failed.lastAttempt = t("2026-11-16T22:29")
        XCTAssertEqual(early.nextAutoSync(failed, now: t("2026-11-16T22:35")), t("2026-11-16T22:59"))
    }

    func testNoAutomaticSyncInTheNightItWaitsForTheMorning() {
        // Last sync at 22:00: six hours later is 04:00, in the night, so the next one waits for 07:30.
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T22:00"))
        XCTAssertEqual(policy.nextAutoSync(evening, now: t("2026-11-15T23:00")), t("2026-11-16T07:30"))
        XCTAssertFalse(policy.isDue(evening, now: t("2026-11-16T04:00")))
        XCTAssertFalse(policy.isDue(evening, now: t("2026-11-16T07:29")))
        XCTAssertTrue(policy.isDue(evening, now: t("2026-11-16T07:30")))
        // 20:00 + 6 h is 02:00: also moved to the morning.
        let early = PhoneSyncLog(lastGoodSync: t("2026-11-15T20:00"))
        XCTAssertEqual(policy.nextAutoSync(early, now: t("2026-11-16T01:00")), t("2026-11-16T07:30"))
        // A first sync in the middle of the night waits too.
        XCTAssertEqual(policy.nextAutoSync(PhoneSyncLog(), now: t("2026-11-16T03:00")), t("2026-11-16T07:30"))
        XCTAssertTrue(policy.inNightHold(t("2026-11-16T00:00")))
        XCTAssertFalse(policy.inNightHold(t("2026-11-15T23:59")))
    }

    func testTheSixHourRuleStillHoldsAfterTheWakeTime() {
        // A sync by hand at 02:00 means the morning one comes at 08:00, not 07:30.
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T02:00"))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T07:30")), t("2026-11-16T08:00"))
    }

    func testAFailedTryWaitsHalfAnHourNotATightLoop() {
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-15T08:00"), lastAttempt: t("2026-11-16T09:00"),
                               lastAttemptFailed: true)
        XCTAssertFalse(policy.isDue(log, now: t("2026-11-16T09:01")))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T09:01")), t("2026-11-16T09:30"))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-16T09:30")))
    }

    func testAnotherRingPairedToThisPhoneWaitsSixHours() {
        // Another ring is paired to this phone and the chosen ring was not reached. The person has to
        // choose the right ring (or Forget the other one) first, so the phone waits.
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-14T08:00"), lastAttempt: t("2026-11-16T08:00"),
                               lastAttemptFailed: true, heldBySystemAt: t("2026-11-16T08:00"))
        XCTAssertEqual(policy.nextAutoSync(log, now: t("2026-11-16T08:01")), t("2026-11-16T14:00"))
        XCTAssertFalse(policy.syncOnOpen(log, now: t("2026-11-16T08:40")))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-16T14:00")))
    }

    func testAGoodSyncAfterAHoldClearsIt() {
        // A hold at 08:00, then a good sync at 09:00 (Sync now reached the ring): the next automatic sync
        // is 6 hours after the good sync, not after the hold, and opening the app is no longer held back.
        let held = PhoneSyncLog(lastGoodSync: t("2026-11-14T08:00"))
            .recording(.failed, full: true, startedAt: t("2026-11-16T08:00"), heldBySystem: true)
        XCTAssertEqual(held.heldBySystemAt, t("2026-11-16T08:00"))
        let good = held.recording(.complete, full: true, startedAt: t("2026-11-16T09:00"), heldBySystem: false)
        XCTAssertNil(good.heldBySystemAt)
        XCTAssertEqual(policy.nextAutoSync(good, now: t("2026-11-16T09:05")), t("2026-11-16T15:00"))
        let partial = held.recording(.partial, full: true, startedAt: t("2026-11-16T09:00"), heldBySystem: false)
        XCTAssertNil(partial.heldBySystemAt)
        // A failed try that reports no hold leaves the earlier hold in place.
        let failedAgain = held.recording(.failed, full: true, startedAt: t("2026-11-16T09:00"), heldBySystem: false)
        XCTAssertEqual(failedAgain.heldBySystemAt, t("2026-11-16T08:00"))
    }

    func testAHoldRecordedByAnEarlierBuildIsDroppedOnce() {
        // Earlier builds recorded the chosen ring paired to this phone as a hold (the 14:26 UTC test):
        // with it dropped, opening the app syncs at once instead of 6 hours later.
        let old = PhoneSyncLog(lastGoodSync: t("2026-11-14T08:00"), lastAttempt: t("2026-11-16T08:26"),
                               lastAttemptFailed: true, heldBySystemAt: t("2026-11-16T08:26"))
        XCTAssertFalse(policy.syncOnOpen(old, now: t("2026-11-16T09:00")))
        let upgraded = old.forgettingHold()
        XCTAssertNil(upgraded.heldBySystemAt)
        XCTAssertEqual(upgraded.lastAttempt, old.lastAttempt)
        XCTAssertEqual(policy.nextAutoSync(upgraded, now: t("2026-11-16T09:00")), t("2026-11-16T09:00"))
        XCTAssertTrue(policy.syncOnOpen(upgraded, now: t("2026-11-16T09:00")))
        XCTAssertEqual(PhoneSyncLog.holdMeaningVersion, 2)
    }

    func testRecordingASync() {
        let start = t("2026-11-16T07:40")
        let complete = PhoneSyncLog().recording(.complete, full: true, startedAt: start, heldBySystem: false)
        XCTAssertEqual(complete, PhoneSyncLog(lastGoodSync: start, lastFullSync: start, lastAttempt: start))
        let partial = PhoneSyncLog().recording(.partial, full: true, startedAt: start, heldBySystem: false)
        XCTAssertEqual(partial.lastGoodSync, start)
        XCTAssertNil(partial.lastFullSync, "a partial pull does not count as last night's")
        let failed = complete.recording(.failed, full: true, startedAt: t("2026-11-16T15:00"), heldBySystem: true)
        XCTAssertEqual(failed.lastGoodSync, start)
        XCTAssertTrue(failed.lastAttemptFailed)
        XCTAssertEqual(failed.heldBySystemAt, t("2026-11-16T15:00"))
        // The log is kept as JSON.
        let data = try! JSONEncoder().encode(failed)
        XCTAssertEqual(try JSONDecoder().decode(PhoneSyncLog.self, from: data), failed)
        // The steps time moves only when today's steps came in.
        XCTAssertNil(complete.stepsReadAt)
        let withSteps = PhoneSyncLog().recording(.complete, full: true, startedAt: start, heldBySystem: false,
                                                 stepsRead: true)
        XCTAssertEqual(withSteps.stepsReadAt, start)
        let roundTrip = try! JSONEncoder().encode(withSteps)
        XCTAssertEqual(try JSONDecoder().decode(PhoneSyncLog.self, from: roundTrip), withSteps)
    }

    func testALogKeptByAnEarlierBuildStillReads() throws {
        // Earlier builds wrote no stepsReadAt key (and JSONEncoder writes Dates as seconds since 2001).
        let old = #"{"lastGoodSync":785000000,"lastFullSync":784990000,"lastAttempt":785000000,"lastAttemptFailed":false}"#
        let log = try JSONDecoder().decode(PhoneSyncLog.self, from: Data(old.utf8))
        XCTAssertEqual(log.lastGoodSync, Date(timeIntervalSinceReferenceDate: 785_000_000))
        XCTAssertEqual(log.lastFullSync, Date(timeIntervalSinceReferenceDate: 784_990_000))
        XCTAssertEqual(log.lastAttempt, Date(timeIntervalSinceReferenceDate: 785_000_000))
        XCTAssertFalse(log.lastAttemptFailed)
        XCTAssertNil(log.heldBySystemAt)
        XCTAssertNil(log.stepsReadAt)
        XCTAssertNil(log.yesterdaysStepsReadAt)
        // Until a sync records it, today's steps count as read at the last good sync.
        XCTAssertEqual(log.stepsLastRead, log.lastGoodSync)
        // A log of the first steps build (stepsReadAt, no yesterdaysStepsReadAt) reads too.
        let first = #"{"lastGoodSync":785000000,"lastAttemptFailed":false,"stepsReadAt":785000300}"#
        let firstLog = try JSONDecoder().decode(PhoneSyncLog.self, from: Data(first.utf8))
        XCTAssertEqual(firstLog.stepsReadAt, Date(timeIntervalSinceReferenceDate: 785_000_300))
        XCTAssertNil(firstLog.yesterdaysStepsReadAt)
        // Even an empty object reads, as an empty log.
        XCTAssertEqual(try JSONDecoder().decode(PhoneSyncLog.self, from: Data("{}".utf8)), PhoneSyncLog())
        // A log without a steps time is written without the key, as before.
        let written = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        XCTAssertFalse(written.contains("stepsReadAt"), written)
        XCTAssertFalse(written.contains("yesterdaysStepsReadAt"), written)
        // Both steps times are kept as JSON.
        let both = PhoneSyncLog(stepsReadAt: t("2026-11-16T00:20"), yesterdaysStepsReadAt: t("2026-11-16T00:20"))
        XCTAssertEqual(try JSONDecoder().decode(PhoneSyncLog.self, from: try JSONEncoder().encode(both)), both)
    }
}

final class PendingConnectTests: XCTestCase {
    func testADueSyncRuns() {
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T08:00"))
        XCTAssertEqual(policy.whenRingConnects(log, now: t("2026-11-16T14:05"), canSync: true), .sync)
    }

    func testAConnectionInTheNightIsLetGoAndArmedAgainForTheMorning() {
        // Last sync 16:00, so a sync is due from 22:00 and the pending connect is armed then. The ring
        // only comes into range at 00:30, in the night hold: the phone lets it go and arms for 07:30, so
        // the morning sync is not lost.
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-15T16:00"), lastFullSync: t("2026-11-15T08:00"))
        XCTAssertTrue(policy.isDue(log, now: t("2026-11-15T22:00")))
        XCTAssertEqual(policy.whenRingConnects(log, now: t("2026-11-16T00:30"), canSync: true),
                       .letGo(armAgainAt: t("2026-11-16T07:30")))
        XCTAssertEqual(policy.whenRingConnects(log, now: t("2026-11-16T07:30"), canSync: true), .sync)
    }

    func testARingPairedToThisPhoneStillSyncsAtMostOnceEverySixHours() {
        // Once the ring is paired to this phone, iOS keeps its own link, so the connection is there the
        // moment the app asks: at worst it is handed to the app every minute of the day. The rules still
        // allow a sync only when one is due: never twice within 6 hours, never in the night hold.
        var log = PhoneSyncLog()
        var syncs: [Date] = []
        var now = t("2026-11-16T05:00")
        let end = t("2026-11-19T05:00")
        while now < end {
            switch policy.whenRingConnects(log, now: now, canSync: true) {
            case .sync:
                let scope = policy.scope(log, now: now)
                log = log.recording(.complete, full: scope == .full, startedAt: now, heldBySystem: false)
                syncs.append(now)
            case .letGo(let armAgainAt):
                XCTAssertGreaterThan(armAgainAt, now)
            }
            now = now.addingTimeInterval(60)
        }
        XCTAssertEqual(syncs.first, t("2026-11-16T07:30"))
        for (earlier, later) in zip(syncs, syncs.dropFirst()) {
            // The one evening read (22:30) may come 3 hours after the last sync; every other sync waits 6.
            let parts = cal().dateComponents([.hour, .minute], from: later)
            let evening = parts.hour == 22 && parts.minute == 30
            XCTAssertGreaterThanOrEqual(later.timeIntervalSince(earlier), (evening ? 3 : 6) * 3600)
        }
        for sync in syncs { XCTAssertFalse(policy.inNightHold(sync), "\(sync)") }
        // 07:30, 13:30, 19:30 and the evening read at 22:30 each day (01:30 is in the night hold).
        XCTAssertEqual(syncs.count, 12)
    }

    func testAConnectionTheAppCannotUseIsLetGo() {
        // For example the phone's ring data could not be opened: the ring is never left connected.
        let now = t("2026-11-16T09:00")
        XCTAssertEqual(policy.whenRingConnects(PhoneSyncLog(), now: now, canSync: false), .letGo(armAgainAt: now))
    }
}

/// The rules across daylight-saving changes and time-zone changes. A log keeps instants, so the same log
/// read with another calendar (the phone moved to another time zone) still follows the local clock.
final class TimeChangeTests: XCTestCase {
    private func utc(_ text: String) -> Date { WallClock.date(text, timeZone: TimeZone(identifier: "UTC")!)! }

    private func zonePolicy(_ zone: String) -> AutoSyncPolicy {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return AutoSyncPolicy(calendar: c)
    }

    func testTheFallBackNightStillWaitsFor0730LocalTime() {
        // 2027-11-07: clocks in Chicago go back from 02:00 to 01:00. 22:00 CDT the evening before is
        // 03:00 UTC; six hours later is 03:00 CST, in the night, so the next sync waits for 07:30 CST.
        let log = PhoneSyncLog(lastGoodSync: t("2027-11-06T22:00"))
        XCTAssertEqual(log.lastGoodSync, utc("2027-11-07T03:00"))
        let next = policy.nextAutoSync(log, now: t("2027-11-06T23:00"))
        XCTAssertEqual(next, utc("2027-11-07T13:30"))
        XCTAssertEqual(next, t("2027-11-07T07:30"))
        XCTAssertFalse(policy.isDue(log, now: utc("2027-11-07T13:29")))
        XCTAssertTrue(policy.isDue(log, now: utc("2027-11-07T13:30")))
        XCTAssertTrue(policy.inNightHold(utc("2027-11-07T07:30")))   // 01:30 CST, the second 01:30
    }

    func testTheSpringForwardNightStillWaitsFor0730LocalTime() {
        // 2027-03-14: clocks in Chicago go forward from 02:00 to 03:00.
        let log = PhoneSyncLog(lastGoodSync: t("2027-03-13T21:00"))
        let next = policy.nextAutoSync(log, now: t("2027-03-13T22:00"))
        XCTAssertEqual(next, t("2027-03-14T07:30"))
        XCTAssertEqual(next, utc("2027-03-14T12:30"))
    }

    func testRemindersStayAt0830LocalTimeAcrossTheFallBack() {
        let dates = policy.reminderDates(PhoneSyncLog(), now: t("2027-11-06T09:00"))
        XCTAssertEqual(dates.count, 6)
        XCTAssertEqual(dates.first, t("2027-11-07T08:30"))
        XCTAssertEqual(dates.first, utc("2027-11-07T14:30"))
        for date in dates {
            let parts = cal().dateComponents([.hour, .minute], from: date)
            XCTAssertEqual(parts.hour, 8)
            XCTAssertEqual(parts.minute, 30)
        }
        XCTAssertEqual(dates.map(policy.reminderID), (7...12).map { String(format: "morning-2027-11-%02d", $0) })
        // The day the clocks go back is 25 hours long.
        XCTAssertEqual(dates[1].timeIntervalSince(dates[0]), 24 * 3600)
        XCTAssertEqual(t("2027-11-07T08:30").timeIntervalSince(t("2027-11-06T08:30")), 25 * 3600)
    }

    func testAFallBackMorningPullCountsAsLastNight() {
        let log = PhoneSyncLog(lastGoodSync: t("2027-11-07T07:42"), lastFullSync: t("2027-11-07T07:42"))
        XCTAssertTrue(policy.lastNightSynced(log, now: t("2027-11-07T09:00")))
        XCTAssertEqual(policy.scope(log, now: t("2027-11-07T13:00")), .todayOnly)
        XCTAssertEqual(policy.scope(log, now: t("2027-11-08T07:31")), .full)
    }

    func testAfterFlyingEastTheNewMorningGetsTheFullPull() {
        // The morning pull ran at 07:42 in Chicago (13:42 UTC). The phone is now in London.
        let london = zonePolicy("Europe/London")
        let log = PhoneSyncLog(lastGoodSync: utc("2026-11-16T13:42"), lastFullSync: utc("2026-11-16T13:42"),
                               lastAttempt: utc("2026-11-16T13:42"))
        // The same London day: last night is in, and the next sync is six hours later, 19:42 London.
        XCTAssertTrue(london.lastNightSynced(log, now: utc("2026-11-16T20:00")))
        XCTAssertEqual(london.nextAutoSync(log, now: utc("2026-11-16T14:00")), utc("2026-11-16T19:42"))
        XCTAssertEqual(london.scope(log, now: utc("2026-11-16T20:00")), .todayOnly)
        // The next London morning gets the full pull, and its 08:30 reminder is at 08:30 London.
        XCTAssertEqual(london.scope(log, now: utc("2026-11-17T07:35")), .full)
        XCTAssertFalse(london.lastNightSynced(log, now: utc("2026-11-17T08:00")))
        XCTAssertEqual(london.reminderDates(log, now: utc("2026-11-17T08:00")).first, utc("2026-11-17T08:30"))
    }

    func testInAZoneWhereSixHoursLaterIsNightTheSyncWaitsForThatZonesMorning() {
        // The same log read in Tokyo (UTC+9): 13:42 UTC + 6 h is 04:42 in Tokyo, in the night, so the next
        // sync waits for 07:30 Tokyo time (22:30 UTC).
        let tokyo = zonePolicy("Asia/Tokyo")
        let log = PhoneSyncLog(lastGoodSync: utc("2026-11-16T13:42"), lastFullSync: utc("2026-11-16T13:42"))
        XCTAssertEqual(tokyo.nextAutoSync(log, now: utc("2026-11-16T14:00")), utc("2026-11-16T22:30"))
        let reminders = tokyo.reminderDates(log, now: utc("2026-11-16T14:00"))
        XCTAssertEqual(reminders.first, utc("2026-11-16T23:30"))
        XCTAssertEqual(reminders.first.map(tokyo.reminderID), "morning-2026-11-17")
        XCTAssertEqual(reminders.count, 6)
    }
}

final class MorningPreferenceTests: XCTestCase {
    func testTheFirstSyncAfterTheWakeTimeIsTheFullPull() {
        XCTAssertEqual(policy.scope(PhoneSyncLog(), now: t("2026-11-16T15:00")), .full)
        let yesterday = PhoneSyncLog(lastGoodSync: t("2026-11-15T20:00"), lastFullSync: t("2026-11-15T08:00"))
        XCTAssertEqual(policy.scope(yesterday, now: t("2026-11-16T07:35")), .full)
        // Before 07:30 the morning window is still yesterday's, which already had its full pull: today
        // only, with yesterday's steps too, since they were last read yesterday at 20:00.
        XCTAssertEqual(policy.scope(yesterday, now: t("2026-11-16T03:00")), .todayAndYesterday)
        let morning = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:42"), lastFullSync: t("2026-11-16T07:42"))
        XCTAssertEqual(policy.scope(morning, now: t("2026-11-16T13:45")), .todayOnly)
        XCTAssertEqual(policy.scope(morning, now: t("2026-11-17T07:31")), .full)
    }

    func testLastNightIsInAfterAFullPullThisMorning() {
        let now = t("2026-11-16T08:30")
        XCTAssertFalse(policy.lastNightSynced(PhoneSyncLog(), now: now))
        let morning = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:42"), lastFullSync: t("2026-11-16T07:42"))
        XCTAssertTrue(policy.lastNightSynced(morning, now: now))
        let night = PhoneSyncLog(lastGoodSync: t("2026-11-16T03:00"), lastFullSync: t("2026-11-16T03:00"))
        XCTAssertFalse(policy.lastNightSynced(night, now: now), "03:00 is before the night ended")
        // Up early: the ring says the night ended at 06:10, and the full pull at 06:40 has it.
        let early = PhoneSyncLog(lastGoodSync: t("2026-11-16T06:40"), lastFullSync: t("2026-11-16T06:40"))
        XCTAssertFalse(policy.lastNightSynced(early, now: now))
        XCTAssertTrue(policy.lastNightSynced(early, now: now, nightEnd: t("2026-11-16T06:10")))
        XCTAssertFalse(policy.lastNightSynced(early, now: now, nightEnd: t("2026-11-16T06:55")))
        let yesterday = PhoneSyncLog(lastGoodSync: t("2026-11-15T08:00"), lastFullSync: t("2026-11-15T08:00"))
        XCTAssertFalse(policy.lastNightSynced(yesterday, now: now))
    }

    func testOpeningTheAppTriesForLastNight() {
        // Synced at 04:00 by hand, so the 6-hour rule says 10:00; opening the app at 08:31 (from the
        // reminder) still tries, because last night is not in.
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T04:00"), lastAttempt: t("2026-11-16T04:00"))
        XCTAssertFalse(policy.isDue(log, now: t("2026-11-16T08:31")))
        XCTAssertTrue(policy.syncOnOpen(log, now: t("2026-11-16T08:31")))
        // Not for last night before the wake time (today's steps read 10 minutes ago are fresh), and not
        // again within 5 minutes of a try.
        let early = PhoneSyncLog(lastGoodSync: t("2026-11-16T05:50"), lastAttempt: t("2026-11-16T05:50"),
                                 stepsReadAt: t("2026-11-16T05:50"))
        XCTAssertFalse(policy.syncOnOpen(early, now: t("2026-11-16T06:00")))
        let tried = PhoneSyncLog(lastGoodSync: t("2026-11-16T04:00"), lastAttempt: t("2026-11-16T08:29"),
                                 lastAttemptFailed: true)
        XCTAssertFalse(policy.syncOnOpen(tried, now: t("2026-11-16T08:31")))
        XCTAssertTrue(policy.syncOnOpen(tried, now: t("2026-11-16T08:35")))
        // Once last night is in, opening the app syncs only when an automatic sync is due or today's
        // steps are more than 30 minutes old.
        let done = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:42"), lastFullSync: t("2026-11-16T07:42"),
                                lastAttempt: t("2026-11-16T07:42"), stepsReadAt: t("2026-11-16T07:42"))
        XCTAssertFalse(policy.syncOnOpen(done, now: t("2026-11-16T08:05")))
        XCTAssertTrue(policy.syncOnOpen(done, now: t("2026-11-16T09:00")))
        XCTAssertTrue(policy.syncOnOpen(done, now: t("2026-11-16T13:42")))
    }
}

/// Opening the app refreshes today's steps when they are more than 30 minutes old, at any time of day.
/// Automatic syncs keep the 6-hour rule and the night hold.
final class OpenFreshnessTests: XCTestCase {
    /// The morning full pull at 07:35 read everything, today's steps included.
    let morning = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:35"), lastFullSync: t("2026-11-16T07:35"),
                               lastAttempt: t("2026-11-16T07:35"), stepsReadAt: t("2026-11-16T07:35"))

    func testTheDefaultIsHalfAnHour() {
        XCTAssertEqual(AutoSyncPolicy().openFreshness, 30 * 60)
        XCTAssertEqual(AutoSyncPolicy().openRetry, 5 * 60)
        XCTAssertEqual(AutoSyncPolicy().minimumGap, 6 * 3600)
    }

    func testOpeningTheAppAtLunchRefreshesTodaysSteps() {
        // The audit's example: no automatic sync is due at 12:30 (only 5 hours), and last night is in,
        // but the steps are from 07:35. Opening the app syncs.
        XCTAssertFalse(policy.isDue(morning, now: t("2026-11-16T12:30")))
        XCTAssertTrue(policy.lastNightSynced(morning, now: t("2026-11-16T12:30")))
        XCTAssertTrue(policy.stepsAreStale(morning, now: t("2026-11-16T12:30")))
        XCTAssertTrue(policy.syncOnOpen(morning, now: t("2026-11-16T12:30")))
        // Up to 30 minutes old is fresh enough.
        XCTAssertFalse(policy.syncOnOpen(morning, now: t("2026-11-16T07:50")))
        XCTAssertFalse(policy.syncOnOpen(morning, now: t("2026-11-16T08:05")))
        XCTAssertTrue(policy.syncOnOpen(morning, now: t("2026-11-16T08:06")))
        // The automatic sync still waits for 13:35.
        XCTAssertEqual(policy.nextAutoSync(morning, now: t("2026-11-16T12:30")), t("2026-11-16T13:35"))
    }

    func testOpeningTheAppInTheNightHoldRefreshesTooButAutomaticSyncsWait() {
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T22:00"), lastFullSync: t("2026-11-15T07:35"),
                                   lastAttempt: t("2026-11-15T22:00"), stepsReadAt: t("2026-11-15T22:00"))
        let night = t("2026-11-16T01:00")
        XCTAssertTrue(policy.inNightHold(night))
        XCTAssertFalse(policy.isDue(evening, now: night))
        XCTAssertEqual(policy.nextAutoSync(evening, now: night), t("2026-11-16T07:30"))
        XCTAssertEqual(policy.whenRingConnects(evening, now: night, canSync: true),
                       .letGo(armAgainAt: t("2026-11-16T07:30")))
        XCTAssertTrue(policy.syncOnOpen(evening, now: night))
        XCTAssertFalse(policy.syncOnOpen(evening, now: t("2026-11-15T22:20")))
        // After that on-open sync at 01:00, opening the app again a few minutes later does nothing,
        // and the automatic sync still waits for the morning.
        let synced = evening.recording(.complete, full: false, startedAt: night, heldBySystem: false, stepsRead: true)
        XCTAssertFalse(policy.syncOnOpen(synced, now: t("2026-11-16T01:10")))
        XCTAssertEqual(policy.nextAutoSync(synced, now: t("2026-11-16T01:10")), t("2026-11-16T07:30"))
        // A new phone opened in the night reads today's steps too (the full pull waits for the morning).
        XCTAssertEqual(policy.openSync(PhoneSyncLog(), now: night), .stepsOnly)
    }

    func testOpeningTheAppSaysWhyItSyncs() {
        // Only today's steps are stale: a steps-only sync.
        XCTAssertEqual(policy.openSync(morning, now: t("2026-11-16T12:30")), .stepsOnly)
        // Fresh steps, nothing due: nothing.
        XCTAssertEqual(policy.openSync(morning, now: t("2026-11-16T07:50")), .noSync)
        // An automatic sync is due: the whole sync, as before.
        XCTAssertEqual(policy.openSync(morning, now: t("2026-11-16T13:35")), .sync)
        // After the wake time with last night missing: the whole sync (the full pull), even with fresh steps.
        let noNight = PhoneSyncLog(lastGoodSync: t("2026-11-16T04:00"), lastAttempt: t("2026-11-16T08:00"),
                                   stepsReadAt: t("2026-11-16T08:00"))
        XCTAssertEqual(policy.openSync(noNight, now: t("2026-11-16T08:10")), .sync)
        // In the night hold, only the steps: never the whole sync.
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T19:35"), lastFullSync: t("2026-11-15T07:35"),
                                   lastAttempt: t("2026-11-15T19:35"), stepsReadAt: t("2026-11-15T19:35"))
        for time in ["2026-11-16T00:10", "2026-11-16T03:00", "2026-11-16T07:29"] {
            XCTAssertEqual(policy.openSync(evening, now: t(time)), .stepsOnly, time)
        }
        // syncOnOpen is whether there is anything to do.
        XCTAssertTrue(policy.syncOnOpen(morning, now: t("2026-11-16T12:30")))
        XCTAssertFalse(policy.syncOnOpen(morning, now: t("2026-11-16T07:50")))
    }

    func testStepsReadYesterdayAreStaleJustAfterMidnight() {
        // Read at 23:50, opened at 00:10: only 20 minutes, but they are yesterday's steps, and today has
        // none yet. A steps-only sync, which also reads yesterday's last minutes.
        let late = PhoneSyncLog(lastGoodSync: t("2026-11-16T23:50"), lastFullSync: t("2026-11-16T07:35"),
                                lastAttempt: t("2026-11-16T23:50"), stepsReadAt: t("2026-11-16T23:50"))
        XCTAssertFalse(policy.stepsAreStale(late, now: t("2026-11-16T23:59")))
        XCTAssertTrue(policy.stepsAreStale(late, now: t("2026-11-17T00:10")))
        XCTAssertEqual(policy.openSync(late, now: t("2026-11-17T00:10")), .stepsOnly)
        XCTAssertTrue(policy.syncOnOpen(late, now: t("2026-11-17T00:10")))
        XCTAssertTrue(policy.readsYesterdaysSteps(late, now: t("2026-11-17T00:10")))
        XCTAssertEqual(policy.scope(late, now: t("2026-11-17T00:10")), .todayAndYesterday)
    }

    func testAStepsOnlySyncNeverMovesTheAutomaticSyncs() {
        // At 12:30 opening the app reads the steps only: the automatic sync still comes at 13:35.
        let lunch = morning.recording(.complete, full: false, startedAt: t("2026-11-16T12:30"), heldBySystem: false,
                                      stepsRead: true, stepsOnly: true)
        XCTAssertEqual(lunch.lastGoodSync, t("2026-11-16T07:35"))
        XCTAssertEqual(lunch.lastFullSync, t("2026-11-16T07:35"))
        XCTAssertEqual(lunch.stepsReadAt, t("2026-11-16T12:30"))
        XCTAssertEqual(lunch.lastAttempt, t("2026-11-16T12:30"))
        XCTAssertEqual(policy.nextAutoSync(lunch, now: t("2026-11-16T12:31")), t("2026-11-16T13:35"))
        XCTAssertEqual(policy.openSync(lunch, now: t("2026-11-16T12:45")), .noSync)
        XCTAssertEqual(policy.openSync(lunch, now: t("2026-11-16T13:35")), .sync)
        // Even when the steps-only sync says it was complete and "full", it is not the full pull.
        let notFull = morning.recording(.complete, full: true, startedAt: t("2026-11-16T12:30"), heldBySystem: false,
                                        stepsRead: true, stepsOnly: true)
        XCTAssertEqual(notFull.lastFullSync, t("2026-11-16T07:35"))
    }

    func testOpeningTheAppAtNightNeverDelaysTheMorningPull() {
        // The person wakes at 06:00 and glances at the app. The steps-only sync reads today's steps and
        // yesterday's evening, but the morning's full pull still starts at 07:30 when the ring is in
        // range, last night comes in, and the 08:30 reminder is not needed.
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T19:35"), lastFullSync: t("2026-11-15T07:35"),
                                   lastAttempt: t("2026-11-15T19:35"), stepsReadAt: t("2026-11-15T19:35"))
        for time in ["2026-11-16T03:00", "2026-11-16T06:00"] {
            let open = t(time)
            XCTAssertEqual(policy.openSync(evening, now: open), .stepsOnly, time)
            XCTAssertTrue(policy.readsYesterdaysSteps(evening, now: open), time)
            let after = evening.recording(.complete, full: false, startedAt: open, heldBySystem: false,
                                          stepsRead: true, yesterdaysStepsRead: true, stepsOnly: true)
            XCTAssertEqual(after.lastGoodSync, t("2026-11-15T19:35"), time)
            XCTAssertEqual(policy.nextAutoSync(after, now: open.addingTimeInterval(600)), t("2026-11-16T07:30"), time)
            XCTAssertTrue(policy.isDue(after, now: t("2026-11-16T07:30")), time)
            XCTAssertEqual(policy.whenRingConnects(after, now: t("2026-11-16T07:30"), canSync: true), .sync, time)
            XCTAssertEqual(policy.scope(after, now: t("2026-11-16T07:30")), .full, time)
            // Opening the app after the wake time, before the ring was in range: the whole sync.
            XCTAssertEqual(policy.openSync(after, now: t("2026-11-16T07:40")), .sync, time)
        }
    }

    func testAFailedStepsOnlySyncCountsAsATry() {
        // The ring was out of reach: opening the app tries again at most every 5 minutes, and the
        // automatic sync waits its usual 30 minutes after a failed try.
        let failed = morning.recording(.failed, full: false, startedAt: t("2026-11-16T12:30"), heldBySystem: false,
                                       stepsOnly: true)
        XCTAssertEqual(failed.lastGoodSync, t("2026-11-16T07:35"))
        XCTAssertEqual(failed.stepsReadAt, t("2026-11-16T07:35"))
        XCTAssertEqual(policy.openSync(failed, now: t("2026-11-16T12:33")), .noSync)
        XCTAssertEqual(policy.openSync(failed, now: t("2026-11-16T12:35")), .stepsOnly)
        XCTAssertEqual(policy.nextAutoSync(failed, now: t("2026-11-16T12:35")), t("2026-11-16T13:35"))
        // Another ring paired to this phone holds the next one back too.
        let held = morning.recording(.failed, full: false, startedAt: t("2026-11-16T12:30"), heldBySystem: true,
                                     stepsOnly: true)
        XCTAssertEqual(policy.openSync(held, now: t("2026-11-16T13:00")), .noSync)
    }

    func testAnotherRingPairedToThisPhoneStillHoldsTheOpenSyncBack() {
        let held = morning.recording(.failed, full: false, startedAt: t("2026-11-16T12:00"), heldBySystem: true)
        XCTAssertTrue(policy.stepsAreStale(held, now: t("2026-11-16T13:00")))
        XCTAssertFalse(policy.syncOnOpen(held, now: t("2026-11-16T13:00")))
        XCTAssertFalse(policy.syncOnOpen(held, now: t("2026-11-16T17:59")))
        XCTAssertTrue(policy.syncOnOpen(held, now: t("2026-11-16T18:00")))
        // In the night hold as well.
        let nightHold = morning.recording(.failed, full: false, startedAt: t("2026-11-17T00:30"), heldBySystem: true)
        XCTAssertFalse(policy.syncOnOpen(nightHold, now: t("2026-11-17T02:00")))
        // Without the hold, the same night open would refresh the steps.
        XCTAssertTrue(policy.syncOnOpen(nightHold.forgettingHold(), now: t("2026-11-17T02:00")))
    }

    func testOpeningTheAppTriesAgainAtMostEveryFiveMinutes() {
        let failed = morning.recording(.failed, full: false, startedAt: t("2026-11-16T12:30"), heldBySystem: false)
        XCTAssertEqual(failed.stepsReadAt, t("2026-11-16T07:35"))
        XCTAssertFalse(policy.syncOnOpen(failed, now: t("2026-11-16T12:31")))
        XCTAssertFalse(policy.syncOnOpen(failed, now: t("2026-11-16T12:34")))
        XCTAssertTrue(policy.syncOnOpen(failed, now: t("2026-11-16T12:35")))
        // The same in the night hold.
        let night = morning.recording(.failed, full: false, startedAt: t("2026-11-17T02:00"), heldBySystem: false)
        XCTAssertFalse(policy.syncOnOpen(night, now: t("2026-11-17T02:03")))
        XCTAssertTrue(policy.syncOnOpen(night, now: t("2026-11-17T02:05")))
    }

    func testAPartialSyncWhoseStepsFailedKeepsTheOldStepsTime() {
        // At 14:05 the steps request timed out but heart rate and HRV came through.
        let partial = morning.recording(.partial, full: false, startedAt: t("2026-11-16T14:05"), heldBySystem: false,
                                        stepsRead: false)
        XCTAssertEqual(partial.lastGoodSync, t("2026-11-16T14:05"))
        XCTAssertEqual(partial.stepsReadAt, t("2026-11-16T07:35"))
        XCTAssertEqual(partial.stepsLastRead, t("2026-11-16T07:35"))
        // So opening the app at 14:20 tries again for the steps.
        XCTAssertTrue(policy.syncOnOpen(partial, now: t("2026-11-16T14:20")))
        // A partial sync whose steps did come in moves the time.
        let stepsIn = morning.recording(.partial, full: false, startedAt: t("2026-11-16T14:05"), heldBySystem: false,
                                        stepsRead: true)
        XCTAssertEqual(stepsIn.stepsReadAt, t("2026-11-16T14:05"))
        XCTAssertFalse(policy.syncOnOpen(stepsIn, now: t("2026-11-16T14:20")))
        // A sync that ended early after today's steps were stored moves it too.
        let cut = morning.recording(.failed, full: false, startedAt: t("2026-11-16T14:05"), heldBySystem: false,
                                    stepsRead: true)
        XCTAssertEqual(cut.lastGoodSync, t("2026-11-16T07:35"))
        XCTAssertEqual(cut.stepsReadAt, t("2026-11-16T14:05"))
    }
}

/// Reading last night again. The morning's full pull may come before the night is over: the person
/// sleeps past the wake time, or has only just got up and the ring has not closed the night. The phone
/// cannot tell from one read, so a later whole sync reads the night once more, and again while each
/// read still changes it; opening the app runs a whole sync for it. Tries are at least 45 minutes
/// apart, three at most, none from 22:00 on. Automatic syncs keep their 6 hours.
final class NightRereadTests: XCTestCase {
    /// The morning's full pull at 07:40: everything read, the night included.
    let pulled = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:40"), lastFullSync: t("2026-11-16T07:40"),
                              lastAttempt: t("2026-11-16T07:40"), stepsReadAt: t("2026-11-16T07:40"),
                              yesterdaysStepsReadAt: t("2026-11-16T07:40"))
    /// What the ring had at 07:40 while the person still slept: a night that ends at 07:35.
    let cut = NightOnPhone.ended(t("2026-11-16T07:35"))

    /// A whole sync that is not the full pull. `night` is what it did about the night, and `held` the
    /// night the phone held when it started.
    private func synced(_ log: PhoneSyncLog, at time: String, night: PhoneSyncLog.NightReply,
                        held: NightOnPhone = .missing, outcome: PhoneSyncLog.Outcome = .complete) -> PhoneSyncLog {
        log.recording(outcome, full: false, startedAt: t(time), heldBySystem: false, stepsRead: outcome != .failed,
                      night: night, nightEndBefore: held.end)
    }

    /// A whole sync recorded the way the app records it when it ends (`RingSyncModel.finish`): the
    /// scope and whether the night is read again come from the policy, and what the sync did about the
    /// night from `NightReply(planned:reachedRing:nightsRead:)`. `night` is what the phone holds when
    /// the sync starts, and `nights` how many nights the sleep reply holds when it is asked for. A sync
    /// that reached the ring is taken to have read the steps it asked for: today's, and yesterday's
    /// when its scope has them (the full pull, and a today-only sync that adds yesterday's).
    private func wholeSync(_ log: PhoneSyncLog, at now: Date, holding night: NightOnPhone, nights: Int = 1,
                           outcome: PhoneSyncLog.Outcome = .complete,
                           reachedRing: Bool = true) -> (log: PhoneSyncLog, full: Bool, again: Bool) {
        let scope = policy.scope(log, now: now)
        let full = scope == .full
        let again = policy.rereadsNight(log, now: now, night: night)
        let asked = full || again
        let reply = PhoneSyncLog.NightReply(planned: asked, reachedRing: reachedRing,
                                            nightsRead: asked && reachedRing ? nights : 0)
        let after = log.recording(outcome, full: full, startedAt: now, heldBySystem: false, stepsRead: reachedRing,
                                  yesterdaysStepsRead: reachedRing && scope != .todayOnly, night: reply,
                                  nightEndBefore: night.end)
        return (after, full, again)
    }

    func testTheDefaults() {
        for policy in [AutoSyncPolicy(), AutoSyncPolicy.forWake(6 * 60 + 30, calendar: cal())] {
            XCTAssertEqual(policy.nightRereadGap, 45 * 60)
            XCTAssertEqual(policy.maxNightRereads, 3)
            XCTAssertEqual(policy.nightRereadEndMinute, 22 * 60)
        }
    }

    func testALieInIsReadAgainWhenThePersonOpensTheApp() {
        // 09:10: up, and the app is opened. The whole sync, and it reads the night again.
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T09:10"), night: cut))
        XCTAssertTrue(policy.opensForNight(pulled, now: t("2026-11-16T09:10"), night: cut))
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T09:10"), night: cut), .sync)
        XCTAssertEqual(policy.scope(pulled, now: t("2026-11-16T09:10")), .todayOnly)
        XCTAssertTrue(policy.syncOnOpen(pulled, now: t("2026-11-16T09:10"), night: cut))
        // Without a look at the night, the app does what it did before: only the steps.
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T09:10")), .stepsOnly)

        // The night now ends at 09:02: that read changed it, so it is read once more, but not at once.
        // The next read waits 45 minutes.
        let first = synced(pulled, at: "2026-11-16T09:10", night: .whole, held: cut)
        XCTAssertEqual(first.nightTriedAt, t("2026-11-16T09:10"))
        XCTAssertEqual(first.nightRereads, 1)
        XCTAssertEqual(first.nightEndBeforeReread, t("2026-11-16T07:35"))
        XCTAssertEqual(first.lastFullSync, t("2026-11-16T07:40"), "reading the night again is not a full pull")
        let whole = NightOnPhone.ended(t("2026-11-16T09:02"))
        XCTAssertFalse(policy.rereadsNight(first, now: t("2026-11-16T09:30"), night: whole))
        XCTAssertEqual(policy.openSync(first, now: t("2026-11-16T09:30"), night: whole), .noSync)
        XCTAssertEqual(policy.openSync(first, now: t("2026-11-16T09:50"), night: whole), .stepsOnly)
        XCTAssertFalse(policy.rereadsNight(first, now: t("2026-11-16T09:54"), night: whole))
        XCTAssertTrue(policy.rereadsNight(first, now: t("2026-11-16T09:55"), night: whole))
        XCTAssertEqual(policy.openSync(first, now: t("2026-11-16T09:55"), night: whole), .sync)

        // That second read leaves the night as it was: the night is over, and it is not read again.
        let second = synced(first, at: "2026-11-16T09:55", night: .whole, held: whole)
        XCTAssertEqual(second.nightRereads, 2)
        XCTAssertEqual(second.nightEndBeforeReread, t("2026-11-16T09:02"))
        for time in ["2026-11-16T10:40", "2026-11-16T13:00", "2026-11-16T21:00"] {
            XCTAssertFalse(policy.rereadsNight(second, now: t(time), night: whole), time)
        }
        XCTAssertEqual(policy.openSync(second, now: t("2026-11-16T10:40"), night: whole), .stepsOnly)
    }

    func testEveryMorningsNightIsReadOnceMoreAndThatIsAll() {
        // Up at 06:50, pulled at 07:40. The phone cannot tell from one read that the night is over, so
        // it reads it once more, at least 45 minutes after the pull.
        let night = NightOnPhone.ended(t("2026-11-16T06:50"))
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T07:45"), night: night))
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T08:24"), night: night))
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T08:25"), night: night))
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T12:00"), night: night))
        // How long before the pull the night ended makes no difference, and neither does an end that
        // seems to lie after the pull (the ring's clock is ahead until the day's clock set).
        for end in ["2026-11-16T04:10", "2026-11-16T07:39", "2026-11-16T09:30"] {
            XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T08:25"), night: .ended(t(end))), end)
        }
        // The night comes back as it was: over. Nothing reads it again that day.
        let again = synced(pulled, at: "2026-11-16T08:25", night: .whole, held: night)
        XCTAssertEqual(again.nightRereads, 1)
        for time in ["2026-11-16T09:10", "2026-11-16T12:00", "2026-11-16T21:00"] {
            XCTAssertFalse(policy.rereadsNight(again, now: t(time), night: night), time)
        }
        XCTAssertEqual(policy.openSync(again, now: t("2026-11-16T12:00"), night: night), .stepsOnly)
        // The same for a night whose end seems to lie ahead: one more read, not three.
        let ahead = NightOnPhone.ended(t("2026-11-16T09:30"))
        let once = synced(pulled, at: "2026-11-16T08:25", night: .whole, held: ahead)
        XCTAssertFalse(policy.rereadsNight(once, now: t("2026-11-16T09:10"), night: ahead))
    }

    func testUpJustBeforeThePullOpeningTheAppReadsItOnceMore() {
        // Up at 07:20, pulled at 07:40: the ring may not have closed the night yet. Opening the app
        // reads it once more, at least 45 minutes after the pull, and that is all.
        let night = NightOnPhone.ended(t("2026-11-16T07:20"))
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T08:00"), night: night))
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T08:00"), night: night), .noSync)
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T08:24"), night: night), .stepsOnly)
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T08:25"), night: night), .sync)
        let again = synced(pulled, at: "2026-11-16T08:25", night: .whole, held: night)
        XCTAssertEqual(again.nightRereads, 1)
        for time in ["2026-11-16T09:10", "2026-11-16T09:30", "2026-11-16T14:25"] {
            XCTAssertFalse(policy.rereadsNight(again, now: t(time), night: night), time)
        }
        // Had that read moved the night's end by a minute, it would be read once more.
        XCTAssertTrue(policy.rereadsNight(again, now: t("2026-11-16T09:10"), night: .ended(t("2026-11-16T07:21"))))
    }

    func testARingThatReportsTheNightLateIsReadUntilTheNightStopsChanging() {
        // The ring's record of a night that is still going can lag: at 07:40 it ended at 06:40, an hour
        // behind, while the person slept until 09:00. Each read that moves the end is followed by one more.
        var night = NightOnPhone.ended(t("2026-11-16T06:40"))
        var log = pulled
        XCTAssertEqual(policy.openSync(log, now: t("2026-11-16T09:10"), night: night), .sync)
        log = synced(log, at: "2026-11-16T09:10", night: .whole, held: night)
        night = .ended(t("2026-11-16T08:15"))
        XCTAssertFalse(policy.rereadsNight(log, now: t("2026-11-16T09:54"), night: night))
        XCTAssertEqual(policy.openSync(log, now: t("2026-11-16T09:55"), night: night), .sync)
        log = synced(log, at: "2026-11-16T09:55", night: .whole, held: night)
        night = .ended(t("2026-11-16T09:00"))
        XCTAssertEqual(policy.openSync(log, now: t("2026-11-16T10:40"), night: night), .sync)
        log = synced(log, at: "2026-11-16T10:40", night: .whole, held: night)
        // The third read left it at 09:00, and three is the most in any case.
        XCTAssertEqual(log.nightRereads, 3)
        XCTAssertEqual(log.nightEndBeforeReread, t("2026-11-16T09:00"))
        for time in ["2026-11-16T11:30", "2026-11-16T16:40", "2026-11-16T21:00"] {
            XCTAssertFalse(policy.rereadsNight(log, now: t(time), night: night), time)
        }
        // Three reads that each moved the end are the most too: a night that still changes is left.
        var moving = pulled
        for (time, end) in [("2026-11-16T08:30", "2026-11-16T07:35"), ("2026-11-16T09:20", "2026-11-16T08:25"),
                            ("2026-11-16T10:10", "2026-11-16T09:15")] {
            XCTAssertTrue(policy.rereadsNight(moving, now: t(time), night: .ended(t(end))), time)
            moving = synced(moving, at: time, night: .whole, held: .ended(t(end)))
        }
        XCTAssertFalse(policy.rereadsNight(moving, now: t("2026-11-16T11:00"), night: .ended(t("2026-11-16T10:05"))))
    }

    func testANightThatAppearsIsReadOnceMoreToo() {
        // Nothing for today at 07:40. At 09:10 the whole night comes (it ends at 09:00): the phone held
        // none before, so that read changed it, and one more follows.
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T09:10"), night: .missing), .sync)
        let first = synced(pulled, at: "2026-11-16T09:10", night: .whole, held: .missing)
        XCTAssertNil(first.nightEndBeforeReread)
        let night = NightOnPhone.ended(t("2026-11-16T09:00"))
        XCTAssertFalse(policy.rereadsNight(first, now: t("2026-11-16T09:54"), night: night))
        XCTAssertEqual(policy.openSync(first, now: t("2026-11-16T09:55"), night: night), .sync)
        let second = synced(first, at: "2026-11-16T09:55", night: .whole, held: night)
        XCTAssertFalse(policy.rereadsNight(second, now: t("2026-11-16T10:40"), night: night))
        XCTAssertFalse(policy.rereadsNight(second, now: t("2026-11-16T20:00"), night: night))
    }

    func testAMissingNightIsWorthOneWholeSyncOnOpeningTheApp() {
        // No night for today (the person still slept, or did not wear the ring). The first open at least
        // 45 minutes after the pull runs a whole sync for it.
        XCTAssertTrue(policy.opensForNight(pulled, now: t("2026-11-16T08:30"), night: .missing))
        // It brought no night for today (the ring's reply held older nights only). Later whole syncs
        // still ask, but opening the app no longer runs one for it: only the steps, as before.
        let once = synced(pulled, at: "2026-11-16T08:30", night: .whole, held: .missing)
        XCTAssertTrue(policy.rereadsNight(once, now: t("2026-11-16T09:20"), night: .missing))
        XCTAssertFalse(policy.opensForNight(once, now: t("2026-11-16T09:20"), night: .missing))
        XCTAssertEqual(policy.openSync(once, now: t("2026-11-16T09:20"), night: .missing), .stepsOnly)
        // The same after a try that brought nothing back (the request got no answer, or an empty one).
        let failed = synced(pulled, at: "2026-11-16T08:30", night: .incomplete, held: .missing)
        XCTAssertTrue(policy.rereadsNight(failed, now: t("2026-11-16T09:20"), night: .missing))
        XCTAssertFalse(policy.opensForNight(failed, now: t("2026-11-16T09:20"), night: .missing))
        // A night that is in keeps its whole sync on opening the app while reads still change it.
        let grew = synced(pulled, at: "2026-11-16T08:30", night: .whole, held: cut)
        XCTAssertTrue(policy.opensForNight(grew, now: t("2026-11-16T09:20"), night: .ended(t("2026-11-16T08:20"))))
    }

    func testAWholeSyncThatHappensAnywayReadsTheNightAgainToo() {
        // The app is never opened: the automatic sync at 13:40 reads the night again.
        XCTAssertTrue(policy.isDue(pulled, now: t("2026-11-16T13:40")))
        XCTAssertEqual(policy.scope(pulled, now: t("2026-11-16T13:40")), .todayOnly)
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T13:40"), night: cut))
        // Sync now follows the same rule: 10 minutes after the pull it leaves the night alone, an hour
        // after the pull it reads it again.
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T07:50"), night: cut))
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T08:24"), night: cut))
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T08:40"), night: cut))
    }

    func testItNeverMakesAnAutomaticSyncDueSooner() {
        // A night due to be read again changes what a sync reads and what opening the app does. The
        // automatic syncs keep their 6 hours, and a ring that connects in between is still let go.
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T09:10"), night: cut))
        XCTAssertFalse(policy.isDue(pulled, now: t("2026-11-16T09:10")))
        XCTAssertEqual(policy.nextAutoSync(pulled, now: t("2026-11-16T09:10")), t("2026-11-16T13:40"))
        XCTAssertEqual(policy.whenRingConnects(pulled, now: t("2026-11-16T09:10"), canSync: true),
                       .letGo(armAgainAt: t("2026-11-16T13:40")))
        // The whole sync on opening the app counts as a sync, so the next automatic one moves 6 hours on.
        let first = synced(pulled, at: "2026-11-16T09:10", night: .whole, held: cut)
        XCTAssertEqual(policy.nextAutoSync(first, now: t("2026-11-16T09:20")), t("2026-11-16T15:10"))
        // The automatic sync at 13:40 reads the night again, and the ring is silent on the sleep request.
        // The night requests are extras of that sync (the engine's `SyncPlan.extraCommands`), so the
        // sync is complete, and the next automatic sync is 6 hours on, as after a sync that left the
        // night alone. The try is counted all the same.
        let silent = synced(pulled, at: "2026-11-16T13:40", night: .incomplete, held: cut)
        let plain = synced(pulled, at: "2026-11-16T13:40", night: .notAsked, held: cut)
        XCTAssertEqual(policy.nextAutoSync(silent, now: t("2026-11-16T13:50")), t("2026-11-16T19:40"))
        XCTAssertEqual(policy.nextAutoSync(plain, now: t("2026-11-16T13:50")), t("2026-11-16T19:40"))
        XCTAssertEqual(silent.nightRereads, 1)
        XCTAssertEqual(plain.nightRereads, 0)
        // When that automatic sync fails instead (its link drops, or its background time runs out), it
        // is tried again after 30 minutes, with the night read again or not.
        let dropped = synced(pulled, at: "2026-11-16T13:40", night: .incomplete, held: cut, outcome: .failed)
        let droppedPlain = synced(pulled, at: "2026-11-16T13:40", night: .notAsked, held: cut, outcome: .failed)
        XCTAssertEqual(policy.nextAutoSync(dropped, now: t("2026-11-16T13:50")), t("2026-11-16T14:10"))
        XCTAssertEqual(policy.nextAutoSync(droppedPlain, now: t("2026-11-16T13:50")), t("2026-11-16T14:10"))
        // That retry at 14:10 does not ask for the night again: the try at 13:40 is under 45 minutes old.
        XCTAssertFalse(policy.rereadsNight(dropped, now: t("2026-11-16T14:10"), night: cut))
        // A whole sync that opening the app started at 09:10, and that failed, gets no retry of its own:
        // the next automatic sync stays 6 hours after the pull, with the night read again or not. Its
        // try is counted, so the night requests are not added to any sync that starts within 45
        // minutes of it: opening the app at 09:40 does not ask for the night, opening it at 09:55
        // does, and so does the automatic sync.
        let openFailed = synced(pulled, at: "2026-11-16T09:10", night: .incomplete, held: cut, outcome: .failed)
        let openFailedPlain = synced(pulled, at: "2026-11-16T09:10", night: .notAsked, held: cut, outcome: .failed)
        XCTAssertEqual(policy.nextAutoSync(openFailed, now: t("2026-11-16T09:20")), t("2026-11-16T13:40"))
        XCTAssertEqual(policy.nextAutoSync(openFailedPlain, now: t("2026-11-16T09:20")), t("2026-11-16T13:40"))
        XCTAssertEqual(openFailed.nightRereads, 1)
        for time in ["2026-11-16T09:15", "2026-11-16T09:40", "2026-11-16T09:54"] {
            XCTAssertFalse(policy.rereadsNight(openFailed, now: t(time), night: cut), time)
            XCTAssertFalse(policy.opensForNight(openFailed, now: t(time), night: cut), time)
        }
        XCTAssertTrue(policy.opensForNight(openFailed, now: t("2026-11-16T09:55"), night: cut))
        XCTAssertTrue(policy.rereadsNight(openFailed, now: t("2026-11-16T13:40"), night: cut))
    }

    func testNothingIsReadAgainFromTenInTheEvening() {
        XCTAssertTrue(policy.rereadsNight(pulled, now: t("2026-11-16T21:59"), night: cut))
        for time in ["2026-11-16T22:00", "2026-11-16T23:30", "2026-11-16T23:59"] {
            XCTAssertFalse(policy.rereadsNight(pulled, now: t(time), night: cut), time)
            XCTAssertFalse(policy.rereadsNight(pulled, now: t(time), night: .missing), time)
            XCTAssertFalse(policy.opensForNight(pulled, now: t(time), night: cut), time)
        }
        // Wake time 05:00, pulled at 05:00. The whole sync at 18:00 left the night alone (the app could
        // not look at its data then), so no try has been made and no automatic sync is due before the
        // morning. Both a night that is missing and one that is stored and not yet known to be over
        // run a whole sync when the app is opened at 21:59, and from 22:00 on only the steps are read.
        let early = AutoSyncPolicy.forWake(5 * 60, calendar: cal())
        var log = PhoneSyncLog(lastGoodSync: t("2026-11-16T05:00"), lastFullSync: t("2026-11-16T05:00"),
                               lastAttempt: t("2026-11-16T05:00"), stepsReadAt: t("2026-11-16T05:00"),
                               yesterdaysStepsReadAt: t("2026-11-16T05:00"))
        log = synced(log, at: "2026-11-16T18:00", night: .notAsked)
        XCTAssertEqual(log.nightRereads, 0)
        XCTAssertFalse(early.isDue(log, now: t("2026-11-16T21:59")))
        for night in [NightOnPhone.missing, cut] {
            XCTAssertEqual(early.openSync(log, now: t("2026-11-16T21:59"), night: night), .sync, "\(night)")
            XCTAssertEqual(early.openSync(log, now: t("2026-11-16T22:00"), night: night), .stepsOnly, "\(night)")
            XCTAssertEqual(early.openSync(log, now: t("2026-11-16T23:30"), night: night), .stepsOnly, "\(night)")
        }
        // The steps-only reads leave the next morning's full pull at 05:00, and so does the latest whole
        // sync the rule can start (21:59).
        XCTAssertEqual(early.nextAutoSync(log, now: t("2026-11-16T23:30")), t("2026-11-17T05:00"))
        let late = synced(log, at: "2026-11-16T21:59", night: .whole)
        XCTAssertEqual(early.nextAutoSync(late, now: t("2026-11-16T22:30")), t("2026-11-17T05:00"))
        // A whole sync at 23:30 would have pushed that pull back to 05:30, which is why nothing starts
        // one for the night that late.
        let tooLate = synced(log, at: "2026-11-16T23:30", night: .notAsked)
        XCTAssertEqual(early.nextAutoSync(tooLate, now: t("2026-11-16T23:40")), t("2026-11-17T05:30"))
    }

    /// Opens the app every `step` minutes from `start` until the end of the day and does what the rules
    /// say. `ringNight` is what the phone holds once the night has been read again at a given time.
    /// Returns the times the night was read again, the times of the whole syncs, and the log at the end.
    private func aDayOfOpens(from start: String, every step: Int, holding held: NightOnPhone,
                             ringNight: (Date) -> NightOnPhone) -> (asked: [Date], wholeSyncs: [Date], log: PhoneSyncLog) {
        var log = pulled
        var night = held
        var asked: [Date] = []
        var wholeSyncs: [Date] = []
        var now = t(start)
        while now < t("2026-11-16T23:55") {
            switch policy.openSync(log, now: now, night: night) {
            case .sync:
                let again = policy.rereadsNight(log, now: now, night: night)
                let before = night
                if again {
                    asked.append(now)
                    night = ringNight(now)
                }
                wholeSyncs.append(now)
                log = log.recording(.complete, full: policy.scope(log, now: now) == .full, startedAt: now,
                                    heldBySystem: false, stepsRead: true, night: again ? .whole : .notAsked,
                                    nightEndBefore: before.end)
            case .stepsOnly:
                log = log.recording(.complete, full: false, startedAt: now, heldBySystem: false, stepsRead: true,
                                    stepsOnly: true)
            case .noSync:
                break
            }
            now = now.addingTimeInterval(TimeInterval(step * 60))
        }
        return (asked, wholeSyncs, log)
    }

    func testRejectedTravelClockStillCountsMissingNightRetries() {
        let full = t("2026-11-16T07:45")
        let due = RingClockPolicy(lastSetDay: "2026-11-16", lastSetOffset: -5 * 3600)
        XCTAssertTrue(due.shouldSet(full: true, today: "2026-11-16", offset: -6 * 3600))
        var log = PhoneSyncLog(lastGoodSync: full, lastFullSync: full)
        for (index, hour) in ["09:00", "09:45", "10:30"].enumerated() {
            let now = t("2026-11-16T" + hour)
            XCTAssertTrue(policy.rereadsNight(log, now: now, night: .missing))
            let isFull = policy.scope(log, now: now) == .full
            XCTAssertFalse(isFull)
            log = log.recording(.partial, full: isFull, startedAt: now, heldBySystem: false,
                                night: .init(planned: true, reachedRing: true, nightsRead: 0))
            XCTAssertEqual(log.nightRereads, index + 1)
            XCTAssertEqual(log.lastFullSync, full)
            XCTAssertFalse(policy.opensForNight(log, now: now.addingTimeInterval(300), night: .missing))
            XCTAssertFalse(policy.rereadsNight(log, now: now.addingTimeInterval(2699), night: .missing))
        }
        XCTAssertFalse(policy.rereadsNight(log, now: t("2026-11-16T11:15"), night: .missing))
    }

    func testADayWithNoNightCostsOneWholeSyncAndTwoRequestsInSyncsThatRunAnyway() {
        // The ring had no night for today at 07:40 (it was not worn), and it never gets one. The app
        // is opened every 10 minutes all day.
        let day = aDayOfOpens(from: "2026-11-16T07:50", every: 10, holding: .missing) { _ in .missing }
        // One whole sync on opening the app, at the first open at least 45 minutes after the pull. The
        // two tries that are left go with the automatic syncs, 6 hours apart, which run in any case. The
        // evening read at 22:30 (#116) asks for no night (none is asked from 22:00 on).
        XCTAssertEqual(day.asked, [t("2026-11-16T08:30"), t("2026-11-16T14:30"), t("2026-11-16T20:30")])
        XCTAssertEqual(day.wholeSyncs, day.asked + [t("2026-11-16T22:30")])
        XCTAssertEqual(day.log.nightRereads, 3)
    }

    func testADayOfOpeningTheAppAfterALieIn() {
        // Pulled at 07:40 with the night cut at 07:35; the person sleeps until 09:30 and then opens the
        // app every 20 minutes until the evening. From the first read on, the ring's night ends at 09:30.
        let day = aDayOfOpens(from: "2026-11-16T09:40", every: 20, holding: cut) { _ in .ended(t("2026-11-16T09:30")) }
        // The first open brings the whole night; one more read, an hour later, finds it unchanged.
        XCTAssertEqual(day.asked, [t("2026-11-16T09:40"), t("2026-11-16T10:40")])
        XCTAssertEqual(day.wholeSyncs, [t("2026-11-16T09:40"), t("2026-11-16T10:40"), t("2026-11-16T16:40"),
                                        t("2026-11-16T22:40")])
        XCTAssertEqual(day.log.lastFullSync, t("2026-11-16T07:40"))
    }

    func testADayOfOpeningTheAppAfterAnOrdinaryMorning() {
        // Up at 07:10, pulled at 07:40 with the whole night; the app is opened every 20 minutes all day.
        let night = NightOnPhone.ended(t("2026-11-16T07:10"))
        let day = aDayOfOpens(from: "2026-11-16T07:50", every: 20, holding: night) { _ in night }
        // One more read of the night, 50 minutes after the pull, and no other all day.
        XCTAssertEqual(day.asked, [t("2026-11-16T08:30")])
        XCTAssertEqual(day.wholeSyncs, [t("2026-11-16T08:30"), t("2026-11-16T14:30"), t("2026-11-16T20:30"),
                                        t("2026-11-16T22:30")])
        XCTAssertEqual(day.log.nightRereads, 1)
    }

    /// A day on which the app is never opened: only the automatic syncs run, when they are due (looked
    /// at every 5 minutes from 07:45), each recorded the way the app records it (`wholeSync`). `held` is
    /// the night the phone holds after the 07:40 pull, and `ringNight` what it holds once the night has
    /// been read again.
    private func aDayOfAutomaticSyncs(holding held: NightOnPhone, ringNight: NightOnPhone,
                                      nights: Int = 1) -> (asked: [Date], wholeSyncs: [Date], log: PhoneSyncLog) {
        var log = pulled
        var night = held
        var asked: [Date] = []
        var wholeSyncs: [Date] = []
        var now = t("2026-11-16T07:45")
        while now < t("2026-11-16T23:59") {
            if policy.isDue(log, now: now) {
                let sync = wholeSync(log, at: now, holding: night, nights: nights)
                if sync.again {
                    asked.append(now)
                    night = ringNight
                }
                wholeSyncs.append(now)
                log = sync.log
            }
            now = now.addingTimeInterval(300)
        }
        return (asked, wholeSyncs, log)
    }

    func testADayWithoutOpeningTheAppReadsTheNightAgainWithTheAutomaticSyncs() {
        // An ordinary morning (up at 07:10, pulled at 07:40): the 13:40 automatic sync reads the night
        // once more and finds it as it was, and the 19:40 one leaves it alone.
        let night = NightOnPhone.ended(t("2026-11-16T07:10"))
        let ordinary = aDayOfAutomaticSyncs(holding: night, ringNight: night)
        XCTAssertEqual(ordinary.asked, [t("2026-11-16T13:40")])
        // The evening read (#116) adds 22:30; it asks for no night.
        XCTAssertEqual(ordinary.wholeSyncs, [t("2026-11-16T13:40"), t("2026-11-16T19:40"), t("2026-11-16T22:30")])
        XCTAssertEqual(ordinary.log.nightRereads, 1)
        // A lie-in (the night cut at 07:35, in fact it ran to 09:30): the 13:40 sync brings the whole
        // night and the 19:40 one finds it unchanged. The same two syncs as on any day: only what they
        // ask for differs.
        let lieIn = aDayOfAutomaticSyncs(holding: cut, ringNight: .ended(t("2026-11-16T09:30")))
        XCTAssertEqual(lieIn.asked, [t("2026-11-16T13:40"), t("2026-11-16T19:40")])
        XCTAssertEqual(lieIn.wholeSyncs, ordinary.wholeSyncs)
        XCTAssertEqual(lieIn.log.nightRereads, 2)
        XCTAssertEqual(lieIn.log.nightEndBeforeReread, t("2026-11-16T09:30"))
        // No night at all, whether the ring's reply is empty or holds older nights only: both automatic
        // syncs ask, and nothing else runs.
        for nights in [0, 1] {
            let none = aDayOfAutomaticSyncs(holding: .missing, ringNight: .missing, nights: nights)
            XCTAssertEqual(none.asked, [t("2026-11-16T13:40"), t("2026-11-16T19:40")], "\(nights)")
            XCTAssertEqual(none.wholeSyncs, ordinary.wholeSyncs, "\(nights)")
            XCTAssertEqual(none.log.nightRereads, 2, "\(nights)")
            XCTAssertNil(none.log.nightEndBeforeReread, "\(nights)")
        }
        // Whatever the night did, the next automatic sync is the next morning's full pull, at the wake
        // time, and that pull starts the count again.
        for day in [ordinary, lieIn] {
            XCTAssertEqual(policy.nextAutoSync(day.log, now: t("2026-11-16T23:59")), t("2026-11-17T07:30"))
            let next = wholeSync(day.log, at: t("2026-11-17T07:30"), holding: .missing)
            XCTAssertTrue(next.full)
            XCTAssertFalse(next.again)
            XCTAssertEqual(next.log.nightRereads, 0)
            XCTAssertNil(next.log.nightTriedAt)
            XCTAssertNil(next.log.nightEndBeforeReread)
        }
    }

    func testAMorningAsTheAppRecordsIt() {
        // Yesterday's log, with yesterday's tries in it. 07:40: the first sync after the wake time is
        // the full pull. It reads the night itself, it is no try, and it starts the count again.
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T21:00"), lastFullSync: t("2026-11-15T07:40"),
                                   lastAttempt: t("2026-11-15T21:00"), nightRereads: 2,
                                   nightTriedAt: t("2026-11-15T14:00"), nightEndBeforeReread: t("2026-11-15T07:10"))
        let night = NightOnPhone.ended(t("2026-11-16T07:10"))
        let pull = wholeSync(evening, at: t("2026-11-16T07:40"), holding: .missing)
        XCTAssertTrue(pull.full)
        XCTAssertFalse(pull.again, "the full pull reads the night itself")
        XCTAssertEqual(pull.log.lastFullSync, t("2026-11-16T07:40"))
        XCTAssertEqual(pull.log.nightRereads, 0)
        XCTAssertNil(pull.log.nightTriedAt)
        XCTAssertNil(pull.log.nightEndBeforeReread)
        // 07:50: Sync now. Too soon after the pull, so a today-only sync that leaves the night alone:
        // no try, and nothing kept to compare with.
        let now = wholeSync(pull.log, at: t("2026-11-16T07:50"), holding: night)
        XCTAssertFalse(now.full)
        XCTAssertFalse(now.again)
        XCTAssertEqual(now.log.nightRereads, 0)
        XCTAssertNil(now.log.nightTriedAt)
        XCTAssertNil(now.log.nightEndBeforeReread)
        XCTAssertEqual(now.log.lastGoodSync, t("2026-11-16T07:50"))
        // 08:24: opening the app reads the steps and no more. At 08:25, 45 minutes after the pull, it
        // runs the whole sync that reads the night once more.
        XCTAssertEqual(policy.openSync(now.log, now: t("2026-11-16T08:24"), night: night), .stepsOnly)
        XCTAssertEqual(policy.openSync(now.log, now: t("2026-11-16T08:25"), night: night), .sync)
        let again = wholeSync(now.log, at: t("2026-11-16T08:25"), holding: night)
        XCTAssertFalse(again.full)
        XCTAssertTrue(again.again)
        XCTAssertEqual(again.log.nightRereads, 1)
        XCTAssertEqual(again.log.nightTriedAt, t("2026-11-16T08:25"))
        XCTAssertEqual(again.log.nightEndBeforeReread, t("2026-11-16T07:10"))
        XCTAssertEqual(again.log.lastFullSync, t("2026-11-16T07:40"))
        // The night came back as it was, so nothing reads it again that day.
        XCTAssertEqual(policy.openSync(again.log, now: t("2026-11-16T09:10"), night: night), .stepsOnly)
        XCTAssertFalse(wholeSync(again.log, at: t("2026-11-16T14:25"), holding: night).again)
        // Had the ring not been found at 08:25, that sync would have been no try, and the next open
        // (5 minutes on at the earliest) would look for the ring again.
        let unreached = wholeSync(now.log, at: t("2026-11-16T08:25"), holding: night, outcome: .failed,
                                  reachedRing: false)
        XCTAssertEqual(unreached.log.nightRereads, 0)
        XCTAssertNil(unreached.log.nightTriedAt)
        XCTAssertEqual(policy.openSync(unreached.log, now: t("2026-11-16T08:27"), night: night), .noSync)
        XCTAssertEqual(policy.openSync(unreached.log, now: t("2026-11-16T08:31"), night: night), .sync)
        // Had the app not been able to look at its data at 08:25, the whole sync would have left the
        // night alone, and the next whole sync would read it.
        let blind = wholeSync(now.log, at: t("2026-11-16T08:25"), holding: .unknown)
        XCTAssertFalse(blind.again)
        XCTAssertEqual(blind.log.nightRereads, 0)
        XCTAssertTrue(wholeSync(blind.log, at: t("2026-11-16T08:40"), holding: night).again)
    }

    func testOpeningTheAppAndTheSyncItStartsGoByTheSameNight() {
        // The app keeps a copy of the stored night for opening the app, and every whole sync looks at
        // the stored night for itself before it decides. Were the copy left behind, the two could
        // disagree. A lie-in: the 13:40 automatic sync brings the whole night (to 09:30), and Sync now
        // at 15:00 reads it once more and finds it unchanged.
        let whole = NightOnPhone.ended(t("2026-11-16T09:30"))
        let first = wholeSync(pulled, at: t("2026-11-16T13:40"), holding: cut)
        let second = wholeSync(first.log, at: t("2026-11-16T15:00"), holding: whole)
        XCTAssertTrue(first.again)
        XCTAssertTrue(second.again)
        XCTAssertEqual(second.log.nightRereads, 2)
        XCTAssertEqual(second.log.nightEndBeforeReread, t("2026-11-16T09:30"))
        // With a copy that still held the night as cut at 07:35, opening the app would ask for a whole
        // sync. That sync looks for itself, finds the night as it was, reads nothing and counts no try...
        XCTAssertEqual(policy.openSync(second.log, now: t("2026-11-16T16:00"), night: cut), .sync)
        let unneeded = wholeSync(second.log, at: t("2026-11-16T16:00"), holding: whole)
        XCTAssertFalse(unneeded.again)
        XCTAssertEqual(unneeded.log.nightRereads, 2)
        XCTAssertEqual(unneeded.log.nightTriedAt, t("2026-11-16T15:00"))
        // ...so with the old copy the next open would ask again, and so on at every open all afternoon.
        XCTAssertEqual(policy.openSync(unneeded.log, now: t("2026-11-16T16:05"), night: cut), .sync)
        // That is why the sync hands what it saw to the copy (`RingSyncModel.runSync`): with the night
        // the sync looked at, opening the app asks for nothing more...
        XCTAssertEqual(policy.openSync(unneeded.log, now: t("2026-11-16T16:05"), night: whole), .noSync)
        XCTAssertEqual(policy.openSync(unneeded.log, now: t("2026-11-16T16:40"), night: whole), .stepsOnly)
        // ...and when the sync could not look, the copy is unknown, which never asks for the night.
        XCTAssertEqual(policy.openSync(unneeded.log, now: t("2026-11-16T16:05"), night: .unknown), .noSync)
        XCTAssertEqual(policy.openSync(unneeded.log, now: t("2026-11-16T16:40"), night: .unknown), .stepsOnly)
    }

    func testOnlyAfterTodaysFullPull() {
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T21:00"), lastFullSync: t("2026-11-15T07:40"),
                                   lastAttempt: t("2026-11-15T21:00"))
        // Before the wake time there is no full pull of today's yet (one from before the wake time does
        // not count, see below), so nothing is read again. The rule's own check that it is past the
        // wake time can never decide by itself: a full pull at or after the wake time, and the 45
        // minutes after it, already put the time past it.
        for time in ["2026-11-16T00:30", "2026-11-16T06:00", "2026-11-16T07:29"] {
            XCTAssertFalse(policy.rereadsNight(evening, now: t(time), night: .missing), time)
            XCTAssertFalse(policy.rereadsNight(evening, now: t(time), night: .ended(t("2026-11-16T05:50"))), time)
        }
        // After the wake time without today's pull, the full pull itself reads the night.
        XCTAssertEqual(policy.scope(evening, now: t("2026-11-16T08:00")), .full)
        XCTAssertFalse(policy.rereadsNight(evening, now: t("2026-11-16T08:00"), night: .missing))
        XCTAssertEqual(policy.openSync(evening, now: t("2026-11-16T08:00"), night: .missing), .sync)
        // A full pull at 06:00 is before the wake time: the morning's pull comes again after 07:30.
        let early = PhoneSyncLog(lastGoodSync: t("2026-11-16T06:00"), lastFullSync: t("2026-11-16T06:00"),
                                 lastAttempt: t("2026-11-16T06:00"))
        XCTAssertEqual(policy.scope(early, now: t("2026-11-16T08:00")), .full)
        XCTAssertFalse(policy.rereadsNight(early, now: t("2026-11-16T08:00"), night: .ended(t("2026-11-16T05:50"))))
        // A phone that never synced has nothing to read again.
        XCTAssertFalse(policy.rereadsNight(PhoneSyncLog(), now: t("2026-11-16T09:00"), night: .missing))
        // The next day, yesterday's pull does not count.
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-17T08:00"), night: .missing))
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-17T03:00"), night: .missing))
    }

    func testWhatTheAppCannotSeeItLeavesAlone() {
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T09:10"), night: .unknown))
        XCTAssertFalse(policy.opensForNight(pulled, now: t("2026-11-16T09:10"), night: .unknown))
        XCTAssertEqual(policy.openSync(pulled, now: t("2026-11-16T09:10"), night: .unknown), .stepsOnly)
        // A night that ended on another day (an old look at the data) is not today's night.
        XCTAssertFalse(policy.rereadsNight(pulled, now: t("2026-11-16T09:10"), night: .ended(t("2026-11-15T07:35"))))
        XCTAssertNil(NightOnPhone.unknown.end)
        XCTAssertNil(NightOnPhone.missing.end)
        XCTAssertEqual(cut.end, t("2026-11-16T07:35"))
    }

    func testWhatCountsAsATry() {
        typealias Reply = PhoneSyncLog.NightReply
        // Nights came back: a read.
        XCTAssertEqual(Reply(planned: true, reachedRing: true, nightsRead: 2), .whole)
        // The sync set out to read the night and reached the ring, and no nights came of it: the link
        // dropped before or during that request, the reply timed out or was corrupt, or it was empty.
        XCTAssertEqual(Reply(planned: true, reachedRing: true, nightsRead: 0), .incomplete)
        // The ring was not found: nothing was sent, so it is no try.
        XCTAssertEqual(Reply(planned: true, reachedRing: false, nightsRead: 0), .notAsked)
        // A sync that was not meant to read the night.
        XCTAssertEqual(Reply(planned: false, reachedRing: true, nightsRead: 0), .notAsked)
        XCTAssertEqual(Reply(planned: false, reachedRing: false, nightsRead: 0), .notAsked)
    }

    func testATryThatFailsCountsAndTheNextOneWaits() {
        // 09:10: the sleep request timed out; the rest of the sync came in, so the sync is complete
        // (the night requests are extras of it).
        let failed = synced(pulled, at: "2026-11-16T09:10", night: .incomplete, held: cut)
        XCTAssertEqual(failed.nightRereads, 1)
        XCTAssertEqual(failed.nightTriedAt, t("2026-11-16T09:10"))
        XCTAssertNil(failed.nightEndBeforeReread, "no nights came back, so there is nothing to compare with")
        // The next try waits 45 minutes like any other; until then opening the app reads nothing, or
        // only the steps once they are 30 minutes old.
        XCTAssertEqual(policy.openSync(failed, now: t("2026-11-16T09:12"), night: cut), .noSync)
        XCTAssertEqual(policy.openSync(failed, now: t("2026-11-16T09:15"), night: cut), .noSync)
        XCTAssertFalse(policy.rereadsNight(failed, now: t("2026-11-16T09:54"), night: cut))
        XCTAssertEqual(policy.openSync(failed, now: t("2026-11-16T09:54"), night: cut), .stepsOnly)
        XCTAssertEqual(policy.openSync(failed, now: t("2026-11-16T09:55"), night: cut), .sync)
        // Three tries are the most, so a ring that never answers that request is not asked all day.
        var log = failed
        for time in ["2026-11-16T09:55", "2026-11-16T10:40"] {
            XCTAssertTrue(policy.rereadsNight(log, now: t(time), night: cut), time)
            log = synced(log, at: time, night: .incomplete, held: cut)
        }
        XCTAssertEqual(log.nightRereads, 3)
        for time in ["2026-11-16T11:30", "2026-11-16T15:00", "2026-11-16T21:00"] {
            XCTAssertFalse(policy.rereadsNight(log, now: t(time), night: cut), time)
        }
        XCTAssertEqual(policy.openSync(log, now: t("2026-11-16T11:30"), night: cut), .stepsOnly)
        // A sync that reached the ring and dropped before the sleep request is a try too: the next open
        // reads the steps (they did not come in), not the whole sync again.
        let dropped = synced(pulled, at: "2026-11-16T09:10", night: .incomplete, held: cut, outcome: .failed)
        XCTAssertEqual(dropped.nightRereads, 1)
        XCTAssertEqual(dropped.lastGoodSync, t("2026-11-16T07:40"))
        XCTAssertEqual(policy.openSync(dropped, now: t("2026-11-16T09:15"), night: cut), .stepsOnly)
        XCTAssertEqual(policy.openSync(dropped, now: t("2026-11-16T09:55"), night: cut), .sync)
        // A sync that never reached the ring is no try: opening the app looks for the ring again, at
        // most every 5 minutes, as it did for the steps before.
        let unreached = synced(pulled, at: "2026-11-16T09:10", night: .notAsked, held: cut, outcome: .failed)
        XCTAssertEqual(unreached.nightRereads, 0)
        XCTAssertNil(unreached.nightTriedAt)
        XCTAssertEqual(policy.openSync(unreached, now: t("2026-11-16T09:12"), night: cut), .noSync)
        XCTAssertEqual(policy.openSync(unreached, now: t("2026-11-16T09:15"), night: cut), .sync)
        // A sync cut off right after the sleep reply was stored still read the night.
        let cutOff = synced(pulled, at: "2026-11-16T09:10", night: .whole, held: cut, outcome: .failed)
        XCTAssertEqual(cutOff.nightTriedAt, t("2026-11-16T09:10"))
        XCTAssertEqual(cutOff.nightRereads, 1)
        XCTAssertEqual(cutOff.nightEndBeforeReread, t("2026-11-16T07:35"))
        XCTAssertEqual(cutOff.lastGoodSync, t("2026-11-16T07:40"))
        // A failed try after a read keeps what that read was compared with (here another request of
        // that sync failed too, so the sync was partial; it counts the same).
        let read = synced(pulled, at: "2026-11-16T09:10", night: .whole, held: cut)
        let then = synced(read, at: "2026-11-16T09:55", night: .incomplete, held: .ended(t("2026-11-16T09:02")),
                          outcome: .partial)
        XCTAssertEqual(then.nightEndBeforeReread, t("2026-11-16T07:35"))
        XCTAssertEqual(then.nightTriedAt, t("2026-11-16T09:55"))
        XCTAssertEqual(then.nightRereads, 2)
    }

    func testALinkThatKeepsDroppingHalfwayIsTriedThreeTimesNotAllMorning() {
        // Every whole sync reaches the ring and drops before the sleep request (the steps came first and
        // are kept). The app is opened every 5 minutes from 09:10 until the automatic sync is due.
        var log = pulled
        var wholeSyncs: [Date] = []
        var now = t("2026-11-16T09:10")
        while now < t("2026-11-16T13:40") {
            switch policy.openSync(log, now: now, night: cut) {
            case .sync:
                wholeSyncs.append(now)
                let planned = policy.rereadsNight(log, now: now, night: cut)
                log = log.recording(.failed, full: false, startedAt: now, heldBySystem: false, stepsRead: true,
                                    night: PhoneSyncLog.NightReply(planned: planned, reachedRing: true, nightsRead: 0),
                                    nightEndBefore: cut.end)
            case .stepsOnly:
                log = log.recording(.complete, full: false, startedAt: now, heldBySystem: false, stepsRead: true,
                                    stepsOnly: true)
            case .noSync:
                break
            }
            now = now.addingTimeInterval(300)
        }
        XCTAssertEqual(wholeSyncs, [t("2026-11-16T09:10"), t("2026-11-16T09:55"), t("2026-11-16T10:40")])
        XCTAssertEqual(log.nightRereads, 3)
    }

    func testTheMorningStartsAgainWithTheNextFullPull() {
        var log = pulled
        for time in ["2026-11-16T08:30", "2026-11-16T09:20", "2026-11-16T10:10"] {
            log = synced(log, at: time, night: .whole, held: cut)
        }
        XCTAssertEqual(log.nightRereads, 3)
        XCTAssertEqual(log.nightTriedAt, t("2026-11-16T10:10"))
        XCTAssertEqual(log.nightEndBeforeReread, t("2026-11-16T07:35"))
        let next = log.recording(.complete, full: true, startedAt: t("2026-11-17T07:35"), heldBySystem: false,
                                 stepsRead: true, yesterdaysStepsRead: true, night: .whole,
                                 nightEndBefore: t("2026-11-16T07:35"))
        XCTAssertEqual(next.nightRereads, 0)
        XCTAssertNil(next.nightTriedAt)
        XCTAssertNil(next.nightEndBeforeReread, "a full pull is not compared with: the night is read once more")
        XCTAssertEqual(next.lastFullSync, t("2026-11-17T07:35"))
        XCTAssertFalse(policy.rereadsNight(next, now: t("2026-11-17T08:19"), night: .missing))
        XCTAssertTrue(policy.rereadsNight(next, now: t("2026-11-17T08:20"), night: .missing))
        XCTAssertTrue(policy.rereadsNight(next, now: t("2026-11-17T08:20"), night: .ended(t("2026-11-17T07:05"))))
        // A full pull that came in only partly is not a try and changes none of the three; the next
        // sync is the full pull again, which reads the night anyway.
        let partial = log.recording(.partial, full: true, startedAt: t("2026-11-17T07:35"), heldBySystem: false,
                                    night: .whole, nightEndBefore: t("2026-11-16T07:35"))
        XCTAssertEqual(partial.nightRereads, 3)
        XCTAssertEqual(partial.nightTriedAt, t("2026-11-16T10:10"))
        XCTAssertEqual(partial.nightEndBeforeReread, t("2026-11-16T07:35"))
        XCTAssertEqual(policy.scope(partial, now: t("2026-11-17T07:45")), .full)
        XCTAssertFalse(policy.rereadsNight(partial, now: t("2026-11-17T08:30"), night: .missing))
        // A second complete full pull on the same day (the wake time was moved later) starts again too,
        // so the three tries are counted from each full pull, not by the calendar day.
        let confirmed = synced(pulled, at: "2026-11-16T08:30", night: .whole, held: cut)
        XCTAssertFalse(policy.rereadsNight(confirmed, now: t("2026-11-16T12:00"), night: cut))
        let later = AutoSyncPolicy.forWake(9 * 60, calendar: cal())
        let again = confirmed.recording(.complete, full: true, startedAt: t("2026-11-16T09:05"), heldBySystem: false,
                                        stepsRead: true, night: .whole, nightEndBefore: cut.end)
        XCTAssertEqual(again.nightRereads, 0)
        XCTAssertFalse(later.rereadsNight(again, now: t("2026-11-16T09:49"), night: cut))
        XCTAssertTrue(later.rereadsNight(again, now: t("2026-11-16T09:50"), night: cut))
    }

    func testAStepsOnlySyncNeverTouchesTheNight() {
        let steps = pulled.recording(.complete, full: false, startedAt: t("2026-11-16T09:00"), heldBySystem: false,
                                     stepsRead: true, stepsOnly: true, night: .whole, nightEndBefore: cut.end)
        XCTAssertEqual(steps.nightRereads, 0)
        XCTAssertNil(steps.nightTriedAt)
        XCTAssertNil(steps.nightEndBeforeReread)
        // And a whole sync that did not try to read the night leaves all three as they were.
        let read = synced(pulled, at: "2026-11-16T08:30", night: .whole, held: cut)
        let plain = synced(read, at: "2026-11-16T14:30", night: .notAsked, held: .ended(t("2026-11-16T09:02")))
        XCTAssertEqual(plain.nightRereads, 1)
        XCTAssertEqual(plain.nightTriedAt, t("2026-11-16T08:30"))
        XCTAssertEqual(plain.nightEndBeforeReread, t("2026-11-16T07:35"))
    }

    func testANightThatChangedSomeOtherWayIsReadOnceMore() {
        // 08:30: read again, unchanged, so the night counts as over. Later the stored night ends at
        // another time (history brought in from the Mac, say): it is no longer the night that read
        // left alone, so the next whole sync reads it once more.
        let confirmed = synced(pulled, at: "2026-11-16T08:30", night: .whole, held: cut)
        XCTAssertFalse(policy.rereadsNight(confirmed, now: t("2026-11-16T12:00"), night: cut))
        XCTAssertTrue(policy.rereadsNight(confirmed, now: t("2026-11-16T12:00"), night: .ended(t("2026-11-16T08:10"))))
        // A night that went missing is asked for again as well, in a sync that runs anyway.
        XCTAssertTrue(policy.rereadsNight(confirmed, now: t("2026-11-16T12:00"), night: .missing))
        XCTAssertFalse(policy.opensForNight(confirmed, now: t("2026-11-16T12:00"), night: .missing))
    }

    func testALogFromBeforeTheNightWasRecordedUsesTheFullPull() throws {
        // An earlier build's log has none of the three: the gap counts from the full pull.
        let old = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:40"), lastFullSync: t("2026-11-16T07:40"),
                               lastAttempt: t("2026-11-16T07:40"))
        XCTAssertEqual(old.nightRereads, 0)
        XCTAssertNil(old.nightTriedAt)
        XCTAssertNil(old.nightEndBeforeReread)
        XCTAssertFalse(policy.rereadsNight(old, now: t("2026-11-16T08:24"), night: cut))
        XCTAssertTrue(policy.rereadsNight(old, now: t("2026-11-16T08:25"), night: cut))
        // A try from before today's full pull does not count either.
        var stale = old
        stale.nightTriedAt = t("2026-11-15T10:00")
        XCTAssertFalse(policy.rereadsNight(stale, now: t("2026-11-16T08:24"), night: cut))
        XCTAssertTrue(policy.rereadsNight(stale, now: t("2026-11-16T08:25"), night: cut))
        // All three are kept as JSON, and a log without them still reads.
        let kept = synced(pulled, at: "2026-11-16T09:10", night: .whole, held: cut)
        XCTAssertEqual(kept.nightEndBeforeReread, t("2026-11-16T07:35"))
        XCTAssertEqual(try JSONDecoder().decode(PhoneSyncLog.self, from: try JSONEncoder().encode(kept)), kept)
        let before = #"{"lastGoodSync":785000000,"lastFullSync":785000000,"lastAttemptFailed":false}"#
        let read = try JSONDecoder().decode(PhoneSyncLog.self, from: Data(before.utf8))
        XCTAssertEqual(read.nightRereads, 0)
        XCTAssertNil(read.nightTriedAt)
        XCTAssertNil(read.nightEndBeforeReread)
        // A damaged count never goes below zero.
        let odd = try JSONDecoder().decode(PhoneSyncLog.self, from: Data(#"{"nightRereads":-4}"#.utf8))
        XCTAssertEqual(odd.nightRereads, 0)
    }

    func testAnotherWakeTime() {
        // Wake time 09:00: pulled at 09:05, the night ended at 08:50. Opening the app at 09:50 reads it
        // again.
        let late = AutoSyncPolicy.forWake(9 * 60, calendar: cal())
        let log = PhoneSyncLog(lastGoodSync: t("2026-11-16T09:05"), lastFullSync: t("2026-11-16T09:05"),
                               lastAttempt: t("2026-11-16T09:05"), stepsReadAt: t("2026-11-16T09:05"))
        XCTAssertEqual(late.openSync(log, now: t("2026-11-16T09:49"), night: .ended(t("2026-11-16T08:50"))), .stepsOnly)
        XCTAssertEqual(late.openSync(log, now: t("2026-11-16T09:50"), night: .ended(t("2026-11-16T08:50"))), .sync)
        // A pull at 07:40 is before a 09:00 wake time: nothing is read again, the 09:00 pull reads it.
        XCTAssertFalse(late.rereadsNight(pulled, now: t("2026-11-16T08:30"), night: .missing))
        XCTAssertFalse(late.rereadsNight(pulled, now: t("2026-11-16T09:30"), night: .missing))
        XCTAssertEqual(late.scope(pulled, now: t("2026-11-16T09:30")), .full)
    }

    func testTheReminderAndWhetherLastNightIsInAreAsBefore() {
        // The early pull still counts as last night being in, so that day has no 08:30 reminder.
        XCTAssertTrue(policy.lastNightSynced(pulled, now: t("2026-11-16T08:00"), nightEnd: cut.end))
        XCTAssertEqual(policy.reminderDates(pulled, now: t("2026-11-16T08:00"), nightEnd: cut.end).first,
                       t("2026-11-17T08:30"))
    }

    func testAnotherRingPairedToThisPhoneHoldsItBackToo() {
        let held = pulled.recording(.failed, full: false, startedAt: t("2026-11-16T08:00"), heldBySystem: true)
        XCTAssertTrue(policy.rereadsNight(held, now: t("2026-11-16T09:10"), night: cut))
        XCTAssertEqual(policy.openSync(held, now: t("2026-11-16T09:10"), night: cut), .noSync)
    }
}

/// The yesterday's-tail rule: a today-only sync whose last read of steps was on an earlier calendar day
/// also reads yesterday's steps (activity, days_ago 1). Sync now and on-open syncs use the same rule.
final class YesterdaysTailTests: XCTestCase {
    let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T19:35"), lastFullSync: t("2026-11-15T07:35"),
                               lastAttempt: t("2026-11-15T19:35"), stepsReadAt: t("2026-11-15T19:35"))

    func testASyncAfterMidnightAlsoReadsYesterdaysSteps() {
        XCTAssertEqual(policy.scope(evening, now: t("2026-11-15T22:00")), .todayOnly)
        XCTAssertEqual(policy.scope(evening, now: t("2026-11-16T00:20")), .todayAndYesterday)
        XCTAssertEqual(policy.scope(evening, now: t("2026-11-16T06:00")), .todayAndYesterday)
        // After 07:30 the morning's full pull reads the whole week anyway.
        XCTAssertEqual(policy.scope(evening, now: t("2026-11-16T07:31")), .full)
    }

    func testOnceTodaysStepsAreReadItIsTodayOnlyAgain() {
        let early = evening.recording(.complete, full: false, startedAt: t("2026-11-16T06:00"), heldBySystem: false,
                                      stepsRead: true, yesterdaysStepsRead: true)
        XCTAssertEqual(policy.scope(early, now: t("2026-11-16T06:40")), .todayOnly)
        XCTAssertEqual(policy.scope(early, now: t("2026-11-16T07:31")), .full)
        // If that sync's steps request failed, the next one still reads yesterday's steps.
        let missed = evening.recording(.partial, full: false, startedAt: t("2026-11-16T06:00"), heldBySystem: false,
                                       stepsRead: false)
        XCTAssertEqual(policy.scope(missed, now: t("2026-11-16T06:40")), .todayAndYesterday)
    }

    func testWhenOnlyYesterdaysRequestFailsTheNextSyncAsksAgain() {
        // At 00:20 today's steps came in but yesterday's request (days_ago 1) timed out. Today's steps
        // are as of 00:20, yet the 00:40 sync still reads yesterday's, until one gets them.
        let first = evening.recording(.partial, full: false, startedAt: t("2026-11-16T00:20"), heldBySystem: false,
                                      stepsRead: true, yesterdaysStepsRead: false)
        XCTAssertEqual(first.stepsReadAt, t("2026-11-16T00:20"))
        XCTAssertNil(first.yesterdaysStepsReadAt)
        XCTAssertEqual(policy.scope(first, now: t("2026-11-16T00:40")), .todayAndYesterday)
        XCTAssertTrue(policy.readsYesterdaysSteps(first, now: t("2026-11-16T00:40")))
        let second = first.recording(.complete, full: false, startedAt: t("2026-11-16T00:40"), heldBySystem: false,
                                     stepsRead: true, yesterdaysStepsRead: true)
        XCTAssertEqual(second.yesterdaysStepsReadAt, t("2026-11-16T00:40"))
        XCTAssertEqual(policy.scope(second, now: t("2026-11-16T01:00")), .todayOnly)
        // A steps-only sync follows the same rule.
        let stepsOnly = first.recording(.complete, full: false, startedAt: t("2026-11-16T00:40"), heldBySystem: false,
                                        stepsRead: true, yesterdaysStepsRead: true, stepsOnly: true)
        XCTAssertFalse(policy.readsYesterdaysSteps(stepsOnly, now: t("2026-11-16T01:00")))
        // The next day it starts again.
        XCTAssertTrue(policy.readsYesterdaysSteps(second, now: t("2026-11-17T00:05")))
    }

    func testTheMorningFullPullReadsYesterdaysStepsForTheDay() {
        let pulled = evening.recording(.complete, full: true, startedAt: t("2026-11-16T07:35"), heldBySystem: false,
                                       stepsRead: true, yesterdaysStepsRead: true)
        XCTAssertFalse(policy.readsYesterdaysSteps(pulled, now: t("2026-11-16T12:00")))
        // A complete full pull counts even in a log without the yesterday time.
        let older = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:35"), lastFullSync: t("2026-11-16T07:35"))
        XCTAssertFalse(policy.readsYesterdaysSteps(older, now: t("2026-11-16T12:00")))
        XCTAssertEqual(policy.scope(older, now: t("2026-11-16T12:00")), .todayOnly)
    }

    func testALogFromBeforeTheStepsTimesReadsYesterdaysStepsUntilTheyAreRead() {
        let old = PhoneSyncLog(lastGoodSync: t("2026-11-15T19:35"), lastFullSync: t("2026-11-15T07:35"))
        XCTAssertEqual(policy.scope(old, now: t("2026-11-16T02:00")), .todayAndYesterday)
        // An earlier build's 01:00 sync read today only: yesterday's evening is still to read.
        let sameDay = PhoneSyncLog(lastGoodSync: t("2026-11-16T01:00"), lastFullSync: t("2026-11-15T07:35"))
        XCTAssertEqual(policy.scope(sameDay, now: t("2026-11-16T02:00")), .todayAndYesterday)
        // A complete full pull since midnight read them.
        let fullToday = PhoneSyncLog(lastGoodSync: t("2026-11-16T01:00"), lastFullSync: t("2026-11-16T01:00"))
        XCTAssertEqual(policy.scope(fullToday, now: t("2026-11-16T02:00")), .todayOnly)
        // Never synced: the full pull.
        XCTAssertEqual(policy.scope(PhoneSyncLog(), now: t("2026-11-16T02:00")), .full)
    }

    func testTheRuleFollowsTheLocalCalendarDay() {
        // 23:50 and 00:10 are 20 minutes apart but on two days.
        let late = PhoneSyncLog(lastGoodSync: t("2026-11-16T23:50"), lastFullSync: t("2026-11-16T07:35"),
                                stepsReadAt: t("2026-11-16T23:50"))
        XCTAssertEqual(policy.scope(late, now: t("2026-11-16T23:55")), .todayOnly)
        XCTAssertEqual(policy.scope(late, now: t("2026-11-17T00:10")), .todayAndYesterday)
    }
}

final class MorningReminderTests: XCTestCase {
    func testSevenDatedRemindersAt0830() {
        let dates = policy.reminderDates(PhoneSyncLog(), now: t("2026-11-16T06:00"))
        XCTAssertEqual(dates.count, 7)
        XCTAssertEqual(dates.first, t("2026-11-16T08:30"))
        XCTAssertEqual(dates.last, t("2026-11-22T08:30"))
        XCTAssertEqual(dates.map(policy.reminderID),
                       (16...22).map { "morning-2026-11-\($0)" })
    }

    func testTodaysReminderOnlyIfLastNightIsNotSynced() {
        let synced = PhoneSyncLog(lastGoodSync: t("2026-11-16T07:42"), lastFullSync: t("2026-11-16T07:42"))
        let dates = policy.reminderDates(synced, now: t("2026-11-16T07:45"))
        XCTAssertEqual(dates.first, t("2026-11-17T08:30"))
        XCTAssertEqual(dates.count, 6)
        let notSynced = PhoneSyncLog(lastGoodSync: t("2026-11-15T21:00"), lastFullSync: t("2026-11-15T08:00"))
        XCTAssertEqual(policy.reminderDates(notSynced, now: t("2026-11-16T07:45")).first, t("2026-11-16T08:30"))
    }

    func testAPastReminderTimeIsLeftOut() {
        let dates = policy.reminderDates(PhoneSyncLog(), now: t("2026-11-16T08:30"))
        XCTAssertEqual(dates.first, t("2026-11-17T08:30"))
        XCTAssertEqual(dates.count, 6)
    }

    func testTheReminderIsGeneric() {
        XCTAssertEqual(MorningReminder.body, "Tap to load last night")
        for word in ["diagnos", "disease", "illness", "treat", "symptom", "medical"] {
            XCTAssertFalse(MorningReminder.body.lowercased().contains(word))
        }
    }
}

final class TodaySourceTests: XCTestCase {
    let now = t("2026-11-16T09:00")

    func testANewerHistoryShowsNoSourceAtAll() {
        // Every source, with and without the problem.
        for source in [TodaySource.ring, .none] {
            XCTAssertEqual(TodaySource.shown(source, problem: .dataFromNewerVersion), .none, "\(source)")
            XCTAssertEqual(TodaySource.shown(source, problem: nil), source, "\(source)")
            XCTAssertEqual(TodaySource.shown(source, problem: .cannotOpenData), source, "\(source)")
            XCTAssertEqual(TodaySource.shown(source, problem: .notFound), source, "\(source)")
        }
    }

    func testBlockedHistoryTurnsOffSyncAndBackup() {
        XCTAssertFalse(StoreAvailability.canSync(.dataFromNewerVersion))
        XCTAssertTrue(StoreAvailability.canSync(.cannotOpenData))   // a sync opens the history again first
        XCTAssertTrue(StoreAvailability.canSync(nil))
        XCTAssertTrue(StoreAvailability.canSync(.notFound))
        XCTAssertFalse(StoreAvailability.canBackUp(.dataFromNewerVersion))
        XCTAssertFalse(StoreAvailability.canBackUp(.cannotOpenData))
        XCTAssertTrue(StoreAvailability.canBackUp(nil))
        XCTAssertTrue(StoreAvailability.canBackUp(.partial))
        XCTAssertEqual(StoreAvailability.backupBlockedLine(.dataFromNewerVersion), RingWording.text(for: .dataFromNewerVersion))
        XCTAssertEqual(StoreAvailability.backupBlockedLine(nil), RingWording.cannotOpenData)
        XCTAssertTrue(StoreAvailability.backupBlockedLine(.dataFromNewerVersion).contains("newer version"))
    }

    func testTheSourceLine() {
        XCTAssertEqual(RingWording.fromRing(syncedAt: t("2026-11-16T07:42"), timeZone: tz), "From your ring · 07:42")
        XCTAssertEqual(WallClock.isoMinute(t("2026-11-16T07:42"), timeZone: tz), "2026-11-16T07:42")
        XCTAssertEqual(RingWording.lastSynced(t("2026-11-16T07:42"), battery: 76, now: now, calendar: cal()),
                       "Last synced 07:42 · ring 76%")
        XCTAssertEqual(RingWording.lastSynced(t("2026-11-15T21:10"), battery: nil, now: now, calendar: cal()),
                       "Last synced yesterday 21:10")
        XCTAssertEqual(RingWording.lastSynced(t("2026-11-14T08:01"), battery: nil, now: now, calendar: cal(),
                                              locale: Locale(identifier: "en_GB")),
                       "Last synced 14 Nov 08:01")
        XCTAssertEqual(RingWording.lastSynced(t("2026-11-14T08:01"), battery: nil, now: now, calendar: cal(),
                                              locale: Locale(identifier: "en_US")),
                       "Last synced Nov 14 08:01")
        var islamic = Calendar(identifier: .islamicCivil)
        islamic.timeZone = tz
        XCTAssertEqual(RingWording.lastSynced(t("2026-11-14T08:01"), battery: nil, now: now, calendar: islamic,
                                              locale: Locale(identifier: "en_GB")),
                       "Last synced 14 Nov 08:01")
        XCTAssertEqual(RingWording.lastSynced(nil, battery: nil, now: now, calendar: cal()),
                       "Not synced from this phone yet")
    }

    func testASummaryBuiltOnThePhone() throws {
        let day = TodaySummary.Day(date: "2026-11-16", sleep: 82, readiness: 77, activity: nil, calibrating: false,
                                   steps: 4321, asleepMinutes: 412, sleepWindow: ["2026-11-15T23:10", "2026-11-16T06:52"],
                                   insights: .init(sleep: "s", readiness: "r", activity: nil))
        let note = TodaySummary.Note(day: "2026-11-16", text: "A plain note.", author: TodaySummary.Note.phoneAuthor,
                                     newerData: false)
        let s = TodaySummary(generatedAt: "2026-11-16T07:42", day: "2026-11-16", lastSync: "2026-11-16T07:42",
                             battery: .init(percent: 76, label: "76%"), note: note, days: [day])
        XCTAssertEqual(s.kind, "ring-diary-today")
        XCTAssertEqual(s.schema, TodaySummary.supportedSchema)
        XCTAssertEqual(s.latest, day)
        XCTAssertEqual(Wording.noteAuthor(note), "From this phone")
        XCTAssertFalse(note.writtenByClaude)
        // The same shape as the Mac's file: it reads back as a summary.
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try TodaySummary.decode(data), s)
    }

    func testSeveralMatchingRingsAreAllNamed() {
        XCTAssertEqual(RingWording.severalRingsMatch(["R09 one", "R09 two"]),
                       "More than one ring could be yours: R09 one and R09 two. Tap the one you wear.")
        XCTAssertEqual(RingWording.severalRingsMatch(["R09 one", nil, "R02"]),
                       "More than one ring could be yours: R09 one, Ring without a name and R02. Tap the one you wear.")
    }

    func testCandidatesShowTheirAdvertisedNameOnly() {
        XCTAssertEqual(RingWording.candidateName("Sample ring"), "Sample ring")
        XCTAssertEqual(RingWording.candidateName("  "), "Ring without a name")
        XCTAssertEqual(RingWording.candidateName(nil), "Ring without a name")
    }

    /// What a try leaves on the screen, whatever order its end and Bluetooth coming back have (Codex on PR 259).
    func testALineAboutBluetoothStandsOnlyWhileItIsTrue() {
        XCTAssertEqual(SyncProblem.bluetooth(allowed: true, on: false), .bluetoothOff)
        XCTAssertNil(SyncProblem.bluetooth(allowed: true, on: true))
        // Starting or resetting isn't off: the rings a search found stay, and a failed try says only that it failed.
        XCTAssertNil(SyncProblem.bluetooth(allowed: true, on: nil))
        for on in [true, false, nil] { XCTAssertEqual(SyncProblem.bluetooth(allowed: false, on: on), .bluetoothNotAllowed) }

        // A line on the screen goes when iOS says that it is over, not while it can't tell.
        XCTAssertTrue(SyncProblem.bluetoothOff.isOver(allowed: true, on: true))
        for on in [false, nil] { XCTAssertFalse(SyncProblem.bluetoothOff.isOver(allowed: true, on: on)) }
        for on in [true, false, nil] {
            XCTAssertTrue(SyncProblem.bluetoothNotAllowed.isOver(allowed: true, on: on))
            XCTAssertFalse(SyncProblem.bluetoothNotAllowed.isOver(allowed: false, on: on))
            XCTAssertTrue(SyncProblem.bluetoothOff.isOver(allowed: false, on: on))
        }
        for other in SyncProblem.allCases where other != .bluetoothOff && other != .bluetoothNotAllowed {
            XCTAssertFalse(other.isOver(allowed: true, on: true))
        }

        // On the screen after a sync has ended (issue 263): what is true now, whichever of the two it was, and nothing once
        // Bluetooth is there. While iOS can't tell, the line stays.
        for left in [SyncProblem.bluetoothOff, .bluetoothNotAllowed] {
            XCTAssertNil(left.lineNow(allowed: true, on: true))
            XCTAssertEqual(left.lineNow(allowed: true, on: false), .bluetoothOff)
            for on in [true, false, nil] { XCTAssertEqual(left.lineNow(allowed: false, on: on), .bluetoothNotAllowed) }
            XCTAssertEqual(left.lineNow(allowed: true, on: nil), left)
        }
        for other in SyncProblem.allCases where other != .bluetoothOff && other != .bluetoothNotAllowed {
            for allowed in [true, false] {
                for on in [true, false, nil] { XCTAssertEqual(other.lineNow(allowed: allowed, on: on), other) }
            }
        }

        for failed in [SyncProblem.bluetoothOff, .bluetoothNotAllowed] {
            // Still off, still refused, or allowed meanwhile but off: that is said.
            XCTAssertEqual(failed.atTheEnd(bluetooth: .bluetoothOff), .bluetoothOff)
            XCTAssertEqual(failed.atTheEnd(bluetooth: .bluetoothNotAllowed), .bluetoothNotAllowed)
            // Back before the try had ended: it failed all the same, but not because Bluetooth is off now.
            XCTAssertEqual(failed.atTheEnd(bluetooth: nil), .interrupted)
        }
        for other in SyncProblem.allCases where other != .bluetoothOff && other != .bluetoothNotAllowed {
            for now in [nil, SyncProblem.bluetoothOff, .bluetoothNotAllowed] { XCTAssertEqual(other.atTheEnd(bluetooth: now), other) }
        }
    }

    /// The same for Choose my ring's line (issue 263).
    func testTheLineOfASearchKeepsUpWithBluetooth() {
        let off = RingWording.bluetoothOff, refused = RingWording.bluetoothNotAllowed
        for left in [off, refused] {
            XCTAssertNil(RingWording.choiceLine(left, allowed: true, on: true))
            XCTAssertEqual(RingWording.choiceLine(left, allowed: true, on: false), off)
            XCTAssertEqual(RingWording.choiceLine(left, allowed: true, on: nil), left)
            for on in [true, false, nil] { XCTAssertEqual(RingWording.choiceLine(left, allowed: false, on: on), refused) }
        }
        // The search gave up while iOS's question was still open. A refusal, or Bluetooth being off, then says why; an Allow
        // leaves the line, because the search did stop early.
        XCTAssertEqual(RingWording.choiceLine(RingWording.searchStopped, allowed: false, on: nil), refused)
        XCTAssertEqual(RingWording.choiceLine(RingWording.searchStopped, allowed: true, on: false), off)
        for on in [true, nil] { XCTAssertEqual(RingWording.choiceLine(RingWording.searchStopped, allowed: true, on: on), RingWording.searchStopped) }
        // Every other line is about something else, and no line stays no line.
        for other in [nil, RingWording.severalRingsMatch(["R09 one", "R09 two"]), RingWording.couldNotConnect(to: "R09 one", keeping: nil)] {
            for allowed in [true, false] {
                for on in [true, false, nil] { XCTAssertEqual(RingWording.choiceLine(other, allowed: allowed, on: on), other) }
            }
        }
    }

    func testChoosingARingSaysWhatItChangesAndWhatStayed() {
        let usual = RingWording.tapYourRing(.standard)
        for words in ["Tap only your own ring.", "adds its readings to yours",
                      "heart rate every 30 minutes, daytime stress on, blood oxygen on, HRV on, skin temperature on",
                      "If the ring was set differently before, that changes.",
                      "It reads what the ring has stored, and then sends this iPhone's time to the ring when its clock needs it.", "40 seconds"] {
            XCTAssertTrue(usual.contains(words), words)
        }
        // What the person picked in Raavu, not always the usual settings.
        let own = RingWording.tapYourRing(RingLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: false))
        XCTAssertTrue(own.contains("heart rate every 5 minutes, daytime stress off, blood oxygen off, HRV on"), own)
        XCTAssertTrue(RingWording.connecting(to: nil).hasPrefix("Connecting to Ring without a name…"))
        let first = RingWording.couldNotConnect(to: "R09 one", keeping: nil)
        XCTAssertTrue(first.hasPrefix("Raavu couldn't connect to R09 one, so it wasn't saved. Keep the ring close"))
        XCTAssertFalse(first.contains("still"))
        XCTAssertTrue(RingWording.couldNotConnect(to: "R09 one", keeping: "R09 two").contains("Your ring is still R09 two."))
    }

    func testRingWordingIsWellnessOnly() {
        let problems: [SyncProblem] = [.notFound, .ringNotRecognised, .anotherRingPaired, .bluetoothOff, .bluetoothNotAllowed, .noRingChosen,
                                       .partial, .interrupted, .cannotOpenData, .dataFromNewerVersion]
        let texts = problems.compactMap { RingWording.text(for: $0) }
            + [RingWording.nothingFound, RingWording.tapYourRing(.standard), RingWording.connecting(to: "R09 one"),
               RingWording.couldNotConnect(to: "R09 one", keeping: "R09 two"), MorningReminder.body, RingWording.pairedToThisPhone,
               RingWording.severalRingsMatch(["R09 one", "R09 two"]), RingWording.candidateNote(paired: true, chosen: false)!,
               RingWording.confirmOtherRingTitle, RingWording.confirmOtherRing, RingWording.useThisRing]
        XCTAssertEqual(texts.count, problems.count + 11)
        for text in texts {
            for word in ["diagnos", "disease", "illness", "treat", "symptom", "medical advice"] {
                XCTAssertFalse(text.lowercased().contains(word), text)
            }
        }
        XCTAssertNil(RingWording.text(for: nil))
    }

    func testOnlyAnotherPairedRingIsToldToForgetAndANotFoundRingNamesAnotherDevice() {
        // The ring the person chose, paired to this phone, is normal: "Paired to this iPhone", and no
        // line on the normal path says to Forget it. Only another ring paired to this phone gets that
        // advice. A ring the Mac holds just isn't found, and that line says why.
        let other = RingWording.text(for: .anotherRingPaired) ?? ""
        XCTAssertTrue(other.hasPrefix("Another ring is paired to this iPhone"))
        XCTAssertTrue(other.contains("Choose my ring"))
        XCTAssertTrue(other.contains("iPhone Settings > Bluetooth"))
        XCTAssertTrue(other.contains("Forget"))
        XCTAssertFalse(other.contains("Mac"))
        // The paired ring may be someone else's: the line never says it is the person's ring.
        XCTAssertTrue(other.contains("may not be yours"))
        XCTAssertFalse(other.contains("that's the one"))
        // Choose my ring marks such a ring, and asks before it replaces the chosen one.
        XCTAssertEqual(RingWording.candidateNote(paired: true, chosen: false), "Paired to this iPhone · may not be the ring you chose before")
        XCTAssertEqual(RingWording.candidateNote(paired: false, chosen: false), "May not be the ring you chose before")
        XCTAssertEqual(RingWording.candidateNote(paired: true, chosen: true), "Paired to this iPhone · the ring you chose before")
        XCTAssertEqual(RingWording.candidateNote(paired: false, chosen: true), "The ring you chose before")
        XCTAssertEqual(RingWording.candidateNote(paired: true, chosen: nil), "Paired to this iPhone")
        XCTAssertNil(RingWording.candidateNote(paired: false, chosen: nil))
        XCTAssertTrue(RingWording.confirmOtherRing.contains("someone else's ring"))
        XCTAssertTrue(RingWording.confirmOtherRing.contains("only if it's the ring you wear"))
        XCTAssertEqual(RingWording.pairedToThisPhone, "Paired to this iPhone")
        let problems: [SyncProblem] = [.notFound, .ringNotRecognised, .bluetoothOff, .bluetoothNotAllowed, .noRingChosen, .partial,
                                       .interrupted, .cannotOpenData, .dataFromNewerVersion]
        for line in problems.compactMap({ RingWording.text(for: $0) }) + [RingWording.nothingFound] {
            XCTAssertFalse(line.contains("Forget"), line)
            XCTAssertFalse(line.contains("holding the ring"), line)
        }
        let notFound = RingWording.text(for: .notFound) ?? ""
        for line in [notFound, RingWording.nothingFound] {
            XCTAssertFalse(line.contains("Mac"))
            // The likely causes come first: too far away, an empty battery, then another device.
            let parts = ["close to the phone", "charge it if the battery may be empty", "connected to another phone or computer"]
            let places = parts.compactMap { line.range(of: $0)?.lowerBound }
            XCTAssertEqual(places.count, parts.count, line)
            XCTAssertEqual(places, places.sorted(), line)
        }
        // App permission lives under the app's own page in Settings, not under Bluetooth.
        XCTAssertTrue((RingWording.text(for: .bluetoothNotAllowed) ?? "").contains("iPhone Settings > Privacy & Security > Bluetooth"))
        XCTAssertNotEqual(RingWording.text(for: .bluetoothOff), RingWording.text(for: .bluetoothNotAllowed))
    }

    func testARingThatCannotBeConfirmedIsChosenAgainByHand() {
        let line = RingWording.text(for: .ringNotRecognised) ?? ""
        XCTAssertTrue(line.contains("didn't connect"))
        XCTAssertTrue(line.contains("open the Ring tab, tap Choose my ring again"), "the line also shows on Today and Trends")
    }

    /// The last sync's "couldn't find your ring" is no answer to a search. Every other problem, and a new failure once a
    /// sync has started (`searched` is false again), stays to be seen.
    func testASearchHidesOnlyTheLastSyncsNotFound() {
        for problem in SyncProblem.allCases {
            XCTAssertTrue(RingWording.showsSyncProblem(problem, finding: false, searched: false), "\(problem)")
            XCTAssertFalse(RingWording.showsSyncProblem(problem, finding: true, searched: false), "\(problem)")
            XCTAssertEqual(RingWording.showsSyncProblem(problem, finding: false, searched: true), problem != .notFound, "\(problem)")
        }
        XCTAssertFalse(RingWording.showsSyncProblem(nil, finding: false, searched: false))
    }

    func testOneFailureGivesOneInstruction() {
        // "Apply logging settings to ring" shows the sync problem's line and this one on the same card.
        for problem: SyncProblem in [.notFound, .ringNotRecognised, .anotherRingPaired, .bluetoothOff,
                                     .bluetoothNotAllowed, .noRingChosen, .cannotOpenData, .dataFromNewerVersion] {
            XCTAssertNotNil(RingWording.text(for: problem))
            XCTAssertNil(RingWording.settingsNotRead(after: problem), "\(problem)")
        }
        for problem: SyncProblem? in [nil, .partial] {
            XCTAssertTrue(RingWording.settingsNotRead(after: problem)?.contains("try again") == true)
        }
        // The line above it says to keep the ring close and sync again, or to charge it first.
        XCTAssertEqual(RingWording.settingsNotRead(after: .interrupted), "Raavu couldn't read the ring's settings.")
    }

    /// It shows on Today and Trends as well, and the button is on the Ring tab.
    func testASyncThatStoppedEarlySaysWhatToDoNext() {
        let usual = "The sync stopped early. What arrived is saved. Keep the ring close to the phone and tap Sync now on the Ring tab."
        XCTAssertEqual(RingWording.text(for: .interrupted), usual)
        XCTAssertEqual(RingWording.interrupted, usual)
        XCTAssertEqual(RingWording.text(for: .interrupted, batteryIsLow: true),
                       "The sync stopped early. What arrived is saved. The ring's battery is low, so charge it. Then keep it close to the phone and tap Sync now on the Ring tab.")
        for problem in SyncProblem.allCases where problem != .interrupted {
            XCTAssertEqual(RingWording.text(for: problem, batteryIsLow: true), RingWording.text(for: problem), "\(problem)")
        }
        XCTAssertNil(RingWording.text(for: nil, batteryIsLow: true))
    }

    func testDataFromANewerVersionSaysUpdateAndNothingChanged() {
        let line = RingWording.text(for: .dataFromNewerVersion) ?? ""
        XCTAssertEqual(line, RingWording.dataFromNewerVersion)
        XCTAssertTrue(line.contains("newer version of Raavu"))
        XCTAssertTrue(line.contains("Update Raavu"))
        XCTAssertTrue(line.contains("Nothing was changed"))
        XCTAssertNotEqual(line, RingWording.text(for: .cannotOpenData))
    }

    func testTheChooserIsCalledChooseMyRing() {
        // The ring chooser is "Choose my ring": it chooses the ring, it does not locate it. "Ring nearby" is the
        // only screen about where the ring is, and no line says "Find my" (that is Apple's Find My).
        XCTAssertEqual(RingWording.noRingChosen, "Choose your ring first: tap Choose my ring.")
        XCTAssertEqual(RingWording.anotherRingPaired,
                       "Another ring is paired to this iPhone, so Raavu couldn't reach the ring you chose. The paired ring may not be yours. If it isn't the ring you wear, open iPhone Settings > Bluetooth, tap \u{24D8} next to it, then Forget This Device. If it is the ring you wear, tap Choose my ring and choose it again.")
        let problems: [SyncProblem] = [.notFound, .ringNotRecognised, .anotherRingPaired, .bluetoothOff, .bluetoothNotAllowed, .noRingChosen,
                                       .partial, .interrupted, .cannotOpenData, .dataFromNewerVersion]
        let texts = problems.compactMap { RingWording.text(for: $0) }
            + [RingWording.nothingFound, RingWording.tapYourRing(.standard), RingWording.connecting(to: "R09 one"),
               RingWording.couldNotConnect(to: "R09 one", keeping: "R09 two"), RingWording.pairedToThisPhone, RingWording.severalRingsMatch(["R09 one", "R09 two"]),
               RingWording.candidateNote(paired: true, chosen: false)!, RingWording.confirmOtherRingTitle, RingWording.confirmOtherRing,
               RingWording.useThisRing, RingWording.candidateName(nil)]
        for text in texts {
            XCTAssertFalse(text.lowercased().contains("find my"), text)
        }
    }
}

/// The person's own wake time (the Ring tab): the night hold and the reminder move with it.
final class WakeTimeTests: XCTestCase {

    func testEarlierWakeTimeMovesTheNightHoldAndTheReminder() {
        let early = AutoSyncPolicy.forWake(6 * 60 + 30, calendar: cal())
        XCTAssertEqual(early.wakeMinute, 390)
        XCTAssertEqual(early.reminderMinute, 450)
        // Last sync at 22:00: the morning one now waits for 06:30, not 07:30.
        let evening = PhoneSyncLog(lastGoodSync: t("2026-11-15T22:00"))
        XCTAssertEqual(early.nextAutoSync(evening, now: t("2026-11-15T23:00")), t("2026-11-16T06:30"))
        XCTAssertFalse(early.isDue(evening, now: t("2026-11-16T06:29")))
        XCTAssertTrue(early.isDue(evening, now: t("2026-11-16T06:30")))
        XCTAssertFalse(early.inNightHold(t("2026-11-16T07:00")))
    }

    func testWakeTimeFallsBackToTheDefault() {
        XCTAssertEqual(AutoSyncPolicy.forWake(nil, calendar: cal()).wakeMinute, 450)
        XCTAssertEqual(AutoSyncPolicy.forWake(nil, calendar: cal()).reminderMinute, 510)
        // Outside the offered choices (05:00 to 10:00 in 15-minute steps): the default, never a day-long hold.
        XCTAssertEqual(AutoSyncPolicy.forWake(23 * 60, calendar: cal()).wakeMinute, 450)
        XCTAssertEqual(AutoSyncPolicy.forWake(391, calendar: cal()).wakeMinute, 450)
        XCTAssertEqual(AutoSyncPolicy.forWake(-5, calendar: cal()).wakeMinute, 450)
        // The plain init is unchanged: 07:30 and 08:30.
        XCTAssertEqual(AutoSyncPolicy(calendar: cal()).wakeMinute, AutoSyncPolicy.defaultWakeMinute)
    }

    func testWakeChoicesAndClock() {
        XCTAssertEqual(AutoSyncPolicy.wakeChoices.first, 300)
        XCTAssertEqual(AutoSyncPolicy.wakeChoices.last, 600)
        XCTAssertEqual(AutoSyncPolicy.wakeChoices.count, 21)
        XCTAssertTrue(AutoSyncPolicy.wakeChoices.contains(AutoSyncPolicy.defaultWakeMinute))
        XCTAssertEqual(AutoSyncPolicy.clock(390), "06:30")
        XCTAssertEqual(AutoSyncPolicy.clock(600), "10:00")
        XCTAssertEqual(AutoSyncPolicy.clock(305), "05:05")
    }
}
