// RingSyncTests: the ring-safety promises (docs/PROMISES.md R2, R3) on the phone's sync and ring pin.
// A made-up ring (FakeRing), made-up addresses and identifiers, and a fixed random seed.
import Foundation
import XCTest
@testable import RingSync
import RingKit

final class PromiseSyncTests: XCTestCase {
    func test_R2_aSyncWithAnyHistoryRequestMissingNeverSetsTheClock() async throws {
        let missing: [RingCommand] = [.activity(daysAgo: 0), .activity(daysAgo: 6), .hrv(daysAgo: 0), .hrv(daysAgo: 5),
                                      .stress, .hrLog(day: SyncFixture.day(2))]
        for command in missing {
            let h = try SyncHarness(build: .owner, marker: .owner)
            h.fake.script(command, [])
            _ = await h.run()
            XCTAssertFalse(h.fake.commands.contains(where: isSetTime), "\(command)")
            XCTAssertNil(h.fake.clockSetTo, "\(command)")
        }
    }

    func test_R2_aFullSyncSetsTheClockOnceAfterEveryHistoryRequest() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        _ = await h.run()
        let commands = h.fake.commands
        let clock = try XCTUnwrap(commands.firstIndex(where: isSetTime))
        XCTAssertEqual(commands.filter(isSetTime).count, 1)
        XCTAssertFalse(commands[(clock + 1)...].contains(where: isHistory))
        XCTAssertTrue(commands[..<clock].contains(where: isHistory))
    }

    private func address(_ n: UInt8) -> RingAddress { RingAddress(bytes: [0x02, 0, 0, 0, 0x01, n])! }

    private func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    func test_R3_onlyTheOneRingWithThePinnedAddressIsEverTaken() {
        var rng = SeededGenerator(5)
        let pinned = address(7)
        let pin = RingPin(address: pinned, peripheralID: uuid(7))
        for round in 0..<500 {
            var list: [RingCandidate] = []
            for i in 0..<Int(rng.next() % 6) {
                list.append(RingCandidate(peripheralID: uuid(100 + i), address: address(UInt8(20 + i)), name: "R09_\(i)",
                                          rssi: -50))
            }
            // Rings with no address seen and another identifier: never the pinned one.
            for i in 0..<Int(rng.next() % 3) {
                list.append(RingCandidate(peripheralID: uuid(200 + i), address: nil, name: "R10_\(i)", rssi: -60))
            }
            let copies = Int(rng.next() % 3)
            for i in 0..<copies {
                // The pinned address, seen with any identifier (CoreBluetooth may hand out a new one).
                list.append(RingCandidate(peripheralID: uuid(300 + i), address: pinned, name: nil, rssi: -40))
            }
            list.shuffle(using: &rng)
            switch pin.match(in: list) {
            case .notFound: XCTAssertEqual(copies, 0, "round \(round)")
            case .one(let ring): XCTAssertEqual(copies, 1); XCTAssertEqual(ring.address, pinned)
            case .several(let rings): XCTAssertEqual(rings.count, copies); XCTAssertGreaterThan(copies, 1)
            }
        }
    }

    func test_R3_theSearchNeverTakesADeviceOnItsAddressAlone() {
        let pin = RingPin(address: address(7), peripheralID: uuid(7))
        XCTAssertEqual(pin.sighting(address: address(7), peripheralID: uuid(7)), .pinned)
        XCTAssertEqual(pin.sighting(address: address(7), peripheralID: uuid(8)), .lookalike)
        XCTAssertEqual(pin.sighting(address: address(8), peripheralID: uuid(7)), .other)
        XCTAssertEqual(pin.sighting(address: address(8), peripheralID: uuid(8)), .other)
        XCTAssertEqual(pin.sighting(address: nil, peripheralID: uuid(7)), .other)
        // Pinned while paired (no address known): this phone's identifier decides.
        let paired = RingPin(address: nil, peripheralID: uuid(7))
        XCTAssertEqual(paired.sighting(address: address(7), peripheralID: uuid(7)), .pinned)
        XCTAssertEqual(paired.sighting(address: address(7), peripheralID: uuid(8)), .other)
        // An address and no identifier: choose the ring again.
        XCTAssertEqual(RingPin(address: address(7)).sighting(address: address(7), peripheralID: uuid(7)), .lookalike)
    }

    func test_R3_aCopyOfYourRingsAddressIsNeverConnectedTo() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.ringAdvertising = false
        h.fake.lookalikeAdvertising = true
        let refused = await h.run()
        XCTAssertEqual(refused.failure, .connect(.ringNotRecognised))
        XCTAssertFalse(refused.systemHold)
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertEqual(h.fake.connectsByScan + h.fake.connectsThroughSystemLink, 0)
        // Seen first, it does not keep the sync from the real ring either.
        h.fake.ringAdvertising = true
        let reached = await h.engine.run()
        XCTAssertNil(reached.failure)
        XCTAssertEqual(h.fake.connectsByScan, 1)
    }

    func test_R3_aSlowConnectionToYourRingIsNotAskedToBeChosenAgain() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.lookalikeAdvertising = true
        h.fake.connectionStalls = true
        let slow = await h.run()
        XCTAssertEqual(slow.failure, .connect(.ringNotFound))
        XCTAssertTrue(h.fake.writes.isEmpty)
        // The next try starts clean, and the pin is as it was.
        h.fake.connectionStalls = false
        let reached = await h.engine.run()
        XCTAssertNil(reached.failure)
    }

    func test_R3_whatASearchSawDecidesItsError() {
        let pin = RingPin(address: address(7), peripheralID: uuid(7))
        var search = PinnedSearch(pin: pin)
        XCTAssertEqual(search.timeoutError(hold: .none), .ringNotFound)
        XCTAssertFalse(search.take(address: address(8), peripheralID: uuid(9)))
        XCTAssertEqual(search.timeoutError(hold: .none), .ringNotFound)
        XCTAssertFalse(search.take(address: address(7), peripheralID: uuid(8)))
        XCTAssertEqual(search.timeoutError(hold: .none), .ringNotRecognised)
        XCTAssertEqual(search.timeoutError(hold: .anotherRing), .heldBySystem)
        // The copy first, then the real ring: it is taken, and a timeout now is only a slow connection.
        XCTAssertTrue(search.take(address: address(7), peripheralID: uuid(7)))
        XCTAssertEqual(search.timeoutError(hold: .none), .ringNotFound)
        XCTAssertEqual(PinnedSearch(pin: pin).timeoutError(hold: .none), .ringNotFound)
    }

    func test_R3_anAdvertisementAfterYourRingIsJudgedOnItsOwn() {
        let pin = RingPin(address: address(7), peripheralID: uuid(7))
        let others: [(String, RingAddress?, UUID)] = [("a copy", address(7), uuid(8)), ("another ring", address(8), uuid(9)),
                                                      ("no address", nil, uuid(9))]
        for (name, otherAddress, id) in others {
            var search = PinnedSearch(pin: pin)
            XCTAssertTrue(search.take(address: address(7), peripheralID: uuid(7)), name)
            XCTAssertFalse(search.take(address: otherAddress, peripheralID: id), name)
            XCTAssertTrue(search.foundPinned, name)
            XCTAssertEqual(search.timeoutError(hold: .none), .ringNotFound, name)
        }
    }

    func test_R3_aRingThatCannotBeShownToBeYoursIsNeverPinnedSilently() {
        let pin = RingPin(address: address(7), peripheralID: uuid(7))
        // Advertising with no address and not paired: nothing could prove it later.
        XCTAssertEqual(RingPin.choice(RingCandidate(peripheralID: uuid(1), address: nil, name: "R09", rssi: -40),
                                      current: pin), .cannotPin)
        // Another ring paired to this phone, while the pin has an address: ask first.
        let otherPaired = RingCandidate(peripheralID: uuid(2), address: nil, name: "R09", rssi: 0, pairedToThisPhone: true)
        XCTAssertTrue(RingPin.needsConfirmation(otherPaired, current: pin))
        // A paired ring with another identifier never matches an address-checked pin.
        XCTAssertEqual(pin.match(in: [otherPaired]), .notFound)
    }
}

/// A seeded generator for shuffles (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

