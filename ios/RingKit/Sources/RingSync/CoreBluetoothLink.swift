// RingSync: the phone's Bluetooth link to the ring (Apple platforms only).
// Source of truth: docs/PROTOCOL.md §1 (the UART and V2 services and characteristics, UART written
// without response, V2 written with response), §9 (advertising: service FEE7, manufacturer data under
// company 0x1234 with FE E7 and the device address; a ring held by the system stops advertising; a
// first connection can take about 40 s) and the iPhone plan's "Sync design" (discover only the needed
// services, restoration, the system-hold detector, never leave the ring connected).
//
// The ring asks the device it talks to for a Bluetooth pairing (it did so with the Mac, and with the
// phone on the first sync), and iOS then keeps its own connection to it. A paired ring held that way
// does not advertise. The link uses that connection: it finds the pinned ring among the peripherals the
// system holds connected and connects to it, which completes at once. Letting go ends only this app's
// use; iOS keeps its own link, and that is expected.
//
// Rules this file keeps:
// - Only the UART and V2 services are discovered, by their UUIDs; never every service.
// - Only the UART and V2 write and notify characteristics are used. No characteristic is ever read, so
//   no encrypted characteristic is read.
// - The only write call takes a `GuardedWrite`, which only `PacketGuard.prepare` makes.
// - No pairing or bonding is asked for: no connect options at all. A link iOS has already paired is
//   used as it is.
// - Signal strength is read only by `readSignal`, for Ring nearby; Raavu sends no command for it.
//   Ring nearby connects only through the link iOS holds (`connectHeldOnly`): it never scans and never
//   connects by identifier.
// - Apple's header (iOS SDK 27.2, CBPeripheral.h) says only that `readRSSI` "While connected, retrieves
//   the current RSSI of the link", answered by `peripheral(_:didReadRSSI:error:)`; it says nothing about
//   what goes over the air. The headers call an RSSI of 127 "not available" only for a scan's
//   advertisement (CBCentralManager.h); Ring nearby counts 127, and any value of 0 or above, as no reading.
#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth
import Foundation
import RingGuard
import RingProtocol

/// A `RingLink` over CoreBluetooth. All CoreBluetooth calls and all state live on one serial queue. It is
/// also a `RingSignalReading` (Ring nearby): `connectHeldOnly` and `readSignal`.
public final class CoreBluetoothLink: NSObject, RingSignalReading, @unchecked Sendable {
    /// The identifier CoreBluetooth uses to restore this app's central after a relaunch.
    public static let defaultRestoreIdentifier = "ringsync.central"

    /// The two services this link discovers (docs/PROTOCOL.md §1). Never all services.
    nonisolated(unsafe) static let serviceUUIDs = [CBUUID(string: RingBLE.uartService), CBUUID(string: RingBLE.v2Service)]
    nonisolated(unsafe) static let uartWriteUUID = CBUUID(string: RingBLE.uartWrite)
    nonisolated(unsafe) static let uartNotifyUUID = CBUUID(string: RingBLE.uartNotify)
    nonisolated(unsafe) static let v2WriteUUID = CBUUID(string: RingBLE.v2Write)
    nonisolated(unsafe) static let v2NotifyUUID = CBUUID(string: RingBLE.v2Notify)
    nonisolated(unsafe) static let advertisedServiceUUID = CBUUID(string: RingBLE.advertisedService)
    nonisolated(unsafe) static let uartServiceUUID = CBUUID(string: RingBLE.uartService)

    private let queue: DispatchQueue
    /// The waiter slots and `perform` (LinkWaits.swift): a timeout or a cancel empties a waiter's slot.
    private let waits: LinkWaits
    private let pinStore: RingPinStore
    private var central: CBCentralManager!

    /// How long Bluetooth may take to come on while iOS still shows its "allow Bluetooth" question.
    static let permissionWait: Duration = .seconds(180)

    // State below is touched only on `queue`.
    private var peripheral: CBPeripheral?
    /// The identifier of `peripheral`, and what a finished connection to it means (`LinkTarget`).
    private var target = LinkTarget()
    private var restoredPeripherals: [CBPeripheral] = []
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var events: [RingArrival] = []
    /// The phone's clock for `RingArrival.at`. On the queue.
    private var arrivalClock: (@Sendable () -> PhoneTime)?
    private var candidates: [UUID: RingCandidate] = [:]
    private var scanningForPin: RingPin?
    /// What the current connect's search has seen, kept after its scan stops: it decides the error.
    private var search: PinnedSearch?
    /// The app asked for a pending connect to the pinned ring (`armPendingConnect`).
    private var wantsPendingConnect = false
    /// The pinned ring connected through a pending connect (or was restored connected) and no sync has
    /// taken it over yet.
    private var connectedByItself = false
    private var ringConnectedHandler: (@Sendable () -> Void)?
    private var bluetoothReadyHandler: (@Sendable () -> Void)?
    private var bluetoothUnavailableHandler: (@Sendable () -> Void)?
    /// When this app's own connection to the ring last ended (the system may list it a little longer).
    private var ownLinkEndedAt: ContinuousClock.Instant?
    /// The last `connect` reached the pinned ring (by a scan, a pending connect, restoration, or the
    /// system's own link). A hold is a problem only when it kept the app from the ring.
    private var reachedPinnedRing = false
    private var pendingServiceUUIDs: Set<CBUUID> = []
    private var pendingNotifyUUIDs: Set<CBUUID> = []
    /// Peripherals whose cancellation was requested before Bluetooth reached `.poweredOn`.
    private var pendingCancelPeripherals: [CBPeripheral] = []
    /// A restored connected pinned ring waiting for `.poweredOn` before calling `ringConnectedHandler`.
    private var pendingRestoredConnect = false

    private var _systemHoldDelay: Duration = .seconds(5)
    /// How long `checkSystemHold` waits after the disconnect before it asks the system.
    public var systemHoldDelay: Duration {
        get { waits.sync { _systemHoldDelay } }
        set { waits.sync { _systemHoldDelay = newValue } }
    }

    /// - Parameters:
    ///   - pinStore: where the chosen ring is kept (the app's UserDefaults, behind a `TrialPinStore`).
    ///   - restoreIdentifier: lets iOS relaunch the app for a pending connect (state restoration).
    public init(pinStore: RingPinStore, restoreIdentifier: String? = CoreBluetoothLink.defaultRestoreIdentifier,
                queue: DispatchQueue = DispatchQueue(label: "ringsync.bluetooth")) {
        self.pinStore = pinStore
        self.queue = queue
        self.waits = LinkWaits(queue: queue)
        super.init()
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
        #if os(iOS)
        if let restoreIdentifier { options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier }
        #endif
        central = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    // MARK: - Choosing the ring

    /// Scans for rings (service FEE7) for `duration` and returns the "choose your ring" list: first the
    /// rings iOS has paired to this phone and holds connected (they do not advertise, so a scan alone
    /// never finds them; which ones: `RingCandidate.paired`),
    /// then the rings seen advertising, nearest first (only advertisements whose manufacturer data has
    /// this ring model's form). Nothing is connected. The first time, iOS asks whether the app may use
    /// Bluetooth; the scan waits for that answer (`permissionWait`), so a person who takes a while to tap
    /// Allow still gets the list. "Don't Allow" ends it with `.bluetoothNotAllowed`.
    public func scanForCandidates(duration: Duration = .seconds(8)) async throws -> [RingCandidate] {
        try await waitForPoweredOn(timeout: .seconds(5))
        let startError: RingLinkError? = waits.sync {
            guard central.state == .poweredOn else { return stateError() }
            candidates.removeAll()
            scanningForPin = nil
            central.scanForPeripherals(withServices: [Self.advertisedServiceUUID],
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            return nil
        }
        if let startError { throw startError }
        try? await Task.sleep(for: duration)
        return waits.sync {
            if central.state == .poweredOn && central.isScanning { central.stopScan() }
            return RingCandidate.merged(advertising: Array(candidates.values), paired: pairedRingCandidates())
        }
    }

    /// The chosen ring, or the one being tried (`TrialPinStore`), if any.
    public var pinnedRing: RingPin? { pinStore.load() }

    /// Whether iOS has the pinned ring paired to this phone and holds its own link to it right now: the
    /// normal state once the ring has paired with the phone ("Paired to this iPhone"). The system's list
    /// of connected peripherals includes this app's own connection, so nil (can't tell now) while this
    /// app has its own connection to the ring or let it go less than `systemHoldDelay` ago, and while
    /// Bluetooth is still starting; the app then keeps what it showed before. False while Bluetooth is
    /// off, and while the ring is out of range (iOS holds no link to it then).
    public var pinnedRingIsPairedToThisPhone: Bool? {
        guard let pin = pinStore.load() else { return false }
        return waits.sync { () -> Bool? in
            switch central.state {
            case .poweredOn: break
            case .unknown, .resetting: return nil
            default: return false
            }
            // A pending connect still waiting (.connecting) is not a connection and is not listed.
            if let own = peripheral, own.identifier == pin.peripheralID,
               own.state == .connected || own.state == .disconnecting { return nil }
            if let ended = ownLinkEndedAt, ContinuousClock.now - ended < _systemHoldDelay { return nil }
            if case .pinned = systemHold(for: pin).hold { return true }
            return false
        }
    }

    /// Whether Bluetooth is on, for Ring nearby's "connected now" line and the lines that ask for Bluetooth:
    /// true when it is on, false only when iOS says that it is off, nil otherwise: starting or resetting
    /// (can't tell yet), not allowed (`bluetoothNotAllowed` says that) or not supported. It only asks iOS's
    /// own state; no connection is made for it.
    public var bluetoothIsPoweredOn: Bool? {
        waits.sync { () -> Bool? in
            switch central.state {
            case .poweredOn: return true
            case .poweredOff: return false
            default: return nil
            }
        }
    }

    /// Called on the link's queue each time Bluetooth comes on (also at once when it is on already as the
    /// handler is set). The app refreshes "Paired to this iPhone" then: right after launch the system's
    /// list of connected rings is not there yet.
    public var onBluetoothReady: (@Sendable () -> Void)? {
        get { waits.sync { bluetoothReadyHandler } }
        set {
            queue.async {
                self.bluetoothReadyHandler = newValue
                if let newValue, self.central.state == .poweredOn { newValue() }
            }
        }
    }

    /// Called on the link's queue each time iOS says that Bluetooth can't be used: off, not allowed or not
    /// supported. The app then corrects a line about Bluetooth that a search or a sync left on the screen.
    public var onBluetoothUnavailable: (@Sendable () -> Void)? {
        get { waits.sync { bluetoothUnavailableHandler } }
        set { queue.async { self.bluetoothUnavailableHandler = newValue } }
    }

    /// Whether this app has been told it may not use Bluetooth (Settings > the app > Bluetooth is off,
    /// or the person tapped Don't Allow).
    public static var bluetoothNotAllowed: Bool {
        CBManager.authorization == .denied || CBManager.authorization == .restricted
    }

    // MARK: - Waiting for the ring to come into range

    /// Called on the link's queue when the pinned ring connected by itself: a pending connect that the
    /// system completed when the ring came into range (also after it relaunched the app for it, through
    /// state restoration). The app then runs a sync, which takes the connection over, or calls
    /// `cancelConnectionNow()`; the ring is never left connected. Setting a handler while such a
    /// connection is waiting calls it at once, or, when Bluetooth is not on yet (a connection restored
    /// at a relaunch can arrive first), as soon as it is.
    public var onRingConnected: (@Sendable () -> Void)? {
        get { waits.sync { ringConnectedHandler } }
        set {
            queue.async {
                self.ringConnectedHandler = newValue
                if let newValue, self.connectedByItself, !self.waits.isWaiting(.connect) {
                    if self.central.state == .poweredOn {
                        self.pendingRestoredConnect = false
                        newValue()
                    } else {
                        self.pendingRestoredConnect = true
                    }
                }
            }
        }
    }

    /// Waits (bounded by `timeout`) until Bluetooth leaves `.unknown`/`.resetting` so a background refresh
    /// can register a pending connect on `.poweredOn` before returning to iOS. Returns immediately if
    /// Bluetooth permission has never been asked (never stalls a background wake on a prompt).
    public func waitForBackgroundReady(timeout: Duration = .seconds(5)) async {
        guard CBManager.authorization != .notDetermined else { return }
        _ = try? await waits.perform(timeout: timeout, onTimeout: .success(())) { (shot: OneShot<Void>) in
            switch self.central.state {
            case .unknown, .resetting:
                if self.waits.isWaiting(.power) {
                    // A sync, Choose my ring or Ring nearby already waits for Bluetooth in the one slot
                    // there is: never take its place. Nothing is armed while one of them runs anyway.
                    shot.resume(.success(()))
                } else {
                    self.waits.park(shot, in: .power)
                }
            default:
                shot.resume(.success(()))
            }
        }
    }

    /// Runs one barrier on the Bluetooth serial queue so any `armPendingConnect()` queued earlier has
    /// executed before a background refresh returns.
    public func flushQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    /// Asks the system to connect to the pinned ring whenever it next comes into range, with no time
    /// limit and no connect options (a pending connect; with state restoration the system can relaunch
    /// the app for it). Needs the pin's peripheral identifier, which choosing the ring stores. Waits for
    /// Bluetooth to be on. A pending connect is not a link: nothing is written until a sync starts.
    public func armPendingConnect() {
        queue.async {
            self.wantsPendingConnect = true
            self.startPendingConnectIfPossible()
        }
    }

    /// Withdraws the pending connect. A connection a sync is using is left to the sync.
    public func cancelPendingConnect() {
        queue.async {
            self.wantsPendingConnect = false
            guard !self.waits.isWaiting(.connect), let peripheral = self.peripheral,
                  peripheral.state == .connecting else { return }
            self.cancelOrDefer(peripheral)
        }
    }

    // MARK: - RingLink

    /// Finds the pinned ring and connects to it, in this order: a connection this app already has (a
    /// pending connect that completed, or one restored after a relaunch); the system's own link when iOS
    /// has the pinned ring paired to this phone (a connect to a peripheral the system holds connected
    /// completes at once; nothing asks for pairing, the link is only used); otherwise a scan for the
    /// pinned ring's advertisement together with a connect by this phone's identifier for the ring
    /// (`ConnectRoute`). The second one completes when iOS brings its own link back during the wait (the
    /// ring came back into range, Bluetooth was turned back on, the Mac let it go): the ring stops
    /// advertising then, so the scan alone would wait out the timeout.
    ///
    /// When iOS holds a ring that is not the pinned one (or the pin has no identifier for this phone),
    /// another ring is paired to this phone. The scan still runs, since the pinned ring may be advertising
    /// nearby, but if it is not found the connect fails with `.heldBySystem` rather than `.ringNotFound`.
    ///
    /// A device that carries the pinned ring's address but that this phone does not know as that ring is
    /// never connected to. The search goes on without it, and ends with `.ringNotRecognised` if the pinned
    /// ring does not turn up (`PinnedSearch`). A device that no longer carries the address the pin has is not
    /// noticed, and a connect by identifier that fails meanwhile ends the search with `.connectFailed`.
    public func connect(timeout: Duration) async throws {
        waits.sync {
            reachedPinnedRing = false
            search = nil
        }
        guard let pin = pinStore.load() else { throw RingLinkError.noPinnedRing }
        try await waitForPoweredOn(timeout: min(timeout, .seconds(5)))
        let hold = waits.sync { systemHold(for: pin).hold }
        do {
            try await reach(pin, timeout: timeout, notFound: hold.notFoundError)
        } catch let error as RingLinkError where error == hold.notFoundError {
            // Known only now that the search is over: what it saw.
            throw waits.sync { search }?.timeoutError(hold: hold) ?? error
        }
    }

    /// `connect`'s search for `pin`, ending with `notFound` at the timeout.
    private func reach(_ pin: RingPin, timeout: Duration, notFound: RingLinkError) async throws {
        try await waits.perform(timeout: timeout, onTimeout: .failure(notFound)) {
            (shot: OneShot<Void>) in
            self.characteristics.removeAll()
            self.events.removeAll()
            self.wantsPendingConnect = false
            self.connectedByItself = false
            self.pendingRestoredConnect = false
            guard self.central.state == .poweredOn else {
                shot.resume(.failure(self.stateError()))
                return
            }
            // A ring left from before (another one was tapped while a pending connect waited) goes first: its
            // late connection must not end this search as if the pinned ring had answered.
            if self.target.startSearch(for: pin) { self.letGoOfTheLastRing() }
            if let current = self.peripheral, current.identifier == pin.peripheralID, current.state == .connected {
                // Connected already, through a pending connect: the sync takes the connection over.
                self.reachedPinnedRing = true
                shot.resume(.success(()))
                return
            }
            if let restored = self.restoredPeripherals.first(where: { $0.identifier == pin.peripheralID }),
               restored.state == .connected {
                // Restored by the system after a relaunch, already connected for this app.
                self.adopt(restored)
                self.reachedPinnedRing = true
                shot.resume(.success(()))
                return
            }
            let (hold, held) = self.systemHold(for: pin)
            switch ConnectRoute.plan(pin: pin, hold: hold) {
            case .systemLink(let id):
                // iOS has the pinned ring paired to this phone and holds it connected, so it does not
                // advertise. Use that link: the connect completes at once (didConnect), then discovery,
                // notifications and guarded writes go on as usual. Only the peripheral with the pin's
                // identifier is used, never another ring iOS holds.
                guard let ring = held.first(where: { $0.identifier == id }) else { break }
                self.adopt(ring)
                self.waits.park(shot, in: .connect)
                self.startConnect(ring)
                return
            case .scan(let alsoConnectTo):
                // Connect by this phone's identifier for the pinned ring, as the pending connect does: it
                // completes as soon as iOS brings its own link to the ring back (or the ring comes into
                // range). The cleanup below drops it if nothing came of it.
                if let id = alsoConnectTo, let ring = self.central.retrievePeripherals(withIdentifiers: [id]).first {
                    self.adopt(ring)
                    self.startConnect(ring)
                }
            }
            // Scan for the pinned ring: by this phone's identifier for it and, when the pin has one, the
            // address in its advertisement (`RingPin.sighting`). The address alone proves nothing.
            self.waits.park(shot, in: .connect)
            self.scanningForPin = pin
            self.search = PinnedSearch(pin: pin)
            self.central.scanForPeripherals(withServices: [Self.advertisedServiceUUID],
                                            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        } cleanup: {
            // The timeout or a cancel: stop looking, and drop a connection that is still being made. The
            // waiter's slot is emptied too, so a later pending connect can arm.
            if self.central.state == .poweredOn && self.central.isScanning { self.central.stopScan() }
            self.scanningForPin = nil
            if let peripheral = self.peripheral, peripheral.state != .connected {
                self.cancelOrDefer(peripheral)
            }
        }
    }

    /// Ring nearby's connect (`RingHeldLink`): only through the link iOS already holds with the pinned ring.
    /// When iOS has the pinned ring paired to this phone and holds it connected, it connects to that
    /// peripheral, which completes at once, as `connect`'s system-link route does; when this app is connected
    /// to that peripheral already, it uses that connection and connects nothing. Otherwise it fails at once
    /// with `.notHeldBySystem`, or with a Bluetooth error when Bluetooth is off or not allowed, or still not
    /// on after waiting up to 5 s: no scan, no connect by identifier, no connection of any kind. Nothing is
    /// discovered. Before it looks, it clears what the last connection left, as `connect` does, so a
    /// `.disconnected` left from an earlier let-go cannot end the new session at its first wait.
    public func connectHeldOnly(timeout: Duration) async throws {
        waits.sync { reachedPinnedRing = false }
        guard let pin = pinStore.load() else { throw RingLinkError.notHeldBySystem }
        try await waitForPoweredOn(timeout: min(timeout, .seconds(5)))
        try await waits.perform(timeout: timeout, onTimeout: .failure(RingLinkError.connectTimedOut)) {
            (shot: OneShot<Void>) in
            self.characteristics.removeAll()
            self.events.removeAll()
            self.wantsPendingConnect = false
            self.connectedByItself = false
            self.pendingRestoredConnect = false
            guard self.central.state == .poweredOn else {
                shot.resume(.failure(self.stateError()))
                return
            }
            let (hold, held) = self.systemHold(for: pin)
            guard case .systemLink(let id) = ConnectRoute.plan(pin: pin, hold: hold),
                  let ring = held.first(where: { $0.identifier == id }) else {
                // iOS does not hold the pinned ring now: nothing is tried.
                shot.resume(.failure(RingLinkError.notHeldBySystem))
                return
            }
            // Only the peripheral with the pin's identifier, never another ring iOS holds.
            self.adopt(ring)
            if ring.state == .connected {
                // Connected already for this app (a pending connect that completed, or a connection
                // restored after a relaunch), as in connect's first two branches: nothing to connect.
                self.reachedPinnedRing = true
                shot.resume(.success(()))
                return
            }
            self.waits.park(shot, in: .connect)
            self.startConnect(ring)
        } cleanup: {
            // The timeout or a cancel: drop a connection that is still being made. The waiter's slot is
            // emptied too.
            if let peripheral = self.peripheral, peripheral.state != .connected {
                self.cancelOrDefer(peripheral)
            }
        }
    }

    public func discover(timeout: Duration) async throws {
        try await waits.perform(timeout: timeout,
                                onTimeout: .failure(RingLinkError.discoveryFailed("timed out"))) { (shot: OneShot<Void>) in
            guard let peripheral = self.peripheral, peripheral.state == .connected else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            self.waits.park(shot, in: .discover)
            self.characteristics.removeAll()
            self.pendingServiceUUIDs.removeAll()
            self.pendingNotifyUUIDs.removeAll()
            peripheral.discoverServices(Self.serviceUUIDs)
        }
    }

    public func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        let uuid = CBUUID(string: request.target.uuidString)
        let type: CBCharacteristicWriteType = request.writeKind == .withoutResponse ? .withoutResponse : .withResponse
        if type == .withoutResponse {
            // Wait until the system can take a write without response.
            try await waits.perform(timeout: .seconds(5), onTimeout: .failure(RingLinkError.writeFailed("not ready"))) {
                (shot: OneShot<Void>) in
                guard let peripheral = self.peripheral, peripheral.state == .connected else {
                    shot.resume(.failure(RingLinkError.notConnected))
                    return
                }
                if peripheral.canSendWriteWithoutResponse {
                    shot.resume(.success(()))
                } else {
                    self.waits.park(shot, in: .ready)
                }
            }
        }
        let sent = CancelFlag()   // set once the bytes go out
        try await waits.perform(timeout: .seconds(10), onTimeout: .failure(RingLinkError.writeFailed("timed out"))) {
            (shot: OneShot<Void>) in
            guard let peripheral = self.peripheral, peripheral.state == .connected else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            guard let characteristic = self.characteristics[uuid] else {
                shot.resume(.failure(RingLinkError.missingCharacteristic(request.characteristic.rawValue)))
                return
            }
            // Asked here, after every wait, with nothing between the answer and the write.
            guard check() else {
                shot.resume(.success(()))
                return
            }
            sent.set()
            if type == .withResponse { self.waits.park(shot, in: .write) }
            peripheral.writeValue(Data(request.bytes), for: characteristic, type: type)
            if type == .withoutResponse { shot.resume(.success(())) }
        }
        return sent.isSet
    }

    /// One reading of the ring's signal strength on this app's own connection, in dBm (`RingSignalReading`,
    /// for Ring nearby). The phone measures it; Raavu sends no command to the ring for it, and nothing
    /// goes through the guard. Nil when no answer came within `timeout` (the slot is emptied then, so a late
    /// answer is dropped) or the answer was an error. Throws `.notConnected` without a connection, and when
    /// the link drops during the read. One read at a time: the answer carries no tag, so it goes to
    /// whichever read is parked.
    public func readSignal(timeout: Duration) async throws -> Int? {
        try await waits.perform(timeout: timeout, onTimeout: .success(nil)) { (shot: OneShot<Int?>) in
            guard let peripheral = self.peripheral, peripheral.state == .connected else {
                shot.resume(.failure(RingLinkError.notConnected))
                return
            }
            self.waits.park(shot, in: .signal)
            peripheral.readRSSI()
        }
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

    /// Lets the ring go. This wait ignores task cancellation: the sync that ends with it may run in a task
    /// that was just cancelled (the background time ran out), and the link must still ask the system to
    /// drop the connection, then wait up to 5 s, on its own timer, for the system to confirm. When
    /// Bluetooth is not on, there is no connection to wait for: the request is sent as soon as it is on.
    public func disconnect() async { _ = await disconnectAndDrain() }

    public func disconnectAndDrain() async -> [RingLinkEvent] {
        _ = try? await waits.perform(timeout: .seconds(5), onTimeout: .success(()), cancellable: false) {
            (shot: OneShot<Void>) in
            self.stopEverything()
            guard let peripheral = self.peripheral, peripheral.state != .disconnected else {
                shot.resume(.success(()))
                return
            }
            guard self.central.state == .poweredOn else {
                self.cancelOrDefer(peripheral)
                shot.resume(.success(()))
                return
            }
            self.waits.park(shot, in: .disconnect)
            self.central.cancelPeripheralConnection(peripheral)
        }
        return waits.sync {
            characteristics.removeAll()
            pendingServiceUUIDs.removeAll()
            pendingNotifyUUIDs.removeAll()
            defer { events.removeAll() }
            return events.map(\.event)
        }
    }

    /// The system-hold detector: about 5 s after the disconnect, asks the system which peripherals with
    /// the UART service are still connected to this phone. The pinned ring among them is normal: iOS
    /// keeps its own link to a ring paired to this phone, and the app syncs through it, so that is never
    /// reported. A hold is reported only when the sync did not reach the pinned ring and iOS holds another
    /// ring (or the pin has no identifier for this phone): another ring is paired to this phone, and the
    /// app shows the card that says how to choose the right ring or Forget the other one. It cannot see a
    /// connection held by another device (a Mac): a ring held there just doesn't advertise, and `connect`
    /// ends with `.ringNotFound`.
    ///
    /// A cancelled task gets `false` without asking: its wait would end at once, and right after a cancel
    /// the system may still list this app's own connection while it is being taken down. A sync that
    /// reached the pinned ring gets `false` at once, without the wait: it is never reported
    /// (`SystemHold.isProblem`), so asking could not change the answer.
    public func checkSystemHold() async -> Bool {
        guard !Task.isCancelled else { return false }
        if waits.sync({ reachedPinnedRing }) { return false }
        do {
            try await Task.sleep(for: systemHoldDelay)
        } catch {
            return false
        }
        guard let pin = pinStore.load() else { return false }
        return waits.sync {
            SystemHold.isProblem(reachedPinnedRing: reachedPinnedRing, now: systemHold(for: pin).hold)
        }
    }

    /// For the app's background-task expiration handler and for a connection the app does not want: asks
    /// the system to drop the connection before it returns (synchronously on the link's queue), from any
    /// thread, or, when Bluetooth is not on yet, as soon as it is. The ring is never left connected.
    public func cancelConnectionNow() {
        waits.sync {
            stopEverything()
            if let peripheral { cancelOrDefer(peripheral) }
        }
    }

    // MARK: - Helpers (on the queue)

    /// Stops scanning and forgets every reason to keep or make a connection.
    private func stopEverything() {
        if central.state == .poweredOn && central.isScanning { central.stopScan() }
        scanningForPin = nil
        wantsPendingConnect = false
        connectedByItself = false
        pendingRestoredConnect = false
    }

    /// Cancels `peripheral` now when Bluetooth is powered on, or defers until `.poweredOn` arrives so
    /// CoreBluetooth never drops a cancellation sent while `.unknown`/`.resetting`.
    private func cancelOrDefer(_ peripheral: CBPeripheral) {
        if central.state == .poweredOn {
            central.cancelPeripheralConnection(peripheral)
        } else if !pendingCancelPeripherals.contains(where: { $0 === peripheral }) {
            pendingCancelPeripherals.append(peripheral)
        }
    }

    private func drainPendingCancellations() {
        guard central.state == .poweredOn, !pendingCancelPeripherals.isEmpty else { return }
        let toCancel = pendingCancelPeripherals
        pendingCancelPeripherals.removeAll()
        for peripheral in toCancel where peripheral.state != .disconnected {
            central.cancelPeripheralConnection(peripheral)
        }
    }

    /// Ends the waits in flight when Bluetooth is turned off, not allowed or not supported: there is no
    /// connection any more, so a sync, Choose my ring or Ring nearby ends at once with the reason instead
    /// of waiting out its timeout. A reset (`.resetting`, then usually on again) does not come here: the
    /// waits' own timeouts and the next power-on deal with it, as before.
    private func handleBluetoothUnavailable() {
        characteristics.removeAll()
        pendingServiceUUIDs.removeAll()
        pendingNotifyUUIDs.removeAll()
        scanningForPin = nil
        connectedByItself = false
        pendingRestoredConnect = false
        resume(.disconnect, .success(()))
        let reader: OneShot<Int?>? = waits.take(.signal)
        reader?.resume(.failure(RingLinkError.notConnected))
        let err = stateError()
        for slot in [LinkWaitSlot.connect, .discover, .write, .ready] {
            resume(slot, .failure(err))
        }
        if waits.isWaiting(.event) {
            deliver(.disconnected(err.description))
        }
    }

    /// The peripherals with the UART service that the system holds connected to this phone (this app's
    /// own connection included). Asking the system reads nothing from any ring.
    private func systemConnectedPeripherals() -> [CBPeripheral] {
        guard central.state == .poweredOn else { return [] }
        return central.retrieveConnectedPeripherals(withServices: [Self.uartServiceUUID])
    }

    /// What iOS holds connected, sorted by `SystemHold.classify`, and the peripherals it holds.
    private func systemHold(for pin: RingPin) -> (hold: SystemHold, held: [CBPeripheral]) {
        let connected = systemConnectedPeripherals()
        let held = connected.map { HeldPeripheral(id: $0.identifier, name: $0.name ?? candidates[$0.identifier]?.name) }
        return (SystemHold.classify(pinID: pin.peripheralID, held: held), connected)
    }

    /// The rings iOS holds connected to this phone, for Choose my ring (`RingCandidate.paired`).
    private func pairedRingCandidates() -> [RingCandidate] {
        RingCandidate.paired(held: systemConnectedPeripherals().map { HeldPeripheral(id: $0.identifier, name: $0.name) },
                             advertising: Array(candidates.values), pinID: pinStore.load()?.peripheralID)
    }

    private func adopt(_ peripheral: CBPeripheral) {
        if let old = self.peripheral, old !== peripheral {
            old.delegate = nil
            if old.state != .disconnected {
                cancelOrDefer(old)
            }
        }
        self.peripheral = peripheral
        target.adopt(peripheral.identifier)
        peripheral.delegate = self
    }

    /// Lets go of the peripheral a search is not for, and forgets it: its callbacks no longer count.
    private func letGoOfTheLastRing() {
        guard let old = peripheral else { return }
        old.delegate = nil
        if old.state != .disconnected {
            if old.state == .connected { ownLinkEndedAt = ContinuousClock.now }
            cancelOrDefer(old)
        }
        peripheral = nil
    }

    /// The only place this link asks the system to connect: no options, so no pairing is asked for.
    private func startConnect(_ peripheral: CBPeripheral) {
        central.connect(peripheral, options: nil)
    }

    /// Starts the pending connect once Bluetooth is on, if the app asked for one, the pin has this
    /// phone's identifier for the ring, and no sync is waiting for a connection. When iOS holds the ring
    /// paired to this phone, the connect completes at once and the app is told right away; the app arms
    /// it only while a sync is due (`AutoSyncPolicy`), so that never means a sync every time.
    private func startPendingConnectIfPossible() {
        guard wantsPendingConnect, central.state == .poweredOn, !waits.isWaiting(.connect),
              let pin = pinStore.load(), let id = pin.peripheralID else { return }
        if let current = peripheral, current.identifier == id, current.state != .disconnected {
            if current.state == .connected && !connectedByItself {
                // Connected but not by a sync (restored after a relaunch): hand it to the app.
                connectedByItself = true
                ringConnectedHandler?()
            }
            return
        }
        guard let ring = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        adopt(ring)
        startConnect(ring)
    }

    /// Waits for Bluetooth to be on. While iOS still shows its "allow Bluetooth" question the state stays
    /// unknown, so the wait then lasts up to `permissionWait` instead of `timeout`.
    private func waitForPoweredOn(timeout: Duration) async throws {
        let limit = CBManager.authorization == .notDetermined ? max(timeout, Self.permissionWait) : timeout
        try await waits.perform(timeout: limit,
                                onTimeout: .failure(RingLinkError.bluetoothUnavailable("not powered on"))) {
            (shot: OneShot<Void>) in
            switch self.central.state {
            case .poweredOn:
                shot.resume(.success(()))
            case .unknown, .resetting:
                self.waits.park(shot, in: .power)
            default:
                shot.resume(.failure(self.stateError()))
            }
        }
    }

    /// Why Bluetooth cannot be used right now.
    private func stateError() -> RingLinkError {
        switch central.state {
        case .unauthorized: return .bluetoothNotAllowed
        case .poweredOff: return .bluetoothUnavailable("Bluetooth is off")
        case .unsupported: return .bluetoothUnavailable("Bluetooth LE is not supported")
        case .resetting: return .bluetoothUnavailable("Bluetooth is resetting")
        case .unknown: return .bluetoothUnavailable("Bluetooth is starting")
        case .poweredOn: return .bluetoothUnavailable("Bluetooth is on")
        @unknown default: return .bluetoothUnavailable("Bluetooth is in an unknown state")
        }
    }

    private func deliver(_ event: RingLinkEvent) {
        let arrival = RingArrival(event: event, at: arrivalClock?())
        let waiter: OneShot<RingArrival?>? = waits.take(.event)
        if let waiter, !waiter.isDone {
            waiter.resume(.success(arrival))
        } else {
            events.append(arrival)
        }
    }

    /// Takes the waiter out of `slot` and resumes it.
    private func resume(_ slot: LinkWaitSlot, _ result: Result<Void, Error>) {
        let waiter: OneShot<Void>? = waits.take(slot)
        waiter?.resume(result)
    }
}

// MARK: - CBCentralManagerDelegate

extension CoreBluetoothLink: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            drainPendingCancellations()
            bluetoothReadyHandler?()
            resume(.power, .success(()))
            if pendingRestoredConnect {
                pendingRestoredConnect = false
                if connectedByItself, !waits.isWaiting(.connect), peripheral?.state == .connected {
                    ringConnectedHandler?()
                } else {
                    startPendingConnectIfPossible()
                }
            } else {
                startPendingConnectIfPossible()
            }
            return
        }
        switch central.state {
        case .unknown, .resetting:
            // Not known yet, or a reset under way (usually on again soon): a wait for power goes on, and
            // the other waits run to their own timeouts.
            break
        default:
            handleBluetoothUnavailable()
            resume(.power, .failure(stateError()))
            bluetoothUnavailableHandler?()
        }
    }

    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        restoredPeripherals = restored
        // Keep only the pinned ring; any other restored peripheral is let go once Bluetooth is powered on.
        let pinID = pinStore.load()?.peripheralID
        for peripheral in restored {
            if peripheral.identifier == pinID {
                adopt(peripheral)
                // A restored ring is either still waiting (a pending connect the system kept) or
                // already connected for this app; either way the app wanted it.
                wantsPendingConnect = true
                if peripheral.state == .connected {
                    connectedByItself = true
                    if central.state == .poweredOn {
                        ringConnectedHandler?()
                    } else {
                        pendingRestoredConnect = true
                    }
                }
            } else if peripheral.state != .disconnected {
                cancelOrDefer(peripheral)
            }
        }
    }
    #endif

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let address = manufacturer.flatMap { RingAdvertisement.address(fromManufacturerData: $0) }
        if let pin = scanningForPin {
            // Only the ring this phone knows as the chosen one. Its address on any other device is noted
            // and the scan goes on: the chosen ring may still turn up.
            guard search?.take(address: address, peripheralID: peripheral.identifier) == true else { return }
            central.stopScan()
            scanningForPin = nil
            let seen = RingPin(address: pin.address ?? address, peripheralID: peripheral.identifier)
            if seen != pin { pinStore.save(seen) }
            if let other = self.peripheral, other != peripheral, other.state != .disconnected {
                // The connect by identifier that ran alongside the scan was for another peripheral: drop it.
                central.cancelPeripheralConnection(other)
            }
            adopt(peripheral)
            startConnect(peripheral)
            return
        }
        guard address != nil else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        candidates[peripheral.identifier] = RingCandidate(peripheralID: peripheral.identifier, address: address,
                                                          name: name, rssi: RSSI.intValue)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        switch target.connected(peripheral.identifier, searching: waits.isWaiting(.connect), pending: wantsPendingConnect) {
        case .reached:
            // Reached (by the scan, or by the connect by identifier that ran alongside it): stop looking.
            if central.isScanning { central.stopScan() }
            scanningForPin = nil
            reachedPinnedRing = true
            resume(.connect, .success(()))
        case .cameIntoRange:
            // The pending connect completed: the ring came into range. The app syncs or lets go.
            wantsPendingConnect = false
            connectedByItself = true
            ringConnectedHandler?()
        case .notWanted:
            // Not the ring this link is for, or nobody asked for this connection any more (also a connect
            // that a sync gave up on): never keep it.
            central.cancelPeripheralConnection(peripheral)
        }
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                               error: Error?) {
        guard peripheral == self.peripheral else { return }
        if waits.isWaiting(.disconnect) {
            // A connection still being made that `disconnect()` asked the system to drop.
            resume(.disconnect, .success(()))
            return
        }
        if waits.isWaiting(.connect) {
            // The sync's connect ends here, and its scan for the ring with it.
            if scanningForPin != nil {
                if central.state == .poweredOn && central.isScanning { central.stopScan() }
                scanningForPin = nil
            }
            resume(.connect, .failure(RingLinkError.connectFailed(error.map { "\($0.localizedDescription)" } ?? "unknown")))
        }
        // A pending connect that failed is not tried again here. The app arms it again only through its
        // sync rules (`armIfDue`: while a sync is due, never in the night hold), so a ring that keeps
        // refusing the connection is never connected again and again.
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                               error: Error?) {
        guard peripheral == self.peripheral else { return }
        characteristics.removeAll()
        pendingServiceUUIDs.removeAll()
        pendingNotifyUUIDs.removeAll()
        connectedByItself = false
        pendingRestoredConnect = false
        ownLinkEndedAt = ContinuousClock.now
        let why = error.map { $0.localizedDescription }
        if waits.isWaiting(.disconnect) {
            resume(.disconnect, .success(()))
            return
        }
        // A signal read in flight ends with `.notConnected`, by its own typed take: the Void helper
        // `resume(_:_:)` takes a `OneShot<Void>`, which would empty the slot without resuming the read.
        let reader: OneShot<Int?>? = waits.take(.signal)
        reader?.resume(.failure(RingLinkError.notConnected))
        let failure = RingLinkError.connectFailed(why ?? "disconnected")
        for slot in [LinkWaitSlot.connect, .discover, .write, .ready] {
            resume(slot, .failure(slot == .write || slot == .ready ? RingLinkError.notConnected : failure))
        }
        deliver(.disconnected(why))
    }
}

// MARK: - CBPeripheralDelegate

extension CoreBluetoothLink: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral == self.peripheral, waits.isWaiting(.discover) else { return }
        if let error {
            resume(.discover, .failure(RingLinkError.discoveryFailed(error.localizedDescription)))
            return
        }
        let services = (peripheral.services ?? []).filter { Self.serviceUUIDs.contains($0.uuid) }
        guard Set(services.map(\.uuid)).count == Self.serviceUUIDs.count else {
            resume(.discover, .failure(RingLinkError.discoveryFailed("the UART or V2 service is missing")))
            return
        }
        pendingServiceUUIDs = Set(services.map(\.uuid))
        for service in services {
            let wanted = service.uuid == CBUUID(string: RingBLE.uartService)
                ? [Self.uartWriteUUID, Self.uartNotifyUUID] : [Self.v2WriteUUID, Self.v2NotifyUUID]
            peripheral.discoverCharacteristics(wanted, for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                           error: Error?) {
        guard peripheral == self.peripheral, waits.isWaiting(.discover) else { return }
        if let error {
            resume(.discover, .failure(RingLinkError.discoveryFailed(error.localizedDescription)))
            return
        }
        guard pendingServiceUUIDs.remove(service.uuid) != nil else { return }
        let known = [Self.uartWriteUUID, Self.uartNotifyUUID, Self.v2WriteUUID, Self.v2NotifyUUID]
        for characteristic in service.characteristics ?? [] where known.contains(characteristic.uuid) {
            characteristics[characteristic.uuid] = characteristic
        }
        guard pendingServiceUUIDs.isEmpty else { return }
        for uuid in known where characteristics[uuid] == nil {
            resume(.discover, .failure(RingLinkError.missingCharacteristic(uuid.uuidString)))
            return
        }
        // Notifications on the two notify characteristics only. A restored peripheral can already have
        // notifications enabled; calling setNotifyValue(true) again is a no-op that sends no callback.
        pendingNotifyUUIDs.removeAll()
        for uuid in [Self.uartNotifyUUID, Self.v2NotifyUUID] {
            if let characteristic = characteristics[uuid], !characteristic.isNotifying {
                pendingNotifyUUIDs.insert(uuid)
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        if pendingNotifyUUIDs.isEmpty {
            resume(.discover, .success(()))
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard peripheral == self.peripheral, waits.isWaiting(.discover),
              pendingNotifyUUIDs.contains(characteristic.uuid) else { return }
        if let error {
            resume(.discover, .failure(RingLinkError.discoveryFailed(error.localizedDescription)))
            return
        }
        guard characteristic.isNotifying else {
            resume(.discover, .failure(RingLinkError.discoveryFailed("notifications were not enabled")))
            return
        }
        pendingNotifyUUIDs.remove(characteristic.uuid)
        if pendingNotifyUUIDs.isEmpty {
            resume(.discover, .success(()))
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard peripheral == self.peripheral, error == nil, let value = characteristic.value else { return }
        if characteristic.uuid == Self.uartNotifyUUID {
            deliver(.uart([UInt8](value)))
        } else if characteristic.uuid == Self.v2NotifyUUID {
            deliver(.bigData([UInt8](value)))
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard peripheral == self.peripheral else { return }
        if let error {
            resume(.write, .failure(RingLinkError.writeFailed(error.localizedDescription)))
        } else {
            resume(.write, .success(()))
        }
    }

    /// The answer to `readSignal`: the read that is parked takes it, as a reading when there is no error and
    /// as nil when there is one. With no read parked (it timed out) the answer is dropped. Whether the value
    /// is a valid reading is judged by Ring nearby's rules, not here.
    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard peripheral == self.peripheral else { return }
        let reader: OneShot<Int?>? = waits.take(.signal)
        reader?.resume(.success(error == nil ? RSSI.intValue : nil))
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        resume(.ready, .success(()))
    }
}
#endif
