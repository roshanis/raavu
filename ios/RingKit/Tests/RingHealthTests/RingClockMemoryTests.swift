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

    /// With no offset kept, a sync's assumed one is kept as not known, and a day kept without its offset goes, so
    /// the clock is still due. One kept, or an offset no zone has (also the smallest number there is), changes nothing.
    func testAssumingAZoneOnlyWhenNoneIsKept() {
        XCTAssertEqual(RingClockMemory().assuming(phoneOffset: west), RingClockMemory(offsetSeconds: west, confirmed: false))
        XCTAssertEqual(RingClockMemory(offsetSeconds: east).assuming(phoneOffset: west).offsetSeconds, east)
        for bad in [nil, 19 * 3600, -19 * 3600, Int.min, Int.max] {
            XCTAssertEqual(RingClockMemory(day: "2026-11-09").assuming(phoneOffset: bad), RingClockMemory(day: "2026-11-09"))
        }
        let assumed = RingClockMemory(log: ["x"], day: "2026-11-09").assuming(phoneOffset: west)
        XCTAssertEqual(assumed, RingClockMemory(log: ["x"], day: nil, offsetSeconds: west, confirmed: false))
    }

    /// What an older app kept: a day with its offset is a set the ring took; an offset alone, or none, is not known.
    func testAnOlderAppsKeysAreConfirmedOnlyWithTheirDay() {
        XCTAssertTrue(RingClockMemory(day: "2026-11-09", offsetSeconds: west).confirmed)
        XCTAssertFalse(RingClockMemory(offsetSeconds: west).confirmed)
        XCTAssertFalse(RingClockMemory(day: "2026-11-09").confirmed)
        XCTAssertFalse(RingClockMemory(day: "2026-11-09", confirmed: true).confirmed)
    }
}
