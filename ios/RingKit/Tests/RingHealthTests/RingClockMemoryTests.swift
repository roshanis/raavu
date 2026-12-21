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
    /// zone goes in at the second before the write, and stays whatever the answer is. Without it the hours
    /// before the write would be read in the new zone once the set is the log's only entry: here 11:00 fits
    /// both the old zone and an unanswered new one, so it is not placed.
    func testAnOldZoneBeforeAMorningWriteIsKept() throws {
        let morning = WallSecond(iso: "2026-11-10T02:00:00")!   // UTC+11; the day before, 09:00, at UTC-6
        let legacy = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: west)
        let before = try XCTUnwrap(ClockSet(wall: WallSecond(iso: "2026-11-09T08:59:59")!, secondsFromGMT: west)).text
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

    /// What an older app kept: a day with its offset is a set the ring took; an offset alone, or none, is not known.
    func testAnOlderAppsKeysAreConfirmedOnlyWithTheirDay() {
        XCTAssertTrue(RingClockMemory(day: "2026-11-09", offsetSeconds: west).confirmed)
        XCTAssertFalse(RingClockMemory(offsetSeconds: west).confirmed)
        XCTAssertFalse(RingClockMemory(day: "2026-11-09").confirmed)
        XCTAssertFalse(RingClockMemory(day: "2026-11-09", confirmed: true).confirmed)
    }
}
