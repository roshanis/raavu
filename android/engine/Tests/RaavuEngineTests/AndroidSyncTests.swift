import Foundation
@testable import RaavuEngine
@testable import RaavuEngineJNI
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

        func setPhoneBindingTag(_ tag: String?) {
            lock.withLock {
                state = RadioStateSnapshot(
                    bluetoothSupported: state.bluetoothSupported,
                    bluetoothOn: state.bluetoothOn,
                    scanPermissionGranted: state.scanPermissionGranted,
                    connectPermissionGranted: state.connectPermissionGranted,
                    phoneBindingTag: tag,
                    phoneIdentityError: state.phoneIdentityError,
                    heldDevices: state.heldDevices
                )
            }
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

    internal static func decodeCommandForFake(bytes: [UInt8], char: RingCharacteristic, writeKind: WriteKind) -> RingCommand? {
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

        // Verify full history command set and R2 order: setTime (0x01) came strictly AFTER all history requests.
        let decodedCommands = radio.writes.compactMap { w -> RingCommand? in
            let char: RingCharacteristic = (w.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
            return Self.decodeCommandForFake(bytes: w.bytes, char: char, writeKind: w.writeKind)
        }
        let sawBattery = decodedCommands.contains { if case .battery = $0 { return true }; return false }
        let sawActivity = decodedCommands.contains { if case .activity = $0 { return true }; return false }
        let sawHrLog = decodedCommands.contains { if case .hrLog = $0 { return true }; return false }
        let sawHrv = decodedCommands.contains { if case .hrv = $0 { return true }; return false }
        let sawStress = decodedCommands.contains { if case .stress = $0 { return true }; return false }
        let sawSleep = decodedCommands.contains { if case .v2(.sleep) = $0 { return true }; return false }
        let sawSpo2 = decodedCommands.contains { if case .v2(.spo2) = $0 { return true }; return false }
        let sawTemp = decodedCommands.contains { if case .v2(.temperature) = $0 { return true }; return false }
        let sawSettingsRead = decodedCommands.contains { if case .settingsRead = $0 { return true }; return false }
        XCTAssertTrue(sawBattery && sawActivity && sawHrLog && sawHrv && sawStress && sawSleep && sawSpo2 && sawTemp && sawSettingsRead,
                      "Expected full history command set in sync writes, got: \(decodedCommands)")

        let setTimeIdx = try XCTUnwrap(
            radio.writes.firstIndex { $0.characteristicUUID.uppercased() == RingBLE.uartWrite && $0.bytes.first == 0x01 },
            "Expected clock set on first full sync"
        )
        let lastHistoryIdx = try XCTUnwrap(
            radio.writes.lastIndex { w in
                let char: RingCharacteristic = (w.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
                guard let cmd = Self.decodeCommandForFake(bytes: w.bytes, char: char, writeKind: w.writeKind) else { return false }
                switch cmd {
                case .activity, .hrLog, .hrv, .stress, .v2: return true
                default: return false
                }
            },
            "Expected history requests before clock set"
        )
        XCTAssertGreaterThan(setTimeIdx, lastHistoryIdx, "R2 violation: clock set must come AFTER every history read")

        // Verify D1: raw_packets rows are directly persisted in SQLite alongside decoded sleep/samples,
        // and clock memory persisted atomically.
        let history = try RingHistory(path: dbPath)
        XCTAssertTrue(try history.hasReadings())
        let rawRows = try history.database.rawPackets()
        XCTAssertGreaterThan(rawRows.count, 10, "D1: expected raw_packets rows stored directly in SQLite, got \(rawRows.count)")
        XCTAssertTrue(rawRows.contains { $0.label.contains("steps:") }, "Expected steps raw packets in SQLite")
        XCTAssertTrue(rawRows.contains { $0.label.contains("hr:") }, "Expected HR raw packets in SQLite")
        XCTAssertTrue(rawRows.contains { $0.label.contains("big:sleep") }, "Expected V2 sleep raw packets in SQLite")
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
        XCTAssertEqual(controller.statusSnapshot().choiceMessage, AndroidRingLink.defaultPhoneIdentityUnavailableMessage)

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
        XCTAssertEqual(controller.statusSnapshot().syncProblemText, AndroidWording.bluetoothOff)
        XCTAssertFalse(AndroidWording.bluetoothOff.contains("iPhone"))
        XCTAssertFalse(AndroidWording.bluetoothOff.contains("Control Center"))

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
        XCTAssertEqual(controller.statusSnapshot().syncProblemText, AndroidWording.bluetoothNotAllowed)
        XCTAssertFalse(AndroidWording.bluetoothNotAllowed.contains("iPhone"))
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

    // MARK: - 7. Round 1 review regression tests (Points 1, 2, 3, 4, 5, 8, 9, 10 + Small #2)

    func testSwitchRingSaveFailureNeverConnectsOrWritesToOldRingAndForgetHandlesBusyAndFailure() async throws {
        let stateDir = tempDir.appendingPathComponent("state-ro", isDirectory: true)
        let dbDir = tempDir.appendingPathComponent("db-rw", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path) }

        let addrA = try XCTUnwrap(RingAddress(bytes: [0x02, 0x0A, 0x00, 0x00, 0x00, 0x01]))
        let addrB = try XCTUnwrap(RingAddress(bytes: [0x02, 0x0B, 0x00, 0x00, 0x00, 0x02]))
        let idA = UUID()
        let idB = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))

        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let controller = try AndroidSyncController(
            storageDir: stateDir.path,
            dbPath: dbDir.appendingPathComponent("ring.db").path,
            timeZone: zone,
            radio: radio,
            timeouts: SyncTimeouts(connect: .seconds(2), discovery: .seconds(2), firstReply: .seconds(1), stall: .milliseconds(200), request: .seconds(2), bigDataRequest: .seconds(2), optionalReply: .milliseconds(30), endMarkerGrace: .milliseconds(30), bigDataFrameGap: .milliseconds(30), settle: .milliseconds(20)),
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40)
        )
        radio.controller = controller
        try controller.stateStore.savePinnedRing(RingPin(address: addrA, peripheralID: idA), phoneBindingTag: "phone-a", ringName: "R09 A")

        // Search finds Ring B.
        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: idB, name: "R09 B", rssi: -45, manufacturerData: Self.manufacturerData(for: addrB)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
            return nil
        }
        // Make stateDir read-only right when Ring B completes discovery (before keepReachedRing saves).
        radio.onDiscover = { connGen, _, r in
            try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stateDir.path)
            DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }
            return nil
        }

        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        _ = controller.chooseRing(peripheralID: idB, confirmed: true, timeZone: zone)
        await controller.waitForIdle()

        // Point 1 (R3): radio connected ONLY to B, NEVER to A, issued ZERO writes, disconnected B, kept A intact!
        XCTAssertEqual(radio.connectCalls.map(\.1), [idB], "Failed pin save must NEVER connect to old ring A")
        XCTAssertTrue(radio.writes.isEmpty, "Failed pin save must NEVER send any command")
        XCTAssertFalse(radio.disconnectCalls.isEmpty, "Failed pin save must disconnect reached ring B")
        XCTAssertEqual(controller.stateStore.state.pinnedRing?.peripheralID, idA)
        XCTAssertNotNil(controller.statusSnapshot().choiceMessage)

        // Point 1 (failed forgetRing): while stateDir is still read-only, forgetRing reports error and keeps ring A!
        let failedForget = controller.forgetRing(timeZone: zone)
        XCTAssertTrue(failedForget.hasRing, "Failed forgetRing must NOT claim ring was forgotten")
        XCTAssertNotNil(failedForget.message)

        // Restore writability and test forgetRing refusal while a sync is still running/ending.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)
        radio.onStartScan = { _, _ in nil } // Hold sync waiting on scan
        _ = controller.startSync(timeZone: zone)
        let busyForget = controller.forgetRing(timeZone: zone)
        XCTAssertTrue(busyForget.hasRing, "forgetRing must refuse while a sync is still running")
        XCTAssertTrue(busyForget.isSyncing)
        XCTAssertNotNil(busyForget.message)
        _ = controller.cancelSync()
        await controller.waitForIdle()
    }

    func testBondedContradictionBlocksDirectFallbackWhileSilenceAndSeparateBudgetsSucceed() async throws {
        let addrA = try XCTUnwrap(RingAddress(bytes: [0x02, 0x10, 0x20, 0x30, 0x40, 0x50]))
        let addrB = try XCTUnwrap(RingAddress(bytes: [0x02, 0x99, 0x88, 0x77, 0x66, 0x55]))
        let bondedID = UUID()

        // 1. Contradiction: bonded ID P advertises valid address B != saved address A -> MUST throw .ringNotRecognised and NEVER call connect!
        do {
            let radio = MockAndroidRadio(
                phoneBindingTag: "phone-a",
                heldDevices: [RadioHeldDevice(peripheralID: bondedID, name: "R09", isConnected: false, isBonded: true)]
            )
            let link = AndroidRingLink(
                radio: radio,
                pinStore: MemoryPinStore(RingPin(address: addrA, peripheralID: bondedID)),
                bondedScanWindow: .milliseconds(100)
            )
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: bondedID, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addrB)))
                }
                return nil
            }
            do {
                try await link.connect(timeout: .seconds(2))
                XCTFail("Contradicting address on bonded peripheralID must refuse direct fallback")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .ringNotRecognised)
            }
            XCTAssertTrue(radio.connectCalls.isEmpty, "Must NOT connect directly after contradicting sighting")
        }

        // 2. Silence: bonded ID P does not advertise -> falls back cleanly to connectDirect with full timeout.
        do {
            let radio = MockAndroidRadio(
                phoneBindingTag: "phone-a",
                heldDevices: [RadioHeldDevice(peripheralID: bondedID, name: "R09", isConnected: false, isBonded: true)]
            )
            let link = AndroidRingLink(
                radio: radio,
                pinStore: MemoryPinStore(RingPin(address: addrA, peripheralID: bondedID)),
                bondedScanWindow: .milliseconds(60)
            )
            radio.link = link
            radio.onStartScan = { _, _ in nil }
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
                return nil
            }
            try await link.connect(timeout: .seconds(2))
            XCTAssertEqual(radio.connectCalls.first?.1, bondedID)
            XCTAssertEqual(radio.connectCalls.first?.2, 2_000, "Connection must receive full timeout budget")
            await link.disconnect()
        }

        // 3. Separate scan & connect budgets (Small #2): bonded ring advertises near end of 80ms scan window,
        //    then connect takes 160ms (> 80ms scan window) -> MUST succeed with full 2s connect budget!
        do {
            let radio = MockAndroidRadio(
                phoneBindingTag: "phone-a",
                heldDevices: [RadioHeldDevice(peripheralID: bondedID, name: "R09", isConnected: false, isBonded: true)]
            )
            let link = AndroidRingLink(
                radio: radio,
                pinStore: MemoryPinStore(RingPin(address: addrA, peripheralID: bondedID)),
                bondedScanWindow: .milliseconds(80)
            )
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) {
                    r.emit(.scanResult(scanID: scanID, peripheralID: bondedID, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addrA)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(160)) {
                    r.emit(.connected(connGen: connGen))
                }
                return nil
            }
            try await link.connect(timeout: .seconds(2))
            XCTAssertEqual(radio.connectCalls.first?.1, bondedID)
            XCTAssertEqual(radio.connectCalls.first?.2, 2_000)
            await link.disconnect()
        }
    }

    #if DEBUG
    func testRepliesBeforeDisconnectOnWithoutResponseWriteArePreservedAndClockStaysUncertain() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x33, 0x44, 0x55, 0x66, 0x77]))
        let id = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        // Subtest A: 4 valid 0x43 activity frames + disconnect BEFORE writeCompleted arrives -> all 4 raw frames saved!
        do {
            let fake = FakeRing(today: day)
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let store = try AndroidStateStore(directoryURL: tempDir.appendingPathComponent("d1-state", isDirectory: true))
            try store.savePinnedRing(RingPin(address: address, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")
            let link = AndroidRingLink(radio: radio, pinStore: store.makePinStore { radio.queryState().phoneBindingTag }, systemHoldDelay: .zero)
            radio.link = link

            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: address)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async {
                    Task {
                        try? await fake.connect(timeout: .seconds(2))
                        r.emit(.connected(connGen: connGen))
                    }
                }
                return nil
            }
            radio.onDiscover = { connGen, _, r in
                DispatchQueue.global().async {
                    Task {
                        try? await fake.discover(timeout: .seconds(2))
                        r.emit(.discovered(connGen: connGen))
                    }
                }
                return nil
            }
            radio.onWrite = { call, r in
                DispatchQueue.global().async {
                    let hostWall = WallSecond(minute: WallMinute(day: day, hour: 9, minute: 0)!, second: 0)!
                    let targetChar: RingCharacteristic = (call.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
                    let cmd = Self.decodeCommandForFake(bytes: call.bytes, char: targetChar, writeKind: call.writeKind)
                    let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
                    if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                        Task {
                            try? await fake.write(guarded)
                            var uartFrames: [[UInt8]] = []
                            while let ev = try? await fake.nextEvent(timeout: .milliseconds(300)) {
                                if case .uart(let b) = ev { uartFrames.append(b) }
                            }
                            if case .activity = cmd {
                                // Deliver 4 valid 0x43 frames, then disconnect BEFORE writeCompleted!
                                for frame in uartFrames.prefix(4) {
                                    r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                                }
                                r.emit(.disconnected(connGen: call.connGen, reason: "gatt_status_8"))
                                // Late writeCompleted arrives after disconnect (Codex's exact repro order).
                                r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                            } else {
                                r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                                for frame in uartFrames {
                                    r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                                }
                            }
                        }
                    }
                }
                return nil
            }

            let dbPath = tempDir.appendingPathComponent("d1-preserve.db").path
            let ringStore = try AndroidRingStore(dbPath: dbPath)
            let result = await ringStore.sync(
                link: link,
                stateStore: store,
                bindingTag: "phone-a",
                timeZone: zone,
                scope: .full,
                trigger: .manual,
                timeouts: SyncTimeouts(connect: .seconds(2), discovery: .seconds(2), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(2), bigDataRequest: .seconds(2), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
                now: { fixedInstant },
                progress: { _ in }
            )
            let res = try XCTUnwrap(result)
            XCTAssertNotEqual(res.outcome, .complete, "Disconnected sync must not report complete")

            let history = try RingHistory(path: dbPath)
            let raw0x43 = try history.database.rawPackets().filter { $0.payload?.first == 0x43 }
            XCTAssertEqual(raw0x43.count, 4, "D1: all 4 activity 0x43 frames received before disconnect must be saved in raw_packets")
        }

        // Subtest B: Clock write (.setTime 0x01) followed by a packet + disconnect before writeCompleted -> clock stays uncertain!
        do {
            let fake = FakeRing(today: day)
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let clockStateDir = tempDir.appendingPathComponent("d1-clock-state", isDirectory: true)
            let store = try AndroidStateStore(directoryURL: clockStateDir)
            try store.savePinnedRing(RingPin(address: address, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")
            let link = AndroidRingLink(radio: radio, pinStore: store.makePinStore { radio.queryState().phoneBindingTag }, systemHoldDelay: .zero)
            radio.link = link

            wireFakeRing(fake, radio: radio, peripheralID: id, address: address, onWriteIndex: { _, connGen, r in
                // Intercept the .setTime (0x01) write right when it occurs!
                guard let lastWrite = r.writes.last,
                      lastWrite.characteristicUUID.uppercased() == RingBLE.uartWrite,
                      lastWrite.bytes.first == 0x01 else {
                    return false
                }
                DispatchQueue.global().async {
                    // Deliver a packet + disconnect before writeCompleted.
                    var ack = [UInt8](repeating: 0, count: 16)
                    ack[0] = 0x01
                    ack[15] = ack[0..<15].reduce(0, &+)
                    r.emitPacket(connGen: connGen, channel: .uart, bytes: ack)
                    r.emit(.disconnected(connGen: connGen, reason: "gatt_status_8"))
                    r.emit(.writeCompleted(connGen: connGen, opID: lastWrite.opID, error: nil))
                }
                return true
            })

            let dbPath = tempDir.appendingPathComponent("d1-clock.db").path
            let ringStore = try AndroidRingStore(dbPath: dbPath)
            _ = await ringStore.sync(
                link: link,
                stateStore: store,
                bindingTag: "phone-a",
                timeZone: zone,
                scope: .full,
                trigger: .manual,
                timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
                now: { fixedInstant },
                progress: { _ in }
            )
            let reloaded = try AndroidStateStore(directoryURL: clockStateDir)
            XCTAssertTrue(
                reloaded.isRingZoneOpen(for: reloaded.state.pinnedRing, currentPhoneBindingTag: "phone-a"),
                "Clock result must stay uncertain (zoneOpen=true) when disconnect follows setTime before closing battery"
            )
        }
    }
    #endif

    func testArrivalTimeStampedOnReceiptBeforeQueueDelayAcrossMidnight() async throws {
        let addr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x01, 0x02, 0x03, 0x04, 0x06]))
        let id = UUID()
        let linkQueue = DispatchQueue(label: "test.arrival.stamp.queue")
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: addr, peripheralID: id)), queue: linkQueue)
        radio.link = link

        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
            return nil
        }
        try await link.connect(timeout: .seconds(1))
        let gen = try XCTUnwrap(radio.connectCalls.first?.0)

        let beforeMidnight = PhoneTime(wall: try XCTUnwrap(WallSecond(iso: "2026-11-16T23:59:59")), offsetSeconds: -21_600)
        let afterMidnight = PhoneTime(wall: try XCTUnwrap(WallSecond(iso: "2026-11-17T00:00:00")), offsetSeconds: -21_600)

        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var now: PhoneTime
            init(_ initial: PhoneTime) { now = initial }
            func get() -> PhoneTime { lock.withLock { now } }
            func set(_ next: PhoneTime) { lock.withLock { now = next } }
        }
        let clock = ClockBox(beforeMidnight)
        link.stampArrivals { clock.get() }

        // Block `linkQueue` at 23:59:59, call `handlePacket`, advance clock to 00:00:00, then release queue.
        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            linkQueue.async {
                cont.resume()
                release.wait()
            }
        }

        link.handlePacket(connGen: gen, channel: .uart, bytes: [0x03, 0x55])
        clock.set(afterMidnight)
        release.signal()

        let arrival = try await link.nextArrival(timeout: .seconds(1))
        XCTAssertEqual(arrival?.at, beforeMidnight, "Arrival time must be stamped on receipt (23:59:59), not after queue delay (00:00:00)")
        await link.disconnect()
    }

    #if DEBUG
    func testClockWriteIsSuppressedWhenSavingSendingMarkFails() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x55, 0x44, 0x33, 0x22, 0x11]))
        let id = UUID()
        let stateDir = tempDir.appendingPathComponent("clock-fail-state", isDirectory: true)
        let dbDir = tempDir.appendingPathComponent("clock-fail-db", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path) }

        let store = try AndroidStateStore(directoryURL: stateDir)
        let pin = RingPin(address: addr, peripheralID: id)
        // Previously trusted UTC-05 (-18000) on 2026-11-15.
        try store.update { s in
            s.pinnedRing = pin
            s.phoneBindingTag = "phone-a"
            s.ringName = "R09"
            s.zoneOpen = false
            s.clockSetPin = pin
            s.clockSetDay = "2026-11-15"
            s.clockSetOffsetSeconds = -18_000
            s.clockSetLog = ["2026-11-15T08:00:00-05:00"]
        }

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let link = AndroidRingLink(radio: radio, pinStore: store.makePinStore { radio.queryState().phoneBindingTag }, systemHoldDelay: .zero)
        radio.link = link

        // Make ONLY stateDir unwritable right before sync starts (ring.db remains writable!).
        wireFakeRing(fake, radio: radio, peripheralID: id, address: addr)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stateDir.path)

        let ringStore = try AndroidRingStore(dbPath: dbDir.appendingPathComponent("ring.db").path)
        let zoneMinus6 = try XCTUnwrap(EngineBridge.resolveTimeZone("GMT-06:00"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        let result = await ringStore.sync(
            link: link,
            stateStore: store,
            bindingTag: "phone-a",
            timeZone: zoneMinus6,
            scope: .full,
            trigger: .manual,
            timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            now: { fixedInstant },
            progress: { _ in }
        )

        let res = try XCTUnwrap(result)
        XCTAssertNotEqual(res.outcome, .complete, "Sync must NOT report complete when saving clock sending mark failed")
        let sentClockWrites = radio.writes.filter {
            $0.characteristicUUID.uppercased() == RingBLE.uartWrite && $0.bytes.first == 0x01
        }
        XCTAssertTrue(sentClockWrites.isEmpty, "Point 5: setTime (0x01) MUST NOT be sent to ring when saving .sending state fails")

        // Reopen state file -> still holds untouched UTC-05 state matching the untouched ring clock.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)
        let reopened = try AndroidStateStore(directoryURL: stateDir)
        XCTAssertEqual(reopened.state.clockSetOffsetSeconds, -18_000)
        XCTAssertEqual(reopened.state.clockSetDay, "2026-11-15")
    }
    #endif

    func testStartupReconcilesHasDataFromDatabaseRevisionsKeepRisingAndErrorSanitizerBlocksPiiInSyncRuns() async throws {
        let dbPath = tempDir.appendingPathComponent("reconcile.db").path
        let stateDir = tempDir.appendingPathComponent("reconcile-state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))

        // Point 8: DB has readings (e.g. from a sync cut off by a killed process) while state file still has phoneHasData=false!
        let samplePath = tempDir.appendingPathComponent("sample-cut-off.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: samplePath, throughDay: "2026-11-16").ok)
        try FileManager.default.copyItem(atPath: samplePath, toPath: dbPath)
        let stateStore = try AndroidStateStore(directoryURL: stateDir)
        let addr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0xFF]))
        let id = UUID()
        try stateStore.savePinnedRing(RingPin(address: addr, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")
        XCTAssertFalse(stateStore.state.phoneHasData)

        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let controller = try AndroidSyncController(
            storageDir: stateDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            systemHoldDelay: .zero
        )
        let s1 = controller.statusSnapshot()
        XCTAssertTrue(s1.hasData, "Point 8: controller startup must ask ring.db whether it has readings when phoneHasData is false")

        // Point 9: snapshot revisions strictly rise, including across AndroidSyncRuntime.configure reconfigure!
        let s2 = controller.statusSnapshot()
        XCTAssertGreaterThan(s2.revision, s1.revision)
        let reconfigJSON = AndroidSyncRuntime.configure(
            storageDir: stateDir.path,
            dbPath: dbPath,
            timeZoneID: "America/Chicago",
            radio: radio,
            onStateChanged: nil
        )
        let reconfigEnv = try JSONDecoder().decode(EngineEnvelope<SyncStatusSnapshot>.self, from: Data(reconfigJSON.utf8))
        let s3 = try XCTUnwrap(reconfigEnv.data)
        XCTAssertGreaterThan(s3.revision, s2.revision, "Point 9: snapshot revision must keep rising after reconfigure")
        XCTAssertTrue(s3.hasData)

        // Point 10 (P3): injected exception text containing a ring name & MAC address must NEVER enter sync_runs.notes!
        radio.controller = controller
        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
            }
            return nil
        }
        radio.onConnect = { _, _, _, _ in
            "GATT failure on R09-TEST-RING at 00:FF:00:FF:00:FF"
        }
        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()

        let history = try RingHistory(path: dbPath)
        let notesRows = try history.database.connection.query("SELECT COALESCE(notes, '') FROM sync_runs")
        let allNotes = notesRows.compactMap { row -> String? in
            if case .text(let s) = row.first { return s }
            return nil
        }.joined(separator: "\n")
        XCTAssertFalse(allNotes.contains("R09-TEST-RING"), "P3: ring name from exception must never reach sync_runs.notes: \(allNotes)")
        XCTAssertFalse(allNotes.contains("00:FF:00:FF:00:FF"), "P3: MAC from exception must never reach sync_runs.notes: \(allNotes)")
        XCTAssertFalse(allNotes.contains("GATT failure"), "P3: raw exception text must never reach sync_runs.notes: \(allNotes)")
    }

    // MARK: - Round 3 Point 1: failed clock write stays uncertain; non-clock requires matching reply

    #if DEBUG
    func testFailedClockWriteNeverTrustsClockEvenWithUnsolicitedOrJunkPacketAndNonClockRejectsUnrelatedPackets() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x71, 0x72, 0x73, 0x74, 0x75]))
        let id = UUID()
        let zoneMinus6 = try XCTUnwrap(EngineBridge.resolveTimeZone("GMT-06:00"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        func runClockErrorScenario(name: String, packet: [UInt8], writeError: String) async throws {
            let stateDir = tempDir.appendingPathComponent("clock-err-\(name)-state", isDirectory: true)
            let dbPath = tempDir.appendingPathComponent("clock-err-\(name).db").path
            try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            let store = try AndroidStateStore(directoryURL: stateDir)
            let pin = RingPin(address: addr, peripheralID: id)
            try store.update { s in
                s.pinnedRing = pin
                s.phoneBindingTag = "phone-a"
                s.ringName = "R09"
                s.zoneOpen = false
                s.clockSetPin = pin
                s.clockSetDay = "2026-11-15"
                s.clockSetOffsetSeconds = -18_000 // UTC-05 previously trusted
            }

            let fake = FakeRing(today: day)
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(radio: radio, pinStore: store.makePinStore { radio.queryState().phoneBindingTag }, systemHoldDelay: .zero)
            radio.link = link

            var sawBatteryAfterSetTime = false
            var sawSetTime = false
            wireFakeRing(fake, radio: radio, peripheralID: id, address: addr, onWriteIndex: { _, connGen, r in
                guard let lastWrite = r.writes.last,
                      lastWrite.characteristicUUID.uppercased() == RingBLE.uartWrite else { return false }
                if lastWrite.bytes.first == 0x03 && sawSetTime {
                    sawBatteryAfterSetTime = true
                }
                guard lastWrite.bytes.first == 0x01 else { return false }
                sawSetTime = true
                DispatchQueue.global().async {
                    // Withhold 0x01 from the ring, deliver unsolicited/junk packet, then fail the write
                    // while leaving the connection up (Codex 1 + Claude exact reproduction).
                    r.emitPacket(connGen: connGen, channel: .uart, bytes: packet)
                    r.emit(.writeCompleted(connGen: connGen, opID: lastWrite.opID, error: writeError))
                }
                return true
            })

            let ringStore = try AndroidRingStore(dbPath: dbPath)
            let result = await ringStore.sync(
                link: link,
                stateStore: store,
                bindingTag: "phone-a",
                timeZone: zoneMinus6,
                scope: .full,
                trigger: .manual,
                timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
                now: { fixedInstant },
                progress: { _ in }
            )
            let res = try XCTUnwrap(result)
            XCTAssertTrue(sawSetTime, "[\(name)] Expected setTime attempt")
            XCTAssertNotEqual(res.outcome, .complete, "[\(name)] Failed setTime must never complete the sync")
            XCTAssertFalse(sawBatteryAfterSetTime, "[\(name)] Closing battery must not settle a failed setTime")
            let reopened = try AndroidStateStore(directoryURL: stateDir)
            XCTAssertTrue(
                reopened.isRingZoneOpen(for: reopened.state.pinnedRing, currentPhoneBindingTag: "phone-a"),
                "[\(name)] Failed setTime must leave ring clock zone open (uncertain), never trusting UTC-06"
            )
        }

        // Case 1: unsolicited 0x73 + write_status_133
        var unsolicited0x73 = [UInt8](repeating: 0, count: 16)
        unsolicited0x73[0] = 0x73
        unsolicited0x73[15] = unsolicited0x73[0..<15].reduce(0, &+)
        try await runClockErrorScenario(name: "unsolicited73", packet: unsolicited0x73, writeError: "write_status_133")

        // Case 2: 1-byte junk notification + write_timed_out
        try await runClockErrorScenario(name: "junk1byte", packet: [0x01], writeError: "write_timed_out")

        // Case 3: even a valid 0x01 echo on setTime must NEVER turn a write error into success!
        var valid0x01 = [UInt8](repeating: 0, count: 16)
        valid0x01[0] = 0x01
        valid0x01[15] = valid0x01[0..<15].reduce(0, &+)
        try await runClockErrorScenario(name: "echo01", packet: valid0x01, writeError: "write_status_133")
    }

    // MARK: - Round 4 Test 5: direct link.write(.setTime) throws on error even after valid 0x01 echo

    func testClockWriteWithValid0x01EchoAndErrorThrowsDirectlyFromLinkWrite() async throws {
        let addr = try XCTUnwrap(RingAddress(bytes: [0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF]))
        let id = UUID()
        let hostWall = try XCTUnwrap(WallSecond(iso: "2026-11-16T09:00:00"))
        let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
        let setTimeWrite = try PacketGuard.prepare(.setTime(hostWall, language: .english), context: ctx)

        var valid0x01Echo = [UInt8](repeating: 0, count: 16)
        valid0x01Echo[0] = 0x01
        valid0x01Echo[15] = valid0x01Echo[0..<15].reduce(0, &+)

        for writeError in ["write_status_133", "write_timed_out"] {
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(
                radio: radio,
                pinStore: MemoryPinStore(RingPin(address: addr, peripheralID: id)),
                systemHoldDelay: .zero
            )
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }; return nil }
            radio.onDiscover = { connGen, _, r in DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }; return nil }
            radio.onWrite = { call, r in
                DispatchQueue.global().async {
                    // Deliver a checksum-valid 0x01 echo BEFORE the write error!
                    r.emitPacket(connGen: call.connGen, channel: .uart, bytes: valid0x01Echo)
                    r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: writeError))
                }
                return nil
            }
            try await link.connect(timeout: .seconds(1))
            try await link.discover(timeout: .seconds(1))
            do {
                _ = try await link.write(setTimeWrite, onlyIf: { true })
                XCTFail("[\(writeError)] link.write(.setTime) MUST throw directly even after a valid 0x01 echo")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .writeFailed(writeError))
            }
            await link.disconnect()
        }
    }

    // MARK: - Round 4 Test 1: frame 1, write_status_133, frames 2..4, disconnect -> 4 of 4 saved

    func testWriteErrorMidActivityReplyStillSavesAllFourFramesBeforeDisconnect() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0xFF, 0x00, 0xFF, 0x00, 0x00, 0xFF]))
        let id = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        let stateDir = tempDir.appendingPathComponent("r4-t1-state", isDirectory: true)
        let dbPath = tempDir.appendingPathComponent("r4-t1.db").path
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let store = try AndroidStateStore(directoryURL: stateDir)
        try store.savePinnedRing(RingPin(address: addr, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let controller = try AndroidSyncController(
            storageDir: stateDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: SyncTimeouts(connect: .seconds(2), discovery: .seconds(2), firstReply: .seconds(1), stall: .milliseconds(400), request: .seconds(2), bigDataRequest: .seconds(2), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            systemHoldDelay: .zero,
            now: { fixedInstant }
        )
        radio.controller = controller

        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async {
                Task {
                    try? await fake.connect(timeout: .seconds(2))
                    r.emit(.connected(connGen: connGen))
                }
            }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async {
                Task {
                    try? await fake.discover(timeout: .seconds(2))
                    r.emit(.discovered(connGen: connGen))
                }
            }
            return nil
        }
        radio.onWrite = { call, r in
            DispatchQueue.global().async {
                let hostWall = WallSecond(minute: WallMinute(day: day, hour: 9, minute: 0)!, second: 0)!
                let targetChar: RingCharacteristic = (call.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
                let cmd = Self.decodeCommandForFake(bytes: call.bytes, char: targetChar, writeKind: call.writeKind)
                let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
                if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                    Task {
                        try? await fake.write(guarded)
                        var uartFrames: [[UInt8]] = []
                        while let ev = try? await fake.nextEvent(timeout: .milliseconds(250)) {
                            if case .uart(let b) = ev { uartFrames.append(b) }
                        }
                        if case .activity = cmd, uartFrames.count >= 4 {
                            // Exact Round 4 Test 1 order: frame 1, write_status_133, frames 2..4, disconnect.
                            r.emitPacket(connGen: call.connGen, channel: .uart, bytes: uartFrames[0])
                            r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: "write_status_133"))
                            r.emitPacket(connGen: call.connGen, channel: .uart, bytes: uartFrames[1])
                            r.emitPacket(connGen: call.connGen, channel: .uart, bytes: uartFrames[2])
                            r.emitPacket(connGen: call.connGen, channel: .uart, bytes: uartFrames[3])
                            r.emit(.disconnected(connGen: call.connGen, reason: "gatt_status_8"))
                        } else {
                            r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                            for frame in uartFrames {
                                r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                            }
                        }
                    }
                }
            }
            return nil
        }

        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()

        let history = try RingHistory(path: dbPath)
        let raw0x43 = try history.database.rawPackets().compactMap { $0.payload }.filter { $0.first == 0x43 }
        let distinct0x43 = Set(raw0x43)
        XCTAssertEqual(distinct0x43.count, 4, "Round 4 Test 1: all 4 distinct 0x43 frames (frame 1, write_status_133, frames 2..4, disconnect) must be saved")
    }

    // MARK: - Round 4 Test 2: silent clock write, valid battery reply, battery write error, then 0x81 -> clock stays uncertain

    func testBatteryWriteErrorAfterValidReplyDoesNotDropLate0x81ClockRejection() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0xFF, 0xFF, 0x00, 0x00, 0xFF, 0x00]))
        let id = UUID()
        let zoneMinus6 = try XCTUnwrap(EngineBridge.resolveTimeZone("GMT-06:00"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        let stateDir = tempDir.appendingPathComponent("r4-t2-state", isDirectory: true)
        let dbPath = tempDir.appendingPathComponent("r4-t2.db").path
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let store = try AndroidStateStore(directoryURL: stateDir)
        let pin = RingPin(address: addr, peripheralID: id)
        try store.update { s in
            s.pinnedRing = pin
            s.phoneBindingTag = "phone-a"
            s.ringName = "R09"
            s.zoneOpen = false
            s.clockSetPin = pin
            s.clockSetDay = "2026-11-15"
            s.clockSetOffsetSeconds = -18_000 // UTC-05 previously trusted
        }

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let link = AndroidRingLink(
            radio: radio,
            pinStore: store.makePinStore { radio.queryState().phoneBindingTag },
            systemHoldDelay: .zero
        )
        radio.link = link

        var sawSetTime = false
        var sawClosingBattery = false
        wireFakeRing(fake, radio: radio, peripheralID: id, address: addr, onWriteIndex: { _, connGen, r in
            guard let lastWrite = r.writes.last,
                  lastWrite.characteristicUUID.uppercased() == RingBLE.uartWrite else { return false }
            if lastWrite.bytes.first == 0x01 {
                sawSetTime = true
                // Silent clock write: writeCompleted succeeds, no reply from ring.
                DispatchQueue.global().async {
                    r.emit(.writeCompleted(connGen: connGen, opID: lastWrite.opID, error: nil))
                }
                return true
            }
            if sawSetTime && lastWrite.bytes.first == 0x03 {
                sawClosingBattery = true
                DispatchQueue.global().async {
                    // Valid closing battery reply (80%), then write_status_133 for the battery write,
                    // then immediate valid 0x81 clock rejection!
                    var batt = [UInt8](repeating: 0, count: 16)
                    batt[0] = 0x03
                    batt[1] = 80
                    batt[15] = batt[0..<15].reduce(0, &+)
                    var reject0x81 = [UInt8](repeating: 0, count: 16)
                    reject0x81[0] = 0x81
                    reject0x81[15] = reject0x81[0..<15].reduce(0, &+)
                    r.emitPacket(connGen: connGen, channel: .uart, bytes: batt)
                    r.emit(.writeCompleted(connGen: connGen, opID: lastWrite.opID, error: "write_status_133"))
                    r.emitPacket(connGen: connGen, channel: .uart, bytes: reject0x81)
                }
                return true
            }
            return false
        })

        let ringStore = try AndroidRingStore(dbPath: dbPath)
        _ = await ringStore.sync(
            link: link,
            stateStore: store,
            bindingTag: "phone-a",
            timeZone: zoneMinus6,
            scope: .full,
            trigger: .manual,
            timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            now: { fixedInstant },
            progress: { _ in }
        )

        XCTAssertTrue(sawSetTime && sawClosingBattery, "Expected silent setTime followed by closing battery")
        let reopened = try AndroidStateStore(directoryURL: stateDir)
        XCTAssertTrue(
            reopened.isRingZoneOpen(for: reopened.state.pinnedRing, currentPhoneBindingTag: "phone-a"),
            "Round 4 Test 2: battery write error must not cut off late 0x81; clock must stay uncertain (zoneOpen=true)"
        )
        XCTAssertEqual(reopened.state.clockSetOffsetSeconds, -18_000, "Rejected clock must NOT trust UTC-06")
    }

    // MARK: - Round 4 Test 3: four activity frames, no write callback, Cancel after 700ms -> 4 of 4 saved

    func testCancelAfter700msWithNoWriteCallbackStillSavesAllFourActivityFrames() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0x00, 0xFF, 0xFF, 0x00, 0x00, 0xFF]))
        let id = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        let stateDir = tempDir.appendingPathComponent("r4-t3-state", isDirectory: true)
        let dbPath = tempDir.appendingPathComponent("r4-t3.db").path
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let store = try AndroidStateStore(directoryURL: stateDir)
        try store.savePinnedRing(RingPin(address: addr, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        // Stall timeout (3s) and write timeout (10s) are both well above the 700ms cancel point.
        let controller = try AndroidSyncController(
            storageDir: stateDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(3), stall: .seconds(3), request: .seconds(5), bigDataRequest: .seconds(5), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            systemHoldDelay: .zero,
            now: { fixedInstant }
        )
        radio.controller = controller

        final class SignalBox: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<Void, Never>?
            private var signaled = false
            func signal() {
                let c: CheckedContinuation<Void, Never>? = lock.withLock {
                    signaled = true
                    let old = cont; cont = nil; return old
                }
                c?.resume()
            }
            func wait() async {
                await withCheckedContinuation { c in
                    let already: Bool = lock.withLock {
                        if signaled { return true }
                        cont = c
                        return false
                    }
                    if already { c.resume() }
                }
            }
        }
        let framesSent = SignalBox()

        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async {
                Task {
                    try? await fake.connect(timeout: .seconds(2))
                    r.emit(.connected(connGen: connGen))
                }
            }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async {
                Task {
                    try? await fake.discover(timeout: .seconds(2))
                    r.emit(.discovered(connGen: connGen))
                }
            }
            return nil
        }
        radio.onWrite = { call, r in
            DispatchQueue.global().async {
                let hostWall = WallSecond(minute: WallMinute(day: day, hour: 9, minute: 0)!, second: 0)!
                let targetChar: RingCharacteristic = (call.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
                let cmd = Self.decodeCommandForFake(bytes: call.bytes, char: targetChar, writeKind: call.writeKind)
                let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
                if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                    Task {
                        try? await fake.write(guarded)
                        var uartFrames: [[UInt8]] = []
                        while let ev = try? await fake.nextEvent(timeout: .milliseconds(250)) {
                            if case .uart(let b) = ev { uartFrames.append(b) }
                        }
                        if case .activity = cmd, uartFrames.count >= 4 {
                            // Deliver 4 activity frames and withhold writeCompleted completely!
                            for frame in uartFrames.prefix(4) {
                                r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                            }
                            framesSent.signal()
                        } else {
                            r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                            for frame in uartFrames {
                                r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                            }
                        }
                    }
                }
            }
            return nil
        }

        _ = controller.startSync(timeZone: zone)
        await framesSent.wait()
        try await Task.sleep(for: .milliseconds(700))
        _ = controller.cancelSync()
        await controller.waitForIdle()

        let history = try RingHistory(path: dbPath)
        let raw0x43 = try history.database.rawPackets().compactMap { $0.payload }.filter { $0.first == 0x43 }
        XCTAssertEqual(Set(raw0x43).count, 4, "Round 4 Test 3: all 4 activity frames received before Cancel at 700ms (with no write callback) must be saved")
    }

    // MARK: - Round 4 Test 4: 0x81 arriving after Cancel during disconnect keeps clock uncertain

    func testLate0x81ArrivingAfterCancelDuringDisconnectKeepsClockUncertain() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0xFF, 0x00, 0x00, 0xFF, 0xFF, 0x00]))
        let id = UUID()
        let zoneMinus6 = try XCTUnwrap(EngineBridge.resolveTimeZone("GMT-06:00"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        let stateDir = tempDir.appendingPathComponent("r4-t4-state", isDirectory: true)
        let dbPath = tempDir.appendingPathComponent("r4-t4.db").path
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let store = try AndroidStateStore(directoryURL: stateDir)
        let pin = RingPin(address: addr, peripheralID: id)
        try store.update { s in
            s.pinnedRing = pin
            s.phoneBindingTag = "phone-a"
            s.ringName = "R09"
            s.zoneOpen = false
            s.clockSetPin = pin
            s.clockSetDay = "2026-11-15"
            s.clockSetOffsetSeconds = -18_000 // UTC-05 previously trusted
        }

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let controller = try AndroidSyncController(
            storageDir: stateDir.path,
            dbPath: dbPath,
            timeZone: zoneMinus6,
            radio: radio,
            timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
            systemHoldDelay: .zero,
            now: { fixedInstant }
        )
        radio.controller = controller

        final class DisconnectBox: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<Int64, Never>?
            private var gen: Int64?
            func record(_ g: Int64) {
                let c: CheckedContinuation<Int64, Never>? = lock.withLock {
                    if gen != nil { return nil }
                    gen = g
                    let old = cont; cont = nil; return old
                }
                c?.resume(returning: g)
            }
            func wait() async -> Int64 {
                await withCheckedContinuation { c in
                    let already: Int64? = lock.withLock {
                        if let gen { return gen }
                        cont = c
                        return nil
                    }
                    if let already { c.resume(returning: already) }
                }
            }
        }
        let disconnectStarted = DisconnectBox()

        wireFakeRing(fake, radio: radio, peripheralID: id, address: addr, onWriteIndex: { _, connGen, r in
            guard let lastWrite = r.writes.last,
                  lastWrite.characteristicUUID.uppercased() == RingBLE.uartWrite,
                  lastWrite.bytes.first == 0x01 else { return false }
            // Silent clock write: succeeds without reply.
            DispatchQueue.global().async {
                r.emit(.writeCompleted(connGen: connGen, opID: lastWrite.opID, error: nil))
            }
            return true
        })

        // Hold disconnect callback so Cancel arrives 25ms into the drain, then 0x81 + disconnect at 100ms!
        radio.onDisconnect = { connGen, _ in
            disconnectStarted.record(connGen)
        }

        _ = controller.startSync(timeZone: zoneMinus6)
        let disconnectingGen = await disconnectStarted.wait()
        let drainStart = ContinuousClock.now

        // Cancel 25ms into the disconnect drain (Point 2 exact reproduction).
        try await Task.sleep(for: .milliseconds(25))
        _ = controller.cancelSync()

        // Deliver late 0x81 and then disconnect at 100ms.
        try await Task.sleep(for: .milliseconds(75))
        var reject0x81 = [UInt8](repeating: 0, count: 16)
        reject0x81[0] = 0x81
        reject0x81[15] = reject0x81[0..<15].reduce(0, &+)
        radio.emitPacket(connGen: disconnectingGen, channel: .uart, bytes: reject0x81)
        radio.emit(.disconnected(connGen: disconnectingGen, reason: nil))

        await controller.waitForIdle()
        let drainElapsed = ContinuousClock.now - drainStart
        XCTAssertLessThan(drainElapsed, .seconds(2), "Disconnect drain must finish promptly when onDisconnected arrives (not stall for 5s)")

        let reopened = try AndroidStateStore(directoryURL: stateDir)
        XCTAssertTrue(
            reopened.isRingZoneOpen(for: reopened.state.pinnedRing, currentPhoneBindingTag: "phone-a"),
            "Round 4 Test 4: 0x81 arriving after Cancel during disconnect must still reject the clock (zoneOpen=true)"
        )
        XCTAssertEqual(reopened.state.clockSetOffsetSeconds, -18_000, "Rejected clock must NOT trust UTC-06")
    }

    // MARK: - Round 4 Test 6: two UART writes in a row with late first callback

    func testTwoConsecutiveUartWritesWaitForLateFirstCallbackBeforeAskingOnlyIf() async throws {
        let addr = try XCTUnwrap(RingAddress(bytes: [0x00, 0x00, 0xFF, 0xFF, 0x00, 0xFF]))
        let id = UUID()
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        let link = AndroidRingLink(
            radio: radio,
            pinStore: MemoryPinStore(RingPin(address: addr, peripheralID: id)),
            systemHoldDelay: .zero
        )
        radio.link = link

        radio.onStartScan = { scanID, r in
            DispatchQueue.global().async {
                r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
            }
            return nil
        }
        radio.onConnect = { connGen, _, _, r in DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }; return nil }
        radio.onDiscover = { connGen, _, r in DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }; return nil }

        // Hold write #1's callback (do NOT emit writeCompleted yet); auto-complete write #2 if needed.
        radio.onWrite = { _, _ in nil }

        try await link.connect(timeout: .seconds(1))
        try await link.discover(timeout: .seconds(1))

        let hostWall = try XCTUnwrap(WallSecond(iso: "2026-11-16T09:00:00"))
        let ctx = GuardContext(buildMode: .readOnly, markerMode: .readOnly, hostNow: hostWall)
        let write1Req = try PacketGuard.prepare(.battery, context: ctx)
        let write2Req = try PacketGuard.prepare(.activity(daysAgo: 0), context: ctx)

        // Write #1 (UART without response) MUST return true immediately even though writeCompleted has not arrived!
        let sent1 = try await link.write(write1Req, onlyIf: { true })
        XCTAssertTrue(sent1)
        XCTAssertEqual(radio.writes.count, 1)
        let op1 = try XCTUnwrap(radio.writes.first)

        final class GateState: @unchecked Sendable {
            private let lock = NSLock()
            var callback1Emitted = false
            var onlyIfCalled = false
            var onlyIfSawCallback1Done = false
            func markCallback1() { lock.withLock { callback1Emitted = true } }
            func recordOnlyIf() {
                lock.withLock {
                    onlyIfCalled = true
                    onlyIfSawCallback1Done = callback1Emitted
                }
            }
            func snapshot() -> (called: Bool, sawDone: Bool) {
                lock.withLock { (onlyIfCalled, onlyIfSawCallback1Done) }
            }
        }
        let state = GateState()

        // Start Write #2 while Write #1's callback is still pending.
        let write2Task = Task {
            try await link.write(write2Req, onlyIf: {
                state.recordOnlyIf()
                return true
            })
        }

        // Wait 60ms: Write #2 MUST still be parked waiting for Write #1's callback, and onlyIf MUST NOT have run yet!
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(state.snapshot().called, "Round 4 Test 6: Write #2 must not ask onlyIf before Write #1's late callback arrives")
        XCTAssertEqual(radio.writes.count, 1, "Round 4 Test 6: Write #2 must not touch radio.write before Write #1's callback arrives")

        // Now deliver Write #1's late callback -> Write #2 wakes, asks onlyIf, sends bytes, and returns true!
        state.markCallback1()
        radio.emit(.writeCompleted(connGen: op1.connGen, opID: op1.opID, error: nil))

        let sent2 = try await write2Task.value
        XCTAssertTrue(sent2)
        XCTAssertTrue(state.snapshot().called)
        XCTAssertTrue(state.snapshot().sawDone, "Round 4 Test 6: Write #2's onlyIf must run strictly AFTER Write #1's callback")
        XCTAssertEqual(radio.writes.count, 2)
        let op2 = try XCTUnwrap(radio.writes.last)
        radio.emit(.writeCompleted(connGen: op2.connGen, opID: op2.opID, error: nil))
        await link.disconnect()
    }

    // MARK: - Round 3 Point 2: V2 replies before disconnect & UART replies before Swift write timer

    func testV2RepliesBeforeDisconnectAndUartRepliesBeforeSwiftWriteTimerAreSavedWhileKeepingFailure() async throws {
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let addr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x81, 0x82, 0x83, 0x84, 0x85]))
        let id = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))

        // Subtest A (Codex 2): Complete V2 sleep reply in 2 chunks -> disconnect -> late writeCompleted.
        // SQLite must contain 2 sleep rows in raw_packets AND the sync must still report failure!
        do {
            let fake = FakeRing(today: day)
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let stateDir = tempDir.appendingPathComponent("v2-d1-state", isDirectory: true)
            let store = try AndroidStateStore(directoryURL: stateDir)
            try store.savePinnedRing(RingPin(address: addr, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")
            let link = AndroidRingLink(radio: radio, pinStore: store.makePinStore { radio.queryState().phoneBindingTag }, systemHoldDelay: .zero)
            radio.link = link

            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async {
                    Task {
                        try? await fake.connect(timeout: .seconds(2))
                        r.emit(.connected(connGen: connGen))
                    }
                }
                return nil
            }
            radio.onDiscover = { connGen, _, r in
                DispatchQueue.global().async {
                    Task {
                        try? await fake.discover(timeout: .seconds(2))
                        r.emit(.discovered(connGen: connGen))
                    }
                }
                return nil
            }
            radio.onWrite = { call, r in
                DispatchQueue.global().async {
                    let hostWall = WallSecond(minute: WallMinute(day: day, hour: 9, minute: 0)!, second: 0)!
                    let targetChar: RingCharacteristic = (call.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
                    let cmd = Self.decodeCommandForFake(bytes: call.bytes, char: targetChar, writeKind: call.writeKind)
                    let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
                    if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                        Task {
                            try? await fake.write(guarded)
                            var uartFrames: [[UInt8]] = []
                            var v2Frames: [[UInt8]] = []
                            while let ev = try? await fake.nextEvent(timeout: .milliseconds(250)) {
                                switch ev {
                                case .uart(let b): uartFrames.append(b)
                                case .bigData(let b): v2Frames.append(b)
                                case .disconnected: break
                                }
                            }
                            if case .v2(.sleep) = cmd {
                                // Split full V2 sleep reply into exactly 2 chunks, deliver BOTH, then
                                // disconnect BEFORE writeCompleted (Codex 2 exact reproduction).
                                let combined = v2Frames.flatMap { $0 }
                                let splitAt = max(BigDataFrame.headerLength, combined.count / 2)
                                let chunk1 = Array(combined[..<splitAt])
                                let chunk2 = Array(combined[splitAt...])
                                r.emitPacket(connGen: call.connGen, channel: .v2, bytes: chunk1)
                                r.emitPacket(connGen: call.connGen, channel: .v2, bytes: chunk2)
                                r.emit(.disconnected(connGen: call.connGen, reason: "gatt_status_8"))
                                r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                            } else {
                                r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                                for f in uartFrames { r.emitPacket(connGen: call.connGen, channel: .uart, bytes: f) }
                                for f in v2Frames { r.emitPacket(connGen: call.connGen, channel: .v2, bytes: f) }
                            }
                        }
                    }
                }
                return nil
            }

            let dbPath = tempDir.appendingPathComponent("v2-d1.db").path
            let ringStore = try AndroidRingStore(dbPath: dbPath)
            let result = await ringStore.sync(
                link: link,
                stateStore: store,
                bindingTag: "phone-a",
                timeZone: zone,
                scope: .full,
                trigger: .manual,
                timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
                now: { fixedInstant },
                progress: { _ in }
            )
            let res = try XCTUnwrap(result)
            XCTAssertNotEqual(res.outcome, .complete, "V2 disconnect must still fail the sync")
            let history = try RingHistory(path: dbPath)
            let sleepRaw = try history.database.rawPackets().filter { $0.label.contains("big:sleep") }
            XCTAssertEqual(sleepRaw.count, 2, "Point 2: both V2 sleep chunks received before disconnect must be saved in raw_packets")
        }

        // Subtest B (Codex 2): 4 UART 0x43 frames followed by silence until Swift's own backup write
        // timer expires (writeCompleted never arrives) -> all 4 rows saved AND sync fails!
        do {
            let fake = FakeRing(today: day)
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let stateDir = tempDir.appendingPathComponent("swift-timer-d1-state", isDirectory: true)
            let store = try AndroidStateStore(directoryURL: stateDir)
            try store.savePinnedRing(RingPin(address: addr, peripheralID: id), phoneBindingTag: "phone-a", ringName: "R09")
            let link = AndroidRingLink(
                radio: radio,
                pinStore: store.makePinStore { radio.queryState().phoneBindingTag },
                systemHoldDelay: .zero,
                writeTimeout: .milliseconds(120)
            )
            radio.link = link

            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in
                DispatchQueue.global().async {
                    Task {
                        try? await fake.connect(timeout: .seconds(2))
                        r.emit(.connected(connGen: connGen))
                    }
                }
                return nil
            }
            radio.onDiscover = { connGen, _, r in
                DispatchQueue.global().async {
                    Task {
                        try? await fake.discover(timeout: .seconds(2))
                        r.emit(.discovered(connGen: connGen))
                    }
                }
                return nil
            }
            radio.onWrite = { call, r in
                DispatchQueue.global().async {
                    let hostWall = WallSecond(minute: WallMinute(day: day, hour: 9, minute: 0)!, second: 0)!
                    let targetChar: RingCharacteristic = (call.characteristicUUID.uppercased() == RingBLE.uartWrite) ? .uartWrite : .v2Write
                    let cmd = Self.decodeCommandForFake(bytes: call.bytes, char: targetChar, writeKind: call.writeKind)
                    let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: hostWall, historyPulled: true)
                    if let cmd, let guarded = try? PacketGuard.prepare(cmd, context: ctx) {
                        Task {
                            try? await fake.write(guarded)
                            var uartFrames: [[UInt8]] = []
                            while let ev = try? await fake.nextEvent(timeout: .milliseconds(250)) {
                                if case .uart(let b) = ev { uartFrames.append(b) }
                            }
                            if case .activity = cmd {
                                // Deliver 4 valid 0x43 frames, then TOTAL SILENCE until Swift's
                                // backup write timer fires (no writeCompleted, no disconnect).
                                for frame in uartFrames.prefix(4) {
                                    r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                                }
                            } else {
                                r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                                for frame in uartFrames {
                                    r.emitPacket(connGen: call.connGen, channel: .uart, bytes: frame)
                                }
                            }
                        }
                    }
                }
                return nil
            }

            let dbPath = tempDir.appendingPathComponent("swift-timer-d1.db").path
            let ringStore = try AndroidRingStore(dbPath: dbPath)
            let result = await ringStore.sync(
                link: link,
                stateStore: store,
                bindingTag: "phone-a",
                timeZone: zone,
                scope: .full,
                trigger: .manual,
                timeouts: SyncTimeouts(connect: .seconds(3), discovery: .seconds(3), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(3), bigDataRequest: .seconds(3), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
                now: { fixedInstant },
                progress: { _ in }
            )
            let res = try XCTUnwrap(result)
            XCTAssertNotEqual(res.outcome, .complete, "Swift backup write timer expiry must still fail the sync")
            XCTAssertFalse(radio.disconnectCalls.isEmpty, "Write timeout must retire/disconnect the timed-out connection")
            let history = try RingHistory(path: dbPath)
            let raw0x43 = try history.database.rawPackets().filter { $0.payload?.first == 0x43 }
            XCTAssertEqual(raw0x43.count, 4, "Point 2: all 4 UART 0x43 frames received before Swift backup write timer expired must be saved")
        }

        // Subtest C: Wrong-type V2 frame (0xBC 0x2A SpO2) and 1-byte junk during V2 sleep (0xBC 0x27)
        // write must NOT count as a matching reply when disconnected.
        do {
            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let link = AndroidRingLink(radio: radio, pinStore: MemoryPinStore(RingPin(address: addr, peripheralID: id)), systemHoldDelay: .zero)
            radio.link = link
            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: id, name: "R09", rssi: -45, manufacturerData: Self.manufacturerData(for: addr)))
                }
                return nil
            }
            radio.onConnect = { connGen, _, _, r in DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }; return nil }
            radio.onDiscover = { connGen, _, r in DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }; return nil }
            radio.onWrite = { call, r in
                DispatchQueue.global().async {
                    r.emitPacket(connGen: call.connGen, channel: .v2, bytes: [0x00])
                    r.emitPacket(connGen: call.connGen, channel: .v2, bytes: [0xBC, 0x2A, 0x00, 0x00, 0x00, 0x00])
                    r.emit(.disconnected(connGen: call.connGen, reason: "gatt_status_8"))
                }
                return nil
            }
            try await link.connect(timeout: .seconds(1))
            try await link.discover(timeout: .seconds(1))
            let ctx = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: WallSecond(iso: "2026-11-16T09:00:00")!, historyPulled: false)
            let sleepWrite = try PacketGuard.prepare(.v2(.sleep), context: ctx)
            do {
                _ = try await link.write(sleepWrite, onlyIf: { true })
                XCTFail("Wrong-type V2 reply and junk must not mask disconnect failure")
            } catch let err as RingLinkError {
                XCTAssertEqual(err, .notConnected)
            }
        }
    }
    #endif

    // MARK: - Round 3 Point 4: learning an address refuses missing phone tag or failed save

    func testLearningAddressRefusesConnectAndSendsZeroCommandsWhenPhoneTagMissingOrSaveFails() async throws {
        let learnedAddr = try XCTUnwrap(RingAddress(bytes: [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]))
        let id = UUID()
        let initialPin = RingPin(address: nil, peripheralID: id)

        for bonded in [false, true] {
            for failureMode in ["missingTag", "unwritableDir"] {
                let caseDir = tempDir.appendingPathComponent("learn-\(bonded ? "bonded" : "scan")-\(failureMode)", isDirectory: true)
                try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caseDir.path) }

                let store = try AndroidStateStore(directoryURL: caseDir)
                try store.savePinnedRing(initialPin, phoneBindingTag: "phone-a", ringName: "R09 ID-only")

                let held = bonded ? [RadioHeldDevice(peripheralID: id, name: "R09 ID-only", isConnected: false, isBonded: true)] : []
                let radio = MockAndroidRadio(phoneBindingTag: "phone-a", heldDevices: held)
                let link = AndroidRingLink(
                    radio: radio,
                    pinStore: store.makePinStore { radio.queryState().phoneBindingTag },
                    systemHoldDelay: .zero,
                    bondedScanWindow: .milliseconds(300)
                )
                radio.link = link

                radio.onStartScan = { scanID, r in
                    // Right when the ring advertises its address, drop the phone tag OR make dir read-only!
                    if failureMode == "missingTag" {
                        r.setPhoneBindingTag(nil)
                    } else {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: caseDir.path)
                    }
                    DispatchQueue.global().async {
                        r.emit(.scanResult(
                            scanID: scanID,
                            peripheralID: id,
                            name: "R09 ID-only",
                            rssi: -42,
                            manufacturerData: Self.manufacturerData(for: learnedAddr)
                        ))
                    }
                    return nil
                }

                do {
                    try await link.connect(timeout: .seconds(1))
                    XCTFail("[\(bonded ? "bonded" : "scan")/\(failureMode)] Connect must fail when learned address cannot be saved with live tag")
                } catch {
                    // Expected refusal!
                }

                XCTAssertTrue(
                    radio.connectCalls.isEmpty,
                    "[\(bonded ? "bonded" : "scan")/\(failureMode)] Must NEVER connect when learned pin save fails"
                )
                XCTAssertTrue(radio.writes.isEmpty)

                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caseDir.path)
                let reopened = try AndroidStateStore(directoryURL: caseDir).state
                XCTAssertEqual(reopened.pinnedRing, initialPin, "[\(bonded ? "bonded" : "scan")/\(failureMode)] Original pin must stay untouched")
                XCTAssertEqual(reopened.phoneBindingTag, "phone-a", "[\(bonded ? "bonded" : "scan")/\(failureMode)] Original phone binding tag must NEVER be cleared to nil")
            }
        }
    }

    // MARK: - Round 3 Point 5: Cancel racing tryout-to-first-sync saves nothing and never reconnects

    #if DEBUG
    func testCancelBetweenTryoutReachedAndFirstSyncSavesNothingAndNeverReconnects() async throws {
        let addrA = try XCTUnwrap(RingAddress(bytes: [0x02, 0x0A, 0x00, 0x00, 0x00, 0x01]))
        let addrB = try XCTUnwrap(RingAddress(bytes: [0x02, 0x0B, 0x00, 0x00, 0x00, 0x02]))
        let idA = UUID()
        let idB = UUID()
        let pinA = RingPin(address: addrA, peripheralID: idA)
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))

        for useCancelChoosing in [false, true] {
            let caseDir = tempDir.appendingPathComponent("cancel-race-\(useCancelChoosing ? "choose" : "sync")", isDirectory: true)
            let dbPath = tempDir.appendingPathComponent("cancel-race-\(useCancelChoosing ? "choose" : "sync").db").path
            try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)

            let store = try AndroidStateStore(directoryURL: caseDir)
            try store.update { s in
                s.pinnedRing = pinA
                s.phoneBindingTag = "phone-a"
                s.ringName = "R09 A"
                s.lastSync = StoredLastSync(atUnixSeconds: 1_794_840_000, battery: 82, batteryAtUnixSeconds: 1_794_840_000, rows: 42)
            }

            let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
            let controller = try AndroidSyncController(
                storageDir: caseDir.path,
                dbPath: dbPath,
                timeZone: zone,
                radio: radio,
                timeouts: SyncTimeouts(connect: .seconds(2), discovery: .seconds(2), firstReply: .seconds(1), stall: .milliseconds(300), request: .seconds(2), bigDataRequest: .seconds(2), optionalReply: .milliseconds(50), endMarkerGrace: .milliseconds(50), bigDataFrameGap: .milliseconds(50), settle: .milliseconds(20)),
                searchDuration: .milliseconds(40),
                systemHoldDelay: .zero
            )
            radio.controller = controller

            radio.onStartScan = { scanID, r in
                DispatchQueue.global().async {
                    r.emit(.scanResult(scanID: scanID, peripheralID: idB, name: "R09 B", rssi: -45, manufacturerData: Self.manufacturerData(for: addrB)))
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

            // Search so B is in candidates.
            _ = controller.startSearch(timeZone: zone)
            await controller.waitForIdle()
            XCTAssertEqual(controller.statusSnapshot().candidates.count, 1)

            // Pause deterministically right AFTER RingTryout.run returns .reached and BEFORE
            // keepReachedRing enters its atomic lock decision (Codex 7 exact race).
            final class Gate: @unchecked Sendable {
                private let lock = NSLock()
                private var enteredCont: CheckedContinuation<Void, Never>?
                private var resumeCont: CheckedContinuation<Void, Never>?
                private var didEnter = false
                private var didRelease = false

                func waitUntilEntered() async {
                    await withCheckedContinuation { cont in
                        let already: Bool = lock.withLock {
                            if didEnter { return true }
                            enteredCont = cont
                            return false
                        }
                        if already { cont.resume() }
                    }
                }

                func signalEnteredAndWaitRelease() async {
                    let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                        didEnter = true
                        let c = enteredCont
                        enteredCont = nil
                        return c
                    }
                    waiter?.resume()
                    await withCheckedContinuation { cont in
                        let already: Bool = lock.withLock {
                            if didRelease { return true }
                            resumeCont = cont
                            return false
                        }
                        if already { cont.resume() }
                    }
                }

                func release() {
                    let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                        didRelease = true
                        let c = resumeCont
                        resumeCont = nil
                        return c
                    }
                    waiter?.resume()
                }
            }
            let gate = Gate()
            controller.debugBeforeKeepReachedRing = {
                await gate.signalEnteredAndWaitRelease()
            }

            _ = controller.chooseRing(peripheralID: idB, confirmed: true, timeZone: zone)
            await gate.waitUntilEntered()
            XCTAssertEqual(radio.connectCalls.count, 1, "Expected tryout connection #1 to ring B")

            // Cancel arrives right after ring B answered and before first sync starts!
            if useCancelChoosing {
                _ = controller.cancelChoosing()
            } else {
                _ = controller.cancelSync()
            }
            gate.release()
            await controller.waitForIdle()

            let reopened = try AndroidStateStore(directoryURL: caseDir).state
            XCTAssertEqual(reopened.pinnedRing, pinA, "Point 5: Cancel before first sync must NOT save ring B")
            XCTAssertEqual(reopened.ringName, "R09 A")
            XCTAssertNotNil(reopened.lastSync, "Point 5: Ring A's saved sync metadata must remain untouched")
            XCTAssertEqual(radio.connectCalls.count, 1, "Point 5: Cancel must NEVER open a second connection to ring B")
            XCTAssertTrue(radio.writes.isEmpty, "Point 5: Cancel must NEVER write any command to ring B")
            XCTAssertFalse(radio.disconnectCalls.isEmpty, "Point 5: Connection #1 to ring B must be disconnected")
        }
    }

    func testRetiredControllerCallbacksAreIgnoredAfterForcedReconfigure() async throws {
        // Round 4 follow-up: A retiring controller emitting late callbacks after AndroidSyncRuntime
        // replaces or resets it must NEVER invoke the previous caller's state callback.
        let dir1 = tempDir.appendingPathComponent("retire-1", isDirectory: true)
        let dir2 = tempDir.appendingPathComponent("retire-2", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let db1 = dir1.appendingPathComponent("r1.db").path
        let db2 = dir2.appendingPathComponent("r2.db").path

        final class RetireTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var retired = false
            private var leaked = 0
            func markRetired() { lock.withLock { retired = true } }
            func recordCallback() { lock.withLock { if retired { leaked += 1 } } }
            func leakedCount() -> Int { lock.withLock { leaked } }
        }
        let tracker = RetireTracker()
        let radio1 = MockAndroidRadio()
        let radio2 = MockAndroidRadio()

        defer { AndroidSyncRuntime.resetForTests() }

        let cfg1 = AndroidSyncRuntime.configure(
            storageDir: dir1.path,
            dbPath: db1,
            timeZoneID: "America/Chicago",
            radio: radio1,
            onStateChanged: { _ in tracker.recordCallback() }
        )
        XCTAssertTrue(cfg1.contains("\"ok\":true"), "Expected initial configure to succeed: \(cfg1)")

        // Start a search on controller 1 so it has an active async task that will emit on cancel/exit.
        _ = AndroidSyncRuntime.startSearchJSON(timeZoneID: "America/Chicago")
        try await Task.sleep(nanoseconds: 30_000_000)

        // Mark retired right before reconfiguring to controller 2; any late callback from controller 1
        // must be dropped by AndroidSyncRuntime's runtimeGeneration guard.
        tracker.markRetired()
        let cfg2 = AndroidSyncRuntime.configure(
            storageDir: dir2.path,
            dbPath: db2,
            timeZoneID: "America/Chicago",
            radio: radio2,
            onStateChanged: { _ in }
        )
        XCTAssertTrue(cfg2.contains("\"ok\":true"), "Expected reconfigure to succeed: \(cfg2)")
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(tracker.leakedCount(), 0, "Retired controller must emit 0 callbacks after forced reconfiguration")
    }

    func testApplyEarlyTodayDisplayFailureRestoresPreviousInFlightStepsReadAt() async throws {
        // Small S4: If `store.showStoredSoFar()` returns false while a sync is running,
        // `inFlightStepsReadAt` must be restored to its previous value instead of keeping the
        // new sync's start time without advancing the WAL snapshot.
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let dbPath = tempDir.appendingPathComponent("early-fail-restore.db").path
        let priorStepsReadAt = Date(timeIntervalSince1970: 1_794_800_000)
        let syncNow = Date(timeIntervalSince1970: 1_794_810_000)

        let radio = MockAndroidRadio(phoneBindingTag: "phone-a")
        radio.onStartScan = { _, _ in nil } // Hold sync open during scan so `isSyncing == true`.
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { syncNow }
        )
        radio.controller = controller
        try controller.stateStore.savePinnedRing(
            RingPin(address: nil, peripheralID: UUID()),
            phoneBindingTag: "phone-a",
            ringName: "R09 Test"
        )
        try controller.stateStore.update { s in
            s.syncLog = PhoneSyncLog(
                lastGoodSync: priorStepsReadAt,
                lastFullSync: priorStepsReadAt,
                stepsReadAt: priorStepsReadAt,
                yesterdaysStepsReadAt: priorStepsReadAt
            )
        }

        // Start a real sync so `isSyncing == true` and `activeSyncStartedAt == syncNow`.
        _ = controller.startSync(timeZone: zone)
        XCTAssertTrue(controller.statusSnapshot().isSyncing)
        let gen = controller.currentOpGeneration
        let dataGenBefore = controller.currentDataGeneration()

        // Create a non-syncing AndroidRingStore whose `showStoredSoFar()` returns false.
        let nonSyncingStore = try AndroidRingStore(dbPath: tempDir.appendingPathComponent("idle-store.db").path)
        await controller.applyEarlyTodayDisplay(gen: gen, store: nonSyncingStore)

        // Because showStoredSoFar() returned false, inFlightStepsReadAt must revert to nil (leaving
        // the persisted priorStepsReadAt intact) and dataGeneration must not advance.
        XCTAssertEqual(controller.todaySyncContext().syncLog.stepsReadAt, priorStepsReadAt)
        XCTAssertEqual(controller.trendsSyncContext().syncLog.stepsReadAt, priorStepsReadAt)
        XCTAssertEqual(controller.currentDataGeneration(), dataGenBefore)

        _ = controller.cancelSync()
        await controller.waitForIdle()
    }

    /// Helper for Round 3 Blocker 1: runs an Apply where the user toggles a setting back to its
    /// pre-write value mid-sync while ONLY the post-write verification read-back is lost. Verifies
    /// `loggingIsOn` stays `false` (Apply remains offered) and the next ordinary whole sync writes
    /// the user's restored setting back to the ring and confirms it.
    private func verifyApplyToggledBackWithLostReadBack(
        name: String,
        applyEdit: (AndroidSyncController) -> Void,
        midSyncRevert: @escaping @Sendable (AndroidSyncController) -> Void,
        isTargetWrite: @escaping @Sendable ([UInt8]) -> Bool,
        isTargetRead: @escaping @Sendable ([UInt8]) -> Bool,
        isRestoringWrite: @escaping @Sendable ([UInt8]) -> Bool,
        expectedUnconfirmedSubstring: String,
        expectedSummarySubstring: String
    ) async throws {
        let subDir = tempDir.appendingPathComponent("blocker1-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let dbPath = subDir.appendingPathComponent("ring.db").path
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0xFF, 0x00, 0xFF, 0x00]))
        let peripheralID = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T14:30:00Z"))

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a-tag")
        wireFakeRing(fake, radio: radio, peripheralID: peripheralID, address: address)

        let fastTimeouts = SyncTimeouts(
            connect: .seconds(2),
            discovery: .seconds(2),
            firstReply: .milliseconds(250),
            stall: .milliseconds(200),
            request: .milliseconds(250),
            bigDataRequest: .seconds(2),
            optionalReply: .milliseconds(50),
            endMarkerGrace: .milliseconds(50),
            bigDataFrameGap: .milliseconds(50),
            settle: .milliseconds(20)
        )
        let controller = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: fastTimeouts,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { fixedInstant }
        )
        radio.controller = controller

        // 1. Pair and complete initial full sync so standard profile (HR 30 min, SpO2 on) is confirmed.
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        _ = controller.chooseRing(peripheralID: peripheralID, confirmed: false, timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().loggingIsOn, true)

        // 2. Apply the changed setting; when the write hits the ring, toggle the setting back
        //    mid-sync and drop ONLY the subsequent verification read-back reply.
        applyEdit(controller)
        XCTAssertEqual(controller.statusSnapshot().loggingIsOn, false)

        let baseOnWrite = try XCTUnwrap(radio.onWrite)
        let interceptLock = NSLock()
        var sawWrite = false
        var sawDroppedReadBack = false
        radio.onWrite = { call, r in
            if isTargetWrite(call.bytes) {
                interceptLock.withLock { sawWrite = true }
                // Toggle setting back during sync while the fake ring accepts the write.
                midSyncRevert(controller)
                return baseOnWrite(call, r)
            }
            let shouldDrop = interceptLock.withLock { () -> Bool in
                if sawWrite && !sawDroppedReadBack && isTargetRead(call.bytes) {
                    sawDroppedReadBack = true
                    return true
                }
                return false
            }
            if shouldDrop {
                DispatchQueue.global().async {
                    r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                }
                return nil
            }
            return baseOnWrite(call, r)
        }

        _ = controller.turnOnLogging(timeZone: zone)
        await controller.waitForIdle()

        XCTAssertTrue(interceptLock.withLock { sawWrite }, "Expected Apply write to reach the fake ring (\(name))")
        XCTAssertTrue(interceptLock.withLock { sawDroppedReadBack }, "Expected post-write read-back to be dropped (\(name))")

        let afterApply = controller.statusSnapshot()
        XCTAssertFalse(afterApply.isSyncing)
        XCTAssertEqual(
            afterApply.loggingIsOn,
            false,
            "Round 3 Blocker 1: lost read-back after mid-sync revert must NOT mark loggingIsOn=true (\(name))"
        )
        XCTAssertEqual(
            afterApply.message,
            "The ring didn't confirm every setting. Keep the ring close to the phone and try again."
        )
        XCTAssertTrue(
            afterApply.loggingSummary?.contains(expectedUnconfirmedSubstring) == true,
            "Lost read-back must show '\(expectedUnconfirmedSubstring)' via SyncResult.settingsInWords (\(name)), got: \(String(describing: afterApply.loggingSummary))"
        )

        // 3. Restore all ring replies and run an ordinary whole sync: because loggingIsOn stayed
        //    false, this sync MUST send the profile and write the reverted setting back to the ring!
        let nextSyncWritesLock = NSLock()
        var nextSyncWrites: [[UInt8]] = []
        radio.onWrite = { call, r in
            nextSyncWritesLock.withLock { nextSyncWrites.append(call.bytes) }
            return baseOnWrite(call, r)
        }

        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()

        let recordedWrites = nextSyncWritesLock.withLock { nextSyncWrites }
        XCTAssertTrue(
            recordedWrites.contains(where: isRestoringWrite),
            "Next ordinary whole sync must write the reverted setting back to the ring (\(name))"
        )
        let afterNext = controller.statusSnapshot()
        XCTAssertEqual(afterNext.loggingIsOn, true)
        XCTAssertTrue(
            afterNext.loggingSummary?.contains(expectedSummarySubstring) == true,
            "Expected confirmed summary containing '\(expectedSummarySubstring)', got: \(String(describing: afterNext.loggingSummary))"
        )
    }

    func testApplySpO2OffToggledBackOnMidSyncWithLostReadBackKeepsApplyAndNextSyncWritesSpO2On() async throws {
        try await verifyApplyToggledBackWithLostReadBack(
            name: "spo2",
            applyEdit: { ctrl in
                _ = ctrl.setLoggingPreferences(hrIntervalMinutes: nil, spo2Enabled: false, stressEnabled: nil)
            },
            midSyncRevert: { ctrl in
                _ = ctrl.setLoggingPreferences(hrIntervalMinutes: nil, spo2Enabled: true, stressEnabled: nil)
            },
            isTargetWrite: { $0.count == 16 && $0[0] == 0x2C && $0[1] == 0x02 && $0[2] == 0x00 },
            isTargetRead: { $0.count == 16 && $0[0] == 0x2C && $0[1] == 0x01 },
            isRestoringWrite: { $0.count == 16 && $0[0] == 0x2C && $0[1] == 0x02 && $0[2] == 0x01 },
            expectedUnconfirmedSubstring: "SpO2 not confirmed",
            expectedSummarySubstring: "SpO2 on"
        )
    }

    func testApplyHeartRate5ToggledBackTo30MidSyncWithLostReadBackKeepsApplyAndNextSyncWritesHR30() async throws {
        try await verifyApplyToggledBackWithLostReadBack(
            name: "hr30",
            applyEdit: { ctrl in
                _ = ctrl.setLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: nil, stressEnabled: nil)
            },
            midSyncRevert: { ctrl in
                _ = ctrl.setLoggingPreferences(hrIntervalMinutes: 30, spo2Enabled: nil, stressEnabled: nil)
            },
            isTargetWrite: { $0.count == 16 && $0[0] == 0x16 && $0[1] == 0x02 && $0[2] == 0x01 && $0[3] == 5 },
            isTargetRead: { $0.count == 16 && $0[0] == 0x16 && $0[1] == 0x01 },
            isRestoringWrite: { $0.count == 16 && $0[0] == 0x16 && $0[1] == 0x02 && $0[2] == 0x01 && $0[3] == 30 },
            expectedUnconfirmedSubstring: "Heart rate not confirmed",
            expectedSummarySubstring: "Heart rate every 30 min"
        )
    }

    // MARK: - Round 4: Overnight logging summary on mixed Apply outcomes

    private enum StressFaultMode {
        /// Ring accepts HR 5 and SpO2 off, but refuses Stress off and explicitly returns Stress on.
        case refuseStressWrite
        /// Ring accepts HR 5, SpO2 off, and Stress off, but ONLY the post-write Stress read-back is lost.
        case dropStressReadBack
        /// Initial Stress read is dropped (missing from `result.settings`); ring accepts HR 5 and SpO2 off.
        case dropInitialStressRead
    }

    private func verifyMixedApplyOvernightLoggingSummary(
        name: String,
        fault: StressFaultMode,
        editIntervalTo15MidSync: Bool,
        expectedMixedSummary: String,
        expectedNextSyncWritesHR15: Bool,
        expectedNextSyncWritesStressOff: Bool,
        expectedFinalSummary: String
    ) async throws {
        let subDir = tempDir.appendingPathComponent("round4-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let dbPath = subDir.appendingPathComponent("ring.db").path
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0xFF, 0xFF, 0x00, 0x00]))
        let peripheralID = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T14:30:00Z"))

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-a-tag")
        wireFakeRing(fake, radio: radio, peripheralID: peripheralID, address: address)

        let fastTimeouts = SyncTimeouts(
            connect: .seconds(2),
            discovery: .seconds(2),
            firstReply: .milliseconds(250),
            stall: .milliseconds(200),
            request: .milliseconds(250),
            bigDataRequest: .seconds(2),
            optionalReply: .milliseconds(50),
            endMarkerGrace: .milliseconds(50),
            bigDataFrameGap: .milliseconds(50),
            settle: .milliseconds(20)
        )
        let controller = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: fastTimeouts,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { fixedInstant }
        )
        radio.controller = controller

        // 1. Start with a confirmed standard profile: 30 min, SpO2 on, stress on, HRV on, Temp on.
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        _ = controller.chooseRing(peripheralID: peripheralID, confirmed: false, timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().loggingIsOn, true)
        XCTAssertEqual(
            controller.statusSnapshot().loggingSummary,
            "Heart rate every 30 min · SpO2 on · Stress on · HRV on · Temperature on"
        )

        // 2. Apply 5 min, SpO2 off, stress off.
        _ = controller.setLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: false)
        let baseOnWrite = try XCTUnwrap(radio.onWrite)
        let interceptLock = NSLock()
        var editedMidSync = false
        var sawStressWrite = false
        var triggeredFault = false

        radio.onWrite = { call, r in
            let isHR5Write = call.bytes.count == 16 && call.bytes[0] == 0x16 && call.bytes[1] == 0x02 && call.bytes[2] == 0x01 && call.bytes[3] == 5
            let isStressOffWrite = call.bytes.count == 16 && call.bytes[0] == 0x36 && call.bytes[1] == 0x02 && call.bytes[2] == 0x00
            let isStressRead = call.bytes.count == 16 && call.bytes[0] == 0x36 && call.bytes[1] == 0x01

            if editIntervalTo15MidSync && isHR5Write {
                let shouldEdit = interceptLock.withLock { () -> Bool in
                    guard !editedMidSync else { return false }
                    editedMidSync = true
                    return true
                }
                if shouldEdit {
                    _ = controller.setLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: nil, stressEnabled: nil)
                }
            }

            switch fault {
            case .refuseStressWrite:
                if isStressOffWrite {
                    interceptLock.withLock {
                        sawStressWrite = true
                        triggeredFault = true
                    }
                    // Refuse the write: acknowledge the write packet without mutating FakeRing,
                    // so the subsequent Stress read-back explicitly returns Stress on.
                    DispatchQueue.global().async {
                        r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                        r.emitPacket(
                            connGen: call.connGen,
                            channel: .uart,
                            bytes: SyntheticRing.settingsWriteAck(.stress)
                        )
                    }
                    return nil
                }
            case .dropStressReadBack:
                if isStressOffWrite {
                    interceptLock.withLock { sawStressWrite = true }
                    return baseOnWrite(call, r)
                }
                let shouldDrop = interceptLock.withLock { () -> Bool in
                    if sawStressWrite && !triggeredFault && isStressRead {
                        triggeredFault = true
                        return true
                    }
                    return false
                }
                if shouldDrop {
                    DispatchQueue.global().async {
                        r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                    }
                    return nil
                }
            case .dropInitialStressRead:
                let shouldDrop = interceptLock.withLock { () -> Bool in
                    if !triggeredFault && isStressRead {
                        triggeredFault = true
                        return true
                    }
                    return false
                }
                if shouldDrop {
                    DispatchQueue.global().async {
                        r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                    }
                    return nil
                }
            }

            return baseOnWrite(call, r)
        }

        _ = controller.turnOnLogging(timeZone: zone)
        await controller.waitForIdle()

        XCTAssertTrue(interceptLock.withLock { triggeredFault }, "Expected fault \(fault) to fire (\(name))")
        if editIntervalTo15MidSync {
            XCTAssertTrue(interceptLock.withLock { editedMidSync }, "Expected mid-sync edit to 15 min (\(name))")
        }

        let afterApply = controller.statusSnapshot()
        XCTAssertFalse(afterApply.isSyncing)
        XCTAssertEqual(afterApply.loggingSummary, expectedMixedSummary, "Unexpected summary right after Apply (\(name))")
        XCTAssertEqual(afterApply.loggingIsOn, false, "Apply must remain offered after mixed outcome (\(name))")
        XCTAssertEqual(
            afterApply.loggingPrefs,
            RingLoggingPreferences(
                hrIntervalMinutes: editIntervalTo15MidSync ? 15 : 5,
                spo2Enabled: false,
                stressEnabled: false
            )
        )

        // 3. Reopen a brand-new controller on the same storageDir + dbPath and confirm the exact
        //    same summary and pending Apply state persisted to disk!
        let reopenedRadio = MockAndroidRadio(phoneBindingTag: "phone-a-tag")
        wireFakeRing(fake, radio: reopenedRadio, peripheralID: peripheralID, address: address)
        let reopened = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: reopenedRadio,
            timeouts: fastTimeouts,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { fixedInstant }
        )
        reopenedRadio.controller = reopened

        let reopenedInitial = reopened.statusSnapshot()
        XCTAssertEqual(reopenedInitial.loggingSummary, expectedMixedSummary, "Reopened controller must show the exact persisted summary (\(name))")
        XCTAssertEqual(reopenedInitial.loggingIsOn, false, "Reopened controller must still offer Apply (\(name))")

        // 4. Next ordinary whole sync (with all ring replies working) writes ONLY the actual
        //    remaining differences and updates the line to the fully confirmed settings!
        let reopenedBaseWrite = try XCTUnwrap(reopenedRadio.onWrite)
        let nextWritesLock = NSLock()
        var nextSettingWrites: [[UInt8]] = []
        reopenedRadio.onWrite = { call, r in
            let isSettingWrite = call.bytes.count == 16 && (
                ((call.bytes[0] == 0x16 || call.bytes[0] == 0x2C || call.bytes[0] == 0x36 || call.bytes[0] == 0x38) && call.bytes[1] == 0x02) ||
                (call.bytes[0] == 0x3A && call.bytes[1] == 0x03 && call.bytes[2] == 0x02)
            )
            if isSettingWrite {
                nextWritesLock.withLock { nextSettingWrites.append(call.bytes) }
            }
            return reopenedBaseWrite(call, r)
        }

        _ = reopened.startSync(timeZone: zone)
        await reopened.waitForIdle()

        let writes = nextWritesLock.withLock { nextSettingWrites }
        let expectedWriteCount = (expectedNextSyncWritesHR15 ? 1 : 0) + (expectedNextSyncWritesStressOff ? 1 : 0)
        XCTAssertEqual(writes.count, expectedWriteCount, "Next sync must write only actual differences (\(name)), got \(writes)")
        XCTAssertEqual(
            writes.contains { $0[0] == 0x16 && $0[1] == 0x02 && $0[2] == 0x01 && $0[3] == 15 },
            expectedNextSyncWritesHR15
        )
        XCTAssertEqual(
            writes.contains { $0[0] == 0x36 && $0[1] == 0x02 && $0[2] == 0x00 },
            expectedNextSyncWritesStressOff
        )

        let afterNext = reopened.statusSnapshot()
        XCTAssertEqual(afterNext.loggingIsOn, true)
        XCTAssertEqual(afterNext.loggingSummary, expectedFinalSummary)
    }

    func testApplyMixedRefusalWithMidSyncEditShowsConfirmedAndNotConfirmedAndPersistsAcrossReopen() async throws {
        // When the ring explicitly reads back Stress on after refusing Stress off, `SyncResult.settingsInWords`
        // reports the observed value ("Stress on") while `loggingIsOn` stays false so Apply remains offered.
        try await verifyMixedApplyOvernightLoggingSummary(
            name: "refusal-mid-edit",
            fault: .refuseStressWrite,
            editIntervalTo15MidSync: true,
            expectedMixedSummary: "Heart rate every 5 min · SpO2 off · Stress on · HRV on · Temperature on",
            expectedNextSyncWritesHR15: true,
            expectedNextSyncWritesStressOff: true,
            expectedFinalSummary: "Heart rate every 15 min · SpO2 off · Stress off · HRV on · Temperature on"
        )
    }

    func testApplyLostStressReadBackWithMidSyncEditShowsNotConfirmedAndNextSyncWritesOnlyHR15() async throws {
        // Lost read-back after Stress write populates `SyncResult.settingsUnconfirmed`, so
        // `SyncResult.settingsInWords` shows "Stress not confirmed".
        try await verifyMixedApplyOvernightLoggingSummary(
            name: "lost-readback-mid-edit",
            fault: .dropStressReadBack,
            editIntervalTo15MidSync: true,
            expectedMixedSummary: "Heart rate every 5 min · SpO2 off · Stress not confirmed · HRV on · Temperature on",
            expectedNextSyncWritesHR15: true,
            expectedNextSyncWritesStressOff: false,
            expectedFinalSummary: "Heart rate every 15 min · SpO2 off · Stress off · HRV on · Temperature on"
        )
    }

    func testApplyMissingInitialStressReadWithMidSyncEditShowsNotConfirmedAndNextSyncWritesHR15AndStressOff() async throws {
        // When the initial Stress read fails, Stress is neither reported nor written, so
        // `SyncResult.settingsInWords` lists the four settings actually read while `loggingIsOn` stays false.
        try await verifyMixedApplyOvernightLoggingSummary(
            name: "missing-initial-read-mid-edit",
            fault: .dropInitialStressRead,
            editIntervalTo15MidSync: true,
            expectedMixedSummary: "Heart rate every 5 min · SpO2 off · HRV on · Temperature on",
            expectedNextSyncWritesHR15: true,
            expectedNextSyncWritesStressOff: true,
            expectedFinalSummary: "Heart rate every 15 min · SpO2 off · Stress off · HRV on · Temperature on"
        )
    }

    func testApplyWithoutMidSyncEditAndLostReadBackShowsNotConfirmedInsteadOfPreWriteValue() async throws {
        try await verifyMixedApplyOvernightLoggingSummary(
            name: "lost-readback-no-edit",
            fault: .dropStressReadBack,
            editIntervalTo15MidSync: false,
            expectedMixedSummary: "Heart rate every 5 min · SpO2 off · Stress not confirmed · HRV on · Temperature on",
            expectedNextSyncWritesHR15: false,
            expectedNextSyncWritesStressOff: false,
            expectedFinalSummary: "Heart rate every 5 min · SpO2 off · Stress off · HRV on · Temperature on"
        )
    }

    func testMidSyncChoiceDuringConfirmedReadOnlySyncIsNotMarkedConfirmed() async throws {
        // `SettingsKnown.take(result.settings, for: loggingSent, wanted: desired)`: when the user
        // picks HR 15 min during an ordinary read-only sync whose started profile (HR 30 min) is
        // fully confirmed by the ring, the newer 15 min choice MUST NOT be shown as confirmed.
        let subDir = tempDir.appendingPathComponent("mid-sync-readonly-wanted", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let dbPath = subDir.appendingPathComponent("ring.db").path
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0xFF, 0x00, 0xFF, 0x00, 0xFF]))
        let peripheralID = UUID()
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let fixedInstant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T14:30:00Z"))

        let fake = FakeRing(today: day)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-wanted")
        wireFakeRing(fake, radio: radio, peripheralID: peripheralID, address: address)

        let fastTimeouts = SyncTimeouts(
            connect: .seconds(2),
            discovery: .seconds(2),
            firstReply: .milliseconds(250),
            stall: .milliseconds(200),
            request: .milliseconds(250),
            bigDataRequest: .seconds(2),
            optionalReply: .milliseconds(50),
            endMarkerGrace: .milliseconds(50),
            bigDataFrameGap: .milliseconds(50),
            settle: .milliseconds(20)
        )
        let controller = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: fastTimeouts,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { fixedInstant }
        )
        radio.controller = controller

        // 1. Baseline sync confirms 30 min.
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        _ = controller.chooseRing(peripheralID: peripheralID, confirmed: false, timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().loggingIsOn, true)

        // 2. Start a read-only sync (30 min confirmed -> writeProfile == nil). While settings are
        //    being read, change HR interval to 15 min. The ring confirms all 5 settings at 30 min.
        let baseWrite = try XCTUnwrap(radio.onWrite)
        let editLock = NSLock()
        var editedMidSync = false
        radio.onWrite = { [weak controller] call, r in
            let isHRRead = call.bytes.count == 16 && call.bytes[0] == 0x16 && call.bytes[1] == 0x01
            if isHRRead {
                let shouldEdit = editLock.withLock { () -> Bool in
                    if editedMidSync { return false }
                    editedMidSync = true
                    return true
                }
                if shouldEdit {
                    _ = controller?.setLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: nil, stressEnabled: nil)
                }
            }
            return baseWrite(call, r)
        }

        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertTrue(editLock.withLock { editedMidSync })

        let afterReadOnly = controller.statusSnapshot()
        XCTAssertEqual(afterReadOnly.loggingPrefs.hrIntervalMinutes, 15)
        XCTAssertEqual(
            afterReadOnly.loggingIsOn,
            false,
            "Choice made during a read-only sync must NOT be marked confirmed (`SettingsKnown.take` with `wanted`)"
        )
        XCTAssertEqual(
            afterReadOnly.loggingSummary,
            "Heart rate every 30 min · SpO2 on · Stress on · HRV on · Temperature on"
        )

        // 3. Next whole sync writes HR 15 min and confirms it.
        radio.onWrite = baseWrite
        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        let afterNext = controller.statusSnapshot()
        XCTAssertEqual(afterNext.loggingIsOn, true)
        XCTAssertEqual(
            afterNext.loggingSummary,
            "Heart rate every 15 min · SpO2 on · Stress on · HRV on · Temperature on"
        )
    }

    // MARK: - Part 4a Leftovers (#1, #2, #12, #269)

    func testSupersededRuntimeConfigureReturnsSupersededAndLeavesNewerControllerActive() throws {
        // Leftover #1: if configure #2 lands while configure #1 is creating its controller,
        // configure #1 must fail with code "superseded" and must NOT replace configure #2's active controller.
        let dir1 = tempDir.appendingPathComponent("cfg-1", isDirectory: true)
        let dir2 = tempDir.appendingPathComponent("cfg-2", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let radio1 = MockAndroidRadio(phoneBindingTag: "phone-1")
        let radio2 = MockAndroidRadio(phoneBindingTag: "phone-2")
        var secondResultJSON: String = ""

        let firstResultJSON = AndroidSyncRuntime.configureInternal(
            storageDir: dir1.path,
            dbPath: dir1.appendingPathComponent("ring.db").path,
            timeZoneID: "America/Chicago",
            radio: radio1,
            onStateChanged: nil,
            beforeInstall: {
                secondResultJSON = AndroidSyncRuntime.configure(
                    storageDir: dir2.path,
                    dbPath: dir2.appendingPathComponent("ring.db").path,
                    timeZoneID: "America/Chicago",
                    radio: radio2,
                    onStateChanged: nil
                )
            }
        )

        let firstEnv = try JSONDecoder().decode(EngineEnvelope<SyncStatusSnapshot>.self, from: Data(firstResultJSON.utf8))
        let secondEnv = try JSONDecoder().decode(EngineEnvelope<SyncStatusSnapshot>.self, from: Data(secondResultJSON.utf8))
        XCTAssertFalse(firstEnv.ok, "Superseded configure must return ok=false")
        XCTAssertEqual(firstEnv.error?.code, "superseded")
        XCTAssertTrue(secondEnv.ok, "Newer configure must succeed")
        XCTAssertNotNil(AndroidSyncRuntime.activeControllerFor(storageDir: dir2.path))
        XCTAssertNil(AndroidSyncRuntime.activeControllerFor(storageDir: dir1.path))
    }

    func testShowStoredSoFarDoesNotExposeNewerStepsReadAtWhenNotHoldingSnapshot() async throws {
        // Leftover #2: calling showStoredSoFar(stepsReadAt:) when no WAL snapshot is held must
        // return false and must NOT expose the newer stepsReadAt to subsequent Today/Trends reads.
        let dbPath = tempDir.appendingPathComponent("leftover2-steps-read.db").path
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let now = Date(timeIntervalSince1970: 1_794_848_400)
        let store = try AndroidRingStore(dbPath: dbPath)

        let advanced = await store.showStoredSoFar(stepsReadAt: now)
        XCTAssertFalse(advanced)
        let todayData = try await store.readTodayData(
            requestedDay: nil,
            now: now,
            timeZone: zone,
            batterySince: nil,
            ownSleepNeed: nil
        )
        XCTAssertNil(todayData.inFlightStepsReadAt,
                     "Failed/idle showStoredSoFar must never expose inFlightStepsReadAt")
        let trendsData = try await store.readTrendsData(
            now: now,
            timeZone: zone,
            batterySince: nil
        )
        XCTAssertNil(trendsData.inFlightStepsReadAt,
                     "Failed/idle showStoredSoFar must never expose inFlightStepsReadAt on Trends")
    }

    func testReadOnlySyncWithRingChangeAndMidSyncPhoneEditUpdatesLoggingSummaryAndSurvivesReopen() async throws {
        // Leftover #12: Starting from 30 min + SpO2 on (confirmed), ring independently returns SpO2 off
        // during a read-only sync while the phone saves 15 min mid-sync. Summary must update to show
        // "SpO2 off" (not keep stale "SpO2 on"), survive reopen with Apply offered, and next sync writes
        // 15 min and SpO2 on.
        let subDir = tempDir.appendingPathComponent("leftover12", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let zone = try XCTUnwrap(EngineBridge.resolveTimeZone("America/Chicago"))
        let dbPath = subDir.appendingPathComponent("ring.db").path
        let today = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T14:30:00Z"))
        let address = try XCTUnwrap(RingAddress(bytes: [0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF]))
        let pinID = UUID()

        let fake = FakeRing(today: today)
        let radio = MockAndroidRadio(phoneBindingTag: "phone-l12")
        wireFakeRing(fake, radio: radio, peripheralID: pinID, address: address, name: "R09 L12")

        let fastTimeouts = SyncTimeouts(
            connect: .seconds(2),
            discovery: .seconds(2),
            firstReply: .milliseconds(250),
            stall: .milliseconds(200),
            request: .milliseconds(250),
            bigDataRequest: .seconds(2),
            optionalReply: .milliseconds(50),
            endMarkerGrace: .milliseconds(50),
            bigDataFrameGap: .milliseconds(50),
            settle: .milliseconds(20)
        )
        let controller = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: radio,
            timeouts: fastTimeouts,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { now }
        )
        radio.controller = controller

        // 1. Baseline sync confirms 30 min, SpO2 on, Stress on, HRV on, Temp on.
        _ = controller.startSearch(timeZone: zone)
        await controller.waitForIdle()
        _ = controller.chooseRing(peripheralID: pinID, confirmed: false, timeZone: zone)
        await controller.waitForIdle()
        XCTAssertEqual(controller.statusSnapshot().loggingIsOn, true)
        XCTAssertEqual(
            controller.statusSnapshot().loggingSummary,
            "Heart rate every 30 min · SpO2 on · Stress on · HRV on · Temperature on"
        )

        // 2. Simulate an independent change on the ring: SpO2 read returns off, while the phone
        //    saves HR 15 min mid-sync during an otherwise read-only sync.
        let baseWrite = try XCTUnwrap(radio.onWrite)
        let editLock = NSLock()
        var editedMidSync = false
        radio.onWrite = { [weak controller] call, r in
            let isSpo2Read = call.bytes.count == 16 && call.bytes[0] == 0x2C && call.bytes[1] == 0x01
            if isSpo2Read {
                let shouldEdit = editLock.withLock { () -> Bool in
                    if editedMidSync { return false }
                    editedMidSync = true
                    return true
                }
                if shouldEdit {
                    _ = controller?.setLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: nil, stressEnabled: nil)
                }
                // Return SpO2 off directly from the ring!
                DispatchQueue.global().async {
                    r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                    r.emitPacket(
                        connGen: call.connGen,
                        channel: .uart,
                        bytes: SyntheticRing.settingsRead(.spo2(enabled: false))
                    )
                }
                return nil
            }
            return baseWrite(call, r)
        }

        _ = controller.startSync(timeZone: zone)
        await controller.waitForIdle()
        XCTAssertTrue(editLock.withLock { editedMidSync })

        let expectedObserved = "Heart rate every 30 min · SpO2 off · Stress on · HRV on · Temperature on"
        let afterReadOnly = controller.statusSnapshot()
        XCTAssertEqual(afterReadOnly.loggingSummary, expectedObserved,
                       "Read-only sync seeing SpO2 off with simultaneous phone edit must not keep stale SpO2 on")
        XCTAssertEqual(afterReadOnly.loggingIsOn, false, "Apply must remain offered for the 15 min + SpO2 on prefs")

        // 3. Reopen controller on same storage: observed summary and pending Apply must persist.
        let fakeAfterRingChange = FakeRing(today: today)
        let reopenedRadio = MockAndroidRadio(phoneBindingTag: "phone-l12")
        wireFakeRing(fakeAfterRingChange, radio: reopenedRadio, peripheralID: pinID, address: address, name: "R09 L12")
        let reopened = try AndroidSyncController(
            storageDir: subDir.path,
            dbPath: dbPath,
            timeZone: zone,
            radio: reopenedRadio,
            timeouts: fastTimeouts,
            searchDuration: .milliseconds(80),
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(40),
            now: { now.addingTimeInterval(60) }
        )
        reopenedRadio.controller = reopened
        XCTAssertEqual(reopened.statusSnapshot().loggingSummary, expectedObserved)
        XCTAssertEqual(reopened.statusSnapshot().loggingIsOn, false)

        // 4. Next sync writes HR 15 (and SpO2 on when ring reports SpO2 off on initial read) and confirms both.
        let reopenedBase = try XCTUnwrap(reopenedRadio.onWrite)
        let writesLock = NSLock()
        var nextWrites: [[UInt8]] = []
        var spo2WriteSeen = false
        reopenedRadio.onWrite = { call, r in
            let isSpo2Read = call.bytes.count == 16 && call.bytes[0] == 0x2C && call.bytes[1] == 0x01
            let isSpo2Write = call.bytes.count == 16 && call.bytes[0] == 0x2C && call.bytes[1] == 0x02
            if isSpo2Write {
                writesLock.withLock {
                    spo2WriteSeen = true
                    nextWrites.append(call.bytes)
                }
                return reopenedBase(call, r)
            }
            if isSpo2Read && !writesLock.withLock({ spo2WriteSeen }) {
                DispatchQueue.global().async {
                    r.emit(.writeCompleted(connGen: call.connGen, opID: call.opID, error: nil))
                    r.emitPacket(
                        connGen: call.connGen,
                        channel: .uart,
                        bytes: SyntheticRing.settingsRead(.spo2(enabled: false))
                    )
                }
                return nil
            }
            if call.bytes.count == 16 && (call.bytes[0] == 0x16 || call.bytes[0] == 0x36) && call.bytes[1] == 0x02 {
                writesLock.withLock { nextWrites.append(call.bytes) }
            }
            return reopenedBase(call, r)
        }
        _ = reopened.startSync(timeZone: zone)
        await reopened.waitForIdle()
        let captured = writesLock.withLock { nextWrites }
        XCTAssertEqual(captured.count, 2, "Next sync must write HR 15 and SpO2 on, got \(captured)")
        XCTAssertTrue(captured.contains { $0[0] == 0x16 && $0[1] == 0x02 && $0[2] == 0x01 && $0[3] == 15 })
        XCTAssertTrue(captured.contains { $0[0] == 0x2C && $0[1] == 0x02 && $0[2] == 0x01 })
        XCTAssertEqual(
            reopened.statusSnapshot().loggingSummary,
            "Heart rate every 15 min · SpO2 on · Stress on · HRV on · Temperature on"
        )
        XCTAssertEqual(reopened.statusSnapshot().loggingIsOn, true)
    }

    func testAndroidRingLinkDrainTimeoutAndCancelBeforeDisconnectKeepClockUncertainAndMidnightReceiptStaysYesterday() async throws {
        // Issue #269 points 1, 2, 3 + Codex write-cancel marker check.
        let subDir = tempDir.appendingPathComponent("issue269", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let pinID = UUID()
        let radio = MockAndroidRadio(
            phoneBindingTag: "phone-269",
            heldDevices: [RadioHeldDevice(peripheralID: pinID, name: "R09 269", isConnected: true, isBonded: true)]
        )
        radio.onConnect = { connGen, _, _, r in
            DispatchQueue.global().async { r.emit(.connected(connGen: connGen)) }
            return nil
        }
        radio.onDiscover = { connGen, _, r in
            DispatchQueue.global().async { r.emit(.discovered(connGen: connGen)) }
            return nil
        }
        radio.onDisconnect = { _, _ in
            // Never deliver onDisconnected -> forces disconnectTimeout to fire.
        }
        let store = try AndroidStateStore(storageDir: subDir.path)
        try store.savePinnedRing(RingPin(address: nil, peripheralID: pinID), phoneBindingTag: "phone-269", ringName: "R09 269")
        let link = AndroidRingLink(
            radio: radio,
            pinStore: store.makePinStore { "phone-269" },
            systemHoldDelay: .zero,
            bondedScanWindow: .milliseconds(10),
            writeTimeout: .milliseconds(200),
            readyTimeout: .milliseconds(200),
            disconnectTimeout: .milliseconds(60)
        )
        radio.link = link

        try await link.connect(timeout: .seconds(2))
        try await link.discover(timeout: .seconds(2))
        let firstConnGen = try XCTUnwrap(radio.connectCalls.last?.0)

        // #269 point 2: packet with Kotlin receipt time 23:59:59 UTC-06 keeps 23:59:59 even when
        // link's arrivalClock has already rolled past midnight to 00:00:01!
        let beforeMidnightMs: Int64 = 1_794_895_199_900 // 2026-11-16T23:59:59.900-06:00 (2026-11-17T05:59:59.900Z)
        let afterMidnightWall = WallSecond(instant: Date(timeIntervalSince1970: 1_794_895_201), secondsFromGMT: -21_600)!
        link.stampArrivals { PhoneTime(wall: afterMidnightWall, offsetSeconds: -21_600) }
        let samplePkt = SyntheticRing.battery(BatteryStatus(percent: 80, charging: false))
        link.handlePacket(
            connGen: firstConnGen,
            channel: .uart,
            bytes: samplePkt,
            receivedAtUnixMs: beforeMidnightMs,
            utcOffsetSeconds: -21_600
        )
        let arrivalRaw = try await link.nextArrival(timeout: .seconds(1))
        let arrival = try XCTUnwrap(arrivalRaw)
        XCTAssertEqual(arrival.at?.wall.iso, "2026-11-16T23:59:59",
                       "#269 point 2: packet received at 23:59:59 must keep pre-midnight receipt timestamp")
        XCTAssertEqual(arrival.at?.offsetSeconds, -21_600)

        // #269 point 1: timed-out disconnectAndDrainResult() must report completed == false.
        let timedOutDrain = await link.disconnectAndDrainResult()
        XCTAssertFalse(timedOutDrain.completed, "#269 point 1: timed-out drain must report completed=false")

        // #269 point 3: cancelConnectionNow() before disconnectAndDrainResult() marks completed == false.
        radio.onDisconnect = { gen, r in
            r.emit(.disconnected(connGen: gen, reason: nil))
        }
        try await link.connect(timeout: .seconds(2))
        try await link.discover(timeout: .seconds(2))
        link.cancelConnectionNow()
        let abortedDrain = await link.disconnectAndDrainResult()
        XCTAssertFalse(abortedDrain.completed, "#269 point 3: cancelConnectionNow before drain must report completed=false")

        // Write-cancel safety: cancelling a clock write task must NOT wake a second caller's `onlyIf`
        // before the radio callback completes.
        try await link.connect(timeout: .seconds(2))
        try await link.discover(timeout: .seconds(2))
        let thirdConnGen = try XCTUnwrap(radio.connectCalls.last?.0)
        final class LockedFlag<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var value: T
            init(_ value: T) { self.value = value }
            func get() -> T { lock.withLock { value } }
            func set(_ newValue: T) { lock.withLock { value = newValue } }
        }
        let firstOpID = LockedFlag<Int64?>(nil)
        radio.onWrite = { call, _ in
            firstOpID.set(call.opID)
            return nil // Hold callback until released manually
        }
        let clockCmd = RingCommand.setTime(afterMidnightWall, language: .english)
        let guarded = try PacketGuard.prepare(
            clockCmd,
            context: GuardContext(buildMode: .owner, markerMode: .owner, hostNow: afterMidnightWall, historyPulled: true)
        )
        let t1 = Task { try await link.write(guarded, onlyIf: { true }) }
        let waitDeadline = Date().addingTimeInterval(2)
        while Date() < waitDeadline && firstOpID.get() == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let capturedOpID = try XCTUnwrap(firstOpID.get())
        t1.cancel()
        _ = try? await t1.value

        // Immediately start a second write: its `onlyIf` must wait until the first write's callback finishes!
        let secondOnlyIfCalled = LockedFlag(false)
        let batGuarded = try PacketGuard.prepare(
            .battery,
            context: GuardContext(buildMode: .owner, markerMode: .owner, hostNow: afterMidnightWall, historyPulled: true)
        )
        let t2 = Task {
            try await link.write(batGuarded, onlyIf: {
                secondOnlyIfCalled.set(true)
                return false
            })
        }
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertFalse(secondOnlyIfCalled.get(),
                       "Cancelling first write task must not wake a second write's onlyIf before radio completion")
        // Deliver write 1 completion -> now write 2's onlyIf runs!
        link.handleEvent(.writeCompleted(connGen: thirdConnGen, opID: capturedOpID, error: nil))
        _ = try await t2.value
        XCTAssertTrue(secondOnlyIfCalled.get())
        await link.disconnect()
    }
    #endif
}
