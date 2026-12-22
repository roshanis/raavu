// RingHealth: one export run, and the removal of what was sent. A run maps the stored rows, plans each group
// against the ledger, and applies the group plans oldest first through a `HealthWriting` writer: mark the group
// in the ledger, save, delete, then record the group in the ledger. `FakeHealthWriter` is an in-memory writer
// for tests.
// Source of truth: `HealthMapping`, `HealthPlan`, `HealthLedger`, and Health's sync-version rule as
// `FakeHealthWriter` models it.
import Foundation
import RingStore
import RingTime

/// Whether this app may write samples of a kind.
public enum HealthShareStatus: Sendable {
    case notAsked, allowed, refused
}

/// Where an export run saves and deletes samples.
public protocol HealthWriting: Sendable {
    /// Whether this app may write samples of `kind`.
    func status(_ kind: HealthKind) -> HealthShareStatus
    /// Saves `samples`, each under its sync identifier and version.
    func save(_ samples: [HealthSample]) async throws
    /// Deletes this app's samples of `kind` with these sync identifiers; returns how many were deleted.
    func delete(syncIDs: [String], kind: HealthKind) async throws -> Int
    /// Deletes every sample of `kind` this app wrote; `knownIDs` are the identifiers to delete by where
    /// samples cannot be chosen by their source. Returns how many were deleted: after one or more nothing of `kind` is
    /// left, and 0 means that neither way found any. Throws `HealthRemovedByIDOnly` when only `knownIDs` could be deleted
    /// (`HealthRemovedByIDOnly.deleteAll`).
    func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int
}

/// Keeps, from one run to the next, the value the last run with a plan stored: its stamp
/// (`HealthPlan.runStamp`), or the largest version its plans write when that is greater.
public protocol VersionHighWater: Sendable {
    func load() -> Int64?
    func store(_ value: Int64)
}

/// What one run did. Every count covers only the kinds whose status was `.allowed` at the start of the run.
public struct HealthExportReport: Sendable, Codable, Equatable {
    /// The run's `now`, Unix seconds.
    public var at: Int64
    /// Samples saved that had no ledger row, in the group plans this run recorded in the ledger.
    public var written: Int
    /// Samples saved that had a ledger row, in the group plans this run recorded in the ledger: a row whose
    /// start, end or value differed, or, in a night written whole, one that was the same. A mark left by an
    /// earlier run (`HealthLedger.mark`) always differs, so a sample saved over a mark counts here, whether or
    /// not that earlier run's save of it landed.
    public var replaced: Int
    /// Samples deleted, as the writer counted them, in the group plans this run recorded in the ledger.
    public var deleted: Int
    /// Wanted samples whose ledger row had the same start, end and value and that were not written, in every
    /// group the run planned, also groups after a failure.
    public var unchanged: Int
    /// Steps slots and nights the mapping left out, as `HealthWanted.skippedSlots` and `skippedNights` count them.
    public var skipped: Int
    /// Of those, the slots and nights the clock map did not place and the placed slots that overlapped
    /// (`HealthWanted.clockSkips`).
    public var clockSkips: Int
    /// Group plans not recorded because the run stopped: the one that failed and every one after it. 0 when
    /// the run did not fail, and when it failed before it planned.
    public var groupsLeft: Int
    /// A writer call, or a ledger read or write, failed.
    public var failed: Bool

    public init(at: Int64, written: Int = 0, replaced: Int = 0, deleted: Int = 0, unchanged: Int = 0, skipped: Int = 0,
                clockSkips: Int = 0, groupsLeft: Int = 0, failed: Bool = false) {
        self.at = at
        self.written = written
        self.replaced = replaced
        self.deleted = deleted
        self.unchanged = unchanged
        self.skipped = skipped
        self.clockSkips = clockSkips
        self.groupsLeft = groupsLeft
        self.failed = failed
    }
}

/// Health did not delete by source, so only the entries with known identifiers were deleted: entries from before
/// an earlier Delete all my data or reinstall, older than 30 days, may still be there.
public struct HealthRemovedByIDOnly: Error {
    public var removed: Int
    public init(removed: Int) { self.removed = removed }

    /// The rule of `deleteAllFromThisApp`: by source, and when that fails or finds nothing, by identifier. After a
    /// failure, or when that finds some that choosing by source did not, older entries may be left, and it throws.
    public static func deleteAll(bySource: () async throws -> Int, byID: () async throws -> Int) async throws -> Int {
        let count: Int
        do {
            count = try await bySource()
        } catch {
            throw HealthRemovedByIDOnly(removed: try await byID())
        }
        if count > 0 { return count }
        let known = try await byID()
        guard known == 0 else { throw HealthRemovedByIDOnly(removed: known) }
        return 0
    }
}

/// What a removal came to.
public struct HealthRemovalReport: Equatable, Sendable {
    /// The sum of the counts the writer returned.
    public var removed = 0
    /// A ledger read, a delete or a ledger removal failed.
    public var failed = false
    /// Kinds that Health doesn't let this app delete, unless it is known that everything of them was removed: what was
    /// sent of them, by this install or an earlier one, is still in Health.
    public var refused: Set<HealthKind> = []
    /// Kinds where only known identifiers could be deleted (`HealthRemovedByIDOnly`), now or in an earlier try.
    public var byIDOnly: Set<HealthKind> = []

    public init() {}

    /// Kinds that are gone from Health as far as this app can tell.
    public var gone: Set<HealthKind> = []
}

public enum HealthExporter {
    /// One export run:
    /// 1. The kinds whose status is `.allowed`. With none, the run does nothing. The other kinds are left as
    ///    they are: no save, no delete, and their ledger rows stay.
    /// 2. The samples wanted of those kinds (`HealthMapping.wanted`).
    /// 3. Whether the ledger holds no row but marks (`HealthLedger.holdsOnlyMarks`), and its rows of those kinds
    ///    in `rows.window`.
    /// 4. The run stamp from `highWater` (`HealthPlan.runStamp`), and the plans (`HealthPlan.make`), which
    ///    sweep when the ledger held no row but marks. So the first run sweeps, and so does the next one when
    ///    the first stopped before it recorded a group with a write.
    /// 5. When there is a plan, the stamp, or the largest version the plans write when that is greater, is
    ///    stored in `highWater` before the first ledger mark, save or delete.
    /// 6. Each group plan still allowed, in order: marked in the ledger in one transaction (`HealthLedger.mark`), then its
    ///    writes saved in one call and its deletes deleted in one call (each only when there are any), then
    ///    the plan recorded in the ledger in one transaction (`HealthLedger.commit`, which replaces the marks).
    /// A kind switched off during a run is left for a later run. If it was already marked,
    /// the marks stay so a later run can reconcile a save that landed before a pending delete.
    /// `kept` are the days whose entries were left in Health by Delete all my data (`HealthPlan.make`).
    /// The first failure stops the run, and the groups recorded before it stay recorded. When the marking
    /// failed, the failed group's ledger rows stay as they were and no writer call was made for it; otherwise
    /// they keep their marks, so the next run that plans the group writes each marked sample still wanted
    /// again, with a greater version, and deletes each one neither wanted nor kept. There is no retry; the
    /// next run plans again.
    public static func run(rows: HealthSourceRows, ledger: HealthLedger, writer: any HealthWriting,
                           highWater: any VersionHighWater, kept: HealthKept = HealthKept(),
                           map: RingClockMap, zone: any ZoneRules, now: Int64) async -> HealthExportReport {
        var report = HealthExportReport(at: now)
        let kinds = Set(HealthKind.allCases.filter { writer.status($0) == .allowed })
        guard !kinds.isEmpty else { return report }
        let wanted = HealthMapping.wanted(rows, kinds: kinds, map: map, now: now, zone: zone)
        report.skipped = wanted.skippedSlots + wanted.skippedNights
        report.clockSkips = wanted.clockSkips
        let sweep: Bool
        let ledgerRows: [HealthLedgerRow]
        do {
            sweep = try ledger.holdsOnlyMarks()
            ledgerRows = try ledger.rows(kinds: kinds, window: rows.window)
        } catch {
            report.failed = true
            return report
        }
        let stamp = HealthPlan.runStamp(now: now, highWater: highWater.load())
        let all = HealthPlan.allGroups(wanted: wanted, ledger: ledgerRows, window: rows.window, kinds: kinds,
                                       runStamp: stamp, sweep: sweep, kept: kept)
        report.unchanged = all.reduce(0) { $0 + $1.unchanged }
        let plans = all.filter { !$0.isEmpty }
        guard !plans.isEmpty else { return report }
        highWater.store(max(stamp, plans.flatMap(\.writes).map(\.version).max() ?? stamp))
        for (index, plan) in plans.enumerated() {
            // Do not even mark a later day for a kind switched off during the previous call.
            guard writer.status(plan.group.kind) == .allowed else { continue }
            do {
                try ledger.mark(plan)
                if !plan.writes.isEmpty { try await writer.save(plan.writes) }
                var deleted = 0
                if !plan.deletes.isEmpty {
                    deleted = try await writer.delete(syncIDs: plan.deletes, kind: plan.group.kind)
                }
                try ledger.commit(plan)
                report.written += plan.writes.count - plan.replaced
                report.replaced += plan.replaced
                report.deleted += deleted
            } catch is ForegroundOnlyWriter.KindDisabled {
                // Consent changed after marking. Leave this group pending and keep the other kind running.
                continue
            } catch {
                report.failed = true
                report.groupsLeft = plans.count - index
                return report
            }
        }
        return report
    }

    /// Removes what this app sent, kind by kind (steps, then sleep). For a kind whose status is `.allowed`: its
    /// ledger rows are marked and `note` says that some may be left; then `deleteAllFromThisApp` with the kind's ledger
    /// identifiers and every `HealthIDs.possible` identifier of the kind's groups in `window`. Only when that has left
    /// nothing of the kind does the note say so, and are its ledger rows removed. After a failure or a delete by
    /// identifiers only, the marks and the note stay: they are what a later try, also after a restart, knows it by. Then
    /// a try that finds nothing at all proves nothing, because the known identifiers may just be gone: only one that
    /// deletes by source ends it. A failure of a kind this app has no trace of leaves the note as it was.
    /// A kind that is not allowed is not deleted from Health, and what is known of it stays: it counts as `refused`,
    /// unless the note says that everything of it was removed. The other kind still goes on. A note that can't be read
    /// is a failure, and nothing is deleted.
    public static func removeAll(ledger: HealthLedger, writer: any HealthWriting, window: ClosedRange<RingDay>,
                                 note: URL) async -> HealthRemovalReport {
        var report = HealthRemovalReport()
        guard var kept = try? HealthKept.load(note, today: window.upperBound) else {
            report.failed = true
            return report
        }
        for kind in HealthKind.allCases {
            guard writer.status(kind) == .allowed else {
                if !kept.isRemoved(kind) { report.refused.insert(kind) }
                continue
            }
            let before = kept
            do {
                let sent = try ledger.allSyncIDs(kind: kind)
                var ids = Set(sent)
                for day in HealthPlan.days(window) {
                    ids.formUnion(HealthIDs.possible(HealthGroup(kind: kind, day: day)))
                }
                try ledger.markAll(of: kind)
                kept.setOlder(kind)
                try kept.write(note)
                let count: Int
                do {
                    count = try await writer.deleteAllFromThisApp(kind, knownIDs: ids.sorted())
                } catch let partly as HealthRemovedByIDOnly {
                    report.removed += partly.removed
                    report.byIDOnly.insert(kind)
                    continue
                } catch {
                    if sent.isEmpty, before.through(kind) == nil, !before.mayHoldOlder(kind) {
                        kept = before
                        try kept.write(note)
                    }
                    throw error
                }
                report.removed += count
                if count == 0, before.mayHoldOlder(kind) {
                    report.byIDOnly.insert(kind)
                    continue
                }
                kept.setRemoved(kind)
                try kept.write(note)
                try ledger.removeAll(of: kind)
                report.gone.insert(kind)
            } catch {
                report.failed = true
            }
        }
        return report
    }
}

/// An in-memory writer for tests. It keeps at most one sample per sync identifier and follows Health's rule: a
/// saved sample replaces the kept one only when its version is greater; an equal or smaller version is ignored.
/// It logs every save, delete and delete-all, can fail a chosen one, and refuses a kind whose status is not
/// `.allowed` (save, delete and delete-all throw). Use it from one task at a time.
public final class FakeHealthWriter: HealthWriting, @unchecked Sendable {
    /// One save, delete or delete-all, as made.
    public enum Call: Equatable, Sendable {
        case save(ids: [String])
        case delete(ids: [String], kind: HealthKind)
        case deleteAll(kind: HealthKind, knownIDs: [String])
    }

    public enum Failure: Error, Equatable {
        /// The call with this number (from 1) was set to fail.
        case call(Int)
        /// The kind's status is not `.allowed`.
        case notAllowed(HealthKind)
    }

    /// The kept samples by sync identifier.
    public private(set) var stored: [String: HealthSample] = [:]
    /// Every save, delete and delete-all, in order, also the ones that failed.
    public private(set) var calls: [Call] = []
    /// Saved samples ignored because the kept one's version was equal or greater.
    public private(set) var ignored = 0
    public var statuses: [HealthKind: HealthShareStatus]
    /// What choosing by source does in a delete-all.
    public enum BySource: Sendable { case works, findsNothing, fails }
    public var bySource = BySource.works
    /// The number (from 1, counting saves, deletes and delete-alls together) of the call that fails, or nil.
    public var failOnCall: Int?
    /// When true, the failing call first saves or deletes, then throws: the samples changed, but the caller
    /// sees a failure, as when the app stops before it can record them.
    public var applyThenFail = false

    public init(statuses: [HealthKind: HealthShareStatus] = [.steps: .allowed, .sleep: .allowed]) {
        self.statuses = statuses
    }

    /// The kept samples in identifier order.
    public var samples: [HealthSample] { stored.values.sorted { $0.syncID < $1.syncID } }

    /// Sets `kind`'s status to `.refused`.
    public func revoke(_ kind: HealthKind) { statuses[kind] = .refused }

    /// Puts samples in the store as they are, with no call logged: samples written before, for example by an
    /// earlier install.
    public func seed(_ samples: [HealthSample]) {
        for sample in samples { stored[sample.syncID] = sample }
    }

    public func status(_ kind: HealthKind) -> HealthShareStatus { statuses[kind] ?? .notAsked }

    public func save(_ samples: [HealthSample]) async throws {
        let failing = try begin(.save(ids: samples.map(\.syncID)))
        for kind in Set(samples.map(\.kind)) where status(kind) != .allowed { throw Failure.notAllowed(kind) }
        for sample in samples {
            if let kept = stored[sample.syncID], kept.version >= sample.version {
                ignored += 1
            } else {
                stored[sample.syncID] = sample
            }
        }
        if let failing { throw failing }
    }

    public func delete(syncIDs: [String], kind: HealthKind) async throws -> Int {
        let failing = try begin(.delete(ids: syncIDs, kind: kind))
        guard status(kind) == .allowed else { throw Failure.notAllowed(kind) }
        var count = 0
        for id in Set(syncIDs) where stored[id]?.kind == kind {
            stored[id] = nil
            count += 1
        }
        if let failing { throw failing }
        return count
    }

    /// Deletes every kept sample of `kind`, whatever `knownIDs` holds, or as `bySource` says.
    public func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int {
        let failing = try begin(.deleteAll(kind: kind, knownIDs: knownIDs))
        guard status(kind) == .allowed else { throw Failure.notAllowed(kind) }
        func remove(_ matches: (String) -> Bool) -> Int {
            let ids = stored.values.filter { $0.kind == kind && matches($0.syncID) }.map(\.syncID)
            for id in ids { stored[id] = nil }
            return ids.count
        }
        let count = try await HealthRemovedByIDOnly.deleteAll(bySource: {
            switch bySource {
            case .works: return remove { _ in true }
            case .findsNothing: return 0
            case .fails: throw Failure.call(calls.count)
            }
        }, byID: { remove(knownIDs.contains) })
        if let failing { throw failing }
        return count
    }

    /// Logs the call. Throws at once when it is the failing call and `applyThenFail` is false; returns the
    /// error to throw after the work when it is true.
    private func begin(_ call: Call) throws -> Failure? {
        calls.append(call)
        guard failOnCall == calls.count else { return nil }
        if applyThenFail { return .call(calls.count) }
        throw Failure.call(calls.count)
    }
}
