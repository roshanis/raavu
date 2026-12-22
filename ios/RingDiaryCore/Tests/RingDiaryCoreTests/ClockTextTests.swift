import Foundation
import Observation
import XCTest
@testable import RingDiaryCore

final class ClockTextTests: XCTestCase {
    override func tearDown() { ClockText.style = .hours24 }

    func testThePhonesClockDecides() {
        XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: "en_US")), .hours12)
        XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: "en_GB")), .hours24)
        XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: "de_DE")), .hours24)
        // The person's own "24-Hour Time" switch, as iOS writes it into the locale.
        XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: "en_US@hours=h23")), .hours24)
        XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: "en_GB@hours=h12")), .hours12)
        // 12-hour phones whose times have a part of the day instead of AM and PM.
        for id in ["hi_IN", "zh_Hant_TW"] {
            XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: id)), .hours12, id)
            XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: id + "@hours=h23")), .hours24, id)
        }
        XCTAssertEqual(ClockText.phoneStyle(Locale(identifier: "ja_JP@hours=h11")), .hours12)
    }

    func testTwelveHours() {
        let gap = "\u{00A0}"
        for (minute, text) in [(0, "12:00 AM"), (5, "12:05 AM"), (7 * 60 + 42, "7:42 AM"), (12 * 60, "12:00 PM"),
                               (13 * 60 + 1, "1:01 PM"), (23 * 60 + 59, "11:59 PM"), (1440, "12:00 AM")] {
            XCTAssertEqual(ClockText.minute(minute, style: .hours12), text.replacingOccurrences(of: " ", with: gap))
        }
        XCTAssertEqual([0, 6, 12, 18, 24].map { ClockText.hour($0, style: .hours12) },
                       ["12 AM", "6 AM", "12 PM", "6 PM", "12 AM"].map { $0.replacingOccurrences(of: " ", with: gap) })
    }

    func testTwentyFourHoursIsAsBefore() {
        XCTAssertEqual(ClockText.minute(7 * 60 + 5, style: .hours24), "07:05")
        XCTAssertEqual(ClockText.minute(1440, style: .hours24), "24:00")
        XCTAssertEqual(ClockText.hour(6, style: .hours24), "06:00")
    }

    func testAStoredTimeIsShownAndAnythingElseIsLeftAlone() {
        XCTAssertEqual(ClockText.shown("22:41", style: .hours12), "10:41\u{00A0}PM")
        XCTAssertEqual(ClockText.shown("22:41", style: .hours24), "22:41")
        for other in ["", "24:00", "7:42", "07:60", "07:42:10", "ab:cd", "–", "+1:05", "07:+5", "-1:05", "٠٧:٤٢"] {
            XCTAssertEqual(ClockText.shown(other, style: .hours12), other)
        }
    }

    /// The sentences the screens show, on a 12-hour phone. What is calculated from stored times is the same.
    func testTheAppsSentencesFollowTheClock() {
        ClockText.style = .hours12
        func plain(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{00A0}", with: " ") }
        XCTAssertEqual(plain(DashboardWording.sleepWindow(start: "2026-11-16T22:59", end: "2026-11-17T05:35")),
                       "10:59 PM → 5:35 AM")
        XCTAssertEqual(plain(DashboardWording.lowestHeartRate(50, at: "2026-11-17T02:29")), "Lowest 50 bpm at 2:29 AM")
        XCTAssertEqual(plain(AutoSyncPolicy.clock(6 * 60 + 30)), "6:30 AM")
        var hourly = [Int](repeating: 0, count: 24)
        hourly[14] = 962
        XCTAssertEqual(plain(DashboardWording.busiestTitle(hourly)), "busiest 2 PM · 962")
        XCTAssertEqual(plain(DailyTimeline(events: [], hrPoints: [], stressPoints: [], hourlySteps: hourly, loggedTags: [])
            .reading(at: 14 * 60 + 5).summaryLine), "2:05 PM · 962 steps in 2 PM hour")
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(plain(RingWording.fromRing(syncedAt: Date(timeIntervalSince1970: 0), timeZone: utc)),
                       "From your ring · 12:00 AM")
        // Stored and calculated: untouched.
        XCTAssertEqual(WallClock.clock("2026-11-16T22:59"), "22:59")
        XCTAssertEqual(WallClock.isoMinute(Date(timeIntervalSince1970: 0), timeZone: utc), "1970-01-01T00:00")
        XCTAssertEqual(TonightBedtime.clockMinute("2026-11-16T22:59"), 22 * 60 + 59)
    }

    /// The note and the score lines arrive worded, with stored times in them.
    func testTimesInsideAWordedText() {
        let note = "Your ring's sleep record last night was 6h 36m, from 22:59 to 05:35. You went to sleep later than your usual 22:15."
        XCTAssertEqual(ClockText.inText(note, style: .hours12), "Your ring's sleep record last night was 6h 36m, from "
                       + "10:59\u{00A0}PM to 5:35\u{00A0}AM. You went to sleep later than your usual 10:15\u{00A0}PM.")
        XCTAssertEqual(ClockText.inText("(00:10 to 01:40), so", style: .hours12), "(12:10\u{00A0}AM to 1:40\u{00A0}AM), so")
        XCTAssertEqual(ClockText.inText(note, style: .hours24), note)
        for other in ["sent 21:40:05", "1:22:41", "ratio 100:22:41", "24:10", "5:35", "12,345 steps", ""] {
            XCTAssertEqual(ClockText.inText(other, style: .hours12), other)
        }
        ClockText.style = .hours12
        XCTAssertEqual(Wording.forScreen("6h 36m, from 22:59"), "6\u{00A0}h\u{00A0}36\u{00A0}m, from 10:59\u{00A0}PM")
        XCTAssertEqual(Wording.stampForScreen("2026-11-17 08:02"), "2026-11-17 8:02\u{00A0}AM")
        XCTAssertEqual(Wording.stampForScreen("2026-11-17T18:02"), "2026-11-17 6:02\u{00A0}PM")
        ClockText.style = .hours24
        XCTAssertEqual(Wording.stampForScreen("2026-11-17 08:02"), "2026-11-17 08:02")
    }

    /// Stored as "22:41", said as "10:41 PM", and said the other way again after the switch, without a restart.
    func testAScoreRevisionStoresTheOldFormAndFollowsTheClock() throws {
        func shot(_ sleep: Int, _ at: String) -> ScoreRevisionSnapshot {
            ScoreRevisionSnapshot(day: "2026-11-18", sleepScore: sleep, readinessScore: 81, asleepMinutes: sleep * 5,
                                  remMinutes: 58, deepMinutes: 70, inBedMinutes: 420, recordedAt: at)
        }
        ClockText.style = .hours12
        var log = ScoreRevisionLog()
        _ = log.record(shot(76, "07:35"))
        let made = try XCTUnwrap(log.record(shot(84, "22:41")).revision)
        let data = try JSONEncoder().encode(made)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"22:41\""))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PM"))
        let read = try JSONDecoder().decode(ScoreRevision.self, from: data)
        XCTAssertEqual(read, made)
        XCTAssertEqual(read.updatedAt, "22:41")
        XCTAssertEqual(read.id, "2026-11-18-22:41")
        let detail = "latest sync added 40\u{00A0}m of sleep."
        XCTAssertEqual(read.reasonLine, "Updated at 10:41\u{00A0}PM: \(detail)")
        ClockText.style = .hours24
        XCTAssertEqual(read.reasonLine, "Updated at 22:41: \(detail)")
    }

    /// An open sheet, as SwiftUI follows it: what a view reads while it draws is watched, and a change draws it
    /// again. 12 to 24 hours and back, with no sync and no restart.
    func testWhatIsOpenIsDrawnAgainWhenTheClockChanges() throws {
        final class Page: @unchecked Sendable {
            var text = "", drawn = 0, stale = false
            func draw(_ body: () -> String) {
                stale = false
                drawn += 1
                text = withObservationTracking(body) { self.stale = true }
            }
        }
        ClockText.style = .hours12
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let read = Date(timeIntervalSince1970: 1_763_451_720)   // 07:42
        let activity = { DashboardWording.yours("Today: 42 out of 100 · In progress", asOf: read, timeZone: utc)
            + " / " + ClockText.minute(21 * 60) }
        let history = { "Recorded at \(ClockText.shown("07:35")), updated at \(ClockText.shown("22:41"))" }
        let points = { ClockText.inText("Asleep from 22:59") }
        for (body, twelve, twentyFour) in [
            (activity, "Today: 42 out of 100 · In progress · as of 7:42\u{00A0}AM / 9:00\u{00A0}PM",
             "Today: 42 out of 100 · In progress · as of 07:42 / 21:00"),
            (history, "Recorded at 7:35\u{00A0}AM, updated at 10:41\u{00A0}PM", "Recorded at 07:35, updated at 22:41"),
            (points, "Asleep from 10:59\u{00A0}PM", "Asleep from 22:59"),
        ] {
            let page = Page()
            page.draw(body)
            XCTAssertEqual(page.text, twelve)
            ClockText.style = .hours12
            XCTAssertFalse(page.stale, "the same clock again draws nothing")
            ClockText.style = .hours24
            XCTAssertTrue(page.stale)
            page.draw(body)
            XCTAssertEqual(page.text, twentyFour)
            ClockText.style = .hours12
            XCTAssertTrue(page.stale)
            page.draw(body)
            XCTAssertEqual(page.text, twelve)
        }
        XCTAssertEqual(DashboardWording.yours("Today: 82 out of 100 · Good", asOf: nil), "Today: 82 out of 100 · Good")
    }

    func testAnOldMacSummaryNamesItsSyncOnThePhonesClock() {
        XCTAssertEqual(Freshness.olderBy(days: 1).message?.contains("after its 08:00 sync"), true)
        ClockText.style = .hours12
        XCTAssertEqual(Freshness.olderBy(days: 1).message?.contains("after its 8:00\u{00A0}AM sync"), true)
    }

    func testTheExpiryDateFollowsAChangeOfTheClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func when() -> String {
            AppExpiry.when(Date(timeIntervalSince1970: 1_795_000_000), calendar: calendar, locale: Locale(identifier: "en_US"))
        }
        XCTAssertFalse(when().contains("AM"), when())
        ClockText.style = .hours12
        XCTAssertTrue(when().contains("AM"), when())
        ClockText.style = .hours24
        XCTAssertFalse(when().contains("AM"), when())
    }

    func testTheRibbonNamesAsManyHoursAsFit() {
        func hours(_ label: Double, _ width: Double) -> [Int] {
            TodayMoment.ribbonLabelHours(labelWidth: label, gap: 6, plotWidth: width)
        }
        XCTAssertEqual(hours(32, 340), [6, 10, 14, 18, 22])
        XCTAssertEqual(hours(80, 340), [6, 14, 22])
        XCTAssertEqual(hours(130, 340), [6, 22])
        XCTAssertEqual(hours(200, 340), [6])
        XCTAssertEqual(hours(80, 0), [6, 10, 14, 18, 22])   // before the first layout
    }

    func testTheExpiryLineFollowsAChangeOfTheClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let expiry = Date(timeIntervalSince1970: 1_795_000_000)   // 2026-11-18T11:06:40Z
        func body() -> String {
            AppExpiry.warnings(expiration: expiry, now: expiry.addingTimeInterval(-3 * 86400), calendar: calendar)
                .map(\.body).joined()
        }
        XCTAssertTrue(body().contains("11:06"))
        XCTAssertFalse(body().contains("AM"))
        ClockText.style = .hours12
        XCTAssertTrue(body().contains("11:06\u{00A0}AM"), body())
    }
}
