// What the Apple Health card shows, and reading the last run's stored report. Fixed dates only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class HealthCardTests: XCTestCase {
    private let gb = Locale(identifier: "en_GB")
    private let now = ISO8601DateFormatter().date(from: "2026-11-18T20:00:00Z")!
    /// 2026-11-18T13:45:00Z, 07:45 in Chicago.
    private let morning: Int64 = 1_795_009_500

    private var chicago: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }

    private func card(available: Bool = true, on: Bool = true, noteSeen: Bool = true,
                      sleep: HealthShare = .allowed, steps: HealthShare = .allowed, lastRun: HealthLastRun? = nil,
                      work: HealthWorkQueue.Work? = nil, removal: HealthRemoval? = nil,
                      leftAlone: String? = nil) -> HealthCard {
        HealthCard.make(available: available, healthSwitch: HealthSwitch(on: on, stepsNoteSeen: noteSeen),
                        sleep: sleep, steps: steps, lastRun: lastRun, work: work, removal: removal, leftAlone: leftAlone, now: now,
                        calendar: chicago, locale: gb)
    }

    private func texts(_ card: HealthCard) -> [String] { card.lines.map(\.text) }

    // MARK: the card

    func testNotAvailableShowsOnlyThatLineAndNoSwitch() {
        for on in [false, true] {
            let c = card(available: false, on: on, steps: .refused, lastRun: HealthLastRun(at: morning, failed: true),
                         work: .run, removal: HealthRemoval(removed: 3, failed: false))
            XCTAssertFalse(c.showsSwitch)
            XCTAssertNil(c.footer)
            XCTAssertEqual(c.lines, [HealthCardLine("Apple Health isn't available on this device.", .quiet)])
            XCTAssertFalse(c.showsRemove)
            XCTAssertFalse(c.showsAboutSteps)
        }
    }

    func testOffShowsTheOffFooterAndNoStatus() {
        let c = card(on: false, lastRun: HealthLastRun(at: morning, failed: false, clockSkips: 2))
        XCTAssertTrue(c.showsSwitch)
        XCTAssertFalse(c.switchOn)
        XCTAssertTrue(c.switchEnabled)
        XCTAssertEqual(c.footer, HealthWording.footerOff)
        XCTAssertEqual(c.lines, [])
    }

    func testOnNotSentYet() {
        let c = card()
        XCTAssertEqual(c.footer, HealthWording.footerOn())
        XCTAssertEqual(texts(c), ["Not sent yet. It sends the next time you open Raavu.",
                                  "Sending sleep and steps."])
    }

    func testOnSentToday() {
        let c = card(lastRun: HealthLastRun(at: morning, failed: false))
        XCTAssertEqual(c.lines, [HealthCardLine("Sent to Health at 07:45", .quiet),
                                 HealthCardLine("Sending sleep and steps.", .quiet)])
    }

    func testOnSentAnEarlierDay() {
        let c = card(steps: .refused, lastRun: HealthLastRun(at: morning - 4 * 86_400, failed: false))
        XCTAssertEqual(texts(c), ["Sent to Health on " + DashboardWording.longDay("2026-11-14", locale: gb) + " at 07:45",
                                  "Sending sleep only.", HealthWording.removeLimit])
    }

    func testWhichKindsAreSent() {
        XCTAssertEqual(texts(card(sleep: .allowed, steps: .notAsked)).last, "Sending sleep only.")
        XCTAssertEqual(texts(card(sleep: .refused, steps: .allowed)),
                       ["Not sent yet. It sends the next time you open Raavu.", "Sending steps only.",
                        HealthWording.removeLimit])
    }

    func testNeitherKindAllowed() {
        for (sleep, steps) in [(HealthShare.refused, HealthShare.refused), (.notAsked, .notAsked), (.refused, .notAsked)] {
            let c = card(sleep: sleep, steps: steps, lastRun: HealthLastRun(at: morning, failed: true, clockSkips: 3))
            XCTAssertEqual(c.lines, [HealthCardLine(HealthWording.notAllowed, .problem)], "\(sleep) \(steps)")
            XCTAssertFalse(c.showsRemove, "\(sleep) \(steps)")
        }
    }

    func testAFailedLastRunShowsTheFailureLineInsteadOfTheTime() {
        let c = card(lastRun: HealthLastRun(at: morning, failed: true))
        XCTAssertEqual(c.lines, [HealthCardLine(HealthWording.failed, .problem),
                                 HealthCardLine("Sending sleep and steps.", .quiet)])
    }

    func testClockChangeLineOnlyWhenTheLastRunLeftTimesOut() {
        XCTAssertEqual(texts(card(lastRun: HealthLastRun(at: morning, failed: false, clockSkips: 2))),
                       ["Sent to Health at 07:45", "Sending sleep and steps.",
                        "Some times around a clock change were left out."])
        XCTAssertEqual(texts(card(lastRun: HealthLastRun(at: morning, failed: true, clockSkips: 1))).last,
                       "Some times around a clock change were left out.")
        XCTAssertEqual(texts(card(lastRun: HealthLastRun(at: morning, failed: false, clockSkips: 0))).count, 2)
    }

    func testWhileARunIsInProgress() {
        let c = card(lastRun: HealthLastRun(at: morning, failed: true), work: .run)
        XCTAssertEqual(c.lines.first, HealthCardLine("Sending to Health…", .working))
        XCTAssertFalse(c.lines.contains { $0.text == HealthWording.failed })
        XCTAssertTrue(c.switchEnabled)       // turning off stops the next runs
        XCTAssertTrue(c.showsRemove)
        XCTAssertFalse(c.removeEnabled)      // Remove waits until the run has ended
        XCTAssertFalse(c.removing)
    }

    func testRemoveShownWhileAnyKindIsAllowedSwitchOnOrOff() {
        for on in [false, true] {
            XCTAssertTrue(card(on: on, sleep: .allowed, steps: .refused).showsRemove)
            XCTAssertTrue(card(on: on, sleep: .notAsked, steps: .allowed).showsRemove)
            XCTAssertFalse(card(on: on, sleep: .refused, steps: .notAsked).showsRemove)
            XCTAssertTrue(card(on: on).removeEnabled)
        }
    }

    func testWhileRemoving() {
        let c = card(on: false, work: .remove, removal: HealthRemoval(removed: 4, failed: false))
        XCTAssertTrue(c.removing)
        XCTAssertFalse(c.removeEnabled)
        XCTAssertFalse(c.switchEnabled)
        XCTAssertEqual(c.lines, [])
    }

    /// Days that Delete all my data left alone are said while they hold back sending, and nothing is called sent that
    /// was not.
    func testDaysLeftAlone() {
        func iso(_ days: Int, from date: Date? = nil) -> String {
            String(WallClock.isoMinute(chicago.date(byAdding: .day, value: days, to: date ?? now)!, timeZone: chicago.timeZone).prefix(10))
        }
        func card(_ days: Int, ranDaysAgo: Int? = 0, on: Bool = true, share: HealthShare = .allowed) -> HealthCard {
            let ran = ranDaysAgo.map { chicago.date(byAdding: .day, value: -$0, to: now)! }
            return self.card(on: on, sleep: share, steps: share,
                             lastRun: ran.map { HealthLastRun(at: Int64($0.timeIntervalSince1970), failed: false) },
                             leftAlone: iso(days))
        }
        func line(_ days: Int) -> String {
            "Raavu leaves everything in Health up to \(DashboardWording.longDay(iso(days), locale: gb)) as it is, because it can be from before you installed the app or deleted your data. Only later days are sent."
        }
        for days in [0, 2] {
            XCTAssertEqual(texts(card(days)), [HealthWording.nothingToSendYet, "Sending sleep and steps.", line(days)], "\(days)")
            XCTAssertEqual(texts(card(days, ranDaysAgo: nil)).first, HealthWording.nothingToSendYet)
        }
        // The last run was on a day that is left alone, the next one has something to send.
        XCTAssertEqual(texts(card(-1, ranDaysAgo: 1)).first, HealthWording.notSentYet)
        XCTAssertTrue(texts(card(-1)).first!.hasPrefix("Sent to Health at"))
        XCTAssertTrue(texts(card(-29)).contains(line(-29)), "the first day of the run's window")
        XCTAssertFalse(texts(card(-30)).contains { $0.contains("deleted your data") }, "older than what is sent anyway")
        XCTAssertFalse(texts(card(0, on: false)).contains { $0.contains("deleted your data") })
        XCTAssertFalse(texts(card(0, share: .refused)).contains { $0.contains("deleted your data") })
        // The footer doesn't promise the last 30 days then.
        XCTAssertTrue(card(-3).footer!.contains("for the days after \(DashboardWording.longDay(iso(-3), locale: gb)). It"))
        XCTAssertEqual(card(-30).footer, HealthWording.footerOn())
    }

    /// The window counts calendar days, also over the end of daylight saving time.
    func testTheLeftAloneWindowCountsCalendarDays() {
        // 30 November 2026, 23:30 in Chicago; the clocks went back on 1 November.
        let late = chicago.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 30))!
        func said(_ iso: String) -> Bool {
            texts(HealthCard.make(available: true, healthSwitch: HealthSwitch(on: true, stepsNoteSeen: true), sleep: .allowed,
                                  steps: .allowed, lastRun: nil, work: nil, removal: nil, leftAlone: iso, now: late,
                                  calendar: chicago, locale: gb)).contains { $0.contains("deleted your data") }
        }
        XCTAssertTrue(said("2026-11-01"))
        XCTAssertFalse(said("2026-10-31"))
        // And 00:30 on 30 March 2027, two weeks after they went forward.
        let early = chicago.date(from: DateComponents(year: 2027, month: 3, day: 30, hour: 0, minute: 30))!
        func saidEarly(_ iso: String) -> Bool {
            texts(HealthCard.make(available: true, healthSwitch: HealthSwitch(on: true, stepsNoteSeen: true), sleep: .allowed,
                                  steps: .allowed, lastRun: nil, work: nil, removal: nil, leftAlone: iso, now: early,
                                  calendar: chicago, locale: gb)).contains { $0.contains("deleted your data") }
        }
        XCTAssertTrue(saidEarly("2027-03-01"))
        XCTAssertFalse(saidEarly("2027-02-28"))
    }

    func testAfterRemoving() {
        XCTAssertEqual(card(on: false, removal: HealthRemoval(removed: 12, failed: false)).lines,
                       [HealthCardLine("Removed 12 entries from Health. Sending is off.", .done)])
        XCTAssertEqual(card(on: false, removal: HealthRemoval(removed: 1, failed: false)).lines,
                       [HealthCardLine("Removed 1 entry from Health. Sending is off.", .done)])
        XCTAssertEqual(texts(card(on: false, removal: HealthRemoval(removed: 5, failed: false, olderMayRemain: true))),
                       [HealthWording.removed(5), HealthWording.olderMayRemain])
        // Nothing found of a kind: said as that, never as "Removed 0 entries".
        XCTAssertEqual(card(on: false, removal: HealthRemoval(removed: 0, failed: false, foundNoSleep: true, foundNoSteps: true)).lines,
                       [HealthCardLine("Health found no sleep or steps from Raavu to remove. If you still see some there, delete it in the Health app.", .quiet)])
        XCTAssertEqual(texts(card(on: false, removal: HealthRemoval(removed: 5, failed: false, foundNoSteps: true))),
                       [HealthWording.removed(5), HealthWording.foundNone(HealthRemoval(removed: 5, failed: false, foundNoSteps: true))!])
        XCTAssertEqual(card(on: false, removal: HealthRemoval(removed: 5, failed: true)).lines,
                       [HealthCardLine(HealthWording.removeFailed, .problem)])
        // Switched on again, the removal's line is gone from the status lines.
        XCTAssertFalse(texts(card(on: true, removal: HealthRemoval(removed: 12, failed: false)))
            .contains("Removed 12 entries from Health. Sending is off."))
    }

    // MARK: what Remove cannot delete (added in part 3b)

    private let limit = HealthCardLine(HealthWording.removeLimit, .problem)

    func testRemoveLimitWithTheSwitchOnAndOneKindRefused() {
        XCTAssertEqual(card(sleep: .allowed, steps: .refused,
                            lastRun: HealthLastRun(at: morning, failed: false, clockSkips: 2)).lines,
                       [HealthCardLine("Sent to Health at 07:45", .quiet),
                        HealthCardLine("Sending sleep only.", .quiet),
                        HealthCardLine("Some times around a clock change were left out.", .quiet), limit])
        XCTAssertEqual(card(sleep: .refused, steps: .allowed, lastRun: HealthLastRun(at: morning, failed: true)).lines,
                       [HealthCardLine(HealthWording.failed, .problem), HealthCardLine("Sending steps only.", .quiet),
                        limit])
        // A run in progress does not hide it.
        XCTAssertEqual(card(sleep: .allowed, steps: .refused, work: .run).lines,
                       [HealthCardLine("Sending to Health\u{2026}", .working),
                        HealthCardLine("Sending sleep only.", .quiet), limit])
    }

    func testRemoveLimitAfterTheRemovalLineWithTheSwitchOff() {
        XCTAssertEqual(card(on: false, sleep: .refused, steps: .allowed,
                            removal: HealthRemoval(removed: 12, failed: false)).lines,
                       [HealthCardLine("Removed 12 entries from Health. Sending is off.", .done), limit])
        XCTAssertEqual(card(on: false, sleep: .allowed, steps: .refused,
                            removal: HealthRemoval(removed: 2, failed: true)).lines,
                       [HealthCardLine(HealthWording.removeFailed, .problem), limit])
    }

    func testRemoveLimitAloneWithTheSwitchOffAndNoRemoval() {
        for (sleep, steps) in [(HealthShare.refused, HealthShare.refused), (.refused, .notAsked), (.allowed, .refused)] {
            let c = card(on: false, sleep: sleep, steps: steps,
                         lastRun: HealthLastRun(at: morning, failed: true, clockSkips: 1))
            XCTAssertEqual(c.lines, [limit], "\(sleep) \(steps)")
        }
        XCTAssertFalse(card(on: false, sleep: .refused, steps: .refused).showsRemove)
    }

    func testNoRemoveLimitWithTheSwitchOnAndNeitherKindAllowed() {
        for (sleep, steps) in [(HealthShare.refused, HealthShare.refused), (.refused, .notAsked)] {
            XCTAssertEqual(card(sleep: sleep, steps: steps).lines,
                           [HealthCardLine(HealthWording.notAllowed, .problem)], "\(sleep) \(steps)")
        }
    }

    func testNoRemoveLimitForAKindNeverAsked() {
        for on in [false, true] {
            for (sleep, steps) in [(HealthShare.notAsked, HealthShare.notAsked), (.allowed, .notAsked),
                                   (.notAsked, .allowed), (.allowed, .allowed)] {
                let c = card(on: on, sleep: sleep, steps: steps, removal: HealthRemoval(removed: 3, failed: false))
                XCTAssertFalse(texts(c).contains(HealthWording.removeLimit), "\(on) \(sleep) \(steps)")
            }
        }
        XCTAssertEqual(card(on: false, sleep: .notAsked, steps: .notAsked).lines, [])
    }

    func testNoRemoveLimitWhileRemoving() {
        for (sleep, steps) in [(HealthShare.refused, HealthShare.allowed), (.allowed, .refused), (.refused, .refused)] {
            XCTAssertEqual(card(on: false, sleep: sleep, steps: steps, work: .remove,
                                removal: HealthRemoval(removed: 4, failed: false)).lines, [], "\(sleep) \(steps)")
            XCTAssertEqual(card(on: false, sleep: sleep, steps: steps, work: .remove).lines, [], "\(sleep) \(steps)")
        }
    }

    func testAboutStepsOnceTheNoteWasSeen() {
        XCTAssertFalse(card(on: false, noteSeen: false).showsAboutSteps)
        XCTAssertTrue(card(on: false, noteSeen: true).showsAboutSteps)
        XCTAssertTrue(card(on: true, noteSeen: true).showsAboutSteps)
    }

    // MARK: the stored last run

    func testTheLastRunReadsTheWholeReportsJSON() {
        // The keys RingHealth's HealthExportReport writes (its Codable form), in another order, with extras.
        let json = #"{"written":12,"replaced":1,"deleted":0,"unchanged":40,"skipped":3,"clockSkips":2,"groupsLeft":0,"failed":false,"at":1795009500}"#
        let run = HealthLastRun.stored(Data(json.utf8))
        XCTAssertEqual(run, HealthLastRun(at: morning, failed: false, clockSkips: 2))
        XCTAssertEqual(run?.startedAt, ISO8601DateFormatter().date(from: "2026-11-18T13:45:00Z"))
        let failed = #"{"at":1795009500,"written":0,"replaced":0,"deleted":0,"unchanged":0,"skipped":0,"clockSkips":0,"groupsLeft":5,"failed":true}"#
        XCTAssertEqual(HealthLastRun.stored(Data(failed.utf8))?.failed, true)
    }

    func testMissingOrUnreadableMeansNone() {
        XCTAssertNil(HealthLastRun.stored(nil))
        XCTAssertNil(HealthLastRun.stored(Data()))
        XCTAssertNil(HealthLastRun.stored(Data("not json".utf8)))
        XCTAssertNil(HealthLastRun.stored(Data("[]".utf8)))
        XCTAssertNil(HealthLastRun.stored(Data(#"{"failed":false}"#.utf8)))           // no start
        XCTAssertNil(HealthLastRun.stored(Data(#"{"at":1795009500}"#.utf8)))          // no failure flag
        XCTAssertNil(HealthLastRun.stored(Data(#"{"at":"today","failed":false}"#.utf8)))
        XCTAssertEqual(HealthLastRun.stored(Data(#"{"at":1795009500,"failed":false}"#.utf8))?.clockSkips, 0)
    }

    func testTheLastRunRoundTrips() throws {
        let run = HealthLastRun(at: morning, failed: true, clockSkips: 4)
        XCTAssertEqual(HealthLastRun.stored(try JSONEncoder().encode(run)), run)
    }
}
