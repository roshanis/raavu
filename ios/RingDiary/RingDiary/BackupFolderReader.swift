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
    private static func search(_ folder: PhoneBackupFolderOnDisk, work: URL, typed: [Data], stop: StopSign) -> PhoneBackupSearch {
        PhoneBackupSearch(folder: BackupFolderReader(folder, stop: stop), work: work, keys: BackupKeychain.all() + typed,
                          sealer: AESGCMBackupSealer())
    }

    /// `typed`: the keys of the codes the person has typed, which aren't in the keychain yet.
    static func newest(bookmark: Data, work: URL, typed: [Data], stop: StopSign) -> Outcome<Looked<PhoneBackupSearch.Found>> {
        withFolder(bookmark) { folder in
            let listed = listing(of: folder)
            guard let found = try? search(folder, work: work, typed: typed, stop: stop).newest() else { return .failure(.noAccess) }
            return .success(Looked(found: found, folder: seen(folder, listing: listed, opened: found.opened != nil)))
        }
    }

    static func open(_ backup: FoundBackup, bookmark: Data, work: URL, typed: [Data],
                     stop: StopSign) -> Outcome<Looked<Result<PhoneBackupSearch.Opened, PhoneBackupLook.Problem>>> {
        withFolder(bookmark) { folder in
            let listed = listing(of: folder)
            let opened = search(folder, work: work, typed: typed, stop: stop).open(backup)
            return .success(Looked(found: opened, folder: seen(folder, listing: listed, opened: (try? opened.get()) != nil)))
        }
    }

    /// What a look into the folder gave, and how the folder was then: `lookAgain` and `adopt` go by that.
    struct Looked<Value: Sendable>: Sendable {
        let found: Value
        let folder: PhoneBackupAdoption.Seen
    }

    /// Listed before the search, so a backup that arrives during it counts as a new one.
    private static func listing(of folder: PhoneBackupFolderOnDisk) -> [ListedBackup] { (try? folder.list()) ?? [] }

    /// The marker counts only when a copy opened; it can take half a minute to arrive.
    private static func seen(_ folder: PhoneBackupFolderOnDisk, listing: [ListedBackup], opened: Bool) -> PhoneBackupAdoption.Seen {
        .init(marker: opened ? folder.readMarker(listed: listing.map(\.name)) : .notDownloaded, listing: listing)
    }

    /// Right before the history in `opened` comes back: nil when its dates are old (RingStore's `PhoneBackupAdoption.lookAgain`).
    /// `chosen`: the person took it from the list. A folder that can't be opened now changes nothing.
    static func lookAgain(bookmark: Data, since seen: PhoneBackupAdoption.Seen, opened: PhoneBackupSearch.Opened,
                          chosen: Bool) -> PhoneBackupAdoption.Seen? {
        let looked = withFolder(bookmark) { folder in
            .success(PhoneBackupAdoption.lookAgain(folder, since: seen, opened: opened.file, chosen: chosen))
        }.result
        switch looked {
        case .success(let now): return now
        case .failure: return seen
        }
    }

    /// Makes an earlier install's folder this install's, after the person said that its history is theirs (RingStore's
    /// `PhoneBackupAdoption`, which changes the marker only). `seen`: the folder right before `opened` came back.
    static func adopt(bookmark: Data, seen: PhoneBackupAdoption.Seen, opened: PhoneBackupSearch.Opened, owner: String,
                      today: RingDay) -> Outcome<PhoneBackupAdoption.Adopted> {
        withFolder(bookmark) { folder in
            PhoneBackupAdoption.adopt(folder, seen: seen, opened: opened.file, owner: owner, today: today, newFolder: UUID().uuidString)
        }
    }
}

private extension PhoneBackupSearch.Opened {
    var file: PhoneBackupAdoption.Opened { .init(backup, digest: look.fileSHA256) }
}
