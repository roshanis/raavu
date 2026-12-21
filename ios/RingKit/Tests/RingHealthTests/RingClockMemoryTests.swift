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

        let sending = legacy.applying(wall: wall, offset: east, kept: (nil, east, false))
        XCTAssertEqual(sending, RingClockMemory(log: [seed], day: nil, offsetSeconds: east))

        let took = sending.applying(wall: wall, offset: east, kept: ("2026-11-11", east, true))
        XCTAssertEqual(took, RingClockMemory(log: [seed, entry], day: "2026-11-11", offsetSeconds: east))

        let rejected = sending.applying(wall: wall, offset: east, kept: (nil, west, false))
        XCTAssertEqual(rejected, RingClockMemory(log: [seed], day: nil, offsetSeconds: west),
                       "the old zone back, the seed kept")
    }

    /// A seed whose moment is not before the write's is left out (as `ClockSetLog.recording`); a log that
    /// already has entries gets no seed.
    func testNoSeedAfterTheWriteOrIntoALog() throws {
        let morning = WallSecond(iso: "2026-11-09T09:00:00")!
        let same = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: west)
            .applying(wall: morning, offset: west, kept: (nil, west, false))
        XCTAssertEqual(same.log, [])
        let earlier = try XCTUnwrap(ClockSet(wall: WallSecond(iso: "2026-11-01T08:00:00")!, secondsFromGMT: west)).text
        let logged = RingClockMemory(log: [earlier], day: "2026-11-09", offsetSeconds: west)
            .applying(wall: wall, offset: east, kept: (nil, east, false))
        XCTAssertEqual(logged.log, [earlier])
    }

    /// With no offset kept, the phone's is assumed; one kept, or a phone offset no zone has, changes nothing.
    func testAssumingThePhonesZoneOnlyWhenNoneIsKept() {
        XCTAssertEqual(RingClockMemory().assuming(phoneOffset: west).offsetSeconds, west)
        XCTAssertEqual(RingClockMemory(offsetSeconds: east).assuming(phoneOffset: west).offsetSeconds, east)
        XCTAssertNil(RingClockMemory().assuming(phoneOffset: nil).offsetSeconds)
        XCTAssertNil(RingClockMemory().assuming(phoneOffset: 19 * 3600).offsetSeconds)
        let assumed = RingClockMemory(log: ["x"], day: "2026-11-09").assuming(phoneOffset: west)
        XCTAssertEqual(assumed.log, ["x"])
        XCTAssertEqual(assumed.day, "2026-11-09")
    }
}
