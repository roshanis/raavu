// RingStore: looking into this install's own earlier copy before a new one takes its place. A record of
// the file's digest proves whose copy it is, not that the new one is as full: after a lost history, the
// next sync brings back only the days the ring still holds (issue 282).
//
// Rules:
// - Both copies are unpacked and compared row by row. The new one may take the earlier one's place only when
//   every value in the earlier one is in the new one too (`RingDatabase.holdsAll`), as the one shown or in
//   the tables of past readings and nights. A value the ring replaced since is there, so an ordinary second
//   backup of a day passes; the same key with another value and no trace of the first is a loss.
// - What the app's own files hold (`BackupFiles`) is the app's to say (`filesHeld`).
// - An earlier copy that can't be opened (its key is gone, it is damaged, the disk is full) or that has a
//   table this version doesn't know proves nothing, so it isn't replaced either.
// - Everything unpacked here lies in the snapshot's own temporary folder and is removed before returning. When
//   the app is ended before that, the next launch removes that folder.
import Foundation

/// What `PhoneBackupSave.save` needs to look into this install's own earlier copies.
public struct PhoneBackupComparison {
    /// The new copy as `RingDatabase.writeBackup` made it, before it was locked. Its folder is the
    /// backup's own temporary one: the earlier copy is unpacked there too.
    let snapshotPath: String
    /// Every key this phone holds, not only the newest: the earlier copy may be locked with another one.
    let keys: [Data]
    let sealer: BackupSealer
    /// Whether the app's files in the new copy hold everything that those in the earlier copy do.
    let filesHeld: (_ earlier: [String: Data], _ new: [String: Data]) -> Bool
    /// Set when the newer copy is the folder's own (`init(keeper:)`): the earlier one has to be locked with this key too, or
    /// both with none.
    private var keeperKey: (id: Data?, Void)?

    public init(snapshotPath: String, keys: [Data], sealer: BackupSealer,
                filesHeld: @escaping (_ earlier: [String: Data], _ new: [String: Data]) -> Bool) {
        self.snapshotPath = snapshotPath
        self.keys = keys
        self.sealer = sealer
        self.filesHeld = filesHeld
    }

    /// With the folder's file `keeper` in the place of the new snapshot, for the clearing out. Nil unless it still has the
    /// SHA-256 `digest` and opens. Its private copies lie in the new folder `own`, which the caller removes.
    init?(keeper: String, digest: String, in access: PhoneBackupFolderAccess, own: URL, keys: [Data], sealer: BackupSealer,
          filesHeld: @escaping (_ earlier: [String: Data], _ new: [String: Data]) -> Bool) {
        let file = own.appendingPathComponent("keeper.db.gz")
        self.init(snapshotPath: file.path, keys: keys, sealer: sealer, filesHeld: filesHeld)
        do {
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
            try access.copyOut(keeper, toNewFileAt: file.path)
            guard try PhoneBackupSave.fileDigest(at: file) == digest, let plain = try opened(file, in: own) else { return nil }
            self.init(snapshotPath: plain, keys: keys, sealer: sealer, filesHeld: filesHeld)
            keeperKey = (try Self.keyID(ofFileAt: file), ())
        } catch {
            return nil
        }
    }

    /// Whether the new snapshot holds everything that the folder's file `name` holds, while that file still
    /// has the SHA-256 `digest`. False whenever that can't be shown.
    func newCopyHoldsAll(of name: String, digest: String, in access: PhoneBackupFolderAccess) -> Bool {
        look(into: name, digest: digest, in: access) == .held
    }

    enum Look {
        /// Everything in the earlier copy is in the new snapshot.
        case held
        /// Something isn't, or it can't be shown: another file than the one with that digest, no key for it, damaged.
        case hasMore
        /// The folder didn't hand the file out.
        case notReadNow
    }

    func look(into name: String, digest: String, in access: PhoneBackupFolderAccess) -> Look {
        do {
            return try withEarlierCopy(name, digest: digest, in: access) { file, work in
                if let keeperKey, try Self.keyID(ofFileAt: file) != keeperKey.id { return false }
                guard let plain = try opened(file, in: work) else { return false }
                let earlierPath = work.appendingPathComponent("earlier.db").path
                let newPath = work.appendingPathComponent("new.db").path
                try Self.unpack(plain, to: earlierPath)
                try Self.unpack(snapshotPath, to: newPath)
                _ = try HistoryImport.checkSource(SQLiteConnection.openReadOnly(path: earlierPath))
                let new = try RingDatabase(path: newPath), earlier = try RingDatabase(path: earlierPath)
                guard let earlierFiles = try BackupFiles.readAll(earlier.connection) else { return false }
                return try filesHeld(earlierFiles, BackupFiles.read(new.connection))
                    && new.holdsAll(of: earlier, itself: newPath)
            } ? .held : .hasMore
        } catch is NotReadNow {
            return .notReadNow
        } catch {
            return .hasMore
        }
    }

    private struct NotReadNow: Error {}

    /// Whether the folder's file `name`, while it still has the SHA-256 `digest`, opens with the key that
    /// `copy` is locked with. A copy from before locking doesn't count as locked with it.
    func isLockedAlike(_ name: String, digest: String, as copy: PhoneBackupCopy, in access: PhoneBackupFolderAccess) -> Bool {
        (try? withEarlierCopy(name, digest: digest, in: access) { earlier, _ in
            guard let key = try Self.keyID(ofFileAt: earlier) else { return false }
            return try key == Self.keyID(ofFileAt: URL(fileURLWithPath: copy.path))
        }) ?? false
    }

    /// The key id in the file's header; nil for a file that isn't locked.
    private static func keyID(ofFileAt url: URL) throws -> Data? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let start = try file.read(upToCount: BackupLockHeader.size) ?? Data()
        return BackupLock.isLocked(start) ? try BackupLockHeader.read(start).keyID : nil
    }

    private static func unpack(_ path: String, to database: String) throws {
        if BackupGzip.isGzipFile(atPath: path) {
            try BackupGzip.decompress(from: path, to: database)
        } else {
            try FileManager.default.copyItem(atPath: path, toPath: database)
        }
    }

    /// The path of the earlier copy, unlocked if it was locked; nil when this phone has no key for it.
    private func opened(_ earlier: URL, in work: URL) throws -> String? {
        let file = try Data(contentsOf: earlier)
        guard BackupLock.isLocked(file) else { return earlier.path }
        guard let key = BackupLock.key(for: file, among: keys) else { return nil }
        let plain = work.appendingPathComponent("earlier-opened.db.gz")
        try BackupLock.unlock(file, key: key, sealer: sealer).write(to: plain)
        return plain.path
    }

    /// Runs `body` with a private copy of the folder's file `name`, whose bytes have the SHA-256 `digest`.
    private func withEarlierCopy(_ name: String, digest: String, in access: PhoneBackupFolderAccess,
                                 _ body: (URL, URL) throws -> Bool) throws -> Bool {
        let work = URL(fileURLWithPath: snapshotPath).deletingLastPathComponent()
            .appendingPathComponent("earlier-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        let earlier = work.appendingPathComponent("earlier.db.gz")
        do { try access.copyOut(name, toNewFileAt: earlier.path) } catch { throw NotReadNow() }
        guard try PhoneBackupSave.fileDigest(at: earlier) == digest else { return false }
        return try body(earlier, work)
    }
}

extension RingDatabase {
    /// The tables `holdsAll` looks into, and the ledger of restored files, which is no history.
    private static let comparedTables: Set<String> = [
        "samples", "past_samples", "sleep_sessions", "sleep_stages", "past_sleep", "raw_packets", "sync_runs",
        "battery_log", "link_log", "morning_notes", "phone_imports", BackupFiles.table,
    ]

    /// Whether this database, whose file is `path`, holds every reading, night, reply and record that `earlier`
    /// holds. Both are private copies. False when `earlier` has a table that isn't compared here.
    func holdsAll(of earlier: RingDatabase, itself path: String) throws -> Bool {
        let old = earlier.connection
        let tables = try old.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite~_%' ESCAPE '~'")
        guard tables.allSatisfy({ $0[0].string.map(Self.comparedTables.contains) ?? false }) else { return false }
        guard try earlier.allNights().isSubset(of: allNights()) else { return false }
        try old.execute("ATTACH DATABASE ? AS newer", [.text(path)])
        // Each query says whether there is a row that isn't held.
        let missing: [SQL] = [
            // A reading, shown or past, is held by its value. An empty place (no value, or 0) is held by any.
            """
            SELECT EXISTS (SELECT 1 FROM main.samples AS e WHERE
              NOT EXISTS (SELECT 1 FROM newer.samples AS n WHERE n.kind = e.kind AND n.ts = e.ts
                          AND (n.value = e.value OR COALESCE(e.value, 0) = 0))
              AND NOT EXISTS (SELECT 1 FROM newer.past_samples AS p WHERE p.kind = e.kind AND p.ts = e.ts AND p.value = e.value))
            """,
            """
            SELECT EXISTS (SELECT 1 FROM main.past_samples AS e WHERE
              NOT EXISTS (SELECT 1 FROM newer.past_samples AS p WHERE p.kind = e.kind AND p.ts = e.ts AND p.value IS e.value)
              AND NOT EXISTS (SELECT 1 FROM newer.samples AS n WHERE n.kind = e.kind AND n.ts = e.ts AND n.value IS e.value))
            """,
            """
            SELECT EXISTS (SELECT synced_at, battery, notes, status FROM main.sync_runs
                           EXCEPT SELECT synced_at, battery, notes, status FROM newer.sync_runs)
            """,
            """
            SELECT EXISTS (SELECT ts, percent, charging, source FROM main.battery_log
                           EXCEPT SELECT ts, percent, charging, source FROM newer.battery_log)
            """,
            """
            SELECT EXISTS (SELECT ts, linked, hid_devices FROM main.link_log
                           EXCEPT SELECT ts, linked, hid_devices FROM newer.link_log)
            """,
            """
            SELECT EXISTS (SELECT day, created_at, facts, note_values, plain, fixed, source, ai_text, reason, sent,
                                  sent_instructions, sent_at FROM main.morning_notes
                           EXCEPT SELECT day, created_at, facts, note_values, plain, fixed, source, ai_text, reason, sent,
                                  sent_instructions, sent_at FROM newer.morning_notes)
            """,
        ]
        for query in missing where try old.scalar(query)?.int != 0 { return false }
        // The ring's replies, each as often as it came. The numbers of the rows differ after a restore.
        var replies: [RawBatch: Int] = [:]
        for reply in try allReplies() { replies[reply, default: 0] += 1 }
        for reply in try earlier.allReplies() {
            guard let left = replies[reply], left > 0 else { return false }
            replies[reply] = left - 1
        }
        return true
    }

    /// Every night, shown or past: start, end, day and stages.
    private func allNights() throws -> Set<[String]> {
        var nights = Set(try connection.query("SELECT start, end, wake_day, stages FROM past_sleep").map { $0.map { $0.string ?? "" } })
        for start in try connection.query("SELECT start FROM sleep_sessions").compactMap({ $0[0].string }) {
            if let night = try storedNight(start: start) { nights.insert([night.start, night.end, night.wakeDay, night.stages]) }
        }
        return nights
    }

    private func allReplies() throws -> [RawBatch] {
        RawBatch.groups(try connection.query("SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id"))
    }
}
