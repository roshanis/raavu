import Dispatch
import Foundation
import RingDiaryCore
import RingKit
import RingScores
import RingStore
import RingTime

/// Thin, thread-safe entry points between the Android Kotlin shell and the shared Swift engine
/// (`ios/RingKit` and `ios/RingDiaryCore`).
///
/// Pieces mirrored from `ios/RingDiary` instead of moving them while the iPhone app is being changed:
/// - Opening a `RingHistory` with optional WAL mode and computing a day's scores:
///   mirrors `PhoneRingStore.open()` and `PhoneRingStore.dayPage(_:)` in
///   `ios/RingDiary/RingDiary/PhoneRingStore.swift`.
/// - Spacing score insight durations (`Wording.spacedDurations`) and normalizing the Activity line
///   (`DashboardWording.activityInsight`):
///   mirrors `ScoreBlock.init` and `DayPage.init` in `ios/RingDiary/RingDiary/DashboardData.swift`.
/// - Deriving local wall-clock "today" from `Date` + `TimeZone.current`:
///   mirrors `PhoneRingStore.phoneNow()` in `ios/RingDiary/RingDiary/PhoneRingStore.swift`.
public enum EngineBridge {
    /// Engine bridge version string for Part 3a (Release 0.7.5).
    public static let engineVersion = "0.7.5-part3a"

    /// Serializes SQLite access across calls (`SQLiteConnection` must be used from one thread at a time).
    /// Shared with `SampleDatabase.seed` in debug builds so seeding and reading cannot race on the same file.
    static let dbLock = NSLock()

    /// Static engine info (no database touched).
    public static func engineInfo() -> EngineInfoPayload {
        #if DEBUG
        let sampleEnabled = true
        #else
        let sampleEnabled = false
        #endif
        return EngineInfoPayload(
            engineVersion: engineVersion,
            sqliteVersion: RingSchema.sqliteVersion,
            sampleDataEnabled: sampleEnabled
        )
    }

    /// Resolves an IANA time zone identifier (e.g. `"America/Chicago"`, `"Asia/Kolkata"`) or a
    /// canonical fixed-offset zone such as Java's `TimeZone.getDefault().id` (`"GMT+05:30"`,
    /// `"GMT-06:00"`, `"GMT+00:00"`, `"GMT+5:30"`, `"UTC+05:30"`, `"GMT"`, `"UTC"`).
    /// Returns `nil` for empty, NUL-containing, out-of-range, or unrecognized identifiers.
    public static func resolveTimeZone(_ identifier: String) -> TimeZone? {
        guard !identifier.utf8.contains(0) else { return nil }
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "GMT" || trimmed == "UTC"
            || trimmed.hasPrefix("GMT+") || trimmed.hasPrefix("GMT-")
            || trimmed.hasPrefix("UTC+") || trimmed.hasPrefix("UTC-") {
            return parseFixedOffsetTimeZone(trimmed)
        }
        return TimeZone(identifier: trimmed)
    }

    private static func parseFixedOffsetTimeZone(_ text: String) -> TimeZone? {
        if text == "GMT" || text == "UTC" {
            return TimeZone(secondsFromGMT: 0)
        }
        let rest: Substring
        if text.hasPrefix("GMT") {
            rest = text.dropFirst(3)
        } else if text.hasPrefix("UTC") {
            rest = text.dropFirst(3)
        } else {
            return nil
        }
        guard let signChar = rest.first, signChar == "+" || signChar == "-" else {
            return nil
        }
        let sign = (signChar == "+") ? 1 : -1
        let body = rest.dropFirst()
        guard !body.isEmpty, body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":") }) else {
            return nil
        }

        let hours: Int
        let minutes: Int
        if let colon = body.firstIndex(of: ":") {
            let hStr = body[..<colon]
            let mStr = body[body.index(after: colon)...]
            guard (1...2).contains(hStr.count), mStr.count == 2,
                  !mStr.contains(":"),
                  let h = Int(hStr), let m = Int(mStr) else {
                return nil
            }
            hours = h
            minutes = m
        } else if body.count == 4 {
            let split = body.index(body.startIndex, offsetBy: 2)
            guard let h = Int(body[..<split]), let m = Int(body[split...]) else {
                return nil
            }
            hours = h
            minutes = m
        } else if (1...2).contains(body.count), let h = Int(body) {
            hours = h
            minutes = 0
        } else {
            return nil
        }

        guard (0...18).contains(hours), (0...59).contains(minutes) else {
            return nil
        }
        let totalSeconds = (hours * 3600) + (minutes * 60)
        guard totalSeconds <= 18 * 3600 else {
            return nil
        }
        return TimeZone(secondsFromGMT: sign * totalSeconds)
    }

    /// Opens the Raavu SQLite database at `dbPath` and computes Sleep, Readiness, and Activity scores
    /// for `dayISO` (or wall-clock today in `timeZoneID` when `dayISO` is empty).
    ///
    /// On Android, `TimeZone.current` defaults to a fixed offset abbreviation when `TZ` is unset,
    /// so callers always pass an explicit IANA or fixed-offset identifier (e.g. `java.util.TimeZone.getDefault().id`).
    /// Empty or unknown identifiers always return an `invalid_timezone` error value instead of guessing.
    ///
    /// Mirrors `PhoneRingStore.open()` / `PhoneRingStore.dayPage(_:)` (`ios/RingDiary/RingDiary/PhoneRingStore.swift`)
    /// and `DayPage.init` / `ScoreBlock.init` (`ios/RingDiary/RingDiary/DashboardData.swift`).
    public static func dayScores(
        dbPath: String,
        dayISO: String,
        timeZoneID: String,
        now: Date = Date()
    ) -> EngineEnvelope<DayScoresPayload> {
        guard !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Database path contains an embedded NUL byte.")
        }
        let trimmedPath = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            return .failure(code: "invalid_path", message: "Database path is empty.")
        }

        guard let zone = resolveTimeZone(timeZoneID) else {
            return .failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
        }

        let targetDay: RingDay
        let trimmedDay = dayISO.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDay.isEmpty {
            guard let today = WallMinute(instant: now, timeZone: zone)?.ringDay else {
                return .failure(code: "invalid_clock", message: "Could not resolve current local day.")
            }
            targetDay = today
        } else {
            guard let parsed = RingDay(iso: trimmedDay) else {
                return .failure(code: "invalid_day", message: "Day must use YYYY-MM-DD format.")
            }
            targetDay = parsed
        }

        dbLock.lock()
        defer { dbLock.unlock() }

        do {
            return try AndroidDataGateBarrier.withAccess {
                let history = try RingHistory(path: trimmedPath)
                // Mirror PhoneRingStore.open(): load corrected sleep times (lines 70-79, 156) and try WAL.
                history.sleepTimes = AndroidRingStore.loadSleepTimes(besideDatabase: trimmedPath)
                _ = try? history.database.enableWAL()
                let entry = try history.dashboardDay(for: targetDay)
                let scores = entry.scores
                let payload = DayScoresPayload(
                    day: entry.date.iso,
                    hasData: entry.hasData,
                    sleep: scores.sleep.score,
                    readiness: scores.readiness.score,
                    activity: scores.activity.score,
                    sleepInsight: Wording.spacedDurations(entry.insights.sleep),
                    readinessInsight: Wording.spacedDurations(entry.insights.readiness),
                    activityInsight: Wording.spacedDurations(DashboardWording.activityInsight(entry.insights.activity)),
                    calibrating: scores.readiness.calibrating,
                    nights: scores.readiness.nights,
                    sqliteVersion: RingSchema.sqliteVersion
                )
                return .success(payload)
            }
        } catch is DataGate.Shut {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        } catch is AndroidDataGateBarrier.Shut {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        } catch let schemaError as RingSchemaError {
            return .failure(code: "newer_format", message: schemaError.description)
        } catch let sqliteError as SQLiteError {
            return .failure(code: "database_error", message: sqliteError.description)
        } catch {
            return .failure(code: "engine_error", message: String(describing: error))
        }
    }

    #if DEBUG
    private actor ConcurrencyProbeActor {
        private var count = 0
        func increment() -> Int {
            count += 1
            return count
        }
    }

    private static func currentThreadID() -> ObjectIdentifier {
        ObjectIdentifier(Thread.current)
    }

    /// Probes time zone, file paths, `UserDefaults`, libdispatch, and Swift Concurrency (`Task` + `actor`)
    /// on the current platform. Debug builds only; does not write or log any health reading or device identifier.
    public static func probeRuntime(
        storageDir: String,
        defaults: UserDefaults = .standard,
        sentinelKey: String = "raavu.android.probe.sentinel"
    ) -> EngineEnvelope<RuntimeProbePayload> {
        let now = Date()
        let zone = TimeZone.current
        let tempWritable = probeWritableDirectory(FileManager.default.temporaryDirectory)
        let storageWritable: Bool
        let trimmedDir = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if storageDir.utf8.contains(0) || trimmedDir.isEmpty {
            storageWritable = false
        } else {
            storageWritable = probeWritableDirectory(URL(fileURLWithPath: trimmedDir, isDirectory: true))
        }

        let priorSentinel = defaults.string(forKey: sentinelKey) == "ok"
        let roundTripKey = "raavu.android.probe.roundtrip.\(UUID().uuidString)"
        defaults.set("present", forKey: roundTripKey)
        let readBack = defaults.string(forKey: roundTripKey) == "present"
        defaults.removeObject(forKey: roundTripKey)
        let removedCleanly = defaults.string(forKey: roundTripKey) == nil
        defaults.set("ok", forKey: sentinelKey)
        defaults.synchronize()

        let callerThreadID = currentThreadID()
        let dispatchSemaphore = DispatchSemaphore(value: 0)
        final class ProbeBox: @unchecked Sendable {
            var completed = false
            var differentThread = false
        }
        let dispatchBox = ProbeBox()
        DispatchQueue.global(qos: .userInitiated).async {
            dispatchBox.completed = true
            dispatchBox.differentThread = (Self.currentThreadID() != callerThreadID)
            dispatchSemaphore.signal()
        }
        let dispatchWaited = dispatchSemaphore.wait(timeout: .now() + 5.0)
        let backgroundOK = (dispatchWaited == .success) && dispatchBox.completed

        // Verify Swift Concurrency cooperative pool + actor isolation (used by SyncEngine in Part 2).
        let actorSemaphore = DispatchSemaphore(value: 0)
        let actorBox = ProbeBox()
        let probeActor = ConcurrencyProbeActor()
        Task.detached(priority: .userInitiated) {
            let first = await probeActor.increment()
            let second = await probeActor.increment()
            actorBox.completed = (first == 1 && second == 2)
            actorBox.differentThread = (Self.currentThreadID() != callerThreadID)
            actorSemaphore.signal()
        }
        let actorWaited = actorSemaphore.wait(timeout: .now() + 5.0)
        let actorOK = (actorWaited == .success) && actorBox.completed

        return .success(RuntimeProbePayload(
            sqliteVersion: RingSchema.sqliteVersion,
            timeZoneIdentifier: zone.identifier,
            timeZoneOffsetSeconds: zone.secondsFromGMT(for: now),
            temporaryDirectoryWritable: tempWritable,
            storageDirectoryWritable: storageWritable,
            userDefaultsRoundTrip: readBack && removedCleanly,
            userDefaultsSawPriorSentinel: priorSentinel,
            backgroundTaskCompleted: backgroundOK,
            backgroundRanOffCallerThread: backgroundOK && dispatchBox.differentThread,
            swiftConcurrencyActorCompleted: actorOK,
            swiftConcurrencyRanOffCallerThread: actorOK && actorBox.differentThread
        ))
    }
    #endif

    // MARK: - JSON ABI wrappers (never throw)

    public static func engineInfoJSON() -> String {
        encodeEnvelope(EngineEnvelope.success(engineInfo()))
    }

    public static func dayScoresJSON(dbPath: String, dayISO: String, timeZoneID: String, now: Date = Date()) -> String {
        encodeEnvelope(dayScores(dbPath: dbPath, dayISO: dayISO, timeZoneID: timeZoneID, now: now))
    }

    #if DEBUG
    public static func probeRuntimeJSON(storageDir: String) -> String {
        encodeEnvelope(probeRuntime(storageDir: storageDir))
    }

    public static func seedSampleDatabaseJSON(dbPath: String, dayISO: String) -> String {
        encodeEnvelope(SampleDatabase.seed(atPath: dbPath, throughDay: dayISO))
    }

    private static func probeWritableDirectory(_ directory: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let probeFile = directory.appendingPathComponent(".raavu-probe-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: probeFile) }
        guard fm.createFile(atPath: probeFile.path, contents: Data("ok".utf8)) else {
            return false
        }
        return (try? Data(contentsOf: probeFile)) == Data("ok".utf8)
    }
    #endif

    // MARK: - Internals

    static func encodeEnvelope<T: Codable & Equatable & Sendable>(_ envelope: EngineEnvelope<T>) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(envelope), let text = String(data: data, encoding: .utf8) {
            return text
        }
        return #"{"ok":false,"error":{"code":"encode_error","message":"Could not encode engine response."}}"#
    }
}
