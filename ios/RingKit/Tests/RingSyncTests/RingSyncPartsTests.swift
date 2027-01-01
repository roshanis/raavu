// RingSyncTests: the parts under the engine. The wait rules, the fake's synthetic replies, the ring
// pin and the asynchronous sync session. Synthetic data only.
import Foundation
import XCTest
@testable import RingSync
import RingKit

final class ReplyWaitTests: XCTestCase {
    let timeouts = SyncFixture.timeouts

    func testTheFirstReplyLimitThenTheStallLimit() throws {
        var wait = ReplyWait(command: .hrLog(day: SyncFixture.today), sentAt: .seconds(10), timeouts: timeouts)
        XCTAssertEqual(wait.deadline, .seconds(15))
        XCTAssertNil(wait.statusIfExpired(at: .seconds(14)))
        XCTAssertEqual(wait.statusIfExpired(at: .seconds(15)), .timedOut)

        let header = try RingPacket(validating: SyntheticRing.heartRateLog(day: SyncFixture.today)[0])
        XCTAssertTrue(wait.accept(header, bytes: header.bytes, at: .seconds(12)))
        XCTAssertEqual(wait.deadline, .seconds(15))   // 12 + 3 s stall
        XCTAssertEqual(wait.statusIfExpired(at: .seconds(15)), .stalled)
        XCTAssertEqual(wait.packets.count, 1)
    }

    func testTheOverallLimitWinsOverAStreamOfPackets() throws {
        var wait = ReplyWait(command: .activity(daysAgo: 0), sentAt: .zero, timeouts: timeouts)
        let header = try RingPacket(validating: SyntheticRing.packet(RingCommandID.activity, [0xF0, 99, 0x01]))
        XCTAssertTrue(wait.accept(header, bytes: header.bytes, at: .seconds(19)))
        XCTAssertEqual(wait.deadline, .seconds(20))
    }

    func testRepliesThatMayNeverComeWaitBriefly() {
        let clock = WallSecond(iso: "2026-11-10T08:00:00")!
        for command: RingCommand in [.setTime(clock, language: .english), .liveStop(.heartRate),
                                     .settingsWrite(.spo2(enabled: true))] {
            let wait = ReplyWait(command: command, sentAt: .zero, timeouts: timeouts)
            XCTAssertTrue(wait.replyOptional)
            XCTAssertEqual(wait.deadline, timeouts.optionalReply)
            XCTAssertEqual(wait.statusIfExpired(at: timeouts.optionalReply), .noReplyNeeded)
        }
        XCTAssertFalse(ReplyWait(command: .battery, sentAt: .zero, timeouts: timeouts).replyOptional)
    }

    func testStressWaitsOnlyBrieflyForTheEndMarkerOnceTheDayIsIn() throws {
        var wait = ReplyWait(command: .stress, sentAt: .zero, timeouts: timeouts)
        let packets = SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20, endMarker: false)
        for (i, bytes) in packets.enumerated() {
            XCTAssertTrue(wait.accept(try RingPacket(validating: bytes), bytes: bytes, at: .milliseconds(100 * (i + 1))))
        }
        XCTAssertTrue(wait.tracker.coversWholeDay)
        XCTAssertNil(wait.status)
        XCTAssertEqual(wait.deadline, .milliseconds(500) + timeouts.endMarkerGrace)
        XCTAssertEqual(wait.statusIfExpired(at: wait.deadline), .complete)
    }

    func testAV2WaitKeepsEveryChunkAndEndsOnItsFrame() {
        var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
        XCTAssertEqual(wait.deadline, timeouts.firstReply)
        let chunks = SyntheticRing.chunks(SyntheticRing.temperatureFrame())
        XCTAssertGreaterThan(chunks.count, 2)
        for (i, chunk) in chunks.enumerated() {
            XCTAssertNil(wait.status)
            wait.accept(chunk: chunk, at: .milliseconds(10 * (i + 1)), retry: false)
        }
        XCTAssertEqual(wait.status, .complete)
        XCTAssertEqual(wait.packets, chunks)
        // A UART packet is not part of a V2 reply.
        let battery = try! RingPacket(validating: SyntheticRing.battery(BatteryStatus(percent: 50, charging: false)))
        XCTAssertFalse(wait.accept(battery, bytes: battery.bytes, at: .seconds(1)))
    }

    func testTemperatureKeepsEveryFrameAndEndsOnTheFrameForToday() {
        // The R09's answer: three frames, days_ago 02, 01 and 00, one notification each.
        var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
        let frames = SyntheticRing.temperatureFrames()
        XCTAssertEqual(frames.count, 3)
        wait.accept(chunk: frames[0], at: .milliseconds(20), retry: false)
        XCTAssertNil(wait.status)
        XCTAssertTrue(wait.tracker.endsOnQuiet)
        XCTAssertEqual(wait.deadline, .milliseconds(20) + timeouts.bigDataFrameGap)
        wait.accept(chunk: frames[1], at: .milliseconds(40), retry: false)
        XCTAssertNil(wait.status)
        wait.accept(chunk: frames[2], at: .milliseconds(60), retry: false)
        XCTAssertEqual(wait.status, .complete)
        XCTAssertEqual(wait.packets, frames)
        XCTAssertEqual(wait.tracker.acceptedCount, 3)
    }

    func testTemperatureEndsCompleteAfterAQuietGapWithTheFramesSoFar() {
        // Frame 00 never comes: the wait ends after the frame gap, complete, with frames 02 and 01.
        var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
        let frames = SyntheticRing.temperatureFrames()
        wait.accept(chunk: frames[0], at: .seconds(1), retry: false)
        wait.accept(chunk: frames[1], at: .seconds(2), retry: false)
        XCTAssertNil(wait.status)
        XCTAssertEqual(wait.deadline, .seconds(2) + timeouts.bigDataFrameGap)
        XCTAssertNil(wait.statusIfExpired(at: .seconds(2) + timeouts.bigDataFrameGap - .milliseconds(1)))
        XCTAssertEqual(wait.statusIfExpired(at: wait.deadline), .complete)
        XCTAssertEqual(wait.packets, Array(frames.prefix(2)))
    }

    func testTemperatureWithoutAWholeFrameStillStalls() {
        // Before one whole frame is in, the stall rule applies as for any reply.
        var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
        let chunks = SyntheticRing.chunks(SyntheticRing.temperatureFrame(daysAgo: 2))
        wait.accept(chunk: chunks[0], at: .seconds(1), retry: false)
        XCTAssertFalse(wait.tracker.endsOnQuiet)
        XCTAssertEqual(wait.deadline, .seconds(1) + timeouts.stall)
        XCTAssertEqual(wait.statusIfExpired(at: wait.deadline), .stalled)
    }

    func testTheTemperatureFrameGapIsShortAndNeverOutlastsTheRequest() {
        var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
        wait.accept(chunk: SyntheticRing.temperatureFrame(daysAgo: 1), at: timeouts.bigDataRequest - .seconds(1),
                    retry: false)
        XCTAssertEqual(wait.deadline, timeouts.bigDataRequest)
        XCTAssertEqual(wait.statusIfExpired(at: timeouts.bigDataRequest), .complete)

        let standard = SyncTimeouts.standard
        XCTAssertEqual(standard.bigDataFrameGap, standard.stall)
        XCTAssertEqual(standard.bigDataFrameGap, .seconds(3))
        XCTAssertLessThan(standard.bigDataFrameGap, standard.bigDataRequest)
    }

    func testACorruptTemperatureFrameEndsTheWaitOnlyOnTheFrameForToday() {
        let frames = SyntheticRing.temperatureFrames()
        let script = [frames[0], SyntheticRing.corrupted(frames[1]), frames[2]]
        for retry in [false, true] {
            var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
            wait.accept(chunk: script[0], at: .milliseconds(20), retry: retry)
            wait.accept(chunk: script[1], at: .milliseconds(40), retry: retry)
            XCTAssertNil(wait.status, "retry \(retry)")
            XCTAssertNotNil(wait.tracker.corruptFrame)
            wait.accept(chunk: script[2], at: .milliseconds(60), retry: retry)
            XCTAssertEqual(wait.status, retry ? SyncStepStatus.corruptFrame : SyncStepStatus.corruptFrameRetried)
            XCTAssertEqual(wait.packets, script)
        }
    }

    func testACorruptLastTemperatureFrameEndsTheWaitOnTheQuietGapAsCorrupt() {
        let frames = SyntheticRing.temperatureFrames()
        var wait = ReplyWait(command: .v2(.temperature), sentAt: .zero, timeouts: timeouts)
        wait.accept(chunk: frames[0], at: .seconds(1), retry: false)
        wait.accept(chunk: frames[1], at: .seconds(2), retry: false)
        wait.accept(chunk: SyntheticRing.corrupted(frames[2]), at: .seconds(3), retry: false)
        XCTAssertNil(wait.status)
        XCTAssertEqual(wait.deadline, .seconds(3) + timeouts.bigDataFrameGap)
        XCTAssertNil(wait.statusIfExpired(at: wait.deadline - .milliseconds(1)))
        XCTAssertEqual(wait.statusIfExpired(at: wait.deadline), .corruptFrameRetried)
        XCTAssertEqual(wait.statusIfExpired(at: wait.deadline, retry: true), .corruptFrame)
        XCTAssertEqual(wait.packets.count, 3)
    }

    func testSleepAndSpO2StillEndOnTheirOneFrame() {
        let cases: [(BigDataType, [UInt8])] = [(.sleep, SyntheticRing.sleepFrame()), (.spo2, SyntheticRing.spo2Frame())]
        for (type, frame) in cases {
            var wait = ReplyWait(command: .v2(type), sentAt: .zero, timeouts: timeouts)
            wait.accept(chunk: frame, at: .milliseconds(20), retry: false)
            XCTAssertEqual(wait.status, .complete)
            XCTAssertFalse(wait.tracker.endsOnQuiet)
        }
    }

    func testAnErrorReplyEndsTheWait() throws {
        var wait = ReplyWait(command: .hrv(daysAgo: 0), sentAt: .zero, timeouts: timeouts)
        let error = try RingPacket(validating: SyntheticRing.errorReply(RingCommandID.hrv))
        XCTAssertTrue(wait.accept(error, bytes: error.bytes, at: .seconds(1)))
        XCTAssertEqual(wait.status, .errorReply(0xB9))
        // The error packet is kept with the reply, so it is stored raw too.
        XCTAssertEqual(wait.packets, [error.bytes])
    }
}

final class SyntheticRingTests: XCTestCase {
    let today = SyncFixture.today

    func testEveryUARTReplyIsAValidPacket() throws {
        var all: [[UInt8]] = SyntheticRing.activity(day: today) + SyntheticRing.activity(day: nil)
        all += SyntheticRing.heartRateLog(day: today) + SyntheticRing.heartRateLogNoData()
        all += SyntheticRing.halfHourSeries(RingCommandID.hrv, base: 30)
        all += [SyntheticRing.battery(BatteryStatus(percent: 100, charging: true)), SyntheticRing.packetSize(),
                SyntheticRing.errorReply(RingCommandID.stress)]
        all += SettingKind.allCases.map { SyntheticRing.settingsWriteAck($0) }
        for bytes in all {
            XCTAssertNoThrow(try RingPacket(validating: bytes), RingHex.string(bytes))
        }
    }

    func testTheRepliesTheTrackerFollowsEndOnTheirMarkers() throws {
        func ends(_ command: RingCommand, _ replies: [[UInt8]]) throws -> Bool {
            var tracker = ReplyTracker(command: command)
            for bytes in replies { _ = tracker.accept(try RingPacket(validating: bytes)) }
            return tracker.state == .complete
        }
        XCTAssertTrue(try ends(.activity(daysAgo: 0), SyntheticRing.activity(day: today)))
        XCTAssertTrue(try ends(.activity(daysAgo: 0), SyntheticRing.activity(day: nil)))
        XCTAssertTrue(try ends(.hrLog(day: today), SyntheticRing.heartRateLog(day: today)))
        XCTAssertTrue(try ends(.stress, SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20)))
        XCTAssertFalse(try ends(.stress, SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20, endMarker: false)))
    }

    func testSettingsRepliesReadBackAsTheSetting() throws {
        let settings: [RingSetting] = [.heartRate(enabled: false, intervalMinutes: 30), .spo2(enabled: true),
                                       .stress(enabled: false), .hrv(enabled: true), .temperature(enabled: true)]
        for setting in settings {
            let packet = try RingPacket(validating: SyntheticRing.settingsRead(setting))
            XCTAssertEqual(RingSetting(readReply: packet, kind: setting.kind), setting)
        }
    }

    func testTheV2FramesAreValidAndDecode() throws {
        var frames = [SyntheticRing.sleepFrame(), SyntheticRing.spo2Frame(), SyntheticRing.temperatureFrame()]
        frames += SyntheticRing.temperatureFrames()
        frames += BigDataType.allCases.map { SyntheticRing.emptyFrame($0) }
        for frame in frames {
            XCTAssertNoThrow(try BigDataFrame(validating: frame))
        }
        XCTAssertThrowsError(try BigDataFrame(validating: SyntheticRing.corrupted(SyntheticRing.sleepFrame())))

        let nights = RingDecoder.sleep(Data(SyntheticRing.sleepFrame()), now: today)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.stages.map(\.minutes).reduce(0, +), 480)
        XCTAssertEqual(nights.first?.start, WallMinute(iso: "2026-11-09T23:00"))
        XCTAssertEqual(RingDecoder.spo2(Data(SyntheticRing.spo2Frame()), now: today).count, 48)
        XCTAssertEqual(RingDecoder.temperature(Data(SyntheticRing.temperatureFrame()), now: today).count, 48)
        // The three frames the fake answers with: one day each, by the frame's own days_ago.
        XCTAssertEqual(SyntheticRing.temperatureFrames().map { $0[6] }, [2, 1, 0])
        XCTAssertEqual(SyntheticRing.temperatureFrame(daysAgo: 0), SyntheticRing.temperatureFrame())
        for (frame, daysAgo) in zip(SyntheticRing.temperatureFrames(), [2, 1, 0]) {
            let readings = RingDecoder.temperature(Data(frame), now: today)
            XCTAssertEqual(readings.count, 48)
            XCTAssertEqual(readings.first?.time, today.adding(days: -daysAgo)?.midnight)
        }
        XCTAssertEqual(RingDecoder.steps(SyntheticRing.activity(day: today).map { Data($0) }).count, 3)
        XCTAssertEqual(RingDecoder.hrLog(SyntheticRing.heartRateLog(day: today).map { Data($0) }, day: today).count, 22)
    }

    func testChunksJoinBackToTheFrame() {
        let frame = SyntheticRing.spo2Frame()
        let chunks = SyntheticRing.chunks(frame, size: 20)
        XCTAssertEqual(chunks.flatMap { $0 }, frame)
        XCTAssertTrue(chunks.dropLast().allSatisfy { $0.count == 20 })
    }

    func testTheFakeAnswersOnlyWhenConnected() async throws {
        let fake = FakeRing(today: today)
        let write = try PacketGuard.prepare(.battery, context: GuardContext(buildMode: .probe, markerMode: .probe,
                                                                            hostNow: SyncFixture.start))
        do {
            try await fake.write(write)
            XCTFail("wrote while disconnected")
        } catch {
            XCTAssertEqual(error as? RingLinkError, .notConnected)
        }
        try await fake.connect(timeout: .seconds(1))
        try await fake.discover(timeout: .seconds(1))
        try await fake.write(write)
        let first = try await fake.nextEvent(timeout: .seconds(1))
        XCTAssertEqual(first, .uart(SyntheticRing.packetSize()))
        let second = try await fake.nextEvent(timeout: .seconds(1))
        XCTAssertEqual(second, .uart(SyntheticRing.battery(BatteryStatus(percent: 76, charging: false))))
        let before = fake.clock.elapsed
        let none = try await fake.nextEvent(timeout: .seconds(2))
        XCTAssertNil(none)
        XCTAssertEqual(fake.clock.elapsed - before, .seconds(2))
        await fake.disconnect()
        XCTAssertEqual(fake.disconnectCount, 1)
    }
}

final class RingPinTests: XCTestCase {
    /// A made-up address (locally administered), built from bytes so no address text is in the source.
    let address = RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x01])!

    func manufacturerData(company: [UInt8] = [0x34, 0x12], prefix: [UInt8] = [0xFE, 0xE7]) -> [UInt8] {
        company + prefix + address.bytes
    }

    func testTheAddressComesFromTheManufacturerData() {
        XCTAssertEqual(RingAdvertisement.address(fromManufacturerData: manufacturerData()), address)
        XCTAssertEqual(RingAdvertisement.address(fromManufacturerData: Data(manufacturerData())), address)
        XCTAssertNil(RingAdvertisement.address(fromManufacturerData: manufacturerData(company: [0x12, 0x34])))
        XCTAssertNil(RingAdvertisement.address(fromManufacturerData: manufacturerData(prefix: [0xFE, 0xE8])))
        XCTAssertNil(RingAdvertisement.address(fromManufacturerData: Array(manufacturerData().dropLast())))
        XCTAssertNil(RingAdvertisement.address(fromManufacturerData: [UInt8]()))
    }

    func testAPinMatchesOnlyItsOwnRing() {
        let pin = RingPin(address: address)
        XCTAssertTrue(pin.matches(manufacturerData: manufacturerData()))
        var other = manufacturerData()
        other[other.count - 1] ^= 0x01
        XCTAssertFalse(pin.matches(manufacturerData: other))
    }

    func testTheAddressTextRoundTrips() {
        XCTAssertEqual(RingAddress(text: address.text), address)
        XCTAssertEqual(RingAddress(text: address.text.lowercased()), address)
        XCTAssertNil(RingAddress(text: "zz"))
        XCTAssertNil(RingAddress(bytes: [1, 2, 3]))
    }

    func testACandidateWithoutAnAddressCannotBePinned() {
        let id = UUID()
        XCTAssertNil(RingCandidate(peripheralID: id, address: nil, name: nil, rssi: -60).pin)
        XCTAssertEqual(RingCandidate(peripheralID: id, address: address, name: nil, rssi: -60).pin,
                       RingPin(address: address, peripheralID: id))
    }

    func testPinStores() throws {
        let memory = MemoryPinStore()
        XCTAssertNil(memory.load())
        memory.save(RingPin(address: address))
        XCTAssertEqual(memory.load(), RingPin(address: address))

        let suite = "ringsync-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsPinStore(defaults: defaults)
        XCTAssertNil(store.load())
        let pin = RingPin(address: address, peripheralID: UUID())
        store.save(pin)
        XCTAssertEqual(store.load(), pin)
        store.save(nil)
        XCTAssertNil(store.load())
    }

    /// The app's "Choose my ring": the person taps a ring listed by its advertised name, and the address
    /// from that ring's advertisement is kept as the pin under the app's own UserDefaults key.
    func testThePinTheAppKeepsComesFromTheAdvertisement() throws {
        let suite = "ringsync-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let advertised = RingAdvertisement.address(fromManufacturerData: manufacturerData())
        let candidate = RingCandidate(peripheralID: id, address: advertised, name: "Sample ring", rssi: -50)
        let pin = try XCTUnwrap(candidate.pin)
        UserDefaultsPinStore(defaults: defaults).save(pin)
        XCTAssertNotNil(defaults.data(forKey: UserDefaultsPinStore.defaultKey))
        XCTAssertEqual(UserDefaultsPinStore.defaultKey, "ringsync.pinned-ring")
        // A new store (the app's next start) reads the same ring back.
        let again = UserDefaultsPinStore(defaults: defaults).load()
        XCTAssertEqual(again, RingPin(address: address, peripheralID: id))
        XCTAssertTrue(again?.matches(manufacturerData: manufacturerData()) == true)
        // Unreadable data reads as no ring chosen, never as some other ring.
        defaults.set(Data("not a pin".utf8), forKey: UserDefaultsPinStore.defaultKey)
        XCTAssertNil(UserDefaultsPinStore(defaults: defaults).load())
    }
}

/// A ring paired to this phone: iOS holds it connected and it does not advertise, so Choose my ring lists
/// it from the system's link and the pin keeps this phone's identifier for it.
final class PairedRingPinTests: XCTestCase {
    let address = RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x01])!
    let otherAddress = RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x02])!

    func decode(_ json: String) -> RingPin? {
        try? JSONDecoder().decode(RingPin.self, from: Data(json.utf8))
    }

    func testPinsSavedByEarlierVersionsStillDecode() throws {
        let id = UUID()
        // The earlier format: the address always there, the identifier when known.
        XCTAssertEqual(decode(#"{"address":{"bytes":[2,0,0,0,0,1]},"peripheralID":"\#(id.uuidString)"}"#),
                       RingPin(address: address, peripheralID: id))
        XCTAssertEqual(decode(#"{"address":{"bytes":[2,0,0,0,0,1]}}"#), RingPin(address: address))
        // What an earlier version wrote reads back the same.
        let encoded = try JSONEncoder().encode(RingPin(address: address, peripheralID: id))
        XCTAssertEqual(try JSONDecoder().decode(RingPin.self, from: encoded), RingPin(address: address, peripheralID: id))
    }

    func testAPairedRingsPinHasAnIdentifierAndNoAddress() throws {
        let id = UUID()
        let pin = RingPin(address: nil, peripheralID: id)
        let encoded = try JSONEncoder().encode(pin)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("address"))
        XCTAssertEqual(try JSONDecoder().decode(RingPin.self, from: encoded), pin)
        XCTAssertEqual(decode(#"{"peripheralID":"\#(id.uuidString)"}"#), pin)
        // A pin with neither names no ring: it reads as no ring chosen.
        XCTAssertNil(decode("{}"))

        let suite = "ringsync-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsPinStore(defaults: defaults)
        store.save(pin)
        XCTAssertEqual(store.load(), pin)
        defaults.set(Data("{}".utf8), forKey: UserDefaultsPinStore.defaultKey)
        XCTAssertNil(store.load())
    }

    func testAPinWithoutAnAddressMatchesByIdentifierAndNeverByAdvertisement() {
        let id = UUID()
        let pin = RingPin(address: nil, peripheralID: id)
        XCTAssertFalse(pin.matches(manufacturerData: [0x34, 0x12, 0xFE, 0xE7] + address.bytes))
        XCTAssertTrue(pin.isRing(address: nil, peripheralID: id))
        XCTAssertTrue(pin.isRing(address: address, peripheralID: id))
        XCTAssertFalse(pin.isRing(address: nil, peripheralID: UUID()))
        // With an address, an advertisement's address decides, whatever the identifier.
        let addressed = RingPin(address: address, peripheralID: id)
        XCTAssertTrue(addressed.isRing(address: address, peripheralID: UUID()))
        XCTAssertFalse(addressed.isRing(address: otherAddress, peripheralID: id))
        // Without an advertisement (paired), the identifier decides.
        XCTAssertTrue(addressed.isRing(address: nil, peripheralID: id))
        XCTAssertFalse(addressed.isRing(address: nil, peripheralID: UUID()))
        XCTAssertFalse(RingPin(address: address).isRing(address: nil, peripheralID: id))
    }

    /// A new R09, named as a real one was, is listed when iOS holds it, next to another ring that is paired. Its
    /// name alone never makes a missed sync count as "another ring held", which would put off the next try.
    func testANewRingWithTheBrandInItsNameIsListedBesideAPairedOne() {
        let pairedID = UUID(), unknownID = UUID()
        let own = RingCandidate(peripheralID: pairedID, address: nil, name: "R09 sample", rssi: 0, pairedToThisPhone: true)
        let new = RingCandidate(peripheralID: unknownID, address: address, name: "COLMI Ring 2", rssi: -60)
        XCTAssertEqual(RingCandidate.merged(advertising: [new], paired: [own]), [own, new])
        for name in ["COLMI Ring 2", "COLMI Ringlight"] {
            let held = HeldPeripheral(id: unknownID, name: name)
            XCTAssertEqual(SystemHold.classify(pinID: pairedID, held: [held]), .none, name)
            XCTAssertEqual(SystemHold.classify(pinID: unknownID, held: [held]), .pinned(unknownID), name)
        }
    }

    func testOnlyRingNamesAreListedFromTheSystemsLinks() {
        for name in ["R09 sample", "R02", "R10 sample", " R06"] {
            XCTAssertTrue(RingCandidate.looksLikeRing(name: name), name)
            XCTAssertTrue(RingCandidate.canBeListed(name: name), name)
        }
        for name in ["COLMI Ring 2", "COLMI Ring", " COLMI Ring 3 ", "COLMI R10 sample", "COLMI R09", "COLMI RING 2", "Colmi ring"] {
            XCTAssertFalse(RingCandidate.looksLikeRing(name: name), name)
            XCTAssertTrue(RingCandidate.canBeListed(name: name), name)
        }
        for name in [nil, "", "Headphones", "r09", "R2", "Ring R09", "COLMI", "COLMI P80", "COLMI Watch", "COLMI Ringlight"] as [String?] {
            XCTAssertFalse(RingCandidate.looksLikeRing(name: name), name ?? "nil")
            XCTAssertFalse(RingCandidate.canBeListed(name: name), name ?? "nil")
        }
    }

    func testFindMyRingListsPairedRingsFirstThenTheNearest() {
        let pairedID = UUID(), nearID = UUID(), farID = UUID()
        let paired = [RingCandidate(peripheralID: pairedID, address: nil, name: "R09 sample", rssi: 0,
                                    pairedToThisPhone: true)]
        let advertising = [RingCandidate(peripheralID: farID, address: otherAddress, name: "R02 far", rssi: -80),
                           RingCandidate(peripheralID: nearID, address: address, name: "R06 near", rssi: -40)]
        let list = RingCandidate.merged(advertising: advertising, paired: paired)
        XCTAssertEqual(list.map(\.peripheralID), [pairedID, nearID, farID])
        XCTAssertEqual(list.map(\.pairedToThisPhone), [true, false, false])
        // Unavailable RSSI sentinel (127) sorts after genuine negative dBm readings.
        let unknownID = UUID()
        let withUnknown = RingCandidate.merged(
            advertising: [RingCandidate(peripheralID: unknownID, address: otherAddress, name: "R09 unknown", rssi: 127),
                          RingCandidate(peripheralID: farID, address: otherAddress, name: "R02 far", rssi: -80),
                          RingCandidate(peripheralID: nearID, address: address, name: "R06 near", rssi: -40)],
            paired: [])
        XCTAssertEqual(withUnknown.map(\.peripheralID), [nearID, farID, unknownID])
        // A paired ring needs no address to be pinned: its pin is this phone's identifier.
        XCTAssertEqual(list[0].pin, RingPin(address: nil, peripheralID: pairedID))
        // A ring in both lists is shown once, as paired, with the address it advertised.
        let both = RingCandidate.merged(
            advertising: [RingCandidate(peripheralID: pairedID, address: address, name: "R09 sample", rssi: -50)],
            paired: paired)
        XCTAssertEqual(both.count, 1)
        XCTAssertTrue(both[0].pairedToThisPhone)
        XCTAssertEqual(both[0].pin, RingPin(address: address, peripheralID: pairedID))
    }

    func testChoosingThePinnedRingAgainWhilePairedKeepsItsAddress() {
        let id = UUID()
        let paired = RingCandidate(peripheralID: id, address: nil, name: "R09 sample", rssi: 0, pairedToThisPhone: true)
        XCTAssertEqual(RingPin.choice(paired, current: RingPin(address: address, peripheralID: id)),
                       .pin(RingPin(address: address, peripheralID: id)))
        XCTAssertEqual(RingPin.choice(paired, current: nil), .pin(RingPin(address: nil, peripheralID: id)))
        XCTAssertEqual(RingPin.choice(paired, current: RingPin(address: nil, peripheralID: id)),
                       .pin(RingPin(address: nil, peripheralID: id)))
        let advertised = RingCandidate(peripheralID: id, address: otherAddress, name: nil, rssi: -50)
        XCTAssertEqual(RingPin.choice(advertised, current: RingPin(address: address, peripheralID: id)),
                       .confirm(RingPin(address: otherAddress, peripheralID: id)))
        XCTAssertEqual(RingPin.choice(RingCandidate(peripheralID: id, address: nil, name: nil, rssi: -50), current: nil),
                       .cannotPin)
    }

    func testTheFirstRingIsNeverChosenSilently() {
        // A friend's first setup with two other people's rings in reach: nothing shows whose a ring is.
        let id = UUID()
        let advertised = RingCandidate(peripheralID: id, address: address, name: "R09 sample", rssi: -40)
        let paired = RingCandidate(peripheralID: id, address: nil, name: "R09 sample", rssi: 0, pairedToThisPhone: true)
        for ring in [advertised, paired] {
            XCTAssertEqual(RingPin.firstAsking(ring, current: nil), ring.pin.map { .confirm($0) })
            // Once a ring is chosen it is `choice`: that ring needs no question, another one does.
            for pin in [RingPin(address: address, peripheralID: id), RingPin(address: otherAddress, peripheralID: UUID())] {
                XCTAssertEqual(RingPin.firstAsking(ring, current: pin), RingPin.choice(ring, current: pin))
            }
        }
        let unknown = RingCandidate(peripheralID: id, address: nil, name: nil, rssi: -50)
        XCTAssertEqual(RingPin.firstAsking(unknown, current: nil), .cannotPin)
    }

    func testAPersonWhoAskedForAnotherRingSeesTheChosenOneLast() {
        func ring(_ address: RingAddress?, _ rssi: Int, paired: Bool = false) -> RingCandidate {
            RingCandidate(peripheralID: UUID(), address: address, name: "R09", rssi: rssi, pairedToThisPhone: paired)
        }
        let wrong = ring(nil, 0, paired: true), near = ring(address, -40), far = ring(otherAddress, -80)
        let list = [wrong, near, far]
        XCTAssertEqual(RingCandidate.chosenLast(list, pin: wrong.pin), [near, far, wrong])
        XCTAssertEqual(RingCandidate.chosenLast(list, pin: near.pin), [wrong, far, near])
        XCTAssertEqual(RingCandidate.chosenLast(list, pin: nil), list)
        // Another device with the saved ring's address isn't surely that ring: it stays ahead of it, behind the others.
        let copy = ring(address, -60)
        XCTAssertEqual(RingCandidate.chosenLast([wrong, copy, far], pin: RingPin(address: address, peripheralID: wrong.peripheralID)),
                       [far, copy, wrong])
        // A pin with only an address still moves its ring.
        XCTAssertEqual(RingCandidate.chosenLast([near, far], pin: RingPin(address: address)), [far, near])
        XCTAssertEqual(RingCandidate.chosenLast(list, pin: RingPin(address: nil, peripheralID: UUID())), list)
    }

    func testChoosingAnotherPairedRingIsNeverSilent() {
        // The wife's-ring case: iOS holds another R09 paired to this phone, and the pinned ring was chosen
        // by its address. Picking the paired ring would replace an address-checked pin with an
        // identifier-only one, so the app asks first and Choose my ring marks it.
        let pinned = RingPin(address: address, peripheralID: UUID())
        let other = RingCandidate(peripheralID: UUID(), address: nil, name: "R09 other", rssi: 0, pairedToThisPhone: true)
        XCTAssertEqual(RingPin.choice(other, current: pinned), .confirm(RingPin(address: nil, peripheralID: other.peripheralID)))
        XCTAssertTrue(RingPin.needsConfirmation(other, current: pinned))
        // The pinned ring itself needs no question; another one does, also when it only advertises.
        let same = RingCandidate(peripheralID: pinned.peripheralID!, address: nil, name: "R09 sample", rssi: 0,
                                 pairedToThisPhone: true)
        XCTAssertFalse(RingPin.needsConfirmation(same, current: pinned))
        let advertising = RingCandidate(peripheralID: UUID(), address: otherAddress, name: "R02", rssi: -50)
        XCTAssertTrue(RingPin.needsConfirmation(advertising, current: pinned))
        XCTAssertFalse(RingPin.needsConfirmation(advertising, current: nil))
        XCTAssertFalse(RingPin.needsConfirmation(other, current: nil))
    }

    /// Two rings with the same name, both paired to this phone, and the chosen one known by its identifier only.
    func testAnotherPairedRingWithTheSameNameIsMarkedAndAskedAbout() {
        let mine = RingCandidate(peripheralID: UUID(), address: nil, name: "COLMI Ring 2", rssi: 0, pairedToThisPhone: true)
        let other = RingCandidate(peripheralID: UUID(), address: nil, name: "COLMI Ring 2", rssi: 0, pairedToThisPhone: true)
        for pin in [RingPin(address: nil, peripheralID: mine.peripheralID), RingPin(address: address, peripheralID: mine.peripheralID)] {
            for held in [[other], [mine, other], [other, mine]] {
                let list = RingCandidate.merged(advertising: [], paired: held)
                XCTAssertEqual(list.filter { RingPin.needsConfirmation($0, current: pin) }.map(\.peripheralID), [other.peripheralID])
            }
            // Also when its advertisement was seen in the same search, so the row has an address.
            let seen = RingCandidate(peripheralID: other.peripheralID, address: otherAddress, name: nil, rssi: -40)
            let both = RingCandidate.merged(advertising: [seen], paired: [other])
            XCTAssertEqual(both.count, 1)
            XCTAssertEqual(RingPin.choice(both[0], current: pin),
                           .confirm(RingPin(address: otherAddress, peripheralID: other.peripheralID)))
        }
    }

    /// Another paired ring that advertises the chosen ring's address is still another ring for this phone.
    func testAPairedRingWithTheChosenRingsAddressIsAskedAbout() {
        let mine = RingCandidate(peripheralID: UUID(), address: nil, name: "COLMI Ring 2", rssi: 0, pairedToThisPhone: true)
        let other = RingCandidate(peripheralID: UUID(), address: nil, name: "COLMI Ring 2", rssi: 0, pairedToThisPhone: true)
        let seen = RingCandidate(peripheralID: other.peripheralID, address: address, name: nil, rssi: -40)
        for held in [[other], [mine, other], [other, mine]] {
            let list = RingCandidate.merged(advertising: [seen], paired: held)
            let pin = RingPin(address: address, peripheralID: mine.peripheralID)
            XCTAssertEqual(list.filter { RingPin.needsConfirmation($0, current: pin) }.map(\.peripheralID), [other.peripheralID])
            // A pin from an early version, with the address only, shows no paired ring to be the chosen one.
            XCTAssertEqual(list.filter { RingPin.needsConfirmation($0, current: RingPin(address: address)) }.count, held.count)
        }
        // The chosen ring itself, seen with its own address, needs no question; with another address it does.
        for (known, asks) in [(address, false), (otherAddress, true)] {
            let row = RingCandidate(peripheralID: mine.peripheralID, address: address, name: nil, rssi: 0, pairedToThisPhone: true)
            XCTAssertEqual(RingPin.needsConfirmation(row, current: RingPin(address: known, peripheralID: mine.peripheralID)), asks)
        }
    }

    /// Two rings nearby with the same name, neither held by iOS when the list was made. iOS may take one over before
    /// the tap, so the question can't depend on the paired mark.
    func testAnotherRingNearbyWithTheSameNameIsAskedAbout() {
        let mine = RingCandidate(peripheralID: UUID(), address: address, name: "COLMI Ring 2", rssi: -60)
        let other = RingCandidate(peripheralID: UUID(), address: otherAddress, name: "COLMI Ring 2", rssi: -40)
        for list in [[mine, other], [other, mine]].map({ RingCandidate.merged(advertising: $0, paired: []) }) {
            for pin in [RingPin(address: nil, peripheralID: mine.peripheralID), RingPin(address: address, peripheralID: mine.peripheralID)] {
                XCTAssertEqual(list.filter { RingPin.needsConfirmation($0, current: pin) }, [other])
            }
            XCTAssertEqual(list.filter { RingPin.needsConfirmation($0, current: RingPin(address: address)) }.count, 2)
        }
    }

    /// A ring seen advertising that iOS holds when the list is built stays marked as paired, whatever iOS calls it.
    func testARingTakenOverDuringTheSearchIsListedAsPaired() {
        let seen = RingCandidate(peripheralID: UUID(), address: otherAddress, name: "COLMI Ring 2", rssi: -40)
        let unnamed = RingCandidate(peripheralID: UUID(), address: otherAddress, name: nil, rssi: -40)
        let pin = RingPin(address: nil, peripheralID: UUID())
        for (ring, name) in [(seen, "COLMI RING 2"), (seen, nil), (seen, ""), (seen, "  "), (unnamed, nil), (unnamed, "Other")] as [(RingCandidate, String?)] {
            let paired = RingCandidate.paired(held: [HeldPeripheral(id: ring.peripheralID, name: name)], advertising: [ring], pinID: pin.peripheralID)
            let list = RingCandidate.merged(advertising: [ring], paired: paired)
            XCTAssertEqual(list.count, 1)
            XCTAssertTrue(list[0].pairedToThisPhone)
            if name?.trimmingCharacters(in: .whitespaces).isEmpty != false { XCTAssertEqual(list[0].name, ring.name) }
            XCTAssertEqual(RingPin.choice(list[0], current: pin), .confirm(RingPin(address: otherAddress, peripheralID: ring.peripheralID)))
        }
        // Not seen advertising: by name, or because it is the chosen ring.
        let ids = [UUID(), UUID(), pin.peripheralID!]
        let held = zip(ids, ["Headphones", "R09 one", "Renamed"]).map { HeldPeripheral(id: $0, name: $1) }
        XCTAssertEqual(RingCandidate.paired(held: held, advertising: [seen], pinID: pin.peripheralID).map(\.peripheralID), Array(ids[1...]))
    }

    func testTwoMatchingRingsAreNeverGuessedBetween() {
        let id = UUID()
        let pin = RingPin(address: address, peripheralID: id)
        let paired = RingCandidate(peripheralID: id, address: nil, name: "R09 one", rssi: 0, pairedToThisPhone: true)
        let advertising = RingCandidate(peripheralID: UUID(), address: address, name: "R09 two", rssi: -50)
        let stranger = RingCandidate(peripheralID: UUID(), address: otherAddress, name: "R02", rssi: -60)
        XCTAssertEqual(pin.match(in: [stranger]), .notFound)
        XCTAssertEqual(pin.match(in: [stranger, paired]), .one(paired))
        XCTAssertEqual(pin.match(in: [paired, stranger, advertising]), .several([paired, advertising]))
    }
}

/// What iOS holds connected, sorted the way the phone's link and the fake both sort it, and the route
/// the connect takes because of it.
final class SystemHoldTests: XCTestCase {
    let pinID = UUID()
    let otherID = UUID()

    func testThePinnedRingIsFoundByIdentifierOnly() {
        let pinned = HeldPeripheral(id: pinID, name: "R09 sample")
        let other = HeldPeripheral(id: otherID, name: "R09 other")
        XCTAssertEqual(SystemHold.classify(pinID: pinID, held: []), .none)
        XCTAssertEqual(SystemHold.classify(pinID: pinID, held: [pinned]), .pinned(pinID))
        // Pinned and another ring held together: the pinned one, never the other.
        XCTAssertEqual(SystemHold.classify(pinID: pinID, held: [other, pinned]), .pinned(pinID))
        XCTAssertEqual(SystemHold.classify(pinID: pinID, held: [other]), .anotherRing)
        // The pinned ring is recognised by identifier whatever its name.
        XCTAssertEqual(SystemHold.classify(pinID: pinID, held: [HeldPeripheral(id: pinID, name: nil)]), .pinned(pinID))
        // A pin without this phone's identifier cannot recognise any held ring.
        XCTAssertEqual(SystemHold.classify(pinID: nil, held: [pinned]), .anotherRing)
        XCTAssertEqual(SystemHold.classify(pinID: nil, held: []), .none)
        // Peripherals not named like this ring model are ignored.
        let keyboard = HeldPeripheral(id: otherID, name: "Keyboard")
        XCTAssertEqual(SystemHold.classify(pinID: pinID, held: [keyboard]), .none)
        XCTAssertEqual(SystemHold.classify(pinID: nil, held: [keyboard, HeldPeripheral(id: UUID(), name: nil)]), .none)
    }

    func testAHoldIsAProblemOnlyWhenThePinnedRingWasNotReached() {
        XCTAssertTrue(SystemHold.isProblem(reachedPinnedRing: false, now: .anotherRing))
        XCTAssertFalse(SystemHold.isProblem(reachedPinnedRing: true, now: .anotherRing))
        XCTAssertFalse(SystemHold.isProblem(reachedPinnedRing: false, now: .pinned(pinID)))
        XCTAssertFalse(SystemHold.isProblem(reachedPinnedRing: true, now: .pinned(pinID)))
        XCTAssertFalse(SystemHold.isProblem(reachedPinnedRing: false, now: .none))
        XCTAssertEqual(SystemHold.anotherRing.notFoundError, .heldBySystem)
        XCTAssertEqual(SystemHold.none.notFoundError, .ringNotFound)
        XCTAssertEqual(SystemHold.pinned(pinID).notFoundError, .ringNotFound)
    }

    func testTheConnectUsesTheSystemsLinkOrScansAndConnectsByIdentifier() {
        let address = RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x01])!
        let pin = RingPin(address: address, peripheralID: pinID)
        XCTAssertEqual(ConnectRoute.plan(pin: pin, hold: .pinned(pinID)), .systemLink(pinID))
        // Not held when the connect starts: scan, and connect by identifier alongside, so the connect
        // completes when iOS brings its link back.
        XCTAssertEqual(ConnectRoute.plan(pin: pin, hold: .none), .scan(alsoConnectTo: pinID))
        XCTAssertEqual(ConnectRoute.plan(pin: pin, hold: .anotherRing), .scan(alsoConnectTo: pinID))
        // Without an identifier, only the scan (by address).
        XCTAssertEqual(ConnectRoute.plan(pin: RingPin(address: address), hold: .anotherRing), .scan(alsoConnectTo: nil))
    }
}

final class AsyncSyncSessionTests: XCTestCase {
    let at = SyncFixture.start.minute

    func testTheAsyncSessionKeepsTheNoDeletesGuardAcrossAwaitsAndLogsTheRun() async throws {
        let history = try RingHistory.inMemory()
        let rows = try await history.syncSessionAsync(at: at) { session -> [String: Int] in
            XCTAssertTrue(history.database.deletesBlocked)
            await Task.yield()
            XCTAssertTrue(history.database.deletesBlocked)
            let packets = SyntheticRing.halfHourSeries(RingCommandID.hrv, base: 30)
            try session.record(.hrv(daysAgo: 0), packets: packets, requestedAt: self.at, receivedAt: self.at)
            // Delete triggers fire only for rows that exist, so this comes after the first reply.
            XCTAssertThrowsError(try history.database.connection.execute("DELETE FROM samples"))
            try session.recordBattery(percent: 70, charging: false, at: self.at)
            return session.rows
        }
        XCTAssertEqual(rows, ["hrv": 48])
        XCTAssertFalse(history.database.deletesBlocked)
        XCTAssertEqual(try history.database.connection.query("SELECT battery, notes, status FROM sync_runs"),
                       [[.integer(70), .text("{\"hrv\": 48}"), .text("ok")]])
    }

    func testAFailedAsyncSessionIsLoggedAndKeepsItsReplies() async throws {
        let history = try RingHistory.inMemory()
        do {
            try await history.syncSessionAsync(at: at) { session -> Void in
                let packets = SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20)
                try session.record(.stress, packets: packets, requestedAt: self.at, receivedAt: self.at)
                throw SyncFailure.disconnected("gone")
            }
            XCTFail("the session did not rethrow")
        } catch {
            XCTAssertEqual(error as? SyncFailure, .disconnected("gone"))
        }
        XCTAssertFalse(history.database.deletesBlocked)
        XCTAssertEqual(try history.database.rawPackets().count, 6)
        XCTAssertEqual(try history.database.connection.query("SELECT status FROM sync_runs"), [[.text("failed")]])
    }

    func testEachSyncTriggerFlowsThroughSyncOptionsIntoVersionedNotesJSONWithoutLocationHints() async throws {
        let cases: [(SyncOptions, SyncTrigger, String)] = [
            (SyncOptions(scope: .todayOnly, readSettings: false, setClock: false, trigger: .manual), .manual, "today"),
            (SyncOptions.stepsOnly(yesterday: true, trigger: .appOpen), .appOpen, "steps_and_yesterday"),
            (SyncOptions(scope: .full, readSettings: false, setClock: false, trigger: .background), .background, "full"),
            (SyncOptions(scope: .todayOnly, readSettings: false, setClock: false, trigger: .automatic), .automatic, "today"),
        ]
        for (options, expectedTrigger, expectedScope) in cases {
            let h = try SyncHarness(build: .readOnly)
            let result = await h.run(options)
            XCTAssertEqual(result.outcome, .complete)
            let runs = try h.runs()
            XCTAssertEqual(runs.count, 1)
            XCTAssertEqual(runs[0].status, "ok")
            let rawJSON = runs[0].notes
            XCTAssertFalse(rawJSON.contains("tz_offset"), rawJSON)
            let obj = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any]
            )
            XCTAssertEqual(obj["v"] as? Int, 1)
            XCTAssertEqual(obj["trigger"] as? String, expectedTrigger.rawValue)
            XCTAssertEqual(obj["scope"] as? String, expectedScope)
            let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: rawJSON))
            XCTAssertEqual(telemetry.version, 1)
            XCTAssertEqual(telemetry.trigger, expectedTrigger)
            XCTAssertEqual(telemetry.scope, expectedScope)
            XCTAssertGreaterThan(telemetry.packets, 0)
            XCTAssertGreaterThanOrEqual(telemetry.durationMs, 0)
        }
    }

    func testLegacyOrUnversionedSyncRunNotesDecodeToNil() {
        for legacy in [
            "",
            "plain text error before JSON notes",
            #"{"hrv": 48, "steps": 12}"#,
            #"{"duration_ms": 20, "packets": 5, "scope": "today", "trigger": "manual"}"#,
            #"{"v": 2, "duration_ms": 20, "packets": 5, "scope": "today", "trigger": "manual"}"#,
            #"{"v": true, "duration_ms": 20, "packets": 5, "scope": "today", "trigger": "manual"}"#,
            #"{"v": 1, "duration_ms": true, "packets": 5, "scope": "today", "trigger": "manual"}"#,
            #"{"v": 1, "duration_ms": 20, "packets": false, "scope": "today", "trigger": "manual"}"#,
        ] {
            XCTAssertNil(SyncRunTelemetry.decode(notesJSON: legacy), legacy)
        }
    }

    func testFailedSyncRunPreservesBothErrorAndVersionedTelemetryCleanly() async throws {
        let h = try SyncHarness(build: .readOnly)
        h.fake.script(.stress, [])
        let options = SyncOptions(scope: .todayOnly, readSettings: false, setClock: false, trigger: .manual)
        let result = await h.run(options)
        XCTAssertEqual(result.outcome, .partial)
        let runs = try h.runs()
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].status, "failed")
        let rawJSON = runs[0].notes
        XCTAssertFalse(rawJSON.contains("tz_offset"), rawJSON)
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(obj["v"] as? Int, 1)
        let errorText = try XCTUnwrap(obj["error"] as? String)
        XCTAssertFalse(errorText.isEmpty)
        let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: rawJSON))
        XCTAssertEqual(telemetry.version, 1)
        XCTAssertEqual(telemetry.trigger, .manual)
        XCTAssertEqual(telemetry.scope, "today")
        XCTAssertGreaterThan(telemetry.packets, 0)
        // The wait for the reply that never came is in it.
        XCTAssertGreaterThanOrEqual(telemetry.durationMs, 5_000)
        XCTAssertLessThanOrEqual(.milliseconds(telemetry.durationMs), h.fake.clock.elapsed)
    }

    /// No reply at all: the time spent waiting is still said.
    func testTheDurationOfASyncWithoutAnyReplyIsItsWaiting() async throws {
        let h = try SyncHarness(build: .readOnly)
        for _ in 0..<20 { h.fake.script(where: { _ in true }, []) }
        _ = await h.run(SyncOptions(scope: .todayOnly, readSettings: false, setClock: false, trigger: .manual))
        let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: try h.runs()[0].notes))
        XCTAssertEqual(telemetry.packets, 0)
        // Every wait is in it, not only the first: all the time that passed on the fake ring's clock.
        XCTAssertGreaterThan(telemetry.durationMs, 5_000)
        XCTAssertEqual(.milliseconds(telemetry.durationMs), h.fake.clock.elapsed)
    }

    /// A reply that came but could not be stored counts in the log all the same.
    func testTheLogCountsTheReplyThatCouldNotBeStored() async throws {
        let options = SyncOptions(scope: .todayOnly, readSettings: false, setClock: false, trigger: .manual)
        let h = try SyncHarness(build: .readOnly)
        try h.history.database.connection.execute("""
            CREATE TRIGGER full BEFORE INSERT ON raw_packets BEGIN SELECT RAISE(ABORT, 'disk full'); END
            """)
        let result = await h.run(options)
        XCTAssertEqual(result.outcome, .failed)
        let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: try h.runs()[0].notes))
        XCTAssertGreaterThan(telemetry.packets, result.steps.reduce(0) { $0 + $1.packets })
    }

    func testNestedNoDeletesCallsKeepTheOuterGuard() async throws {
        let database = try RingDatabase.inMemory()
        try await database.withNoDeletesAsync {
            _ = try database.addRaw(syncedAt: self.at, label: "stress:2026-11-10", packets: [[0x37, 0xFF]])
            try database.withNoDeletes { XCTAssertTrue(database.deletesBlocked) }
            XCTAssertTrue(database.deletesBlocked)
            XCTAssertThrowsError(try database.connection.execute("DELETE FROM raw_packets"))
        }
        XCTAssertFalse(database.deletesBlocked)
        XCTAssertNoThrow(try database.connection.execute("DELETE FROM raw_packets"))
    }
}
