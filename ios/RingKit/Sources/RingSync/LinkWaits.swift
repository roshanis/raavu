// RingSync: the waits behind a link whose answers come back as callbacks on one serial queue.
// The phone's Bluetooth link parks one waiter per kind of call (connect, discovery, a write, the next
// event, ...) and a callback resumes it. This file keeps the rules for those waits in one place, free of
// any Bluetooth framework, so they are tested on every platform:
// - a waiter is resumed at most once, by its callback, its timeout or a task cancel;
// - a timeout or a cancel also empties the waiter's slot, so a later call is never blocked by a stale
//   waiter (a timed-out connect once kept the pending connect from ever arming again);
// - a wait that must always do its work (letting the ring go) can ignore task cancellation, so its
//   start block runs even in a task that is already cancelled.
import Foundation

/// Which link call a parked waiter belongs to. A slot holds at most one waiter. `signal` is Ring nearby's
/// signal-strength read; its waiter is a `OneShot<Int?>`, so a callback must take it with that type.
public enum LinkWaitSlot: Hashable, Sendable, CaseIterable {
    case power, connect, discover, write, ready, event, disconnect, signal
}

/// A waiter a slot can hold.
public protocol LinkWaiter: AnyObject {
    var isDone: Bool { get }
}

/// One serial queue, the waiter slots, and `perform`, which runs a start block on the queue and waits for
/// the waiter it is given to be resumed. Slots are touched only on the queue.
public final class LinkWaits: @unchecked Sendable {
    public let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var slots: [LinkWaitSlot: any LinkWaiter] = [:]

    public init(queue: DispatchQueue) {
        self.queue = queue
        queue.setSpecific(key: queueKey, value: 1)
    }

    /// Whether the caller is running on the queue.
    public var isOnQueue: Bool { DispatchQueue.getSpecific(key: queueKey) != nil }

    /// Runs `body` on the queue and returns its result: inline when already on the queue, otherwise with
    /// `queue.sync`, so it never deadlocks on its own queue.
    public func sync<T>(_ body: () throws -> T) rethrows -> T {
        if isOnQueue { return try body() }
        return try queue.sync(execute: body)
    }

    // MARK: - Slots (on the queue)

    /// Parks `waiter` in `slot`, replacing whatever was there.
    public func park(_ waiter: any LinkWaiter, in slot: LinkWaitSlot) {
        slots[slot] = waiter
    }

    /// Whether a waiter that is still waiting sits in `slot`. A finished one found there is dropped.
    public func isWaiting(_ slot: LinkWaitSlot) -> Bool {
        guard let waiter = slots[slot] else { return false }
        if waiter.isDone {
            slots[slot] = nil
            return false
        }
        return true
    }

    /// Takes the waiter out of `slot`, for the callback that resumes it. Nil when the slot is empty or holds
    /// a waiter of another type.
    public func take<T: Sendable>(_ slot: LinkWaitSlot) -> OneShot<T>? {
        guard let waiter = slots.removeValue(forKey: slot) else { return nil }
        return waiter as? OneShot<T>
    }

    /// Empties every slot that holds this exact waiter.
    public func release(_ waiter: any LinkWaiter) {
        for (slot, held) in slots where held === waiter {
            slots[slot] = nil
        }
    }

    /// The slots that hold a waiter (for tests).
    public var occupiedSlots: Set<LinkWaitSlot> {
        Set(slots.keys)
    }

    // MARK: - Waiting

    /// Runs `start` on the queue and waits until the `OneShot` it is given is resumed: by a callback, by the
    /// timeout (which runs `cleanup`, empties the waiter's slot and resumes it with `onTimeout`) or, when
    /// `cancellable`, by task cancellation (which does the same with `CancellationError`).
    ///
    /// With `cancellable: false` the wait ignores task cancellation: `start` runs even when the task is
    /// already cancelled, and only the callback or the timeout ends the wait. Letting the ring go uses it.
    public func perform<T: Sendable>(timeout: Duration, onTimeout: Result<T, Error>, cancellable: Bool = true,
                                     _ start: @escaping @Sendable (OneShot<T>) -> Void,
                                     cleanup: @escaping @Sendable () -> Void = {}) async throws -> T {
        let shot = OneShot<T>()
        let wait: @Sendable () async throws -> T = {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                self.queue.async {
                    shot.install(continuation)
                    if shot.isDone { return }
                    let deadline = DispatchTime.now() + LinkWaits.interval(timeout)
                    let action = TimeoutAction { self.end(shot, with: onTimeout, cleanup: cleanup) }
                    let timer = DispatchWorkItem { action.run() }
                    shot.attachTimer(timer, action: action)
                    self.queue.asyncAfter(deadline: deadline, execute: timer)
                    start(shot)
                }
            }
        }
        guard cancellable else { return try await wait() }
        return try await withTaskCancellationHandler(operation: wait, onCancel: {
            self.queue.async {
                self.end(shot, with: .failure(CancellationError()), cleanup: cleanup)
            }
        })
    }

    /// Ends a wait that its callback has not ended: cleanup, empty its slot, resume it. On the queue.
    private func end<T: Sendable>(_ shot: OneShot<T>, with result: Result<T, Error>, cleanup: () -> Void) {
        guard !shot.isDone else { return }
        cleanup()
        release(shot)
        shot.resume(result)
    }

    public static func interval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        let nanos = seconds * 1_000_000_000 + attoseconds / 1_000_000_000
        return .nanoseconds(Int(clamping: max(0, nanos)))
    }
}

/// What a wait does when its time is up. Dispatch keeps a cancelled work item, and all it holds, until its
/// deadline; so the item holds only this, and ending the wait early empties it. Used on the link's queue only.
final class TimeoutAction: @unchecked Sendable {
    private var body: (() -> Void)?
    init(_ body: @escaping () -> Void) { self.body = body }
    func run() { body?() }
    func forget() { body = nil }
}

/// A continuation that is resumed at most once, from the link's queue. A result that comes before the
/// continuation is installed (a cancel racing the start) is kept and delivered on install.
public final class OneShot<T: Sendable>: LinkWaiter, @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Error>?
    private var stored: Result<T, Error>?
    private var timer: DispatchWorkItem?
    private var timeout: TimeoutAction?
    public private(set) var isDone = false

    func attachTimer(_ workItem: DispatchWorkItem, action: TimeoutAction? = nil) {
        if isDone {
            workItem.cancel()
            action?.forget()
        } else {
            timer = workItem
            timeout = action
        }
    }

    func install(_ continuation: CheckedContinuation<T, Error>) {
        if let stored {
            continuation.resume(with: stored)
            self.stored = nil
        } else {
            self.continuation = continuation
        }
    }

    public func resume(_ result: Result<T, Error>) {
        guard !isDone else { return }
        isDone = true
        timer?.cancel()
        timer = nil
        timeout?.forget()
        timeout = nil
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            stored = result
        }
    }
}
