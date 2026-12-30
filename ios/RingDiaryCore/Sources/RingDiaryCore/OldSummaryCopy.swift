import Foundation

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
