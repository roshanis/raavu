// RingStore: the small files that go with the database in a phone backup (what the person tagged, answered and
// started). They are a table of the copy, `app_files`, one row for each file with its name and its bytes. The phone's
// own database never has this table, and a version of the app from before it brings back the ring data and passes over
// the rest: the check of a backup asks only for the ring's tables.
//
// What the files mean, which ones there are and how they are brought back is the app's (`SavedEntries`).
import Foundation

enum BackupFiles {
    static let table = "app_files"
    /// A file larger than this is left out when a backup is read: years of entries stay far below it.
    static let mostBytes = 16 * 1024 * 1024

    /// Adds `files` to the finished copy at `path`, in one transaction. The same files give the same bytes, so an
    /// unchanged backup is still seen as unchanged.
    static func add(_ files: [String: Data], toCopyAt path: String) throws {
        guard !files.isEmpty else { return }
        let copy = try SQLiteConnection(path: path)
        try copy.transaction {
            try copy.execute("CREATE TABLE app_files (name TEXT PRIMARY KEY, data BLOB NOT NULL) WITHOUT ROWID")
            for name in files.keys.sorted() {
                try copy.execute("INSERT INTO app_files (name, data) VALUES (?,?)", [.text(name), .blob([UInt8](files[name] ?? Data()))])
            }
        }
    }

    /// The files in a backup, by name. None for a backup without the table, or with something else under its name.
    static func read(_ source: SQLiteConnection) throws -> [String: Data] {
        let tables = try source.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'app_files'")?.int
        let columns = try source.query("SELECT name FROM pragma_table_info('app_files')").compactMap { $0.first?.string }
        guard tables == 1, columns.contains("name"), columns.contains("data") else { return [:] }
        var out: [String: Data] = [:]
        for row in try source.query("""
            SELECT name, data FROM app_files WHERE typeof(name) = 'text' AND typeof(data) = 'blob' AND length(data) <= ?
            """, [SQLValue(mostBytes)]) {
            if let name = row[0].string, case .blob(let bytes) = row[1] { out[name] = Data(bytes) }
        }
        return out
    }

    /// The same, for the question whether a copy can go: nil when it holds something under that name that `read` leaves out.
    /// No version writes such a copy today; another one's file may be.
    static func readAll(_ source: SQLiteConnection) throws -> [String: Data]? {
        let files = try read(source)
        guard try source.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name = 'app_files'")?.int != 0 else { return files }
        return try source.scalar("SELECT COUNT(*) FROM app_files")?.int == files.count ? files : nil
    }
}
