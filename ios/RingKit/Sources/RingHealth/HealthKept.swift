// RingHealth: the entries that stay in Health after "Delete all my data". That deletion takes the ledger with it,
// so without this note the next export would look like the first one after a reinstall, and its sweep would
// delete entries of the last 30 days that the person chose to leave in Health.
// Source of truth: `HealthPlan.allGroups`, which reads the note, and `HealthLedger`, whose rows it is made from.
import Foundation
import RingTime

/// For each kind, the last day whose entries were left in Health. A small JSON file; only days, no readings.
public struct HealthKept: Codable, Equatable, Sendable {
    private var steps: String?
    private var sleep: String?

    public init() {}

    public var isEmpty: Bool { steps == nil && sleep == nil }

    /// The last day (a night by its wake day) whose entries of `kind` are to be left alone, or nil.
    public func through(_ kind: HealthKind) -> RingDay? { text(kind).flatMap(RingDay.init(iso:)) }

    /// Entries of `kind` up to and including `day` stay. A later day already noted stays.
    public mutating func keep(_ kind: HealthKind, through day: RingDay) {
        set(kind, max(through(kind) ?? day, day).iso)
    }

    /// Entries of `kind` were removed from Health: nothing of it is left to leave alone.
    public mutating func forget(_ kind: HealthKind) { set(kind, nil) }

    func covers(_ group: HealthGroup) -> Bool { through(group.kind).map { group.day <= $0 } ?? false }

    private func text(_ kind: HealthKind) -> String? {
        switch kind {
        case .steps: return steps
        case .sleep: return sleep
        }
    }

    private mutating func set(_ kind: HealthKind, _ text: String?) {
        switch kind {
        case .steps: steps = text
        case .sleep: sleep = text
        }
    }

    // MARK: the file

    struct Unreadable: Error {}

    /// The note at `url`; empty when there is none. Throws when it can't be read or makes no sense: then nothing may
    /// be sent, because the entries to leave alone aren't known.
    public static func read(_ url: URL) throws -> HealthKept {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return HealthKept()
        }
        let kept = try JSONDecoder().decode(HealthKept.self, from: data)
        for kind in HealthKind.allCases where kept.text(kind) != nil && kept.through(kind) == nil { throw Unreadable() }
        return kept
    }

    /// Writes the note, or removes the file when there is nothing to keep.
    public func write(_ url: URL) throws {
        if isEmpty {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {}
        } else {
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        }
    }

    /// Before the ledger at `ledgerPath` is deleted: every kind it still has rows of stays in Health up to `today`.
    /// A ledger that can't be read counts as having both. Throws when the note could not be written.
    public static func remember(ledgerPath: String, note: URL, today: RingDay) throws {
        // A damaged note can't be merged; keeping both kinds up to today covers whatever it said.
        var kinds = Set(HealthKind.allCases)
        var kept = HealthKept()
        if let old = try? read(note) {
            kept = old
            if let ledger = try? HealthLedger(path: ledgerPath),
               let found = try? HealthKind.allCases.filter({ try !ledger.allSyncIDs(kind: $0).isEmpty }) {
                kinds = Set(found)
            }
        }
        for kind in kinds { kept.keep(kind, through: today) }
        try kept.write(note)
    }
}
