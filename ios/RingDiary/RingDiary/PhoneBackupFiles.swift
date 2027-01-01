import Foundation
import RingDiaryCore
import RingKit

/// The folder the person chose for this phone's backups (Ring tab > Settings > Your backups), as RingStore's
/// `PhoneBackupSave` sees it. Every rule (the folder check, the marker, whose file today's is, the
/// temporary name and the rename) is in RingStore and tested there; this file only does the file work,
/// each change through `NSFileCoordinator`, off the main thread. No call overwrites a file unseen: `create` and
/// `copy` fail when the name exists, `rename` fails when the new name exists, `replace` is used by `PhoneBackupSave`
/// only for this install's own copy, and `remove` by `PhoneBackupClearing` only for its old ones. Both check the
/// file's bytes first.
/// `copyOut` reads the folder and writes into the backup's own temporary folder.
final class PhoneBackupFolderOnDisk: PhoneBackupFolderAccess {
    struct Failed: Error {}

    let folder: URL

    init(folder: URL) {
        self.folder = folder
    }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name, isDirectory: false) }

    /// Every name in the folder, hidden names and iCloud's ".icloud" stand-ins included, with the size of
    /// each regular file (nil for a stand-in or anything else).
    func list() throws -> [ListedBackup] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [])
        return urls.map { url in
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard !name.hasSuffix(".icloud"), values?.isRegularFile == true, let size = values?.fileSize else {
                return ListedBackup(name: name, bytes: nil)
            }
            return ListedBackup(name: name, bytes: Int64(size))
        }
    }

    /// The marker: ask iCloud for it, wait up to 30 s, then a coordinated
    /// read, up to 3 tries. Listed but still not readable: `.notDownloaded` (never "absent").
    func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead {
        guard listed.contains(PhoneBackupFolder.markerName) || listed.contains(PhoneBackupFolder.markerPlaceholderName) else {
            return .absent
        }
        let marker = file(PhoneBackupFolder.markerName)
        try? FileManager.default.startDownloadingUbiquitousItem(at: marker)
        guard case .ready = SummaryModel.waitForDownload(marker, seconds: 30) else { return .notDownloaded }
        var data: Data?
        for attempt in 0..<3 {
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: marker, options: [], error: &coordinationError) { url in
                switch CappedRead.read(url) {
                case .data(let bytes): data = bytes
                // Far bigger than any marker this app writes: not this install's, read as one that isn't.
                case .tooBig: data = Data()
                case .unreadable: data = nil
                }
            }
            if data != nil { break }
            if attempt < 2 { Thread.sleep(forTimeInterval: 1) }
        }
        return data.map { .bytes($0) } ?? .notDownloaded
    }

    func create(_ name: String, contents: Data) throws {
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file(name), options: .forReplacing, error: &coordinationError) { url in
            do {
                try contents.write(to: url, options: .withoutOverwriting)
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
    }

    func copy(localFile path: String, to name: String) throws {
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file(name), options: .forReplacing, error: &coordinationError) { url in
            do {
                // copyItem stops when an item with that name exists.
                try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: url)
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
    }

    func rename(_ from: String, to: String) throws {
        var failure: Error?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: file(from), options: .forMoving, writingItemAt: file(to),
                               options: .forReplacing, error: &coordinationError) { source, destination in
            do {
                // moveItem stops when an item with the new name exists.
                try FileManager.default.moveItem(at: source, to: destination)
                coordinator.item(at: source, didMoveTo: destination)
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
    }

    func replace(_ name: String, with from: String, expecting digest: String) throws {
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file(from), options: .forMoving, writingItemAt: file(name),
                                       options: .forReplacing, error: &coordinationError) { source, destination in
            do {
                // Read and swap inside this one coordinated write: no other coordinated writer (iCloud,
                // the Files app) can change the file between the check and the swap.
                guard try PhoneBackupSave.fileDigest(at: destination) == digest else {
                    throw PhoneBackupFileChanged()
                }
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: source, backupItemName: nil, options: [])
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
    }

    func digest(of name: String) throws -> String {
        var digest: String?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file(name), options: [], error: &error) { url in
            digest = try? PhoneBackupSave.fileDigest(at: url)
        }
        if let error { throw error }
        guard let digest else { throw Failed() }
        return digest
    }

    func copyOut(_ name: String, toNewFileAt path: String) throws {
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file(name), options: [], error: &coordinationError) { url in
            do {
                // copyItem stops when an item with that name exists.
                try FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: path))
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
    }

    /// Asks for no download. A file that a cloud service took off the phone has its name and size here, but takes up no space.
    func isOnThisPhone(_ name: String) -> Bool {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? file(name).resourceValues(forKeys: keys), values.totalFileAllocatedSize ?? 0 > 0 else { return false }
        return values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current
    }

    func remove(_ name: String, expecting digest: String, while keeper: String, has keeperDigest: String) throws {
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file(keeper), options: [], writingItemAt: file(name), options: .forDeleting,
                                       error: &coordinationError) { newer, url in
            do {
                // Both are read, and the old one removed, inside this one coordinated access, as in `replace`.
                guard (try? PhoneBackupSave.fileDigest(at: newer)) == keeperDigest else { throw PhoneBackupKeeperChanged() }
                guard try PhoneBackupSave.fileDigest(at: url) == digest else { throw PhoneBackupFileChanged() }
                try FileManager.default.removeItem(at: url)
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
    }

    func size(of name: String) throws -> Int64 {
        guard let size = try file(name).resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failed() }
        return Int64(size)
    }
}

/// Opening the chosen folder from its bookmark, and the two steps of a backup that touch it.
enum PhoneBackupFiles {
    /// What a step gave, and a fresh bookmark when the saved one was stale.
    struct Outcome<Value: Sendable>: Sendable {
        var result: Result<Value, PhoneBackupProblem>
        var freshBookmark: Data?
    }

    /// The snapshot's own folder in the app's temporary folder starts with this.
    static let snapshotFolderPrefix = "phone-backup-"

    /// A bookmark for the folder just picked (security-scoped URL from the folder picker), as the Mac's
    /// folder is kept (`SummaryModel.usePickedFolder`); nil when none could be made.
    static func bookmark(forPicked url: URL) -> Data? {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Resolves the bookmark and runs `body` with access to the folder. A bookmark that does not resolve
    /// is `noAccess`. `startAccessingSecurityScopedResource` may return false inside iCloud Drive, which is
    /// normal; access is given back only when it returned true.
    static func withFolder<Value: Sendable>(
        _ bookmark: Data, _ body: (PhoneBackupFolderOnDisk) -> Result<Value, PhoneBackupProblem>) -> Outcome<Value> {
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                                    bookmarkDataIsStale: &stale) else {
            return Outcome(result: .failure(.noAccess), freshBookmark: nil)
        }
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        var fresh: Data?
        if stale {
            fresh = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        return Outcome(result: body(PhoneBackupFolderOnDisk(folder: folder)), freshBookmark: fresh)
    }

    /// The folder check, reading only (RingStore's `PhoneBackupSave.check`).
    static func check(bookmark: Data, owner: String, written: [WrittenCopy], day: RingDay) -> Outcome<PhoneBackupPlan> {
        withFolder(bookmark) { folder in
            PhoneBackupSave.check(folder, owner: owner, written: written, day: day)
        }
    }

    /// What iCloud says about one file in the folder: its size (nil when it is not there), whether an upload
    /// error is set, whether it is uploaded (nil when unknown, as in a folder that is not in iCloud), and whether it is in iCloud.
    struct UploadState: Sendable {
        var bytes: Int64?
        var uploadError: Bool
        var isUploaded: Bool?
        var isInCloud: Bool?
    }

    /// Reads the upload state of the folder's file `name`: resource values only, so nothing is downloaded
    /// and nothing is written. `PhoneBackupPolicy.upload` decides what it means.
    static func upload(bookmark: Data, name: String) -> Outcome<UploadState> {
        withFolder(bookmark) { (folder: PhoneBackupFolderOnDisk) -> Result<UploadState, PhoneBackupProblem> in
            let file = folder.folder.appendingPathComponent(name, isDirectory: false)
            let keys: Set<URLResourceKey> = [.fileSizeKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey, .isUbiquitousItemKey]
            guard let values = try? file.resourceValues(forKeys: keys) else {
                return .success(UploadState(bytes: nil, uploadError: false, isUploaded: nil, isInCloud: nil))
            }
            return .success(UploadState(bytes: values.fileSize.map { Int64($0) },
                                        uploadError: values.ubiquitousItemUploadingError != nil,
                                        isUploaded: values.ubiquitousItemIsUploaded, isInCloud: values.isUbiquitousItem))
        }
    }

    /// Puts the locked snapshot into the folder (RingStore's `PhoneBackupSave.save`, which checks the folder again
    /// first). `plain` is the snapshot before it was locked: today's earlier copy is replaced only when it holds all of that
    /// one, opened with the keys on this phone.
    static func save(_ copy: PhoneBackupCopy, plain: PhoneBackupCopy, day: RingDay, bookmark: Data, owner: String,
                     written: [WrittenCopy], damage: String) -> Outcome<PhoneBackupSaved> {
        withFolder(bookmark) { folder in
            PhoneBackupSave.save(copy, day: day, into: folder, owner: owner, written: written,
                                 newFolder: UUID().uuidString, damage: damage,
                                 comparison: PhoneBackupComparison(snapshotPath: plain.path, keys: BackupKeychain.all(), sealer: AESGCMBackupSealer(),
                                                                   filesHeld: { BackupEntries.holdsAll(of: $0, in: $1, changedSince: false) }))
        }
    }

    /// With "Back up once a day" on, once a new copy is on record: this install's own old copies go, for the sake of `keeper`, the
    /// copy from before that one (`PhoneBackupClearing`). `snapshot`: the new copy, whose temporary folder takes the private ones.
    static func clearOut(keeper: WrittenCopy, today: RingDay, snapshot: PhoneBackupCopy, bookmark: Data, owner: String,
                         written: [WrittenCopy]) -> Outcome<PhoneBackupClearing.Cleared> {
        withFolder(bookmark) { folder in
            .success(PhoneBackupClearing.run(in: folder, keeper: keeper, owner: owner, written: written, today: today,
                                             work: URL(fileURLWithPath: snapshot.path).deletingLastPathComponent(),
                                             keys: BackupKeychain.all(), sealer: AESGCMBackupSealer(),
                                             filesHeld: { BackupEntries.holdsAll(of: $0, in: $1, changedSince: true) }))
        }
    }

    /// Removes the snapshot's folder, which `PhoneRingStore.writeBackup` made in the app's own temporary
    /// folder; nothing else.
    static func removeSnapshot(_ copy: PhoneBackupCopy) {
        let work = URL(fileURLWithPath: copy.path).deletingLastPathComponent().standardizedFileURL
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL
        guard work.lastPathComponent.hasPrefix(snapshotFolderPrefix),
              work.deletingLastPathComponent().path == tmp.path else { return }
        try? FileManager.default.removeItem(at: work)
    }
}
