import Dispatch
import Foundation
import RingGuard
import RingProtocol
import RingSync
import RingTime

/// Android `RingLink` implementation that drives Kotlin's radio-only BLE layer through
/// `AndroidRadioTransport` while keeping all R3 matching, `GuardedWrite` `onlyIf` checks,
/// single-operation serialization, timeouts, late-callback filtering, and notification arrival
/// stamping in Swift.
///
/// Reuses `LinkWaits`, `OneShot`, `LinkTarget`, `SystemHold`, `PinnedSearch`, `ConnectRoute`,
/// `RingPin`, `RingCandidate`, and `RingAdvertisement` directly from `ios/RingKit/Sources/RingSync`.
public final class AndroidRingLink: RingLink, @unchecked Sendable {
    public static let unexpectedBondingMessage =
        "Android started Bluetooth bonding on its own; Raavu stopped to avoid pairing unexpectedly."
    public static let scanThrottledPrefix = "scan_throttled:"
    public static let phoneIdentityUnavailablePrefix = "phone_identity_unavailable:"
    public static let defaultPhoneIdentityUnavailableMessage =
        "Phone ring identity key is temporarily unavailable. Try again later."

    /// Weak box so nested timer closures never trigger Swift's implicit-strong-capture warning.
    private final class WeakBox<T: AnyObject>: @unchecked Sendable {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    /// Cancellable queue-confined backup timer for an in-flight write. Empties its closure on
    /// cancellation so Dispatch never retains anything until the deadline.
    private final class WriteTimer: @unchecked Sendable {
        private var body: (() -> Void)?
        private var workItem: DispatchWorkItem?

        init(queue: DispatchQueue, after duration: Duration, body: @escaping () -> Void) {
            self.body = body
            let item = DispatchWorkItem { [weak self] in
                guard let self, let action = self.body else { return }
                self.body = nil
                self.workItem = nil
                action()
            }
            self.workItem = item
            queue.asyncAfter(deadline: DispatchTime.now() + LinkWaits.interval(duration), execute: item)
        }

        func cancel() {
            body = nil
            workItem?.cancel()
            workItem = nil
        }
    }

    private struct InFlightWrite {
        let opID: Int64
        var waitsForCallback: Bool
        let expectedV2Type: UInt8?
        var v2HeaderScratch: [UInt8] = []
        var receivedMatchingV2Reply: Bool = false
        var timer: WriteTimer?

        /// True ONLY for a V2 write (`expectedV2Type != nil`) that has already received a matching
        /// V2 header. Never true for `.setTime` (which always keeps write errors as errors) or
        /// non-`.setTime` UART writes (which return as soon as Android accepts them).
        var completedByMatchingReply: Bool {
            expectedV2Type != nil && receivedMatchingV2Reply
        }

        mutating func recordV2Packet(_ bytes: [UInt8]) {
            guard let expectedType = expectedV2Type, !receivedMatchingV2Reply, !bytes.isEmpty else { return }
            v2HeaderScratch.append(contentsOf: bytes)
            while !v2HeaderScratch.isEmpty {
                if v2HeaderScratch[0] != BigDataFrame.marker {
                    if let idx = v2HeaderScratch.firstIndex(of: BigDataFrame.marker) {
                        v2HeaderScratch.removeFirst(idx)
                    } else {
                        v2HeaderScratch.removeAll()
                        return
                    }
                }
                guard v2HeaderScratch.count >= BigDataFrame.headerLength else { return }
                if v2HeaderScratch[1] == expectedType {
                    receivedMatchingV2Reply = true
                    v2HeaderScratch.removeAll()
                    return
                }
                v2HeaderScratch.removeFirst()
            }
        }
    }

    private let radio: any AndroidRadioTransport
    private let pinStore: any RingPinStore
    private let saveLearnedPin: (@Sendable (RingPin) throws -> Void)?
    private let queue: DispatchQueue
    private let waits: LinkWaits

    // Leaf lock for synchronous receipt-time stamping inside `handlePacket` (before `queue.async`).
    private let clockLock = NSLock()
    private var _arrivalClock: (@Sendable () -> PhoneTime)?

    // State below is accessed ONLY on `queue`.
    private var target = LinkTarget()
    private var nextScanID: Int64 = 0
    private var nextConnGen: Int64 = 0
    private var nextOpID: Int64 = 0
    private var activeScanID: Int64?
    private var activeConnGen: Int64?
    private var isConnected = false
    private var isDiscovered = false
    private var activeWrite: InFlightWrite?
    private var preWriteGuard: (@Sendable (GuardedWrite) -> String?)?
    private var candidates: [UUID: RingCandidate] = [:]
    private var scanningForPin: RingPin?
    private var scanOnlyMode = false
    private var bondedScanFoundPin: RingPin?
    private var sawContradiction = false
    private var search: PinnedSearch?
    private var reachedPinnedRing = false
    private var abortedWithoutDrain = false
    private var events: [RingArrival] = []
    private var _systemHoldDelay: Duration
    private var _bondedScanWindow: Duration
    private var _writeTimeout: Duration
    private var _readyTimeout: Duration
    private var _disconnectTimeout: Duration
    private var pendingConnectTimeoutMs: Int64 = 45_000

    public var systemHoldDelay: Duration {
        get { waits.sync { _systemHoldDelay } }
        set { waits.sync { _systemHoldDelay = newValue } }
    }

    public var pinnedRing: RingPin? { pinStore.load() }

    public init(
        radio: any AndroidRadioTransport,
        pinStore: any RingPinStore,
        queue: DispatchQueue = DispatchQueue(label: "raavu.android.ringlink"),
        systemHoldDelay: Duration = .seconds(5),
        bondedScanWindow: Duration = .seconds(3),
        writeTimeout: Duration = .seconds(10),
        readyTimeout: Duration = .seconds(5),
        disconnectTimeout: Duration = .seconds(5),
        saveLearnedPin: (@Sendable (RingPin) throws -> Void)? = nil
    ) {
        self.radio = radio
        self.pinStore = pinStore
        self.saveLearnedPin = saveLearnedPin
        self.queue = queue
        self.waits = LinkWaits(queue: queue)
        self._systemHoldDelay = systemHoldDelay
        self._bondedScanWindow = bondedScanWindow
        self._writeTimeout = writeTimeout
        self._readyTimeout = readyTimeout
        self._disconnectTimeout = disconnectTimeout
    }

    /// Optional hook evaluated synchronously on `queue` immediately AFTER `onlyIf` returns true
    /// and BEFORE bytes leave Swift for `radio.write`. Returning a non-nil fixed error code blocks
    /// the write without sending any bytes (used by `AndroidRingStore` when persisting the clock's
    /// `.sending` mark fails).
    public func setPreWriteGuard(_ guardFn: (@Sendable (GuardedWrite) -> String?)?) {
        waits.sync { preWriteGuard = guardFn }
    }

    // MARK: - Bluetooth status helpers (read nothing from any ring)

    public var bluetoothNotAllowed: Bool {
        !radio.queryState().permissionsGranted
    }

    public var bluetoothIsPoweredOn: Bool? {
        let state = radio.queryState()
        guard state.bluetoothSupported else { return false }
        return state.bluetoothOn
    }

    public var pinnedRingIsPairedToThisPhone: Bool? {
        guard let pin = pinStore.load(), let pinID = pin.peripheralID else { return false }
        let state = radio.queryState()
        guard state.bluetoothSupported, state.permissionsGranted, state.bluetoothOn else { return false }
        return waits.sync { () -> Bool? in
            if isConnected && target.id == pinID { return nil }
            return state.heldDevices.contains { $0.peripheralID == pinID && ($0.isConnected || $0.isBonded) }
        }
    }

    // MARK: - Search for candidates (Choose my ring)

    /// Scans for rings advertising service `FEE7` for `duration`, merges with rings currently
    /// connected or bonded in Android's settings (`RingCandidate.paired` + `RingCandidate.merged`),
    /// and returns them without connecting to any device.
    public func scanForCandidates(duration: Duration = .seconds(8)) async throws -> [RingCandidate] {
        let state = radio.queryState()
        try Self.validateRadioReady(state)

        let scanID: Int64 = waits.sync {
            self.nextScanID += 1
            return self.nextScanID
        }
        try await waits.perform(timeout: duration, onTimeout: .success(())) { (shot: OneShot<Void>) in
            self.candidates.removeAll()
            self.scanningForPin = nil
            self.scanOnlyMode = false
            self.bondedScanFoundPin = nil
            self.sawContradiction = false
            self.stopActiveScanLocked()
            self.activeScanID = scanID

            if let error = self.radio.startScan(scanID: scanID) {
                self.activeScanID = nil
                shot.resume(.failure(Self.mapImmediateRadioError(error)))
                return
            }
            self.waits.park(shot, in: .connect)
        } cleanup: {
            self.stopActiveScanLocked()
        }

        let advertising = waits.sync { () -> [RingCandidate] in
            if self.activeScanID == scanID {
                self.stopActiveScanLocked()
            }
            return Array(self.candidates.values)
        }
        let endState = radio.queryState()
        if !endState.permissionsGranted { throw RingLinkError.bluetoothNotAllowed }
        if !endState.bluetoothOn { throw RingLinkError.bluetoothUnavailable("Bluetooth is off") }

        let held = endState.heldDevices
            .filter { $0.isConnected || $0.isBonded }
            .map { HeldPeripheral(id: $0.peripheralID, name: $0.name) }
        let paired = RingCandidate.paired(
            held: held,
            advertising: advertising,
            pinID: pinStore.load()?.peripheralID
        )
        return RingCandidate.merged(advertising: advertising, paired: paired)
    }

    // MARK: - RingLink

    public func connect(timeout: Duration) async throws {
        waits.sync {
            reachedPinnedRing = false
            search = nil
            sawContradiction = false
            bondedScanFoundPin = nil
            scanOnlyMode = false
        }
        guard let pin = pinStore.load() else { throw RingLinkError.noPinnedRing }
        let state = radio.queryState()
        try Self.validateRadioReady(state)

        // Reuse an already-open connection to this exact pinned ring (e.g. RingTryout -> first sync).
        let alreadyOpen: Bool = waits.sync {
            if isConnected, target.id == pin.peripheralID, activeConnGen != nil {
                reachedPinnedRing = true
                return true
            }
            return false
        }
        if alreadyOpen { return }

        // SystemHold checks actively connected devices (not merely bonded-in-a-drawer devices).
        let connectedHeld = state.heldDevices
            .filter(\.isConnected)
            .map { HeldPeripheral(id: $0.peripheralID, name: $0.name) }
        let hold = SystemHold.classify(pinID: pin.peripheralID, held: connectedHeld)

        // Route 1: the chosen ring is already connected in Android's settings.
        if case .pinned(let id) = hold {
            try await connectDirect(peripheralID: id, pin: pin, timeout: timeout)
            return
        }

        // Check if the chosen ring is bonded in Android's settings (matched strictly by peripheralID, never by name).
        let bondedMatch: RadioHeldDevice? = pin.peripheralID.flatMap { pinID in
            state.heldDevices.first { $0.isBonded && $0.peripheralID == pinID }
        }

        if let bondedMatch {
            // Route 2 (bonded ring): run a short scan-only window FIRST with its OWN separate time
            // limit (`min(timeout, _bondedScanWindow)`).
            // - If sighted and confirmed, stop the scan timer immediately and connect with the full
            //   connection `timeout`.
            // - If the bonded peripheralID advertises a CONTRADICTING ring address (or a lookalike
            //   advertises the saved address without the pinned ring appearing), refuse direct
            //   fallback and throw `.ringNotRecognised` (Promise R3).
            // - If silent (normal for a bonded ring) or scan-throttled, proceed to `connectDirect`
            //   with the full `timeout`.
            let scanBudget = min(timeout, _bondedScanWindow)
            let scanOutcome = try await scanBrieflyForBondedRing(pin: pin, timeout: scanBudget)
            switch scanOutcome {
            case .matched(let confirmedPin):
                if confirmedPin != pin {
                    try persistLearnedPin(confirmedPin)
                }
                try await connectDirect(peripheralID: bondedMatch.peripheralID, pin: confirmedPin, timeout: timeout)
                return
            case .contradicted, .lookalike:
                throw RingLinkError.ringNotRecognised
            case .silent, .throttled:
                try await connectDirect(peripheralID: bondedMatch.peripheralID, pin: pin, timeout: timeout)
                return
            }
        }

        // Route 3: standard scan using PinnedSearch (R3 sighting check).
        try await scanAndConnect(pin: pin, hold: hold, timeout: timeout)
    }

    private enum BondedScanOutcome {
        case matched(RingPin)
        case contradicted
        case lookalike
        case silent
        case throttled
    }

    private func scanBrieflyForBondedRing(pin: RingPin, timeout: Duration) async throws -> BondedScanOutcome {
        do {
            try await waits.perform(timeout: timeout, onTimeout: .success(())) { (shot: OneShot<Void>) in
                self.prepareForFreshConnectionLocked(pin: pin)
                self.scanningForPin = pin
                self.scanOnlyMode = true
                self.bondedScanFoundPin = nil
                self.sawContradiction = false
                self.search = PinnedSearch(pin: pin)
                self.nextScanID += 1
                let scanID = self.nextScanID
                self.activeScanID = scanID
                self.waits.park(shot, in: .connect)

                if let error = self.radio.startScan(scanID: scanID) {
                    self.activeScanID = nil
                    self.scanningForPin = nil
                    self.scanOnlyMode = false
                    self.waits.release(shot)
                    shot.resume(.failure(Self.mapImmediateRadioError(error)))
                }
            } cleanup: {
                self.stopActiveScanLocked()
                self.scanningForPin = nil
                self.scanOnlyMode = false
            }
        } catch let err as RingLinkError {
            if case .bluetoothUnavailable(let why) = err, why.hasPrefix(Self.scanThrottledPrefix) {
                return .throttled
            }
            if err == .ringNotRecognised {
                return .contradicted
            }
            throw err
        }

        return waits.sync {
            self.stopActiveScanLocked()
            self.scanningForPin = nil
            self.scanOnlyMode = false
            if self.sawContradiction {
                return .contradicted
            }
            if let found = self.bondedScanFoundPin {
                return .matched(found)
            }
            if self.search?.sawLookalike == true {
                return .lookalike
            }
            return .silent
        }
    }

    private func connectDirect(peripheralID: UUID, pin: RingPin, timeout: Duration) async throws {
        let timeoutMs = Self.durationMillis(timeout)
        try await waits.perform(timeout: timeout, onTimeout: .failure(RingLinkError.connectTimedOut)) {
            (shot: OneShot<Void>) in
            self.prepareForFreshConnectionLocked(pin: pin)
            self.target.adopt(peripheralID)
            self.nextConnGen += 1
            let gen = self.nextConnGen
            self.activeConnGen = gen
            self.waits.park(shot, in: .connect)

            if let error = self.radio.connect(connGen: gen, peripheralID: peripheralID, timeoutMs: timeoutMs) {
                self.activeConnGen = nil
                self.waits.release(shot)
                shot.resume(.failure(Self.mapImmediateRadioError(error)))
            }
        } cleanup: {
            self.abortPendingConnectLocked()
        }
    }

    private func scanAndConnect(
        pin: RingPin,
        hold: SystemHold,
        timeout: Duration
    ) async throws {
        let notFound = hold.notFoundError
        let connectTimeoutMs = Self.durationMillis(timeout)
        do {
            try await waits.perform(timeout: timeout, onTimeout: .failure(notFound)) { (shot: OneShot<Void>) in
                self.prepareForFreshConnectionLocked(pin: pin)
                self.scanningForPin = pin
                self.scanOnlyMode = false
                self.bondedScanFoundPin = nil
                self.sawContradiction = false
                self.search = PinnedSearch(pin: pin)
                self.nextScanID += 1
                let scanID = self.nextScanID
                self.activeScanID = scanID
                self.pendingConnectTimeoutMs = connectTimeoutMs
                self.waits.park(shot, in: .connect)

                if let error = self.radio.startScan(scanID: scanID) {
                    self.activeScanID = nil
                    self.scanningForPin = nil
                    self.waits.release(shot)
                    shot.resume(.failure(Self.mapImmediateRadioError(error)))
                    return
                }
            } cleanup: {
                self.stopActiveScanLocked()
                self.scanningForPin = nil
                self.abortPendingConnectLocked()
            }
        } catch let error as RingLinkError where error == notFound {
            let finalErr: RingLinkError? = waits.sync {
                if self.sawContradiction && self.search?.foundPinned != true {
                    return .ringNotRecognised
                }
                return self.search?.timeoutError(hold: hold)
            }
            if let finalErr {
                throw finalErr
            }
            throw error
        }
    }

    public func discover(timeout: Duration) async throws {
        let timeoutMs = Self.durationMillis(timeout)
        try await waits.perform(
            timeout: timeout,
            onTimeout: .failure(RingLinkError.discoveryFailed("timed out"))
        ) { (shot: OneShot<Void>) in
            guard self.isConnected, let gen = self.activeConnGen else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            self.isDiscovered = false
            self.waits.park(shot, in: .discover)
            if let error = self.radio.discover(connGen: gen, timeoutMs: timeoutMs) {
                self.waits.release(shot)
                shot.resume(.failure(Self.mapImmediateDiscoveryError(error)))
            }
        }
    }

    /// Writes one `GuardedWrite` in the write kind it names.
    ///
    /// Order enforced per bridge contract:
    /// 1. If a prior radio write operation is still running, wait for it to finish FIRST.
    /// 2. On the link's serial queue, verify connected + discovered + idle, evaluate `check()`
    ///    (`onlyIf`), then evaluate `preWriteGuard` (suppressing `.setTime` if persisting its
    ///    `.sending` state failed) immediately before invoking Kotlin's synchronous `radio.write(...)`
    ///    with zero queue hop in between.
    public func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        // Step 1: wait for any prior write operation to finish BEFORE running `onlyIf`.
        try await waits.perform(
            timeout: _readyTimeout,
            onTimeout: .failure(RingLinkError.writeFailed("not ready"))
        ) { (shot: OneShot<Void>) in
            guard self.isConnected, self.isDiscovered, self.activeConnGen != nil else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            if self.activeWrite == nil {
                shot.resume(.success(()))
            } else {
                self.waits.park(shot, in: .ready)
            }
        }

        // Step 2: run `onlyIf` immediately before handing bytes synchronously to `radio.write`.
        final class SentFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func markSent() { lock.withLock { value = true } }
            var isSent: Bool { lock.withLock { value } }
        }
        final class OpIDBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Int64?
            func set(_ id: Int64) { lock.withLock { value = id } }
            func get() -> Int64? { lock.withLock { value } }
        }
        let sent = SentFlag()
        let startedOpID = OpIDBox()
        let timeoutMs = Self.durationMillis(_writeTimeout)
        // Give Kotlin's exact `timeoutMs` watchdog a tiny head start to retire the session and
        // report `write_timed_out` cleanly before Swift's backup timer fires.
        // Non-`.setTime` UART writes without response return as soon as Android accepts them (like
        // `CoreBluetoothLink`), while remaining tracked in `activeWrite` until their callback or
        // timeout so the next write waits before asking `onlyIf`. `.setTime` and V2 writes wait
        // for their callback.
        let swiftWriteBudget = _writeTimeout + .milliseconds(100)
        let outerSafetyBudget = swiftWriteBudget + .seconds(5)

        try await waits.perform(
            timeout: outerSafetyBudget,
            onTimeout: .failure(RingLinkError.writeFailed("write_timed_out"))
        ) { (shot: OneShot<Void>) in
            guard self.isConnected, self.isDiscovered, let gen = self.activeConnGen else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            guard self.activeWrite == nil else {
                shot.resume(.failure(RingLinkError.writeFailed("operation_in_flight")))
                return
            }
            // Last check right before bytes leave Swift; nothing runs between `check()` and `radio.write`.
            guard check() else {
                shot.resume(.success(()))
                return
            }
            if let guardCode = self.preWriteGuard?(request) {
                shot.resume(.failure(RingLinkError.writeFailed(Self.sanitizeErrorCode(guardCode, fallback: "write_failed"))))
                return
            }
            sent.markSent()
            self.nextOpID += 1
            let opID = self.nextOpID
            startedOpID.set(opID)
            let isSetTime = (request.target == .uartWrite && request.bytes.first == PacketGuard.setTime)
            let waitsForCallback = (request.writeKind == .withResponse || isSetTime)
            let expectedV2Type: UInt8? = (request.target == .v2Write && request.bytes.count >= 2) ? request.bytes[1] : nil
            let weakSelf = WeakBox(self)
            let timer = WriteTimer(queue: self.queue, after: swiftWriteBudget) {
                weakSelf.value?.handleSwiftWriteTimeoutLocked(opID: opID)
            }
            self.activeWrite = InFlightWrite(
                opID: opID,
                waitsForCallback: waitsForCallback,
                expectedV2Type: expectedV2Type,
                timer: timer
            )
            if waitsForCallback {
                self.waits.park(shot, in: .write)
            }

            if let error = self.radio.write(
                connGen: gen,
                opID: opID,
                characteristicUUID: request.target.uuidString,
                writeKind: request.writeKind,
                bytes: request.bytes,
                timeoutMs: timeoutMs
            ) {
                self.activeWrite?.timer?.cancel()
                self.activeWrite = nil
                if waitsForCallback {
                    self.waits.release(shot)
                }
                self.resume(.ready, .success(()))
                shot.resume(.failure(Self.mapImmediateWriteError(error)))
                return
            }
            if !waitsForCallback {
                shot.resume(.success(()))
            }
        } cleanup: {
            // Do not clear `activeWrite` or resume `.ready` while Android's GATT write may still
            // be in flight on the radio; only detach the cancelled waiter so a second caller
            // cannot ask `onlyIf` before the radio callback, timeout, or disconnect completes.
            if let opID = startedOpID.get(), self.activeWrite?.opID == opID {
                self.activeWrite?.waitsForCallback = false
            }
        }
        return sent.isSent
    }

    public func nextEvent(timeout: Duration) async throws -> RingLinkEvent? {
        try await nextArrival(timeout: timeout)?.event
    }

    public func stampArrivals(with phoneNow: @escaping @Sendable () -> PhoneTime) {
        clockLock.withLock { _arrivalClock = phoneNow }
    }

    private func readArrivalClock() -> PhoneTime? {
        clockLock.withLock { _arrivalClock?() }
    }

    public func nextArrival(timeout: Duration) async throws -> RingArrival? {
        try await waits.perform(timeout: timeout, onTimeout: .success(nil)) { (shot: OneShot<RingArrival?>) in
            if !self.events.isEmpty {
                shot.resume(.success(self.events.removeFirst()))
            } else {
                self.waits.park(shot, in: .event)
            }
        }
    }

    public func disconnect() async {
        _ = await disconnectAndDrainResult()
    }

    public func disconnectAndDrain() async -> [RingLinkEvent] {
        await disconnectAndDrainResult().events
    }

    public func disconnectAndDrainResult() async -> LinkDrain {
        let waitCompleted: Bool
        do {
            try await waits.perform(
                timeout: _disconnectTimeout,
                onTimeout: .failure(RingLinkError.notConnected),
                cancellable: false
            ) { (shot: OneShot<Void>) in
                self.stopActiveScanLocked()
                self.scanningForPin = nil
                self.scanOnlyMode = false
                self.isDiscovered = false
                self.activeWrite?.timer?.cancel()
                self.activeWrite = nil
                self.failWaitersForDisconnectLocked(reason: nil)

                guard let gen = self.activeConnGen else {
                    self.isConnected = false
                    shot.resume(.success(()))
                    return
                }
                self.waits.park(shot, in: .disconnect)
                self.radio.disconnect(connGen: gen)
            } cleanup: {
                // Timeout waiting for disconnect callback: drop generation so any late callback is ignored.
                self.activeConnGen = nil
                self.isConnected = false
                self.isDiscovered = false
                self.activeWrite?.timer?.cancel()
                self.activeWrite = nil
            }
            waitCompleted = true
        } catch {
            waitCompleted = false
        }

        return waits.sync {
            let drainedCleanly = waitCompleted && !self.abortedWithoutDrain
            self.abortedWithoutDrain = false
            self.activeConnGen = nil
            self.isConnected = false
            self.isDiscovered = false
            self.activeWrite?.timer?.cancel()
            self.activeWrite = nil
            defer { self.events.removeAll() }
            return LinkDrain(events: self.events.map(\.event), completed: drainedCleanly)
        }
    }

    /// Synchronous disconnect helper (e.g., when cancelling or forgetting a ring).
    /// When `disconnectAndDrainResult()` is already waiting for the connection to finish disconnecting
    /// and draining late packets (such as `0x81`), leave the in-progress disconnect untouched.
    /// If tearing down an active connection before `disconnectAndDrainResult()` ran, mark
    /// `abortedWithoutDrain = true` so `SyncEngine.closeLink` keeps any pending clock write uncertain (#269 pt 3).
    public func cancelConnectionNow() {
        waits.sync {
            stopActiveScanLocked()
            scanningForPin = nil
            scanOnlyMode = false
            if waits.isWaiting(.disconnect) {
                return
            }
            if let gen = activeConnGen {
                abortedWithoutDrain = true
                activeConnGen = nil
                radio.disconnect(connGen: gen)
            }
            isConnected = false
            isDiscovered = false
            activeWrite?.timer?.cancel()
            activeWrite = nil
            failWaitersForDisconnectLocked(reason: "cancelled")
        }
    }

    public func checkSystemHold() async -> Bool {
        guard !Task.isCancelled else { return false }
        if waits.sync({ reachedPinnedRing }) { return false }
        if _systemHoldDelay > .zero {
            do {
                try await Task.sleep(for: _systemHoldDelay)
            } catch {
                return false
            }
        }
        guard let pin = pinStore.load() else { return false }
        let state = radio.queryState()
        guard state.bluetoothSupported, state.permissionsGranted, state.bluetoothOn else { return false }
        let held = state.heldDevices
            .filter(\.isConnected)
            .map { HeldPeripheral(id: $0.peripheralID, name: $0.name) }
        let hold = SystemHold.classify(pinID: pin.peripheralID, held: held)
        return waits.sync {
            SystemHold.isProblem(reachedPinnedRing: reachedPinnedRing, now: hold)
        }
    }

    // MARK: - Incoming callbacks from Kotlin (non-blocking async enqueue onto `queue`)

    public func handleEvent(_ event: RadioEvent) {
        let receivedAt = readArrivalClock()
        queue.async {
            self.processEventLocked(event, receivedAt: receivedAt)
        }
    }

    /// Captures the arrival timestamp synchronously on receipt (before any queue delay) so
    /// packets crossing midnight keep their real arrival time (#269 point 2). When Kotlin supplies
    /// `receivedAtUnixMs >= 0` captured inside `onCharacteristicChanged` ahead of `radioExecutor`,
    /// use that exact receipt instant and UTC offset; otherwise fall back to `readArrivalClock()`.
    public func handlePacket(
        connGen: Int64,
        channel: RadioPacketChannel,
        bytes: [UInt8],
        receivedAtUnixMs: Int64 = -1,
        utcOffsetSeconds: Int = 0
    ) {
        let arrivedAt: PhoneTime?
        if receivedAtUnixMs >= 0,
           let wall = WallSecond(
               instant: Date(timeIntervalSince1970: Double(receivedAtUnixMs) / 1000.0),
               secondsFromGMT: utcOffsetSeconds
           ) {
            arrivedAt = PhoneTime(wall: wall, offsetSeconds: utcOffsetSeconds)
        } else {
            arrivedAt = readArrivalClock()
        }
        queue.async {
            guard connGen == self.activeConnGen, self.isConnected else { return }
            if channel == .v2 {
                self.activeWrite?.recordV2Packet(bytes)
            }
            let linkEvent: RingLinkEvent = (channel == .uart) ? .uart(bytes) : .bigData(bytes)
            self.deliverLocked(linkEvent, arrivedAt: arrivedAt)
        }
    }

    private func handleSwiftWriteTimeoutLocked(opID: Int64) {
        guard let current = activeWrite, current.opID == opID else { return }
        current.timer?.cancel()
        let completedByReplies = current.completedByMatchingReply
        let waited = current.waitsForCallback
        activeWrite = nil
        if let gen = activeConnGen {
            activeConnGen = nil
            isConnected = false
            isDiscovered = false
            radio.disconnect(connGen: gen)
        }
        deliverLocked(.disconnected("write_timed_out"), arrivedAt: readArrivalClock())
        resume(.ready, .failure(RingLinkError.notConnected))
        if waited {
            if completedByReplies {
                resume(.write, .success(()))
            } else {
                resume(.write, .failure(RingLinkError.writeFailed("write_timed_out")))
            }
        }
    }

    /// Validates that a live phone binding tag is present and persists a newly learned ring address
    /// before connecting or sending any command (Promise R3).
    private func persistLearnedPin(_ seen: RingPin) throws {
        let state = radio.queryState()
        guard let tag = state.phoneBindingTag, !tag.isEmpty else {
            throw RingLinkError.bluetoothUnavailable(
                "\(Self.phoneIdentityUnavailablePrefix)\(Self.defaultPhoneIdentityUnavailableMessage)"
            )
        }
        do {
            if let saveLearnedPin {
                try saveLearnedPin(seen)
            } else if let checkedStore = pinStore as? any CheckedRingPinStore {
                try checkedStore.saveChecked(seen)
            } else {
                pinStore.save(seen)
                guard pinStore.load() == seen else {
                    throw AndroidStateStoreError.ioFailed("Pin store did not persist learned address.")
                }
            }
        } catch let err as RingLinkError {
            throw err
        } catch let err as AndroidStateStoreError {
            switch err {
            case .missingPhoneBindingTag, .bindingTagMismatch:
                throw RingLinkError.bluetoothUnavailable(
                    "\(Self.phoneIdentityUnavailablePrefix)\(Self.defaultPhoneIdentityUnavailableMessage)"
                )
            case .invalidPath, .newerVersion, .corrupt, .ioFailed:
                throw RingLinkError.connectFailed("pin_save_failed")
            }
        } catch {
            throw RingLinkError.connectFailed("pin_save_failed")
        }
    }

    // MARK: - Queue-confined state machine

    private func processEventLocked(_ event: RadioEvent, receivedAt: PhoneTime?) {
        switch event {
        case .scanResult(let scanID, let peripheralID, let name, let rssi, let manufacturerData):
            guard scanID == activeScanID else { return }
            let address = manufacturerData.flatMap { RingAdvertisement.address(fromManufacturerData: $0) }
            if let pin = scanningForPin {
                // Contradiction check (Promise R3): if the device carrying our saved peripheralID
                // advertises a DIFFERENT valid ring address, stop and refuse direct fallback.
                if let expectedAddr = pin.address, let seenAddr = address,
                   peripheralID == pin.peripheralID, seenAddr != expectedAddr {
                    sawContradiction = true
                    if scanOnlyMode {
                        stopActiveScanLocked()
                        scanningForPin = nil
                        scanOnlyMode = false
                        resume(.connect, .failure(RingLinkError.ringNotRecognised))
                    }
                    return
                }
                guard search?.take(address: address, peripheralID: peripheralID) == true else { return }
                stopActiveScanLocked()
                scanningForPin = nil
                let seen = RingPin(address: pin.address ?? address, peripheralID: peripheralID)
                if scanOnlyMode {
                    scanOnlyMode = false
                    bondedScanFoundPin = seen
                    resume(.connect, .success(()))
                    return
                }
                if seen != pin {
                    do {
                        try persistLearnedPin(seen)
                    } catch {
                        resume(.connect, .failure(error))
                        return
                    }
                }
                target.adopt(peripheralID)
                nextConnGen += 1
                let gen = nextConnGen
                activeConnGen = gen
                if let err = radio.connect(connGen: gen, peripheralID: peripheralID, timeoutMs: pendingConnectTimeoutMs) {
                    activeConnGen = nil
                    resume(.connect, .failure(Self.mapImmediateRadioError(err)))
                }
                return
            }
            guard let address else { return }
            candidates[peripheralID] = RingCandidate(
                peripheralID: peripheralID,
                address: address,
                name: name,
                rssi: rssi
            )

        case .scanFailed(let scanID, let error):
            guard scanID == activeScanID else { return }
            activeScanID = nil
            scanningForPin = nil
            scanOnlyMode = false
            let safeCode = Self.sanitizeErrorCode(error, fallback: "scan_failed")
            resume(.connect, .failure(RingLinkError.bluetoothUnavailable("Bluetooth scan failed (\(safeCode))")))

        case .scanThrottled(let scanID, let retryAfterSeconds):
            guard scanID == activeScanID else { return }
            activeScanID = nil
            scanningForPin = nil
            scanOnlyMode = false
            resume(.connect, .failure(RingLinkError.bluetoothUnavailable("\(Self.scanThrottledPrefix)\(max(1, retryAfterSeconds))")))

        case .connected(let connGen):
            guard connGen == activeConnGen, let id = target.id else {
                // Late callback from an earlier connection generation: drop it cleanly.
                radio.disconnect(connGen: connGen)
                return
            }
            switch target.connected(id, searching: waits.isWaiting(.connect), pending: false) {
            case .reached:
                stopActiveScanLocked()
                scanningForPin = nil
                scanOnlyMode = false
                isConnected = true
                reachedPinnedRing = true
                resume(.connect, .success(()))
            case .cameIntoRange, .notWanted:
                activeConnGen = nil
                radio.disconnect(connGen: connGen)
            }

        case .connectFailed(let connGen, let error):
            guard connGen == activeConnGen else { return }
            activeConnGen = nil
            isConnected = false
            isDiscovered = false
            stopActiveScanLocked()
            scanningForPin = nil
            scanOnlyMode = false
            if waits.isWaiting(.disconnect) {
                resume(.disconnect, .success(()))
                return
            }
            let safeCode = Self.sanitizeErrorCode(error, fallback: "connect_failed")
            resume(.connect, .failure(RingLinkError.connectFailed(safeCode)))

        case .discovered(let connGen):
            guard connGen == activeConnGen, isConnected else { return }
            isDiscovered = true
            resume(.discover, .success(()))

        case .discoveryFailed(let connGen, let error):
            guard connGen == activeConnGen else { return }
            isDiscovered = false
            if error.hasPrefix("missing_characteristic:") {
                let which = Self.sanitizeCharacteristicLabel(String(error.dropFirst("missing_characteristic:".count)))
                resume(.discover, .failure(RingLinkError.missingCharacteristic(which)))
            } else {
                let safeCode = Self.sanitizeErrorCode(error, fallback: "discover_failed")
                resume(.discover, .failure(RingLinkError.discoveryFailed(safeCode)))
            }

        case .unexpectedBonding(let connGen):
            guard connGen == activeConnGen else { return }
            activeWrite?.timer?.cancel()
            let completedByReplies = activeWrite?.completedByMatchingReply == true
            let waited = activeWrite?.waitsForCallback == true
            activeConnGen = nil
            isConnected = false
            isDiscovered = false
            activeWrite = nil
            let err = RingLinkError.connectFailed(Self.unexpectedBondingMessage)
            deliverLocked(.disconnected(Self.unexpectedBondingMessage), arrivedAt: receivedAt)
            resume(.disconnect, .success(()))
            resume(.connect, .failure(err))
            resume(.discover, .failure(RingLinkError.discoveryFailed(Self.unexpectedBondingMessage)))
            if waited {
                if completedByReplies {
                    resume(.write, .success(()))
                } else {
                    resume(.write, .failure(RingLinkError.notConnected))
                }
            }
            resume(.ready, .failure(RingLinkError.notConnected))

        case .writeCompleted(let connGen, let opID, let error):
            guard connGen == activeConnGen, let current = activeWrite, current.opID == opID else { return }
            current.timer?.cancel()
            let completedByReplies = current.completedByMatchingReply
            let waited = current.waitsForCallback
            activeWrite = nil
            if let error {
                let safeCode = Self.sanitizeErrorCode(error, fallback: "write_failed")
                if safeCode == "write_timed_out" {
                    // Write time limit ends the connection after already-received packets.
                    activeConnGen = nil
                    isConnected = false
                    isDiscovered = false
                    radio.disconnect(connGen: connGen)
                    deliverLocked(.disconnected(safeCode), arrivedAt: receivedAt)
                    resume(.ready, .failure(RingLinkError.notConnected))
                    if waited {
                        if completedByReplies {
                            resume(.write, .success(()))
                        } else {
                            resume(.write, .failure(RingLinkError.writeFailed(safeCode)))
                        }
                    }
                    return
                }
                // Non-timeout write error: do NOT disconnect or discard queued/subsequent packets.
                resume(.ready, .success(()))
                if waited {
                    if completedByReplies {
                        resume(.write, .success(()))
                    } else {
                        resume(.write, .failure(RingLinkError.writeFailed(safeCode)))
                    }
                }
            } else {
                resume(.ready, .success(()))
                if waited {
                    resume(.write, .success(()))
                }
            }

        case .disconnected(let connGen, let reason):
            guard connGen == activeConnGen else { return }
            activeWrite?.timer?.cancel()
            let completedByReplies = activeWrite?.completedByMatchingReply == true
            let waited = activeWrite?.waitsForCallback == true
            activeConnGen = nil
            isConnected = false
            isDiscovered = false
            activeWrite = nil
            if waits.isWaiting(.disconnect) {
                resume(.disconnect, .success(()))
                return
            }
            let safeReason = reason.map { Self.sanitizeErrorCode($0, fallback: "disconnected") }
            deliverLocked(.disconnected(safeReason), arrivedAt: receivedAt)
            let failure = RingLinkError.connectFailed(safeReason ?? "disconnected")
            resume(.connect, .failure(failure))
            resume(.discover, .failure(RingLinkError.discoveryFailed(safeReason ?? "disconnected")))
            if waited {
                if completedByReplies {
                    resume(.write, .success(()))
                } else {
                    resume(.write, .failure(RingLinkError.notConnected))
                }
            }
            resume(.ready, .failure(RingLinkError.notConnected))

        case .bluetoothStateChanged(let isOn):
            guard !isOn else { return }
            handleRadioUnavailableLocked(.bluetoothUnavailable("Bluetooth is off"), receivedAt: receivedAt)

        case .permissionRevoked:
            handleRadioUnavailableLocked(.bluetoothNotAllowed, receivedAt: receivedAt)
        }
    }

    private func prepareForFreshConnectionLocked(pin: RingPin) {
        stopActiveScanLocked()
        scanningForPin = nil
        scanOnlyMode = false
        abortedWithoutDrain = false
        events.removeAll()
        isDiscovered = false
        activeWrite?.timer?.cancel()
        activeWrite = nil
        if target.startSearch(for: pin), let oldGen = activeConnGen {
            activeConnGen = nil
            isConnected = false
            radio.disconnect(connGen: oldGen)
        }
    }

    private func stopActiveScanLocked() {
        if let scanID = activeScanID {
            activeScanID = nil
            radio.stopScan(scanID: scanID)
        }
    }

    private func abortPendingConnectLocked() {
        if let gen = activeConnGen, !isConnected {
            activeConnGen = nil
            radio.disconnect(connGen: gen)
        }
    }

    private func failWaitersForDisconnectLocked(reason: String?) {
        let safeReason = reason.map { Self.sanitizeErrorCode($0, fallback: "disconnected") }
        let err = RingLinkError.connectFailed(safeReason ?? "disconnected")
        resume(.connect, .failure(err))
        resume(.discover, .failure(RingLinkError.discoveryFailed(safeReason ?? "disconnected")))
        resume(.write, .failure(RingLinkError.notConnected))
        resume(.ready, .failure(RingLinkError.notConnected))
    }

    private func handleRadioUnavailableLocked(_ err: RingLinkError, receivedAt: PhoneTime?) {
        stopActiveScanLocked()
        scanningForPin = nil
        scanOnlyMode = false
        activeWrite?.timer?.cancel()
        let completedByReplies = activeWrite?.completedByMatchingReply == true
        let waited = activeWrite?.waitsForCallback == true
        if let gen = activeConnGen {
            activeConnGen = nil
            radio.disconnect(connGen: gen)
        }
        isConnected = false
        isDiscovered = false
        activeWrite = nil
        deliverLocked(.disconnected(err.description), arrivedAt: receivedAt)
        resume(.disconnect, .success(()))
        resume(.connect, .failure(err))
        resume(.discover, .failure(err))
        if waited {
            if completedByReplies {
                resume(.write, .success(()))
            } else {
                resume(.write, .failure(err))
            }
        }
        resume(.ready, .failure(err))
    }

    private func deliverLocked(_ event: RingLinkEvent, arrivedAt: PhoneTime?) {
        let arrival = RingArrival(event: event, at: arrivedAt)
        let waiter: OneShot<RingArrival?>? = waits.take(.event)
        if let waiter, !waiter.isDone {
            waiter.resume(.success(arrival))
        } else {
            events.append(arrival)
        }
    }

    private func resume(_ slot: LinkWaitSlot, _ result: Result<Void, Error>) {
        let waiter: OneShot<Void>? = waits.take(slot)
        waiter?.resume(result)
    }

    // MARK: - Error mapping & sanitization (Promise P3: never let raw exception text reach sync_runs.notes)

    private static let allowedFixedErrorCodes: Set<String> = [
        "permission_denied",
        "bluetooth_off",
        "bluetooth_unsupported",
        "device_not_found",
        "not_connected",
        "not_discovered",
        "operation_in_flight",
        "scan_start_failed",
        "scan_failed",
        "connect_failed",
        "connect_timed_out",
        "discover_failed",
        "discover_services_returned_false",
        "discovery_timed_out",
        "missing_uart_or_v2_service",
        "the UART or V2 service is missing",
        "uart_notify_enable_failed",
        "v2_notify_enable_failed",
        "write_failed",
        "write_rejected_by_stack",
        "write_timed_out",
        "clock_state_save_failed",
        "pin_save_failed",
        "jni_host_exception",
        "jni_attach_failed",
        "jni_oom",
        "jni_byte_copy_failed",
        "already_started",
        "application_registration_failed",
        "internal_error",
        "feature_unsupported",
        "out_of_hardware_resources",
        "scanning_too_frequently",
        "disconnected",
        "cancelled",
        "timed out",
        "not ready",
        "unknown",
        unexpectedBondingMessage,
    ]

    private static let allowedNumericPrefixes: [String] = [
        "gatt_status_",
        "services_status_",
        "cccd_write_status_",
        "write_status_",
        "scan_error_",
        "scan_throttled:",
    ]

    public static func sanitizeErrorCode(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowedFixedErrorCodes.contains(trimmed) {
            return trimmed
        }
        for prefix in allowedNumericPrefixes where trimmed.hasPrefix(prefix) {
            let suffix = trimmed.dropFirst(prefix.count)
            let digits = suffix.first == "-" ? suffix.dropFirst() : suffix
            if !digits.isEmpty && digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return trimmed
            }
        }
        return fallback
    }

    private static func sanitizeCharacteristicLabel(_ raw: String) -> String {
        switch raw {
        case "uartWrite", "uartNotify", "v2Write", "v2Notify":
            return raw
        default:
            return "unknown_characteristic"
        }
    }

    private static func validateRadioReady(_ state: RadioStateSnapshot) throws {
        guard state.bluetoothSupported else {
            throw RingLinkError.bluetoothUnavailable("Bluetooth LE is not supported")
        }
        guard state.permissionsGranted else {
            throw RingLinkError.bluetoothNotAllowed
        }
        guard state.bluetoothOn else {
            throw RingLinkError.bluetoothUnavailable("Bluetooth is off")
        }
        guard let tag = state.phoneBindingTag, !tag.isEmpty else {
            throw RingLinkError.bluetoothUnavailable("\(phoneIdentityUnavailablePrefix)\(defaultPhoneIdentityUnavailableMessage)")
        }
    }

    private static func mapImmediateRadioError(_ error: String) -> RingLinkError {
        if error == "permission_denied" {
            return .bluetoothNotAllowed
        }
        if error == "bluetooth_off" {
            return .bluetoothUnavailable("Bluetooth is off")
        }
        if error == "bluetooth_unsupported" {
            return .bluetoothUnavailable("Bluetooth LE is not supported")
        }
        if error.hasPrefix(scanThrottledPrefix) {
            return .bluetoothUnavailable(sanitizeErrorCode(error, fallback: "\(scanThrottledPrefix)30"))
        }
        if error.hasPrefix(phoneIdentityUnavailablePrefix) {
            return .bluetoothUnavailable("\(phoneIdentityUnavailablePrefix)\(defaultPhoneIdentityUnavailableMessage)")
        }
        if error == "device_not_found" {
            return .ringNotFound
        }
        return .connectFailed(sanitizeErrorCode(error, fallback: "connect_failed"))
    }

    private static func mapImmediateDiscoveryError(_ error: String) -> RingLinkError {
        if error == "permission_denied" { return .bluetoothNotAllowed }
        if error == "bluetooth_off" { return .bluetoothUnavailable("Bluetooth is off") }
        if error == "not_connected" { return .notConnected }
        return .discoveryFailed(sanitizeErrorCode(error, fallback: "discover_failed"))
    }

    private static func mapImmediateWriteError(_ error: String) -> RingLinkError {
        if error == "permission_denied" { return .bluetoothNotAllowed }
        if error == "bluetooth_off" { return .bluetoothUnavailable("Bluetooth is off") }
        if error == "not_connected" { return .notConnected }
        if error.hasPrefix("missing_characteristic:") {
            let label = sanitizeCharacteristicLabel(String(error.dropFirst("missing_characteristic:".count)))
            return .missingCharacteristic(label)
        }
        return .writeFailed(sanitizeErrorCode(error, fallback: "write_failed"))
    }

    static func durationMillis(_ duration: Duration) -> Int64 {
        let (seconds, attoseconds) = duration.components
        let ms = seconds * 1_000 + attoseconds / 1_000_000_000_000_000
        return max(1, ms)
    }
}
