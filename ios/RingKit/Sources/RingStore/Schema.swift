// RingStore: the fixed schema and its additive migrations.
// Source of truth: store.py (SCHEMA and connect()). The schema text below is store.py's SCHEMA,
// character for character: SQLite keeps each CREATE statement's text in sqlite_master, and the
// schema golden (tools/make_schema_golden.py) checks that both hosts end with the same dump.
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
import Foundation

/// Why a ring database could not be opened.
public enum RingSchemaError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The file was written by a newer version of the app, in a format this version does not know
    /// (`PRAGMA user_version` above `RingSchema.formatVersion`). Nothing in the file was changed.
    case newerFormat(found: Int, supported: Int)

    public var description: String {
        switch self {
        case .newerFormat(let found, let supported):
            return "The ring history was saved by a newer version of the app (format \(found); this version reads up to \(supported)). Update the app to open it. Nothing was changed."
        }
    }
}

public enum RingSchema {
    /// The database format this code writes and reads, kept in `PRAGMA user_version` (store.py's
    /// FORMAT_VERSION). 0 is every file from before formats were numbered; `migrate` brings those to 1.
    /// Raise it, here and in store.py together, only with a migration that an older version could
    /// misread, so the older version refuses the file instead of misreading it.
    public static let formatVersion = 1

    /// The format number in `db`'s header (`PRAGMA user_version`).
    public static func storedFormat(_ db: SQLiteConnection) throws -> Int {
        try db.scalar("PRAGMA user_version")?.int ?? 0
    }

    /// Throws `RingSchemaError.newerFormat` when `db` was written in a format newer than this code knows.
    public static func checkFormat(_ db: SQLiteConnection) throws {
        let found = try storedFormat(db)
        if found > formatVersion { throw RingSchemaError.newerFormat(found: found, supported: formatVersion) }
    }
    /// The linked SQLite library's version, e.g. "3.45.1".
    public static var sqliteVersion: String { SQLiteConnection.libraryVersion }

    /// How long a write waits for another connection's lock (the Mac's 30 s rule from the plan).
    public static let busyTimeoutMilliseconds: Int32 = 30_000

    /// store.py's SCHEMA (without its first and last newline). Every statement is CREATE ... IF NOT EXISTS.
    public static let script: SQL = """
CREATE TABLE IF NOT EXISTS samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
CREATE TABLE IF NOT EXISTS sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER, PRIMARY KEY (session, ts));
CREATE TABLE IF NOT EXISTS raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT);
CREATE TABLE IF NOT EXISTS sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
CREATE TABLE IF NOT EXISTS battery_log (ts TEXT, percent INTEGER, charging INTEGER, source TEXT,
                                        PRIMARY KEY (ts, source));
CREATE TABLE IF NOT EXISTS link_log (ts TEXT PRIMARY KEY, linked INTEGER, hid_devices INTEGER);
CREATE TABLE IF NOT EXISTS morning_notes (
  day TEXT PRIMARY KEY,                -- wake day, YYYY-MM-DD
  created_at TEXT NOT NULL,            -- local time of the last write, YYYY-MM-DDTHH:MM
  facts TEXT NOT NULL,                 -- JSON: the "facts" part of the bundle
  note_values TEXT NOT NULL,           -- JSON: {"values": ..., "local": ...}
  plain TEXT NOT NULL,                 -- plain_text(bundle)
  fixed TEXT NOT NULL DEFAULT '',      -- fixed_sentence(bundle), shown under either note
  source TEXT NOT NULL CHECK (source IN ('plain','ai')),
  ai_text TEXT,                        -- accepted reply with values put in; NULL unless source = 'ai'
  reason TEXT NOT NULL,                -- reason code; 'ok' when source = 'ai'
  sent TEXT,                           -- exact stdin handed to the tool, written right BEFORE the child starts
  sent_instructions TEXT,              -- exact note_prompt.txt content handed with it; NULL if none
  sent_at TEXT                         -- local time the child was started, YYYY-MM-DDTHH:MM; NULL if none
);
CREATE TABLE IF NOT EXISTS past_samples (
  kind TEXT, ts TEXT, value REAL,      -- a reading that is no longer the one shown for (kind, ts)
  why TEXT NOT NULL,                   -- 'replaced' (a later sync), 'rebuild' (a re-parse)
  PRIMARY KEY (kind, ts, value)        -- each value once; rows are only ever added
);
CREATE TABLE IF NOT EXISTS past_sleep (
  start TEXT, end TEXT, wake_day TEXT, -- a night that is no longer the one shown
  stages TEXT NOT NULL,                -- its stages as ts|stage|minutes, joined by ';'
  why TEXT NOT NULL,                   -- 'replaced', 'refused' (worse than the stored night), 'rebuild'
  PRIMARY KEY (start, end, stages)
);
"""

    /// Phone-only, additive: the ledger of imported files (IPHONE-PLAN.md, Storage: `phone_imports(sha256 PK)`).
    /// store.py has no such table yet, so it is not part of `script` and a new database still matches
    /// store.py's schema exactly (golden f). The history import creates it in its own transaction.
    /// The text is the one in `tools/make_import_golden.py` (PHONE_IMPORTS_DDL), character for character;
    /// when the Mac's Phase A migrations add the table, they use the same text.
    public static let phoneImportsTable: SQL = """
CREATE TABLE IF NOT EXISTS phone_imports (
  sha256 TEXT PRIMARY KEY,             -- SHA-256 of the imported file, lower-case hex
  imported_at TEXT NOT NULL,           -- local time of the import, YYYY-MM-DDTHH:MM
  kind TEXT NOT NULL,                  -- what was imported: 'mac-backup'
  source_name TEXT NOT NULL,           -- the file's name only (ring-YYYY-MM-DD.db), never a path
  counts TEXT NOT NULL                 -- JSON: rows per table (source, added, present, conflicts, skipped)
);
"""

    /// Columns added after a table first shipped. Each is added once, when missing, and never removed.
    /// Rows written before the column existed keep its default (NULL, or 'ok' for sync_runs.status).
    static let additiveColumns: [(table: String, column: String, alter: SQL)] = [
        ("sync_runs", "status", "ALTER TABLE sync_runs ADD COLUMN status TEXT DEFAULT 'ok'"),   // pre-2026-11-15
        ("link_log", "hid_devices", "ALTER TABLE link_log ADD COLUMN hid_devices INTEGER"),     // pre-positive-control
        ("raw_packets", "batch", "ALTER TABLE raw_packets ADD COLUMN batch INTEGER"),           // NULL for older rows
    ]

    /// Indexes created after additive columns are in place (so legacy DBs gain `raw_packets.batch` first).
    public static let indexes: SQL = """
CREATE INDEX IF NOT EXISTS idx_sleep_wake_day ON sleep_sessions(wake_day);
CREATE INDEX IF NOT EXISTS idx_raw_batch ON raw_packets(batch);
"""

    /// Brings `db` to the current schema, the same steps as store.py's connect():
    /// 1. a sleep_stages table from before 2026-11-14 (no PRIMARY KEY (session, ts)) is kept as sleep_stages_v1;
    /// 2. a legacy rowid samples table is migrated in-transaction into WITHOUT ROWID;
    /// 3. every CREATE TABLE IF NOT EXISTS;
    /// 4. the additive columns;
    /// 5. the indexes;
    /// 6. the format number (`formatVersion`).
    /// Runs in one transaction. A file in a newer format (`checkFormat`) is refused before any change.
    /// `locked` runs inside the write lock, once the format has passed there (RingDatabase releases its
    /// read-only look's read lock in it, so no other writer gets in between the two locks).
    static func migrate(_ db: SQLiteConnection, locked: () throws -> Void = {}) throws {
        try checkFormat(db)
        try db.transaction {
            try checkFormat(db)   // again inside the lock: another connection may have written meanwhile
            try locked()
            if let old = try db.scalar("SELECT sql FROM sqlite_master WHERE name='sleep_stages'")?.string,
               !old.contains("PRIMARY KEY (session, ts)") {
                try db.execute("ALTER TABLE sleep_stages RENAME TO sleep_stages_v1")
            }
            try migrateSamplesWithoutRowid(db)
            try db.executeScript(script)
            for item in additiveColumns {
                let names = try db.query("SELECT name FROM pragma_table_info(?)", [.text(item.table)])
                    .compactMap { $0.first?.string }
                if !names.contains(item.column) {
                    try db.execute(item.alter)
                }
            }
            try db.executeScript(indexes)
            if try storedFormat(db) != formatVersion {
                try db.execute(SQL(trusted: "PRAGMA user_version = \(formatVersion)"))
            }
        }
    }

    /// Step 2 of `migrate`, inside its transaction, the same as store.py's _samples_without_rowid:
    /// copy into a WITHOUT ROWID table, check every keyed row arrived, then swap. A failed check
    /// throws, so the transaction rolls back and the old table stays as it was. Rows with a NULL kind
    /// or ts (possible only in the old table, never read) are the only ones left out. A leftover
    /// samples_v2 is empty scaffolding from a copy that stopped and is replaced.
    static func migrateSamplesWithoutRowid(_ db: SQLiteConnection) throws {
        guard let old = try db.scalar("SELECT sql FROM sqlite_master WHERE type='table' AND name='samples'")?.string,
              !old.uppercased().contains("WITHOUT ROWID") else { return }
        try db.execute("DROP TABLE IF EXISTS samples_v2")
        try db.execute("CREATE TABLE samples_v2 (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts)) WITHOUT ROWID")
        try db.execute("""
            INSERT INTO samples_v2 (kind, ts, value) \
            SELECT kind, ts, value FROM samples WHERE kind IS NOT NULL AND ts IS NOT NULL
            """)
        let want = try db.scalar("SELECT COUNT(*) FROM samples WHERE kind IS NOT NULL AND ts IS NOT NULL")?.int ?? -1
        let got = try db.scalar("SELECT COUNT(*) FROM samples_v2")?.int ?? -2
        guard want == got else {
            throw SQLiteError(code: SQLITE_ERROR, message: "samples rebuild copied \(got) of \(want) rows; left as it was")
        }
        try db.execute("DROP TABLE samples")
        try db.execute("ALTER TABLE samples_v2 RENAME TO samples")
    }
}
