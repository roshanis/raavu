// RingStore: a consistent copy of the phone's database, made through SQLite itself (the snapshot of a
// phone backup). Source of truth for the method: backup_db.sh, which copies ring.db with SQLite's
// online backup / VACUUM INTO, checks the copy, gzips and verifies it, and only then keeps it.
//
// Rules:
// - The copy is made with `SQLiteConnection.backup(intoNewFileAt:)` on this database's own connection,
//   never as a plain file copy. It only reads this database: no row is added, changed or removed.
// - Refused while this connection is writing: inside `withNoDeletes` (a sync session or an import is
//   running on it) or inside an open transaction. So the copy is always one consistent moment.
// - The destination must not exist yet.
// - The copy is an ordinary compacted database file (journal mode DELETE, VACUUMed), also when this
//   database is in WAL mode. When `path` ends with ".gz", the verified SQLite copy is compressed into
//   a deterministic RFC 1952 gzip file at `path` and verified by streaming inflate + SHA-256 check.
// - The copy must pass the same check a restore runs (`HistoryImport.checkSource`: PRAGMA
//   integrity_check, then the ring tables and columns), so a copy that is kept can be brought back.
// - The app's small files (`BackupFiles`) are added to the finished copy, never to this database, and read
//   back before the copy is kept.
// - On any failure after the destination file exists, that file is removed (this code made it).
import Foundation

/// A checked copy of the database: where it is, its size in bytes, its file SHA-256 (lower-case hex),
/// and the SHA-256 of the verified uncompressed SQLite snapshot (equals `sha256` when uncompressed).
public struct PhoneBackupCopy: Hashable, Sendable {
    public let path: String
    public let bytes: Int64
    public let sha256: String
    public let contentSHA256: String
    /// Whether the finished copy was seen to hold a reading or a night. False only for a snapshot of an empty
    /// history, which is no backup, whatever was remembered about the history before.
    public let hasReadings: Bool

    public init(path: String, bytes: Int64, sha256: String, contentSHA256: String? = nil, hasReadings: Bool = true) {
        self.path = path
        self.bytes = bytes
        self.sha256 = sha256
        self.contentSHA256 = contentSHA256 ?? sha256
        self.hasReadings = hasReadings
    }
}

/// Why no copy was made. The database itself is unchanged in every case.
public enum PhoneBackupError: Error, Hashable, Sendable {
    /// A file already exists at the destination; it was left as it is.
    case destinationExists
    /// A sync session or an import is writing to this database (inside `withNoDeletes`).
    case storeBusy
    /// A transaction is open on this connection.
    case insideTransaction
    /// SQLite's backup failed (its message).
    case copyFailed(String)
    /// The copy failed its integrity check (the first message).
    case copyDamaged(String)
    /// The copy lacks ring tables or columns (those listed).
    case copyNotRingDatabase([String])
}

extension RingDatabase {
    /// Writes a checked copy of this database to the new file `path` (see the rules above).
    /// When `path` ends with ".gz", writes a verified gzip-compressed copy; otherwise writes an
    /// uncompressed SQLite file. `files` go with it, by name.
    public func writeBackup(toPath path: String, files: [String: Data] = [:]) throws -> PhoneBackupCopy {
        guard !deletesBlocked else { throw PhoneBackupError.storeBusy }
        guard !connection.inTransaction else { throw PhoneBackupError.insideTransaction }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: path) else { throw PhoneBackupError.destinationExists }
        if let mine = connection.filePath, Self.samePath(mine, path) { throw PhoneBackupError.destinationExists }

        let compress = path.lowercased().hasSuffix(".gz")
        let sqlitePath = compress ? path + ".sqlite.tmp" : path
        if compress {
            guard !fm.fileExists(atPath: sqlitePath) else { throw PhoneBackupError.destinationExists }
        }
        defer {
            if compress { Self.removeMadeFile(sqlitePath) }
        }

        do {
            try connection.backup(intoNewFileAt: sqlitePath)
            try BackupFiles.add(files, toCopyAt: sqlitePath)
        } catch {
            // The file did not exist before this call, so whatever is there now was made by it.
            Self.removeMadeFile(sqlitePath)
            throw PhoneBackupError.copyFailed(String(describing: error))
        }
        do {
            let hasReadings: Bool
            do {
                let copy = try SQLiteConnection.openReadOnly(path: sqlitePath)
                _ = try HistoryImport.checkSource(copy)
                guard try BackupFiles.read(copy) == files else { throw PhoneBackupError.copyDamaged("the app's files") }
                hasReadings = try Self.hasReadings(copy)
            }
            let rawSize = (try fm.attributesOfItem(atPath: sqlitePath)[.size] as? NSNumber)?.int64Value ?? -1
            guard rawSize > 0 else { throw PhoneBackupError.copyFailed("the copy is empty") }
            let contentSHA = try RingSHA256.hex(fileAtPath: sqlitePath)
            if !compress {
                return PhoneBackupCopy(path: path, bytes: rawSize, sha256: contentSHA, contentSHA256: contentSHA,
                                       hasReadings: hasReadings)
            }
            try BackupGzip.compress(from: sqlitePath, to: path)
            let verifiedSHA = try BackupGzip.verify(gzipAtPath: path)
            guard verifiedSHA == contentSHA else {
                throw PhoneBackupError.copyDamaged("gzip verification mismatch")
            }
            let gzSize = (try fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? -1
            guard gzSize > 0 else { throw PhoneBackupError.copyFailed("the compressed copy is empty") }
            let gzSHA = try RingSHA256.hex(fileAtPath: path)
            return PhoneBackupCopy(path: path, bytes: gzSize, sha256: gzSHA, contentSHA256: contentSHA, hasReadings: hasReadings)
        } catch {
            Self.removeMadeFile(path)
            switch error {
            case let e as PhoneBackupError: throw e
            case HistoryImportError.damaged(let why): throw PhoneBackupError.copyDamaged(why)
            case HistoryImportError.notRingDatabase(let missing): throw PhoneBackupError.copyNotRingDatabase(missing)
            case BackupGzipError.corrupt(let why): throw PhoneBackupError.copyDamaged(why)
            default: throw PhoneBackupError.copyFailed(String(describing: error))
            }
        }
    }

    /// Removes the copy this code made at `path`, and the journal, WAL or shared-memory file SQLite may
    /// have left next to it.
    private static func removeMadeFile(_ path: String) {
        let fm = FileManager.default
        for p in [path, path + "-journal", path + "-wal", path + "-shm"] where fm.fileExists(atPath: p) {
            try? fm.removeItem(atPath: p)
        }
    }
}
