// RingHealth: the plan of one export run. For each group (one ring day of steps, or one wake day's night) it
// compares the samples wanted with the ledger rows of what was written before, and says which samples to
// write, with which sync version, and which identifiers to delete. Pure functions.
// Source of truth: Health's sync-version rule (an entry with the same sync identifier is replaced only by a
// greater version), the ledger table (HealthLedger.swift) and HealthMapping's `HealthWanted`.
import RingTime

/// One ledger row: what this app last wrote under one sync identifier, or a mark (`HealthLedger.mark`).
public struct HealthLedgerRow: Hashable, Sendable {
    public var syncID: String
    public var kind: HealthKind
    /// The slot's ring day for steps; the night's wake day for sleep.
    public var day: RingDay
    /// Real moments, Unix seconds.
    public var start: Int64
    public var end: Int64
    /// The steps, or the sleep value's code (`HealthSleepValue.rawValue`); `HealthLedger.markValue` in a mark.
    public var value: Int
    public var version: Int64

    public init(syncID: String, kind: HealthKind, day: RingDay, start: Int64, end: Int64, value: Int, version: Int64) {
        self.syncID = syncID
        self.kind = kind
        self.day = day
        self.start = start
        self.end = end
        self.value = value
        self.version = version
    }

    /// The row a written sample leaves: its identifier, kind, day, start, end, `ledgerValue` and version.
    public init(_ sample: HealthSample) {
        self.init(syncID: sample.syncID, kind: sample.kind, day: sample.day, start: sample.start, end: sample.end,
                  value: sample.ledgerValue, version: sample.version)
    }

    var group: HealthGroup { HealthGroup(kind: kind, day: day) }
}

extension HealthSample {
    /// The value the ledger keeps: the steps for steps, the sleep value's code for sleep. A missing one is 0.
    public var ledgerValue: Int {
        switch kind {
        case .steps: return steps ?? 0
        case .sleep: return sleep?.rawValue ?? 0
        }
    }

    var group: HealthGroup { HealthGroup(kind: kind, day: day) }
}

/// What one run does to one group.
public struct HealthGroupPlan: Hashable, Sendable {
    public var group: HealthGroup
    /// The samples to save, each with its version, in identifier order.
    public var writes: [HealthSample]
    /// The identifiers to delete from Health and from the ledger, in identifier order.
    public var deletes: [String]
    /// How many of `writes` replace a ledger row; the others have none.
    public var replaced: Int
    /// Wanted samples whose ledger row has the same start, end and value, and that are not written (in a night
    /// with a write, such samples are written and counted in `replaced`).
    public var unchanged: Int

    public init(group: HealthGroup, writes: [HealthSample] = [], deletes: [String] = [], replaced: Int = 0,
                unchanged: Int = 0) {
        self.group = group
        self.writes = writes
        self.deletes = deletes
        self.replaced = replaced
        self.unchanged = unchanged
    }

    /// Nothing to write and nothing to delete.
    public var isEmpty: Bool { writes.isEmpty && deletes.isEmpty }
}

public enum HealthPlan {
    /// The version of a run: `now`, or one more than `highWater` (what the last run with a plan stored, see
    /// `VersionHighWater`) when that is greater. So, below `Int64.max`, the stamp is greater than `highWater`,
    /// also when the phone's clock went back.
    public static func runStamp(now: Int64, highWater: Int64?) -> Int64 {
        guard let highWater else { return now }
        return max(now, next(highWater))
    }

    /// The plans of one run, oldest group first (`HealthGroup` order: by day, steps before sleep), leaving out
    /// plans with nothing to write and nothing to delete.
    ///
    /// Only groups of `kinds` whose day is in `window` are planned; other wanted samples and ledger rows are
    /// left as they are. A group in `wanted.skippedGroups` gets no plan. An identifier in `wanted.keepIDs` is
    /// neither written nor deleted. For each other wanted sample of a group:
    /// - no ledger row with its identifier: written with version `runStamp`;
    /// - a ledger row with the same start, end and `ledgerValue`: not written, counted in `unchanged` (the time
    ///   zone is not compared; the ledger does not keep it), except in a night as below;
    /// - a ledger row that differs in any of the three: written with version max(`runStamp`, the row's
    ///   version + 1), counted in `replaced`.
    /// A night (a sleep group) is written whole: when the rules above write at least one of its samples, its
    /// other wanted samples are written too, each with version max(`runStamp`, its row's version + 1), and
    /// counted in `replaced`, not in `unchanged`. So a night's wanted samples are written together, and all
    /// carry the same time zone key, or none. A steps group has no such rule (steps samples carry no time
    /// zone).
    /// Each ledger row of the group whose identifier is not wanted is deleted.
    ///
    /// With `sweep`, every group of `kinds` with a day in `window` is planned, also one with no wanted sample
    /// and no ledger row, and its deletes also hold every identifier of `HealthIDs.possible(group)` that is not
    /// wanted and not in `wanted.keepIDs`.
    ///
    /// Days that `kept` covers hold entries the person left in Health with Delete all my data. Such a night gets no
    /// plan: a second reading of it could be cut differently and lie over the entries there. Such a day's steps are
    /// written (each slot has one identifier, so an entry is replaced and never doubled), but not swept.
    public static func make(wanted: HealthWanted, ledger: [HealthLedgerRow], window: ClosedRange<RingDay>,
                            kinds: Set<HealthKind>, runStamp: Int64, sweep: Bool,
                            kept: HealthKept = HealthKept()) -> [HealthGroupPlan] {
        allGroups(wanted: wanted, ledger: ledger, window: window, kinds: kinds, runStamp: runStamp, sweep: sweep,
                  kept: kept)
            .filter { !$0.isEmpty }
    }

    /// `make`, with the empty plans too (the export run counts their unchanged samples).
    static func allGroups(wanted: HealthWanted, ledger: [HealthLedgerRow], window: ClosedRange<RingDay>,
                          kinds: Set<HealthKind>, runStamp: Int64, sweep: Bool,
                          kept: HealthKept = HealthKept()) -> [HealthGroupPlan] {
        func inScope(_ kind: HealthKind, _ day: RingDay) -> Bool { kinds.contains(kind) && window.contains(day) }
        var wantedBy: [HealthGroup: [HealthSample]] = [:]
        for sample in wanted.samples where inScope(sample.kind, sample.day) && !wanted.keepIDs.contains(sample.syncID) {
            wantedBy[sample.group, default: []].append(sample)
        }
        var ledgerBy: [HealthGroup: [String: HealthLedgerRow]] = [:]
        for row in ledger where inScope(row.kind, row.day) {
            ledgerBy[row.group, default: [:]][row.syncID] = row
        }
        var groups = Set(wantedBy.keys).union(ledgerBy.keys)
        if sweep {
            for day in days(window) {
                for kind in HealthKind.allCases where kinds.contains(kind) {
                    groups.insert(HealthGroup(kind: kind, day: day))
                }
            }
        }
        var out: [HealthGroupPlan] = []
        for group in groups.sorted() where !wanted.skippedGroups.contains(group) {
            let isKept = kept.covers(group)
            if isKept && group.kind == .sleep { continue }
            let rows = ledgerBy[group] ?? [:]
            var plan = HealthGroupPlan(group: group)
            var wantedIDs = Set<String>()
            var same: [(sample: HealthSample, rowVersion: Int64)] = []
            for var sample in (wantedBy[group] ?? []).sorted(by: { $0.syncID < $1.syncID }) {
                guard wantedIDs.insert(sample.syncID).inserted else { continue }
                if let row = rows[sample.syncID] {
                    if row.start == sample.start && row.end == sample.end && row.value == sample.ledgerValue {
                        same.append((sample, row.version))
                        continue
                    }
                    sample.version = max(runStamp, next(row.version))
                    plan.replaced += 1
                } else {
                    sample.version = runStamp
                }
                plan.writes.append(sample)
            }
            if group.kind == .sleep && !plan.writes.isEmpty {
                // A night is written whole, so that the samples written for it carry one time zone key (or none).
                for (sample, rowVersion) in same {
                    var sample = sample
                    sample.version = max(runStamp, next(rowVersion))
                    plan.writes.append(sample)
                    plan.replaced += 1
                }
                plan.writes.sort { $0.syncID < $1.syncID }
            } else {
                plan.unchanged = same.count
            }
            var deletes = Set(rows.keys.filter { !wantedIDs.contains($0) && !wanted.keepIDs.contains($0) })
            if sweep && !isKept {
                for id in HealthIDs.possible(group) where !wantedIDs.contains(id) && !wanted.keepIDs.contains(id) {
                    deletes.insert(id)
                }
            }
            plan.deletes = deletes.sorted()
            out.append(plan)
        }
        return out
    }

    /// Every day of `window`, in order.
    static func days(_ window: ClosedRange<RingDay>) -> [RingDay] {
        (0...window.upperBound.days(since: window.lowerBound)).compactMap { window.lowerBound.adding(days: $0) }
    }

    /// One more, without passing the largest version.
    static func next(_ version: Int64) -> Int64 { version == .max ? .max : version + 1 }
}
