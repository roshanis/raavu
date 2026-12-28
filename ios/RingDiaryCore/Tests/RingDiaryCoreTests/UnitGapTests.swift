import Foundation
import XCTest
@testable import RingDiaryCore

/// A length of time as the phone shows it, for this target's tests: `text` with the phone's gap
/// (`Wording.unitGap`) in place of each plain space, so a test says `gapped("7 h 05 m")` for the text
/// on the screen. `UnitGapTests` says what the gap is, with the character written out.
func gapped(_ text: String) -> String {
    text.replacingOccurrences(of: " ", with: Wording.unitGap)
}

/// The gap between a number and its unit in a length of time ("0 m", not "0m", which read as "Om").
final class UnitGapTests: XCTestCase {
    /// A number glued to "h", "m" or "s": what no length on the phone may look like. Parts with nothing
    /// between them ("7h05m") are one glued length.
    private static let glued = #"(?<![\p{L}\p{N}])\d+(?:\.\d+)?[hms](?:\d+[hms])*(?![\p{L}\p{N}])"#

    private func isGlued(_ text: String) -> Bool {
        text.range(of: Self.glued, options: .regularExpression) != nil
    }

    /// `text` without any space, plain or no-break: what a change of gaps alone leaves as it was.
    private func squeezed(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{00A0}", with: "")
    }

    /// `texts` as the phone shows them, and those of them that still hold a glued length (sorted).
    private func shown(_ texts: [String]) -> (all: [String], glued: [String]) {
        let all = texts.map { Wording.spacedDurations($0) }
        return (all, all.filter { isGlued($0) }.sorted())
    }

    /// Every text among a JSON value's values, at any depth (never a key).
    private func everyText(in json: Any) -> [String] {
        if let text = json as? String { return [text] }
        if let object = json as? [String: Any] { return object.values.flatMap { everyText(in: $0) } }
        if let list = json as? [Any] { return list.flatMap { everyText(in: $0) } }
        return []
    }

    func testTheGapIsANoBreakSpace() {
        // Written out here: the other tests lean on `gapped`, which would follow a change of the gap.
        XCTAssertEqual(Wording.unitGap, "\u{00A0}")
        XCTAssertEqual(gapped("7 h 05 m"), "7\u{00A0}h\u{00A0}05\u{00A0}m")
        XCTAssertTrue(isGlued("Awake 0m"))
        XCTAssertTrue(isGlued("7h 54m"))
        XCTAssertTrue(isGlued("target 3h+"))
        XCTAssertTrue(isGlued("Wait 90s"))
        XCTAssertTrue(isGlued("Awake 7h05m"))
        XCTAssertTrue(isGlued("done in 1h30m15s"))
        XCTAssertFalse(isGlued("0\u{00A0}m"))
        XCTAssertFalse(isGlued("45 min, 42 ms, 3 bpm, 08:15, 6.5 thousand"))
    }

    func testThePhonesOwnLengthsHaveTheGap() {
        // The stage rows of the Last night card: "Awake 0m" was the one that read as "Om".
        XCTAssertEqual(DashboardWording.shortDuration(0), "0\u{00A0}m")
        XCTAssertEqual(DashboardWording.shortDuration(7), "7\u{00A0}m")
        XCTAssertEqual(DashboardWording.shortDuration(60), "1\u{00A0}h")
        XCTAssertEqual(DashboardWording.shortDuration(117), "1\u{00A0}h\u{00A0}57\u{00A0}m")
        XCTAssertEqual(DashboardWording.shortDuration(-5), "0\u{00A0}m")
        // "Asleep 7 h 54 m".
        XCTAssertEqual(Wording.duration(minutes: 474), "7\u{00A0}h\u{00A0}54\u{00A0}m")
        XCTAssertEqual(Wording.duration(minutes: 0), "0\u{00A0}h\u{00A0}00\u{00A0}m")
        XCTAssertNil(Wording.duration(minutes: -1))
        // The guides under the stages.
        XCTAssertEqual(DashboardWording.stageLine("light", minutes: 248, asleep: 400).text,
                       "62% · target 3\u{00A0}h+")
        XCTAssertEqual(DashboardWording.stageLine("awake", minutes: 0, asleep: 400).text,
                       "0% · target under 30\u{00A0}m")
    }

    /// Lines RingDiaryCore words itself with a length of time in them, from each of its formatters that
    /// writes one: none has a number glued to its unit, and each has the gap. (The lines are picked by
    /// hand; tests/test_ios_project.py reads the source of every text for a glued unit.)
    func testNoLineOfThePhonesOwnGluesANumberToItsUnit() {
        var lines: [String] = []
        for minutes in [0, 1, 7, 30, 59, 60, 61, 117, 180, 474, 600, 1439] {
            lines.append(DashboardWording.shortDuration(minutes))
            lines.append(Wording.duration(minutes: minutes) ?? "")
        }
        lines.append(DashboardWording.stageLine("light", minutes: 45, asleep: 400).text)
        lines.append(DashboardWording.stageLine("awake", minutes: 45, asleep: 400).text)
        lines.append(SleepBalanceWording.debtValue(45) ?? "")
        lines.append(SleepBalanceWording.debtValue(200) ?? "")
        let debt = SleepBalanceWording.debtCaption(debt: 110, nights: 7, need: 465, needIsPersonal: true)
        lines.append(debt)
        lines.append(SleepBalanceWording.debtCaption(debt: 400, nights: 7, need: 480, needIsPersonal: false))
        lines.append(SleepBalanceWording.regularityCaption(score: 43, spread: 58, nights: 5))
        lines.append(SleepBalanceWording.spoken(debt: 200, regularity: 80, nights: 7))
        lines.append(TonightBedtime.line(wakeMinute: 450, needMinutes: 457, debtMinutes: 95, bodySignals: false,
                                         advice: .none, lastBedISO: nil)?.caption ?? "")
        let tag = TagComparison.sentence(TagComparison.Comparison(
            measure: .inBed, tagged: 375, other: 450, taggedNights: 8, otherNights: 21, limit: 51, direction: .lower))
        lines.append(tag)
        lines.append(WeekReviewWording.amount(.asleep, 425))
        lines.append(WeekReviewWording.change(.asleep, 25, higher: true))
        lines.append(WeekReviewWording.change(.asleep, 30, higher: false))
        let strain = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 145, durationMinutes: 30)])
        XCTAssertGreaterThan(strain.cardioMinutes, 0)
        let cardio = CardioStrainWording.summaryLine(strain: strain, target: .forDay(readiness: 86))
        lines.append(cardio)
        // This test's own list, 24 lengths from the two formatters and 14 lines: a line dropped from it,
        // or one added without a look at what it should read, is noticed.
        XCTAssertEqual(lines.count, 38)
        for line in lines {
            XCTAssertFalse(line.isEmpty)
            XCTAssertFalse(isGlued(line), line)
            XCTAssertTrue(line.contains("\u{00A0}"), line)
        }
        // The stage lines with no length of time in them have nothing glued either.
        XCTAssertFalse(isGlued(DashboardWording.stageLine("deep", minutes: 45, asleep: 400).text))
        XCTAssertFalse(isGlued(DashboardWording.stageLine("rem", minutes: 45, asleep: 400).text))
        // Three of the lines in full, with the gap written out.
        XCTAssertEqual(debt, "Low: a little short over the last 7 nights. Measured against a need of "
            + "7\u{00A0}h\u{00A0}45\u{00A0}m a night (the middle length of your nights in the 4 weeks before the last "
            + "7 days, kept between 7\u{00A0}h and 9\u{00A0}h).")
        XCTAssertEqual(tag, "Time in bed was shorter on the 8 nights after: 6\u{00A0}h\u{00A0}15\u{00A0}m, "
            + "against 7\u{00A0}h\u{00A0}30\u{00A0}m on 21 other nights.")
        XCTAssertTrue(cardio.contains(", \(strain.cardioMinutes)\u{00A0}m aerobic+). "), cardio)
    }

    /// The note and the score lines arrive worded with the Mac's form ("7h 54m"): shown with the gap.
    func testWordedTextsAreShownWithTheGap() {
        XCTAssertEqual(Wording.spacedDurations("Your ring's sleep record last night was 7h 54m, from 01:49 to 09:43."),
                       "Your ring's sleep record last night was 7\u{00A0}h\u{00A0}54\u{00A0}m, from 01:49 to 09:43.")
        XCTAssertEqual(Wording.spacedDurations("6h 10m asleep. Held back by short night (6h 10m vs 7h+ target) "
                                                   + "and low REM (45 min). An earlier bedtime tonight would help."),
                       "6\u{00A0}h\u{00A0}10\u{00A0}m asleep. Held back by short night "
                           + "(6\u{00A0}h\u{00A0}10\u{00A0}m vs 7\u{00A0}h+ target) and low REM (45 min). "
                           + "An earlier bedtime tonight would help.")
        // a night over 9 hours: the target is a range with a dash (U+2013), and its "9h" gets the gap too
        XCTAssertEqual(Wording.spacedDurations("10h 30m asleep. Held back by long night (10h 30m vs 7\u{2013}9h target)."),
                       "10\u{00A0}h\u{00A0}30\u{00A0}m asleep. Held back by long night "
                       + "(10\u{00A0}h\u{00A0}30\u{00A0}m vs 7\u{2013}9\u{00A0}h target).")
        XCTAssertEqual(Wording.spacedDurations("0h 00m"), "0\u{00A0}h\u{00A0}00\u{00A0}m")
        XCTAssertEqual(Wording.spacedDurations("12h 30m, usually 7h 05m."),
                       "12\u{00A0}h\u{00A0}30\u{00A0}m, usually 7\u{00A0}h\u{00A0}05\u{00A0}m.")
        XCTAssertEqual(Wording.spacedDurations("about 1.5h, under 48h"), "about 1.5\u{00A0}h, under 48\u{00A0}h")
        // A length straight after a colon or a full stop is one too (an old worded note can hold one).
        XCTAssertEqual(Wording.spacedDurations("was:7h 54m."), "was:7\u{00A0}h\u{00A0}54\u{00A0}m.")
        XCTAssertEqual(Wording.spacedDurations("A short night.6h 10m asleep, target:7h+"),
                       "A short night.6\u{00A0}h\u{00A0}10\u{00A0}m asleep, target:7\u{00A0}h+")
        XCTAssertEqual(Wording.spacedDurations(""), "")
    }

    /// Only a length of time changes: clock times, decimals, other units, words and numbers stay as they
    /// came. So do minutes alone ("45m"), which the shared wording never writes (the last test here reads
    /// its texts for one).
    func testNothingElseInAWordedTextChanges() {
        for text in [
            "Good to go. Weakest contributor: HRV balance (85).",
            "11,860 steps: the Activity score's steps part is full.", "5,816 steps. The Activity score's steps part is full at 10,000.",
            "From 23:10 to 07:02.", "low REM (45 min)", "Resting heart rate 52 bpm, HRV 42 ms, 36.4 °C, 97%.",
            "Calibrating: 2 of 3 nights of baseline so far; resting HR, HRV and temperature join once it's complete.",
            "6.5 thousand", "the 14-day average", "7hours", "7hrs", "h7h", "a7h 05m", "1.5.7h", "23:30h", "7h05m",
            "at 23:30h 05m", "1.5.7h 05m", "45m", "under 30m", "90s",
            "7 h 54 m", "7\u{00A0}h\u{00A0}54\u{00A0}m", "3\u{00A0}h+", "No sleep recorded.",
        ] {
            XCTAssertEqual(Wording.spacedDurations(text), text, text)
        }
    }

    /// Done twice it is the same as done once, and it changes nothing but spaces.
    func testShowingAWordedTextTwiceChangesNothingMore() throws {
        let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/today-demo.json")
        let url = TestPaths.resolve(primary: primary,
                                    repoRelative: "ios/RingDiaryCore/Tests/RingDiaryCoreTests/Fixtures/today-demo.json")
        let summary = try TodaySummary.decode(Data(contentsOf: url))
        let lines = summary.days.flatMap { [$0.insights.sleep, $0.insights.readiness, $0.insights.activity] }
            .compactMap { $0 }
        // The sample data's own lines hold lengths in the shared form: a Sleep line starts "7h 08m asleep."
        // Checked before the note below joins them, which holds two lengths of its own.
        XCTAssertTrue(lines.contains { isGlued($0) })
        let texts = lines + ["Your ring's sleep record last night was 7h 15m, from 23:30 to 06:45. That is close "
            + "to your usual 7h 05m. Yesterday came to 6,000 steps."]
        for text in texts {
            let once = Wording.spacedDurations(text)
            XCTAssertFalse(isGlued(once), once)
            XCTAssertEqual(Wording.spacedDurations(once), once)
            XCTAssertEqual(squeezed(once), squeezed(text))
        }
    }

    /// The shared wording's own texts, as RingKit's golden files hold them (written by the Mac's code, and
    /// held to RingKit's by RingKit's tests): the score lines and the morning notes, and notes an older version
    /// worded with AI. Shown through
    /// `spacedDurations`, none keeps a number glued to its unit. A new shape from the shared wording, such
    /// as minutes alone ("45m") or seconds ("90s"), fails here until `spacedDurations` knows it.
    func testNoLengthInTheSharedWordingsOwnTextsStaysGlued() throws {
        // What the check finds when a text holds a shape `spacedDurations` does not know: minutes alone
        // and seconds stay as they came, so they are found.
        XCTAssertEqual(shown(["7h 54m asleep.", "Awake 45m.", "Wait 90s.", "under 30m"]).glued,
                       ["Awake 45m.", "Wait 90s.", "under 30m"])
        let primaryGolden = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../RingKit/Tests").standardized
        let golden = TestPaths.resolve(primary: primaryGolden, repoRelative: "ios/RingKit/Tests")
        var files: [(name: String, texts: [String])] = []
        // Days with their scores, score lines and notes, and the phone's day pages: every text in each file.
        for name in ["RingScoresTests/Golden/demo.json", "RingScoresTests/Golden/handmade.json",
                     "RingScoresTests/Golden/range.json", "RingKitTests/Golden/dashboard.json",
                     "RingKitTests/Golden/e2e.json"] {
            let file = try JSONSerialization.jsonObject(with: Data(contentsOf: golden.appendingPathComponent(name)))
            files.append((name: name, texts: everyText(in: file)))
        }
        // Notes that Claude or Apple Intelligence worded before 0.6.0, in the shapes a saved summary can still
        // hold (made up): they are shown as they are, with the gap.
        files.append((name: "old worded notes", texts: [
            "Your ring's sleep record last night was 7h 15m, from 23:30 to 06:45.",
            "Your ring's sleep record last night was 4h 50m, a short night, shorter than your usual 7h 15m.",
            "Last night your ring's sleep record was 6h 55m, close to your usual 7h 05m. "
                + "Yesterday came to 6,912 steps, about your usual.",
            "From 01:55 to 06:45, your ring's sleep record was 4h 50m. An earlier night tonight may help.",
            "Your sleep record was 10h 05m, longer than your usual 7h 26m, and you went to bed later than your usual 23:35.",
        ]))
        for (name, texts) in files {
            let distinct = Set(texts).sorted()
            let (all, glued) = shown(distinct)
            XCTAssertEqual(Array(glued.prefix(3)), [], "\(name): \(glued.count) texts keep a glued length")
            // The file holds lengths, and the gap changed nothing in them but spaces, once and for all.
            var changed = 0
            for (text, once) in zip(distinct, all) where once != text {
                changed += 1
                XCTAssertEqual(squeezed(once), squeezed(text), name)
                XCTAssertEqual(Wording.spacedDurations(once), once, name)
            }
            XCTAssertGreaterThanOrEqual(changed, 5, name)
        }
    }
}
