// RingStore: importing a backup of the Mac's ring.db into the phone's database (history import,
// IPHONE-PLAN.md "Migration of existing history"). Source of truth: store.py (tables and keys) and
// tools/make_import_golden.py, whose `reference_import` states the same rules a second time and
// writes the golden file the tests compare with.
//
// Rules:
// - The backup is opened read-only and immutable and is never changed. It must pass
//   PRAGMA integrity_check and have store.py's tables and columns (older backups may lack
//   battery_log, link_log, morning_notes and the columns store.py adds later).
// - A file is identified by its SHA-256; the phone-only ledger `phone_imports` records each import
//   once, so importing the same file again writes nothing.
// - Rows are copied by store.py's keys. A key the phone does not have is added with a plain INSERT;
//   a key it has is left as it is (counted "present" when the values match, a "conflict" when not).
//   Nothing is replaced, updated or deleted, and everything runs under `withNoDeletes`.
// - A night is added only when no phone night has its start or overlaps it (store.upsert_sleep's
//   rule, without the delete); its stages come with it.
// - Raw replies are copied as reply batches (grouped as the re-parse groups them), each with local
//   ids and a new local batch number. A batch the phone already has (same synced_at, label and
//   packets, in order) is not copied again; two identical batches in one backup stay two.
// - Everything, ledger row included, is one transaction: an import is written whole or not at all.
//
// Not done here (later plan steps): batch_uid, re-parse ordered by (synced_at, id), chronological
// replay. Until then a re-parse replays imported batches after the phone's own, in id order.
import Foundation
import RingTime

/// Rows of one table in one import. `source` = `added` + `present` + `conflicts` + `skipped`.
public struct ImportCounts: Hashable, Sendable {
    /// Rows read from the backup.
    public var source = 0
    /// Rows written into the phone's database.
    public var added = 0
    /// Rows the phone already had with the same values.
    public var present = 0
    /// Rows whose key (or night) the phone already had with other values; the phone's row was kept.
    public var conflicts = 0
    /// Rows that cannot be keyed (a NULL key column, or a sleep stage whose night is not in the backup).
    public var skipped = 0

    public init(source: Int = 0, added: Int = 0, present: Int = 0, conflicts: Int = 0, skipped: Int = 0) {
        self.source = source
        self.added = added
        self.present = present
        self.conflicts = conflicts
        self.skipped = skipped
    }
}

/// What one history import did.
public struct HistoryImportReport: Hashable, Sendable {
    /// The backup's file name (never its folder).
    public var sourceName: String
    /// SHA-256 of the backup file, lower-case hex: its key in `phone_imports`.
    public var sha256: String
    /// True when this file was imported before: it was checked again (format and integrity), but no rows
    /// were merged and nothing was written.
    public var alreadyImported: Bool
    /// Rows per table (`HistoryImport.tables`); empty when `alreadyImported`.
    public var tables: [String: ImportCounts]
    /// Optional tables the backup does not have (an older backup), in `HistoryImport.optionalTables` order.
    public var missingTables: [String]
    /// The app's own files in a phone backup, by name (`BackupFiles`). They are only read here, also from a backup that
    /// was imported before: the app brings them back.
    public var files: [String: Data]

    public init(sourceName: String, sha256: String, alreadyImported: Bool, tables: [String: ImportCounts],
                missingTables: [String], files: [String: Data] = [:]) {
        self.sourceName = sourceName
        self.sha256 = sha256
        self.alreadyImported = alreadyImported
        self.tables = tables
        self.missingTables = missingTables
        self.files = files
    }

    /// Rows written into the phone's database, all tables together.
    public var rowsAdded: Int { tables.values.reduce(0) { $0 + $1.added } }
}

/// Why a file was not imported. Nothing was written to the phone's database in any of these cases.
public enum HistoryImportError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The file could not be opened or read.
    case cannotRead(String)
    /// The file is not an SQLite database.
    case notSQLite
    /// The file is an SQLite database that fails its integrity check (the first message).
    case damaged(String)
    /// The compressed backup unpacks past the import safety limit (`limitBytes`).
    case tooLarge(limitBytes: Int64)
    /// The file is an SQLite database without the ring history's tables or columns (those listed,
    /// "table" or "table.column").
    case notRingDatabase(missing: [String])
    /// The file is the phone's own database.
    case sameDatabase
    /// The file was saved by a newer version of the app, in a format this version does not know
    /// (`RingSchema.formatVersion`). Nothing was read into this database.
    case newerFormat(found: Int, supported: Int)

    public var description: String {
        switch self {
        case .cannotRead(let why): return "The backup file could not be read (\(why))."
        case .notSQLite: return "The file is not a ring history backup."
        case .damaged(let why): return "The backup file is damaged (\(why))."
        case .tooLarge(let limit):
            let gib: Int64 = 1024 * 1024 * 1024
            let label = limit >= gib && limit % gib == 0 ? "\(limit / gib) GiB" : "\(max(1, limit / (1024 * 1024))) MiB"
            return "The backup file is larger than the \(label) import limit."
        case .notRingDatabase(let missing):
            return "The file is not a ring history backup (missing: \(missing.joined(separator: ", ")))."
        case .sameDatabase: return "The file is the app's own history."
        case .newerFormat(let found, let supported):
            return "The backup was saved by a newer version of the app (format \(found); this version reads up to \(supported))."
        }
    }
}

/// One row of the import ledger.
public struct HistoryImportRecord: Hashable, Sendable {
    public var sha256: String
    public var importedAt: String
    public var kind: String
    public var sourceName: String
    /// The counts as stored (JSON, keys sorted).
    public var countsJSON: String
}

public enum HistoryImport {
    /// `phone_imports.kind` for a backup of the Mac's ring.db, as "Import history from your Mac" stored it until 0.7.6.
    public static let kind = "mac-backup"

    /// `phone_imports.kind` for a file picked in Restore from a backup: a copy the phone itself saved in its backups
    /// folder (`ring-phone-YYYY-MM-DD.db`, `RingDatabase.writeBackup`) or, since 0.7.6, one of the Mac's.
    public static let phoneBackupKind = "phone-backup"

    /// The tables an import copies, in the order it copies them.
    public static let tables = ["samples", "sleep_sessions", "sleep_stages", "raw_packets", "sync_runs",
                                "battery_log", "link_log", "morning_notes"]

    /// Tables every ring database has, with the columns that must be there.
    static let requiredTables: [(table: String, columns: [String])] = [
        ("samples", ["kind", "ts", "value"]),
        ("sleep_sessions", ["start", "end", "wake_day"]),
        ("sleep_stages", ["session", "ts", "stage", "minutes"]),
        ("raw_packets", ["id", "synced_at", "label", "hex"]),
        ("sync_runs", ["synced_at", "battery", "notes"]),
    ]

    /// Tables an older backup may not have yet; when present, these columns must be there.
    static let optionalTables: [(table: String, columns: [String])] = [
        ("battery_log", ["ts", "percent", "charging", "source"]),
        ("link_log", ["ts", "linked"]),
        ("morning_notes", ["day", "created_at", "facts", "note_values", "plain", "fixed", "source",
                           "ai_text", "reason", "sent", "sent_instructions", "sent_at"]),
    ]

    /// The counts as the ledger stores them: JSON with sorted keys and no spaces (Python's
    /// `json.dumps(counts, sort_keys=True, separators=(",", ":"))`).
    public static func countsJSON(_ tables: [String: ImportCounts]) -> String {
        let items = tables.keys.sorted().map { name -> String in
            let c = tables[name]!
            return "\"\(name)\":{\"added\":\(c.added),\"conflicts\":\(c.conflicts),\"present\":\(c.present),"
                + "\"skipped\":\(c.skipped),\"source\":\(c.source)}"
        }
        return "{" + items.joined(separator: ",") + "}"
    }

    /// The columns of each table the backup has (nil for a missing optional table), after the
    /// integrity check. Throws `HistoryImportError` when the file is not a sound ring database.
    /// Each name must be a real table in the file (`type='table'` in sqlite_master): a view with a
    /// table's name is refused, listed as missing, even for an optional table.
    static func checkSource(_ src: SQLiteConnection) throws -> [String: [String]?] {
        var found: [String: [String]?] = [:]
        var notTables: Set<String> = []
        do {
            // The format number first: it comes from the file's header alone, so a newer file is named as
            // newer even if this version's SQLite can't read its tables.
            let format = try RingSchema.storedFormat(src)
            guard format <= RingSchema.formatVersion else {
                throw HistoryImportError.newerFormat(found: format, supported: RingSchema.formatVersion)
            }
            let first = try src.scalar("PRAGMA integrity_check")?.string ?? ""
            guard first == "ok" else { throw HistoryImportError.damaged(first) }
            for table in tables {
                let names = try src.query("SELECT name FROM pragma_table_info(?)", [.text(table)])
                    .compactMap { $0.first?.string }
                guard !names.isEmpty else {
                    found.updateValue(nil, forKey: table)
                    continue
                }
                let isTable = try src.scalar(
                    "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ? COLLATE NOCASE",
                    [.text(table)])?.int ?? 0
                if isTable == 1 {
                    found[table] = names
                } else {
                    found.updateValue(nil, forKey: table)
                    notTables.insert(table)
                }
            }
        } catch let error as SQLiteError {
            throw sourceError(error)
        }
        var missing: [String] = []
        for (table, columns) in requiredTables + optionalTables {
            guard let have = found[table] ?? nil else {
                if requiredTables.contains(where: { $0.table == table }) || notTables.contains(table) {
                    missing.append(table)
                }
                continue
            }
            missing += columns.filter { !have.contains($0) }.map { "\(table).\($0)" }
        }
        guard missing.isEmpty else { throw HistoryImportError.notRingDatabase(missing: missing) }
        return found
    }

    /// A SQLite error from the backup as an import error.
    static func sourceError(_ error: SQLiteError) -> HistoryImportError {
        switch error.code & 0xFF {
        case 26: return .notSQLite                       // SQLITE_NOTADB
        case 11: return .damaged(error.message)          // SQLITE_CORRUPT
        default: return .cannotRead(error.description)
        }
    }
}

extension RingDatabase {
    /// Imports a backup of the Mac's ring.db (a dated `ring-YYYY-MM-DD.db`) or of a phone's into this
    /// database. Pass a private copy of the file (the app copies the picked file with a file coordinator
    /// first): it is opened read-only and immutable and never
    /// changed. `now` is the local time recorded in the ledger, and `kind` the ledger's kind
    /// (`HistoryImport.kind` for a Mac backup, `HistoryImport.phoneBackupKind` for a phone backup).
    ///
    /// The import adds only what the phone does not have yet and changes no existing row. Every file is
    /// checked first (format, then integrity), also one already in the ledger; then a file whose digest
    /// is in the ledger ends the import with nothing added. Throws `HistoryImportError` when the file is not a
    /// sound ring database (nothing is written then), or a `SQLiteError` from the phone's database
    /// (the transaction is rolled back).
    @discardableResult
    public func importHistory(fromBackupAt path: String, now: WallMinute,
                              kind: String = HistoryImport.kind) throws -> HistoryImportReport {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if let mine = connection.filePath, Self.samePath(mine, path) {
            throw HistoryImportError.sameDatabase
        }
        let digest: String
        do {
            digest = try RingSHA256.hex(fileAtPath: path)
        } catch {
            throw HistoryImportError.cannotRead(String(describing: error))
        }
        // No "already imported" before the file is checked: a file this version can't read (a newer format)
        // is refused even when its digest is in the ledger. The ledger is read inside the transaction below.
        var extractedDir: URL?
        defer {
            if let extractedDir { try? FileManager.default.removeItem(at: extractedDir) }
        }
        let openPath: String
        if BackupGzip.isGzipFile(atPath: path) {
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("ring-import-gz-" + UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
                extractedDir = work
                let dbPath = work.appendingPathComponent("backup.db").path
                try BackupGzip.decompress(from: path, to: dbPath)
                openPath = dbPath
            } catch BackupGzipError.tooLarge(let limit) {
                throw HistoryImportError.tooLarge(limitBytes: limit)
            } catch BackupGzipError.corrupt(let why) {
                throw HistoryImportError.damaged(why)
            } catch {
                throw HistoryImportError.cannotRead(String(describing: error))
            }
        } else if path.lowercased().hasSuffix(".gz") {
            throw HistoryImportError.notSQLite
        } else {
            openPath = path
        }
        let src: SQLiteConnection
        do {
            src = try SQLiteConnection.openReadOnly(path: openPath)
        } catch let error as SQLiteError {
            throw HistoryImportError.cannotRead(error.description)
        }
        let columns = try HistoryImport.checkSource(src)
        let missing = HistoryImport.optionalTables.map { $0.table }.filter { (columns[$0] ?? nil) == nil }
        let files: [String: Data]
        do {
            files = kind == HistoryImport.phoneBackupKind ? try BackupFiles.read(src) : [:]
        } catch let error as SQLiteError {
            throw HistoryImport.sourceError(error)
        }

        typealias Outcome = (counts: [String: ImportCounts], again: Bool)
        let result: Outcome = try withNoDeletes { () throws -> Outcome in
            try connection.transaction { () throws -> Outcome in
                try connection.executeScript(RingSchema.phoneImportsTable)
                if try ledgerHas(digest) { return ([:], true) }
                let counts = try merge(from: src, columns: columns)
                try connection.execute("""
                    INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) VALUES (?,?,?,?,?)
                    """, [.text(digest), .text(now.iso), .text(kind), .text(name),
                          .text(HistoryImport.countsJSON(counts))])
                return (counts, false)
            }
        }
        return HistoryImportReport(sourceName: name, sha256: digest, alreadyImported: result.again,
                                   tables: result.counts, missingTables: result.again ? [] : missing, files: files)
    }

    /// The import ledger, oldest first (empty before the first import).
    public func historyImports() throws -> [HistoryImportRecord] {
        guard try connection.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name='phone_imports'")?.int == 1 else {
            return []
        }
        return try connection.query("""
            SELECT sha256, imported_at, kind, source_name, counts FROM phone_imports ORDER BY imported_at, source_name
            """).map { r in
            HistoryImportRecord(sha256: r[0].string ?? "", importedAt: r[1].string ?? "", kind: r[2].string ?? "",
                                sourceName: r[3].string ?? "", countsJSON: r[4].string ?? "")
        }
    }

    // MARK: - Internals

    private func ledgerHas(_ digest: String) throws -> Bool {
        guard try connection.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name='phone_imports'")?.int == 1 else {
            return false
        }
        return try connection.scalar("SELECT COUNT(*) FROM phone_imports WHERE sha256=?", [.text(digest)])?.int ?? 0 > 0
    }

    static func samePath(_ a: String, _ b: String) -> Bool {
        func canonical(_ p: String) -> String {
            URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path
        }
        return canonical(a) == canonical(b)
    }

    /// Reads every row of the backup (`src`) and adds what this database lacks. Runs inside the
    /// import's transaction.
    private func merge(from src: SQLiteConnection, columns: [String: [String]?]) throws -> [String: ImportCounts] {
        var out: [String: ImportCounts] = [:]
        for table in HistoryImport.tables { out[table] = ImportCounts() }
        func has(_ table: String, _ column: String) -> Bool { (columns[table] ?? nil)?.contains(column) ?? false }
        func read(_ query: () throws -> [[SQLValue]]) throws -> [[SQLValue]] {
            do { return try query() } catch let error as SQLiteError { throw HistoryImport.sourceError(error) }
        }

        // samples (kind, ts)
        for r in try read({ try src.query("SELECT kind, ts, value FROM samples ORDER BY kind, ts") }) {
            try keyed(&out["samples"]!, key: [r[0], r[1]], values: [r[2]],
                      same: "SELECT value IS ? FROM samples WHERE kind=? AND ts=?",
                      insert: "INSERT INTO samples (kind, ts, value) VALUES (?,?,?)", row: r)
        }

        // sleep_sessions (start), with store.upsert_sleep's overlap rule
        var addedNights = Set<SQLValue>(), sourceNights = Set<SQLValue>()
        for r in try read({ try src.query("SELECT start, end, wake_day FROM sleep_sessions ORDER BY start") }) {
            out["sleep_sessions"]!.source += 1
            let start = r[0]
            if start.isNull {
                out["sleep_sessions"]!.skipped += 1
                continue
            }
            sourceNights.insert(start)
            if let same = try connection.query(
                "SELECT end IS ? AND wake_day IS ? FROM sleep_sessions WHERE start=?", [r[1], r[2], start]).first {
                if same.first?.int == 1 { out["sleep_sessions"]!.present += 1 } else { out["sleep_sessions"]!.conflicts += 1 }
            } else if try connection.scalar("SELECT COUNT(*) FROM sleep_sessions WHERE start < ? AND end > ?",
                                             [r[1], start])?.int ?? 0 > 0 {
                out["sleep_sessions"]!.conflicts += 1
            } else {
                try connection.execute("INSERT INTO sleep_sessions (start, end, wake_day) VALUES (?,?,?)", r)
                addedNights.insert(start)
                out["sleep_sessions"]!.added += 1
            }
        }

        // sleep_stages (session, ts): added only with their night
        for r in try read({ try src.query("SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts, rowid") }) {
            out["sleep_stages"]!.source += 1
            if r[0].isNull || r[1].isNull {
                out["sleep_stages"]!.skipped += 1
                continue
            }
            if let same = try connection.query(
                "SELECT stage IS ? AND minutes IS ? FROM sleep_stages WHERE session=? AND ts=?",
                [r[2], r[3], r[0], r[1]]).first {
                if same.first?.int == 1 { out["sleep_stages"]!.present += 1 } else { out["sleep_stages"]!.conflicts += 1 }
            } else if addedNights.contains(r[0]) {
                try connection.execute("INSERT INTO sleep_stages (session, ts, stage, minutes) VALUES (?,?,?,?)", r)
                out["sleep_stages"]!.added += 1
            } else if sourceNights.contains(r[0]) {
                out["sleep_stages"]!.conflicts += 1
            } else {
                out["sleep_stages"]!.skipped += 1
            }
        }

        // raw_packets: whole reply batches, plain INSERTs, local ids and batch numbers
        var have: [RawBatch: Int] = [:]
        for batch in RawBatch.groups(try connection.query(
            "SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id")) {
            have[batch, default: 0] += 1
        }
        let sourceRaw = try read {
            try has("raw_packets", "batch")
                ? src.query("SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id")
                : src.query("SELECT synced_at, label, hex, NULL FROM raw_packets ORDER BY id")
        }
        var nextBatch = Int64(try connection.scalar("SELECT COALESCE(MAX(batch), 0) + 1 FROM raw_packets")?.int ?? 1)
        var rawInsertRows: [[SQLValue]] = []
        for batch in RawBatch.groups(sourceRaw) {
            out["raw_packets"]!.source += batch.hexes.count
            if let n = have[batch], n > 0 {
                have[batch] = n - 1
                out["raw_packets"]!.present += batch.hexes.count
                continue
            }
            let number = SQLValue.integer(nextBatch)
            nextBatch += 1
            for hex in batch.hexes {
                rawInsertRows.append([batch.syncedAt, batch.label, hex, number])
            }
            out["raw_packets"]!.added += batch.hexes.count
        }
        try connection.executeBatch("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)",
                                    rows: rawInsertRows)

        // sync_runs (synced_at); status is 'ok' for backups from before the column (store.py's default)
        let runs = try read {
            try has("sync_runs", "status")
                ? src.query("SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at")
                : src.query("SELECT synced_at, battery, notes, 'ok' FROM sync_runs ORDER BY synced_at")
        }
        for r in runs {
            try keyed(&out["sync_runs"]!, key: [r[0]], values: [r[1], r[2], r[3]],
                      same: "SELECT battery IS ? AND notes IS ? AND status IS ? FROM sync_runs WHERE synced_at=?",
                      insert: "INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?)", row: r)
        }

        // battery_log (ts, source)
        if has("battery_log", "ts") {
            for r in try read({ try src.query("SELECT ts, percent, charging, source FROM battery_log ORDER BY ts, source") }) {
                try keyed(&out["battery_log"]!, key: [r[0], r[3]], values: [r[1], r[2]],
                          same: "SELECT percent IS ? AND charging IS ? FROM battery_log WHERE ts=? AND source=?",
                          insert: "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?,?,?,?)", row: r)
            }
        }

        // link_log (ts); hid_devices is NULL for backups from before the column
        if has("link_log", "ts") {
            let links = try read {
                try has("link_log", "hid_devices")
                    ? src.query("SELECT ts, linked, hid_devices FROM link_log ORDER BY ts")
                    : src.query("SELECT ts, linked, NULL FROM link_log ORDER BY ts")
            }
            for r in links {
                try keyed(&out["link_log"]!, key: [r[0]], values: [r[1], r[2]],
                          same: "SELECT linked IS ? AND hid_devices IS ? FROM link_log WHERE ts=?",
                          insert: "INSERT INTO link_log (ts, linked, hid_devices) VALUES (?,?,?)", row: r)
            }
        }

        // morning_notes (day)
        if has("morning_notes", "day") {
            let notes = try read { try src.query("""
                SELECT day, created_at, facts, note_values, plain, fixed, source, ai_text, reason, sent, \
                sent_instructions, sent_at FROM morning_notes ORDER BY day
                """) }
            for r in notes {
                try keyed(&out["morning_notes"]!, key: [r[0]], values: Array(r[1...]),
                          same: """
                            SELECT created_at IS ? AND facts IS ? AND note_values IS ? AND plain IS ? AND fixed IS ? \
                            AND source IS ? AND ai_text IS ? AND reason IS ? AND sent IS ? AND sent_instructions IS ? \
                            AND sent_at IS ? FROM morning_notes WHERE day=?
                            """,
                          insert: """
                            INSERT INTO morning_notes (day, created_at, facts, note_values, plain, fixed, source, \
                            ai_text, reason, sent, sent_instructions, sent_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                            """, row: r)
            }
        }
        return out
    }

    /// One row of a keyed table: skipped (a NULL key column), added, present or a conflict.
    private func keyed(_ counts: inout ImportCounts, key: [SQLValue], values: [SQLValue], same: SQL, insert: SQL,
                       row: [SQLValue]) throws {
        counts.source += 1
        if key.contains(where: \.isNull) {
            counts.skipped += 1
            return
        }
        if let got = try connection.query(same, values + key).first {
            if got.first?.int == 1 { counts.present += 1 } else { counts.conflicts += 1 }
        } else {
            try connection.execute(insert, row)
            counts.added += 1
        }
    }
}

/// One reply batch of raw_packets: synced_at, label and the packets' hex in id order. Rows are grouped
/// as the re-parse groups them: contiguous rows with the same batch number, or for rows without one
/// (stored before batches were numbered) the same (synced_at, label).
struct RawBatch: Hashable {
    var syncedAt: SQLValue
    var label: SQLValue
    var hexes: [SQLValue]

    /// Canonical form of a raw_packets.hex value so legacy spaced-hex text and binary BLOB rows
    /// compare equal and valid imported packets store compactly as BLOBs.
    static func canonical(_ value: SQLValue) -> SQLValue {
        switch value {
        case .blob: return value
        case .text(let s): return PacketHex.decode(s).map(SQLValue.blob) ?? value
        default: return value
        }
    }

    /// `rows` are (synced_at, label, hex, batch) in id order.
    static func groups(_ rows: [[SQLValue]]) -> [RawBatch] {
        struct Key: Equatable {
            var legacy: Bool          // no batch number: a run of the same (synced_at, label)
            var batch: SQLValue
            var syncedAt: SQLValue
            var label: SQLValue
        }
        var out: [RawBatch] = []
        var last: Key?
        for r in rows {
            let key = Key(legacy: r[3].isNull, batch: r[3], syncedAt: r[0], label: r[1])
            if key != last {
                out.append(RawBatch(syncedAt: r[0], label: r[1], hexes: []))
                last = key
            }
            out[out.count - 1].hexes.append(canonical(r[2]))
        }
        return out
    }
}
