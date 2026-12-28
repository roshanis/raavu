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

    private let radio: any AndroidRadioTransport
    private let pinStore: any RingPinStore
    private let queue: DispatchQueue
    private let waits: LinkWaits

    // State below is accessed ONLY on `queue`.
    private var target = LinkTarget()
    private var nextScanID: Int64 = 0
    private var nextConnGen: Int64 = 0
    private var nextOpID: Int64 = 0
    private var activeScanID: Int64?
    private var activeConnGen: Int64?
    private var isConnected = false
    private var isDiscovered = false
    private var writeInFlightOpID: Int64?
    private var candidates: [UUID: RingCandidate] = [:]
    private var scanningForPin: RingPin?
    private var search: PinnedSearch?
    private var reachedPinnedRing = false
    private var events: [RingArrival] = []
    private var arrivalClock: (@Sendable () -> PhoneTime)?
    private var _systemHoldDelay: Duration
    private var _bondedScanWindow: Duration
    private var _writeTimeout: Duration
    private var _readyTimeout: Duration
    private var _disconnectTimeout: Duration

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
        disconnectTimeout: Duration = .seconds(5)
    ) {
        self.radio = radio
        self.pinStore = pinStore
        self.queue = queue
        self.waits = LinkWaits(queue: queue)
        self._systemHoldDelay = systemHoldDelay
        self._bondedScanWindow = bondedScanWindow
        self._writeTimeout = writeTimeout
        self._readyTimeout = readyTimeout
        self._disconnectTimeout = disconnectTimeout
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
            // Scan briefly first so an advertising bonded ring can supply/confirm its address;
            // if silent (normal while bonded), stop the scan cleanly and connect directly to the
            // live bonded BluetoothDevice object (strictly one Bluetooth operation at a time).
            let scanBudget = min(timeout, _bondedScanWindow)
            let scanStart = ContinuousClock.now
            do {
                try await scanAndConnect(pin: pin, hold: hold, timeout: scanBudget, allowRetryOnNotFound: true)
                return
            } catch let err as RingLinkError where err == .ringNotFound || err == .heldBySystem {
                if waits.sync({ search?.sawLookalike == true && search?.foundPinned == false }) {
                    throw RingLinkError.ringNotRecognised
                }
                let elapsed = ContinuousClock.now - scanStart
                let remaining = timeout > elapsed ? timeout - elapsed : .seconds(5)
                try await connectDirect(peripheralID: bondedMatch.peripheralID, pin: pin, timeout: remaining)
                return
            }
        }

        // Route 3: standard scan using PinnedSearch (R3 sighting check).
        try await scanAndConnect(pin: pin, hold: hold, timeout: timeout, allowRetryOnNotFound: false)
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
        timeout: Duration,
        allowRetryOnNotFound: Bool
    ) async throws {
        let notFound = hold.notFoundError
        let connectTimeoutMs = Self.durationMillis(timeout)
        do {
            try await waits.perform(timeout: timeout, onTimeout: .failure(notFound)) { (shot: OneShot<Void>) in
                self.prepareForFreshConnectionLocked(pin: pin)
                self.scanningForPin = pin
                self.search = PinnedSearch(pin: pin)
                self.nextScanID += 1
                let scanID = self.nextScanID
                self.activeScanID = scanID
                self.waits.park(shot, in: .connect)

                if let error = self.radio.startScan(scanID: scanID) {
                    self.activeScanID = nil
                    self.scanningForPin = nil
                    self.waits.release(shot)
                    shot.resume(.failure(Self.mapImmediateRadioError(error)))
                    return
                }
                // Remember timeoutMs on the link for when the pinned sighting starts `radio.connect`.
                self.pendingConnectTimeoutMs = connectTimeoutMs
            } cleanup: {
                self.stopActiveScanLocked()
                self.scanningForPin = nil
                self.abortPendingConnectLocked()
            }
        } catch let error as RingLinkError where error == notFound {
            if !allowRetryOnNotFound, let finalErr = waits.sync({ search?.timeoutError(hold: hold) }) {
                throw finalErr
            }
            throw error
        }
    }

    private var pendingConnectTimeoutMs: Int64 = 45_000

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
    /// 2. On the link's serial queue, verify connected + discovered + idle, then evaluate `check()`
    ///    (`onlyIf`) right before invoking Kotlin's synchronous `radio.write(...)` with zero queue hop
    ///    in between.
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
            if self.writeInFlightOpID == nil {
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
        let sent = SentFlag()
        let timeoutMs = Self.durationMillis(_writeTimeout)

        try await waits.perform(
            timeout: _writeTimeout,
            onTimeout: .failure(RingLinkError.writeFailed("timed out"))
        ) { (shot: OneShot<Void>) in
            guard self.isConnected, self.isDiscovered, let gen = self.activeConnGen else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            guard self.writeInFlightOpID == nil else {
                shot.resume(.failure(RingLinkError.writeFailed("another radio operation is in flight")))
                return
            }
            // Last check right before bytes leave Swift; nothing runs between `check()` and `radio.write`.
            guard check() else {
                shot.resume(.success(()))
                return
            }
            sent.markSent()
            self.nextOpID += 1
            let opID = self.nextOpID
            self.writeInFlightOpID = opID
            self.waits.park(shot, in: .write)

            if let error = self.radio.write(
                connGen: gen,
                opID: opID,
                characteristicUUID: request.target.uuidString,
                writeKind: request.writeKind,
                bytes: request.bytes,
                timeoutMs: timeoutMs
            ) {
                self.writeInFlightOpID = nil
                self.waits.release(shot)
                self.resume(.ready, .success(()))
                shot.resume(.failure(Self.mapImmediateWriteError(error)))
            }
        } cleanup: {
            // If timed out or cancelled while a write was in flight, clear our op marker so
            // subsequent disconnect/cleanup is never wedged; late callbacks carry the old opID.
            self.writeInFlightOpID = nil
            self.resume(.ready, .success(()))
        }
        return sent.isSent
    }

    public func nextEvent(timeout: Duration) async throws -> RingLinkEvent? {
        try await nextArrival(timeout: timeout)?.event
    }

    public func stampArrivals(with phoneNow: @escaping @Sendable () -> PhoneTime) {
        queue.async { self.arrivalClock = phoneNow }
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
        _ = await disconnectAndDrain()
    }

    public func disconnectAndDrain() async -> [RingLinkEvent] {
        _ = try? await waits.perform(
            timeout: _disconnectTimeout,
            onTimeout: .success(()),
            cancellable: false
        ) { (shot: OneShot<Void>) in
            self.stopActiveScanLocked()
            self.scanningForPin = nil
            self.isDiscovered = false
            self.writeInFlightOpID = nil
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
            self.writeInFlightOpID = nil
        }

        return waits.sync {
            self.activeConnGen = nil
            self.isConnected = false
            self.isDiscovered = false
            self.writeInFlightOpID = nil
            defer { self.events.removeAll() }
            return self.events.map(\.event)
        }
    }

    /// Synchronous disconnect helper (e.g., when cancelling or forgetting a ring).
    public func cancelConnectionNow() {
        waits.sync {
            stopActiveScanLocked()
            scanningForPin = nil
            if let gen = activeConnGen {
                activeConnGen = nil
                radio.disconnect(connGen: gen)
            }
            isConnected = false
            isDiscovered = false
            writeInFlightOpID = nil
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
        queue.async {
            self.processEventLocked(event)
        }
    }

    public func handlePacket(connGen: Int64, channel: RadioPacketChannel, bytes: [UInt8]) {
        queue.async {
            guard connGen == self.activeConnGen, self.isConnected else { return }
            let linkEvent: RingLinkEvent = (channel == .uart) ? .uart(bytes) : .bigData(bytes)
            self.deliverLocked(linkEvent)
        }
    }

    // MARK: - Queue-confined state machine

    private func processEventLocked(_ event: RadioEvent) {
        switch event {
        case .scanResult(let scanID, let peripheralID, let name, let rssi, let manufacturerData):
            guard scanID == activeScanID else { return }
            let address = manufacturerData.flatMap { RingAdvertisement.address(fromManufacturerData: $0) }
            if let pin = scanningForPin {
                guard search?.take(address: address, peripheralID: peripheralID) == true else { return }
                stopActiveScanLocked()
                scanningForPin = nil
                let seen = RingPin(address: pin.address ?? address, peripheralID: peripheralID)
                if seen != pin {
                    pinStore.save(seen)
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
            resume(.connect, .failure(RingLinkError.bluetoothUnavailable("Bluetooth scan failed (\(error))")))

        case .scanThrottled(let scanID, let retryAfterSeconds):
            guard scanID == activeScanID else { return }
            activeScanID = nil
            scanningForPin = nil
            resume(.connect, .failure(RingLinkError.bluetoothUnavailable("\(Self.scanThrottledPrefix)\(retryAfterSeconds)")))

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
            if waits.isWaiting(.disconnect) {
                resume(.disconnect, .success(()))
                return
            }
            resume(.connect, .failure(RingLinkError.connectFailed(error)))

        case .discovered(let connGen):
            guard connGen == activeConnGen, isConnected else { return }
            isDiscovered = true
            resume(.discover, .success(()))

        case .discoveryFailed(let connGen, let error):
            guard connGen == activeConnGen else { return }
            isDiscovered = false
            if error.hasPrefix("missing_characteristic:") {
                let which = String(error.dropFirst("missing_characteristic:".count))
                resume(.discover, .failure(RingLinkError.missingCharacteristic(which)))
            } else {
                resume(.discover, .failure(RingLinkError.discoveryFailed(error)))
            }

        case .unexpectedBonding(let connGen):
            guard connGen == activeConnGen else { return }
            activeConnGen = nil
            isConnected = false
            isDiscovered = false
            writeInFlightOpID = nil
            let err = RingLinkError.connectFailed(Self.unexpectedBondingMessage)
            resume(.disconnect, .success(()))
            resume(.connect, .failure(err))
            resume(.discover, .failure(RingLinkError.discoveryFailed(Self.unexpectedBondingMessage)))
            resume(.write, .failure(RingLinkError.notConnected))
            resume(.ready, .failure(RingLinkError.notConnected))
            deliverLocked(.disconnected(Self.unexpectedBondingMessage))

        case .writeCompleted(let connGen, let opID, let error):
            guard connGen == activeConnGen, opID == writeInFlightOpID else { return }
            writeInFlightOpID = nil
            resume(.ready, .success(()))
            if let error {
                resume(.write, .failure(RingLinkError.writeFailed(error)))
            } else {
                resume(.write, .success(()))
            }

        case .disconnected(let connGen, let reason):
            guard connGen == activeConnGen else { return }
            activeConnGen = nil
            isConnected = false
            isDiscovered = false
            writeInFlightOpID = nil
            if waits.isWaiting(.disconnect) {
                resume(.disconnect, .success(()))
                return
            }
            let failure = RingLinkError.connectFailed(reason ?? "disconnected")
            resume(.connect, .failure(failure))
            resume(.discover, .failure(RingLinkError.discoveryFailed(reason ?? "disconnected")))
            resume(.write, .failure(RingLinkError.notConnected))
            resume(.ready, .failure(RingLinkError.notConnected))
            deliverLocked(.disconnected(reason))

        case .bluetoothStateChanged(let isOn):
            guard !isOn else { return }
            handleRadioUnavailableLocked(.bluetoothUnavailable("Bluetooth is off"))

        case .permissionRevoked:
            handleRadioUnavailableLocked(.bluetoothNotAllowed)
        }
    }

    private func prepareForFreshConnectionLocked(pin: RingPin) {
        stopActiveScanLocked()
        scanningForPin = nil
        events.removeAll()
        isDiscovered = false
        writeInFlightOpID = nil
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
        let err = RingLinkError.connectFailed(reason ?? "disconnected")
        resume(.connect, .failure(err))
        resume(.discover, .failure(RingLinkError.discoveryFailed(reason ?? "disconnected")))
        resume(.write, .failure(RingLinkError.notConnected))
        resume(.ready, .failure(RingLinkError.notConnected))
    }

    private func handleRadioUnavailableLocked(_ err: RingLinkError) {
        stopActiveScanLocked()
        scanningForPin = nil
        if let gen = activeConnGen {
            activeConnGen = nil
            radio.disconnect(connGen: gen)
        }
        isConnected = false
        isDiscovered = false
        writeInFlightOpID = nil
        resume(.disconnect, .success(()))
        for slot in [LinkWaitSlot.connect, .discover, .write, .ready] {
            resume(slot, .failure(err))
        }
        if waits.isWaiting(.event) {
            deliverLocked(.disconnected(err.description))
        }
    }

    private func deliverLocked(_ event: RingLinkEvent) {
        let arrival = RingArrival(event: event, at: arrivalClock?())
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

    // MARK: - Error mapping helpers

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
            let reason = state.phoneIdentityError ?? "Phone ring identity key is temporarily unavailable. Try again later."
            throw RingLinkError.bluetoothUnavailable("\(phoneIdentityUnavailablePrefix)\(reason)")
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
        if error.hasPrefix(scanThrottledPrefix) || error.hasPrefix(phoneIdentityUnavailablePrefix) {
            return .bluetoothUnavailable(error)
        }
        if error == "device_not_found" {
            return .ringNotFound
        }
        return .connectFailed(error)
    }

    private static func mapImmediateDiscoveryError(_ error: String) -> RingLinkError {
        if error == "permission_denied" { return .bluetoothNotAllowed }
        if error == "bluetooth_off" { return .bluetoothUnavailable("Bluetooth is off") }
        if error == "not_connected" { return .notConnected }
        return .discoveryFailed(error)
    }

    private static func mapImmediateWriteError(_ error: String) -> RingLinkError {
        if error == "permission_denied" { return .bluetoothNotAllowed }
        if error == "bluetooth_off" { return .bluetoothUnavailable("Bluetooth is off") }
        if error == "not_connected" { return .notConnected }
        if error.hasPrefix("missing_characteristic:") {
            return .missingCharacteristic(String(error.dropFirst("missing_characteristic:".count)))
        }
        return .writeFailed(error)
    }

    static func durationMillis(_ duration: Duration) -> Int64 {
        let (seconds, attoseconds) = duration.components
        let ms = seconds * 1_000 + attoseconds / 1_000_000_000_000_000
        return max(1, ms)
    }
}
