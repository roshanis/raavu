import RingGuard
import XCTest
@testable import RingSync

/// Choosing a ring: it is kept only after it has answered (`RingTryout`, `TrialPinStore`).
final class RingTryoutTests: XCTestCase {
    private func pin(_ last: UInt8) -> RingPin {
        RingPin(address: RingAddress(bytes: [1, 2, 3, 4, 5, last]),
                peripheralID: UUID(uuidString: "00000000-0000-0000-0000-0000000000" + String(format: "%02X", last)))
    }

    func test_theLinkSeesTheTriedRing_thePhoneKeepsTheOldOneUntilItAnswers() async {
        for old in [nil, pin(1)] {
            let kept = MemoryPinStore(old), pins = TrialPinStore(kept)
            let link = TryoutLink(pins: pins)
            let end = await RingTryout.run(pin(2), link: link, pins: pins)
            XCTAssertEqual(end, .reached)
            XCTAssertEqual(link.pinAtConnect, pin(2))
            XCTAssertEqual(link.calls, ["connect", "discover"], "the connection stays open for the first sync")
            XCTAssertEqual(kept.load(), old, "not kept before the app says so")
            pins.keep()
            XCTAssertEqual(kept.load(), pin(2))
            XCTAssertEqual(pins.load(), pin(2))
        }
    }

    func test_aRingThatDoesNotAnswerLeavesTheChosenRingAsItWas() async {
        for old in [nil, pin(1)] {
            for (step, error) in [("connect", RingLinkError.ringNotFound), ("connect", .ringNotRecognised),
                                  ("connect", .connectFailed("x")), ("discover", .discoveryFailed("no service")),
                                  ("discover", .missingCharacteristic("x"))] {
                let kept = MemoryPinStore(old), pins = TrialPinStore(kept)
                let link = TryoutLink(pins: pins, failing: step, with: error)
                let end = await RingTryout.run(pin(2), link: link, pins: pins)
                XCTAssertEqual(end, .notReached(error), step)
                XCTAssertEqual(link.calls.last, "disconnect", step)
                XCTAssertEqual(kept.load(), old, step)
                XCTAssertEqual(pins.load(), old, step)
                pins.keep()   // nothing left to keep
                XCTAssertEqual(kept.load(), old, step)
            }
        }
    }

    func test_aStopDuringTheTryKeepsNothing() async {
        for step in ["connect", "discover"] {
            let kept = MemoryPinStore(pin(1)), pins = TrialPinStore(kept)
            let link = TryoutLink(pins: pins, cancelAfter: step)
            let next = pin(2)
            let end = await Task { await RingTryout.run(next, link: link, pins: pins) }.value
            XCTAssertEqual(end, .cancelled, step)
            XCTAssertEqual(link.calls.last, "disconnect", step)
            XCTAssertEqual(kept.load(), pin(1), step)
            XCTAssertEqual(pins.load(), pin(1), step)
        }
    }

    func test_whatTheLinkLearnsAboutTheTriedRingIsKeptWithItOrDropped() {
        let learned = pin(2), byID = RingPin(address: nil, peripheralID: learned.peripheralID)
        for keeps in [true, false] {
            let kept = MemoryPinStore(pin(1)), pins = TrialPinStore(kept)
            pins.begin(byID)
            pins.save(learned)   // its address, seen while scanning
            XCTAssertEqual(kept.load(), pin(1))
            if keeps { pins.keep() } else { pins.drop() }
            XCTAssertEqual(kept.load(), keeps ? learned : pin(1))
        }
        // Without a try the store is the phone's own.
        let kept = MemoryPinStore(), pins = TrialPinStore(kept)
        pins.save(pin(3))
        XCTAssertEqual(kept.load(), pin(3))
        pins.save(nil)
        XCTAssertNil(kept.load())
    }

    func test_theFirstSyncTakesTheRingOverAndNothingIsWrittenBefore() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        let pins = TrialPinStore(MemoryPinStore())
        let end = await RingTryout.run(RingPin(address: FakeRing.pinnedRingAddress, peripheralID: FakeRing.pinnedRingID),
                                       link: h.fake, pins: pins, timeouts: SyncFixture.timeouts)
        XCTAssertEqual(end, .reached)
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertEqual(h.fake.disconnectCount, 0)
        let result = await h.engine.run()
        XCTAssertNil(result.failure)
        XCTAssertEqual(h.fake.disconnectCount, 1)
    }

    func test_R3_aCopyOfTheTappedRingIsNotKept() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.ringAdvertising = false
        h.fake.lookalikeAdvertising = true
        let kept = MemoryPinStore(pin(1)), pins = TrialPinStore(kept)
        let end = await RingTryout.run(RingPin(address: FakeRing.pinnedRingAddress, peripheralID: FakeRing.pinnedRingID),
                                       link: h.fake, pins: pins, timeouts: SyncFixture.timeouts)
        XCTAssertEqual(end, .notReached(.ringNotRecognised))
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertEqual(kept.load(), pin(1))
    }
}

/// A link that notes what is called and the pin it would read, and fails or is cancelled at a chosen step.
private final class TryoutLink: RingLink, @unchecked Sendable {
    let pins: TrialPinStore
    let failing: String?
    let error: RingLinkError
    let cancelAfter: String?
    private(set) var calls: [String] = []
    private(set) var pinAtConnect: RingPin?

    init(pins: TrialPinStore, failing: String? = nil, with error: RingLinkError = .ringNotFound, cancelAfter: String? = nil) {
        self.pins = pins
        self.failing = failing
        self.error = error
        self.cancelAfter = cancelAfter
    }

    private func step(_ name: String) throws {
        calls.append(name)
        if failing == name { throw error }
        if cancelAfter == name { withUnsafeCurrentTask { $0?.cancel() } }
    }

    func connect(timeout: Duration) async throws {
        pinAtConnect = pins.load()
        try step("connect")
    }

    func discover(timeout: Duration) async throws { try step("discover") }
    func write(_ request: GuardedWrite) async throws { calls.append("write") }
    func nextEvent(timeout: Duration) async throws -> RingLinkEvent? { nil }
    func disconnect() async { calls.append("disconnect") }
    func checkSystemHold() async -> Bool { false }
}
