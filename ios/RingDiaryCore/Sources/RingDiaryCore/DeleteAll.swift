// RingDiaryCore: Ring tab > Settings > Delete all my data (issue 178, section C). What it deletes, in which order the
// app may go on, and its words. The app part (closing the database, the widget's keychain entry, the
// notifications, Apple Health) is DeleteAllRun in the app.
import Foundation

/// The note that a deletion was confirmed: an empty file outside the ring folder, written before anything is
/// deleted and removed only when everything is gone. While it is there the app opens nothing and starts no
/// sync, so a deletion cut short (the app stopped, the phone switched off) is finished at the next start, and
/// nothing new is ever saved that the finishing would delete. A file, not a setting: whether it exists can be
/// asked before the phone's first unlock, when the settings can't be read yet.
public struct DeleteAllMark: Sendable {
    public static let fileName = "delete-all-confirmed"
    private let url: URL

    /// `folder` is the app's Application Support folder.
    public init(in folder: URL) {
        url = folder.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    public var isSet: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Writes the mark; false when it could not be written (then nothing may be deleted).
    public func set() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return fm.createFile(atPath: url.path, contents: Data()) && isSet
    }

    /// Removes the mark; false when it is still there.
    public func clear() -> Bool {
        try? FileManager.default.removeItem(at: url)
        return !isSet
    }
}

/// Deletes the app's files and settings, and checks that they are gone.
public enum DeleteAllData {
    /// What could not be deleted, for the screen that asks to try again.
    public enum Left: String, CaseIterable, Sendable {
        case ringData, temporaryCopies, settings, widget
    }

    /// Removes `folder` with everything in it. True when it is gone, also when it was never there.
    public static func removeFolder(_ folder: URL) -> Bool {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        return !fm.fileExists(atPath: folder.path)
    }

    /// Empties the app's temporary folder. iOS may keep files of its own there, so only a name that `isOurs`
    /// counts as left over. A folder that can't be read counts as left over; a missing one is empty.
    public static func emptyTemporary(_ folder: URL, isOurs: (String) -> Bool) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return true }
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        for name in names { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
        guard let after = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        return !after.contains(where: isOurs)
    }

    /// Removes every setting the app stored under `domain` (its bundle identifier). True when none is left.
    public static func removeSettings(domain: String, from defaults: UserDefaults = .standard) -> Bool {
        defaults.removePersistentDomain(forName: domain)
        return defaults.persistentDomain(forName: domain)?.isEmpty ?? true
    }
}

/// Where a deletion stands. Every state but `none` keeps the app from opening its data and from syncing.
public enum DeleteAllState: Equatable, Sendable {
    /// No deletion: the app works as always.
    case none
    /// The person confirmed; the app asks for Face ID or the passcode, and removes the Health entries if asked.
    case working
    /// The mark was there when the app started: the deletion is finished once the app is on screen.
    case finishing
    /// Everything is gone, but this run of the app had its data open: it has to be closed once.
    case closeRaavu
    /// Something could not be deleted. The mark stays, and Try again goes on.
    case failed([DeleteAllData.Left])

    public var blocksWork: Bool { self != .none }

    /// The app shows only the deletion's own screen.
    public var hidesApp: Bool {
        switch self {
        case .none, .working: return false
        case .finishing, .closeRaavu, .failed: return true
        }
    }

    /// The state when the app starts.
    public static func atStart(markSet: Bool) -> DeleteAllState { markSet ? .finishing : .none }

    /// The state after a pass over everything. `opened`: this run of the app had its data open before the
    /// pass, so something still running could write once more. Then the mark stays, and the next start goes
    /// over everything again. Otherwise the mark is removed (`clearMark`) and the app starts like a new one.
    public static func after(left: [DeleteAllData.Left], opened: Bool, clearMark: () -> Bool) -> DeleteAllState {
        guard left.isEmpty else { return .failed(left) }
        if opened { return .closeRaavu }
        return clearMark() ? .none : .failed([])
    }
}

public enum DeleteAllWording {
    public static let title = "Delete all my data"
    public static let intro = "This deletes everything Raavu keeps on this iPhone: your ring history and scores, tags, check-ins, experiments, settings, and the numbers on the widget. It can't be undone."
    public static let staysHeader = "What this doesn't delete"
    public static let stays = [
        "Your ring's own memory. It holds its last few days, and Raavu reads them again if you set the ring up again.",
        "Files in folders you chose, such as your backups, and the key that opens them. Delete the files in the Files app.",
        "Reports you shared or saved somewhere else.",
        "An iCloud or computer backup of this iPhone made earlier. It can hold the old data until a newer one replaces it.",
    ]
    /// Shown while the choice below can't be offered (Health doesn't let Raavu write now).
    public static let staysInHealth = "Anything Raavu sent to Apple Health. Delete it in the Health app."
    public static let healthToggle = "Also remove from Apple Health"
    public static let healthNote = "Removes the sleep and steps Raavu sent to Health. If you leave this off, they stay there and you can delete them in the Health app. Raavu can only remove what Health still lets it write."
    public static let button = "Delete all my data"
    public static let confirmTitle = "Delete all your data?"
    public static let confirmMessage = "Everything Raavu keeps on this iPhone will be deleted. It can't be undone."
    public static let confirmButton = "Delete everything"
    public static let cancel = "Cancel"
    /// The line in the Face ID or passcode question.
    public static let unlockReason = "Confirm that you want to delete all your data in Raavu."
    public static let working = "Deleting…"

    public static let busy = "Raavu is still syncing or saving. Wait for it to finish, then try again. Nothing was deleted."
    public static let notConfirmed = "Not confirmed, so nothing was deleted."
    public static let healthFailed = "Couldn't remove everything from Apple Health, so the data in Raavu was kept. Try again, or switch off \u{201C}\(healthToggle)\u{201D} and delete it in the Health app."
    public static let couldNotStart = "Couldn't start deleting. Nothing in Raavu was deleted. Restart your iPhone and try again."

    public static let doneTitle = "Your data is deleted"
    public static let doneBody = "Close Raavu to finish: swipe up from the bottom of the screen and hold, then swipe Raavu away. The next time you open it, it starts like new."
    public static let finishingTitle = "Finishing the deletion"
    public static let failedTitle = "Not everything is deleted yet"
    public static let tryAgain = "Try again"

    public static func failedBody(_ left: [DeleteAllData.Left]) -> String {
        let names = left.map { part -> String in
            switch part {
            case .ringData: return "ring data"
            case .temporaryCopies: return "temporary copies"
            case .settings: return "settings"
            case .widget: return "the widget's numbers"
            }
        }
        let what = names.isEmpty ? "" : " Still here: \(names.joined(separator: ", "))."
        return "Raavu couldn't delete everything.\(what) Try again. If it keeps failing, restart your iPhone, or delete the app."
    }
}
