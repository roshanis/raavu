import XCTest
@testable import RingDiaryCore

final class CheckInFirstTests: XCTestCase {
    private func waits(enabled: Bool = true, isToday: Bool = true, sample: Bool = false,
                       answer: CheckInFirst.Answer = .notYet, skipped: String = "") -> Bool {
        CheckInFirst.waits(enabled: enabled, isToday: isToday, sample: sample, answer: answer,
                           skippedDay: skipped, day: "2026-12-13")
    }

    func testOffUnlessTurnedOn() {
        XCTAssertFalse(waits(enabled: false))
        XCTAssertTrue(waits())
    }

    func testOnlyTodayAndNeverInSampleMode() {
        XCTAssertFalse(waits(isToday: false))
        XCTAssertFalse(waits(sample: true))
    }

    func testAnAnswerOrASkipShowsThePage() {
        XCTAssertFalse(waits(answer: .answered))
        XCTAssertFalse(waits(skipped: "2026-12-13"))
        // Yesterday's skip does not carry over.
        XCTAssertTrue(waits(skipped: "2026-12-12"))
    }

    func testAnUnreadableFileNeverHoldsThePageBack() {
        XCTAssertFalse(waits(answer: .unreadable))
        // Before the file is read the numbers stay covered, so they never flash first.
        XCTAssertTrue(waits(answer: .unknown))
    }

    func testAnAnswerCountsOnlyForTheDayItWasReportedFor() {
        XCTAssertEqual(CheckInFirst.answer(for: "2026-12-13", reportedDay: "2026-12-13", reported: .answered), .answered)
        // Yesterday's answer never uncovers today, not even for one frame.
        XCTAssertEqual(CheckInFirst.answer(for: "2026-12-13", reportedDay: "2026-12-12", reported: .answered), .unknown)
        XCTAssertEqual(CheckInFirst.answer(for: "2026-12-13", reportedDay: nil, reported: .answered), .unknown)
        XCTAssertTrue(waits(answer: CheckInFirst.answer(for: "2026-12-13", reportedDay: "2026-12-12", reported: .answered)))
    }

    func testClearingAnAnswerDoesNotCoverNumbersAlreadySeen() {
        XCTAssertTrue(CheckInFirst.clearedAfterAnswer(was: .answered, now: .notYet))
        XCTAssertFalse(CheckInFirst.clearedAfterAnswer(was: .unknown, now: .notYet))
        XCTAssertFalse(CheckInFirst.clearedAfterAnswer(was: .answered, now: .answered))
    }

    /// "before" is only said when nothing of Raavu's can have shown that morning's score.
    func testTheOrderOfAnAnswerAndTheScore() {
        func order(covered: Bool = true, scoreShown: Bool = false, openDay: String = "2026-12-12", widget: Bool = false) -> CheckInOrder? {
            CheckInFirst.order(day: "2026-12-13", covered: covered, scoreShown: scoreShown, openDay: openDay, widget: widget)
        }
        XCTAssertEqual(order(), .before)
        XCTAssertEqual(order(openDay: "2026-11-30"), .before)
        XCTAssertNil(order(openDay: "2026-12-13"), "Trends, a skip, or the page before a relaunch")
        XCTAssertNil(order(openDay: "2026-12-14"), "the clock went back a day")
        XCTAssertNil(order(openDay: ""), "0.7.0 may have shown it this morning")
        XCTAssertNil(order(widget: true))
        XCTAssertEqual(order(covered: false, scoreShown: true), .after)
        XCTAssertEqual(order(covered: false, scoreShown: true, openDay: "", widget: true), .after)
        XCTAssertNil(order(covered: false), "a page without a score")
    }

    /// What Today has open: nothing while today's page is covered, and any other way to the numbers counts.
    func testTheDayWhoseScoresAreOpen() {
        func open(_ source: TodaySource = .ring, today: String? = "2026-12-13", selected: String? = nil, asking: Bool = false,
                  summary: Bool = false, waits: Bool = true) -> String? {
            CheckInFirst.openDay(source: source, clockDay: "2026-12-14", today: today, selected: selected, asking: asking, summary: summary) {
                XCTAssertEqual($0, today ?? "2026-12-14")
                return waits
            }
        }
        XCTAssertNil(open())
        XCTAssertNil(open(selected: "2026-12-13"))
        XCTAssertEqual(open(waits: false), "2026-12-13", "past midnight the page still shows the day before")
        XCTAssertEqual(open(selected: "2026-12-10"), "2026-12-13", "an earlier day's page")
        XCTAssertEqual(open(asking: true), "2026-12-13")
        // Before the day list is read.
        XCTAssertNil(open(today: nil, waits: false))
        XCTAssertNil(open(today: nil, summary: true))
        XCTAssertEqual(open(today: nil, summary: true, waits: false), "2026-12-14")
        // The Mac's summary has no cover.
        XCTAssertEqual(open(.mac, today: nil), "2026-12-14")
        XCTAssertNil(open(TodaySource.none, today: nil, waits: false))
    }

    /// Seen on the 13th, then a flight west and a look on the 12th again: the 13th stays.
    func testTheOpenDayGoesBackOnlyFromAWrongClock() {
        XCTAssertEqual(CheckInFirst.noted("2026-12-13", was: ""), "2026-12-13")
        XCTAssertEqual(CheckInFirst.noted("2026-12-13", was: "2026-12-12"), "2026-12-13")
        XCTAssertEqual(CheckInFirst.noted("2026-12-12", was: "2026-12-13"), "2026-12-13")
        XCTAssertEqual(CheckInFirst.noted("2026-12-11", was: "2026-12-13"), "2026-12-13")
        XCTAssertEqual(CheckInFirst.noted("2026-12-10", was: "2026-12-13"), "2026-12-10")
        XCTAssertEqual(CheckInFirst.noted("2026-12-12", was: "2027-12-12"), "2026-12-12")
        XCTAssertEqual(CheckInFirst.noted("2026-12-12", was: "soon"), "2026-12-12")
    }

    func testWordingStaysPlain() {
        XCTAssertEqual(CheckInFirst.prompt, "How did you feel this morning?")
        for text in [CheckInFirst.prompt, CheckInFirst.waitingLine, CheckInFirst.skip, CheckInFirst.spokenCovered,
                     CheckInFirst.switchTitle, CheckInFirst.switchNote] {
            for word in ["diagnos", "treat", "normal", "must"] {
                XCTAssertFalse(text.lowercased().contains(word), text)
            }
        }
    }
}
