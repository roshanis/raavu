// RingSyncTests: the waits the phone's Bluetooth link is built on (LinkWaits), tested without Bluetooth.
// The link parks one waiter per kind of call; a callback, the timeout or a task cancel ends it. These
// tests pin down the rules the link relies on:
// - a wait that ended by timeout or cancel leaves no waiter behind (a stale connect waiter once kept the
//   automatic "connect when the ring is in range" from ever arming again, because it arms only while no
//   connect is waiting);
// - a wait that must always happen (letting the ring go) runs even in a task that is already cancelled.
import Foundation
import XCTest
@testable import RingSync

final class LinkWaitsTests: XCTestCase {
    private func makeWaits() -> LinkWaits {
        LinkWaits(queue: DispatchQueue(label: "test.linkwaits"))
    }

    /// Waits (briefly, in real time) until `slot` holds a waiter.
    private func waitUntilParked(_ waits: LinkWaits, _ slot: LinkWaitSlot) async throws {
        for _ in 0..<500 {
            if waits.sync({ waits.isWaiting(slot) }) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("nothing was parked in \(slot)")
    }

    func testATimedOutConnectLeavesNoWaiterSoThePendingConnectCanArm() async {
        let waits = makeWaits()
        do {
            try await waits.perform(timeout: .milliseconds(30), onTimeout: .failure(RingLinkError.ringNotFound)) {
                (shot: OneShot<Void>) in
                waits.park(shot, in: .connect)   // scanning for the ring, which never shows up
            }
            XCTFail("the wait should have timed out")
        } catch {
            XCTAssertEqual(error as? RingLinkError, .ringNotFound)
        }
        // The link arms its pending connect only while no connect is waiting.
        XCTAssertFalse(waits.sync { waits.isWaiting(.connect) })
        XCTAssertTrue(waits.sync { waits.occupiedSlots.isEmpty })
    }

    func testTheTimeoutRunsTheCleanup() async {
        let waits = makeWaits()
        let cleaned = CancelFlag()
        let value: Int? = try? await waits.perform(timeout: .milliseconds(20), onTimeout: .success(7)) {
            (shot: OneShot<Int>) in
            waits.park(shot, in: .event)
        } cleanup: {
            cleaned.set()
        }
        XCTAssertEqual(value, 7)
        XCTAssertTrue(cleaned.isSet)
        XCTAssertFalse(waits.sync { waits.isWaiting(.event) })
    }

    func testACancelledWaitLeavesNoWaiter() async throws {
        let waits = makeWaits()
        let task = Task {
            try await waits.perform(timeout: .seconds(30), onTimeout: .success(())) { (shot: OneShot<Void>) in
                waits.park(shot, in: .write)
            }
        }
        try await waitUntilParked(waits, .write)
        task.cancel()
        do {
            try await task.value
            XCTFail("the wait should have been cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(waits.sync { waits.isWaiting(.write) })
    }

    func testACallbackTakesItsWaiter() async throws {
        let waits = makeWaits()
        let task = Task {
            try await waits.perform(timeout: .seconds(30), onTimeout: .success(0)) { (shot: OneShot<Int>) in
                waits.park(shot, in: .discover)
            }
        }
        try await waitUntilParked(waits, .discover)
        waits.queue.async {
            let waiter: OneShot<Int>? = waits.take(.discover)
            waiter?.resume(.success(42))
        }
        let value = try await task.value
        XCTAssertEqual(value, 42)
        XCTAssertFalse(waits.sync { waits.isWaiting(.discover) })
    }

    func testAWaitThatMustHappenRunsInACancelledTask() async throws {
        // Letting the ring go: the sync's task may already be cancelled (background time ran out).
        let waits = makeWaits()
        let started = CancelFlag()
        let task = Task { () async throws -> Void in
            withUnsafeCurrentTask { task in if let task { task.cancel() } }
            XCTAssertTrue(Task.isCancelled)
            try await waits.perform(timeout: .milliseconds(500), onTimeout: .success(()), cancellable: false) {
                (shot: OneShot<Void>) in
                started.set()                     // the link asks the system to drop the connection here
                waits.park(shot, in: .disconnect)
                waits.queue.asyncAfter(deadline: .now() + .milliseconds(20)) {
                    let waiter: OneShot<Void>? = waits.take(.disconnect)
                    waiter?.resume(.success(()))  // the system confirms the disconnect
                }
            }
        }
        try await task.value
        XCTAssertTrue(started.isSet)
        XCTAssertFalse(waits.sync { waits.isWaiting(.disconnect) })
    }

    func testAnOrdinaryWaitInACancelledTaskNeverStarts() async {
        // The other waits stop at once in a cancelled task, without running their start block.
        let waits = makeWaits()
        let started = CancelFlag()
        let task = Task { () async throws -> Void in
            withUnsafeCurrentTask { task in if let task { task.cancel() } }
            try await waits.perform(timeout: .seconds(30), onTimeout: .success(())) { (shot: OneShot<Void>) in
                started.set()
                shot.resume(.success(()))
            }
        }
        do {
            try await task.value
            XCTFail("the wait should have been cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(started.isSet)
    }

    func testAFinishedWaiterLeftInASlotDoesNotCount() {
        let waits = makeWaits()
        let shot = OneShot<Void>()
        shot.resume(.success(()))
        waits.sync {
            waits.park(shot, in: .connect)
            XCTAssertFalse(waits.isWaiting(.connect))
            XCTAssertTrue(waits.occupiedSlots.isEmpty)
        }
    }

    func testReleaseEmptiesOnlyThatWaitersSlot() {
        let waits = makeWaits()
        let a = OneShot<Void>()
        let b = OneShot<Void>()
        waits.sync {
            waits.park(a, in: .write)
            waits.park(b, in: .event)
            waits.release(a)
            XCTAssertEqual(waits.occupiedSlots, [.event])
        }
    }

    func testTheSlots() {
        // One slot per kind of call; `signal` is Ring nearby's signal-strength read.
        XCTAssertEqual(LinkWaitSlot.allCases, [.power, .connect, .discover, .write, .ready, .event, .disconnect, .signal])
    }

    func testASignalReadIsTakenAsAReading() async throws {
        // The answer to a signal read: the callback takes the read's waiter as a reading (`OneShot<Int?>`).
        let waits = makeWaits()
        let task = Task {
            try await waits.perform(timeout: .seconds(30), onTimeout: .success(nil)) { (shot: OneShot<Int?>) in
                waits.park(shot, in: .signal)
            }
        }
        try await waitUntilParked(waits, .signal)
        waits.queue.async {
            let reader: OneShot<Int?>? = waits.take(.signal)
            reader?.resume(.success(-63))
        }
        let value = try await task.value
        XCTAssertEqual(value, -63)
        XCTAssertFalse(waits.sync { waits.isWaiting(.signal) })
    }

    func testASignalReadEndedByADropFailsWithNotConnected() async throws {
        // A drop during a read: the read's own waiter is taken as a reading and failed with `notConnected`.
        let waits = makeWaits()
        let task = Task {
            try await waits.perform(timeout: .seconds(30), onTimeout: .success(nil)) { (shot: OneShot<Int?>) in
                waits.park(shot, in: .signal)
            }
        }
        try await waitUntilParked(waits, .signal)
        waits.queue.async {
            let reader: OneShot<Int?>? = waits.take(.signal)
            reader?.resume(.failure(RingLinkError.notConnected))
        }
        do {
            _ = try await task.value
            XCTFail("the read should have failed")
        } catch {
            XCTAssertEqual(error as? RingLinkError, .notConnected)
        }
        XCTAssertTrue(waits.sync { waits.occupiedSlots.isEmpty })
    }

    func testATimedOutSignalReadLeavesNothingForALateAnswer() async throws {
        // A read that timed out gives nil and empties its slot, so an answer that comes later finds no read
        // to take it and is dropped.
        let waits = makeWaits()
        let value: Int? = try await waits.perform(timeout: .milliseconds(20), onTimeout: .success(nil)) {
            (shot: OneShot<Int?>) in
            waits.park(shot, in: .signal)
        }
        XCTAssertNil(value)
        let late: OneShot<Int?>? = waits.sync { waits.take(.signal) }
        XCTAssertNil(late)
    }

    func testAVoidTakeOfASignalReadEmptiesTheSlotWithoutResumingIt() async throws {
        // Why the link never ends a signal read through its `Void` helper: that helper takes the slot as a
        // `OneShot<Void>`, which empties it but gets nil for a read, so the read waits out its timeout.
        let waits = makeWaits()
        let task = Task {
            try await waits.perform(timeout: .milliseconds(300), onTimeout: .success(nil)) { (shot: OneShot<Int?>) in
                waits.park(shot, in: .signal)
            }
        }
        try await waitUntilParked(waits, .signal)
        let wrong: OneShot<Void>? = waits.sync { waits.take(.signal) }
        XCTAssertNil(wrong)
        XCTAssertTrue(waits.sync { waits.occupiedSlots.isEmpty })
        let value = try await task.value
        XCTAssertNil(value)   // ended only by its timeout
    }

    func testSyncRunsInlineWhenAlreadyOnTheQueue() {
        let waits = makeWaits()
        let value = waits.queue.sync { waits.sync { 5 } }   // would deadlock with a plain queue.sync
        XCTAssertEqual(value, 5)
        XCTAssertFalse(waits.isOnQueue)
    }

    /// The scheduled timeout lets go of the wait as soon as the wait is over, not at its deadline: Dispatch keeps a
    /// cancelled item until then, and here that is ten minutes away.
    func testAFinishedOrCancelledWaitIsNotHeldByItsTimeout() async throws {
        final class Held: @unchecked Sendable {}
        let waits = makeWaits()
        for cancelled in [false, true] {
            var held: Held? = Held()
            weak var seen = held
            let task: Task<Int, Error> = { [held] in
                Task { [held] in
                    try await waits.perform(timeout: .seconds(600), onTimeout: .success(0)) { (waiter: OneShot<Int>) in
                        waits.park(waiter, in: .discover)
                    } cleanup: { _ = held }
                }
            }()
            held = nil
            try await waitUntilParked(waits, .discover)
            guard waits.sync({ waits.isWaiting(.discover) }) else { return task.cancel() }
            XCTAssertNotNil(seen)
            if cancelled {
                task.cancel()
            } else {
                waits.sync { (waits.take(.discover) as OneShot<Int>?)?.resume(.success(7)) }
            }
            _ = await task.result
            for _ in 0..<500 where seen != nil { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertNil(seen, "cancelled: \(cancelled)")
        }
    }

    func testOneShotCancelsAttachedTimerOnEarlyResumeAndRejectsLateTimer() async throws {
        let fired = CancelFlag()
        let shot = OneShot<Int>()
        let timer = DispatchWorkItem { fired.set() }
        shot.attachTimer(timer)
        XCTAssertFalse(timer.isCancelled)
        shot.resume(.success(11))
        XCTAssertTrue(shot.isDone)
        XCTAssertTrue(timer.isCancelled)

        let lateTimer = DispatchWorkItem { fired.set() }
        shot.attachTimer(lateTimer)
        XCTAssertTrue(lateTimer.isCancelled)

        // End-to-end through LinkWaits.perform: an early callback cancels the timeout work item so
        // cleanup never fires after the deadline passes.
        let waits = makeWaits()
        let cleaned = CancelFlag()
        let value = try await waits.perform(timeout: .milliseconds(50), onTimeout: .success(0)) {
            (waiter: OneShot<Int>) in
            waits.park(waiter, in: .discover)
            waits.queue.asyncAfter(deadline: .now() + .milliseconds(5)) {
                let taken: OneShot<Int>? = waits.take(.discover)
                taken?.resume(.success(77))
            }
        } cleanup: {
            cleaned.set()
        }
        XCTAssertEqual(value, 77)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(cleaned.isSet)
        XCTAssertFalse(fired.isSet)
    }
}
