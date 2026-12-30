import Foundation
import os
import RingDiaryCore
import RingKit

/// Tells a search that runs off the main thread that nobody waits for it any more.
final class StopSign: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { lock.withLock { $0 } }
    func set() { lock.withLock { $0 = true } }
}

/// The folder an earlier install's backups are in, read for a restore. RingStore's `PhoneBackupSearch` decides which copy is
/// opened; this only reads, each file through `NSFileCoordinator`.
final class BackupFolderReader: PhoneBackupReading {
    struct NotRead: Error {}
    /// How long one copy may take to arrive from iCloud.
    private static let downloadSeconds = 90

    private let folder: PhoneBackupFolderOnDisk
    private let stop: StopSign

    init(_ folder: PhoneBackupFolderOnDisk, stop: StopSign) {
        self.folder = folder
        self.stop = stop
    }

    private func file(_ name: String) -> URL { folder.folder.appendingPathComponent(name, isDirectory: false) }

    /// Newer versions of iOS list a file that iCloud hasn't brought here yet under its own name; its status tells.
    func names() throws -> [String] {
        let keys: [URLResourceKey] = [.ubiquitousItemDownloadingStatusKey]
        return try FileManager.default.contentsOfDirectory(at: folder.folder, includingPropertiesForKeys: keys, options: []).map { url in
            let name = url.lastPathComponent
            let status = (try? url.resourceValues(forKeys: Set(keys)))?.ubiquitousItemDownloadingStatus
            return status == .notDownloaded && !name.hasSuffix(".icloud") ? ".\(name).icloud" : name
        }
    }

    func download(_ name: String) -> Bool {
        try? FileManager.default.startDownloadingUbiquitousItem(at: file(name))
        for _ in 0..<Self.downloadSeconds {
            guard !stop.isSet else { return false }
            if case .ready = SummaryModel.waitForDownload(file(name), seconds: 1) { return true }
        }
        return false
    }

    func start(of name: String, count: Int) throws -> Data {
        guard !stop.isSet else { throw NotRead() }
        var bytes: Data?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file(name), options: [.withoutChanges], error: &coordinationError) { url in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            bytes = try? handle.read(upToCount: count)
        }
        if let coordinationError { throw coordinationError }
        guard let bytes else { throw NotRead() }
        return bytes
    }

    func copyOut(_ name: String, toNewFileAt path: String) throws {
        guard !stop.isSet else { throw NotRead() }
        try folder.copyOut(name, toNewFileAt: path)
    }
}

/// The steps of a restore that touch the folder.
extension PhoneBackupFiles {
    private static func search(_ folder: PhoneBackupFolderOnDisk, work: URL, stop: StopSign) -> PhoneBackupSearch {
        PhoneBackupSearch(folder: BackupFolderReader(folder, stop: stop), work: work, keys: BackupKeychain.all(),
                          sealer: AESGCMBackupSealer())
    }

    static func newest(bookmark: Data, work: URL, stop: StopSign) -> Outcome<PhoneBackupSearch.Found> {
        withFolder(bookmark) { folder in
            guard let found = try? search(folder, work: work, stop: stop).newest() else { return .failure(.noAccess) }
            return .success(found)
        }
    }

    static func open(_ backup: FoundBackup, bookmark: Data, work: URL,
                     stop: StopSign) -> Outcome<Result<PhoneBackupSearch.Opened, PhoneBackupLook.Problem>> {
        withFolder(bookmark) { folder in .success(search(folder, work: work, stop: stop).open(backup)) }
    }

    /// Makes an earlier install's folder this install's, after the person said that its history is theirs (RingStore's
    /// `PhoneBackupAdoption`, which changes the marker only). The folder's number.
    static func adopt(bookmark: Data, owner: String) -> Outcome<String> {
        withFolder(bookmark) { folder in PhoneBackupAdoption.adopt(folder, owner: owner, newFolder: UUID().uuidString) }
    }
}
