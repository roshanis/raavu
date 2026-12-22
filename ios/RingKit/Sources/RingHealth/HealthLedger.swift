// RingHealth: the ledger of what this app wrote to Health, in a SQLite database of its own, apart from the
// ring's database. One row per sync identifier: the kind, the day, the start, end, value and version written
// last, or a mark (value -1) left by a group plan that was marked and not recorded. Values always go in as
// bound parameters through RingStore's SQLiteConnection.
// Source of truth: the health_samples table below and `HealthGroupPlan`.
import Foundation
import RingStore
import RingTime

/// The ledger. Like `SQLiteConnection`, use it from one thread or actor at a time (the type is not `Sendable`).
public final class HealthLedger {
    /// The ledger's one table, created when missing.
    public static let schema: SQL = """
CREATE TABLE IF NOT EXISTS health_samples (
  sync_id TEXT PRIMARY KEY,                        -- roshiring....
  kind TEXT NOT NULL CHECK (kind IN ('steps','sleep')),
  day TEXT NOT NULL,                               -- YYYY-MM-DD: the slot's ring day, or the night's wake day
  start_s INTEGER NOT NULL,                        -- Unix seconds
  end_s INTEGER NOT NULL,                          -- Unix seconds
  value INTEGER NOT NULL,                          -- steps, or 0 bed, 2 awake, 3 core, 4 deep, 5 rem (ledger codes)
  version INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_health_kind_day ON health_samples(kind, day);
"""

    /// The open connection.
    let connection: SQLiteConnection

    /// Opens (and creates if needed) the ledger at `path` (":memory:" for a private in-memory one), sets the
    /// busy timeout and creates the table when missing.
    public init(path: String) throws {
        connection = try SQLiteConnection(path: path)
        try connection.setBusyTimeout(milliseconds: RingSchema.busyTimeoutMilliseconds)
        try connection.executeScript(Self.schema)
    }

    /// A fresh in-memory ledger.
    public static func inMemory() throws -> HealthLedger { try HealthLedger(path: ":memory:") }

    /// The rows of `kinds` whose day is in `window`, ordered by group (`HealthGroup` order), then identifier.
    /// A row whose kind or day cannot be read is left out.
    public func rows(kinds: Set<HealthKind>, window: ClosedRange<RingDay>) throws -> [HealthLedgerRow] {
        var out: [HealthLedgerRow] = []
        for kind in HealthKind.allCases where kinds.contains(kind) {
            let found = try connection.query("""
                SELECT sync_id, kind, day, start_s, end_s, value, version FROM health_samples
                WHERE kind = ? AND day >= ? AND day <= ?
                """, [.text(kind.rawValue), .text(window.lowerBound.iso), .text(window.upperBound.iso)])
            out += found.compactMap(Self.row)
        }
        return out.sorted { (HealthGroup(kind: $0.kind, day: $0.day), $0.syncID)
            < (HealthGroup(kind: $1.kind, day: $1.day), $1.syncID) }
    }

    /// Whether the ledger holds no row at all.
    public func isEmpty() throws -> Bool {
        try connection.scalar("SELECT EXISTS (SELECT 1 FROM health_samples)")?.int != 1
    }

    /// Whether every row of the ledger is a mark (value `markValue`), of any kind and day; true when it holds no
    /// row. Then nothing is known to have been sent (`HealthKept.forExport`).
    public func holdsOnlyMarks() throws -> Bool {
        try connection.scalar("SELECT EXISTS (SELECT 1 FROM health_samples WHERE value <> ?)",
                              [.integer(Int64(Self.markValue))])?.int != 1
    }

    /// Every identifier in the ledger, or only those of `kind`, in identifier order.
    public func allSyncIDs(kind: HealthKind? = nil) throws -> [String] {
        let found: [[SQLValue]]
        if let kind {
            found = try connection.query("SELECT sync_id FROM health_samples WHERE kind = ? ORDER BY sync_id",
                                         [.text(kind.rawValue)])
        } else {
            found = try connection.query("SELECT sync_id FROM health_samples ORDER BY sync_id")
        }
        return found.compactMap { $0.first?.string }
    }

    /// The value of a marked row. No wanted sample has it: steps are 1 to 65535, sleep codes 0 and 2 to 5.
    public static let markValue = -1

    /// Marks a group plan before it is applied, in one transaction: for each sample in `plan.writes`, a row
    /// with its identifier, kind, day, start, end and version and the value `markValue` is inserted or
    /// replaced; each existing row whose identifier is in `plan.deletes` gets the value `markValue` (an
    /// identifier with no row gets no mark). So a later plan of the same group sees each marked row as differing
    /// when its sample is wanted, and deletes it when it is neither wanted nor kept (`HealthWanted.keepIDs`). `commit`
    /// replaces the marks of the writes with their rows and removes the deleted rows. When any statement fails,
    /// nothing is marked.
    public func mark(_ plan: HealthGroupPlan) throws {
        try connection.transaction {
            let writeRows = plan.writes.map { sample in
                [SQLValue.text(sample.syncID), .text(sample.kind.rawValue), .text(sample.day.iso),
                 .integer(sample.start), .integer(sample.end), .integer(Int64(Self.markValue)),
                 .integer(sample.version)]
            }
            try connection.executeBatch("""
                INSERT OR REPLACE INTO health_samples (sync_id, kind, day, start_s, end_s, value, version)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, rows: writeRows)
            let deleteRows = plan.deletes.map { [SQLValue.integer(Int64(Self.markValue)), .text($0)] }
            try connection.executeBatch("UPDATE health_samples SET value = ? WHERE sync_id = ?",
                                        rows: deleteRows)
        }
    }

    /// Records one applied group plan in one transaction: each written sample's row is inserted or replaced
    /// (`HealthLedgerRow(_:)`, with its version), and each deleted identifier's row is removed. When any
    /// statement fails, nothing of the plan is recorded.
    public func commit(_ plan: HealthGroupPlan) throws {
        try connection.transaction {
            let writeRows = plan.writes.map { sample -> [SQLValue] in
                let row = HealthLedgerRow(sample)
                return [.text(row.syncID), .text(row.kind.rawValue), .text(row.day.iso), .integer(row.start),
                        .integer(row.end), .integer(Int64(row.value)), .integer(row.version)]
            }
            try connection.executeBatch("""
                INSERT OR REPLACE INTO health_samples (sync_id, kind, day, start_s, end_s, value, version)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, rows: writeRows)
            let deleteRows = plan.deletes.map { [SQLValue.text($0)] }
            try connection.executeBatch("DELETE FROM health_samples WHERE sync_id = ?", rows: deleteRows)
        }
    }

    struct NotALedger: Error {}

    /// The latest day in the ledger file at `path`, of any kind and marks included; rows whose day makes no sense are
    /// left out. A link is not followed, and nothing is made. Nil for anything that is no whole ledger: no later try would
    /// read it. Throws when the ledger may well be whole but can't be read now: then it must stay.
    static func lastDay(inFile path: String) throws -> RingDay? {
        guard try FileType.of(path) == S_IFREG else { return nil }
        func read(_ file: SQLiteConnection) throws -> RingDay? {
            // Not through the index, which holds the days too: it can be damaged or behind while the rows are whole.
            try file.query("SELECT DISTINCT day FROM health_samples NOT INDEXED")
                .compactMap { $0.first?.string.flatMap(RingDay.init(iso:)) }.max()
        }
        do {
            do {
                return try read(SQLiteConnection.openConcurrentReader(path: path))
            } catch let error as SQLiteError where error.asksForAWriter {
                // Stopped in the middle of a write: only a connection that may write can put that right.
                return try read(SQLiteConnection(path: path))
            }
        } catch let error as SQLiteError where error.saysNoLaterTryHelps {
            return nil
        }
    }

    /// The ledger at `url`, made when missing. Throws, and opens nothing, when the file or the folder it is in is a link
    /// or anything else than a file in a folder: what a link leads to is not this app's to change.
    public static func open(at url: URL) throws -> HealthLedger {
        guard try FileType.of(url.deletingLastPathComponent().path) == S_IFDIR else { throw NotALedger() }
        if let type = try FileType.of(url.path), type != S_IFREG { throw NotALedger() }
        return try HealthLedger(path: url.path)
    }

    /// Marks every row of `kind`, before its entries are deleted from Health: whatever becomes of that delete, the
    /// next export writes those still wanted again, and a later removal still knows that some were sent.
    public func markAll(of kind: HealthKind) throws {
        try connection.execute("UPDATE health_samples SET value = ? WHERE kind = ?",
                               [.integer(Int64(Self.markValue)), .text(kind.rawValue)])
    }

    /// Removes every row.
    public func removeAll() throws {
        try connection.execute("DELETE FROM health_samples")
    }

    /// Removes every row of `kind`.
    public func removeAll(of kind: HealthKind) throws {
        try connection.execute("DELETE FROM health_samples WHERE kind = ?", [.text(kind.rawValue)])
    }

    private static func row(_ r: [SQLValue]) -> HealthLedgerRow? {
        guard r.count == 7, let id = r[0].string, let kind = r[1].string.flatMap(HealthKind.init(rawValue:)),
              let day = r[2].string.flatMap(RingDay.init(iso:)), case .integer(let start) = r[3],
              case .integer(let end) = r[4], case .integer(let value) = r[5], case .integer(let version) = r[6]
        else { return nil }
        return HealthLedgerRow(syncID: id, kind: kind, day: day, start: start, end: end, value: Int(value),
                               version: version)
    }
}

/// A ledger belongs to one thread or actor at a time (see `SQLiteConnection`).
@available(*, unavailable)
extension HealthLedger: Sendable {}
