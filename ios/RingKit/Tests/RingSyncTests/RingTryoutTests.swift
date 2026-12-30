import RingGuard
import RingHealth
import RingKit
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

    /// Cancel, and then another tap on the same ring: the first try leaves nothing behind that stands in its way.
    @MainActor
    func test_aRingCanBeTriedAgainAfterCancel() async {
        for old in [nil, pin(1)] {
            let kept = MemoryPinStore(old), pins = TrialPinStore(kept), next = pin(2)
            var keeps = 0
            for step in ["connect", "discover", nil] {
                let link = TryoutLink(pins: pins, cancelAfter: step)
                let end = await Task {
                    await RingTryout.choose(next, link: link, pins: pins) {
                        keeps += 1
                        pins.keep()
                    }
                }.value
                XCTAssertEqual(end, step == nil ? .reached : .cancelled)
                XCTAssertFalse(link.calls.contains("write"), "nothing is sent to the ring")
                XCTAssertEqual(kept.load(), step == nil ? next : old)
            }
            XCTAssertEqual(keeps, 1)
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

    /// The whole handoff with a ring that behaves as a real one: it is found through the pin the link reads,
    /// stops advertising once connected, and can't be connected to a second time.
    @MainActor
    func test_theFirstSyncTakesTheOpenConnectionOver() async throws {
        for old in [nil, pin(1)] {
            let kept = MemoryPinStore(old), pins = TrialPinStore(kept)
            let next = RingPin(address: FakeRing.pinnedRingAddress, peripheralID: FakeRing.pinnedRingID)
            let fake = FakeRing(today: SyncFixture.today)
            let link = OneConnectionLink(fake, pins: pins)
            var keeps = 0
            let end = await RingTryout.choose(next, link: link, pins: pins, timeouts: SyncFixture.timeouts) {
                XCTAssertEqual(kept.load(), old)
                XCTAssertTrue(fake.writes.isEmpty, "nothing is sent before the ring is kept")
                keeps += 1
                pins.keep()
            }
            XCTAssertEqual(end, .reached)
            XCTAssertEqual(keeps, 1)
            XCTAssertEqual(kept.load(), next)
            let clock = fake.clock
            let engine = SyncEngine(link: link, history: try RingHistory.inMemory(), buildMode: .owner, settingsWrites: true,
                                    markerMode: { .owner }, wallNow: { SyncFixture.wall(after: clock.elapsed) },
                                    clock: clock, timeouts: SyncFixture.timeouts, onProgress: { _ in })
            let result = await engine.run()
            XCTAssertNil(result.failure)
            XCTAssertEqual(link.connections, 1)
            XCTAssertEqual(fake.disconnectCount, 1)
        }
    }

    /// The app stops the try while its good result is on the way to the main actor.
    @MainActor
    func test_aTryStoppedAfterTheRingAnsweredKeepsNothing() async {
        for old in [nil, pin(1)] {
            let kept = MemoryPinStore(old), pins = TrialPinStore(kept), next = pin(2)
            let link = TryoutLink(pins: pins)
            var keeps = 0
            let end = await Task {
                let tried = await RingTryout.run(next, link: link, pins: pins)
                XCTAssertEqual(tried, .reached)
                withUnsafeCurrentTask { $0?.cancel() }   // the background time ran out just now
                return await RingTryout.settle(tried, link: link, pins: pins) { keeps += 1 }
            }.value
            XCTAssertEqual(end, .cancelled)
            XCTAssertEqual(keeps, 0, "no sync and no saved change")
            XCTAssertEqual(link.calls, ["connect", "discover", "disconnect"])
            XCTAssertEqual(kept.load(), old)
            XCTAssertEqual(pins.load(), old)
        }
    }

    @MainActor
    func test_theAppKeepsNothingAfterAFailedTry() async {
        let kept = MemoryPinStore(pin(1)), pins = TrialPinStore(kept)
        let link = TryoutLink(pins: pins, failing: "discover", with: .discoveryFailed("x"))
        let end = await RingTryout.choose(pin(2), link: link, pins: pins) { XCTFail("kept") }
        XCTAssertEqual(end, .notReached(.discoveryFailed("x")))
        XCTAssertEqual(kept.load(), pin(1))
    }

    /// The sync schedule can survive an address match (#215). A clock binding
    /// still belongs to the exact pin, including the identifier on this phone.
    @MainActor
    func testTryingAnotherIdentifierCannotTransferTheClockBinding() async throws {
        let suite = "try-clock-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = UserDefaultsPinStore(defaults: defaults), pins = TrialPinStore(kept)
        let old = pin(1), next = RingPin(address: old.address, peripheralID: pin(2).peripheralID)
        kept.save(old)
        let log = [try XCTUnwrap(ClockSet(wall: SyncFixture.start, secondsFromGMT: -21600)).text]
        defaults.set(log, forKey: ClockSetLog.key)
        RingZoneBinding.save(open: false, for: old, defaults: defaults)
        for fails in [true, false] {
            let link = TryoutLink(pins: pins, failing: fails ? "discover" : nil)
            let end = await RingTryout.choose(next, link: link, pins: pins) {
                XCTAssertEqual(pins.triesAnotherRing(), false)
                pins.keep()
            }
            XCTAssertEqual(end, fails ? .notReached(.ringNotFound) : .reached)
            XCTAssertEqual(kept.load(), fails ? old : next)
            XCTAssertEqual(RingZoneBinding.isOpen(for: kept.load(), defaults: defaults), !fails)
            XCTAssertEqual(defaults.stringArray(forKey: ClockSetLog.key), log)
        }
    }

    func test_anEmptyPinSavedDuringATryDoesNotEndIt() {
        let kept = MemoryPinStore(pin(1)), pins = TrialPinStore(kept)
        pins.begin(pin(2))
        pins.save(nil)
        XCTAssertEqual(pins.load(), pin(2))
        pins.save(pin(3))
        XCTAssertEqual(kept.load(), pin(1))
        pins.drop()
        XCTAssertEqual(pins.load(), pin(1))
    }

    /// Ring A's pending connect finishes late, while the tapped ring B is searched for and is not there.
    func test_aLateConnectionOfTheOldRingIsNotTheTappedRingsAnswer() {
        let a = pin(1), b = pin(2)
        for tried in [b, RingPin(address: b.address, peripheralID: nil)] {
            var target = LinkTarget()
            target.adopt(a.peripheralID!)
            XCTAssertEqual(target.connected(a.peripheralID!, searching: false, pending: true), .cameIntoRange)
            XCTAssertTrue(target.startSearch(for: tried), "A is let go before the wait")
            XCTAssertEqual(target.connected(a.peripheralID!, searching: true, pending: false), .notWanted)
            // B turns up after all.
            target.adopt(b.peripheralID!)
            XCTAssertEqual(target.connected(a.peripheralID!, searching: true, pending: false), .notWanted)
            XCTAssertEqual(target.connected(b.peripheralID!, searching: true, pending: false), .reached)
            XCTAssertEqual(target.connected(b.peripheralID!, searching: false, pending: false), .notWanted)
        }
        // The same ring again: its open connection is used.
        var same = LinkTarget()
        XCTAssertFalse(same.startSearch(for: a))
        same.adopt(a.peripheralID!)
        XCTAssertFalse(same.startSearch(for: a))
        XCTAssertEqual(same.connected(a.peripheralID!, searching: true, pending: false), .reached)
    }

    func test_R3_aCopyOfTheTappedRingIsNotKept() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.ringAdvertising = false
        h.fake.lookalikeAdvertising = true
        let kept = MemoryPinStore(pin(1)), pins = TrialPinStore(kept)
        let tapped = RingPin(address: FakeRing.pinnedRingAddress, peripheralID: FakeRing.pinnedRingID)
        let link = OneConnectionLink(h.fake, pins: pins)
        let end = await RingTryout.run(tapped, link: link, pins: pins, timeouts: SyncFixture.timeouts)
        XCTAssertEqual(link.pinsAtConnect, [tapped], "searched for as the ring that was tapped")
        XCTAssertEqual(end, .notReached(.ringNotRecognised))
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertEqual(kept.load(), pin(1))
        XCTAssertEqual(pins.load(), pin(1))
    }

    /// The ring chosen before, paired and with a new identifier, is tapped without an address. Its address,
    /// learned during the try, shows that it is the same ring, so nothing known about it is forgotten.
    func test_theOldRingLearnedDuringTheTryIsNotAnotherRing() {
        let before = pin(1), newID = pin(9).peripheralID
        for (learned, isAnother) in [(before.address, false), (pin(2).address, true), (nil, true)] {
            let pins = TrialPinStore(MemoryPinStore(before))
            XCTAssertNil(pins.triesAnotherRing())
            pins.begin(RingPin(address: nil, peripheralID: newID))
            XCTAssertEqual(pins.triesAnotherRing(), true)
            if let learned { pins.save(RingPin(address: learned, peripheralID: newID)) }
            XCTAssertEqual(pins.triesAnotherRing(), isAnother)
        }
        let first = TrialPinStore(MemoryPinStore())
        first.begin(pin(1))
        XCTAssertNil(first.triesAnotherRing(), "no ring was chosen before")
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
    func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard check() else { return false }
        calls.append("write")
        return true
    }
    func nextEvent(timeout: Duration) async throws -> RingLinkEvent? { nil }
    func disconnect() async { calls.append("disconnect") }
    func checkSystemHold() async -> Bool { false }
}

/// The fake ring behind a link that reads its pin from the store the app gives it, as the phone's link does.
/// Once connected the ring no longer advertises, so a second connection fails.
private final class OneConnectionLink: RingLink, @unchecked Sendable {
    let fake: FakeRing
    let pins: TrialPinStore
    private var isOpen = false
    private(set) var connections = 0
    private(set) var pinsAtConnect: [RingPin] = []

    init(_ fake: FakeRing, pins: TrialPinStore) {
        self.fake = fake
        self.pins = pins
    }

    func connect(timeout: Duration) async throws {
        if let pin = pins.load() { pinsAtConnect.append(pin) }
        guard pins.load()?.peripheralID == FakeRing.pinnedRingID else { throw RingLinkError.ringNotFound }
        if isOpen { return }
        guard connections == 0 else { throw RingLinkError.ringNotFound }
        try await fake.connect(timeout: timeout)
        connections += 1
        isOpen = true
    }

    func discover(timeout: Duration) async throws { try await fake.discover(timeout: timeout) }
    func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        try await fake.write(request, onlyIf: check)
    }
    func nextEvent(timeout: Duration) async throws -> RingLinkEvent? { try await fake.nextEvent(timeout: timeout) }
    func disconnect() async {
        isOpen = false
        await fake.disconnect()
    }
    func checkSystemHold() async -> Bool { await fake.checkSystemHold() }
}
