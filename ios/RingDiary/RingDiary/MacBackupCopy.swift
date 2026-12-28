import Foundation
import RingDiaryCore
import RingKit

/// Copies the newest of the Mac's daily backups (`ring-YYYY-MM-DD.db.gz`, or an older `.db`, in iCloud Drive > Colmi Ring
/// Backups) into the app's own temporary folder, for the history import. Only reads the backups folder:
/// it never writes, moves or deletes anything there. Runs off the main thread.
enum MacBackupCopy {
    /// A private copy, deleted with `remove()` once imported.
    struct Copied: Sendable {
        let path: String
        let folder: URL
        let name: String

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    struct Problem: Error, Sendable {
        let text: String
    }

    static let noBackup = "There's no backup from your Mac in this folder. Check that you chose iCloud Drive > Colmi Ring Backups."
    static let stillDownloading = "The newest backup is still downloading from iCloud. Try again in a minute, with the phone online."
    static let notCopied = "Raavu couldn't copy the newest backup. Try again in a minute."
    static let noFolder = "Choose the backups folder first: Ring tab > Settings > Your Mac > Choose the folder again."

    /// The copy's own folder in the app's temporary folder starts with this.
    static let folderPrefix = "mac-import-"

    /// The copy, or why there is none, and the folder as it was found (nil when it could not be opened).
    static func newest(bookmark: Data) -> (copied: Result<Copied, Problem>, found: MacFolderFound?) {
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                                    bookmarkDataIsStale: &stale) else {
            return (.failure(Problem(text: SummaryModel.lostAccess)), nil)
        }
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        // iOS asks for a new bookmark now and then. `SummaryModel.folderWasFound` decides whether to keep it.
        let fresh = stale ? try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) : nil
        return (newest(in: folder), MacFolderFound(used: bookmark, fresh: fresh, name: folder.lastPathComponent))
    }

    private static func newest(in folder: URL) -> Result<Copied, Problem> {
        // The listing includes iCloud's ".ring-YYYY-MM-DD.db.icloud" stand-ins for files not downloaded.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let newest = MacBackupName.newest(in: names) else { return .failure(Problem(text: noBackup)) }
        let file = folder.appendingPathComponent(newest.fileName)
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        switch SummaryModel.waitForDownload(file, seconds: 120) {
        case .missing:
            return .failure(Problem(text: noBackup))
        case .stillDownloading:
            return .failure(Problem(text: stillDownloading))
        case .ready:
            break
        }

        // A copy left behind by an import that was stopped midway (the app closed) goes first.
        TempCopiesOnDisk.removeLeftovers(prefixes: [folderPrefix])
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return .failure(Problem(text: notCopied))
        }
        let copy = work.appendingPathComponent(newest.fileName)
        var copied = false
        var coordinationError: NSError?
        // A coordinated read, so a backup iCloud is still writing is never copied half-way.
        NSFileCoordinator().coordinate(readingItemAt: file, options: [.withoutChanges], error: &coordinationError) { url in
            copied = (try? FileManager.default.copyItem(at: url, to: copy)) != nil
        }
        guard coordinationError == nil, copied, FileManager.default.fileExists(atPath: copy.path) else {
            try? FileManager.default.removeItem(at: work)
            return .failure(Problem(text: notCopied))
        }
        return .success(Copied(path: copy.path, folder: work, name: newest.fileName))
    }

    /// Copies a single backup file chosen by the person (for Ring tab > Settings > Your backups > Restore from a
    /// backup) into the app's own temporary folder via a coordinated read. Never changes the chosen file.
    static func copyPickedBackup(_ url: URL) -> Result<Copied, Problem> {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }

        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        switch SummaryModel.waitForDownload(url, seconds: 120) {
        case .missing:
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        case .stillDownloading:
            return .failure(Problem(text: PhoneBackupRestoreWording.stillDownloading))
        case .ready:
            break
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("phone-restore-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        }
        let name = url.lastPathComponent
        let copy = work.appendingPathComponent(name)
        var copied = false
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            copied = (try? FileManager.default.copyItem(at: readURL, to: copy)) != nil
        }
        guard coordinationError == nil, copied, FileManager.default.fileExists(atPath: copy.path) else {
            try? FileManager.default.removeItem(at: work)
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        }
        return .success(Copied(path: copy.path, folder: work, name: name))
    }
}
