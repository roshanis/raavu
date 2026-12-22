// RingHealth: the entries that stay in Health after "Delete all my data". That deletion takes the ledger with it, so
// this app no longer knows which entries there are its own. One rule covers them: every day up to a noted date is left
// alone in Health. Nothing of it is written, replaced or deleted by an export, only by "Remove what Raavu sent to
// Health" and by a later deletion that also removes from Health.
// Source of truth: `HealthPlan.allGroups`, which plans nothing for those days, and `HealthLedger`, whose latest day
// the date is.
import Foundation
import RingTime

/// For each kind, the last day whose entries were left in Health. A small JSON file; only days, no readings.
public struct HealthKept: Equatable, Sendable {
    private var days: [HealthKind: RingDay] = [:]

    public init() {}

    public var isEmpty: Bool { days.isEmpty }

    /// The last day (a night by its wake day) whose entries of `kind` are to be left alone, or nil.
    public func through(_ kind: HealthKind) -> RingDay? { days[kind] }

    /// Every day of `kind` up to and including `day` is left alone. A later day already noted stays.
    public mutating func keep(_ kind: HealthKind, through day: RingDay) {
        days[kind] = max(days[kind] ?? day, day)
    }

    /// Entries of `kind` were removed from Health: nothing of it is left to leave alone.
    public mutating func forget(_ kind: HealthKind) { days[kind] = nil }

    func covers(_ group: HealthGroup) -> Bool { days[group.kind].map { group.day <= $0 } ?? false }

    /// For when the note or the ledger can't tell: both kinds, up to two days after `today`. An entry can carry
    /// tomorrow's date, and at the ends of the world's time zones the day after's, when the phone travelled west.
    static func everything(_ today: RingDay) -> HealthKept {
        var kept = HealthKept()
        for kind in HealthKind.allCases { kept.keep(kind, through: today.adding(days: 2) ?? today) }
        return kept
    }

    // MARK: the file

    private struct Stored: Codable {
        var version: Int
        var steps: String?
        var sleep: String?
    }

    /// The note at `url`; empty when there is none. A note that makes no sense is replaced by one that leaves
    /// everything alone (`everything`), so it can never shorten what is left alone, nor stop sending for good. Throws
    /// when the phone can't read or replace the file: then nothing may be sent.
    public static func load(_ url: URL, today: RingDay) throws -> HealthKept {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return HealthKept()
        }
        if let kept = decode(data) { return kept }
        let kept = everything(today)
        try kept.write(url)
        return kept
    }

    /// Nil for anything this app does not write, also an empty object: a note is only kept while it holds a day.
    private static func decode(_ data: Data) -> HealthKept? {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1 else { return nil }
        var kept = HealthKept()
        for (kind, text) in [(HealthKind.steps, stored.steps), (.sleep, stored.sleep)] {
            guard let text else { continue }
            guard let day = RingDay(iso: text) else { return nil }
            kept.keep(kind, through: day)
        }
        return kept.isEmpty ? nil : kept
    }

    /// Writes the note, or removes the file when there is nothing to keep, and has it on the disk before it returns:
    /// what comes next may be the deletion of the ledger, and a power cut must never leave neither.
    public func write(_ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let new = url.appendingPathExtension("new")
        if isEmpty {
            try? FileManager.default.removeItem(at: new)   // of a write that was cut short
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile { return }
        } else {
            let stored = Stored(version: 1, steps: days[.steps]?.iso, sleep: days[.sleep]?.iso)
            try JSONEncoder().encode(stored).write(to: new)
            try Self.flush(new)
            guard rename(new.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try Self.flush(folder)
    }

    private static func flush(_ url: URL) throws {
        let handle = open(url.path, O_RDONLY)
        guard handle >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(handle) }
#if canImport(Darwin)
        // `fsync` alone leaves the data in the drive's own memory (Apple's fsync manual page).
        if fcntl(handle, F_FULLFSYNC) == 0 { return }
#endif
        guard fsync(handle) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Before the ledger is deleted: each kind it has rows of is left alone in Health up to the latest day of them,
    /// marks included (a mark can be an entry whose save landed), or up to the day already noted when that is later.
    /// `ledgerPath` is nil when there is no ledger. A ledger that can't be read counts as having both kinds. Throws
    /// when the note is not certain to be on the disk: then the ledger must stay.
    public static func remember(ledgerPath: String?, note: URL, today: RingDay) throws {
        var kept = (try? load(note, today: today)) ?? everything(today)
        if let ledgerPath {
            if let ledger = try? HealthLedger(path: ledgerPath),
               let last = try? HealthKind.allCases.map({ ($0, try ledger.lastDay(of: $0)) }) {
                for case (let kind, let day?) in last { kept.keep(kind, through: day) }
            } else {
                for (kind, day) in everything(today).days { kept.keep(kind, through: day) }
            }
        }
        try kept.write(note)
    }
}
