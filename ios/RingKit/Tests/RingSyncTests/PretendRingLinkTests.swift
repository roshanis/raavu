#if DEBUG && (targetEnvironment(simulator) || !os(iOS))   // as PretendRingLink.swift
import RingGuard
import RingKit
import RingTime
import XCTest
@testable import RingSync

/// The Simulator's pretend rings go through the same try and the same sync engine as a real one.
final class PretendRingLinkTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "PretendRingLinkTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func link(_ pins: RingPinStore) -> PretendRingLink {
        PretendRingLink(pinStore: pins, defaults: defaults,
                        pace: .init(search: .milliseconds(1), connect: .milliseconds(1), request: .zero),
                        today: { SyncFixture.today })
    }

    private func pin(_ ring: PretendRingLink.Ring) -> RingPin { RingPin(address: ring.address, peripheralID: ring.id) }

    /// `writes`: as the app asks before the settings are confirmed; afterwards it only reads them.
    private func sync(_ link: PretendRingLink, _ history: RingHistory, writes: Bool = true) async throws -> SyncResult {
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 30), .spo2(enabled: true),
                                           .stress(enabled: true), .hrv(enabled: true), .temperature(enabled: true)])
        let engine = SyncEngine(link: link, history: history, buildMode: .owner, settingsWrites: true, markerMode: { .owner },
                                wallNow: { SyncFixture.start }, timeouts: SyncFixture.timeouts)
        return await engine.run(SyncOptions(settingsProfile: writes ? profile : nil))
    }

    @MainActor
    func testTheWorkingRingIsListedTriedAndSyncedOverOneConnection() async throws {
        let kept = MemoryPinStore(), pins = TrialPinStore(kept), link = link(pins)
        let found = try await link.scanForCandidates()
        XCTAssertEqual(found.map(\.name), PretendRingLink.Ring.allCases.map(\.name))
        XCTAssertEqual(Set(found.map(\.id)).count, 3)
        guard case .pin(let tapped) = RingPin.choice(found[0], current: nil) else { return XCTFail("can't be pinned") }
        let end = await RingTryout.choose(tapped, link: link, pins: pins) { pins.keep() }
        XCTAssertEqual(end, .reached)
        XCTAssertEqual(kept.load(), tapped)
        let history = try RingHistory.inMemory()
        let result = try await sync(link, history)
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNotNil(result.clockSetTo)
        XCTAssertTrue(result.settingsDrift.isEmpty)
        // The app opened again, a new link: the ring still has the settings it was given.
        let again = try await sync(self.link(kept), history, writes: false)
        XCTAssertEqual(again.outcome, .complete)
        XCTAssertEqual(Set(again.settings), Set(result.settings))
        XCTAssertTrue(again.settings.contains(.heartRate(enabled: true, intervalMinutes: 30)))
    }

    @MainActor
    func testTheRingThatCannotConnectIsNotKept() async {
        let kept = MemoryPinStore(), pins = TrialPinStore(kept)
        let end = await RingTryout.choose(pin(.noAnswer), link: link(pins), pins: pins) { XCTFail("kept") }
        XCTAssertEqual(end, .notReached(.connectTimedOut))
        XCTAssertNil(kept.load())
    }

    @MainActor
    func testTheRingThatStopsOnceIsReadInWholeTheNextTime() async throws {
        let kept = MemoryPinStore(), pins = TrialPinStore(kept), link = link(pins), history = try RingHistory.inMemory()
        let end = await RingTryout.choose(pin(.stopsOnce), link: link, pins: pins) { pins.keep() }
        XCTAssertEqual(end, .reached)
        let stopped = try await sync(link, history)
        XCTAssertEqual(stopped.outcome, .failed)
        XCTAssertTrue(String(describing: stopped.failure).contains("pretend drop"), String(describing: stopped.failure))
        XCTAssertEqual(stopped.settings.count, SettingKind.allCases.count, "stopped after the settings")
        XCTAssertGreaterThan(stopped.rows.values.reduce(0, +), 0, "and in the middle of the history")
        XCTAssertNil(stopped.clockSetTo)
        let retried = try await sync(link, history, writes: false)
        XCTAssertEqual(retried.outcome, .complete)
        XCTAssertNotNil(retried.clockSetTo)
    }

    func testAPinThatIsNotWhollyThisRingsIsNotConnectedTo() async throws {
        for wrong in [RingPin(address: PretendRingLink.Ring.stopsOnce.address, peripheralID: PretendRingLink.Ring.works.id),
                      RingPin(address: PretendRingLink.Ring.works.address, peripheralID: UUID())] {
            do {
                try await link(MemoryPinStore(wrong)).connect(timeout: .seconds(1))
                XCTFail("connected")
            } catch { XCTAssertEqual(error as? RingLinkError, .ringNotRecognised) }
        }
        let slow = PretendRingLink(pinStore: MemoryPinStore(pin(.works)), defaults: defaults,
                                   pace: .init(search: .zero, connect: .seconds(60), request: .zero))
        do {
            try await slow.connect(timeout: .milliseconds(1))
            XCTFail("connected")
        } catch { XCTAssertEqual(error as? RingLinkError, .connectTimedOut) }
    }

    func testRefusedWritesSendNothingAndDoNotAdvanceThePretendDrop() async throws {
        let link = link(MemoryPinStore(pin(.stopsOnce)))
        try await link.connect(timeout: .seconds(1))
        try await link.discover(timeout: .seconds(1))
        let greeting = try await link.nextEvent(timeout: .seconds(1))
        XCTAssertEqual(greeting, .uart(SyntheticRing.packetSize()))
        let request = try PacketGuard.prepare(.battery, context: GuardContext(buildMode: .probe, markerMode: .probe,
                                                                             hostNow: SyncFixture.start))
        for _ in 1...PretendRingLink.stopsAtRequest {
            let sent = try await link.write(request, onlyIf: { false })
            XCTAssertFalse(sent)
        }
        XCTAssertFalse(defaults.bool(forKey: PretendRingLink.stoppedKey))
        let sent = try await link.write(request, onlyIf: { true })
        XCTAssertTrue(sent)
        guard case .uart = try await link.nextEvent(timeout: .seconds(1)) else { return XCTFail("missing battery") }
        let tail = try await link.nextEvent(timeout: .milliseconds(100))
        XCTAssertNil(tail)
        await link.disconnect()
    }

    func testALinkThatLetGoAnswersNothing() async throws {
        let link = link(MemoryPinStore(pin(.works)))
        try await link.connect(timeout: .seconds(1))
        link.cancelConnectionNow()
        do {
            _ = try await link.nextEvent(timeout: .zero)
            XCTFail("still connected")
        } catch { XCTAssertEqual(error as? RingLinkError, .notConnected) }
    }
}
#endif
