// RingSync: choosing a ring. The ring a person taps is tried first and kept only once it has answered.
//
// Until then the pin on the phone is the one from before (or none), so a wrong tap, a ring that is held
// elsewhere or a device that only looks like a ring changes nothing. The Bluetooth link reads its pin through
// `TrialPinStore`, so the try goes through the same search and the same checks (promise R3) as every sync.
import Foundation

/// The pin store the Bluetooth link uses: the phone's own, except while a ring is being tried. Then the link
/// sees the ring being tried, and what it learns about that ring goes with it, not into the phone's store.
public final class TrialPinStore: RingPinStore, @unchecked Sendable {
    private let lock = NSLock()
    private let kept: RingPinStore
    private var trial: RingPin?

    public init(_ kept: RingPinStore) {
        self.kept = kept
    }

    public func load() -> RingPin? {
        lock.withLock { trial ?? kept.load() }
    }

    public func save(_ pin: RingPin?) {
        lock.withLock {
            if trial != nil { trial = pin } else { kept.save(pin) }
        }
    }

    /// Tries `pin`: the link sees it from now on. Nothing is written to the phone's store.
    public func begin(_ pin: RingPin) {
        lock.withLock { trial = pin }
    }

    /// Keeps the ring that was tried, with what the link learned about it. Nothing happens without a try.
    public func keep() {
        lock.withLock {
            guard let trial else { return }
            kept.save(trial)
            self.trial = nil
        }
    }

    /// Ends the try. The phone's store still holds what it held before.
    public func drop() {
        lock.withLock { trial = nil }
    }
}

/// How trying a ring ended.
public enum RingTryoutEnd: Equatable, Sendable {
    /// Connected, and it has the ring's two services. The connection is open and the try is still on: the
    /// caller keeps the ring (`TrialPinStore.keep`) and syncs, or lets it go.
    case reached
    /// It could not be connected to, or it is not a ring of this kind. It was let go and the try dropped.
    case notReached(RingLinkError)
    /// Stopped by the app. It was let go and the try dropped.
    case cancelled
}

/// Tries the ring a person tapped: connect, then find the ring's two services. No request is written to it.
public enum RingTryout {
    public static func run(_ pin: RingPin, link: any RingLink, pins: TrialPinStore,
                           timeouts: SyncTimeouts = .standard) async -> RingTryoutEnd {
        pins.begin(pin)
        let end = await reach(link, timeouts)
        if end != .reached {
            // The link lets go even when this task was cancelled.
            await link.disconnect()
            pins.drop()
        }
        return end
    }

    private static func reach(_ link: any RingLink, _ timeouts: SyncTimeouts) async -> RingTryoutEnd {
        do {
            try Task.checkCancellation()
            try await link.connect(timeout: timeouts.connect)
            try Task.checkCancellation()
            try await link.discover(timeout: timeouts.discovery)
            try Task.checkCancellation()
            return .reached
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            return .notReached(error as? RingLinkError ?? .connectFailed("\(error)"))
        }
    }
}
