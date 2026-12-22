// RingDiaryCore: Ring tab > Settings > Delete all my data (issue 178, section C). What it deletes, in which order the
// app may go on, and its words. The app part (closing the database, the widget's keychain entry, the
// notifications, Apple Health) is DeleteAllRun in the app.
import Foundation

/// Whether a file is there. `unknown` when the phone could not say: `FileManager.fileExists` answers "no" then,
/// and a deletion that took that for an answer could open the app now and delete the new data later.
public enum FilePresence: Equatable, Sendable {
    case present, absent, unknown

    public static func of(_ path: String) -> FilePresence {
        var info = stat()
        if lstat(path, &info) == 0 { return .present }
        return errno == ENOENT ? .absent : .unknown
    }
}

/// A note about a confirmed deletion: an empty file outside the ring folder. Two are used, and both are files, not
/// settings, because whether a file exists can be asked before the phone's first unlock, when the settings can't be
/// read yet:
/// - `erase`: everything goes. Written before the first file is deleted and removed only when everything is gone.
///   While it is there the app opens nothing and starts no sync, so a deletion cut short (the app stopped, the
///   phone switched off) is finished at the next start, and nothing new is ever saved that the finishing would
///   delete.
/// - `health`: the entries in Apple Health are being removed first, and nothing on the phone is deleted yet. Found
///   at a start, the person decides whether to go on.
public struct DeleteAllMark: Sendable {
    public static let eraseName = "delete-all-confirmed"
    public static let healthName = "delete-all-health"
    private let url: URL

    /// `folder` is the app's Application Support folder.
    public init(_ name: String, in folder: URL) {
        url = folder.appendingPathComponent(name, isDirectory: false)
    }

    public var presence: FilePresence { FilePresence.of(url.path) }

    /// Writes the mark and has it on the disk before it returns; false when it is not certain to be there.
    public func set() -> Bool {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = open(url.path, O_WRONLY | O_CREAT, 0o600)
        guard file >= 0 else { return false }
        let written = fsync(file) == 0
        close(file)
        return Self.flush(folder) && written && presence == .present
    }

    /// Removes the mark; true only when it is certainly gone.
    public func clear() -> Bool {
        if unlink(url.path) != 0, errno != ENOENT { return false }
        return Self.flush(url.deletingLastPathComponent()) && presence == .absent
    }

    /// Puts the folder's list of files on the disk. A folder that isn't there has nothing to write.
    private static func flush(_ folder: URL) -> Bool {
        let handle = open(folder.path, O_RDONLY)
        guard handle >= 0 else { return errno == ENOENT }
        defer { close(handle) }
        // A disk that can't do this for a folder says so with EINVAL or ENOTSUP: then there is nothing to wait for.
        return fsync(handle) == 0 || errno == EINVAL || errno == ENOTSUP
    }
}

/// Deletes the app's files and settings, and checks that they are gone.
public enum DeleteAllData {
    /// What could not be deleted, for the screen that asks to try again.
    public enum Left: String, CaseIterable, Sendable {
        case ringData, temporaryCopies, settings, widget, notifications
        /// The day up to which entries stay in Apple Health could not be noted (`HealthKept`), so its record stays.
        case healthNote
    }

    /// Removes `folder` with everything in it. True when it is certainly gone, also when it was never there.
    public static func removeFolder(_ folder: URL) -> Bool {
        try? FileManager.default.removeItem(at: folder)
        return FilePresence.of(folder.path) == .absent
    }

    /// Removes the app's own copies from its temporary folder: the names that are `isOurs`. iOS may keep files of
    /// its own there, and those stay. A folder that can't be read counts as left over; a missing one is empty.
    public static func emptyTemporary(_ folder: URL, isOurs: (String) -> Bool) -> Bool {
        let fm = FileManager.default
        if FilePresence.of(folder.path) == .absent { return true }
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        for name in names where isOurs(name) { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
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
    /// Why the Apple Health part is not done. Nothing on the phone was deleted.
    public enum HealthLeft: Equatable, Sendable {
        /// The app was closed or stopped while it removed them.
        case interrupted
        /// Health answered with an error, or the app left the screen.
        case failed
        /// Health no longer lets Raavu remove sleep, steps or both.
        case notAllowed(sleep: Bool, steps: Bool)
        /// Only entries Raavu has a record of could be removed; older ones may be left.
        case olderMayRemain
    }

    /// No deletion: the app works as always.
    case none
    /// The phone could not say whether a deletion is unfinished: nothing opens and nothing is deleted.
    case unknown
    /// The person confirmed; the app asks for Face ID or the passcode.
    case working
    /// Removing what Raavu sent to Apple Health, before anything on the phone.
    case removingFromHealth
    /// That did not finish: try again, delete on the phone only, or keep the data.
    case healthLeft(HealthLeft)
    /// The erase mark was there when the app started: the deletion is finished once the app is on screen.
    case finishing
    /// Deleting on the phone.
    case erasing
    /// Everything is gone, but this run of the app had its data open: it has to be closed once.
    case closeRaavu
    /// Something could not be deleted. The mark stays, and Try again goes on.
    case failed([DeleteAllData.Left])

    public var blocksWork: Bool { self != .none }

    /// The app shows only the deletion's own screen.
    public var hidesApp: Bool {
        switch self {
        case .none, .working: return false
        default: return true
        }
    }
}

/// What the deletion asks the app to do (`DeleteAllRun` in the app; made-up ones in the tests).
@MainActor
public protocol DeleteAllWork: AnyObject {
    /// A sync, search, import, backup, test or Health run uses the data or the ring now.
    var isBusy: Bool { get }
    /// Face ID, Touch ID or the passcode.
    func confirmed() async -> Bool
    /// Removes what the app sent to Apple Health; nil when all of it is gone.
    func removeFromHealth() async -> DeleteAllState.HealthLeft?
    /// The erase mark is set, and this run of the app had its data open: closes it, and waits until nothing that was
    /// running can write any more.
    func closeData() async
    /// Deletes everything on the phone, and says what is left.
    func erase() async -> [DeleteAllData.Left]
    /// No deletion after all, or a finished one: the app syncs and plans as always again.
    func resume()
}

/// The steps of Delete all my data, in the only order they may happen, and where it goes on after a stop
/// (promise D8). It does no deleting itself.
@MainActor
public final class DeleteAllFlow {
    public private(set) var state: DeleteAllState { didSet { changed?() } }
    /// Why the last try deleted nothing, for the page.
    public private(set) var message: String?
    /// Called after every change of `state`.
    public var changed: (() -> Void)?

    private let eraseMark: DeleteAllMark
    private let healthMark: DeleteAllMark
    private let work: any DeleteAllWork
    /// This run of the app may have had its data open: something still running could write once more, so the mark
    /// stays after the pass, and the next start goes over everything again.
    private var opened = false

    /// `folder` is the app's Application Support folder.
    public init(folder: URL, work: any DeleteAllWork) {
        eraseMark = DeleteAllMark(DeleteAllMark.eraseName, in: folder)
        healthMark = DeleteAllMark(DeleteAllMark.healthName, in: folder)
        self.work = work
        state = Self.look(eraseMark, healthMark)
        opened = state == .none
    }

    /// What the marks say. The erase mark counts first: with it, the Health part is over.
    private static func look(_ erase: DeleteAllMark, _ health: DeleteAllMark) -> DeleteAllState {
        switch erase.presence {
        case .present: return .finishing
        case .unknown: return .unknown
        case .absent: break
        }
        switch health.presence {
        case .present: return .healthLeft(.interrupted)
        case .unknown: return .unknown
        case .absent: return .none
        }
    }

    /// "Delete everything" in the confirmation.
    public func start(removeFromHealth: Bool) async {
        guard state == .none else { return }
        message = nil
        guard !work.isBusy else {
            message = DeleteAllWording.busy
            return
        }
        // From here no sync, search or Health run can start, also not when the app comes back from Face ID.
        state = .working
        guard await work.confirmed() else { return stop(DeleteAllWording.notConfirmed) }
        if removeFromHealth {
            guard healthMark.set() else { return couldNotStart(healthMark) }
            await removeHealth()
        } else {
            await beginErase()
        }
    }

    /// Try again: looks for the marks again, goes on with Apple Health, or goes over everything again.
    public func retry() async {
        switch state {
        case .unknown:
            state = Self.look(eraseMark, healthMark)
            if state == .none {
                opened = true
                work.resume()
            } else if state == .finishing {
                await erase()
            }
        case .healthLeft:
            await removeHealth()
        case .finishing, .failed:
            await erase()
        case .none, .working, .removingFromHealth, .erasing, .closeRaavu:
            break
        }
    }

    /// The Health part did not finish, and the person wants everything on the phone deleted all the same.
    public func deleteOnPhoneOnly() async {
        guard case .healthLeft = state else { return }
        await beginErase()
    }

    /// The Health part did not finish, and the person wants to keep what is on the phone.
    public func keepData() {
        guard case .healthLeft = state else { return }
        guard healthMark.clear() else {
            state = .unknown
            return
        }
        stop(DeleteAllWording.kept)
    }

    private func removeHealth() async {
        opened = true   // removing needs the app's Health record
        state = .removingFromHealth
        if let left = await work.removeFromHealth() {
            state = .healthLeft(left)
        } else {
            await beginErase()
        }
    }

    private func beginErase() async {
        guard eraseMark.set() else { return couldNotStart(eraseMark) }
        opened = true
        await erase()
    }

    private func erase() async {
        state = .erasing
        if opened { await work.closeData() }
        var left = await work.erase()
        if left.isEmpty, !healthMark.clear() { left = [.settings] }
        if !left.isEmpty {
            state = .failed(left)
        } else if opened {
            state = .closeRaavu
        } else if eraseMark.clear() {
            state = .none
            opened = true
            work.resume()
        } else {
            state = .failed([])
        }
    }

    /// A mark could not be written for certain. Only when neither is there may the app go on.
    private func couldNotStart(_ mark: DeleteAllMark) {
        guard mark.clear() else {
            state = .unknown
            return
        }
        // After a Health part, its own mark is still there: the person decides again.
        state = Self.look(eraseMark, healthMark)
        if state == .none { stop(DeleteAllWording.couldNotStart) }
    }

    private func stop(_ why: String) {
        message = why
        state = .none
        opened = true
        work.resume()
    }
}

/// Shut while everything is deleted: the app's folder can't be opened or made again until it is over. For writers
/// that were already on their way.
public final class DataGate: @unchecked Sendable {
    public struct Shut: Error {}
    public static let shared = DataGate()
    private let lock = NSLock()
    private var isShut = false

    public init() {}

    public func set(shut: Bool) { lock.withLock { isShut = shut } }

    public func check() throws {
        if lock.withLock({ isShut }) { throw Shut() }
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
        "The ring's entry in iPhone Settings > Bluetooth, if it is paired there.",
        "An iCloud or computer backup of this iPhone made earlier. It can hold the old data until a newer one replaces it.",
    ]
    /// Shown while the choice below can't be offered (Health doesn't let Raavu write now).
    public static let staysInHealth = "Anything Raavu sent to Apple Health. Delete it in the Health app."
    public static let healthToggle = "Also remove from Apple Health"
    public static let healthNote = "Removes the sleep and steps Raavu sent to Health. If you leave this off, they stay there, you can delete them in the Health app, and Raavu keeps one note with the date, so it never removes them later. Raavu can only remove what Health still lets it write."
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
    public static let couldNotStart = "Couldn't start deleting. Nothing in Raavu was deleted. Restart your iPhone and try again."
    public static let kept = "Stopped. Everything in Raavu was kept. What was already removed from Apple Health stays removed."

    public static let unknownTitle = "Raavu can't open yet"
    public static let unknownBody = "Your iPhone couldn't say whether a deletion is still unfinished, so Raavu opens nothing and deletes nothing. Try again. If it keeps failing, restart your iPhone."

    public static let healthRemoving = "Removing from Apple Health"
    public static let healthTitle = "Not everything is removed from Apple Health"
    public static let healthKeepsData = "Nothing in Raavu is deleted yet."
    public static let healthByHand = "You can remove the rest yourself: in the Health app, open your profile, then Apps, Raavu, and delete its data."
    public static let deleteHere = "Delete it in Raavu only"
    public static let keepData = "Keep my data"

    public static func healthBody(_ left: DeleteAllState.HealthLeft) -> String {
        let why: String
        switch left {
        case .interrupted: why = "Raavu was closed before it finished."
        case .failed: why = "Health didn't remove everything. Keep Raavu open while it tries again."
        case .notAllowed(let sleep, let steps):
            let what = sleep && steps ? "sleep and steps" : sleep ? "sleep" : "steps"
            why = "Health no longer lets Raavu remove \(what). To allow it, open the Health app, your profile, then Apps, Raavu."
        case .olderMayRemain: why = "Raavu removed the entries it has a record of. Entries from before an earlier deletion or reinstall may still be there."
        }
        return "\(why) \(healthKeepsData)"
    }

    public static let doneTitle = "Your data is deleted"
    public static let doneBody = "Close Raavu to finish. On an iPhone with a Home button, double-click it; on any other, swipe up from the bottom of the screen and hold. Then swipe Raavu away. The next time you open it, it starts like new."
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
            case .notifications: return "notifications"
            case .healthNote: return "Raavu's record of what it sent to Apple Health"
            }
        }
        let what = names.isEmpty ? "" : " Still here: \(names.joined(separator: ", "))."
        return "Raavu couldn't delete everything.\(what) Try again. If it keeps failing, restart your iPhone.\(left.contains(.widget) ? " Deleting the app does not remove the widget's numbers." : "")"
    }
}
