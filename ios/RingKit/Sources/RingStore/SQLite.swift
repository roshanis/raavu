// RingStore: a thin, safe wrapper around SQLite's C API.
//
// - Every statement is prepared; values always travel as bound parameters, never inside SQL text.
// - SQL text is a `SQL` value, which can only be written as a string literal in source code, so no
//   caller can build SQL out of runtime values.
// - One statement per call (`execute`, `query`); several only through `executeScript`, which takes no
//   values and is used for the fixed schema.
// - Errors come back as `SQLiteError`; nothing traps.
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLiteAndroid)
import CSQLiteAndroid
#else
import CSQLite
#endif
import Foundation

/// SQL text that comes from a string literal in source code. It deliberately does not accept string
/// interpolation, so values can never be pasted into SQL: they go in as `SQLValue` bindings.
public struct SQL: ExpressibleByStringLiteral, Hashable, Sendable, CustomStringConvertible {
    public let text: String

    public init(stringLiteral value: StaticString) {
        text = value.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }
    }

    /// For RingStore's own fixed statements (and tests), never for text that holds values.
    init(trusted text: String) { self.text = text }

    public var description: String { text }
}

/// One SQLite value, as bound to a parameter or read from a column.
public enum SQLValue: Hashable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob([UInt8])

    public init(_ value: Int) { self = .integer(Int64(value)) }
    public init(_ value: Int?) { self = value.map { .integer(Int64($0)) } ?? .null }
    public init(_ value: Double) { self = .real(value) }
    public init(_ value: String) { self = .text(value) }
    public init(_ value: String?) { self = value.map { .text($0) } ?? .null }

    public var isNull: Bool { self == .null }

    /// The value as an integer: integers as they are, reals truncated toward zero, otherwise nil.
    public var int: Int? {
        switch self {
        case .integer(let v): return Int(exactly: v)
        case .real(let v): return v.isFinite && abs(v) < 9.0e18 ? Int(v) : nil
        default: return nil
        }
    }

    /// The value as a real: reals as they are, integers converted, otherwise nil.
    public var double: Double? {
        switch self {
        case .integer(let v): return Double(v)
        case .real(let v): return v
        default: return nil
        }
    }

    /// The value as text, or nil for anything but text.
    public var string: String? {
        if case .text(let s) = self { return s }
        return nil
    }
}

/// A failed SQLite call: the result code and SQLite's message.
public struct SQLiteError: Error, CustomStringConvertible, Equatable {
    public let code: Int32
    public let message: String

    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "SQLite error \(code): \(message)" }

    /// The enclosing transaction was rolled back (by SQLite after a serious error, or by a stray
    /// ROLLBACK), so the work of this call could no longer be part of it. Nothing was written.
    public static let transactionLost = SQLiteError(code: SQLITE_ABORT,
                                                    message: "the enclosing transaction was rolled back")

    /// The file is no database, a damaged one, or one without what was asked for: no later try would read it.
    public var saysNoLaterTryHelps: Bool { [SQLITE_ERROR, SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_FORMAT].contains(code & 0xFF) }

    /// A reader can't put right what a stopped write left behind; a connection that may write can.
    public var asksForAWriter: Bool { [SQLITE_READONLY, SQLITE_CANTOPEN].contains(code & 0xFF) }

    /// Whether this error says the enclosing transaction is gone.
    public var isTransactionLost: Bool { self == SQLiteError.transactionLost }
}

/// One open SQLite database.
///
/// Use a connection from one thread or actor at a time; that is required for correctness, not just
/// speed. SQLite's serialized mode only makes each C call atomic: a `transaction {}` from one thread
/// would take in another thread's writes (and its COMMIT or ROLLBACK would end them), and the error
/// message read after a failed call could be the other thread's. The type is deliberately not
/// `Sendable`, so Swift 6 code cannot hand one connection to two concurrency domains.
public final class SQLiteConnection {
    /// The C handle. Valid until the connection is deallocated.
    let handle: OpaquePointer

    /// How many `transaction {}` calls are running on this connection.
    private var transactionDepth = 0

    /// Opens (and creates if needed) the database at `path`. ":memory:" gives a private in-memory one.
    public convenience init(path: String) throws {
        try self.init(filename: path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
    }

    /// Opens the database file at `path` read-only and immutable (SQLite URI `mode=ro&immutable=1`):
    /// SQLite neither writes to the file nor creates a journal, WAL or lock file next to it, and
    /// assumes nobody else changes it while it is open. For a private copy of someone else's file,
    /// such as a backup to import. A missing file fails here; a file that is not SQLite fails on the
    /// first statement (SQLITE_NOTADB).
    ///
    /// The file's own schema is not trusted (`PRAGMA trusted_schema = OFF`): a view, trigger or default
    /// written into someone else's file cannot call SQL functions that have side effects. The pragma
    /// only sets a flag on this connection and reads nothing from the file.
    public static func openReadOnly(path: String) throws -> SQLiteConnection {
        let uri = (path.hasPrefix("/") ? "file://" : "file:") + uriEscaped(path) + "?mode=ro&immutable=1"
        let conn = try SQLiteConnection(filename: uri,
                                        flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX)
        try conn.execute("PRAGMA trusted_schema = OFF")
        return conn
    }

    /// Opens the database file at `path` read-only while another connection writes to it; the file must be
    /// in WAL mode (`enableWAL`). Unlike `openReadOnly` it is not immutable, so each read sees what the
    /// writer has committed, and `query_only` refuses every write. It never creates the file.
    public static func openConcurrentReader(path: String) throws -> SQLiteConnection {
        let conn = try SQLiteConnection(filename: path, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
        try conn.setBusyTimeout(milliseconds: RingSchema.busyTimeoutMilliseconds)
        try conn.execute("PRAGMA query_only = ON")
        return conn
    }

    /// A path written for a SQLite URI: every byte except ASCII letters, digits and `-._~/` as %HH.
    static func uriEscaped(_ path: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        for b in path.utf8 {
            switch b {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E, 0x2F:
                out.append(b)
            default:
                out += [0x25, hex[Int(b >> 4)], hex[Int(b & 0x0F)]]
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private init(filename: String, flags: Int32) throws {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(filename, &db, flags, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            if let db { sqlite3_close_v2(db) }
            throw SQLiteError(code: rc, message: message)
        }
        handle = opened
        sqlite3_extended_result_codes(handle, 1)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// The linked library's version, e.g. "3.45.1".
    public static var libraryVersion: String { String(cString: sqlite3_libversion()) }

    /// How long a statement waits for another connection's lock before failing with SQLITE_BUSY.
    public func setBusyTimeout(milliseconds: Int32) throws {
        try check(sqlite3_busy_timeout(handle, milliseconds))
    }

    /// Whether the main database was opened read-only.
    public var isReadOnly: Bool { sqlite3_db_readonly(handle, "main") == 1 }

    /// The main database's file path as SQLite resolved it; nil or empty for an in-memory database.
    public var filePath: String? {
        guard let name = sqlite3_db_filename(handle, "main") else { return nil }
        let path = String(cString: name)
        return path.isEmpty ? nil : path
    }

    /// Rows changed by the last INSERT, UPDATE or DELETE.
    public var changes: Int { Int(sqlite3_changes(handle)) }

    /// Whether a transaction is open.
    public var inTransaction: Bool { sqlite3_get_autocommit(handle) == 0 }

    /// Puts the database file in WAL mode (`PRAGMA journal_mode = WAL`, which stays in the file), so another
    /// connection can read while this one writes, and makes every commit reach storage before it returns
    /// (`PRAGMA synchronous = FULL`, for this connection). Changes no table, row or trigger. Throws when
    /// the file stays in another mode: an in-memory or read-only database, or a transaction open here.
    ///
    /// It ends with one read, which opens the WAL and so makes the -wal and -shm files next to the
    /// database while this read-write connection can. Apple's SQLite does not let a read-only connection
    /// make them: a reader (`openConcurrentReader`) whose first read came before any read or write here
    /// failed with SQLITE_CANTOPEN. They stay while this connection is open.
    public func enableWAL() throws {
        let mode = try scalar("PRAGMA journal_mode = WAL")?.string?.lowercased()
        guard mode == "wal" else {
            throw SQLiteError(code: SQLITE_ERROR, message: "the journal mode stayed \(mode ?? "unknown")")
        }
        try execute("PRAGMA synchronous = FULL")
        _ = try scalar("SELECT count(*) FROM sqlite_master")
    }

    /// Copies every frame in the -wal file back into the database file and empties the -wal file
    /// (`PRAGMA wal_checkpoint(TRUNCATE)`). It waits (the busy timeout) for other connections' reads and
    /// writes, and throws SQLITE_BUSY when one still kept it from finishing; then nothing is lost, the
    /// frames just stay in the -wal file. A database that is not in WAL mode has nothing to copy. Changes
    /// no table, row or trigger. SQLite's own checkpoint after a commit never waits and cannot copy frames
    /// newer than a read that another connection holds, so a writer whose commits always come while such
    /// a read is held calls this once the read has ended, or the -wal file only grows.
    public func checkpointWAL() throws {
        let result = try query("PRAGMA wal_checkpoint(TRUNCATE)").first
        if result?.first?.int == 1 {
            throw SQLiteError(code: SQLITE_BUSY, message: "the WAL checkpoint could not finish")
        }
    }

    /// Starts a read transaction and reads once, so that every read on this connection sees the database
    /// as it was at this moment, whatever another connection commits, until `endReadSnapshot`. Only for a
    /// read-only connection to a file in WAL mode, where a held read never stops a write. Throws, and
    /// holds nothing, on a connection that can write or when a transaction is already open.
    public func beginReadSnapshot() throws {
        guard isReadOnly else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "a read snapshot needs a read-only connection")
        }
        guard !inTransaction else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "a transaction is already open")
        }
        try execute("BEGIN")
        do {
            _ = try scalar("SELECT count(*) FROM sqlite_master")
        } catch {
            endReadSnapshot()
            throw error
        }
    }

    /// Ends the read transaction `beginReadSnapshot` started; the next read sees the file as it is then.
    public func endReadSnapshot() {
        if inTransaction { try? execute("ROLLBACK") }
    }

    /// Runs one statement with bound values and discards any rows.
    public func execute(_ sql: SQL, _ bindings: [SQLValue] = []) throws {
        _ = try run(sql, bindings, collect: false)
    }

    /// Runs the one statement in `sql` once for each row of values, prepared once for them all (`execute`
    /// prepares it at every call). Each row must hold as many values as the statement takes. The rows
    /// before a failure stay written, so call it inside `transaction {}`.
    public func executeBatch(_ sql: SQL, rows: [[SQLValue]]) throws {
        guard !rows.isEmpty else { return }
        let statement = try prepareOne(sql)
        defer { sqlite3_finalize(statement) }
        let expected = Int(sqlite3_bind_parameter_count(statement))
        for bindings in rows {
            guard expected == bindings.count else {
                throw SQLiteError(code: SQLITE_RANGE,
                                  message: "statement takes \(expected) values, got \(bindings.count)")
            }
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            for (offset, value) in bindings.enumerated() {
                try bind(value, at: Int32(offset + 1), in: statement)
            }
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw SQLiteError(code: step, message: errorMessage) }
            }
        }
    }

    /// Runs one statement with bound values and returns every row.
    public func query(_ sql: SQL, _ bindings: [SQLValue] = []) throws -> [[SQLValue]] {
        try run(sql, bindings, collect: true)
    }

    /// The first column of the first row, or nil when there is no row.
    public func scalar(_ sql: SQL, _ bindings: [SQLValue] = []) throws -> SQLValue? {
        try query(sql, bindings).first?.first
    }

    /// Runs several statements that take no values (the fixed schema). Never pass text holding values.
    public func executeScript(_ sql: SQL) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql.text, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(error)
            throw SQLiteError(code: rc, message: message)
        }
    }

    /// Runs `body` in a transaction: committed when it returns, rolled back when it throws.
    /// The outermost call takes the write lock at once (BEGIN IMMEDIATE), so the busy timeout applies;
    /// a call inside another transaction uses a savepoint, so only its own work is undone on error.
    ///
    /// SQLite rolls a whole transaction back by itself after some errors (SQLITE_FULL, SQLITE_IOERR,
    /// SQLITE_NOMEM, an interrupt). A nested call made after that throws `SQLiteError.transactionLost`
    /// instead of starting a transaction of its own, so no work meant for the outer transaction is ever
    /// committed outside it.
    @discardableResult
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        if transactionDepth > 0 && !inTransaction {
            throw SQLiteError.transactionLost
        }
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        if inTransaction {
            let savepoint = "ringstore_nested_\(transactionDepth)"
            try execute(SQL(trusted: "SAVEPOINT \(savepoint)"))
            do {
                let result = try body()
                guard inTransaction else { throw SQLiteError.transactionLost }
                try execute(SQL(trusted: "RELEASE SAVEPOINT \(savepoint)"))
                return result
            } catch {
                if inTransaction {
                    try? execute(SQL(trusted: "ROLLBACK TO SAVEPOINT \(savepoint)"))
                    try? execute(SQL(trusted: "RELEASE SAVEPOINT \(savepoint)"))
                }
                throw error
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            guard inTransaction else { throw SQLiteError.transactionLost }
            try execute("COMMIT")
            return result
        } catch {
            if inTransaction { try? execute("ROLLBACK") }
            throw error
        }
    }

    /// Copies this whole database into the database file at `path` with SQLite's online backup
    /// (`sqlite3_backup_init`, one `sqlite3_backup_step(-1)` that must return SQLITE_DONE, then
    /// `sqlite3_backup_finish` that must return SQLITE_OK), as the Mac's backup_db.sh does with `.backup`.
    /// It only reads this database. The destination is opened with `init(path:)` (created when missing)
    /// and closed again before this returns. It does not check whether `path` exists: the caller does.
    /// The copy is an ordinary database file (journal mode DELETE) also when this one is in WAL mode, so
    /// it opens as every earlier copy did and nothing that opens it makes -wal or -shm files next to it.
    /// Turning the copy back to DELETE opens its WAL for a moment, and Apple's SQLite leaves the -shm
    /// file of that moment behind; once the copy is closed, in DELETE mode and with every page in the
    /// file, no -wal or -shm file next to it holds anything, so this removes them.
    public func backup(intoNewFileAt path: String) throws {
        try Self.copy(self, intoNewFileAt: path)
        // `copy` has returned, so the destination connection is closed (its deinit ran).
        for side in [path + "-wal", path + "-shm"] where FileManager.default.fileExists(atPath: side) {
            try FileManager.default.removeItem(atPath: side)
        }
    }

    /// `backup(intoNewFileAt:)` up to closing the copy: the destination connection lives only in here.
    private static func copy(_ source: SQLiteConnection, intoNewFileAt path: String) throws {
        let handle = source.handle
        let destination = try SQLiteConnection(path: path)
        // The destination stays open until after sqlite3_backup_finish, stated rather than left to the
        // compiler's lifetime rules (its deinit closes it).
        try withExtendedLifetime(destination) {
            guard let backup = sqlite3_backup_init(destination.handle, "main", handle, "main") else {
                throw SQLiteError(code: sqlite3_errcode(destination.handle), message: destination.errorMessage)
            }
            let step = sqlite3_backup_step(backup, -1)
            let finish = sqlite3_backup_finish(backup)
            guard step == SQLITE_DONE else { throw SQLiteError(code: step, message: destination.errorMessage) }
            guard finish == SQLITE_OK else { throw SQLiteError(code: finish, message: destination.errorMessage) }
            // A copy of a database in WAL mode comes out marked for WAL too (bytes 18 and 19 of its header).
            let mode = try destination.scalar("PRAGMA journal_mode = DELETE")?.string?.lowercased()
            guard mode == "delete" else {
                throw SQLiteError(code: SQLITE_ERROR, message: "the copy's journal mode stayed \(mode ?? "unknown")")
            }
            try destination.execute("VACUUM")
        }
    }

    // MARK: - Internals

    private var errorMessage: String { String(cString: sqlite3_errmsg(handle)) }

    private func check(_ rc: Int32) throws {
        guard rc == SQLITE_OK else { throw SQLiteError(code: rc, message: errorMessage) }
    }

    /// SQLite copies bound text and blobs at once (SQLITE_TRANSIENT).
    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)
    }

    /// Prepares the one statement in `sql`; the caller finalizes it. Anything after the first statement
    /// must be blank or comments (preparing it gives no statement), or this throws and keeps nothing.
    private func prepareOne(_ sql: SQL) throws -> OpaquePointer {
        var statement: OpaquePointer?
        var extra = false
        let rc = sql.text.withCString { start -> Int32 in
            var tail: UnsafePointer<CChar>?
            let rc = sqlite3_prepare_v2(handle, start, -1, &statement, &tail)
            if rc == SQLITE_OK, let tail, tail.pointee != 0 {
                var next: OpaquePointer?
                if sqlite3_prepare_v2(handle, tail, -1, &next, nil) != SQLITE_OK || next != nil { extra = true }
                sqlite3_finalize(next)
            }
            return rc
        }
        guard rc == SQLITE_OK else { throw SQLiteError(code: rc, message: errorMessage) }
        guard let statement else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "no statement in SQL text")
        }
        guard !extra else {
            sqlite3_finalize(statement)
            throw SQLiteError(code: SQLITE_MISUSE, message: "only one statement per call")
        }
        return statement
    }

    private func run(_ sql: SQL, _ bindings: [SQLValue], collect: Bool) throws -> [[SQLValue]] {
        let statement = try prepareOne(sql)
        defer { sqlite3_finalize(statement) }

        let expected = Int(sqlite3_bind_parameter_count(statement))
        guard expected == bindings.count else {
            throw SQLiteError(code: SQLITE_RANGE,
                              message: "statement takes \(expected) values, got \(bindings.count)")
        }
        for (offset, value) in bindings.enumerated() {
            try bind(value, at: Int32(offset + 1), in: statement)
        }

        var rows: [[SQLValue]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw SQLiteError(code: step, message: errorMessage) }
            if collect { rows.append(Self.row(statement)) }
        }
        return rows
    }

    private func bind(_ value: SQLValue, at index: Int32, in statement: OpaquePointer) throws {
        let rc: Int32
        switch value {
        case .null:
            rc = sqlite3_bind_null(statement, index)
        case .integer(let v):
            rc = sqlite3_bind_int64(statement, index, v)
        case .real(let v):
            rc = sqlite3_bind_double(statement, index, v)
        case .text(let v):
            if let bound = v.utf8.withContiguousStorageIfAvailable({ buffer -> Int32 in
                guard let base = buffer.baseAddress, !buffer.isEmpty else {
                    return sqlite3_bind_text(statement, index, "", 0, Self.transient)
                }
                return base.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    sqlite3_bind_text(statement, index, $0, Int32(buffer.count), Self.transient)
                }
            }) {
                rc = bound
            } else {
                var copy = v
                rc = copy.withUTF8 { buffer -> Int32 in
                    guard let base = buffer.baseAddress, !buffer.isEmpty else {
                        return sqlite3_bind_text(statement, index, "", 0, Self.transient)
                    }
                    return base.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                        sqlite3_bind_text(statement, index, $0, Int32(buffer.count), Self.transient)
                    }
                }
            }
        case .blob(let v):
            rc = v.withUnsafeBytes { raw -> Int32 in
                guard let base = raw.baseAddress, !raw.isEmpty else {
                    return sqlite3_bind_zeroblob(statement, index, 0)
                }
                return sqlite3_bind_blob(statement, index, base, Int32(raw.count), Self.transient)
            }
        }
        try check(rc)
    }

    private static func row(_ statement: OpaquePointer) -> [SQLValue] {
        (0..<sqlite3_column_count(statement)).map { column in
            switch sqlite3_column_type(statement, column) {
            case SQLITE_INTEGER:
                return .integer(sqlite3_column_int64(statement, column))
            case SQLITE_FLOAT:
                return .real(sqlite3_column_double(statement, column))
            case SQLITE_TEXT:
                let count = Int(sqlite3_column_bytes(statement, column))
                guard let text = sqlite3_column_text(statement, column) else { return .text("") }
                return .text(String(decoding: UnsafeBufferPointer(start: text, count: count), as: UTF8.self))
            case SQLITE_BLOB:
                let count = Int(sqlite3_column_bytes(statement, column))
                guard count > 0, let blob = sqlite3_column_blob(statement, column) else { return .blob([]) }
                return .blob(Array(UnsafeRawBufferPointer(start: blob, count: count)))
            default:
                return .null
            }
        }
    }
}

/// A connection belongs to one thread or actor at a time (see `SQLiteConnection`).
@available(*, unavailable)
extension SQLiteConnection: Sendable {}
