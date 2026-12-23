import Foundation
import XCTest
@testable import RingDiaryCore

/// "Tonight's bedtime" on the Last night card (docs/SCORES.md "Sleep debt and regularity").
final class TonightBedtimeTests: XCTestCase {
    /// The line with nothing else on the page speaking of bedtime, unless a test says otherwise.
    private func line(wake: Int? = 450, need: Int = 480, debt: Int? = 60, body: Bool = false,
                      advice: TonightBedtime.Advice = .none, lastBed: String? = nil) -> TonightBedtime.Line? {
        TonightBedtime.line(wakeMinute: wake, needMinutes: need, debtMinutes: debt, bodySignals: body,
                            advice: advice, lastBedISO: lastBed)
    }

    func testWakeUpTimeMinusNeedRoundedDown() {
        XCTAssertEqual(TonightBedtime.minute(wakeMinute: 450, needMinutes: 480), 23 * 60 + 30)
        // 07:30 less 7h 37m is 23:53: rounded down to 23:50, so the night it leaves is never shorter on the clock.
        XCTAssertEqual(TonightBedtime.minute(wakeMinute: 450, needMinutes: 457), 23 * 60 + 50)
        // Every wake-up time the Ring tab offers (05:00 to 10:00) with the need's ends (7 to 9 hours).
        XCTAssertEqual(TonightBedtime.minute(wakeMinute: 300, needMinutes: 540), 20 * 60)
        XCTAssertEqual(TonightBedtime.minute(wakeMinute: 600, needMinutes: 420), 3 * 60)
        // Across midnight both ways.
        XCTAssertEqual(TonightBedtime.minute(wakeMinute: 465, needMinutes: 450), 15)
        XCTAssertEqual(TonightBedtime.minute(wakeMinute: 450, needMinutes: 465), 23 * 60 + 45)
        for wake in AutoSyncPolicy.wakeChoices {
            for need in stride(from: 420, through: 540, by: 1) {
                let bed = TonightBedtime.minute(wakeMinute: wake, needMinutes: need)
                XCTAssertTrue((0..<1440).contains(bed))
                XCTAssertEqual(bed % 5, 0)
                // The night from the bedtime to the wake-up time is the need, or up to 4 minutes more.
                let night = ((wake - bed) % 1440 + 1440) % 1440
                XCTAssertTrue((need...(need + 4)).contains(night), "\(wake) \(need) \(bed)")
            }
        }
    }

    func testLine() {
        let usual = line(need: 457, debt: 95)
        XCTAssertEqual(usual, TonightBedtime.Line(
            minute: 23 * 60 + 50, value: "23:50",
            caption: "The \(gapped("7 h 37 m")) sleep need, counted back from the 07:30 wake-up time in Ring tab > Settings."))
        // What VoiceOver reads after the title.
        XCTAssertEqual(usual?.accessibilityValue,
                       "23:50. The \(gapped("7 h 37 m")) sleep need, counted back from the 07:30 wake-up time in Ring tab > Settings.")
        // The 8 h default reads the same way: the need is the one Sleep debt above it uses.
        let start = line(wake: 390, need: 480, debt: 0)
        XCTAssertEqual(start?.value, "22:30")
        XCTAssertEqual(start?.caption, "The \(gapped("8 h")) sleep need, counted back from the 06:30 wake-up time in Ring tab > Settings.")
        // A need held at the 7 h floor: no word about anyone's usual night.
        XCTAssertEqual(line(need: 420)?.caption,
                       "The \(gapped("7 h")) sleep need, counted back from the 07:30 wake-up time in Ring tab > Settings.")
    }

    /// Debt does not move it: long nights do not pay debt back, so there is no "payback" to add.
    func testDebtDoesNotMoveIt() {
        let none = line(debt: 0)
        for debt in [1, 29, 30, 45, 119, 120, 301, 900] {
            XCTAssertEqual(line(debt: debt), none, "\(debt)")
            // With last night's bedtime after it, a moderate or high debt leaves it as it is too.
            XCTAssertEqual(line(debt: debt, lastBed: "2026-11-17T00:10"), none, "\(debt)")
        }
        XCTAssertEqual(none?.value, "23:30")
    }

    func testWhenItIsLeftOut() {
        XCTAssertNotNil(line())
        XCTAssertNil(line(wake: nil))           // not today's page
        XCTAssertNil(line(debt: nil))           // fewer than 4 of the last 7 nights
        XCTAssertNil(line(body: true))          // the note's body-signals day
        XCTAssertNil(line(need: 0))
        XCTAssertNil(line(need: 1440))
        // A wake minute outside the day is read on the clock (the app passes 05:00 to 10:00 only).
        XCTAssertEqual(line(wake: 450 + 1440), line())
        XCTAssertEqual(line(wake: -30)?.caption,
                       "The \(gapped("8 h")) sleep need, counted back from the 23:30 wake-up time in Ring tab > Settings.")
    }

    /// Never a second bedtime that points another way from the note, the Sleep card or Sleep debt.
    func testItAgreesWithTheOtherBedtimeLines() {
        // The note says to go to bed around the usual time: that is the page's bedtime line.
        XCTAssertNil(line(advice: .usualTime))
        XCTAssertNil(line(advice: .usualTime, lastBed: "2026-11-17T01:15"))
        // An earlier night (the note or the Sleep card): shown only when 23:30 is earlier than last night.
        XCTAssertEqual(line(advice: .earlier, lastBed: "2026-11-16T23:45")?.value, "23:30")
        XCTAssertEqual(line(advice: .earlier, lastBed: "2026-11-17T00:10")?.value, "23:30")   // across midnight
        XCTAssertNil(line(advice: .earlier, lastBed: "2026-11-16T23:30"))   // the same time is not earlier
        XCTAssertNil(line(advice: .earlier, lastBed: "2026-11-16T23:00"))
        XCTAssertNil(line(advice: .earlier, lastBed: "2026-11-16T22:00"))
        // An early bedtime counted back across midnight is still compared on the evening side of noon.
        XCTAssertEqual(line(wake: 300, need: 540, advice: .earlier, lastBed: "2026-11-16T22:15")?.value, "20:00")
        XCTAssertNil(line(wake: 600, need: 420, advice: .earlier, lastBed: "2026-11-17T02:30"))   // 03:00
        // Sleep debt from 2 hours says early nights help: the same rule. Under 2 hours it says nothing.
        XCTAssertNil(line(debt: 120, lastBed: "2026-11-16T23:00"))
        XCTAssertNil(line(debt: 301, lastBed: "2026-11-16T23:00"))
        XCTAssertEqual(line(debt: 119, lastBed: "2026-11-16T23:00")?.value, "23:30")
        XCTAssertEqual(line(debt: 120, lastBed: "2026-11-16T23:40")?.value, "23:30")
        // No sleep record last night: nothing to compare with.
        XCTAssertEqual(line(debt: 200, lastBed: nil)?.value, "23:30")
        XCTAssertEqual(line(debt: 200, lastBed: "not a time")?.value, "23:30")
    }

    /// A fact counted from two numbers, worded as one: no advice words, no claim about debt or anyone's usual.
    func testWordingSaysWhatItIs() {
        let texts = [TonightBedtime.title]
            + [457, 480, 420, 540].compactMap { line(need: $0, debt: 200)?.caption }
        XCTAssertEqual(texts.count, 5)
        for t in texts {
            for w in ["debt", "trim", "pay", "recover", "should", "must", "help", "usual", "\u{2014}"] {
                XCTAssertFalse(t.lowercased().contains(w), "\(t) contains \(w)")
            }
        }
    }
}
