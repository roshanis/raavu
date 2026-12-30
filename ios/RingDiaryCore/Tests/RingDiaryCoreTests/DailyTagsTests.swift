import Foundation
import XCTest
@testable import RingDiaryCore

/// The Daily tags card (docs/SCORES.md "Daily tags").
final class DailyTagsTests: XCTestCase {
    private typealias Night = TagComparison.Night

    // MARK: the log

    func testTappingTagsAndNothingToTag() {
        var log = DayTagLog()
        log.toggle(.lateMeal, on: "2026-11-20")
        log.toggle(.workout, on: "2026-11-20")
        XCTAssertEqual(log.tags(on: "2026-11-20"), [.lateMeal, .workout])
        XCTAssertEqual(log.taps["2026-11-20"], ["late_meal", "workout"])   // in the order tapped
        XCTAssertTrue(log.hasEntry("2026-11-20"))
        XCTAssertFalse(log.hasEntry("2026-11-19"))
        // "Nothing to tag" ends the day's tags from the card's list; a tag tapped after it ends it.
        log.toggleNothing(on: "2026-11-20")
        XCTAssertEqual(log.taps["2026-11-20"], ["nothing"])
        XCTAssertTrue(log.isNothing(on: "2026-11-20"))
        XCTAssertTrue(log.tags(on: "2026-11-20").isEmpty)
        XCTAssertTrue(log.hasEntry("2026-11-20"))
        log.toggle(.travel, on: "2026-11-20")
        XCTAssertEqual(log.taps["2026-11-20"], ["travel"])
        // Tapping everything off leaves no entry for the day.
        log.toggle(.travel, on: "2026-11-20")
        XCTAssertNil(log.days["2026-11-20"])
        log.toggleNothing(on: "2026-11-21")
        log.toggleNothing(on: "2026-11-21")
        XCTAssertTrue(log.days.isEmpty)
    }

    /// An id this build does not know (from another version of the app) is kept whatever is tapped, and still
    /// makes the day an entry.
    func testUnknownIdsAreKept() {
        var log = DayTagLog(days: ["2026-11-19": ["sauna"], "2026-11-18": []])
        XCTAssertNil(log.days["2026-11-18"])
        XCTAssertTrue(log.hasEntry("2026-11-19"))
        XCTAssertTrue(log.tags(on: "2026-11-19").isEmpty)
        XCTAssertEqual(log.unknownIDs(on: "2026-11-19"), ["sauna"])
        log.toggle(.alcohol, on: "2026-11-19")
        XCTAssertEqual(log.taps["2026-11-19"], ["sauna", "alcohol"])
        XCTAssertEqual(log.unknownIDs(on: "2026-11-19"), ["sauna"])
        // "Nothing to tag" on and off: the known tag goes, the unknown id stays.
        log.toggleNothing(on: "2026-11-19")
        XCTAssertEqual(log.taps["2026-11-19"], ["sauna", "nothing"])
        XCTAssertTrue(log.isNothing(on: "2026-11-19"))
        XCTAssertTrue(log.tags(on: "2026-11-19").isEmpty)
        log.toggleNothing(on: "2026-11-19")
        XCTAssertEqual(log.taps["2026-11-19"], ["sauna"])
        log.toggle(.alcohol, on: "2026-11-19")
        log.toggle(.alcohol, on: "2026-11-19")
        XCTAssertEqual(log.taps["2026-11-19"], ["sauna"])
        XCTAssertEqual(DayTagLog().unknownIDs(on: "2026-11-19"), [])
    }

    // MARK: day-tags.json

    func testFileFormat() {
        let text = #"{"kind": "ring-diary-tags", "schema": 1, "days": {"2026-11-19": ["alcohol", "alcohol", "sauna"], "#
            + #""2026-11-20": [], "not-a-day": ["travel"], "2026-11-21": ["travel", 3, ""]}}"#
        let log = DayTagFile.decode(Data(text.utf8))
        XCTAssertEqual(log?.days, ["2026-11-19": ["alcohol", "sauna"], "2026-11-21": ["travel"]])
        XCTAssertEqual(log?.tags(on: "2026-11-19"), [.alcohol])
        // Written and read back unchanged, unknown ids too.
        let back = log.map(DayTagFile.encode).flatMap(DayTagFile.decode)
        XCTAssertEqual(back, log)
        // Not a day-tags file this build can read.
        for bad in [#"{"kind": "other", "schema": 1, "days": {}}"#, #"{"kind": "ring-diary-tags", "schema": 2, "days": {}}"#,
                    #"{"kind": "ring-diary-tags", "days": {}}"#, #"{"kind": "ring-diary-tags", "schema": 1}"#, "[]", "x"] {
            XCTAssertNil(DayTagFile.decode(Data(bad.utf8)), bad)
        }
        XCTAssertEqual(DayTagFile.decode(DayTagFile.encode(DayTagLog())), DayTagLog())
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testFileOnDisk() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(DayTagFile.name)
        let none = DayTagFile.read(url)
        XCTAssertEqual(none, DayTagFile.Contents.none)
        XCTAssertEqual(none.shownLog, DayTagLog())
        XCTAssertFalse(none.isDamaged)
        var log = DayTagLog()
        log.toggle(.alcohol, on: "2026-11-19")
        try DayTagFile.save(log, to: url, was: none)
        XCTAssertEqual(DayTagFile.read(url), .log(log))
        XCTAssertEqual(DayTagFile.read(url).shownLog, log)
        XCTAssertEqual(DayTagFile.damagedCopyURL(for: url).lastPathComponent, "day-tags.json.damaged")
        XCTAssertEqual(DayTagFile.damagedCopyURL(for: url, number: 2).lastPathComponent, "day-tags.json.damaged-2")
        XCTAssertEqual(DayTagFile.damagedCopyURL(for: url, number: 99).lastPathComponent, "day-tags.json.damaged-99")
        XCTAssertFalse(FileManager.default.fileExists(atPath: DayTagFile.damagedCopyURL(for: url).path))
    }

    /// A file that could not be read is never written over. A damaged one, or one from a newer build, is kept in
    /// a copy before the next save, and a copy is never written over: other bytes go to the next number.
    func testUnreadableAndDamagedFiles() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(DayTagFile.name)
        func copy(_ number: Int) -> URL { DayTagFile.damagedCopyURL(for: url, number: number) }
        let good = DayTagFile.encode(DayTagLog(days: ["2026-11-19": ["alcohol"]]))
        try good.write(to: url)
        struct ReadFailed: Error {}
        let unreadable = DayTagFile.read(url, reading: { _ in throw ReadFailed() })
        XCTAssertEqual(unreadable, .unreadable)
        XCTAssertNil(unreadable.shownLog)
        XCTAssertThrowsError(try DayTagFile.save(DayTagLog(), to: url, was: unreadable)) { error in
            XCTAssertEqual(error as? DayTagFile.SaveError, .unreadableAtLoad)
        }
        XCTAssertEqual(try Data(contentsOf: url), good)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy(1).path))

        let broken = Data("{\"kind\": \"ring-diary-tags\", \"sch".utf8)
        try broken.write(to: url)
        let damaged = DayTagFile.read(url)
        XCTAssertEqual(damaged, .damaged(broken))
        XCTAssertTrue(damaged.isDamaged)
        XCTAssertEqual(damaged.shownLog, DayTagLog())
        var log = DayTagLog()
        log.toggle(.travel, on: "2026-11-20")
        try DayTagFile.save(log, to: url, was: damaged)
        XCTAssertEqual(try Data(contentsOf: copy(1)), broken)
        XCTAssertEqual(DayTagFile.read(url), .log(log))

        // Other bytes later: the first copy stays, and they go to the second.
        let newer = Data(#"{"kind": "ring-diary-tags", "schema": 2, "days": {"2026-11-19": ["sauna"]}}"#.utf8)
        try newer.write(to: url)
        let fromNewer = DayTagFile.read(url)
        XCTAssertEqual(fromNewer, .damaged(newer))
        try DayTagFile.save(log, to: url, was: fromNewer)
        XCTAssertEqual(try Data(contentsOf: copy(1)), broken)
        XCTAssertEqual(try Data(contentsOf: copy(2)), newer)
        XCTAssertEqual(DayTagFile.read(url), .log(log))

        // A file that was written since is not damaged any more: bytes a copy already holds are not copied again.
        try DayTagFile.save(log, to: url, was: fromNewer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy(3).path))
        // Damaged once more has a copy of its own, also with the same bytes. A save that fails leaves none behind.
        try broken.write(to: url)
        XCTAssertThrowsError(try DayTagFile.keeping(broken, of: url) {
            XCTAssertEqual(try Data(contentsOf: copy(3)), broken)
            throw ReadFailed()
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy(3).path))
        try DayTagFile.save(log, to: url, was: DayTagFile.read(url))
        XCTAssertEqual(try Data(contentsOf: copy(3)), broken)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy(4).path))
        XCTAssertEqual(DayTagFile.read(url), .log(log))
        // When the damaged file is gone after a save that failed, its copy is all there is, and stays.
        try broken.write(to: url)
        XCTAssertThrowsError(try DayTagFile.keeping(broken, of: url) {
            try newer.write(to: url)
            throw ReadFailed()
        })
        XCTAssertEqual(try Data(contentsOf: copy(4)), broken)
        // When the file can't be read again just before it is replaced, its bytes get a copy once more too.
        try FileManager.default.removeItem(at: url)
        try DayTagFile.keeping(broken, of: url) {}
        XCTAssertEqual(try Data(contentsOf: copy(5)), broken)
    }

    /// A day that lost one of its ids is said, and so is one that lost its only one.
    func testADayThatCantBeReadWholeIsSaid() throws {
        let days = #"{"days":{"2026-11-18":["alcohol",2],"2026-11-19":[""],"2026-11-20":["travel","travel"]},"kind":"ring-diary-tags","schema":1}"#
        let read = try XCTUnwrap(DayTagFile.parse(Data(days.utf8)))
        XCTAssertEqual(read.log, DayTagLog(days: ["2026-11-18": ["alcohol"], "2026-11-20": ["travel"]]))
        XCTAssertEqual(read.skipped, 2)
        // All your days in one file isn't made from it (`isDamaged`).
        XCTAssertEqual(DayTagFile.Contents.partly(read.log, Data(days.utf8)).notice, TagComparison.someDamagedNotice)
        XCTAssertTrue(DayTagFile.Contents.partly(read.log, Data(days.utf8)).isDamaged)
        XCTAssertNil(DayTagFile.Contents.log(read.log).notice)
        XCTAssertFalse(DayTagFile.Contents.log(read.log).isDamaged)
    }

    /// With every copy name taken, nothing is written: the damaged file stays as it was, also when one copy holds its bytes.
    func testNoRoomForADamagedCopy() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(DayTagFile.name)
        for number in 1...DayTagFile.maxDamagedCopies {
            try Data("copy \(number)".utf8).write(to: DayTagFile.damagedCopyURL(for: url, number: number))
        }
        var log = DayTagLog()
        log.toggle(.travel, on: "2026-11-20")
        for broken in ["not json", "copy 7"].map({ Data($0.utf8) }) {
            try broken.write(to: url)
            XCTAssertThrowsError(try DayTagFile.save(log, to: url, was: DayTagFile.read(url))) { error in
                XCTAssertEqual(error as? DayTagFile.SaveError, .noRoomForCopy)
            }
            XCTAssertEqual(try Data(contentsOf: url), broken)
        }
        XCTAssertEqual(try Data(contentsOf: DayTagFile.damagedCopyURL(for: url)), Data("copy 1".utf8))
    }

    // MARK: which day, which nights

    /// On today's page, from midnight to the wake-up time, the taps go to yesterday, as the widget shows
    /// yesterday then; any other page keeps its own day.
    func testTapsBeforeTheWakeUpTimeGoToYesterday() {
        let note = "Until 07:30, your wake-up time, this card is for yesterday."
        let early = TagComparison.tagDay(page: "2026-11-21", today: "2026-11-21", minuteOfDay: 40, wakeMinute: 450)
        XCTAssertEqual(early.day, "2026-11-20")
        XCTAssertEqual(early.note, note)
        XCTAssertEqual(TagComparison.tagDay(page: "2026-11-21", today: "2026-11-21", minuteOfDay: 449,
                                            wakeMinute: 450).day, "2026-11-20")
        let awake = TagComparison.tagDay(page: "2026-11-21", today: "2026-11-21", minuteOfDay: 450, wakeMinute: 450)
        XCTAssertEqual(awake.day, "2026-11-21")
        XCTAssertNil(awake.note)
        let yesterday = TagComparison.tagDay(page: "2026-11-20", today: "2026-11-21", minuteOfDay: 40, wakeMinute: 450)
        XCTAssertEqual(yesterday.day, "2026-11-20")
        XCTAssertNil(yesterday.note)
        XCTAssertEqual(TagComparison.tagDay(page: "2026-12-01", today: "2026-12-01", minuteOfDay: 0,
                                            wakeMinute: 300).day, "2026-11-30")
        XCTAssertEqual(TagComparison.tagDay(page: "2026-12-01", today: "2026-12-01", minuteOfDay: 0,
                                            wakeMinute: 300).note,
                       "Until 05:00, your wake-up time, this card is for yesterday.")
    }

    /// A day goes with the night that ends the next calendar day, never a later one, and only when that night
    /// has a sleep record of 3 to 16 hours.
    func testEachDayGoesWithTheNightAfterIt() {
        var log = DayTagLog()
        log.toggle(.travel, on: "2026-11-10")   // no night ends on 11 Nov: left out, not paired with 12 Nov
        log.toggle(.travel, on: "2026-11-12")
        log.toggleNothing(on: "2026-11-13")
        let nights = [Night(day: "2026-11-12", inBedMinutes: 450, restingHR: 55),
                      Night(day: "2026-11-13", inBedMinutes: 420, restingHR: 57),
                      Night(day: "2026-11-14", inBedMinutes: 480, restingHR: 54)]
        let p = TagComparison.pairs(log: log, nights: nights, today: "2026-11-14", lastNightIn: true)
        XCTAssertEqual(p.map(\.inBed.value), [420, 480])
        XCTAssertEqual(p.map(\.restingHR?.value), [57, 54])
        XCTAssertEqual(p.map(\.inBed.weekend), [false, true])   // a Friday and a Saturday morning
        XCTAssertEqual(p.map(\.tags), [[.travel], []])
        // A night too short or too long, or a day with no sleep record, is left out whatever its resting heart
        // rate (without a record that is the lowest reading from 00:00 to 07:00). A resting heart rate of 0
        // is missing, and the night still counts for time in bed.
        for odd in [Night(day: "2026-11-13", inBedMinutes: 179, restingHR: 52),
                    Night(day: "2026-11-13", inBedMinutes: 961, restingHR: 52),
                    Night(day: "2026-11-13", inBedMinutes: nil, restingHR: 63)] {
            let left = TagComparison.pairs(log: log, nights: [odd], today: "2026-11-14", lastNightIn: true)
            XCTAssertTrue(left.isEmpty, "\(odd)")
        }
        let zero = TagComparison.pairs(log: log, nights: [Night(day: "2026-11-13", inBedMinutes: 180, restingHR: 0)],
                                       today: "2026-11-14", lastNightIn: true)
        XCTAssertEqual(zero.map(\.inBed.value), [180])
        XCTAssertEqual(zero.map(\.restingHR), [nil])
    }

    /// Only the nights that ended in the last 30 days count, the one that ended today only once last night is
    /// in; the day shown does not matter.
    func testOnlyTheNightsOfTheLastThirtyDaysCount() {
        var log = DayTagLog()
        for day in ["2026-10-21", "2026-10-22", "2026-11-20"] { log.toggle(.travel, on: day) }
        let nights = ["2026-10-22", "2026-10-23", "2026-11-21"].map { Night(day: $0, inBedMinutes: 450, restingHR: 55) }
        let ended = { (lastNightIn: Bool) in
            TagComparison.pairs(log: log, nights: nights, today: "2026-11-21", lastNightIn: lastNightIn).count
        }
        XCTAssertEqual(ended(true), 2)    // 23 Oct (29 days before today) and 21 Nov; not 22 Oct
        XCTAssertEqual(ended(false), 1)   // last night not in yet
        XCTAssertEqual(TagComparison.nightDays(today: "2026-11-21", lastNightIn: true)?.count, 30)
        XCTAssertEqual(TagComparison.nightDays(today: "2026-11-21", lastNightIn: false)?.count, 29)
        XCTAssertNil(TagComparison.nightDays(today: "21 Nov", lastNightIn: true))
    }

    // MARK: comparisons

    /// Days from 1 Oct, one after another, each with its entry and the night after it; the last night ends
    /// on the day returned (today).
    private func diary(_ entries: [(ids: [String], inBed: Int?, rhr: Double?)]) -> (DayTagLog, [Night], String) {
        var days: [String: [String]] = [:]
        var nights: [Night] = []
        let first = IsoDay.days("2026-10-01")!
        for (k, e) in entries.enumerated() {
            days[IsoDay.iso(first + k)!] = e.ids
            nights.append(Night(day: IsoDay.iso(first + k + 1)!, inBedMinutes: e.inBed, restingHR: e.rhr))
        }
        return (DayTagLog(days: days), nights, IsoDay.iso(first + entries.count)!)
    }

    /// 7 Alcohol days, then 14 "Nothing to tag" days whose nights take turns at the two values given.
    private func alcohol(inBed: Int, rhr: Double, tagged: Int = 7, other: Int = 14, otherInBed: (Int, Int) = (420, 480),
                         otherRHR: (Double, Double) = (54, 56)) -> (DayTagLog, [Night], String) {
        let a = Array(repeating: (ids: ["alcohol"], inBed: Int?.some(inBed), rhr: Double?.some(rhr)), count: tagged)
        let o = (0..<other).map { k in
            (ids: [DayTagLog.nothing], inBed: Int?.some(k % 2 == 0 ? otherInBed.0 : otherInBed.1),
             rhr: Double?.some(k % 2 == 0 ? otherRHR.0 : otherRHR.1))
        }
        return diary(a + o)
    }

    private func rows(_ d: (DayTagLog, [Night], String), lastNightIn: Bool = true) -> [TagComparison.Row] {
        TagComparison.rows(log: d.0, nights: d.1, today: d.2, lastNightIn: lastNightIn)
    }

    func testAComparisonNeedsSevenAndFourteenNights() {
        let d = alcohol(inBed: 400, rhr: 57)
        XCTAssertEqual(rows(d).map(\.tag), [.alcohol])
        XCTAssertEqual(rows(d).first?.comparisons, [
            TagComparison.Comparison(measure: .inBed, tagged: 400, other: 450, taggedNights: 7, otherNights: 14,
                                     limit: 51, direction: .notClear),
            TagComparison.Comparison(measure: .restingHR, tagged: 57, other: 55, taggedNights: 7, otherNights: 14,
                                     limit: 2, direction: .higher,
                                     dayType: DayTypeCheck(verdict: .holds, weekdays: .init(tagged: 5, other: 10),
                                                           weekends: .init(tagged: 2, other: 4))),
        ])
        XCTAssertTrue(rows(alcohol(inBed: 400, rhr: 57, tagged: 6)).isEmpty)
        XCTAssertTrue(rows(alcohol(inBed: 400, rhr: 57, other: 13)).isEmpty)
        // Until last night is in, the night that ended today does not count: 13 other nights.
        XCTAssertTrue(rows(d, lastNightIn: false).isEmpty)
    }

    /// Under the floor (20 minutes, 2 bpm) the averages are "about the same". From the floor to the limit (the
    /// larger of the floor and 3.5 x the other nights' sample SD x sqrt(1/7 + 1/14)) the gap is "not clearly"
    /// a difference; from the limit up it is named. Nights 30 minutes either side of 450 give a limit of 51.
    func testSmallAndUnclearGaps() {
        XCTAssertEqual(TagComparison.limit(.inBed, other: (0..<14).map { $0 % 2 == 0 ? 420 : 480 }, taggedCount: 7), 51)
        XCTAssertEqual(TagComparison.limit(.restingHR, other: (0..<14).map { $0 % 2 == 0 ? 54 : 56 }, taggedCount: 7), 2)
        XCTAssertEqual(TagComparison.limit(.restingHR, other: (0..<14).map { $0 % 2 == 0 ? 52 : 58 }, taggedCount: 7), 6)
        // Steady nights: the floors, 20 minutes and 2 bpm.
        XCTAssertEqual(TagComparison.limit(.inBed, other: Array(repeating: 450, count: 14), taggedCount: 7), 20)
        XCTAssertEqual(TagComparison.limit(.restingHR, other: Array(repeating: 55, count: 14), taggedCount: 7), 2)
        func direction(_ measure: TagComparison.Measure, inBed: Int = 450, rhr: Double = 55,
                       otherRHR: (Double, Double) = (54, 56)) -> TagComparison.Direction? {
            // The limit alone; what weekdays and weekends add is in DayTypeCheckTests.
            let nights = (0..<14).map { k -> Double in
                measure == .inBed ? (k % 2 == 0 ? 420 : 480) : (k % 2 == 0 ? otherRHR.0 : otherRHR.1)
            }
            let tagged = Array(repeating: measure == .inBed ? Double(inBed) : rhr, count: 7)
            return TagComparison.compare(measure, tagged: tagged, other: nights)?.direction
        }
        XCTAssertEqual(direction(.inBed, inBed: 431), .aboutTheSame)   // 19 minutes shorter
        XCTAssertEqual(direction(.inBed, inBed: 469), .aboutTheSame)
        XCTAssertEqual(direction(.inBed, inBed: 430), .notClear)       // 20
        XCTAssertEqual(direction(.inBed, inBed: 400), .notClear)       // 50
        XCTAssertEqual(direction(.inBed, inBed: 399), .lower)          // 51
        XCTAssertEqual(direction(.inBed, inBed: 501), .higher)
        XCTAssertEqual(direction(.restingHR, rhr: 56), .aboutTheSame)
        XCTAssertEqual(direction(.restingHR, rhr: 57), .higher)        // the floor and the limit are both 2
        XCTAssertEqual(direction(.restingHR, rhr: 53), .lower)
        XCTAssertEqual(direction(.restingHR, rhr: 56, otherRHR: (52, 58)), .aboutTheSame)
        XCTAssertEqual(direction(.restingHR, rhr: 58, otherRHR: (52, 58)), .notClear)
        XCTAssertEqual(direction(.restingHR, rhr: 61, otherRHR: (52, 58)), .higher)
        XCTAssertEqual(direction(.restingHR, rhr: 49, otherRHR: (52, 58)), .lower)
    }

    /// One unusual night among the other nights widens the limit (as SCORES.md says): a 12-hour night among
    /// 13 of 7h 30m takes it from 20 to 117 minutes, so 5h 55m against 7h 49m is not clearly shorter.
    func testOneUnusualOtherNightWidensTheLimit() {
        let steady = Array(repeating: (ids: [DayTagLog.nothing], inBed: Int?.some(450), rhr: Double?.some(55)), count: 14)
        let tagged = Array(repeating: (ids: ["travel"], inBed: Int?.some(355), rhr: Double?.some(55)), count: 7)
        let plain = rows(diary(tagged + steady)).first?.comparisons.first
        XCTAssertEqual(plain?.limit, 20)
        XCTAssertEqual(plain?.direction, .lower)
        var odd = steady
        odd[13].inBed = 720
        let wide = rows(diary(tagged + odd)).first?.comparisons.first
        XCTAssertEqual(wide?.other, 469)
        XCTAssertEqual(wide?.limit, 117)
        XCTAssertEqual(wide?.direction, .notClear)
        XCTAssertEqual(wide.map(TagComparison.sentence),
                       "Time in bed was not clearly shorter on the 7 nights after: \(gapped("5 h 55 m")), against \(gapped("7 h 49 m")) on 14 other "
                           + "nights. Your other nights vary enough that a gap this size can happen by chance.")
    }

    /// Every other day with an entry counts as "other": "Nothing to tag", other tags, and ids this build does not
    /// know. Days with no entry do not count at all.
    func testWhatCountsAsOtherNights() {
        var entries = Array(repeating: (ids: ["alcohol"], inBed: Int?.some(450), rhr: Double?.some(55)), count: 7)
        entries += Array(repeating: (ids: [DayTagLog.nothing], inBed: Int?.some(450), rhr: Double?.some(55)), count: 5)
        entries += Array(repeating: (ids: ["travel"], inBed: Int?.some(450), rhr: Double?.some(55)), count: 5)
        entries += Array(repeating: (ids: ["sauna"], inBed: Int?.some(450), rhr: Double?.some(55)), count: 4)
        entries += Array(repeating: (ids: [String](), inBed: Int?.some(300), rhr: Double?.some(70)), count: 9)
        let d = diary(entries)
        XCTAssertEqual(rows(d).map(\.tag), [.alcohol])
        XCTAssertEqual(rows(d).first?.comparisons.map(\.otherNights), [14, 14])
        XCTAssertEqual(rows(d).first?.comparisons.map(\.other), [450, 55])
        let progress = TagComparison.progress(log: d.0, nights: d.1, today: d.2, lastNightIn: true)
        XCTAssertEqual(progress.days, 21)
        XCTAssertEqual(progress.tags.map(\.0), [.alcohol, .travel])
        XCTAssertEqual(progress.tags.map(\.1), [7, 5])
    }

    /// Every day the progress line counts has a time in bed, so it counts what the time in bed comparison
    /// needs; a night with no resting heart rate leaves that one out alone.
    func testTheProgressLineCountsWhatTimeInBedNeeds() {
        var entries = Array(repeating: (ids: ["alcohol"], inBed: Int?.some(450), rhr: Double?.some(55)), count: 7)
        entries += Array(repeating: (ids: [DayTagLog.nothing], inBed: Int?.some(450), rhr: Double?.some(55)), count: 14)
        var noHR = entries
        noHR[0].rhr = nil
        XCTAssertEqual(rows(diary(noHR)).first?.comparisons.map(\.measure), [.inBed])
        // A 2h 50m record on one Alcohol night: that day is not counted, and nothing is compared yet.
        var short = entries
        short[0].inBed = 170
        let d = diary(short)
        XCTAssertTrue(rows(d).isEmpty)
        let progress = TagComparison.progress(log: d.0, nights: d.1, today: d.2, lastNightIn: true)
        XCTAssertEqual(progress.days, 20)
        XCTAssertEqual(progress.tags.map(\.1), [6])
    }

    /// 0.7.0 had no Evening walk, so a day it saved can't be one without it. Alcohol was there all along.
    func testANewTagIsComparedFromTheUpdateOn() throws {
        func days(_ id: String, _ count: Int, _ minutes: Int, by070: Bool = false) -> [(ids: [String], inBed: Int?, rhr: Double?)] {
            Array(repeating: (ids: by070 ? [id] : [id, DayTagLog.newTagsShown], inBed: minutes, rhr: 55), count: count)
        }
        for tag in Array(ExperimentFile.newTags) + [.alcohol] {
            let compared = tag == .alcohol
            let d = diary(days(DayTagLog.nothing, 21, 420, by070: true) + days(tag.rawValue, 7, 480))
            XCTAssertEqual(rows(d).map(\.tag), compared ? [tag] : [])
            let progress = TagComparison.progress(log: d.0, nights: d.1, today: d.2, lastNightIn: true)
            XCTAssertEqual(progress.later, compared ? [] : [tag])
            XCTAssertEqual(TagComparison.progressLine(days: 28, tags: progress.tags, later: progress.later).hasSuffix(
                "now: \(tag.label) 7. For \(tag.label), days before you could tag it don't count."), !compared)
            // The tag put on one past day says nothing about the days after it.
            var edited = d
            edited.0.toggle(tag, on: "2026-10-03")
            XCTAssertEqual(rows(edited).map(\.tag), compared ? [tag] : [], "a past day")
            // Ask Raavu counts the same days.
            let nights = d.1.map { AskNight(day: $0.day, asleepMinutes: nil, inBedMinutes: $0.inBedMinutes, bedtimeMinute: nil,
                                            wakeMinute: nil, restingHR: $0.restingHR) }
            let asked = AskRaavu.facts(for: .tag(tag), nights: nights, tags: edited.0, today: d.2, lastNightIn: true).plain
            XCTAssertEqual(asked.contains("8 days with a night after it") && asked.contains("there are 0 now. For \(tag.label), days before"),
                           !compared, asked)
            // Not any more once those days are out of the 30 it looks at.
            let later = AskRaavu.facts(for: .tag(tag), nights: nights, tags: edited.0, today: "2026-11-21", lastNightIn: true).plain
            XCTAssertTrue(later.contains("other days with a tap") && !later.contains("days before you could"), later)
        }
        // The days since the update are compared: 14 without, and not the 8 before it.
        let d = diary(days(DayTagLog.nothing, 8, 300, by070: true) + days("evening_walk", 1, 480) + days(DayTagLog.nothing, 14, 420) + days("evening_walk", 6, 480))
        let row = try XCTUnwrap(rows(d).first?.comparisons.first)
        XCTAssertEqual([row.taggedNights, row.otherNights, row.tagged, row.other], [7, 14, 480, 420])
    }

    /// An answer in one experiment's row on a day that 0.7.0 saved says nothing about the new tags it doesn't name.
    func testAnAnswerAboutOneTagSaysNothingAboutTheOthers() {
        for tag in ExperimentFile.newTags {
            for old in [["workout"], ["nothing"]] {
                typealias Day = (ids: [String], inBed: Int?, rhr: Double?)
                let first: Day = (ids: old, inBed: 420, rhr: 55)
                let without: Day = (ids: [DayTagLog.nothing, DayTagLog.newTagsShown], inBed: 420, rhr: 55)
                let with: Day = (ids: [tag.rawValue, DayTagLog.newTagsShown], inBed: 480, rhr: 55)
                var d = diary([first] + Array(repeating: without, count: 13) + Array(repeating: with, count: 7))
                let saved = d.0, day = saved.days.keys.min()!
                func others() -> [Int] { [rows(d).count, TagComparison.progress(log: d.0.offering(tag), nights: d.1, today: d.2, lastNightIn: true).days] }
                XCTAssertEqual(others(), [0, 20])
                for (answer, ids) in [(TagAnswer.no, ["alcohol:no"]), (.yes(1), ["alcohol", "alcohol:2"])] where old == ["workout"] {
                    d.0.pick(answer, for: .alcohol, on: day)
                    XCTAssertEqual(d.0.days[day], old + ids)
                    XCTAssertEqual(others(), [0, 20])
                    XCTAssertNil(d.0.answer(for: tag, on: day))
                }
                d.0.pick(.no, for: .alcohol, on: day)
                d.0.pick(.no, for: .alcohol, on: day)
                XCTAssertEqual(d.0, saved, "taken back")
                // "No" for one of the new ones is about that one, through a save, and stays when another tag is tapped on and off.
                for other in ExperimentFile.newTags where other != tag {
                    var log = saved
                    log.pick(.no, for: other, on: day)
                    XCTAssertEqual(log.days[day], old + [other.rawValue + ":no"])
                    log = DayTagFile.decode(DayTagFile.encode(log)) ?? DayTagLog()
                    XCTAssertEqual(ExperimentFile.newTags.filter { log.counts(for: $0, on: day) }, [other])
                    XCTAssertEqual(log.amounts(on: day), ["\(other.label): No"])
                    var tapped = log
                    tapped.toggle(tag, on: day)
                    tapped.toggle(tag, on: day)
                    XCTAssertEqual(tapped.answer(for: other, on: day), .no)
                    XCTAssertNil(tapped.answer(for: tag, on: day))
                    if old == ["nothing"] {
                        tapped = log
                        tapped.toggleNothing(on: day)
                        XCTAssertEqual(tapped.answer(for: other, on: day), .no)
                        XCTAssertNil(tapped.answer(for: tag, on: day))
                    }
                    log.pick(.no, for: other, on: day)
                    XCTAssertEqual(log, saved, "taken back")
                }
            }
        }
    }

    /// Every tap leaves with its day that the four tags new in 0.7.1 were there to tap. It is no tag, and no entry.
    func testATapSaysWhichTagsWereOnTheCard() {
        let old = DayTagLog(days: ["2026-12-01": ["travel"], "2026-12-02": ["nothing"], "2026-12-03": ["alcohol:no"]])
        for tag in TagKind.allCases {
            let new = ExperimentFile.newTags.contains(tag)
            XCTAssertEqual(old.offering(tag), new ? DayTagLog() : old)
            XCTAssertEqual(old.counts(for: tag, on: "2026-12-01"), !new)
            XCTAssertEqual(old.answer(for: tag, on: "2026-12-02"), new ? nil : .no)
        }
        var log = old
        log.toggle(.workout, on: "2026-12-01")
        XCTAssertEqual(log.days["2026-12-01"], ["travel", "workout", "new_tags_shown"])
        XCTAssertEqual(log.offering(.eveningWalk).days.keys.sorted(), ["2026-12-01"])
        XCTAssertEqual(log.names(on: "2026-12-01"), ["Workout", "Travel"])
        XCTAssertEqual(log.unknownIDs(on: "2026-12-01"), [])
        // Once "Nothing to tag" was tapped with them on the card, it answers for all.
        log.toggleNothing(on: "2026-12-01")
        XCTAssertEqual(log.days["2026-12-01"], ["nothing", "new_tags_shown"])
        let answered = log
        log.pick(.no, for: .eveningWalk, on: "2026-12-01")
        XCTAssertEqual(log, answered)
        // An answer alone is no entry, with or without it.
        log.pick(.no, for: .eveningWalk, on: "2026-12-03")
        XCTAssertEqual(log.days["2026-12-03"], ["alcohol:no", "evening_walk:no"])
        XCTAssertFalse(log.hasEntry("2026-12-03"))
        log.pick(.no, for: .eveningWalk, on: "2026-12-04")
        XCTAssertEqual(log.days["2026-12-04"], ["evening_walk:no", "new_tags_shown"])
        XCTAssertFalse(log.hasEntry("2026-12-04"))
        XCTAssertEqual(DayTagFile.decode(DayTagFile.encode(log)), log)
    }

    /// Rows and the progress line keep the card's own order (TagKind), never the size of a gap or a count
    /// ("No ranking" in docs/SCORES.md): here Travel has more days and the larger gap, and Late meal still
    /// comes first.
    func testRowsAndProgressKeepTheCardsOrder() {
        var few = Array(repeating: (ids: ["late_meal"], inBed: Int?.some(450), rhr: Double?.some(55)), count: 2)
        few += Array(repeating: (ids: ["travel"], inBed: Int?.some(450), rhr: Double?.some(55)), count: 3)
        let f = diary(few)
        let progress = TagComparison.progress(log: f.0, nights: f.1, today: f.2, lastNightIn: true)
        XCTAssertEqual(progress.tags.map(\.0), [.lateMeal, .travel])
        XCTAssertEqual(progress.tags.map(\.1), [2, 3])
        var both = Array(repeating: (ids: ["late_meal"], inBed: Int?.some(430), rhr: Double?.some(55)), count: 7)
        both += Array(repeating: (ids: ["travel"], inBed: Int?.some(330), rhr: Double?.some(55)), count: 7)
        both += (0..<14).map { k in
            (ids: [DayTagLog.nothing], inBed: Int?.some(k % 2 == 0 ? 440 : 460), rhr: Double?.some(55))
        }
        let d = diary(both)
        XCTAssertEqual(rows(d).map(\.tag), [.lateMeal, .travel])
        let gaps = rows(d).map { abs(($0.comparisons.first?.tagged ?? 0) - ($0.comparisons.first?.other ?? 0)) }
        XCTAssertLessThan(gaps[0], gaps[1])
    }

    // MARK: wording

    func testSentences() {
        func c(_ m: TagComparison.Measure, _ a: Int, _ b: Int, _ d: TagComparison.Direction) -> String {
            TagComparison.sentence(TagComparison.Comparison(measure: m, tagged: a, other: b, taggedNights: 7,
                                                             otherNights: 14, limit: 51, direction: d))
        }
        let chance = " Your other nights vary enough that a gap this size can happen by chance."
        XCTAssertEqual(c(.inBed, 440, 450, .aboutTheSame),
                       "Time in bed was about the same on the 7 nights after: \(gapped("7 h 20 m")), against \(gapped("7 h 30 m")) on 14 other nights.")
        XCTAssertEqual(c(.inBed, 400, 450, .notClear),
                       "Time in bed was not clearly shorter on the 7 nights after: \(gapped("6 h 40 m")), against \(gapped("7 h 30 m")) on 14 other "
                           + "nights." + chance)
        XCTAssertEqual(c(.inBed, 470, 450, .notClear),
                       "Time in bed was not clearly longer on the 7 nights after: \(gapped("7 h 50 m")), against \(gapped("7 h 30 m")) on 14 other "
                           + "nights." + chance)
        XCTAssertEqual(c(.inBed, 399, 450, .lower),
                       "Time in bed was shorter on the 7 nights after: \(gapped("6 h 39 m")), against \(gapped("7 h 30 m")) on 14 other nights.")
        XCTAssertEqual(c(.inBed, 501, 450, .higher),
                       "Time in bed was longer on the 7 nights after: \(gapped("8 h 21 m")), against \(gapped("7 h 30 m")) on 14 other nights.")
        XCTAssertEqual(c(.restingHR, 56, 55, .aboutTheSame),
                       "Resting heart rate was about the same on the 7 nights after: 56 bpm, against 55 bpm on 14 other "
                           + "nights.")
        XCTAssertEqual(c(.restingHR, 58, 55, .notClear),
                       "Resting heart rate was not clearly higher on the 7 nights after: 58 bpm, against 55 bpm on 14 "
                           + "other nights." + chance)
        XCTAssertEqual(c(.restingHR, 52, 55, .notClear),
                       "Resting heart rate was not clearly lower on the 7 nights after: 52 bpm, against 55 bpm on 14 "
                           + "other nights." + chance)
        XCTAssertEqual(c(.restingHR, 57, 55, .higher),
                       "Resting heart rate was higher on the 7 nights after: 57 bpm, against 55 bpm on 14 other nights.")
        XCTAssertEqual(c(.restingHR, 53, 55, .lower),
                       "Resting heart rate was lower on the 7 nights after: 53 bpm, against 55 bpm on 14 other nights.")
        // The day as the rest of the app writes it ("Thu 19 Nov" on a phone; Linux's formatter adds a comma).
        let gb = Locale(identifier: "en_GB")
        XCTAssertEqual(TagComparison.prompt(day: "2026-11-19", locale: gb),
                       "Tap what happened on " + DashboardWording.longDay("2026-11-19", locale: gb)
                           + ", or Nothing to tag. Once one is on, the tags you leave out count as no, also those under More. "
                           + "The day is compared with the night after it.")
        XCTAssertTrue(DashboardWording.longDay("2026-11-19", locale: gb).contains("19 Nov"))
        let start = "Comparisons use the nights of the last 30 days. Only days with a tap count (a tag, or Nothing to "
            + "tag). They start once a tag has 7 such days with a night after them, and there are 14 other such days."
        XCTAssertEqual(TagComparison.progressLine(days: 0, tags: []), start)
        XCTAssertEqual(TagComparison.progressLine(days: 5, tags: [(.lateMeal, 1), (.travel, 3)]),
                       start + " There are 5 such days now: Late meal 1, Travel 3.")
        XCTAssertEqual(TagComparison.progressLine(days: 1, tags: []), start + " There is 1 such day now.")
        // The same in one sentence, while the rule is behind "More": 7 days with a tag and 14 others are at least 21.
        // Only the last 30 days count, so the number can stand still or fall.
        XCTAssertEqual(TagComparison.progressShort(days: 0),
                       "Comparisons need at least 21 of the last 30 days with a tap and a night after them.")
        XCTAssertEqual(TagComparison.progressShort(days: 1),
                       "Comparisons need at least 21 of the last 30 days with a tap and a night after them. So far: 1.")
        XCTAssertEqual(TagComparison.progressShort(days: 20),
                       "Comparisons need at least 21 of the last 30 days with a tap and a night after them. So far: 20.")
        // From 21 on it can be either kind of day that is missing.
        for days in [21, 29] {
            XCTAssertEqual(TagComparison.progressShort(days: days),
                           "A comparison needs 7 days with a tag and 14 without it. No tag has both yet.")
        }
        XCTAssertEqual(TagComparison.footer, "These compare your own nights of the last 30 days. Days differ for many "
                           + "reasons, so this does not show what a tag does.")
        XCTAssertEqual(TagComparison.unknownLine(1), "This day also has 1 tag from another version of the app.")
        XCTAssertEqual(TagComparison.unknownLine(2), "This day also has 2 tags from another version of the app.")
    }

    /// Plain words: what was compared, no cause, no judgement.
    func testWellnessWordingOnly() {
        var texts = [TagComparison.prompt(day: "2026-11-19"), TagComparison.footer, DayTagLog.nothingLabel,
                     TagComparison.progressLine(days: 5, tags: [(.travel, 3)]), TagComparison.damagedNotice,
                     TagComparison.progressShort(days: 5), TagComparison.progressShort(days: 25),
                     TagComparison.unreadable, TagComparison.saveFailed, TagComparison.unknownLine(2),
                     TagComparison.tagDay(page: "2026-11-21", today: "2026-11-21", minuteOfDay: 0,
                                          wakeMinute: 450).note ?? ""]
        texts += TagKind.allCases.map(\.label)
        for m in TagComparison.Measure.allCases {
            for d in [TagComparison.Direction.aboutTheSame, .notClear, .higher, .lower] {
                for (a, b) in [(60, 55), (50, 55)] {
                    texts.append(TagComparison.sentence(TagComparison.Comparison(
                        measure: m, tagged: a, other: b, taggedNights: 7, otherNights: 14, limit: 9, direction: d)))
                }
            }
        }
        for t in texts {
            XCTAssertFalse(t.isEmpty)
            for w in ["usual", " vs", "pattern", "impact", "because", "affect", "cause", "recover", "restor", "should",
                      "must", "good", "bad", "-style", "\u{2014}"] {
                XCTAssertFalse(t.lowercased().contains(w), "\(t) contains \(w)")
            }
        }
        // The footer is the one place that says what the card does not show.
        XCTAssertTrue(TagComparison.footer.contains("does not show what a tag does"))
    }
}

extension DayTagLog {
    /// The days without what a tap adds to each (`newTagsShown`).
    var taps: [String: [String]] { days.mapValues { $0.filter { $0 != Self.newTagsShown } } }

    /// The same taps as if 0.7.0 had saved the days before `day`.
    func savedBy070(before day: String) -> DayTagLog {
        DayTagLog(days: days.merging(taps.filter { $0.key < day }) { $1 })
    }
}
