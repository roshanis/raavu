// RingSyncTests: a gate that lets a test hold a stub link at one point.
import Foundation

/// A one-way gate for the stub link: `wait()` suspends until `open()`; `arrival()` returns once someone
/// waits (or once the stub reaches the point that it marks).
final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var arrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// Marks the arrival without waiting.
    func arrive() {
        lock.lock()
        arrived = true
        let woken = watchers
        watchers = []
        lock.unlock()
        woken.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            arrived = true
            let woken = watchers
            watchers = []
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
            woken.forEach { $0.resume() }
        }
    }

    func arrival() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if arrived {
                lock.unlock()
                continuation.resume()
            } else {
                watchers.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let woken = waiters
        waiters = []
        lock.unlock()
        woken.forEach { $0.resume() }
    }
}
