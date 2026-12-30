import Foundation
import RingDiaryCore
import RingKit
import UIKit

/// Ring tab > Settings > Your backups: a copy of the phone's ring history, with the tags, check-ins and experiments
/// (`SavedEntries`), in a folder its owner chose, saved when the
/// folder is chosen and each time the person taps Back up now. Nothing runs by itself, nothing runs in the
/// background, the ring is never asked for anything, and nothing in the folder is ever removed.
///
/// The steps: the folder check (reads only), then the snapshot on the store's actor (SQLite's own backup of
/// the store's writing connection; it changes no row), then the copy into the folder through a temporary name and a
/// rename. The rules are in RingStore (`PhoneBackupSave`, `PhoneBackupFolder`, `PhoneBackupRetention`,
/// `RingDatabase.writeBackup`) and RingDiaryCore (`PhoneBackupState`, `PhoneBackupPolicy`,
/// `PhoneBackupWording`), with tests; this model only connects them.
///
/// Kept in the app's settings storage: the folder's bookmark and name, this install's random owner number
/// and the state (times, and the day, size and folder number of each copy this install wrote).
@MainActor
final class PhoneBackupModel: ObservableObject {
    /// The chosen folder's name; nil while backups are off.
    @Published private(set) var folderName: String?
    @Published private(set) var lastBackupAt: Date?
    @Published private(set) var isSaving = false
    /// The problem line under "Last backup", or under the button while off.
    @Published private(set) var problem: String?
    /// The line shown while iCloud reports an upload error for this install's last copy
    /// (`PhoneBackupWording.notUploaded`); it never stops a backup.
    @Published private(set) var uploadNotice: String?
    /// The line after a backup that left today's earlier copy beside the new one (`PhoneBackupWording.kept`), until the
    /// next backup.
    @Published private(set) var keptNotice: String?

    private enum Key {
        static let bookmark = "phoneBackups.folderBookmark"
        static let folderName = "phoneBackups.folderName"
        static let owner = "phoneBackups.owner"
        static let state = "phoneBackups.state"
    }

    private let defaults = UserDefaults.standard
    private var state: PhoneBackupState
    /// Sample mode (screenshots): a fixed state, no folder access.
    private(set) var isDemo = false

    init() {
        state = PhoneBackupState.decode(UserDefaults.standard.data(forKey: Key.state))
#if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["RING_DIARY_DEMO_FILE"] != nil {
            isDemo = true
            state = PhoneBackupState()
            folderName = "Raavu Backups"
            lastBackupAt = Calendar.current.date(bySettingHour: 7, minute: 45, second: 0, of: Date())
            return
        }
#endif
        folderName = defaults.data(forKey: Key.bookmark) == nil ? nil : (defaults.string(forKey: Key.folderName) ?? "")
        lastBackupAt = state.lastBackupAt
        // Once per launch, before any backup or Mac import can start: copies of the ring data left in the
        // app's temporary folder by one that was stopped midway.
        TempCopiesOnDisk.removeAtLaunch()
    }

    var hasFolder: Bool { folderName != nil }

    /// Delete all my data is under way. It waits for a backup that runs, so this stops what comes late: an answer from
    /// the folder picker, or iCloud's answer about the last copy.
    private var deleting: Bool { DeleteAllRun.shared.blocksWork }

    /// This install's random owner number, made once (not tied to a person, a device or a ring).
    private var owner: String {
        if let owner = defaults.string(forKey: Key.owner), !owner.isEmpty { return owner }
        let made = UUID().uuidString
        defaults.set(made, forKey: Key.owner)
        return made
    }

    private var written: [WrittenCopy] {
        state.written.map {
            WrittenCopy(folder: $0.folder, day: $0.day, bytes: $0.bytes, contentSHA256: $0.contentSHA256, fileSHA256: $0.fileSHA256,
                        damage: $0.damage)
        }
    }

    private func keep(_ next: PhoneBackupState) {
        guard !deleting else { return }
        state = next
        lastBackupAt = next.lastBackupAt
        defaults.set(next.encoded(), forKey: Key.state)
    }

    /// The phone's local date now, the day in the backup's name.
    private static func day(_ now: Date) -> RingDay {
        (WallMinute(instant: now, timeZone: .current) ?? PhoneRingStore.wallNow().minute).ringDay
    }

    /// A saved bookmark that turned out stale is replaced by the fresh one, if it is still the one in use.
    private func refresh(_ fresh: Data?, replacing used: Data) {
        guard let fresh, !deleting, defaults.data(forKey: Key.bookmark) == used else { return }
        defaults.set(fresh, forKey: Key.bookmark)
    }

    /// The line for a problem; for a folder the person has just picked (not the folder in use), the form
    /// RingDiaryCore gives for that (`Problem.forFolderJustPicked`).
    private static func text(_ problem: PhoneBackupProblem, folderInUse: Bool) -> String {
        let line: PhoneBackupWording.Problem
        switch problem {
        case .noAccess: line = .noAccess
        case .notReadable: line = .notReadable
        case .macFolder: line = .macFolder
        case .otherOwner: line = .otherOwnerLater
        case .todayTaken: line = .todayTaken
        case .notSaved: line = .notSaved
        }
        return PhoneBackupWording.problem(folderInUse ? line : line.forFolderJustPicked)
    }

    // MARK: choosing and stopping

    /// The person picked `url` in the folder picker (after the alert). The folder check runs first; only a
    /// folder that passes it is kept (a Mac's backups folder, another install's folder or an unreadable one
    /// is refused, and nothing is written there). Then the first backup runs at once, with whether the phone
    /// has ring data and whether a sync runs read by `current` after the check (which can take a while), not
    /// when the folder was picked; when it cannot run, the line says why (`PhoneBackupPolicy.backUpNow`).
    func chooseFolder(_ url: URL,
                      current: @escaping @MainActor () -> (store: PhoneRingStore?, hasData: Bool, busy: Bool,
                                                           unavailable: String?)) {
        guard !isDemo, !isSaving, !deleting else { return }
        guard let bookmark = PhoneBackupFiles.bookmark(forPicked: url) else {
            problem = Self.text(.noAccess, folderInUse: false)
            return
        }
        let name = url.lastPathComponent
        let owner = self.owner
        let written = self.written
        let day = Self.day(Date())
        isSaving = true
        problem = nil
        Task {
            let checked = await SummaryModel.runBlockingIO {
                PhoneBackupFiles.check(bookmark: bookmark, owner: owner, written: written, day: day)
            }
            isSaving = false
            guard !deleting else { return }
            if case .failure(let p) = checked.result, !p.keepsChosenFolder {
                problem = Self.text(p, folderInUse: false)
                return
            }
            defaults.set(checked.freshBookmark ?? bookmark, forKey: Key.bookmark)
            defaults.set(name, forKey: Key.folderName)
            folderName = name
            uploadNotice = nil
            keptNotice = nil
            keep(state.recordingChosen(at: Date()))
            if case .failure(let p) = checked.result {
                problem = Self.text(p, folderInUse: true)
                return
            }
            // The store too is read now, after the folder check: a retry may have opened it meanwhile.
            let now = current()
            backUpNow(store: now.store, hasData: now.hasData, busy: now.busy, unavailable: now.unavailable)
        }
    }

    /// Stop backups: forgets the folder. Nothing in the folder is changed or removed; the owner number and
    /// the list of copies written stay.
    func stop() {
        guard !isDemo, !isSaving else { return }
        defaults.removeObject(forKey: Key.bookmark)
        defaults.removeObject(forKey: Key.folderName)
        folderName = nil
        problem = nil
        uploadNotice = nil
        keptNotice = nil
    }

    // MARK: the last copy in iCloud

    /// Reads, without downloading anything, what iCloud says about this install's last copy in the folder
    /// in use, and shows or clears the not-uploaded line. Runs when the section appears and before each
    /// backup.
    func checkUpload() {
        guard !isDemo, hasFolder else { return }
        Task { await refreshUploadNotice() }
    }

    private func refreshUploadNotice() async {
        guard let copy = state.lastCopy, let day = RingDay(iso: copy.day),
              let bookmark = defaults.data(forKey: Key.bookmark) else {
            uploadNotice = nil
            return
        }
        let name = PhoneBackupName(day: day, compressed: copy.contentSHA256 != nil).fileName
        let read = await SummaryModel.runBlockingIO {
            PhoneBackupFiles.upload(bookmark: bookmark, name: name)
        }
        refresh(read.freshBookmark, replacing: bookmark)
        let expectedBookmark = read.freshBookmark ?? bookmark
        guard hasFolder, defaults.data(forKey: Key.bookmark) == expectedBookmark, state.lastCopy == copy else {
            return
        }
        guard case .success(let upload) = read.result else {
            uploadNotice = nil
            return
        }
        let shows = PhoneBackupPolicy.showsNotUploaded(lastCopy: copy, fileBytes: upload.bytes,
                                                       uploadError: upload.uploadError, isUploaded: upload.isUploaded)
        uploadNotice = shows ? PhoneBackupWording.notUploaded : nil
    }

    // MARK: Back up now

    /// Saves a backup now, if `PhoneBackupPolicy.backUpNow` allows it (the app in front, nothing else
    /// running on the ring's data, a folder, some ring data on the phone); otherwise shows the line it gives.
    /// With no open history (`store` nil) it shows `unavailable`, the reason (`StoreAvailability`), never
    /// nothing.
    func backUpNow(store: PhoneRingStore?, hasData: Bool, busy: Bool, unavailable: String?) {
        let foreground = UIApplication.shared.applicationState == .active
        guard !isDemo, !isSaving, !deleting, let bookmark = defaults.data(forKey: Key.bookmark) else { return }
        guard let store else {
            problem = unavailable ?? StoreAvailability.backupBlockedLine(nil)
            return
        }
        switch PhoneBackupPolicy.backUpNow(foreground: foreground, busy: busy, hasFolder: true, hasData: hasData) {
        case .backUp:
            break
        case .explain(let line):
            problem = PhoneBackupWording.problem(line)
            return
        case .notNow:
            return
        }
        let owner = self.owner
        let written = self.written
        let day = Self.day(Date())
        isSaving = true
        problem = nil
        keptNotice = nil
        Task {
            // 1. The folder check, before any snapshot is made.
            let checked = await SummaryModel.runBlockingIO {
                PhoneBackupFiles.check(bookmark: bookmark, owner: owner, written: written, day: day)
            }
            refresh(checked.freshBookmark, replacing: bookmark)
            if case .failure(let p) = checked.result {
                finish(failed: p)
                return
            }
            // What iCloud says about the last copy (read only); the line never stops this backup.
            await refreshUploadNotice()
            // 2. The snapshot, on the store's actor; a snapshot left behind by a backup that was stopped
            // midway (the app closed) goes first.
            await SummaryModel.runBlockingIO {
                TempCopiesOnDisk.removeLeftovers(prefixes: [PhoneBackupFiles.snapshotFolderPrefix])
            }
            let copy: PhoneBackupCopy, damage: String
            do {
                let folder = try RingFolder.url()
                damage = SavedEntries.damage(in: folder)
                copy = try await store.writeBackup(day: day, entries: try SavedEntries.files(in: folder))
            } catch is SavedEntries.Unreadable {
                problem = PhoneBackupWording.problem(.noEntries)
                keep(state.recordingFailure(at: Date()))
                isSaving = false
                return
            } catch PhoneRingStore.StoreError.busy {
                finishBusy()
                return
            } catch PhoneBackupError.storeBusy {
                finishBusy()
                return
            } catch {
                finish(failed: .notSaved)
                return
            }
            // What counts is what the snapshot holds, not `hasData`, which was read before: a copy of an empty
            // history is no backup, and it could take the place of a full one.
            guard copy.hasReadings else {
                PhoneBackupFiles.removeSnapshot(copy)
                problem = PhoneBackupWording.problem(.noData)
                isSaving = false
                return
            }
            // 3. Locked on the phone (#128): only the locked copy is ever put into the folder. Without a
            // key nothing is saved; the snapshot's temporary folder is removed in any case.
            let locked: PhoneBackupCopy? = await SummaryModel.runBlockingIO {
                guard let key = BackupKeychain.current() else { return nil }
                return try? BackupLock.lockCopy(copy, key: key, sealer: AESGCMBackupSealer())
            }
            guard let locked else {
                PhoneBackupFiles.removeSnapshot(copy)
                problem = PhoneBackupWording.problem(.noKey)
                keep(state.recordingFailure(at: Date()))
                isSaving = false
                return
            }
            // 4. Into the folder; the snapshot's temporary folder is removed in any case.
            let bookmarkNow = defaults.data(forKey: Key.bookmark) ?? bookmark
            let saved = await SummaryModel.runBlockingIO {
                PhoneBackupFiles.save(locked, plain: copy, day: day, bookmark: bookmarkNow, owner: owner,
                                      written: written, damage: damage)
            }
            refresh(saved.freshBookmark, replacing: bookmarkNow)
            switch saved.result {
            case .success(let s):
                let entry = PhoneBackupState.Copy(folder: s.written.folder, day: s.written.day,
                                                  bytes: s.written.bytes, contentSHA256: s.written.contentSHA256,
                                                  fileSHA256: s.written.fileSHA256, damage: s.written.damage)
                keep(state.recordingSuccess(at: Date(), day: s.written.day, copy: entry))
                keptNotice = s.setAsideName.map(PhoneBackupWording.kept)
                isSaving = false
            case .failure(let p):
                finish(failed: p)
            }
        }
    }

    private func finish(failed: PhoneBackupProblem) {
        keep(state.recordingFailure(at: Date()))
        problem = Self.text(failed, folderInUse: true)
        isSaving = false
    }

    private func finishBusy() {
        problem = PhoneBackupWording.problem(.busy)
        isSaving = false
    }
}
