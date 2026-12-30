// RingSync: Ring nearby's run (reads the ring's signal strength on the phone; sends nothing to the ring).
// Source of truth: the Ring nearby design, 5.2 steps 3 to 5, 5.3 and 5.5, and the RingKit API.
//
// Over a `RingSignalReading` link: connect only through the link iOS already holds with the pinned ring
// (`connectHeldOnly`), then read the signal strength once at a time until the session ends, then let the
// ring go. It discovers nothing, subscribes to nothing and writes nothing: no request goes through the
// guard, because none is made. Each read waits at most `readTimeout`; the next read is asked for
// `readInterval` after the previous answer, or `quietAfterTimeout` after a read that timed out, so a late
// answer finds no read waiting. Between reads it waits on the link's events, so a drop is seen at once;
// any notification that comes is dropped. Before it counts a miss, it looks once, without waiting, for a
// drop the link has already queued: a read that ended without a reading just before the link reported a
// drop then ends the run `.linkDropped`, even when it would have been the last miss. Each read's raw value
// (or nil) goes to `onReading` with the time since the run started; the app judges the readings
// (`SignalTrend` in RingDiaryCore). Nothing is stored.
//
// `sessionLength` and `validRange` are also in RingDiaryCore (`NearbyPolicy.sessionSeconds`, for the time left on
// the page, and `SignalTrend.validRange`). RingSync cannot see RingDiaryCore, so `tests/test_ringkit_rules.py`
// checks that both say the same.
import Foundation

/// How a Ring nearby run ended (the design's 5.5). The app turns it into RingDiaryCore's `NearbyEnd`.
public enum NearbyCheckEnd: Sendable, Equatable {
    /// `sessionLength` passed since the run started.
    case timeUp
    /// iOS did not hold the pinned ring when the run asked (`RingLinkError.notHeldBySystem`): nothing was
    /// tried and nothing was read.
    case notHeld
    /// The held-link connect failed or took longer than `connectTimeout`. Nothing was read.
    case notReached(RingLinkError)
    /// The link dropped: a `.disconnected` event (between reads, or queued when a read missed), or a read
    /// that failed with `notConnected`.
    case linkDropped
    /// `maxMisses` reads in a row gave no valid reading, and no drop was queued after the last of them.
    case signalUnreadable
    /// The run was cancelled (`cancel()`, or the task running it was cancelled).
    case cancelled
    /// This run object was already running; nothing was done.
    case alreadyRunning
}

/// What one Ring nearby run did.
public struct NearbyCheckResult: Sendable, Equatable {
    public let end: NearbyCheckEnd
    /// How many signal reads the run asked the link for: each `readSignal` call counts once, whatever it
    /// gave (a reading, nil, an error), also the one a stop cut short.
    public let reads: Int
    /// On the run's clock, from the start of `run()` to the moment the link had let the ring go (after
    /// `disconnect()` returned). Zero for `.alreadyRunning`.
    public let duration: Duration

    public init(end: NearbyCheckEnd, reads: Int, duration: Duration) {
        self.end = end
        self.reads = reads
        self.duration = duration
    }
}

/// Runs one Ring nearby session per `run()`.
public actor NearbyCheckRun {
    /// The readings that count, in dBm (RingDiaryCore's `SignalTrend.validRange`). Anything else is a miss
    /// here, and is still handed to `onReading` as it came.
    public static let validRange: ClosedRange<Int> = -110 ... -1

    public nonisolated let link: any RingSignalReading
    public nonisolated let connectTimeout: Duration
    public nonisolated let sessionLength: Duration
    public nonisolated let readInterval: Duration
    public nonisolated let quietAfterTimeout: Duration
    public nonisolated let readTimeout: Duration
    public nonisolated let maxMisses: Int

    private let clock: any SyncClock
    private let onReading: @Sendable (Int?, Duration) -> Void
    private let control = NearbyCheckControl()
    private var running = false
    /// The reads the current run asked for.
    private var reads = 0

    /// - Parameters:
    ///   - clock: the monotonic clock for the session and the waits; `FakeRing` passes its virtual clock.
    ///   - connectTimeout: the longest wait for the held-link connect.
    ///   - sessionLength: the run ends this long after it started; no read starts at or after it.
    ///   - readInterval: the next read is asked for this long after the previous answer.
    ///   - quietAfterTimeout: after a read that timed out, the next read is asked for this long after the
    ///     timeout instead.
    ///   - readTimeout: the longest wait for one reading.
    ///   - maxMisses: this many misses in a row end the run with `.signalUnreadable`. A miss (nil, an error
    ///     other than `notConnected` or a cancel, or a value outside `validRange`) is counted only after one
    ///     look without waiting (`nextEvent(timeout: .zero)`) found no drop queued.
    ///   - onReading: called once for each read the run goes on from (and for the miss that ends it), with
    ///     the value as the link gave it (nil for no answer or an error) and the time since the run started,
    ///     on `clock`. Not called for a miss that found a drop queued. Never called once the run has ended.
    public init(link: any RingSignalReading, clock: any SyncClock = SystemSyncClock(),
                connectTimeout: Duration = .seconds(20), sessionLength: Duration = .seconds(180),
                readInterval: Duration = .seconds(1), quietAfterTimeout: Duration = .seconds(3),
                readTimeout: Duration = .seconds(2), maxMisses: Int = 5,
                onReading: @escaping @Sendable (Int?, Duration) -> Void) {
        self.link = link
        self.clock = clock
        self.connectTimeout = connectTimeout
        self.sessionLength = sessionLength
        self.readInterval = readInterval
        self.quietAfterTimeout = quietAfterTimeout
        self.readTimeout = readTimeout
        self.maxMisses = maxMisses
        self.onReading = onReading
    }

    /// Asks the running session to stop. It stops at once, also while connecting, while a read is in
    /// flight or while waiting between reads, lets the ring go and reports `.cancelled`, unless the wait
    /// the cancel landed in had already seen the link drop (then `.linkDropped`).
    /// A cancel before `run` starts cancels that run.
    public nonisolated func cancel() {
        control.cancel()
    }

    /// The held-link connect, the reads until the session ends, then `disconnect()`. Never throws. The link
    /// is let go at the end of every run but `.alreadyRunning`, also after a failed connect or a cancel.
    public func run() async -> NearbyCheckResult {
        let started = clock.elapsed
        guard !running else {
            return NearbyCheckResult(end: .alreadyRunning, reads: 0, duration: .zero)
        }
        running = true
        defer {
            running = false
            control.clear()
        }
        reads = 0
        // The session runs in a task of its own, so `cancel()` can end the link's waits at once.
        let session = Task { await self.session(started: started) }
        control.started(session)
        let end = await withTaskCancellationHandler {
            await session.value
        } onCancel: {
            session.cancel()
        }
        // The link lets the ring go even when the task running this run was cancelled.
        await link.disconnect()
        return NearbyCheckResult(end: end, reads: reads, duration: clock.elapsed - started)
    }

    // MARK: - The session

    private func session(started: Duration) async -> NearbyCheckEnd {
        if isCancelled { return .cancelled }
        do {
            try await link.connectHeldOnly(timeout: connectTimeout)
        } catch RingLinkError.notHeldBySystem {
            return isCancelled ? .cancelled : .notHeld
        } catch let error as RingLinkError {
            return isCancelled ? .cancelled : .notReached(error)
        } catch {
            return isCancelled || error is CancellationError ? .cancelled : .notReached(.connectFailed("\(error)"))
        }
        let end = started + sessionLength
        var misses = 0
        while true {
            if isCancelled { return .cancelled }
            if clock.elapsed >= end { return .timeUp }
            reads += 1
            var reading: Int?
            var timedOut = false
            do {
                reading = try await link.readSignal(timeout: readTimeout)
                timedOut = reading == nil
            } catch RingLinkError.notConnected {
                return isCancelled ? .cancelled : .linkDropped
            } catch {
                if isCancelled || error is CancellationError { return .cancelled }
                reading = nil
            }
            let valid = reading.map { Self.validRange.contains($0) } ?? false
            // A miss may be a read the drop cut short: look for the drop before counting it.
            if !valid, let stop = await queuedDrop() { return stop }
            if isCancelled { return .cancelled }
            onReading(reading, clock.elapsed - started)
            if valid {
                misses = 0
            } else {
                misses += 1
                if misses >= maxMisses { return .signalUnreadable }
            }
            if let stop = await pause(timedOut ? quietAfterTimeout : readInterval, until: end) { return stop }
        }
    }

    /// Waits `length` between two reads, never past `end`, on the link's events: a drop ends the run at
    /// once, and any notification that comes is dropped (not handed on, not counted). Nil when the wait was
    /// used up.
    private func pause(_ length: Duration, until end: Duration) async -> NearbyCheckEnd? {
        let deadline = min(clock.elapsed + length, end)
        while true {
            if isCancelled { return .cancelled }
            let now = clock.elapsed
            if now >= deadline { return nil }
            let event: RingLinkEvent?
            do {
                event = try await link.nextEvent(timeout: deadline - now)
            } catch {
                return isCancelled || error is CancellationError ? .cancelled : .linkDropped
            }
            if case .disconnected = event { return .linkDropped }
        }
    }

    /// One look, without waiting, for a drop the link has already queued, made before a miss is counted. On a
    /// phone a read can end without a reading (an RSSI error, or its timeout) just before the link reports
    /// the drop, so the drop's `.disconnected` is already queued when the run looks; another link may fail a
    /// read cut short by a drop with an error other than `notConnected`. A `.disconnected` ends the run
    /// (`.cancelled` if a cancel landed); a notification found instead is dropped, as in `pause`; an error
    /// ends the run as `pause` ends it. Nil when nothing is queued: the miss counts.
    private func queuedDrop() async -> NearbyCheckEnd? {
        let event: RingLinkEvent?
        do {
            event = try await link.nextEvent(timeout: .zero)
        } catch {
            return isCancelled || error is CancellationError ? .cancelled : .linkDropped
        }
        if case .disconnected = event { return isCancelled ? .cancelled : .linkDropped }
        return nil
    }

    private var isCancelled: Bool { control.isCancelled || Task.isCancelled }
}

/// The run's cancel request and the task running its session. Shared with the nonisolated `cancel()`.
final class NearbyCheckControl: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false
    private var session: Task<NearbyCheckEnd, Never>?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    func cancel() {
        lock.lock()
        requested = true
        let task = session
        lock.unlock()
        task?.cancel()
    }

    /// Keeps the session's task, and cancels it at once when a cancel came first.
    func started(_ task: Task<NearbyCheckEnd, Never>) {
        lock.lock()
        session = task
        let cancelNow = requested
        lock.unlock()
        if cancelNow { task.cancel() }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        requested = false
        session = nil
    }
}
