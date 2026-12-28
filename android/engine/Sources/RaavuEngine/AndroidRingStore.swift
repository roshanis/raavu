import Foundation
import RingDiaryCore
import RingGuard
import RingHealth
import RingKit
import RingStore
import RingSync
import RingTime

/// Android database actor mirroring `PhoneRingStore` (`ios/RingDiary/RingDiary/PhoneRingStore.swift`),
/// using `AndroidStateStore` instead of `UserDefaults.standard` and explicit `TimeZone` instead of
/// Android's unset `TimeZone.current`.
///
/// Pieces mirrored from `ios/RingDiary/RingDiary/PhoneRingStore.swift` (not moved while iPhone is changing):
/// - WAL mode + concurrent read-only snapshot reader held during sync so UI reads never see half-written replies.
/// - `showStoredSoFar()` advancing the read snapshot when `SyncProgress.showsTodayEarly` fires.
/// - `SyncEngine` invocation with `GuardMode.owner`, D1 raw-before-decode, R2 history-before-clock,
///   `RingClockZone`, `onClockWrite`, `onZoneLost`, and `batterySince` update.
public actor AndroidRingStore {
    public enum StoreError: Error, Sendable {
        case busy
    }

    private let history: RingHistory
    private let reader: RingHistory?
    private var readerHeld = false
    private var syncing = false

    public nonisolated let running = AndroidRunningEngine()
    /// Whether `ring.db` already held readings when opened (so a process killed mid-sync still
    /// reports `hasData = true` on the very next launch without waiting for a finished sync).
    public nonisolated let initialHasReadings: Bool

    public init(dbPath: String) throws {
        let history = try RingHistory(path: dbPath)
        let alreadyHasReadings = (try? history.hasReadings()) ?? false
        var reader: RingHistory?
        if (try? history.database.enableWAL()) != nil {
            do {
                reader = try RingHistory.openConcurrentReader(path: dbPath)
            } catch let newer as RingSchemaError {
                throw newer
            } catch {
                reader = nil
            }
        }
        self.history = history
        self.reader = reader
        self.initialHasReadings = alreadyHasReadings
    }

    public static let buildMode: GuardMode = .owner

    public static func loggingProfile(for prefs: RingLoggingPreferences) -> SettingsProfile {
        try! SettingsProfile([
            .heartRate(enabled: true, intervalMinutes: prefs.hrIntervalMinutes),
            .spo2(enabled: prefs.spo2Enabled),
            .stress(enabled: prefs.stressEnabled),
            .hrv(enabled: true),
            .temperature(enabled: true),
        ])
    }

    public static func phoneNow(at instant: Date = Date(), timeZone: TimeZone) -> PhoneTime {
        let wall = WallSecond(instant: instant, timeZone: timeZone)
            ?? WallSecond(secondsSince1970: Int64(instant.timeIntervalSince1970))!
        return PhoneTime(wall: wall, offsetSeconds: timeZone.secondsFromGMT(for: instant))
    }

    private func readHistory() throws -> RingHistory {
        guard syncing else { return history }
        guard readerHeld, let reader else { throw StoreError.busy }
        guard reader.database.connection.inTransaction else {
            readerHeld = false
            throw StoreError.busy
        }
        return reader
    }

    public func hasReadings() -> Bool {
        (try? readHistory().hasReadings()) ?? false
    }

    public func night(now: Date, timeZone: TimeZone) throws -> NightOnPhone {
        let store = try readHistory()
        guard let today = WallMinute(instant: now, timeZone: timeZone)?.ringDay else { return .unknown }
        guard let recorded = try store.recordedNight(for: today) else { return .missing }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let day = recorded.end.ringDay
        let date = cal.date(from: DateComponents(
            year: day.year, month: day.month, day: day.day,
            hour: recorded.end.hour, minute: recorded.end.minute
        ))
        return date.map { NightOnPhone.ended($0) } ?? .missing
    }

    @discardableResult
    public func showStoredSoFar() -> Bool {
        guard syncing, readerHeld, let reader else { return false }
        reader.database.connection.endReadSnapshot()
        readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil
        return readerHeld
    }

    /// Runs one sync over `link` with the exact same order, guard mode, scopes, day limits, and
    /// clock/battery rules as `PhoneRingStore.sync` on iPhone.
    public func sync(
        link: any RingLink,
        stateStore: AndroidStateStore,
        bindingTag: String?,
        timeZone: TimeZone,
        scope: SyncScope,
        rereadNight: Bool = false,
        profile: SettingsProfile? = nil,
        trigger: SyncTrigger,
        timeouts: SyncTimeouts = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        progress: @escaping @Sendable (SyncProgress) -> Void
    ) async -> SyncResult? {
        guard !syncing else { return nil }
        syncing = true
        defer { syncing = false }

        if let reader {
            readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil
        }
        defer {
            if readerHeld { reader?.database.connection.endReadSnapshot() }
            readerHeld = false
            if let reader, !reader.database.connection.inTransaction {
                try? history.database.checkpointWAL()
            }
        }

        let startedInstant = now()
        let pin = stateStore.effectivePin(currentPhoneBindingTag: bindingTag)
        let clockBefore = stateStore.clockMemory(for: pin, currentPhoneBindingTag: bindingTag)
        let batteryStart = stateStore.batterySince
        let changeMinute = batteryStart?.adding(minutes: -1)
        let startWall = Self.phoneNow(at: startedInstant, timeZone: timeZone).wall
        let batteryBefore = (changeMinute == startWall.minute)
            ? changeMinute.flatMap { try? history.batteryReadings(at: $0) }
            : nil
        defer {
            if let batteryStart, let batteryBefore, stateStore.batterySince == batteryStart,
               let start = try? history.batteryStart(batteryStart, before: batteryBefore) {
                try? stateStore.setBatterySince(start)
            }
        }

        // Point 5: if persisting the clock's `.sending` mark fails, suppress the `.setTime` write
        // right between `onlyIf` and `radio.write` so the ring's clock is never changed without
        // uncertainty saved on disk (no changes needed in shared `SyncEngine`).
        final class ClockMarkFailureBox: @unchecked Sendable {
            private let lock = NSLock()
            private var failed = false
            func markFailed() { lock.withLock { failed = true } }
            func consumeFailed() -> Bool {
                lock.withLock {
                    let was = failed
                    failed = false
                    return was
                }
            }
        }
        let clockMarkFailure = ClockMarkFailureBox()
        if let androidLink = link as? AndroidRingLink {
            androidLink.setPreWriteGuard { request in
                if case .setTime = request.command, clockMarkFailure.consumeFailed() {
                    return "clock_state_save_failed"
                }
                return nil
            }
        }
        defer {
            if let androidLink = link as? AndroidRingLink {
                androidLink.setPreWriteGuard(nil)
            }
        }

        let engine = SyncEngine(
            link: link,
            history: history,
            buildMode: Self.buildMode,
            settingsWrites: profile != nil,
            markerMode: { Self.buildMode },
            wallNow: { Self.phoneNow(at: now(), timeZone: timeZone).wall },
            ringClock: RingClockZone(
                ringOffsetSeconds: clockBefore.ringOffsetSeconds,
                phoneNow: { Self.phoneNow(at: now(), timeZone: timeZone) }
            ),
            timeouts: timeouts,
            onProgress: progress,
            onClockWrite: { write in
                do {
                    try stateStore.recordClockWrite(
                        write,
                        before: clockBefore,
                        pin: pin,
                        currentPhoneBindingTag: bindingTag
                    )
                } catch {
                    if write.outcome == .sending {
                        clockMarkFailure.markFailed()
                    }
                }
            },
            onZoneLost: {
                try? stateStore.forgetRingZone()
            }
        )
        running.set(engine)
        defer { running.set(nil) }

        let options: SyncOptions
        if case .steps(let yesterday) = scope {
            options = SyncOptions.stepsOnly(yesterday: yesterday, trigger: trigger)
        } else {
            options = SyncOptions(
                scope: scope,
                liveOpen: false,
                readSettings: true,
                settingsProfile: profile,
                setClock: stateStore.clockDue(
                    now: startedInstant,
                    timeZone: timeZone,
                    pin: pin,
                    currentPhoneBindingTag: bindingTag
                ),
                rereadNight: rereadNight,
                trigger: trigger
            )
        }
        return await engine.run(options)
    }
}

/// Thread-safe handle to the currently running `SyncEngine` (mirrors `RunningEngine` in `PhoneRingStore.swift`).
public final class AndroidRunningEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: SyncEngine?

    public init() {}

    public func set(_ engine: SyncEngine?) {
        lock.withLock { self.engine = engine }
    }

    public func cancel() {
        let current = lock.withLock { engine }
        current?.cancel()
    }
}
