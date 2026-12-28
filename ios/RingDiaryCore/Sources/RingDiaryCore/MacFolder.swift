import Foundation

/// The folder with the Mac's backups as an import found it: iOS can ask for a new bookmark, and the folder can have a
/// new name since it was picked.
public struct MacFolderFound: Equatable, Sendable {
    /// The bookmark the import read the folder with.
    public let used: Data
    /// A new bookmark, when iOS asked for one and it could be made.
    public let fresh: Data?
    /// The folder's name now.
    public let name: String

    public init(used: Data, fresh: Data?, name: String) {
        self.used = used
        self.fresh = fresh
        self.name = name
    }

    /// The bookmark and the name to keep, always both together. Nil when another folder was picked in the meantime
    /// (`saved` is then its bookmark) or none is kept any more: that choice stands.
    public func keep(saved: Data?) -> (bookmark: Data, name: String)? {
        guard saved == used else { return nil }
        return (fresh ?? used, name)
    }
}

/// Until 0.7.3 Today could show a summary the Mac wrote (today.json), and the app kept a copy of the last one it read.
public enum OldSummaryCopy {
    /// Removes that copy from the app's own `folder`, and nothing else: only a plain file, and only when `folder` is a
    /// folder itself and not a link to one. The file in the folder the person picked is never touched.
    public static func remove(from folder: URL) {
        let files = FileManager.default
        func kind(_ url: URL) -> FileAttributeType? {
            (try? files.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType   // never follows a link
        }
        let copy = folder.appendingPathComponent(TodaySummary.fileName, isDirectory: false)
        guard kind(folder) == .typeDirectory, kind(copy) == .typeRegular else { return }
        try? files.removeItem(at: copy)
    }
}
