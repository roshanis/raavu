import Foundation
import RingDiaryCore

/// Copies the one backup file a person picked (Ring tab > Settings > Your backups > Restore from a backup) into the
/// app's own temporary folder, for the restore. It only reads the picked file. Runs off the main thread.
enum BackupFileCopy {
    /// A private copy, deleted with `remove()` once restored.
    struct Copied: Sendable {
        let path: String
        let folder: URL

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    struct Problem: Error, Sendable {
        let text: String
    }

    /// The copy, made with a coordinated read, or why there is none. Never changes the picked file.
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
        let copy = work.appendingPathComponent(url.lastPathComponent)
        var copied = false
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            copied = (try? FileManager.default.copyItem(at: readURL, to: copy)) != nil
        }
        guard coordinationError == nil, copied, FileManager.default.fileExists(atPath: copy.path) else {
            try? FileManager.default.removeItem(at: work)
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        }
        return .success(Copied(path: copy.path, folder: work))
    }
}
