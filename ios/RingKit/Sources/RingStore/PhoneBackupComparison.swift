// RingStore: looking into this install's own earlier copy before a new one takes its place. A record of
// the file's digest proves whose copy it is, not that the new one is as full: after a lost history, the
// next sync brings back only the days the ring still holds (issue 282).
//
// Rules:
// - The new copy may take the earlier one's place only when a restore of the earlier one would bring
//   nothing back: tried with the same import a restore uses (`RingDatabase.importHistory`), into a
//   throwaway copy of the new snapshot, never into the phone's own history. No row in any table may be
//   added, and no night or sleep stage may differ. A reading with another value at the same time is not a
//   loss: it is the ring's newer answer.
// - An app file (`BackupFiles`) that the new copy doesn't hold at all counts as something lost.
// - An earlier copy that can't be opened (its key is gone, it is damaged, the disk is full) proves nothing,
//   so it isn't replaced either.
// - Everything unpacked here lies in the snapshot's own temporary folder and is removed before returning.
import Foundation
import RingTime

/// What `PhoneBackupSave.save` needs to look into this install's own earlier copies.
public struct PhoneBackupComparison {
    /// The new copy as `RingDatabase.writeBackup` made it, before it was locked. Its folder is the
    /// backup's own temporary one: the earlier copy is unpacked there too.
    let snapshotPath: String
    /// Every key this phone holds, not only the newest: the earlier copy may be locked with another one.
    let keys: [Data]
    let sealer: BackupSealer
    /// Now, for the ledger of the throwaway copy.
    let now: WallMinute

    public init(snapshotPath: String, keys: [Data], sealer: BackupSealer, now: WallMinute) {
        self.snapshotPath = snapshotPath
        self.keys = keys
        self.sealer = sealer
        self.now = now
    }

    /// Whether the new snapshot holds everything that the folder's file `name` holds, while that file still
    /// has the SHA-256 `digest`. False whenever that can't be shown.
    func newCopyHoldsAll(of name: String, digest: String, in access: PhoneBackupFolderAccess) -> Bool {
        (try? withEarlierCopy(name, digest: digest, in: access) { earlier, work in
            guard let plain = try opened(earlier, in: work) else { return false }
            let trialPath = work.appendingPathComponent("trial.db").path
            if BackupGzip.isGzipFile(atPath: snapshotPath) {
                try BackupGzip.decompress(from: snapshotPath, to: trialPath)
            } else {
                try FileManager.default.copyItem(atPath: snapshotPath, toPath: trialPath)
            }
            let trial = try RingDatabase(path: trialPath)
            // A file the ledger names is not merged again, and here it has to be.
            try trial.connection.executeScript(RingSchema.phoneImportsTable)
            try trial.connection.execute("DELETE FROM phone_imports")
            let kept = try BackupFiles.read(trial.connection)
            let report = try trial.importHistory(fromBackupAt: plain, now: now, kind: HistoryImport.phoneBackupKind)
            return !report.alreadyImported && report.rowsAdded == 0
                && report.tables["sleep_sessions"]?.conflicts == 0 && report.tables["sleep_stages"]?.conflicts == 0
                && report.files.keys.allSatisfy { kept[$0] != nil }
        }) ?? false
    }

    /// Whether the folder's file `name`, while it still has the SHA-256 `digest`, opens with the key that
    /// `copy` is locked with. A copy from before locking doesn't count as locked with it.
    func isLockedAlike(_ name: String, digest: String, as copy: PhoneBackupCopy, in access: PhoneBackupFolderAccess) -> Bool {
        (try? withEarlierCopy(name, digest: digest, in: access) { earlier, _ in
            try Self.keyID(ofFileAt: earlier) == Self.keyID(ofFileAt: URL(fileURLWithPath: copy.path))
        }) ?? false
    }

    /// The key id in the file's header; nil for a file that isn't locked.
    private static func keyID(ofFileAt url: URL) throws -> Data? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let start = try file.read(upToCount: BackupLockHeader.size) ?? Data()
        return BackupLock.isLocked(start) ? try BackupLockHeader.read(start).keyID : nil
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
        try access.copyOut(name, toNewFileAt: earlier.path)
        guard try PhoneBackupSave.fileDigest(at: earlier) == digest else { return false }
        return try body(earlier, work)
    }
}
