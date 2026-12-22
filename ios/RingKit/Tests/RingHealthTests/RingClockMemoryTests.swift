// RingHealthTests: what the phone keeps about the ring's clock across one clock write's two callbacks
// (issue 191). Synthetic values only.
import XCTest
import RingHealth
import RingTime

final class RingClockMemoryTests: XCTestCase {
    private let wall = WallSecond(iso: "2026-11-11T01:00:00")!
    private let west = -6 * 3600, east = 11 * 3600

    /// An older app's two keys and an empty log: the seed goes in at the first callback (sending), while
    /// the keys are still the old ones, and stays whatever the second one says. The set itself goes in only
    /// once the ring took it.
    func testTheOlderKeysSeedIsTakenAtTheFirstWriteAndKept() throws {
        let legacy = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: west)
        let seed = try XCTUnwrap(ClockSetLog.seed(lastSetDay: "2026-11-09", lastSetOffset: west)).text
        let entry = try XCTUnwrap(ClockSet(wall: wall, secondsFromGMT: east)).text

        let sending = legacy.applying(wall: wall, offset: east, kept: (nil, east, false))
        XCTAssertEqual(sending, RingClockMemory(log: [seed], day: nil, offsetSeconds: east))

        let took = sending.applying(wall: wall, offset: east, kept: ("2026-11-11", east, true))
        XCTAssertEqual(took, RingClockMemory(log: [seed, entry], day: "2026-11-11", offsetSeconds: east))

        let rejected = sending.applying(wall: wall, offset: east, kept: (nil, west, false))
        XCTAssertEqual(rejected, RingClockMemory(log: [seed], day: nil, offsetSeconds: west), "the old zone back, the seed kept")

        // No answer (or the app stopped before it): nothing more in the log; the next set the ring takes goes in.
        let unanswered = sending.applying(wall: wall, offset: east, kept: (nil, east, false))
        XCTAssertEqual(unanswered, sending)
        let later = WallSecond(iso: "2026-11-11T13:00:00")!
        let retry = try XCTUnwrap(ClockSet(wall: later, secondsFromGMT: east)).text
        XCTAssertEqual(unanswered.applying(wall: later, offset: east, kept: ("2026-11-11", east, true)).log, [seed, retry])
    }

    /// The seed never comes after the write; a log that already has entries gets no seed; nothing kept, nothing seeded.
    func testNoSeedAfterTheWriteOrIntoALog() throws {
        let morning = WallSecond(iso: "2026-11-09T09:00:00")!
        XCTAssertEqual(RingClockMemory(day: "2026-11-09", offsetSeconds: west)
            .applying(wall: morning, offset: west, kept: (nil, west, false)).log, [])
        XCTAssertEqual(RingClockMemory().applying(wall: wall, offset: east, kept: (nil, east, false)),
                       RingClockMemory(offsetSeconds: east))
        let earlier = try XCTUnwrap(ClockSet(wall: WallSecond(iso: "2026-11-01T08:00:00")!, secondsFromGMT: west)).text
        let logged = RingClockMemory(log: [earlier], day: "2026-11-09", offsetSeconds: west)
            .applying(wall: wall, offset: east, kept: (nil, west, false))
        XCTAssertEqual(logged.log, [earlier])
    }

    /// A full log: a write the ring did not take, or has not answered yet, takes no entry out. One it took takes the
    /// oldest one's place.
    func testOnlyASetTheRingTookChangesAFullLog() throws {
        let start = WallSecond(iso: "2026-01-01T08:00:00")!.secondsSince1970
        let full = try (0..<ClockSetLog.keep).map { n in
            try XCTUnwrap(ClockSet(wall: try XCTUnwrap(WallSecond(secondsSince1970: start + Int64(n) * 86_400)), secondsFromGMT: west)).text
        }
        let entry = try XCTUnwrap(ClockSet(wall: wall, secondsFromGMT: east)).text
        let sending = RingClockMemory(log: full, day: "2026-11-09", offsetSeconds: west)
            .applying(wall: wall, offset: east, kept: (nil, east, false))
        XCTAssertEqual(sending.log, full)
        XCTAssertEqual(sending.applying(wall: wall, offset: east, kept: (nil, west, false)).log, full)
        XCTAssertEqual(sending.applying(wall: wall, offset: east, kept: ("2026-11-11", east, true)).log,
                       Array(full.dropFirst()) + [entry])
    }
}
