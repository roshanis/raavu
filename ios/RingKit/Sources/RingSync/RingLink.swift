// RingSync: the transport the sync engine talks through, and the clock it measures waits with.
// Source of truth: docs/PROTOCOL.md §1 (the UART and V2 services and their characteristics) and the
// RingKit API (a write is a `GuardedWrite`, which only `PacketGuard.prepare` makes).
//
// A link connects to one ring, finds the UART and V2 characteristics, turns on their notifications,
// writes guarded requests, hands notifications to the engine one at a time and disconnects. It never
// builds bytes of its own. `CoreBluetoothLink` is the phone's link; `FakeRing` is the scripted one the
// tests use on Linux and in the Simulator. `RingHeldLink` (a connect only through the link iOS already
// holds) and `RingSignalReading` (a read of the ring's signal strength) are separate protocols for the
// Ring nearby run (`NearbyCheckRun`), so the sync engine, which takes any `RingLink`, can reach neither.
import Foundation
import RingGuard
import RingProtocol

/// One thing the link saw after connecting.
public enum RingLinkEvent: Sendable, Equatable {
    /// A notification on the UART notify characteristic (`6E400003`), as received.
    case uart([UInt8])
    /// A notification on the V2 notify characteristic (`DE5BF729`): one chunk of a big-data frame.
    case bigData([UInt8])
    /// The ring disconnected (or the system dropped the link). The text says why, when known.
    case disconnected(String?)
}

/// Why a link call failed.
public enum RingLinkError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Bluetooth is off, not allowed for this app, or not supported. The text says which.
    case bluetoothUnavailable(String)
    /// This app is not allowed to use Bluetooth (the person said no, or Settings turned it off for the app).
    case bluetoothNotAllowed
    /// No ring is pinned yet: the app shows its "choose your ring" list first.
    case noPinnedRing
    /// The pinned ring was not reached before the timeout: not seen advertising, or seen but the connection
    /// to it took too long.
    case ringNotFound
    /// Another ring is paired to this phone: iOS holds a ring connected that is not the pinned one (or the
    /// pin has no identifier for this phone), and the pinned ring was not reached. The pinned ring itself
    /// held by iOS is normal and never this error: the link syncs through it. A ring held by another
    /// device (a Mac) is not seen this way: it just doesn't advertise, so the connect ends with
    /// `ringNotFound`.
    case heldBySystem
    /// The chosen ring was not reached, but a device this phone does not know as that ring carried its
    /// address (`RingSighting.lookalike`). Nothing was connected; the person chooses the ring again.
    case ringNotRecognised
    /// The connection did not finish before the timeout.
    case connectTimedOut
    /// The system reported a failed connection.
    case connectFailed(String)
    /// Service or characteristic discovery, or turning on notifications, failed or timed out.
    case discoveryFailed(String)
    /// A UART or V2 characteristic is missing after discovery.
    case missingCharacteristic(String)
    /// A call that needs a connection was made without one.
    case notConnected
    /// The system reported a failed write.
    case writeFailed(String)
    /// A connect that may use only the link iOS already holds (`RingHeldLink.connectHeldOnly`): iOS did not
    /// hold the pinned ring when it was asked, so nothing was tried (no scan, no connect of any kind).
    case notHeldBySystem

    public var description: String {
        switch self {
        case .bluetoothUnavailable(let why): return "Bluetooth is not available (\(why))"
        case .bluetoothNotAllowed: return "Bluetooth is not allowed for this app"
        case .noPinnedRing: return "no ring chosen yet"
        case .ringNotFound: return "the ring was not found nearby"
        case .heldBySystem: return "another ring is paired to this phone"
        case .ringNotRecognised: return "a device with the ring's address was seen, but this phone does not know it"
        case .connectTimedOut: return "the connection timed out"
        case .connectFailed(let why): return "the connection failed (\(why))"
        case .discoveryFailed(let why): return "the ring's services were not found (\(why))"
        case .missingCharacteristic(let which): return "the ring has no \(which) characteristic"
        case .notConnected: return "not connected"
        case .writeFailed(let why): return "a write failed (\(why))"
        case .notHeldBySystem: return "iOS does not hold the ring now; nothing was tried"
        }
    }
}

/// The transport for one sync. Calls come from one sync at a time, in order: `connect`, `discover`,
/// then any number of `write` and `nextEvent`, then `disconnect` (which is always called, also after a
/// failure or a cancel).
public protocol RingLink: AnyObject, Sendable {
    /// Finds the pinned ring and connects to it. Never asks the system to pair or bond; a link the system
    /// has already paired to the pinned ring is used as it is.
    func connect(timeout: Duration) async throws

    /// Discovers the UART and V2 services only (never every service), their write and notify
    /// characteristics, and turns notifications on for the two notify characteristics.
    func discover(timeout: Duration) async throws

    /// Writes one request the guard has passed, to the characteristic the guard named, in the write
    /// kind it named (UART without response, V2 with response; docs/PROTOCOL.md §1). `check` is asked
    /// after any wait for the ring to be ready and right before the bytes go out: when it says no, nothing
    /// is written and the answer is false.
    func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool

    /// The next notification or disconnect, in arrival order, or nil when nothing arrived within
    /// `timeout`. Events that arrive while nobody waits are kept for the next call.
    func nextEvent(timeout: Duration) async throws -> RingLinkEvent?

    /// The same with the moment the event reached the link, by the clock given to `stampArrivals`: it may have
    /// waited in the link's queue since. Without a clock `at` is nil.
    func nextArrival(timeout: Duration) async throws -> RingArrival?

    /// The phone's clock to stamp each event with as it reaches the link.
    func stampArrivals(with phoneNow: @escaping @Sendable () -> PhoneTime)

    /// Disconnect and return notifications still waiting when the queue closes.
    func disconnectAndDrain() async -> [RingLinkEvent]

    /// Disconnect, drain waiting notifications, and report whether the disconnect finished cleanly.
    func disconnectAndDrainResult() async -> LinkDrain

    /// Ends the connection, also when it is half set up. Safe to call more than once.
    func disconnect() async

    /// After a disconnect: whether a ring held at system level on this device kept the sync from the
    /// pinned ring (another ring is paired to this device). The pinned ring held by the system is normal
    /// and never reported. The Bluetooth link waits a few seconds before it asks, except after a sync that
    /// reached the pinned ring, which it answers at once (`false`). The engine does not ask
    /// after a cancelled sync.
    func checkSystemHold() async -> Bool
}

/// One event, and the phone's clock when it reached the link.
public struct RingArrival: Sendable {
    public var event: RingLinkEvent
    public var at: PhoneTime?

    public init(event: RingLinkEvent, at: PhoneTime?) {
        self.event = event
        self.at = at
    }
}

/// Result of disconnecting and draining queued events. `completed` is false when the disconnect wait
/// timed out or the connection was cut short without finishing the drain, so late packets (such as a
/// delayed `0x81` clock rejection) could still have been on the way.
public struct LinkDrain: Sendable, Equatable {
    public var events: [RingLinkEvent]
    public var completed: Bool

    public init(events: [RingLinkEvent], completed: Bool = true) {
        self.events = events
        self.completed = completed
    }
}

extension RingLink {
    public func disconnectAndDrain() async -> [RingLinkEvent] {
        await disconnect()
        return []
    }

    public func disconnectAndDrainResult() async -> LinkDrain {
        LinkDrain(events: await disconnectAndDrain(), completed: true)
    }

    /// For a link that keeps no arrival times.
    public func nextArrival(timeout: Duration) async throws -> RingArrival? {
        try await nextEvent(timeout: timeout).map { RingArrival(event: $0, at: nil) }
    }

    public func stampArrivals(with phoneNow: @escaping @Sendable () -> PhoneTime) {}

    /// Writes one request with no last check.
    public func write(_ request: GuardedWrite) async throws {
        _ = try await write(request, onlyIf: { true })
    }
}

/// A link that can also connect through the link iOS already holds with the pinned ring, and only through
/// it. Kept apart from `RingLink`, so the sync engine (which takes any `RingLink`) cannot reach it.
public protocol RingHeldLink: RingLink {
    /// Connects only through the link iOS already holds with the pinned ring. Never scans, never connects
    /// by identifier. Throws `notHeldBySystem` at once when iOS does not hold the ring, and a Bluetooth error
    /// (`bluetoothUnavailable`, `bluetoothNotAllowed`) when Bluetooth is off or not allowed, or, on the
    /// Bluetooth link, still not on after waiting up to 5 s for it to start.
    func connectHeldOnly(timeout: Duration) async throws
}

/// A held link that can also read the ring's signal strength. Kept apart from `RingLink`, so the sync
/// engine (which takes any `RingLink`) cannot reach it; only Ring nearby's run (`NearbyCheckRun`) reads it.
public protocol RingSignalReading: RingHeldLink {
    /// One reading of the ring's signal strength on the app's own connection, in dBm, or nil when
    /// none came within `timeout`. No command is sent to the ring. Throws `notConnected` without a connection.
    func readSignal(timeout: Duration) async throws -> Int?
}

/// A monotonic clock for timeouts and durations. The engine never reads the wall clock for waiting.
public protocol SyncClock: Sendable {
    /// Time since an arbitrary fixed start.
    var elapsed: Duration { get }
}

/// The real monotonic clock.
public struct SystemSyncClock: SyncClock {
    private let start: ContinuousClock.Instant

    public init() {
        start = ContinuousClock.now
    }

    public var elapsed: Duration { ContinuousClock.now - start }
}

/// A clock that moves only when told to. `FakeRing` moves it while the engine "waits", so tests of
/// timeouts and stalls run instantly and always give the same result.
public final class VirtualClock: SyncClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Duration = .zero

    public init() {}

    public var elapsed: Duration {
        lock.lock()
        defer { lock.unlock() }
        return now
    }

    /// Moves the clock forward by `step` (never backwards).
    public func advance(by step: Duration) {
        lock.lock()
        defer { lock.unlock() }
        if step > .zero { now += step }
    }

    /// Moves the clock forward to `time`, if it is later than now.
    public func advance(to time: Duration) {
        lock.lock()
        defer { lock.unlock() }
        if time > now { now = time }
    }
}
