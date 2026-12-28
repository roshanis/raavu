import Foundation
import RaavuEngine
import RaavuEngineJNI
import RingDiaryCore
import RingGuard
import RingKit
import RingProtocol
import RingStore
import RingSync
import RingTime
import XCTest

final class AndroidSyncTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-sync-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        AndroidSyncRuntime.resetForTests()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    // MARK: - Programmable mock Android radio transport

    private final class MockAndroidRadio: AndroidRadioTransport, @unchecked Sendable {
        struct WriteCall: Equatable {
            let connGen: Int64
            let opID: Int64
            let characteristicUUID: String
            let writeKind: WriteKind
            let bytes: [UInt8]
            let timeoutMs: Int64
        }

        private let lock = NSLock()
        weak var link: AndroidRingLink?
        weak var controller: AndroidSyncController?

        var state: RadioStateSnapshot
        var onStartScan: ((Int64, MockAndroidRadio) -> String?)?
        var onConnect: ((Int64, UUID, Int64, MockAndroidRadio) -> String?)?
        var onDiscover: ((Int64, Int64, MockAndroidRadio) -> String?)?
        var onWrite: ((WriteCall, MockAndroidRadio) -> String?)?
        var onDisconnect: ((Int64, MockAndroidRadio) -> Void)?

        private(set) var scanStarts: [Int64] = []
        private(set) var scanStops: [Int64] = []
        private(set) var connectCalls: [(Int64, UUID, Int64)] = []
        private(set) var discoverCalls: [(Int64, Int64)] = []
        private(set) var writes: [WriteCall] = []
        private(set) var disconnectCalls: [Int64] = []

        init(
            phoneBindingTag: String? = "phone-a-tag",
            phoneIdentityError: String? = nil,
            bluetoothSupported: Bool = true,
            bluetoothOn: Bool = true,
            scanPermissionGranted: Bool = true,
            connectPermissionGranted: Bool = true,
            heldDevices: [RadioHeldDevice] = []
        ) {
            self.state = RadioStateSnapshot(
                bluetoothSupported: bluetoothSupported,
                bluetoothOn: bluetoothOn,
                scanPermissionGranted: scanPermissionGranted,
                connectPermissionGranted: connectPermissionGranted,
                phoneBindingTag: phoneBindingTag,
                phoneIdentityError: phoneIdentityError,
                heldDevices: heldDevices
            )
        }

        func emit(_ event: RadioEvent) {
            if let controller {
                controller.handleRadioEvent(event)
            } else {
                link?.handleEvent(event)
            }
        }

        func emitPacket(connGen: Int64, channel: RadioPacketChannel, bytes: [UInt8]) {
            if let controller {
                controller.handleRadioPacket(connGen: connGen, channel: channel, bytes: bytes)
            } else {
                link?.handlePacket(connGen: connGen, channel: channel, bytes: bytes)
            }
        }

        func queryState() -> RadioStateSnapshot {
            lock.withLock { state }
        }

        func updateState(_ transform: (inout RadioStateSnapshot) -> Void) {
            lock.withLock { transform(&state) }
        }

        func startScan(scanID: Int64) -> String? {
            let handler = lock.withLock { () -> ((Int64, MockAndroidRadio) -> String?)? in
                scanStarts.append(scanID)
                return onStartScan
            }
            return handler?(scanID, self)
        }

        func stopScan(scanID: Int64) {
            lock.withLock { scanStops.append(scanID) }
        }

        func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? {
            let handler = lock.withLock { () -> ((Int64, UUID, Int64, MockAndroidRadio) -> String?)? in
                connectCalls.append((connGen, peripheralID, timeoutMs))
                return onConnect
            }
            return handler?(connGen, peripheralID, timeoutMs, self)
        }

        func discover(connGen: Int64, timeoutMs: Int64) -> String? {
            let handler = lock.withLock { () -> ((Int64, Int64, MockAndroidRadio) -> String?)? in
                discoverCalls.append((connGen, timeoutMs))
                return onDiscover
            }
            return handler?(connGen, timeoutMs, self)
        }

        func write(
            connGen: Int64,
            opID: Int64,
            characteristicUUID: String,
            writeKind: WriteKind,
            bytes: [UInt8],
            timeoutMs: Int64
        ) -> String? {
            let call = WriteCall(
                connGen: connGen,
                opID: opID,
                characteristicUUID: characteristicUUID,
                writeKind: writeKind,
                bytes: bytes,
                timeoutMs: timeoutMs
            )
            let handler = lock.withLock { () -> ((WriteCall, MockAndroidRadio) -> String?)? in
                writes.append(call)
                return onWrite
            }
            return handler?(call, self)
        }

        func disconnect(connGen: Int64) {
            let handler = lock.withLock { () -> ((Int64, MockAndroidRadio) -> Void)? in
                disconnectCalls.append(connGen)
                return onDisconnect
            }
            if let handler {
                handler(connGen, self)
            } else {
                emit(.disconnected(connGen: connGen, reason: nil))
            }
        }
    }

    private static func manufacturerData(for address: RingAddress) -> [UInt8] {
        // Little-endian company ID 0x1234 (34 12) + prefix FE E7 + 6 address bytes.
        [0x34, 0x12, 0xFE, 0xE7] + address.bytes
    }

    #if DEBUG
    /// Bridges `MockAndroidRadio` to a live `FakeRing`, optionally splitting every V2 notification
    /// into 20-byte ATT MTU chunks (testing the 23-byte ATT MTU fallback path!).
    private func wireFakeRing(
        _ fake: FakeRing,
        radio: MockAndroidRadio,
        peripheralID: UUID,
        address: RingAddress,
        name: String = "R09 synthetic",
        v2ChunkSize: Int? = nil,
        failOnWriteIndex: Int? = nil,
        onWriteIndex: ((Int, Int64, MockAndroidRadio) -> Bool)? = nil
    ) {
        let counterLock = NSLock()
        var writeIndex = 0
        let mfgBytes = Self.manufacturerData(for: address)
        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(
                    scanID: scanID,
                    peripheralID: peripheralID,
                    name: name,
                    rssi: -48,
                    manufacturerData: mfgBytes
                ))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async {
                Task {
                    try? await fake.connect(timeout: .seconds(5))
                    r.emit(.connected(connGen: connGen))
                }
            }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async {
                Task {
                    try? await fake.discover(timeout: .seconds(5))
                    r.emit(.discovered(connGen: connGen))
                }
            }
            return nil
        }
        radio.onWrite = { call, r in
            let idx = counterLock.withLock { () -> Int in
                writeIndex += 1
                return writeIndex
            }
            if let custom = onWriteIndex, custom(idx, call.connGen, r) {
                return nil
            }
            if failOnWriteIndex == idx {
                DispatchQueue.global().async {
                    r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                    r.emit(.disconnected(connGen: call.connGen, reason: "link dropped"))
                }
                return nil
            }
            // Build a GuardedWrite matching the exact bytes Swift passed to radio.write to feed FakeRing.
            DispatchQueue.global().async {
                r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                let hostWall = WallSecond(minute: WallMinute(day: fake.today, hour: 8, minute: 30)!, second: 0)!
                let targetChar: RingCharacteristic = (call.characteristicUUID.uppercased() == RingBLE.uartWrite)
                    ? .uartWrite : .v2Write
                let cmd = Self.decodeCommandForFake(bytes: call.bytes, char: targetChar, writeKind: call.writeKind)
                let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
                if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                    Task {
                        try? await fake.write(guarded)
                        while let ev = try? await fake.nextEvent(timeout: .seconds(1)) {
                            switch ev {
                            case .uart(let b):
                                r.emitPacket(connGen: call.connGen, channel: .uart, bytes: b)
                            case .bigData(let b):
                                if let chunkSize = v2ChunkSize, chunkSize > 0, b.count > chunkSize {
                                    var offset = 0
                                    while offset < b.count {
                                        let end = min(offset + chunkSize, b.count)
                                        r.emitPacket(connGen: call.connGen, channel: .v2, bytes: Array(b[offset..<end]))
                                        offset = end
                                    }
                                } else {
                                    r.emitPacket(connGen: call.connGen, channel: .v2, bytes: b)
                                }
                            case .disconnected(let why):
                                r.emit(.disconnected(connGen: call.connGen, reason: why))
                            }
                        }
                    }
                }
            }
            return nil
        }
    }

    private static func decodeCommandForFake(bytes: [UInt8], char: RingCharacteristic, writeKind: WriteKind) -> RingCommand? {
        if char == .v2Write {
            guard bytes.count >= 4, bytes[0] == 0xBC else { return nil }
            switch bytes[1] {
            case 0x27: return .v2(.sleep)
            case 0x2A: return .v2(.spo2)
            case 0x25: return .v2(.temperature)
            default: return nil
            }
        }
        guard bytes.count == 16 else { return nil }
        switch bytes[0] {
        case 0x03: return .battery
        case 0x01:
            if let wall = WallSecond(bcd: Array(bytes[1...6])) {
                return .setTime(wall, language: .english)
            }
            return nil
        case 0x43: return .activity(daysAgo: Int(bytes[1]))
        case 0x15:
            let ts = Int64(bytes[1]) | (Int64(bytes[2]) << 8) | (Int64(bytes[3]) << 16) | (Int64(bytes[4]) << 24)
            if let wall = WallSecond(secondsSince1970: ts) {
                return .hrLog(day: wall.minute.ringDay)
            }
            return nil
        case 0x39: return .hrv(daysAgo: Int(bytes[1]))
        case 0x37: return .stress
        case 0x16:
            return bytes[1] == 0x01 ? .settingsRead(.heartRate)
                : .settingsWrite(.heartRate(enabled: bytes[2] == 0x01, intervalMinutes: Int(bytes[3])))
        case 0x2C:
            return bytes[1] == 0x01 ? .settingsRead(.spo2)
                : .settingsWrite(.spo2(enabled: bytes[2] == 0x01))
        case 0x36:
            return bytes[1] == 0x01 ? .settingsRead(.stress)
                : .settingsWrite(.stress(enabled: bytes[2] == 0x01))
        case 0x38:
            return bytes[1] == 0x01 ? .settingsRead(.hrv)
                : .settingsWrite(.hrv(enabled: bytes[2] == 0x01))
        case 0x3A:
            return bytes[2] == 0x01 ? .settingsRead(.temperature)
                : .settingsWrite(.temperature(enabled: bytes[3] == 0x01))
        default: return nil
        }
    }

    private func fromBCD(_ b: UInt8) -> UInt8 {
        (b >> 4) * 10 + (b & 0x0F)
    }

    // MARK: - 1. Full Sync over AndroidRingLink (D1, R2, WriteKinds, 20-byte V2 MTU chunks, arrival stamps)

    func testFullSyncOverAndroidRingLinkWith20ByteMtuChunksPreservesD1R2AndWriteKinds() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0x01]))
        let peripheralID = UUID()
        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a-tag")
        wireFakeRing(fake, radio: radio, peripheralID: peripheralID, address: address, v2ChunkSize: 20)

        let store = try AndroidStateStore(directoryURL: tempDir)
        try store.savePinnedRing(RingPin(address: address, peripheralID: peripheralID), phoneBindingTag: "phone-a-tag", ringName: "R09")
        let link = AndroidRingLink(
            radio: radio,
            pinStore: store.makePinStore { radio.queryState().phoneBindingTag },
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(50)
        )
        radio.link = link

        let dbPath = tempDir.appendingPathComponent("ring.db").path
        let ringStore = try AndroidRingStore(dbPath: dbPath)
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T14:30:00Z"))

        let result = await ringStore.sync(
            link: link,
            stateStore: store,
            bindingTag: "phone-a-tag",
            timeZone: zone,
            scope: .full,
            profile: AndroidRingStore.loggingProfile(for: .standard),
            trigger: .manual,
            timeouts: SyncTimeouts(connect: .seconds(5), discovery: .seconds(5), firstReply: .seconds(2), stall: .seconds(1), request: .seconds(5), bigDataRequest: .seconds(5), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            now: { fixedInstant },
            progress: { _ in }
        )

        let res = try XCTUnwrap(result)
        XCTAssertEqual(res.outcome, .complete, "Expected complete sync with 20-byte V2 chunks, got \(res)")
        XCTAssertNotNil(res.battery)
        XCTAssertGreaterThan(res.nightsRead, 0)
        XCTAssertTrue(res.todaysStepsRead)

        // Verify every write used the exact writeKind required by GuardedWrite (UART withoutResponse, V2 withResponse).
        XCTAssertFalse(radio.writes.isEmpty)
        for w in radio.writes {
            if w.characteristicUUID.uppercased() == RingBLE.uartWrite {
                XCTAssertEqual(w.writeKind, .withoutResponse)
                XCTAssertEqual(w.bytes.count, 16)
            } else if w.characteristicUUID.uppercased() == RingBLE.v2Write {
                XCTAssertEqual(w.writeKind, .withResponse)
            } else {
                XCTFail("Unexpected characteristic written: \(w.characteristicUUID)")
            }
        }

        // Verify R2: setTime (0x01) came strictly AFTER all history requests (activity/hr/hrv/stress/v2).
        let setTimeIdx = try XCTUnwrap(
            radio.writes.firstIndex { $0.characteristicUUID.uppercased() == RingBLE.uartWrite && $0.bytes.first == 0x01 },
            "Expected clock set on first full sync"
        )
        let lastV2Idx = try XCTUnwrap(
            radio.writes.lastIndex { $0.characteristicUUID.uppercased() == RingBLE.v2Write },
            "Expected V2 history requests"
        )
        XCTAssertGreaterThan(setTimeIdx, lastV2Idx, "R2 violation: clock set must come AFTER history reads")

        // Verify D1: raw_packets populated alongside decoded sleep/samples, and clock memory persisted atomically.
        let history = try RingHistory(path: dbPath)
        XCTAssertTrue(try history.hasReadings())
        let reloaded = try AndroidStateStore(directoryURL: tempDir)
        XCTAssertEqual(reloaded.state.clockSetDay, "2026-11-16")
        XCTAssertEqual(reloaded.state.clockSetOffsetSeconds, -21_600)
        XCTAssertFalse(reloaded.isRingZoneOpen(for: reloaded.state.pinnedRing, currentPhoneBindingTag: "phone-a-tag"))
        // Kotlin timeouts received Swift's timeout (never shortened).
        XCTAssertTrue(radio.discoverCalls.allSatisfy { $0.1 == 5_000 })
    }
    #endif

    // MARK: - 2. `onlyIf` waits for in-flight write FIRST and suppresses write when false

    func testWriteRunsOnlyIfAfterPriorWriteFinishesAndSuppressesBytesWhenFalse() async throws {
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x01, 0x02, 0x03, 0x04, 0x05]))
        let id = UUID()
        let radio = MockAndroidRadio(phoneBindingTag: "tag-a")
        let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: address, peripheralID: id)))
        radio.link = link

        let pendingWriteOp = NSLock()
        var firstOp: (Int64, Int64)?
        var secondWriteAttempted = false

        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -50, manufacturerData: Self.manufacturerData(for: address)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }
            return nil
        }
        radio.onWrite = { call, _ in
            pendingWriteOp.withLock {
                if firstOp == nil {
                    firstOp = (call.connGen, call.opID)
                } else {
                    secondWriteAttempted = true
                }
            }
            return nil
        }

        try await link.connect(timeout: .seconds(2))
        try await link.discover(timeout: .seconds(2))

        let hostWall = try XCTUnwrap(WallSecond(iso: "2026-11-16T08:30:00"))
        let req = try PacketGuard.prepare(
            .battery,
            context: GuardContext(buildMode: .readOnly, markerMode: .readOnly, hostNow: hostWall)
        )

        // Start write #1, which stays in flight until we emit writeCompleted.
        let write1 = Task { try await link.write(req, onlyIf: { true }) }

        // Wait until write #1 is actually in flight.
        for _ in 0..<50 {
            if pendingWriteOp.withLock({ firstOp != nil }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let op1 = try XCTUnwrap(pendingWriteOp.withLock { firstOp })

        // Start write #2 whose `onlyIf` observes whether write #1 has ALREADY finished, then returns false!
        final class AtomicBools: @unchecked Sendable {
            private let lock = NSLock()
            private var _write1Done = false
            private var _firstFinishedBeforeOnlyIf = false
            var write1Done: Bool {
                get { lock.withLock { _write1Done } }
                set { lock.withLock { _write1Done = newValue } }
            }
            var firstFinishedBeforeOnlyIf: Bool {
                get { lock.withLock { _firstFinishedBeforeOnlyIf } }
                set { lock.withLock { _firstFinishedBeforeOnlyIf = newValue } }
            }
        }
        let flags = AtomicBools()
        let write2 = Task {
            try await link.write(req, onlyIf: {
                flags.firstFinishedBeforeOnlyIf = flags.write1Done
                return false
            })
        }

        // Brief delay to ensure write #2 is waiting on `.ready` (write #1 still in flight).
        try await Task.sleep(for: .milliseconds(30))
        flags.write1Done = true
        radio.emit(.writeCompleted(connGen: op1.0, opID: op1.1, error: nil))

        let sent1 = try await write1.value
        let sent2 = try await write2.value
        XCTAssertTrue(sent1)
        XCTAssertFalse(sent2, "write must return false when onlyIf returns false")
        XCTAssertTrue(flags.firstFinishedBeforeOnlyIf, "onlyIf must run AFTER waiting for prior in-flight operation")
        XCTAssertFalse(secondWriteAttempted, "radio.write must NEVER be called when onlyIf returns false")
        await link.disconnect()
    }

    // MARK: - 3. All 6 Promise R3 scenarios

    func testAllSixSavedRingR3Scenarios() async throws {
        let savedAddr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x10, 0x20, 0x30, 0x40, 0x50]))
        let otherAddr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x99, 0x88, 0x77, 0x66, 0x55]))
        let savedID = UUID()
        let otherID = UUID()
        let spooferID = UUID()
        let phoneBID = UUID()

        // Scenario 1: The same ring -> connects!
        do {
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: savedAddr, peripheralID: savedID)))
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: savedID, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: savedAddr)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
                return nil
            }
            try await link.connect(timeout: .seconds(1))
            XCTAssertEqual(radio.connectCalls.first?.1, savedID)
            await link.disconnect()
        }

        // Scenario 2: Another ring with the same name -> never connects, ends with .ringNotFound.
        do {
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: savedAddr, peripheralID: savedID)))
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: otherID, name: "R09", rssi: -40, manufacturerData: Self.manufacturerData(for: otherAddr)))
                }
                return nil
            }
            do {
                try await link.connect(timeout: .milliseconds(120))
                XCTFail("Must not connect to another ring with the same name")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .ringNotFound)
            }
            XCTAssertTrue(radio.connectCalls.isEmpty)
        }

        // Scenario 3: Another device advertising the saved address -> never connects, ends with .ringNotRecognised!
        do {
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: savedAddr, peripheralID: savedID)))
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: spooferID, name: "R09", rssi: -35, manufacturerData: Self.manufacturerData(for: savedAddr)))
                }
                return nil
            }
            do {
                try await link.connect(timeout: .milliseconds(120))
                XCTFail("Must not connect to a spoofer advertising the saved address")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .ringNotRecognised)
            }
            XCTAssertTrue(radio.connectCalls.isEmpty)
        }

        // Scenario 4: A ring without an address in its advertisement -> excluded from search list and never connected!
        do {
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: savedAddr, peripheralID: savedID)))
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: savedID, name: "R09", rssi: -40, manufacturerData: nil))
                    r.emit(.scanResult(scanID: scanID, peripheralID: otherID, name: "R09", rssi: -40, manufacturerData: [0x34, 0x12, 0xFE, 0xE7]))
                }
                return nil
            }
            let candidates = try await link.scanForCandidates(duration: .milliseconds(80))
            XCTAssertTrue(candidates.isEmpty, "Advertisements without a valid 6-byte address must not be listed")

            do {
                try await link.connect(timeout: .milliseconds(120))
                XCTFail("Must not connect to an advertisement missing its address")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .ringNotFound)
            }
            XCTAssertTrue(radio.connectCalls.isEmpty)
        }

        // Scenario 5a: Chosen ring already connected in Android's settings -> connects directly without scanning.
        do {
            let radio = MockAndroidRadio(
                phoneBindingTag: "phone-a",
                heldDevices: [RadioHeldDevice(peripheralID: savedID, name: "R09", isConnected: true, isBonded: true)]
            )
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: nil, peripheralID: savedID)))
            radio.link = link
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
                return nil
            }
            try await link.connect(timeout: .seconds(1))
            XCTAssertTrue(radio.scanStarts.isEmpty, "Connected held ring should connect directly without scanning")
            XCTAssertEqual(radio.connectCalls.first?.1, savedID)
            await link.disconnect()
        }

        // Scenario 5b: Chosen ring already bonded in Android's settings (silent, not advertising) -> falls back to bonded device.
        do {
            let radio = MockAndroidRadio(
                phoneBindingTag: "phone-a",
                heldDevices: [RadioHeldDevice(peripheralID: savedID, name: "R09", isConnected: false, isBonded: true)]
            )
            let link = AndroidRingLink(
                radio: radio,
                pinStore: MemoryPinStore(RingPin(address: savedAddr, peripheralID: savedID)),
                bondedScanWindow: .milliseconds(60)
            )
            radio.link = link
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
                return nil
            }
            try await link.connect(timeout: .seconds(1))
            XCTAssertEqual(radio.scanStarts.count, 1)
            XCTAssertEqual(radio.scanStops.count, 1, "Scan must stop before direct connect starts (one op at a time)")
            XCTAssertEqual(radio.connectCalls.first?.1, savedID)
            await link.disconnect()
        }

        // Scenario 5c: Another ring connected in Android's settings -> never connects to it, reports .heldBySystem.
        do {
            let radio = MockAndroidRadio(
                phoneBindingTag: "phone-a",
                heldDevices: [RadioHeldDevice(peripheralID: otherID, name: "R09", isConnected: true, isBonded: true)]
            )
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: savedAddr, peripheralID: savedID)))
            radio.link = link
            do {
                try await link.connect(timeout: .milliseconds(100))
                XCTFail("Must not connect to another held ring")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .heldBySystem)
            }
            XCTAssertTrue(radio.connectCalls.isEmpty)
        }

        // Scenario 6: App data moved to another phone (Phone A state loaded on Phone B) -> refuses to connect!
        do {
            let storeOnA = try AndroidStateStore(directoryURL: tempDir)
            try storeOnA.savePinnedRing(RingPin(address: savedAddr, peripheralID: savedID), phoneBindingTag: "phone-a-tag", ringName: "R09")

            let storeOnB = try AndroidStateStore(directoryURL: tempDir)
            let radioOnB = MockAndroidRadio(
                phoneBindingTag: "phone-b-tag",
                heldDevices: [RadioHeldDevice(peripheralID: phoneBID, name: "R09", isConnected: false, isBonded: true)]
            )
            let linkOnB = AndroidRingLink(
                radio: radioOnB,
                pinStore: storeOnB.makePinStore { radioOnB.queryState().phoneBindingTag },
                bondedScanWindow: .milliseconds(60)
            )
            radioOnB.link = linkOnB
            radioOnB.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: phoneBID, name: "R09", rssi: -42, manufacturerData: Self.manufacturerData(for: savedAddr)))
                }
                return nil
            }
            do {
                try await linkOnB.connect(timeout: .milliseconds(120))
                XCTFail("Phone B must refuse to connect to app data copied from Phone A")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .ringNotRecognised)
            }
            XCTAssertTrue(radioOnB.connectCalls.isEmpty)
        }
    }

    // MARK: - 4. Late callbacks, unexpected bonding, scan throttle, BT off, permission revoked, keystore unavailable

    func testLateCallbacksFromEarlierConnectionAndScanAreIgnored() async throws {
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x05, 0x06, 0x07, 0x08, 0x09]))
        let id = UUID()
        let radio = MockAndroidRadio(phoneBindingTag: "tag-a")
        let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: address, peripheralID: id)))
        radio.link = link

        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -50, manufacturerData: Self.manufacturerData(for: address)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }
            return nil
        }

        // Connection 1 -> disconnect.
        try await link.connect(timeout: .seconds(1))
        let gen1 = try XCTUnwrap(radio.connectCalls.first?.0)
        await link.disconnect()

        // Connection 2 -> deliver stale callbacks from gen1 + valid packet from gen2.
        try await link.connect(timeout: .seconds(1))
        try await link.discover(timeout: .seconds(1))
        let gen2 = try XCTUnwrap(radio.connectCalls.last?.0)
        XCTAssertNotEqual(gen1, gen2)

        let stampedTime = PhoneTime(wall: try XCTUnwrap(WallSecond(iso: "2026-11-16T08:00:00")), offsetSeconds: -21_600)
        link.stampArrivals { stampedTime }

        // Stale disconnect and stale packet from gen1 must be ignored completely!
        radio.emit(.disconnected(connGen: gen1, reason: "stale"))
        radio.emitPacket(connGen: gen1, channel: .uart, bytes: [0xFF, 0xFF])
        // Genuine packet from gen2 arrives intact with timestamp.
        radio.emitPacket(connGen: gen2, channel: .uart, bytes: [0x03, 0x55])

        let arrival = try await link.nextArrival(timeout: .seconds(1))
        XCTAssertEqual(arrival?.event, .uart([0x03, 0x55]))
        XCTAssertEqual(arrival?.at, stampedTime)
        await link.disconnect()
    }

    func testUnexpectedBondingScanThrottleBluetoothOffPermissionRevokedAndKeystoreUnavailable() async throws {
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]))
        let id = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let dbPath = tempDir.appendingPathComponent("ring-edge.db").path

        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: SyncTimeouts(connect: .seconds(2), discovery: .seconds(2), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(2), bigDataRequest: .seconds(2), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            searchDuration: .milliseconds(200),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(50)
        )
        radio.controller = controller

        // 1. Keystore transiently unavailable refuses search & sync with clear message without replacing key.
        radio.updateState {
            $0 = RadioStateSnapshot(
                bluetoothSupported: true,
                bluetoothOn: true,
                scanPermissionGranted: true,
                connectPermissionGranted: true,
                phoneBindingTag: nil,
                phoneIdentityError: "Keystore temporarily unavailable",
                heldDevices: []
            )
        }
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().choiceMessage, "Keystore temporarily unavailable")

        // Restore keystore & save ring.
        radio.updateState {
            $0 = RadioStateSnapshot(
                bluetoothSupported: true,
                bluetoothOn: true,
                scanPermissionGranted: true,
                connectPermissionGranted: true,
                phoneBindingTag: "phone-a",
                phoneIdentityError: nil,
                heldDevices: []
            )
        }
        try controller.stateStore.savePinnedRing(RingPin(address: address, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")

        // 2. Scan throttled shows clear wait message instead of "No ring showed up".
        radio.onStartScan = { _, _ in "scan_throttled:22" }
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertTrue(controller.statusSnapshot().choiceMessage?.contains("22 seconds") == true)
        XCTAssertNil(controller.statusSnapshot().nothingFoundText)

        // 3. Unexpected Android bonding aborts sync cleanly with explicit message.
        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -50, manufacturerData: Self.manufacturerData(for: address)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async { r.emit(.unexpectedBonding(connGen: connGen)) }
            return nil
        }
        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().syncProblemText, AndroidRingLink.unexpectedBondingMessage)

        // 4. Bluetooth turned off mid-sync ends immediately with .bluetoothOff.
        radio.onDiscover = { _, _, r in
            DispatchQueue.global().async {
                r.updateState {
                    $0 = RadioStateSnapshot(
                        bluetoothSupported: true, bluetoothOn: false,
                        scanPermissionGranted: true, connectPermissionGranted: true,
                        phoneBindingTag: "phone-a", heldDevices: []
                    )
                }
                r.emit(.bluetoothStateChanged(isOn: false))
            }
            return nil
        }
        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().syncProblemCode, "bluetoothOff")
        XCTAssertEqual(controller.statusSnapshot().syncProblemText, RingWording.bluetoothOff)

        // 5. Permission revoked mid-sync ends immediately with .bluetoothNotAllowed.
        radio.updateState {
            $0 = RadioStateSnapshot(
                bluetoothSupported: true, bluetoothOn: true,
                scanPermissionGranted: true, connectPermissionGranted: true,
                phoneBindingTag: "phone-a", heldDevices: []
            )
        }
        radio.onDiscover = { _, _, r in
            DispatchQueue.global().async {
                r.updateState {
                    $0 = RadioStateSnapshot(
                        bluetoothSupported: true, bluetoothOn: true,
                        scanPermissionGranted: false, connectPermissionGranted: false,
                        phoneBindingTag: "phone-a", heldDevices: []
                    )
                }
                r.emit(.permissionRevoked)
            }
            return nil
        }
        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().syncProblemCode, "bluetoothNotAllowed")
        XCTAssertEqual(controller.statusSnapshot().syncProblemText, RingWording.bluetoothNotAllowed)
    }

    // MARK: - 5. Pretend ring full workflow, double-tap guard, cancel, stopsOnce recovery, persistence, privacy

    #if DEBUG
    func testPretendRingFullWorkflowDoubleTapCancelStopsOnceAndPrivacy() async throws {
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let dbPath = tempDir.appendingPathComponent("ring-pretend.db").path
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        let fastTimeouts = SyncTimeouts(
            connect: .seconds(3),
            discovery: .seconds(3),
            firstReply: .seconds(1),
            stall: .milliseconds(250),
            request: .seconds(3),
            bigDataRequest: .seconds(3),
            optionalReply: .milliseconds(30),
            endMarkerGrace: .milliseconds(30),
            bigDataFrameGap: .milliseconds(30),
            settle: .milliseconds(20)
        )
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: fastTimeouts,
            now: { fixedInstant }
        )
        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.resetPretendRing()

        // 1. Search finds all 3 pretend rings.
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        let found = controller.statusSnapshot()
        XCTAssertTrue(found.searched)
        XCTAssertEqual(found.candidates.count, 3)

        let worksID = PretendRingLink.Ring.works.id
        let noAnswerID = PretendRingLink.Ring.noAnswer.id
        let stopsOnceID = PretendRingLink.Ring.stopsOnce.id

        // 2. Choosing `noAnswer` fails clearly and saves no ring.
        _ = controller.chooseRing(peripheralID: noAnswerID, confirmed: false, timeZone: zone)
        await controller.waitForIdle()
        XCTAssertFalse(controller.statusSnapshot().hasRing)
        XCTAssertTrue(controller.statusSnapshot().choiceMessage?.contains("couldn't connect") == true)

        // 3. Choosing `stopsOnce` saves it and stops halfway through first sync, then next sync succeeds!
        _ = controller.chooseRing(peripheralID: stopsOnceID, confirmed: false, timeZone: zone)
        await controller.waitForIdle()
        let afterDrop = controller.statusSnapshot()
        XCTAssertTrue(afterDrop.hasRing)
        XCTAssertEqual(afterDrop.syncProblemCode, "interrupted")
        XCTAssertEqual(afterDrop.syncProblemText, RingWording.interrupted)

        // Second tap while syncing must NOT start a second sync.
        _ = controller.startSync(timeZone: zone)
        let secondTapSnap = controller.startSync(timeZone: zone)
        XCTAssertTrue(secondTapSnap.isSyncing)
        await controller.waitForIdle()
        let afterRecovery = controller.statusSnapshot()
        XCTAssertNil(afterRecovery.syncProblemCode, "Next sync after drop should complete cleanly")
        XCTAssertNotNil(afterRecovery.lastSync)
        XCTAssertEqual(afterRecovery.loggingIsOn, true)

        // 4. Verify status JSON NEVER leaks the ring's address!
        let statusData = try JSONEncoder().encode(EngineEnvelope.success(afterRecovery))
        let statusJSON = try XCTUnwrap(String(data: statusData, encoding: .utf8))
        let savedAddrText = try XCTUnwrap(controller.stateStore.state.pinnedRing?.address?.text)
        XCTAssertFalse(statusJSON.contains(savedAddrText), "SyncStatusSnapshot JSON must never expose ring address")

        // 5. Switch to `works`: requires confirmation first!
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        let askConfirm = controller.chooseRing(peripheralID: worksID, confirmed: false, timeZone: zone)
        XCTAssertEqual(askConfirm.confirmingPeripheralID, worksID.uuidString)
        XCTAssertEqual(askConfirm.confirmTitle, RingWording.confirmOtherRingTitle)

        // Confirm switching -> resets old ring's sync state, saves `works`, completes first sync!
        _ = controller.chooseRing(peripheralID: worksID, confirmed: true, timeZone: zone)
        await controller.waitForIdle()
        let afterWorks = controller.statusSnapshot()
        XCTAssertTrue(afterWorks.hasRing)
        XCTAssertEqual(afterWorks.ringName, PretendRingLink.Ring.works.name)
        XCTAssertNil(afterWorks.syncProblemCode)
        XCTAssertTrue(afterWorks.hasData)
        XCTAssertNotNil(afterWorks.lastSync)

        // 6. Cancel mid-sync leaves controller idle and next sync succeeds!
        _ = controller.setPretendRingMode(enabled: true, fastPace: false)
        _ = controller.startSync(timeZone: zone)
        try await Task.sleep(for: .milliseconds(50))
        _ = controller.cancelSync()
        await controller.waitForIdle()
        XCTAssertFalse(controller.statusSnapshot().isSyncing)

        _ = controller.setPretendRingMode(enabled: true, fastPace: true)
        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        let afterPostCancel = controller.statusSnapshot()
        XCTAssertNil(afterPostCancel.syncProblemCode)
        XCTAssertNotNil(afterPostCancel.lastSync)

        // 7. Re-create controller from same folder (fresh launch) -> remembers saved ring, lastSync, logging, clock!
        let restarted = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            now: { fixedInstant }
        )
        let restartedSnap = restarted.statusSnapshot()
        XCTAssertTrue(restartedSnap.hasRing)
        XCTAssertEqual(restartedSnap.ringName, PretendRingLink.Ring.works.name)
        XCTAssertEqual(restartedSnap.lastSync, afterPostCancel.lastSync)
        XCTAssertEqual(restartedSnap.loggingIsOn, true)
        XCTAssertNotNil(restarted.stateStore.state.clockSetDay)

        // Scores exist in ring.db for the synced day.
        let scores = EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        XCTAssertTrue(scores.ok)
        XCTAssertEqual(scores.data?.hasData, true)

        // 8. Forget ring clears saved ring & sync state while keeping ring.db readings untouched.
        let afterForget = restarted.forgetRing(timeZone: zone)
        XCTAssertFalse(afterForget.hasRing)
        XCTAssertNil(afterForget.ringName)
        XCTAssertNil(afterForget.lastSync)
        XCTAssertNil(afterForget.loggingIsOn)
        let scoresAfterForget = EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        XCTAssertEqual(scoresAfterForget, scores)
    }
    #endif

    // MARK: - 6. Wire JSON codecs & AndroidSyncRuntime tests

    func testRadioEventAndStateWireDecoders() throws {
        let id = UUID()
        let mfgB64 = Data([0x34, 0x12, 0xFE, 0xE7, 1, 2, 3, 4, 5, 6]).base64EncodedString()
        let scanJSON = """
        {"type":"scanResult","scanId":7,"peripheralId":"\(id.uuidString)","name":"R09","rssi":-52,"manufacturerDataBase64":"\(mfgB64)"}
        """
        XCTAssertEqual(
            AndroidSyncRuntime.decodeRadioEvent(scanJSON),
            .scanResult(scanID: 7, peripheralID: id, name: "R09", rssi: -52, manufacturerData: [0x34, 0x12, 0xFE, 0xE7, 1, 2, 3, 4, 5, 6])
        )
        XCTAssertEqual(
            AndroidSyncRuntime.decodeRadioEvent(#"{"type":"scanThrottled","scanId":3,"retryAfterSeconds":19}"#),
            .scanThrottled(scanID: 3, retryAfterSeconds: 19)
        )
        XCTAssertEqual(
            AndroidSyncRuntime.decodeRadioEvent(#"{"type":"unexpectedBonding","connGen":4}"#),
            .unexpectedBonding(connGen: 4)
        )
        XCTAssertEqual(
            AndroidSyncRuntime.decodeRadioEvent(#"{"type":"permissionRevoked"}"#),
            .permissionRevoked
        )
        XCTAssertNil(AndroidSyncRuntime.decodeRadioEvent(#"{"type":"unknownEvent"}"#))

        let stateJSON = """
        {"bluetoothSupported":true,"bluetoothOn":true,"scanPermissionGranted":true,"connectPermissionGranted":true,"phoneBindingTag":"tag-1","phoneIdentityError":null,"heldDevices":[{"peripheralId":"\(id.uuidString)","name":"R09","isConnected":true,"isBonded":true}]}
        """
        let decoded = AndroidSyncRuntime.decodeRadioStateSnapshot(stateJSON)
        XCTAssertTrue(decoded.permissionsGranted)
        XCTAssertEqual(decoded.phoneBindingTag, "tag-1")
        XCTAssertEqual(decoded.heldDevices.count, 1)
        XCTAssertEqual(decoded.heldDevices.first?.peripheralID, id)

        // Malformed state JSON fails closed (bluetoothSupported=false, phoneBindingTag=nil).
        let bad = AndroidSyncRuntime.decodeRadioStateSnapshot("{bad")
        XCTAssertFalse(bad.bluetoothSupported)
        XCTAssertNil(bad.phoneBindingTag)
    }
}
