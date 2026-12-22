// RingHealthTests: the clock-set log's text form, its cap of 200, the seed from the two older keys, and when
// `recording` puts that seed first.
// Source of truth: ClockSet's documented grammar (ClockSetLog.swift). Synthetic values only.
import XCTest
import RingHealth
import RingTime

final class ClockSetLogTests: XCTestCase {
    private func wall(_ text: String) -> WallSecond { WallSecond(iso: text)! }

    private func set(_ text: String, _ offset: Int) -> ClockSet {
        ClockSet(wall: wall(text), secondsFromGMT: offset)!
    }

    /// A different synthetic set for each `i`: one minute apart, offsets alternating.
    private func numbered(_ i: Int) -> ClockSet {
        let start = WallMinute(iso: "2026-01-01T07:00")!
        let minute = start.adding(minutes: i)!
        return ClockSet(wall: WallSecond(minute: minute, second: i % 60)!,
                        secondsFromGMT: i % 2 == 0 ? -21600 : -18000)!
    }

    func testLogTextRoundTripCapAndSeed() {
        // Round trip.
        let one = set("2026-11-18T07:42:05", -21600)
        XCTAssertEqual(one.text, "2026-11-18T07:42:05|-21600")
        XCTAssertEqual(ClockSet(text: one.text), one)
        // Append, keep 200, bad text dropped by parse.
        var log: [String] = ["not a clock set"]
        for i in 0..<250 { log = ClockSetLog.appending(numbered(i), to: log) }
        XCTAssertEqual(log.count, 200)
        XCTAssertEqual(ClockSetLog.parse(log), (50..<250).map(numbered))
        XCTAssertEqual(ClockSetLog.parse(["2026-11-18T07:42:05|-21600", "bad", "2026-11-18T07:42:05|21600"]),
                       [one])
        // Seed at 12:00:00 of the stored day, with the stored offset.
        XCTAssertEqual(ClockSetLog.seed(lastSetDay: "2026-11-18", lastSetOffset: -21600)?.text,
                       "2026-11-18T12:00:00|-21600")
    }

    func testKeyAndKeep() {
        XCTAssertEqual(ClockSetLog.key, "ringsync.clock-sets")
        XCTAssertEqual(ClockSetLog.keep, 200)
        XCTAssertEqual(ClockSet.maxOffset, 64800)
    }

    func testTextsThatRead() {
        // (text, wall, offset): each reads, and writes back to the same text.
        let good: [(String, String, Int)] = [
            ("2026-11-18T07:42:05|-21600", "2026-11-18T07:42:05", -21600),
            ("2026-11-18T07:42:05|-18000", "2026-11-18T07:42:05", -18000),
            ("2026-03-29T08:00:00|+3600", "2026-03-29T08:00:00", 3600),
            ("2026-06-01T06:30:59|+19800", "2026-06-01T06:30:59", 19800),     // +05:30
            ("2026-06-01T06:30:00|+20700", "2026-06-01T06:30:00", 20700),     // +05:45
            ("2026-06-01T06:30:00|-12600", "2026-06-01T06:30:00", -12600),    // -03:30
            ("2026-06-01T06:30:00|+50400", "2026-06-01T06:30:00", 50400),     // +14:00
            ("2026-06-01T06:30:00|-43200", "2026-06-01T06:30:00", -43200),    // -12:00
            ("2026-01-01T00:00:00|+0", "2026-01-01T00:00:00", 0),
            ("2026-01-01T00:00:00|+1", "2026-01-01T00:00:00", 1),
            ("2026-01-01T00:00:00|-1", "2026-01-01T00:00:00", -1),
            ("2026-01-01T00:00:00|+64800", "2026-01-01T00:00:00", 64800),
            ("2026-01-01T00:00:00|-64800", "2026-01-01T00:00:00", -64800),
            ("2024-02-29T23:59:59|+0", "2024-02-29T23:59:59", 0),
            ("2000-02-29T12:00:00|+0", "2000-02-29T12:00:00", 0),
            ("0001-01-01T00:00:00|+0", "0001-01-01T00:00:00", 0),
            ("9999-12-31T23:59:59|-60", "9999-12-31T23:59:59", -60),
        ]
        for (text, w, offset) in good {
            let parsed = ClockSet(text: text)
            XCTAssertEqual(parsed?.wall, wall(w), text)
            XCTAssertEqual(parsed?.secondsFromGMT, offset, text)
            XCTAssertEqual(parsed?.text, text, text)
            XCTAssertEqual(ClockSet(wall: wall(w), secondsFromGMT: offset)?.text, text, text)
        }
    }

    func testTextsThatAreRefused() {
        let bad: [String] = [
            "",
            "|",
            "2026-11-18T07:42:05",
            "2026-11-18T07:42:05|",
            "2026-11-18T07:42:05|-",
            "2026-11-18T07:42:05|+",
            // The sign is always written.
            "2026-11-18T07:42:05|21600",
            "2026-11-18T07:42:05|0",
            // No leading zero, no "-0", no more than 5 digits, at most 18 hours.
            "2026-11-18T07:42:05|-021600",
            "2026-11-18T07:42:05|+00",
            "2026-11-18T07:42:05|+03600",
            "2026-11-18T07:42:05|-0",
            "2026-11-18T07:42:05|+64801",
            "2026-11-18T07:42:05|-64801",
            "2026-11-18T07:42:05|+99999",
            "2026-11-18T07:42:05|+100000",
            "2026-11-18T07:42:05|-9223372036854775808",
            // Other signs and characters in the offset.
            "2026-11-18T07:42:05|--21600",
            "2026-11-18T07:42:05|+-21600",
            "2026-11-18T07:42:05|\u{2212}21600",
            "2026-11-18T07:42:05|+ 3600",
            "2026-11-18T07:42:05|+3600 ",
            "2026-11-18T07:42:05|+3600\n",
            "2026-11-18T07:42:05|+36.0",
            "2026-11-18T07:42:05|+1e3",
            "2026-11-18T07:42:05|+0x10",
            "2026-11-18T07:42:05|+\u{FF13}600",
            "2026-11-18T07:42:05|+\u{0663}600",
            "2026-11-18T07:42:05|-21600|+0",
            "2026-11-18T07:42:05,-21600",
            "2026-11-18T07:42:05 -21600",
            "2026-11-18T07:42:05||-21600",
            // The wall second: 19 characters, a real date and time.
            "2026-11-18T07:42|-21600",
            "2026-11-18T07:42:5|-21600",
            "2026-11-18T07:42:05.0|-21600",
            "2026-11-18T07:42:05Z|-21600",
            "2026-11-18 07:42:05|-21600",
            "2026-11-18t07:42:05|-21600",
            " 2026-11-18T07:42:05|-21600",
            "2026-1-18T07:42:05|-21600",
            "26-11-18T07:42:05|-21600",
            "2026-02-29T07:42:05|-21600",
            "2026-02-30T07:42:05|-21600",
            "2026-04-31T07:42:05|-21600",
            "2026-13-01T07:42:05|-21600",
            "2026-00-01T07:42:05|-21600",
            "2026-11-00T07:42:05|-21600",
            "0000-01-01T00:00:00|+0",
            "2026-11-18T24:00:00|-21600",
            "2026-11-18T23:60:00|-21600",
            "2026-11-18T23:59:60|-21600",
            "2026-11-18T\u{FF10}7:42:05|-21600",
            "-2026-11-18T07:42:05|-21600",
            "2026-11-18T07:42:05|-21600 ",
        ]
        for text in bad {
            XCTAssertNil(ClockSet(text: text), text)
        }
        XCTAssertEqual(ClockSetLog.parse(bad), [])
    }

    func testOffsetOutOfRangeHasNoValue() {
        let w = wall("2026-11-18T07:42:05")
        XCTAssertNotNil(ClockSet(wall: w, secondsFromGMT: 64800))
        XCTAssertNotNil(ClockSet(wall: w, secondsFromGMT: -64800))
        XCTAssertNil(ClockSet(wall: w, secondsFromGMT: 64801))
        XCTAssertNil(ClockSet(wall: w, secondsFromGMT: -64801))
        XCTAssertNil(ClockSet(wall: w, secondsFromGMT: Int.max))
        XCTAssertNil(ClockSet(wall: w, secondsFromGMT: Int.min))
    }

    func testPositiveNegativeAndZeroOffsets() {
        XCTAssertEqual(set("2026-11-18T07:42:05", 3600).text, "2026-11-18T07:42:05|+3600")
        XCTAssertEqual(set("2026-11-18T07:42:05", -21600).text, "2026-11-18T07:42:05|-21600")
        XCTAssertEqual(set("2026-11-18T07:42:05", 0).text, "2026-11-18T07:42:05|+0")
        XCTAssertNotEqual(set("2026-11-18T07:42:05", 3600), set("2026-11-18T07:42:05", -3600))
    }

    func testCapKeepsTheNewest200InOrder() {
        var log: [String] = []
        for i in 0..<199 { log = ClockSetLog.appending(numbered(i), to: log) }
        XCTAssertEqual(log.count, 199)
        log = ClockSetLog.appending(numbered(199), to: log)
        XCTAssertEqual(log, (0..<200).map { numbered($0).text })   // 200: nothing dropped yet
        log = ClockSetLog.appending(numbered(200), to: log)
        XCTAssertEqual(log, (1...200).map { numbered($0).text })   // 201: only the oldest dropped
        // A longer list (written by hand, or by some other build) is cut to the newest 200 too.
        let long = (0..<230).map { numbered($0).text }
        XCTAssertEqual(ClockSetLog.appending(numbered(230), to: long), (31...230).map { numbered($0).text })
    }

    func testAppendingNeverReorders() {
        // A westward set writes an earlier wall second than the one before it; it still goes last.
        let home = set("2026-11-18T07:42:05", -18000)
        let west = set("2026-11-18T05:10:00", -28800)
        let back = set("2026-11-18T05:10:00", -18000)
        let older = ["2026-11-17T07:40:00|-18000", "kept as it is", "2026-11-16T07:41:00|-18000"]
        var log = ClockSetLog.appending(home, to: older)
        log = ClockSetLog.appending(west, to: log)
        log = ClockSetLog.appending(back, to: log)
        XCTAssertEqual(log, older + [home.text, west.text, back.text])
        XCTAssertEqual(ClockSetLog.parse(log),
                       [ClockSet(text: older[0])!, ClockSet(text: older[2])!, home, west, back])
        // The same set twice is two entries, and parse keeps both.
        XCTAssertEqual(ClockSetLog.appending(home, to: [home.text]), [home.text, home.text])
        XCTAssertEqual(ClockSetLog.parse([home.text, home.text]), [home, home])
    }

    func testParseDropsBadEntriesAndKeepsOrder() {
        let a = set("2026-11-18T07:42:05", -21600), b = set("2026-11-17T07:42:05", -18000)
        XCTAssertEqual(ClockSetLog.parse([]), [])
        XCTAssertEqual(ClockSetLog.parse([a.text, "", "2026-11-18T07:42:05|+0 ", b.text, "x|+0"]), [a, b])
        XCTAssertEqual(ClockSetLog.parse([b.text, a.text]), [b, a])
    }

    func testSeedIsNoonOfTheStoredDayWithTheStoredOffset() {
        let seed = ClockSetLog.seed(lastSetDay: "2026-11-18", lastSetOffset: -21600)
        XCTAssertEqual(seed?.wall, wall("2026-11-18T12:00:00"))
        XCTAssertEqual(seed?.secondsFromGMT, -21600)
        XCTAssertEqual(ClockSetLog.seed(lastSetDay: "2026-03-29", lastSetOffset: 3600)?.text,
                       "2026-03-29T12:00:00|+3600")
        XCTAssertEqual(ClockSetLog.seed(lastSetDay: "2026-01-01", lastSetOffset: 0)?.text,
                       "2026-01-01T12:00:00|+0")
        XCTAssertEqual(ClockSetLog.seed(lastSetDay: "2024-02-29", lastSetOffset: -18000)?.text,
                       "2024-02-29T12:00:00|-18000")
    }

    func testNoSeedWithoutBothKeysOrWithABadDay() {
        XCTAssertNil(ClockSetLog.seed(lastSetDay: nil, lastSetOffset: -21600))
        XCTAssertNil(ClockSetLog.seed(lastSetDay: "2026-11-18", lastSetOffset: nil))
        XCTAssertNil(ClockSetLog.seed(lastSetDay: nil, lastSetOffset: nil))
        for day in ["", "2026-02-30", "2026-13-01", "2026-11-18T07:42", "2026-11-18 ", "18/11/2026",
                    "0000-01-01", "2026-1-18"] {
            XCTAssertNil(ClockSetLog.seed(lastSetDay: day, lastSetOffset: -21600), day)
        }
        XCTAssertNil(ClockSetLog.seed(lastSetDay: "2026-11-18", lastSetOffset: 64801))
        XCTAssertNil(ClockSetLog.seed(lastSetDay: "2026-11-18", lastSetOffset: -64801))
    }

    func testMomentIsTheWallReadAsUTCLessTheOffset() {
        XCTAssertEqual(set("1970-01-01T00:00:00", 0).moment, 0)
        XCTAssertEqual(set("1970-01-01T00:00:00", 3600).moment, -3600)
        XCTAssertEqual(set("1970-01-01T00:00:00", -21600).moment, 21600)
        // 07:42:05 at UTC-6 is 13:42:05 UTC.
        XCTAssertEqual(set("2026-11-18T07:42:05", -21600).moment, wall("2026-11-18T13:42:05").secondsSince1970)
        XCTAssertEqual(set("2026-11-18T07:42:05", -21600).moment, set("2026-11-18T13:42:05", 0).moment)
    }

    /// Upgraded from a version without the log, then flew and chose another ring before the first new clock
    /// set: the readings from before the flight still get the offset they were taken in.
    func testChoosingAnotherRingKeepsTheOffsetOfTheReadingsBefore() {
        let abroad = set("2026-11-20T09:00:00", 3600)
        let log = ClockSetLog.recording(abroad, to: [], lastSetDay: "2026-11-18", lastSetOffset: -21600)
        XCTAssertEqual(ClockSetLog.parse(log).map(\.secondsFromGMT), [-21600, 3600])
    }

    func testRecordingSeedsOnlyBeforeTheEntry() {
        let day = "2026-11-18", cst = -21600
        let seed = "2026-11-18T12:00:00|-21600"   // 18:00 UTC
        func recorded(_ entry: ClockSet) -> [String] {
            ClockSetLog.recording(entry, to: [], lastSetDay: day, lastSetOffset: cst)
        }
        // The usual case: the next set is on a later day, so the noon seed goes first.
        let nextMorning = set("2026-11-19T07:42:05", cst)
        XCTAssertEqual(recorded(nextMorning), [seed, nextMorning.text])
        // Same day, an hour west: 09:00 at UTC-7 is 16:00 UTC, before the seed, so no seed.
        let westMorning = set("2026-11-18T09:00:00", -25200)
        XCTAssertEqual(recorded(westMorning), [westMorning.text])
        // 13:00 at UTC-7 is 20:00 UTC, after the seed.
        let westAfternoon = set("2026-11-18T13:00:00", -25200)
        XCTAssertEqual(recorded(westAfternoon), [seed, westAfternoon.text])
        // Same day, an hour east: 10:00 at UTC-5 is 15:00 UTC (no seed); 14:00 is 19:00 UTC (seed first).
        let eastMorning = set("2026-11-18T10:00:00", -18000)
        XCTAssertEqual(recorded(eastMorning), [eastMorning.text])
        let eastAfternoon = set("2026-11-18T14:00:00", -18000)
        XCTAssertEqual(recorded(eastAfternoon), [seed, eastAfternoon.text])
        // The seed must be strictly before: at the same moment there is no seed, one second later there is.
        let atNoon = set("2026-11-18T12:00:00", cst)
        XCTAssertEqual(recorded(atNoon), [atNoon.text])
        let justAfter = set("2026-11-18T12:00:01", cst)
        XCTAssertEqual(recorded(justAfter), [seed, justAfter.text])
        // In every result the entries are in real-time order.
        for entry in [nextMorning, westMorning, westAfternoon, eastMorning, eastAfternoon, atNoon, justAfter] {
            let moments = ClockSetLog.parse(recorded(entry)).map(\.moment)
            XCTAssertEqual(moments, moments.sorted(), entry.text)
            XCTAssertEqual(Set(moments).count, moments.count, entry.text)
        }
    }

    func testRecordingSeedsOnlyAnEmptyLog() {
        let entry = set("2026-11-19T07:42:05", -21600)
        func recorded(_ texts: [String], _ day: String?, _ offset: Int?) -> [String] {
            ClockSetLog.recording(entry, to: texts, lastSetDay: day, lastSetOffset: offset)
        }
        // A log with entries, even only unreadable ones, gets no seed; the entry goes last.
        XCTAssertEqual(recorded(["2026-11-17T07:40:00|-21600"], "2026-11-18", -21600),
                       ["2026-11-17T07:40:00|-21600", entry.text])
        XCTAssertEqual(recorded(["not a clock set"], "2026-11-18", -21600), ["not a clock set", entry.text])
        // No seed without both keys, with a day that does not read, or with an offset out of range.
        XCTAssertEqual(recorded([], nil, -21600), [entry.text])
        XCTAssertEqual(recorded([], "2026-11-18", nil), [entry.text])
        XCTAssertEqual(recorded([], nil, nil), [entry.text])
        XCTAssertEqual(recorded([], "2026-02-30", -21600), [entry.text])
        XCTAssertEqual(recorded([], "2026-11-18", 64801), [entry.text])
        // The cap of 200 still holds.
        let full = (0..<200).map { numbered($0).text }
        XCTAssertEqual(recorded(full, "2026-11-18", -21600), Array(full.dropFirst()) + [entry.text])
    }
}
