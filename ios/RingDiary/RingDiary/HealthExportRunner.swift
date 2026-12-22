import Foundation
import RingDiaryCore
import RingHealth
import RingKit

// The Apple Health export's worker, apart from the screens so it builds anywhere Foundation does: the
// runner that owns the ledger, the phone's time zone as RingHealth's zone rules, the version high-water
// mark in the app's settings storage, and RingHealth's ForegroundOnlyWriter. HealthExportModel
// (HealthExport.swift) decides when a run or a removal starts and supplies the live switch checks.

/// The phone's time zone as RingHealth's zone rules (`TimeZone.current` when the run starts).
struct PhoneZoneRules: ZoneRules {
    let zone: TimeZone

    var identifier: String { zone.identifier }

    func secondsFromGMT(atUnix: Int64) -> Int {
        zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(atUnix)))
    }
}

/// The version high-water mark (`health.version-high`) in the app's settings storage.
struct DefaultsHighWater: VersionHighWater {
    static let key = "health.version-high"

    func load() -> Int64? {
        (UserDefaults.standard.object(forKey: Self.key) as? NSNumber)?.int64Value
    }

    func store(_ value: Int64) {
        UserDefaults.standard.set(NSNumber(value: value), forKey: Self.key)
    }
}

/// Runs the export and the removal, one at a time. It owns the ledger (`health-export.db`), opened at the
/// first use.
///
/// One at a time: an actor runs one call at a time only up to its first `await`; while a run waits for
/// Health, another call could start. So `run` and `remove` each set `working` before their first `await`
/// and clear it when they return, and a call that finds it set does nothing and returns nil. The model
/// (`HealthWorkQueue`) never asks for a second job while one is in progress; this flag makes sure of it
/// here too, so a removal can never run between a run's save and its ledger write.
actor HealthExportRunner {
    /// What a run came to.
    enum RunOutcome: Sendable {
        /// The run went through `HealthExporter.run` (or failed before it could); its report is to be stored.
        case ran(HealthExportReport)
        /// The phone's ring store was syncing; nothing was read or sent, and nothing is to be stored.
        case storeBusy
    }

    static let ledgerFileName = "health-export.db"

    private let writer: ForegroundOnlyWriter
    private let ledgerURL: URL
    private var ledger: HealthLedger?
    private var working = false

    init(writer: ForegroundOnlyWriter, ledgerURL: URL) {
        self.writer = writer
        self.ledgerURL = ledgerURL
    }

    /// The ledger's place: `Library/Application Support/Ring/health-export.db`, in the folder `ring.db` is in
    /// (protected until the phone is first unlocked after a restart); in sample mode, a file in the app's
    /// temporary folder.
    static func ledgerURL(sample: Bool) throws -> URL {
        let fm = FileManager.default
        if sample { return fm.temporaryDirectory.appendingPathComponent("health-export-sample.db") }
        return try RingFolder.url().appendingPathComponent(ledgerFileName)
    }

    /// The days whose entries were left in Health by Delete all my data (`HealthKept`): next to the ring folder,
    /// not in it, because that deletion makes it.
    static let keptFileName = "health-kept.json"
    private static var keptURL: URL { RingFolder.support.appendingPathComponent(keptFileName, isDirectory: false) }

    /// Delete all my data, before it deletes the ledger at `ledger` (nil when there is none): notes up to which day each
    /// kind stays in Health, so a later export leaves those days alone. False when that is not certain to be noted.
    static func noteWhatStaysInHealth(ledger: String?, now: Date = Date()) -> Bool {
        guard let today = WallMinute(instant: now, timeZone: .current)?.ringDay else { return false }
        return (try? HealthKept.remember(ledgerPath: ledger, note: keptURL, today: today)) != nil
    }

    /// The last day of each kind that sending leaves alone, as "2026-12-21", for the card. Only looks.
    static func daysLeftAlone() -> (sleep: String?, steps: String?) {
        let kept = HealthKept.peek(keptURL)
        return (kept?.through(.sleep)?.iso, kept?.through(.steps)?.iso)
    }

    private func openLedger() throws -> HealthLedger {
        if let ledger { return ledger }
        let opened = try HealthLedger(path: ledgerURL.path)
        ledger = opened
        return opened
    }

    /// The window: the phone's local today and the 29 days before it.
    private static func window(now: Date, zone: TimeZone) -> ClosedRange<RingDay>? {
        WallMinute(instant: now, timeZone: zone).map { HealthMapping.window(today: $0.ringDay) }
    }

    /// One export run over the last 30 days, read from `store`. Nil when a run or a removal is in progress.
    func run(store: PhoneRingStore, now: Date) async -> RunOutcome? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        let zone = TimeZone.current
        let seconds = Int64(now.timeIntervalSince1970)
        guard let window = Self.window(now: now, zone: zone) else {
            return .ran(HealthExportReport(at: seconds, failed: true))
        }
        let rows: HealthSourceRows
        do {
            rows = try await store.healthSource(window: window)
        } catch PhoneRingStore.StoreError.busy {
            return .storeBusy
        } catch {
            return .ran(HealthExportReport(at: seconds, failed: true))
        }
        let kinds = Set(HealthKind.allCases.filter { writer.status($0) == .allowed })
        guard let ledger = try? openLedger(),
              let kept = try? HealthKept.loadForSending(Self.keptURL, kinds: kinds, today: window.upperBound) else {
            return .ran(HealthExportReport(at: seconds, failed: true))
        }
        let rules = PhoneZoneRules(zone: zone)
        let sets = ClockSetLog.parse(UserDefaults.standard.stringArray(forKey: ClockSetLog.key) ?? [])
        let report = await HealthExporter.run(rows: rows, ledger: ledger, writer: writer, highWater: DefaultsHighWater(),
                                              kept: kept, map: RingClockMap(sets: sets, zone: rules), zone: rules, now: seconds)
        return .ran(report)
    }

    /// "Remove what Raavu sent to Health" (`HealthExporter.removeAll`) over the ledger and the window
    /// of the last 30 days. Nil when a run or a removal is in progress.
    func remove(now: Date) async -> HealthRemoval? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        guard let window = Self.window(now: now, zone: TimeZone.current), let ledger = try? openLedger() else {
            return HealthRemoval(removed: 0, failed: true)
        }
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer.forRemoval, window: window,
                                                    note: Self.keptURL)
        return HealthRemoval(removed: result.removed, failed: result.failed,
                             refusedSleep: result.refused.contains(.sleep), refusedSteps: result.refused.contains(.steps),
                             olderMayRemain: !result.byIDOnly.isEmpty)
    }
}
