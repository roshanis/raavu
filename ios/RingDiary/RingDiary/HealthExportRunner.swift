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

    /// The day up to which sending leaves Health alone since Delete all my data or a new install (`HealthKept`): next to the ring
    /// folder, not in it, because that deletion makes it.
    static let keptFileName = "health-kept.json"
    private static var keptURL: URL { RingFolder.support.appendingPathComponent(keptFileName, isDirectory: false) }

    /// Delete all my data, before it deletes the ledger at `ledger` (nil when there is none): notes the day up to which
    /// a later export leaves Health alone. False when that is not certain to be noted. `finishing`: `HealthKept.remember`.
    static func noteWhatStaysInHealth(ledger: String?, finishing: Bool, now: Date = Date()) -> Bool {
        guard let today = WallMinute(instant: now, timeZone: .current)?.ringDay else { return false }
        return (try? HealthKept.remember(ledgerPath: ledger, note: keptURL, today: today, finishing: finishing)) != nil
    }

    /// The last day that sending leaves alone, as "2026-12-21", for the card. Only looks.
    static func leftAloneThrough() -> String? { HealthKept.peek(keptURL)?.through?.iso }

    /// Before the first `ring.db` of an install is made. When this can't be noted now, `HealthKept.decide` does it later.
    static func noteInstall(now: Date = Date()) {
        guard let today = WallMinute(instant: now, timeZone: .current)?.ringDay else { return }
        try? HealthKept.noteInstall(keptURL, today: today)
    }

    /// The day this install made its database, as the time zone of now tells it.
    private static func installed() -> RingDay? {
        let database = RingFolder.path.appendingPathComponent("ring.db", isDirectory: false)
        guard let made = try? database.resourceValues(forKeys: [.creationDateKey]).creationDate else { return nil }
        return WallMinute(instant: made, timeZone: .current)?.ringDay
    }

    private func openLedger() throws -> HealthLedger {
        if let ledger { return ledger }
        let opened = try HealthLedger.open(at: ledgerURL)
        ledger = opened
        return opened
    }

    /// The window: the phone's local today and the 29 days before it.
    private static func window(now: Date, zone: TimeZone) -> ClosedRange<RingDay>? {
        WallMinute(instant: now, timeZone: zone).map { HealthMapping.window(today: $0.ringDay) }
    }

    /// The days that sending leaves alone. Sample mode has a ledger of its own, and no earlier install.
    private func kept(_ ledger: HealthLedger, today: RingDay) throws -> HealthKept {
        guard ledgerURL.lastPathComponent == Self.ledgerFileName else { return HealthKept() }
        return try HealthKept.decide(Self.keptURL, ledger: ledger, installed: Self.installed(), today: today)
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
        guard let ledger = try? openLedger(),
              let kept = try? kept(ledger, today: window.upperBound) else {
            return .ran(HealthExportReport(at: seconds, failed: true))
        }
        let rules = PhoneZoneRules(zone: zone)
        let sets = ClockSetLog.parse(UserDefaults.standard.stringArray(forKey: ClockSetLog.key) ?? [])
        let report = await HealthExporter.run(rows: rows, ledger: ledger, writer: writer, highWater: DefaultsHighWater(),
                                              kept: kept, map: RingClockMap(sets: sets, zone: rules), zone: rules, now: seconds)
        return .ran(report)
    }

    /// "Remove what Raavu sent to Health" (`HealthExporter.removeAll`) over the ledger and the window
    /// of the last 30 days. A ledger that can't be opened, or is a link, is left as it is: Health also deletes by
    /// source. Nil when a run or a removal is in progress.
    func remove(now: Date) async -> HealthRemoval? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        guard let window = Self.window(now: now, zone: TimeZone.current) else {
            return HealthRemoval(removed: 0, failed: true)
        }
        let ledger = try? openLedger()
        // Before the rows that tell of what was sent are gone.
        if let ledger { _ = try? kept(ledger, today: window.upperBound) }
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer.forRemoval, window: window)
        return HealthRemoval(removed: result.removed, failed: result.failed,
                             refusedSleep: result.refused.contains(.sleep), refusedSteps: result.refused.contains(.steps),
                             foundNoSleep: result.foundNone.contains(.sleep), foundNoSteps: result.foundNone.contains(.steps),
                             olderMayRemain: !result.byIDOnly.isEmpty)
    }
}
