// RingHealthTests: what the phone keeps about the ring's clock across one clock write's callbacks
// (issue 191). Synthetic values only.
import XCTest
import RingHealth
import RingTime

final class RingClockMemoryTests: XCTestCase {
    private let wall = WallSecond(iso: "2026-11-11T01:00:00")!
    private let west = -6 * 3600, east = 11 * 3600

    private let taken = (took: true, sure: true), silent = (took: true, sure: false)
    private let unanswered = (took: false, sure: false), rejected = (took: false, sure: true)

    /// An older app's two keys and an empty log: a set the ring took goes in after their seed. Without an answer, or
    /// rejected, nothing is lost: the keys stay, so the next set that is taken still puts the seed in.
    func testEachAnswer() throws {
        let before = RingClockMemory(day: "2026-11-09", offsetSeconds: west)
        let seed = try XCTUnwrap(ClockSetLog.seed(lastSetDay: "2026-11-09", lastSetOffset: west)).text
        let entry = try XCTUnwrap(ClockSet(wall: wall, secondsFromGMT: east)).text
        func after(_ kept: (took: Bool, sure: Bool)) -> RingClockMemory { before.applying(wall: wall, offset: east, kept: kept) }

        XCTAssertEqual(after(taken), RingClockMemory(log: [seed, entry], day: "2026-11-11", offsetSeconds: east))
        XCTAssertEqual(after(taken).ringOffsetSeconds, east)
        XCTAssertEqual(after(silent), RingClockMemory(log: [seed, entry], day: "2026-11-11", offsetSeconds: east, zoneOpen: true))
        XCTAssertNil(after(silent).ringOffsetSeconds, "a rejection may still come")
        XCTAssertEqual(after(unanswered), RingClockMemory(day: "2026-11-09", offsetSeconds: west, zoneOpen: true))
        XCTAssertNil(after(unanswered).ringOffsetSeconds)
        XCTAssertEqual(after(rejected), before)

        // The next set the ring takes closes the zone again; one it rejects leaves it open.
        let later = WallSecond(iso: "2026-11-11T13:00:00")!
        let retry = try XCTUnwrap(ClockSet(wall: later, secondsFromGMT: east)).text
        XCTAssertEqual(after(unanswered).applying(wall: later, offset: east, kept: taken),
                       RingClockMemory(log: [seed, retry], day: "2026-11-11", offsetSeconds: east))
        XCTAssertEqual(after(unanswered).applying(wall: later, offset: east, kept: rejected), after(unanswered))
        XCTAssertNil(after(unanswered).applying(wall: later, offset: west, kept: unanswered).ringOffsetSeconds)
    }

    func testAnotherRingIsClearedOnlyByAKeptSet() {
        let before = RingClockMemory(log: ["old"], day: "2026-11-11", offsetSeconds: west, anotherRing: true)
        XCTAssertNil(before.ringOffsetSeconds)
        for outcome in [unanswered, rejected, silent, taken] {
            let after = before.applying(wall: wall, offset: west, kept: outcome)
            XCTAssertEqual(after.anotherRing, !outcome.took)
            XCTAssertEqual(after.ringOffsetSeconds, outcome.took && outcome.sure ? west : nil)
            if !outcome.took { XCTAssertEqual(after.log, before.log) }
        }
    }

    /// Even a same-zone write is uncertain until the closing read succeeds.
    func testAnUnansweredSetInTheSameZoneLeavesItOpen() {
        let before = RingClockMemory(day: "2026-11-09", offsetSeconds: west)
        XCTAssertTrue(before.applying(wall: wall, offset: west, kept: unanswered).zoneOpen)
        XCTAssertNil(before.applying(wall: wall, offset: west, kept: silent).ringOffsetSeconds)
        XCTAssertNil(RingClockMemory().applying(wall: wall, offset: west, kept: silent).ringOffsetSeconds, "none was known")
    }

    /// Codex on PR 192: the older app set the clock at 07:00, a set in another zone at 10:00 is rejected or not
    /// answered, and the one at 17:00 is taken. The noon seed goes in then, so 14:00 is read in the old zone: 20:00 UTC.
    func testAMorningSetThatFailedKeepsTheOlderKeysSeed() throws {
        for kept in [rejected, unanswered] {
            let memory = RingClockMemory(day: "2026-11-10", offsetSeconds: west)
                .applying(wall: WallSecond(iso: "2026-11-10T10:00:00")!, offset: -5 * 3600, kept: kept)
                .applying(wall: WallSecond(iso: "2026-11-10T17:00:00")!, offset: -5 * 3600, kept: taken)
            let map = RingClockMap(sets: ClockSetLog.parse(memory.log),
                                   zone: FixedRulesZone(identifier: "new", steps: [(fromUnix: 0, offset: -5 * 3600)]))
            XCTAssertEqual(map.placeSlot(start: WallMinute(iso: "2026-11-10T14:00")!, minutes: 15), .placed(offset: west))
        }
    }

    /// A full log: only a set the ring took takes the oldest one's place, and once, however many callbacks it had.
    func testOnlyASetTheRingTookChangesAFullLog() throws {
        let start = WallSecond(iso: "2026-01-01T08:00:00")!.secondsSince1970
        let full = try (0..<ClockSetLog.keep).map { n in
            try XCTUnwrap(ClockSet(wall: try XCTUnwrap(WallSecond(secondsSince1970: start + Int64(n) * 86_400)), secondsFromGMT: west)).text
        }
        let entry = try XCTUnwrap(ClockSet(wall: wall, secondsFromGMT: east)).text
        let before = RingClockMemory(log: full, day: "2026-11-09", offsetSeconds: west)
        for kept in [unanswered, rejected] { XCTAssertEqual(before.applying(wall: wall, offset: east, kept: kept).log, full) }
        for kept in [silent, taken] {
            XCTAssertEqual(before.applying(wall: wall, offset: east, kept: kept).log, Array(full.dropFirst()) + [entry])
        }
    }
}
