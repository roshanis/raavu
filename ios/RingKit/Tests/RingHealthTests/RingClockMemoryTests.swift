// RingHealthTests: what the phone keeps about the ring's clock across one clock write's two callbacks
// (issue 191). Synthetic values only.
import XCTest
import RingHealth
import RingTime

final class RingClockMemoryTests: XCTestCase {
    private let wall = WallSecond(iso: "2026-11-11T01:00:00")!
    private let west = -6 * 3600, east = 11 * 3600

    /// An older app's two keys and an empty log: the seed goes in at the first callback (sending), while
    /// the keys are still the old ones, and stays whatever the second one says.
    func testTheOlderKeysSeedIsTakenAtTheFirstWriteAndKept() throws {
        let legacy = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: west)
        let seed = try XCTUnwrap(ClockSetLog.seed(lastSetDay: "2026-11-09", lastSetOffset: west)).text
        let entry = try XCTUnwrap(ClockSet(wall: wall, secondsFromGMT: east)).text

        let unsure = entry + "?"
        let sending = legacy.applying(wall: wall, offset: east, kept: (nil, east, false, false, true))
        XCTAssertEqual(sending, RingClockMemory(log: [seed, unsure], day: nil, offsetSeconds: east, confirmed: false))

        let took = sending.applying(wall: wall, offset: east, kept: ("2026-11-11", east, true, true, false))
        XCTAssertEqual(took, RingClockMemory(log: [seed, entry], day: "2026-11-11", offsetSeconds: east, confirmed: true))

        let rejected = sending.applying(wall: wall, offset: east, kept: (nil, west, true, false, false))
        XCTAssertEqual(rejected, RingClockMemory(log: [seed], day: nil, offsetSeconds: west, confirmed: true),
                       "the old zone back, the seed kept")

        // No answer (or the app stopped before it): the entry stays once, marked, also after a later set.
        let unanswered = sending.applying(wall: wall, offset: east, kept: (nil, east, false, false, true))
        XCTAssertEqual(unanswered, sending)
        let later = WallSecond(iso: "2026-11-11T13:00:00")!
        let retry = try XCTUnwrap(ClockSet(wall: later, secondsFromGMT: east)).text
        XCTAssertEqual(unanswered.applying(wall: later, offset: east, kept: ("2026-11-11", east, true, true, false)).log,
                       [seed, unsure, retry])
    }

    /// A seed whose moment is not before the write's is left out (as `ClockSetLog.recording`); a log that
    /// already has entries gets no seed.
    func testNoSeedAfterTheWriteOrIntoALog() throws {
        let morning = WallSecond(iso: "2026-11-09T09:00:00")!
        let same = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: west)
            .applying(wall: morning, offset: west, kept: (nil, west, true, false, false))
        XCTAssertEqual(same.log, [])
        let earlier = try XCTUnwrap(ClockSet(wall: WallSecond(iso: "2026-11-01T08:00:00")!, secondsFromGMT: west)).text
        let logged = RingClockMemory(log: [earlier], day: "2026-11-09", offsetSeconds: west)
            .applying(wall: wall, offset: east, kept: (nil, west, true, false, false))
        XCTAssertEqual(logged.log, [earlier])
    }

    /// The older keys' day, and a write that morning in another zone: the noon seed would come after it, so the old
    /// zone goes in from the start of that day, and stays whatever the answer is. Without it the hours
    /// before the write would be read in the new zone once the set is the log's only entry: here 11:00 fits
    /// both the old zone and an unanswered new one, so it is not placed.
    func testAnOldZoneBeforeAMorningWriteIsKept() throws {
        let morning = WallSecond(iso: "2026-11-10T02:00:00")!   // UTC+11; the day before, 09:00, at UTC-6
        let legacy = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: west)
        let before = try XCTUnwrap(ClockSet(wall: WallSecond(iso: "2026-11-09T00:00:00")!, secondsFromGMT: west)).text
        let entry = try XCTUnwrap(ClockSet(wall: morning, secondsFromGMT: east)).text
        let sending = legacy.applying(wall: morning, offset: east, kept: (nil, east, false, false, true))
        XCTAssertEqual(sending.log, [before, entry + "?"])
        XCTAssertEqual(sending.applying(wall: morning, offset: east, kept: ("2026-11-10", east, true, true, false)).log, [before, entry])
        XCTAssertEqual(sending.applying(wall: morning, offset: east, kept: (nil, west, true, false, false)).log, [before])
        // The phone's rules know only the new zone.
        let map = RingClockMap(sets: ClockSetLog.parse(sending.log), unsure: ClockSetLog.parseUnsure(sending.log),
                               zone: FixedRulesZone(identifier: "new", steps: [(fromUnix: 0, offset: east)]))
        XCTAssertEqual(map.placeSlot(start: WallMinute(iso: "2026-11-10T11:00")!, minutes: 15), .ambiguous)
    }

    /// A full log: a write with no answer yet takes no entry out, so a rejection leaves the log as it was. A set
    /// the ring took takes the oldest one's place.
    func testARejectedWriteTakesNothingFromAFullLog() throws {
        let start = WallSecond(iso: "2026-01-01T08:00:00")!.secondsSince1970
        let full = try (0..<ClockSetLog.keep).map { n in
            try XCTUnwrap(ClockSet(wall: try XCTUnwrap(WallSecond(secondsSince1970: start + Int64(n) * 86_400)), secondsFromGMT: west)).text
        }
        let entry = try XCTUnwrap(ClockSet(wall: wall, secondsFromGMT: east)).text
        let sending = RingClockMemory(log: full, day: "2026-11-09", offsetSeconds: west)
            .applying(wall: wall, offset: east, kept: (nil, east, false, false, true))
        XCTAssertEqual(sending.log, full + [entry + "?"])
        XCTAssertEqual(sending.applying(wall: wall, offset: east, kept: (nil, east, false, false, true)).log, sending.log)
        XCTAssertEqual(sending.applying(wall: wall, offset: east, kept: (nil, west, true, false, false)).log, full)
        XCTAssertEqual(sending.applying(wall: wall, offset: east, kept: ("2026-11-11", east, true, true, false)).log,
                       Array(full.dropFirst()) + [entry])
    }

    /// Codex on PR 192 (round 6): the old zone also places that morning's readings before the write: 08:00 at UTC-6 is 14:00 UTC.
    func testAReadingBeforeAMorningWriteIsPlacedInTheOldZone() throws {
        let write = WallSecond(iso: "2026-11-10T10:00:00")!
        let memory = RingClockMemory(log: [], day: "2026-11-10", offsetSeconds: west)
            .applying(wall: write, offset: -5 * 3600, kept: ("2026-11-10", -5 * 3600, true, true, false))
        let map = RingClockMap(sets: ClockSetLog.parse(memory.log), unknownDays: memory.unknownDays(today: RingDay(iso: "2026-11-10")!),
                               zone: FixedRulesZone(identifier: "new", steps: [(fromUnix: 0, offset: -5 * 3600)]))
        XCTAssertEqual(map.placeSlot(start: WallMinute(iso: "2026-11-10T08:00")!, minutes: 15), .placed(offset: west))
    }

    /// Two writes in a row with no answer, then a rejection of the second: a full log loses nothing.
    func testUnansweredWritesInARowTakeNothingFromAFullLog() throws {
        let start = WallSecond(iso: "2026-01-01T08:00:00")!.secondsSince1970
        let full = try (0..<ClockSetLog.keep).map { n in
            try XCTUnwrap(ClockSet(wall: try XCTUnwrap(WallSecond(secondsSince1970: start + Int64(n) * 86_400)), secondsFromGMT: west)).text
        }
        let later = WallSecond(iso: "2026-11-12T09:00:00")!
        let a = RingClockMemory(log: full, day: "2026-11-09", offsetSeconds: west)
            .applying(wall: wall, offset: east, kept: (nil, east, false, false, true))
        let b = a.applying(wall: later, offset: west, kept: (nil, west, false, false, true))
        XCTAssertEqual(b.log.prefix(full.count), full[...])
        XCTAssertEqual(b.applying(wall: later, offset: west, kept: (nil, east, false, false, false)).log, a.log)
    }

    /// Codex on PR 192 (round 6): with no zone kept until this write, what the ring held before it is not placed in Apple Health:
    /// the recovered night of a ring at UTC-6 under a phone at UTC+11 would go 17 hours early. Later days are.
    func testReadingsBeforeTheFirstKnownZoneAreNotPlaced() throws {
        let today = RingDay(iso: "2026-11-10")!
        let zone = FixedRulesZone(identifier: "new", steps: [(fromUnix: 0, offset: east)])
        func map(_ memory: RingClockMemory) -> RingClockMap {
            RingClockMap(sets: ClockSetLog.parse(memory.log), unsure: ClockSetLog.parseUnsure(memory.log),
                         unknownDays: memory.unknownDays(today: today), zone: zone)
        }
        func night(_ m: RingClockMap) -> Placement { m.placeNight(start: WallMinute(iso: "2026-11-09T23:00")!, end: WallMinute(iso: "2026-11-10T07:00")!) }
        let none = RingClockMemory()
        XCTAssertEqual(night(map(none)), .ambiguous, "nothing kept at all")
        for kept in [("2026-11-11", east, true, true, false), (nil, east, false, false, true)] as [(day: String?, offsetSeconds: Int?, confirmed: Bool, log: Bool, maybe: Bool)] {
            let memory = none.applying(wall: wall, offset: east, kept: kept, ringDay: today, zoneLost: true)
            XCTAssertEqual(memory.log.count, 2)
            XCTAssertEqual(night(map(memory)), .ambiguous)
            XCTAssertEqual(map(memory).placeSlot(start: WallMinute(iso: "2026-11-10T08:00")!, minutes: 15), .ambiguous)
            XCTAssertNotEqual(map(memory).placeSlot(start: WallMinute(iso: "2026-11-12T08:00")!, minutes: 15), .ambiguous)
        }
        // A rejected write leaves nothing known.
        XCTAssertEqual(night(map(none.applying(wall: wall, offset: east, kept: (nil, nil, false, false, false), ringDay: today, zoneLost: true))), .ambiguous)
        // The first write was never answered, so the next one's readings before it are not known either.
        let unanswered = none.applying(wall: wall, offset: east, kept: (nil, east, false, false, true), ringDay: today, zoneLost: true)
        let again = unanswered.applying(wall: WallSecond(iso: "2026-11-13T09:00:00")!, offset: east, kept: ("2026-11-13", east, true, true, false),
                                        ringDay: RingDay(iso: "2026-11-13")!)
        XCTAssertEqual(ClockSetLog.parseUnknown(again.log).map(\.upperBound.iso), ["2026-11-10", "2026-11-13"])
        XCTAssertEqual(ClockSetLog.parse(again.log).count, 1, "a mark is no clock set")
        XCTAssertEqual(ClockSetLog.parseUnknown(["<", "<2026-13-40", "2026-11-10"]).count, 0)
    }

    /// What an older app kept: a day with its offset is a set the ring took; an offset alone, or none, is not known.
    func testAnOlderAppsKeysAreConfirmedOnlyWithTheirDay() {
        XCTAssertTrue(RingClockMemory(day: "2026-11-09", offsetSeconds: west).confirmed)
        XCTAssertFalse(RingClockMemory(offsetSeconds: west).confirmed)
        XCTAssertFalse(RingClockMemory(day: "2026-11-09").confirmed)
        XCTAssertFalse(RingClockMemory(day: "2026-11-09", confirmed: true).confirmed)
    }
}
