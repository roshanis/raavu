import Foundation
import RingDiaryCore

/// The app's own folder for the ring data: `Library/Application Support/Ring`, where ring.db is. Made when
/// missing, protected until the phone is first unlocked after a restart (as `PhoneRingStore.open` makes it),
/// so a background sync can write while the phone is locked. Every file the app keeps there is in this folder.
enum RingFolder {
    /// `Library/Application Support`, whether it is there or not. Makes nothing.
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// Where the folder is. Makes nothing: only for deleting it, or the old summary in it (`OldSummaryCopy`).
    static var path: URL { support.appendingPathComponent("Ring", isDirectory: true) }

    /// The folder, made when missing; throws when Application Support or the folder cannot be made,
    /// and while everything is being deleted (`DataGate`).
    static func url() throws -> URL {
        try DataGate.shared.check()
        let fm = FileManager.default
        let dir = path
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }

    /// The file `name` in the folder.
    static func file(_ name: String) throws -> URL {
        try url().appendingPathComponent(name, isDirectory: false)
    }
}
