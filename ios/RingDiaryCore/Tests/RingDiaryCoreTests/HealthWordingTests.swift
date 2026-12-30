// The Apple Health texts, word for word. Fixed dates and explicit time zones only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class HealthWordingTests: XCTestCase {
    private let gb = Locale(identifier: "en_GB")

    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// Every fixed text, for the checks that run over all of them.
    private var allTexts: [String] {
        let n = calendar("America/Chicago")
        return [
            HealthWording.sectionHeader, HealthWording.toggle, HealthWording.footerOff, HealthWording.footerOn(),
            HealthWording.notAvailable, HealthWording.stepsNoteTitle, HealthWording.stepsNoteBody,
            HealthWording.stepsNoteContinue, HealthWording.stepsNoteCancel, HealthWording.aboutStepsLabel,
            HealthWording.notSentYet, HealthWording.sendingNow, HealthWording.notAllowed, HealthWording.failed,
            HealthWording.removeButton, HealthWording.removeConfirmTitle, HealthWording.removeConfirmMessage,
            HealthWording.removeConfirmButton, HealthWording.removeCancelButton, HealthWording.updateUsage,
            HealthWording.shareUsage, HealthWording.aboutSentence, HealthWording.removeFailed,
            HealthWording.removeLimit, HealthWording.workoutsToggle, HealthWording.workoutsNote, HealthWording.workoutsMissing,
            WatchWorkoutWording.title, WatchWorkoutWording.source,
            HealthWording.sentLine(lastRun: date("2026-11-18T13:45:00Z"), now: date("2026-11-18T20:00:00Z"),
                                   calendar: n, locale: gb),
            HealthWording.sentLine(lastRun: date("2026-11-14T13:45:00Z"), now: date("2026-11-18T20:00:00Z"),
                                   calendar: n, locale: gb),
            // 15:05 in Chicago: an afternoon time, which a 12-hour clock would write as 03:05.
            HealthWording.sentLine(lastRun: date("2026-11-18T21:05:00Z"), now: date("2026-11-19T05:59:00Z"),
                                   calendar: n, locale: gb),
            HealthWording.sendingLine(sleep: true, steps: true)!, HealthWording.sendingLine(sleep: true, steps: false)!,
            HealthWording.sendingLine(sleep: false, steps: true)!, HealthWording.clockSkipLine(1)!,
            HealthWording.removed(1), HealthWording.removed(12), HealthWording.nothingToSendYet,
            HealthWording.footerOn(after: "2026-11-18", locale: gb), HealthWording.leftAloneLine(through: "2026-11-18", locale: gb),
            HealthWording.foundNone(HealthRemoval(removed: 0, failed: false, foundNoSleep: true))!,
        ]
    }

    func testEveryTextEqualsTheDesign() {
        XCTAssertEqual(HealthWording.sectionHeader, "Apple Health")
        XCTAssertEqual(HealthWording.toggle, "Send to Apple Health")
        XCTAssertEqual(HealthWording.footerOff,
                       "Sends your ring's sleep and steps to the Health app on this iPhone. Nothing is sent until "
                       + "you turn on Send to Apple Health.")
        XCTAssertEqual(HealthWording.footerOn(),
                       "Sends each night's sleep stages and the ring's steps for every 15 minutes to Health on this "
                       + "iPhone, for the last 30 days and from now on. It sends while Raavu is open, so Health "
                       + "shows new data after you open the app. Health may keep a copy in your iCloud, as your "
                       + "Health settings say.")
        XCTAssertEqual(HealthWording.stepsNoteTitle, "Steps in Health")
        XCTAssertEqual(HealthWording.stepsNoteBody,
                       "Health also counts steps from your Apple Watch and iPhone. When more than one counted at the "
                       + "same time, Health uses the one higher in its list, and Raavu starts at the top. To keep "
                       + "your Watch's or iPhone's count first, open Health, tap Browse, then Activity, then Steps, "
                       + "then Data Sources & Access, tap Edit and drag Apple Watch or iPhone above Raavu. The "
                       + "ring's steps then count mostly for times the others counted none. If you want only sleep "
                       + "in Health, leave Steps off on the next screen.")
        XCTAssertEqual(HealthWording.stepsNoteContinue, "Continue")
        XCTAssertEqual(HealthWording.stepsNoteCancel, "Cancel")
        XCTAssertEqual(HealthWording.aboutStepsLabel, "About steps in Health")
        XCTAssertEqual(HealthWording.notSentYet, "Not sent yet. It sends the next time you open Raavu.")
        XCTAssertEqual(HealthWording.sendingNow, "Sending to Health\u{2026}")
        XCTAssertEqual(HealthWording.notAllowed,
                       "Health didn't allow Raavu to write sleep or steps. You can change that in the Health "
                       + "app: tap your picture, then Apps, then Raavu.")
        XCTAssertEqual(HealthWording.failed,
                       "Couldn't send to Health this time. It tries again the next time you open Raavu.")
        XCTAssertEqual(HealthWording.removeButton, "Remove what Raavu sent to Health")
        XCTAssertEqual(HealthWording.removeConfirmTitle, "Remove from Health?")
        XCTAssertEqual(HealthWording.removeConfirmMessage,
                       "This removes the sleep and steps Raavu sent to the Health app on this iPhone, and stops "
                       + "sending. Your ring's data in Raavu stays.")
        XCTAssertEqual(HealthWording.removeConfirmButton, "Remove")
        XCTAssertEqual(HealthWording.removeCancelButton, "Cancel")
        XCTAssertEqual(HealthWording.updateUsage,
                       "Raavu writes your ring's sleep and steps to the Health app on this iPhone, only after "
                       + "you turn this on in Raavu's settings.")
        XCTAssertEqual(HealthWording.shareUsage,
                       "After you turn this on in Raavu's settings, Raavu reads a day's workouts and their heart rate from "
                       + "Health when you open that day's Activity card, and shows the ones recorded on your Apple Watch. "
                       + "It keeps no copy.")
        XCTAssertEqual(HealthWording.workoutsNote,
                       "Shows the workouts recorded on your Apple Watch on the Activity card of the day they began. Each "
                       + "time you open that card, Raavu reads that day's workouts from Health, leaves out those from "
                       + "other devices and keeps no copy. They change no score.")
        XCTAssertEqual(HealthWording.aboutSentence,
                       "If you turn on Apple Health, Raavu also writes sleep and steps to the Health app on this iPhone. "
                       + "If you turn on Apple Watch workouts, it reads workouts and their heart rate from there.")
        XCTAssertEqual(HealthWording.notAvailable, "Apple Health isn't available on this device.")
    }

    func testSendingLines() {
        XCTAssertEqual(HealthWording.sendingLine(sleep: true, steps: true), "Sending sleep and steps.")
        XCTAssertEqual(HealthWording.sendingLine(sleep: true, steps: false), "Sending sleep only.")
        XCTAssertEqual(HealthWording.sendingLine(sleep: false, steps: true), "Sending steps only.")
        XCTAssertNil(HealthWording.sendingLine(sleep: false, steps: false))
    }

    func testClockSkipLineOnlyWhenSomethingWasLeftOut() {
        XCTAssertNil(HealthWording.clockSkipLine(0))
        XCTAssertEqual(HealthWording.clockSkipLine(1), "Some times around a clock change were left out.")
        XCTAssertEqual(HealthWording.clockSkipLine(7), "Some times around a clock change were left out.")
    }

    func testRemovedCountsOneEntryAndMany() {
        XCTAssertEqual(HealthWording.removed(1), "Removed 1 entry from Health. Sending is off.")
        XCTAssertEqual(HealthWording.removed(0), "Removed 0 entries from Health. Sending is off.")
        XCTAssertEqual(HealthWording.removed(2), "Removed 2 entries from Health. Sending is off.")
        XCTAssertEqual(HealthWording.removed(2880), "Removed 2880 entries from Health. Sending is off.")
    }

    func testRemoveFailedLine() {
        // Added in part 3b: a removal in which a delete or a ledger change failed.
        XCTAssertEqual(HealthWording.removeFailed,
                       "Couldn't remove everything from Health this time. Try again, or delete it in the Health app.")
    }

    func testRemoveLimitLine() {
        // Added in part 3b: what Remove cannot delete, and how to remove it in Health (design 3.9).
        XCTAssertEqual(HealthWording.removeLimit,
                       "Raavu can only remove what Health still lets it write. To remove the rest, allow it "
                       + "again in the Health app (tap your picture, then Apps, then Raavu) and tap Remove, or "
                       + "delete it in Health.")
    }

    func testNotSentYet() {
        XCTAssertEqual(HealthWording.sentLine(lastRun: nil, now: date("2026-11-18T20:00:00Z"),
                                              calendar: calendar("America/Chicago"), locale: gb),
                       "Not sent yet. It sends the next time you open Raavu.")
    }

    func testSentTodayShowsTheTimeOnly() {
        let chicago = calendar("America/Chicago")
        // 13:45Z is 07:45 in Chicago on Wed 18 Nov; now is 14:00 there the same day.
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-18T13:45:00Z"), now: date("2026-11-18T20:00:00Z"),
                                              calendar: chicago, locale: gb),
                       "Sent to Health at 07:45")
        // The 24-hour clock in the afternoon, and a run seen a minute before midnight is still today.
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-18T21:05:00Z"), now: date("2026-11-19T05:59:00Z"),
                                              calendar: chicago, locale: gb),
                       "Sent to Health at 15:05")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-18T06:00:00Z"), now: date("2026-11-18T06:00:00Z"),
                                              calendar: chicago, locale: gb),
                       "Sent to Health at 00:00")
    }

    func testSentOnAnEarlierDayShowsTheAppsDayFormat() {
        let chicago = calendar("America/Chicago")
        // 05:30Z on 18 Nov is 23:30 on Tue 17 Nov in Chicago: an earlier day there.
        let line = HealthWording.sentLine(lastRun: date("2026-11-18T05:30:00Z"), now: date("2026-11-18T15:00:00Z"),
                                          calendar: chicago, locale: gb)
        XCTAssertEqual(line, "Sent to Health on " + DashboardWording.longDay("2026-11-17", locale: gb) + " at 23:30")
        for part in ["Tue", "17", "Nov"] { XCTAssertTrue(line.contains(part), line) }
        // The same moment in London is 05:30 on 18 Nov, the same day as now.
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-18T05:30:00Z"), now: date("2026-11-18T15:00:00Z"),
                                              calendar: calendar("Europe/London"), locale: gb),
                       "Sent to Health at 05:30")
        // Yesterday is written as a day, like any earlier day.
        let yesterday = HealthWording.sentLine(lastRun: date("2026-11-17T13:45:00Z"), now: date("2026-11-18T13:44:00Z"),
                                               calendar: chicago, locale: gb)
        XCTAssertEqual(yesterday, "Sent to Health on " + DashboardWording.longDay("2026-11-17", locale: gb) + " at 07:45")
        XCTAssertFalse(yesterday.contains("Yesterday"), yesterday)
    }

    func testSentOnALaterDayThanNowShowsTheDay() {
        // The phone's clock was set back after the run: 15:00Z on 19 Nov is 09:00 on Thu 19 Nov in Chicago,
        // and now is on 18 Nov there, so the run is not today and its day is written.
        let line = HealthWording.sentLine(lastRun: date("2026-11-19T15:00:00Z"), now: date("2026-11-18T15:00:00Z"),
                                          calendar: calendar("America/Chicago"), locale: gb)
        XCTAssertEqual(line, "Sent to Health on " + DashboardWording.longDay("2026-11-19", locale: gb) + " at 09:00")
    }

    func testTheDayFollowsTheLocale() {
        // Two locales that write the day differently (the day before the month, and the month before the
        // day), so the line cannot match both through any one locale, whatever this machine's own is.
        let us = Locale(identifier: "en_US")
        XCTAssertNotEqual(DashboardWording.longDay("2026-11-17", locale: us),
                          DashboardWording.longDay("2026-11-17", locale: gb))
        for locale in [gb, us] {
            XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-18T05:30:00Z"), now: date("2026-11-18T15:00:00Z"),
                                                  calendar: calendar("America/Chicago"), locale: locale),
                           "Sent to Health on " + DashboardWording.longDay("2026-11-17", locale: locale) + " at 23:30")
        }
    }

    func testClockChangeDaysInChicago() {
        let chicago = calendar("America/Chicago")
        // Clocks go forward at 02:00 on Sun 8 Mar 2026: 01:30 CST and 03:15 CDT are both today at 10:00.
        let spring = date("2026-03-08T15:00:00Z")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-03-08T07:30:00Z"), now: spring, calendar: chicago,
                                              locale: gb), "Sent to Health at 01:30")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-03-08T08:15:00Z"), now: spring, calendar: chicago,
                                              locale: gb), "Sent to Health at 03:15")
        // The evening before is an earlier day.
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-03-08T05:50:00Z"), now: spring, calendar: chicago,
                                              locale: gb),
                       "Sent to Health on " + DashboardWording.longDay("2026-03-07", locale: gb) + " at 23:50")
        // Clocks go back at 02:00 on Sun 1 Nov 2026: 01:30 comes twice, and both read 01:30 today.
        let autumn = date("2026-11-01T14:00:00Z")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-01T06:30:00Z"), now: autumn, calendar: chicago,
                                              locale: gb), "Sent to Health at 01:30")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-11-01T07:30:00Z"), now: autumn, calendar: chicago,
                                              locale: gb), "Sent to Health at 01:30")
    }

    func testClockChangeDayInLondon() {
        let london = calendar("Europe/London")
        // Clocks go forward at 01:00 on Sun 29 Mar 2026; now is 10:00 BST.
        let now = date("2026-03-29T09:00:00Z")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-03-29T00:45:00Z"), now: now, calendar: london,
                                              locale: gb), "Sent to Health at 00:45")
        XCTAssertEqual(HealthWording.sentLine(lastRun: date("2026-03-29T01:10:00Z"), now: now, calendar: london,
                                              locale: gb), "Sent to Health at 02:10")
        let saturday = HealthWording.sentLine(lastRun: date("2026-03-28T23:30:00Z"), now: now, calendar: london,
                                              locale: gb)
        XCTAssertEqual(saturday, "Sent to Health on " + DashboardWording.longDay("2026-03-28", locale: gb) + " at 23:30")
        for part in ["Sat", "28", "Mar"] { XCTAssertTrue(saturday.contains(part), saturday) }
    }

    func testTimesAreOnTheTwentyFourHourClock() {
        XCTAssertTrue(allTexts.contains("Sent to Health at 15:05"))
        for text in allTexts where text.hasPrefix("Sent to Health") {
            XCTAssertNotNil(text.range(of: #" at \d\d:\d\d$"#, options: .regularExpression), text)
            XCTAssertFalse(text.contains("AM") || text.contains("PM"), text)
        }
    }

    func testStepsNoteNamesWatchOrIPhone() {
        XCTAssertTrue(HealthWording.stepsNoteBody.contains("Apple Watch or iPhone"))
    }

    func test_W1_wellnessWordingAcrossGeneratedLinesAndFallbacks() throws {
        var lines = allTexts + DoctorReportWording.all + AllDaysWording.all + MorningFeeling.allCases.map(\.label)
        lines += [DriftNotice.title, DriftNotice.body, DriftNotice.footer, CheckInFirst.prompt,
                  CheckInFirst.waitingLine, CheckInFirst.spokenCovered, CheckInFirst.skip,
                  WeekReviewWording.waiting, WeekReviewWording.caption, WeekReminder.body]
        for n in 0..<WeekReview.minWeekDays { lines.append(WeekReviewWording.notEnough(daysWithData: n)) }
        let readings = [nil, 1.0, 2.0, 3.0, 4.0, 5.0].map {
            OvernightChange.Reading(value: $0, usual: 2.0...4.0)
        }
        for hr in readings {
            for hrv in readings {
                for temp in readings {
                    if let text = OvernightChange.sentence(day: "2026-11-17", asleepMinutes: nil, nights: [],
                                                           restingHR: hr, hrv: hrv, temperature: temp) {
                        lines.append(text)
                    }
                    for minutes in [nil, 300, 420, 540] {
                        if let text = OvernightChange.sentence(
                            readiness: 90, parts: [(name: "resting_hr", value: 100), (name: "hrv", value: 95)], flagged: [],
                            asksAboutRingFit: false, basis: nil, learning: false, day: "2026-11-17", asleepMinutes: minutes,
                            nights: (10...16).map { .init(iso: "2026-11-\($0)", asleepMinutes: 420) },
                            restingHR: hr, hrv: hrv, temperature: temp) { lines.append(text) }
                    }
                }
            }
        }
        let banned = try NSRegularExpression(pattern:
            #"(?i)\b(diag[n]os\w*|disease\w*|illness\w*|ill|sick\w*|infect\w*|fever|covid|flu|treat\w*|symptom\w*|abnormal)\b"#)
        for text in lines {
            XCTAssertFalse(text.isEmpty)
            XCTAssertNil(banned.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), text)
        }
    }

    func testWellnessWordingOnly() {
        // One letter of some words in brackets, so this file does not hold the words it keeps out.
        for text in allTexts {
            XCTAssertFalse(text.contains("\u{2014}"), text)
            XCTAssertNil(text.range(of: #"(?i)docto[r]"#, options: .regularExpression), text)
            XCTAssertFalse(text.lowercased().contains("accura"), text)
            XCTAssertNil(text.range(of: #"(?i)\b(diag[n]os\w*|disease\w*|illness\w*|treat\w*|symptom\w*|medica[l])\b"#,
                                    options: .regularExpression), text)
        }
    }
}
