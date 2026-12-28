// RingDiaryCore: Ring tab > Settings > Delete all my data (issue 178, section C). What it deletes, in which order the
// app may go on, and its words. The app part (closing the database, the widget's keychain entry, the
// notifications, Apple Health) is DeleteAllRun in the app.
#if canImport(Android)
import Android
#endif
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
    /// A test makes it fail.
    var flushed: @Sendable (Int32) -> Bool = { DiskFlush.flush($0) }

    /// `folder` is the app's Application Support folder.
    public init(_ name: String, in folder: URL) {
        url = folder.appendingPathComponent(name, isDirectory: false)
    }

    /// Only an empty file is a mark. Anything else that has its name (a folder, a link, a file with something in it) is
    /// not from this app, so it confirms nothing.
    public var presence: FilePresence {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT ? .absent : .unknown }
        return info.st_mode & S_IFMT == S_IFREG && info.st_size == 0 ? .present : .absent
    }

    /// When the mark was written; setting it again changes nothing about that. Nil when the phone can't say.
    public var made: Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Writes the mark and has it on the disk before it returns; false when it is not certain to be there.
    public func set() -> Bool {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if presence == .absent, FilePresence.of(url.path) == .present { try? FileManager.default.removeItem(at: url) }
        let file = open(url.path, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard file >= 0 else { return false }
        let written = flushed(file)
        close(file)
        return flush(folder) && written && presence == .present
    }

    /// Removes the mark; true only when it is certainly gone, also after a power cut. What was deleted before it is on
    /// the disk first, so a power cut can't bring the files back without the mark. When its own removal may not be on
    /// the disk, it is put back: a mark that nobody sees but that a power cut brings back would delete what is saved in
    /// between. A mark that was not there is never made: that would be a deletion nobody asked for.
    public func clear() -> Bool {
        let folder = url.deletingLastPathComponent()
        switch presence {
        case .unknown: return false
        case .absent: return flush(folder)
        case .present: break
        }
        guard flush(folder), unlink(url.path) == 0 else { return false }
        if flush(folder) && presence == .absent { return true }
        _ = set()
        return false
    }

    /// Puts the folder's list of files on the disk. A folder that isn't there has nothing to write.
    private func flush(_ folder: URL) -> Bool {
        let handle = open(folder.path, O_RDONLY)
        guard handle >= 0 else { return errno == ENOENT }
        defer { close(handle) }
        return flushed(handle)
    }
}

/// Waits until what was written is on the disk itself. (RingKit's `HealthKept` has the same few lines: neither package
/// uses the other.)
enum DiskFlush {
    static func flush(_ handle: Int32) -> Bool {
#if canImport(Darwin)
        // `fsync` alone leaves the data in the drive's own memory (Apple's fsync manual page).
        return flush(handle, full: { fcntl($0, F_FULLFSYNC) }, plain: { fsync($0) })
#else
        return flush(handle, full: { fsync($0) }, plain: { fsync($0) })
#endif
    }

    /// `plain` only where the disk has no `full`: any other failure means that the data may not be there.
    static func flush(_ handle: Int32, full: (Int32) -> Int32, plain: (Int32) -> Int32) -> Bool {
        if full(handle) == 0 { return true }
        guard errno == ENOTSUP || errno == ENOTTY || errno == EINVAL else { return false }
        return plain(handle) == 0
    }
}

/// Deletes the app's files and settings, and checks that they are gone.
public enum DeleteAllData {
    /// What could not be deleted, for the screen that asks to try again.
    public enum Left: String, CaseIterable, Sendable {
        case ringData, temporaryCopies, settings, widget, notifications
        /// The day up to which sending leaves Apple Health alone could not be noted (`HealthKept`), so its record stays.
        case healthNote
        /// The note that a deletion was started (`DeleteAllMark`).
        case mark
    }

    /// Removes `folder` with everything in it. True when it is certainly gone, also when it was never there.
    public static func removeFolder(_ folder: URL) -> Bool {
        try? FileManager.default.removeItem(at: folder)
        return FilePresence.of(folder.path) == .absent
    }

    /// Removes the ring folder. Everything but the Health record goes first. That record goes once `note` has written
    /// down up to which day Apple Health is left alone: it is handed the record's path, or nil when there is none, and says whether the
    /// note is certainly on the disk. So a full disk can keep the record, never the ring history.
    public static func removeRing(_ folder: URL, healthRecord: String, note: (String?) -> Bool) -> [Left] {
        let fm = FileManager.default
        var info = stat()
        guard lstat(folder.path, &info) == 0 else {
            guard errno == ENOENT else { return [.ringData] }
            return note(nil) ? [] : [.healthNote]
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            // Something else has the folder's name, so there is no record in it.
            let gone = removeFolder(folder), noted = note(nil)
            return (gone ? [] : [.ringData]) + (noted ? [] : [.healthNote])
        }
        func others() -> [String]? {
            // SQLite's own files next to the record ("-wal", "-shm") are part of it.
            (try? fm.contentsOfDirectory(atPath: folder.path))?.filter { !$0.hasPrefix(healthRecord) }
        }
        for name in others() ?? [] { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
        let othersGone = others()?.isEmpty ?? false
        let record = folder.appendingPathComponent(healthRecord, isDirectory: false).path
        let noted: Bool
        switch FilePresence.of(record) {
        case .present: noted = note(record)
        case .absent: noted = note(nil)
        case .unknown: noted = false
        }
        guard noted else { return (othersGone ? [] : [.ringData]) + [.healthNote] }
        return removeFolder(folder) ? [] : [.ringData]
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
        /// The removal ended with something left (`HealthRemoval.nothingLeft` is false).
        case removal(HealthRemoval)
        /// The Health part is over, but the deletion on the phone could not start (its mark could not be written).
        case couldNotGoOn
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
    /// A sync, search, import, backup or Health run uses the data or the ring now.
    var isBusy: Bool { get }
    /// Face ID, Touch ID or the passcode.
    func confirmed() async -> Bool
    /// Turns sending to Apple Health off; true when that is certain to last. Asked before Health is touched, and again
    /// before the data is kept, because the app may have been stopped in between.
    func turnOffHealth() -> Bool
    /// Removes what the app sent to Apple Health; nil when all of it is gone.
    func removeFromHealth() async -> DeleteAllState.HealthLeft?
    /// The erase mark is set, and this run of the app had its data open: closes it, and waits until nothing that was
    /// running can write any more.
    func closeData() async
    /// Deletes everything on the phone, and says what is left. `confirmed`: when the person confirmed it, which is
    /// days ago when an earlier run of the app was stopped before the end.
    func erase(confirmed: Date) async -> [DeleteAllData.Left]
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
    /// Writing and removing a mark; a test makes them fail, as a full disk does.
    struct Marks {
        var set: (DeleteAllMark) -> Bool = { $0.set() }
        var clear: (DeleteAllMark) -> Bool = { $0.clear() }
    }
    var marks: Marks
    /// This run of the app may have had its data open: something still running could write once more, so the mark
    /// stays after the pass, and the next start goes over everything again.
    private var opened = false

    /// `folder` is the app's Application Support folder.
    public convenience init(folder: URL, work: any DeleteAllWork) {
        self.init(folder: folder, work: work, marks: Marks())
    }

    init(folder: URL, work: any DeleteAllWork, marks: Marks) {
        eraseMark = DeleteAllMark(DeleteAllMark.eraseName, in: folder)
        healthMark = DeleteAllMark(DeleteAllMark.healthName, in: folder)
        self.work = work
        self.marks = marks
        state = Self.look(eraseMark, healthMark)
        // The last run may have stopped right after it removed a mark, before the disk had that.
        if state == .none, !noMarkCanComeBack() { state = .unknown }
        opened = state == .none
    }

    /// Neither mark is there, and a power cut brings neither back.
    private func noMarkCanComeBack() -> Bool { marks.clear(eraseMark) && marks.clear(healthMark) }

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
            guard work.turnOffHealth() else { return stop(DeleteAllWording.couldNotStart) }
            guard marks.set(healthMark) else { return couldNotStart(healthMark) }
            await removeHealth()
        } else {
            await beginErase()
        }
    }

    /// Try again: looks for the marks again, goes on with Apple Health, or goes over everything again.
    public func retry() async {
        switch state {
        case .unknown:
            let found = Self.look(eraseMark, healthMark)
            if found == .none, !noMarkCanComeBack() { return }
            state = found
            if state == .none {
                opened = true
                work.resume()
            } else if state == .finishing {
                await eraseAgain()
            }
        case .healthLeft(.couldNotGoOn):
            await beginErase()
        case .healthLeft(let left):
            guard work.turnOffHealth() else { return stay(left, DeleteAllWording.switchStaysOn) }
            // Seen, or there before, is not enough: Health isn't touched without a mark that lasts.
            guard marks.set(healthMark) else { return stay(left, DeleteAllWording.markNotSaved) }
            await removeHealth()
        case .finishing, .failed:
            await eraseAgain()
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
        guard case .healthLeft(let left) = state else { return }
        guard work.turnOffHealth() else { return stay(left, DeleteAllWording.switchStaysOn) }
        guard marks.clear(healthMark) else {
            state = .unknown
            return
        }
        stop(DeleteAllWording.kept)
    }

    /// Something that comes first could not be saved for certain, so nothing goes on and the question stays.
    private func stay(_ left: DeleteAllState.HealthLeft, _ why: String) {
        message = why
        state = .healthLeft(left)
    }

    private func removeHealth() async {
        message = nil
        opened = true   // removing needs the app's Health record
        state = .removingFromHealth
        if let left = await work.removeFromHealth() {
            state = .healthLeft(left)
        } else {
            await beginErase()
        }
    }

    private func beginErase() async {
        message = nil
        guard marks.set(eraseMark) else { return couldNotStart(eraseMark) }
        await erase()
    }

    /// A mark that is there to see may not be on the disk, and a failed removal may have taken it: nothing is deleted
    /// again before it is certain.
    private func eraseAgain() async {
        guard marks.set(eraseMark) else {
            state = .failed([.mark])
            return
        }
        await erase()
    }

    private func erase() async {
        state = .erasing
        if opened { await work.closeData() }
        var left = await work.erase(confirmed: eraseMark.made ?? Date())
        if left.isEmpty, !marks.clear(healthMark) { left = [.mark] }
        if !left.isEmpty {
            state = .failed(left)
        } else if opened {
            state = .closeRaavu
        } else if marks.clear(eraseMark) {
            state = .none
            opened = true
            work.resume()
        } else {
            state = .failed([.mark])
        }
    }

    /// A mark could not be written for certain. Only when neither is there may the app go on.
    private func couldNotStart(_ mark: DeleteAllMark) {
        guard marks.clear(mark) else {
            state = .unknown
            return
        }
        switch Self.look(eraseMark, healthMark) {
        case .none: stop(DeleteAllWording.couldNotStart)
        // After a Health part, its own mark is still there: the person decides again, and Health isn't asked twice.
        case .healthLeft: state = .healthLeft(.couldNotGoOn)
        case let other: state = other
        }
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
    public static let intro = "This deletes everything Raavu keeps on this iPhone: your ring history and scores, tags, check-ins, dreams, experiments, settings, and the numbers on the widget. It can't be undone."
    public static let staysHeader = "What this doesn't delete"
    public static let stays = [
        "Your ring's own memory. It holds its last few days, and Raavu reads them again if you set the ring up again.",
        "Files in folders you chose, such as your backups, and the key that opens them. Delete the files in the Files app.",
        "Reports you shared or saved somewhere else.",
        "The ring's entry in iPhone Settings > Bluetooth, if it is paired there.",
        "An iCloud or computer backup of this iPhone made earlier. It can hold the old data until a newer one replaces it.",
        "One note with a date: two days from now, or the last day sent to Apple Health if that is later. \(healthDate)",
    ]
    /// What the note is for.
    public static let healthDate = "If you turn Apple Health on again, Raavu sends only the days after that date. What is in Health up to it stays as it is."
    /// Shown while the choice below can't be offered (Health doesn't let Raavu write now).
    public static let staysInHealth = "Anything Raavu sent to Apple Health. Delete it in the Health app."
    public static let healthToggle = "Also remove from Apple Health"
    public static let healthNote = "First turns off sending to Health and removes the sleep and steps Raavu sent there. That can't be undone, also if you stop before the rest is deleted. Raavu can only remove what Health still lets it write. If you leave this off, the entries stay in Health, where you can delete them."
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
    /// Above the choices, when sending could not be turned off for certain.
    public static let switchStaysOn = "Raavu couldn't save that sending to Health is off, so nothing was changed. Try again. If it keeps failing, restart your iPhone."
    public static let markNotSaved = "Raavu couldn't save that it is about to remove from Health, so nothing was changed. Try again. If it keeps failing, restart your iPhone."
    public static let kept = "Stopped. Everything you see in Raavu was kept. Sending to Apple Health is off, and what was already removed there stays removed."

    public static let unknownTitle = "Raavu can't open yet"
    public static let unknownBody = "Your iPhone couldn't say whether a deletion is still unfinished, so Raavu opens nothing and deletes nothing. Try again. If it keeps failing, restart your iPhone."

    public static let healthRemoving = "Removing from Apple Health"
    public static func healthTitle(_ left: DeleteAllState.HealthLeft) -> String {
        switch left {
        case .couldNotGoOn: return "Raavu couldn't go on"
        case .removal(let result) where result.onlyFoundNone: return "Check Apple Health first"
        case .interrupted, .removal: return "Not everything is removed from Apple Health"
        }
    }
    public static let healthKeepsData = "Your data in Raavu is not deleted yet."
    /// Under "Delete it in Raavu only".
    public static let healthStays = "If you delete it in Raavu only, what is left in Health stays there. Raavu keeps one note with a date. \(healthDate)"
    public static let healthByHand = "To remove what is left yourself: in the Health app, open your profile, then Apps, Raavu, and delete its data."
    public static let deleteHere = "Delete it in Raavu only"
    public static let keepData = "Keep my data"
    /// Try again while Health is not done: it names all that it does.
    public static let healthAgain = "Remove from Health again, then delete everything"

    public static func healthBody(_ left: DeleteAllState.HealthLeft) -> String {
        var why: [String] = []
        switch left {
        case .interrupted: why = ["Raavu was closed before it finished."]
        case .couldNotGoOn: why = ["It couldn't start deleting what it keeps on this iPhone. Try again. If it keeps failing, restart your iPhone."]
        case .removal(let result):
            if result.failed { why.append("Health didn't remove everything. Keep Raavu open while it tries again.") }
            if result.refusedSleep || result.refusedSteps {
                let what = result.refusedSleep && result.refusedSteps ? "sleep and steps" : result.refusedSleep ? "sleep" : "steps"
                why.append("Health doesn't let Raavu remove \(what), so what is left of it stays there. To allow it, open the Health app, your profile, then Apps, Raavu.")
            }
            if result.olderMayRemain { why.append(HealthWording.olderMayRemain) }
            if let none = HealthWording.foundNone(result) {
                why.append("\(none) If you never sent any, or it is already gone, tap \(deleteHere).")
            }
        }
        return (why + [healthKeepsData]).joined(separator: " ")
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
            case .mark: return "Raavu's note that a deletion was started"
            }
        }
        let what = names.isEmpty ? "" : " Still here: \(names.joined(separator: ", "))."
        return "Raavu couldn't delete everything.\(what) Try again. If it keeps failing, restart your iPhone.\(left.contains(.widget) ? " Deleting the app does not remove the widget's numbers." : "")"
    }
}
