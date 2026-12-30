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
            // A try ends only with `keep` or `drop`: an empty pin saved meanwhile would send the next one
            // straight to the phone's store.
            if trial == nil { kept.save(pin) } else if let pin { trial = pin }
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

    /// Whether the ring being tried, with what the link learned about it, is another ring than the one chosen
    /// before; nil when none was chosen before or none is being tried. Asked right before `keep`: a paired ring
    /// can be tapped without its address, and the try can still learn that it is the old one.
    public func triesAnotherRing() -> Bool? {
        lock.withLock {
            guard let trial, let before = kept.load() else { return nil }
            return !before.isSameRing(as: trial)
        }
    }

    /// Ends the try. The phone's store still holds what it held before.
    public func drop() {
        lock.withLock { trial = nil }
    }
}

/// How trying a ring ended.
public enum RingTryoutEnd: Equatable, Sendable {
    /// Connected, and it has the ring's two services. The connection is open. After `run` the try is still on:
    /// the caller keeps the ring (`TrialPinStore.keep`) and syncs, or lets it go. After `choose` its `keep` has run.
    case reached
    /// It could not be connected to, or it is not a ring of this kind. It was let go and the try dropped.
    case notReached(RingLinkError)
    /// Stopped: the person tapped Cancel, or the background time ran out. It was let go and the try dropped.
    case cancelled
}

/// Tries the ring a person tapped: connect, then find the ring's two services. No request is written to it.
public enum RingTryout {
    /// Tries `pin` and calls `keep` when it answered. The app can stop the try on the main actor while its
    /// result is on the way there (the background time ran out), so whether it was stopped is asked once more
    /// right before `keep`, with nothing in between. A stopped try lets the ring go and leaves the ring chosen
    /// before as it was.
    @MainActor
    public static func choose(_ pin: RingPin, link: any RingLink, pins: TrialPinStore,
                              timeouts: SyncTimeouts = .standard, keep: @MainActor () -> Void) async -> RingTryoutEnd {
        await settle(run(pin, link: link, pins: pins, timeouts: timeouts), link: link, pins: pins, keep: keep)
    }

    /// `choose`'s decision, once `run`'s result has reached the main actor.
    @MainActor
    static func settle(_ end: RingTryoutEnd, link: any RingLink, pins: TrialPinStore,
                       keep: @MainActor () -> Void) async -> RingTryoutEnd {
        guard end == .reached else { return end }
        guard !Task.isCancelled else {
            await link.disconnect()
            pins.drop()
            return .cancelled
        }
        keep()
        return .reached
    }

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
