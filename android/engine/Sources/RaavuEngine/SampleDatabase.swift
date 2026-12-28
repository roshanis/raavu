#if DEBUG
#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import RingKit
import RingStore
import RingTime

/// Deterministic synthetic 30-day sample database generator for Debug builds and emulator tests only.
/// Completely excluded from Release builds (`#if DEBUG`). Never reads or writes real ring data.
///
/// Safety rules (mirroring `tools/make_screenshot_data.py`):
/// - Rejects any path containing an embedded NUL byte (U+0000) before any path or filesystem call.
/// - Only accepts filenames matching `sample-*.db` so it can never overwrite a real `ring.db`.
/// - Pre-validates the target path and all three SQLite side files (`-wal`, `-shm`, `-journal`)
///   via `lstat` before deleting anything, refusing directories, symlinks (including dangling ones),
///   and non-regular files, and removing only regular files via `unlink`.
public enum SampleDatabase {
    public static let defaultDayISO = "2026-11-16"
    public static let sampleDays = 30

    private static let maxPreMidnightBedMinutes = 65 + 34

    /// Validates that `path` either does not exist or is a plain regular file (never a directory,
    /// symbolic link, or special file). Returns an error message on refusal, or `nil` if safe.
    private static func validateDisposableFile(_ path: String) -> String? {
        var st = stat()
        if lstat(path, &st) == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                return "Refusing to replace a directory at sample database path."
            }
            if fileType == S_IFLNK {
                return "Refusing to replace a symbolic link at sample database path."
            }
            if fileType != S_IFREG {
                return "Refusing to replace a non-regular file at sample database path."
            }
            return nil
        }
        let err = errno
        if err == ENOENT || err == ENOTDIR {
            return nil
        }
        return "Could not inspect sample database path (errno \(err))."
    }

    /// Creates (replacing any prior regular sample file at `path`) a deterministic 30-day synthetic
    /// database ending on `throughDay` (`YYYY-MM-DD`).
    public static func seed(atPath path: String, throughDay dayISO: String = defaultDayISO) -> EngineEnvelope<SampleSeedPayload> {
        guard !path.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Sample database path contains an embedded NUL byte.")
        }
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            return .failure(code: "invalid_path", message: "Sample database path is empty.")
        }
        let url = URL(fileURLWithPath: trimmedPath)
        let name = url.lastPathComponent
        guard name.hasPrefix("sample-"), name.hasSuffix(".db") else {
            return .failure(
                code: "unsafe_sample_name",
                message: "Refusing to write sample data unless file name matches sample-*.db."
            )
        }
        let trimmedDay = dayISO.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDayISO = trimmedDay.isEmpty ? defaultDayISO : trimmedDay
        guard let endDay = RingDay(iso: resolvedDayISO) else {
            return .failure(code: "invalid_day", message: "Sample day must use YYYY-MM-DD format.")
        }
        // Require the full 30-day window (including the earliest pre-midnight bedtime) to be representable.
        guard let firstDay = endDay.adding(days: -(sampleDays - 1)),
              firstDay.midnight.adding(minutes: -maxPreMidnightBedMinutes) != nil else {
            return .failure(
                code: "invalid_day",
                message: "Sample day must allow \(sampleDays) full days of synthetic history."
            )
        }

        EngineBridge.dbLock.lock()
        defer { EngineBridge.dbLock.unlock() }

        do {
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent()

            // Inspect the parent path (if present) and every target/side path BEFORE deleting anything.
            var parentStat = stat()
            if stat(parent.path, &parentStat) == 0 {
                if (parentStat.st_mode & S_IFMT) != S_IFDIR {
                    return .failure(
                        code: "unsafe_sample_path",
                        message: "Sample database parent path exists and is not a directory."
                    )
                }
            }

            let sidePaths = [trimmedPath, trimmedPath + "-wal", trimmedPath + "-shm", trimmedPath + "-journal"]
            for candidate in sidePaths {
                if let refusal = validateDisposableFile(candidate) {
                    return .failure(code: "unsafe_sample_path", message: refusal)
                }
            }

            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }

            // Re-verify and remove only regular files via unlink (never recursive directory removal).
            for candidate in sidePaths {
                var st = stat()
                if lstat(candidate, &st) == 0 {
                    guard (st.st_mode & S_IFMT) == S_IFREG else {
                        return .failure(
                            code: "unsafe_sample_path",
                            message: "Refusing to delete non-regular entry at sample database path."
                        )
                    }
                    if unlink(candidate) != 0 {
                        let err = errno
                        return .failure(
                            code: "seed_error",
                            message: "Could not remove existing sample file (errno \(err))."
                        )
                    }
                }
            }

            let history = try RingHistory(path: trimmedPath)
            let db = history.database
            var populatedDays = 0

            try db.connection.transaction {
                for offset in 0..<sampleDays {
                    guard let day = endDay.adding(days: -(sampleDays - 1 - offset)) else { continue }
                    let midnight = day.midnight

                    // Deterministic made-up sleep (~7h 20m to 7h 50m) with four stages.
                    let bedShift = (offset * 7) % 35
                    guard let bed = midnight.adding(minutes: -65 - bedShift),
                          let lightEnd = bed.adding(minutes: 225),
                          let deepEnd = lightEnd.adding(minutes: 95),
                          let remEnd = deepEnd.adding(minutes: 90),
                          let wake = remEnd.adding(minutes: 20) else { continue }

                    _ = try db.upsertSleep([
                        RingStore.SleepSession(
                            start: bed,
                            end: wake,
                            stages: [
                                RingStore.SleepStage(start: bed, stage: "light", minutes: 225),
                                RingStore.SleepStage(start: lightEnd, stage: "deep", minutes: 95),
                                RingStore.SleepStage(start: deepEnd, stage: "rem", minutes: 90),
                                RingStore.SleepStage(start: remEnd, stage: "awake", minutes: 20),
                            ]
                        )
                    ])

                    // Synthetic heart rate every 30 minutes (48 readings/day), lower overnight.
                    let hrRows: [SeriesPoint] = (0..<48).compactMap { slot in
                        guard let ts = midnight.adding(minutes: slot * 30) else { return nil }
                        let isNight = slot < 14 || slot >= 44
                        let base = isNight ? 53.0 : 71.0
                        let value = base + Double((slot * 3 + offset * 2) % 12)
                        return SeriesPoint(ts: ts, value: value)
                    }
                    _ = try db.upsertSeries(kind: "hr", rows: hrRows)

                    // Synthetic overnight HRV, skin temperature, and SpO2 (7 hourly points each).
                    let hrvRows: [SeriesPoint] = (0..<7).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60 + 10) else { return nil }
                        return SeriesPoint(ts: ts, value: Double(42 + (offset + hour * 3) % 14))
                    }
                    let tempRows: [SeriesPoint] = (0..<7).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60 + 15) else { return nil }
                        return SeriesPoint(ts: ts, value: 36.1 + Double((offset + hour) % 5) * 0.1)
                    }
                    let spo2Rows: [SeriesPoint] = (0..<7).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60 + 20) else { return nil }
                        return SeriesPoint(ts: ts, value: Double(96 + (offset + hour) % 3))
                    }
                    _ = try db.upsertSeries(kind: "hrv", rows: hrvRows)
                    _ = try db.upsertSeries(kind: "temp", rows: tempRows)
                    _ = try db.upsertSeries(kind: "spo2", rows: spo2Rows)

                    // Synthetic daytime steps, calories, distance (15 hourly slots) and stress (12 slots).
                    let stepRows: [SeriesPoint] = (7..<22).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60) else { return nil }
                        return SeriesPoint(ts: ts, value: Double(320 + ((offset * 17 + hour * 43) % 520)))
                    }
                    let calRows: [SeriesPoint] = (7..<22).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60) else { return nil }
                        // Ring stores small calories (1 kcal = 1,000 cal), matching RingScores.Scores.kcal(smallCalories:).
                        return SeriesPoint(ts: ts, value: Double((14 + ((offset + hour * 3) % 22)) * 1_000))
                    }
                    let distRows: [SeriesPoint] = (7..<22).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60) else { return nil }
                        return SeriesPoint(ts: ts, value: Double(220 + ((offset * 9 + hour * 31) % 390)))
                    }
                    let stressRows: [SeriesPoint] = (8..<20).compactMap { hour in
                        guard let ts = midnight.adding(minutes: hour * 60 + 30) else { return nil }
                        return SeriesPoint(ts: ts, value: Double(24 + ((offset + hour * 5) % 34)))
                    }
                    _ = try db.upsertSeries(kind: "steps", rows: stepRows)
                    _ = try db.upsertSeries(kind: "calories", rows: calRows)
                    _ = try db.upsertSeries(kind: "distance", rows: distRows)
                    _ = try db.upsertSeries(kind: "stress", rows: stressRows)

                    if let batteryTs = midnight.adding(minutes: 8 * 60) {
                        try db.addBattery(
                            ts: batteryTs,
                            percent: 35 + (offset * 19) % 65,
                            charging: false,
                            source: "sync"
                        )
                    }
                    populatedDays += 1
                }
            }

            return .success(SampleSeedPayload(day: endDay.iso, daysPopulated: populatedDays))
        } catch let sqliteError as SQLiteError {
            return .failure(code: "database_error", message: sqliteError.description)
        } catch {
            return .failure(code: "seed_error", message: String(describing: error))
        }
    }
}
#endif
