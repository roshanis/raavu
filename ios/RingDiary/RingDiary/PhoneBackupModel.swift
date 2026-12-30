import Foundation
import RingDiaryCore
import RingKit
import UIKit

/// A folder the person picked, as a bookmark, and its name.
struct PickedBackupFolder: Equatable, Sendable {
    let bookmark: Data
    let name: String
}

/// Ring tab > Settings > Your backups: a copy of the phone's ring history, with the app's own files
/// (`BackupEntries`), in a folder its owner chose, saved when the folder is chosen, each time the person taps Back up
/// now and, with "Back up once a day" on, by itself after a sync. Nothing starts in the background, the ring is never
/// asked for anything, and only this install's own old copies are ever removed, with that switch on.
///
/// The steps: the folder check (reads only), then the snapshot on the store's actor (SQLite's own backup of
/// the store's writing connection; it changes no row), then the copy into the folder through a temporary name and a
/// rename. The rules are in RingStore (`PhoneBackupSave`, `PhoneBackupClearing`, `PhoneBackupFolder`,
/// `RingDatabase.writeBackup`) and RingDiaryCore (`PhoneBackupState`, `PhoneBackupPolicy`,
/// `PhoneBackupWording`), with tests; this model only connects them.
///
/// Kept in the app's settings storage: the folder's bookmark and name, the switch, this install's random owner number,
/// the id of the key whose recovery code the person saved (not the key, not the code)
/// and the state (times, and the day, size and folder number of each copy this install wrote).
@MainActor
final class PhoneBackupModel: ObservableObject {
    /// The chosen folder's name; nil while backups are off.
    @Published private(set) var folderName: String?
    @Published private(set) var lastBackupAt: Date?
    /// "Back up once a day". On for a folder chosen since 0.7.6, whose alert says so. For one from before it is off until the
    /// person turns it on: they were told that nothing is saved by itself and nothing is ever deleted there.
    @Published private(set) var daily = false
    @Published private(set) var isSaving = false
    /// The problem line under "Last backup", or under the button while off.
    @Published private(set) var problem: String?
    /// The line shown while this install's last copy is only on this phone (`PhoneBackupPolicy.upload`); it never stops a
    /// backup.
    @Published private(set) var uploadNotice: String?
    /// The line after a backup that left today's earlier copy beside the new one (`PhoneBackupWording.kept`), until the
    /// next backup.
    @Published private(set) var keptNotice: String?
    /// The key whose recovery code the person saved: every copy is locked with it. Nil until then.
    @Published private(set) var codeKeyID: Data?
    /// That key is gone from the keychain, so nothing is saved until the person types the code or makes a new one.
    @Published private(set) var codeKeyMissing = false
    /// The first copy in a folder just chosen is saved and there is no code yet: its sheet opens by itself, once.
    @Published private(set) var offersCode = false
    /// The folder just picked holds the backups of an earlier install or of another phone, so nothing was saved there. The
    /// person can restore from it.
    @Published private(set) var earlierFolder: PickedBackupFolder?
    private var isFirstCopy = false

    private enum Key {
        static let bookmark = "phoneBackups.folderBookmark"
        static let folderName = "phoneBackups.folderName"
        static let owner = "phoneBackups.owner"
        static let state = "phoneBackups.state"
        static let codeKeyID = "phoneBackups.codeKeyID"
        static let daily = "phoneBackups.daily"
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
            daily = true
            lastBackupAt = Calendar.current.date(bySettingHour: 7, minute: 45, second: 0, of: Date())
            return
        }
#endif
        folderName = defaults.data(forKey: Key.bookmark) == nil ? nil : (defaults.string(forKey: Key.folderName) ?? "")
        lastBackupAt = state.lastBackupAt
        codeKeyID = defaults.data(forKey: Key.codeKeyID)
        daily = defaults.bool(forKey: Key.daily)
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
                        damage: $0.damage, stays: $0.stays)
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
        earlierFolder = nil
        Task {
            let checked = await SummaryModel.runBlockingIO {
                PhoneBackupFiles.check(bookmark: bookmark, owner: owner, written: written, day: day)
            }
            isSaving = false
            guard !deleting else { return }
            let picked = PickedBackupFolder(bookmark: checked.freshBookmark ?? bookmark, name: name)
            if case .failure(let p) = checked.result, !p.keepsChosenFolder {
                problem = Self.text(p, folderInUse: false)
                if case .otherOwner = p { earlierFolder = picked }
                return
            }
            startUsing(picked)
            keep(state.recordingChosen(at: Date()))
            isFirstCopy = true
            if case .failure(let p) = checked.result {
                problem = Self.text(p, folderInUse: true)
                return
            }
            // The store too is read now, after the folder check: a retry may have opened it meanwhile.
            let now = current()
            backUpNow(store: now.store, hasData: now.hasData, busy: now.busy, unavailable: now.unavailable)
        }
    }

    private func startUsing(_ folder: PickedBackupFolder) {
        defaults.set(folder.bookmark, forKey: Key.bookmark)
        defaults.set(folder.name, forKey: Key.folderName)
        folderName = folder.name
        uploadNotice = nil
        keptNotice = nil
        setDaily(true)
    }

    func setDaily(_ on: Bool) {
        guard !isDemo, !deleting else { return }
        daily = on
        defaults.set(on, forKey: Key.daily)
    }

    /// A backup is about to be restored on this phone (`PhoneBackupState.recordingRestore`).
    func noteRestore() {
        guard !isDemo else { return }
        keep(state.recordingRestore())
    }

    /// The line on Today when the last backup is long ago.
    func overdueLine(now: Date) -> String? {
        guard !isDemo else { return nil }
        return PhoneBackupPolicy.overdue(hasFolder: hasFolder, state: state, now: now).map {
            PhoneBackupWording.overdue(days: $0, saved: state.lastBackupAt != nil)
        }
    }

    /// The person has brought back the history in `opened`, a copy in `folder`, and goes on saving there: the folder's
    /// marker gets this install's number (`PhoneBackupAdoption`), then the first backup runs, as after choosing a folder.
    /// Nil, or the line that says why not.
    func goOn(in folder: PickedBackupFolder, after opened: PhoneBackupSearch.Opened,
              current: () -> (store: PhoneRingStore?, hasData: Bool, busy: Bool, unavailable: String?)) async -> String? {
        guard !isDemo, !isSaving, !deleting else { return PhoneBackupWording.problem(.busy) }
        let owner = self.owner
        isSaving = true
        problem = nil
        earlierFolder = nil
        let adopted = await SummaryModel.runBlockingIO { PhoneBackupFiles.adopt(bookmark: folder.bookmark, owner: owner) }
        isSaving = false
        guard !deleting else { return nil }
        let number: String
        switch adopted.result {
        case .failure(let p): return Self.text(p, folderInUse: false)
        case .success(let n): number = n
        }
        startUsing(PickedBackupFolder(bookmark: adopted.freshBookmark ?? folder.bookmark, name: folder.name))
        // Only the day's own copy can be replaced by this install's, and only by one that holds all of it.
        let copy = opened.backup.setAside == nil
            ? PhoneBackupState.Copy(folder: number, day: opened.backup.day.iso, bytes: opened.look.bytes,
                                    fileSHA256: opened.look.fileSHA256, keyID: opened.look.keyID?.hexText) : nil
        keep(state.recordingAdopted(at: Date(), copy: copy))
        let now = current()
        backUpNow(store: now.store, hasData: now.hasData, busy: now.busy, unavailable: now.unavailable)
        return nil
    }

    // MARK: the recovery code

    /// The person has saved `code`, or typed it: its key is in the keychain and locks every copy from now on.
    func useCode(_ code: BackupRecoveryCode) {
        guard !isDemo, !deleting else { return }
        let id = BackupLock.keyID(code.key)
        codeKeyID = id
        defaults.set(id, forKey: Key.codeKeyID)
        codeKeyMissing = false
        offersCode = false
    }

    func noteCodeKeyMissing() { codeKeyMissing = codeKeyID != nil }
    func codeWasOffered() { offersCode = false }

    /// Whether the last copy opens with the key `id`; true before the first one.
    func lastCopyOpens(with id: Data) -> Bool { state.lastCopyOpens(with: id.hexText) }
    /// Whether an earlier copy of this install needs another key.
    func hasCopies(notOpenedWith id: Data) -> Bool { state.hasCopies(notOpenedWith: id.hexText) }

    /// Stop backups: forgets the folder. Nothing in the folder is changed or removed; the owner number and
    /// the list of copies written stay.
    func stop() {
        guard !isDemo, !isSaving else { return }
        defaults.removeObject(forKey: Key.bookmark)
        defaults.removeObject(forKey: Key.folderName)
        folderName = nil
        problem = nil
        earlierFolder = nil
        offersCode = false
        isFirstCopy = false
        uploadNotice = nil
        keptNotice = nil
    }

    // MARK: the last copy in iCloud

    /// Reads, without downloading anything, what iCloud says about this install's last copy in the folder
    /// in use, and shows or clears the line about it. Runs while the section is on the screen, and before and after each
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
        uploadNotice = PhoneBackupWording.upload(PhoneBackupPolicy.upload(
            lastCopy: copy, fileBytes: upload.bytes, uploadError: upload.uploadError, isUploaded: upload.isUploaded))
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
        save(store, in: bookmark, byItself: false)
    }

    /// At the end of a sync: a backup by itself, if `PhoneBackupPolicy.byItself` allows it. No line when it doesn't.
    func backUpByItself(store: PhoneRingStore?, hasData: Bool, busy: Bool) {
        guard !isDemo, !isSaving, !deleting, let store, let bookmark = defaults.data(forKey: Key.bookmark),
              PhoneBackupPolicy.byItself(on: daily, foreground: UIApplication.shared.applicationState == .active, busy: busy,
                                         hasFolder: true, hasData: hasData, codeKeyMissing: codeKeyMissing, state: state,
                                         now: Date()) else { return }
        save(store, in: bookmark, byItself: true)
    }

    private func save(_ store: PhoneRingStore, in bookmark: Data, byItself: Bool) {
        let owner = self.owner
        let written = self.written
        let day = Self.day(Date())
        let codeKeyID = self.codeKeyID
        let clearsOut = daily
        isSaving = true
        problem = nil
        earlierFolder = nil
        keptNotice = nil
        // Someone who leaves the app now doesn't cut the copy off.
        let grace = BackgroundGrace.begin("Your backups")
        Task {
            defer { grace.end() }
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
                damage = BackupEntries.damage(in: folder)
                copy = try await store.writeBackup(day: day, entries: try BackupEntries.files(in: folder))
            } catch is SavedEntries.Unreadable {
                problem = PhoneBackupWording.problem(.noEntries)
                keep(state.recordingFailure(at: Date()))
                isSaving = false
                return
            } catch PhoneRingStore.StoreError.busy {
                finishBusy(says: !byItself)
                return
            } catch PhoneBackupError.storeBusy {
                finishBusy(says: !byItself)
                return
            } catch {
                finish(failed: .notSaved)
                return
            }
            // What counts is what the snapshot holds, not `hasData`, which was read before: a copy of an empty
            // history is no backup, and it could take the place of a full one.
            guard copy.hasReadings else {
                PhoneBackupFiles.removeSnapshot(copy)
                if !byItself { problem = PhoneBackupWording.problem(.noData) }
                isSaving = false
                return
            }
            // 3. Locked on the phone (#128): only the locked copy is ever put into the folder. Without a
            // key, or without the one whose recovery code the person saved, nothing is saved; the snapshot's
            // temporary folder is removed in any case.
            let key = await SummaryModel.runBlockingIO { BackupKeychain.current(codeKeyID: codeKeyID) }
            var lockedCopy: (copy: PhoneBackupCopy, keyID: String)?
            if case .key(let key) = key {
                let copyWithKey = await SummaryModel.runBlockingIO {
                    try? BackupLock.lockCopy(copy, key: key, sealer: AESGCMBackupSealer())
                }
                lockedCopy = copyWithKey.map { ($0, BackupLock.keyID(key).hexText) }
            }
            guard let (locked, keyID) = lockedCopy else {
                PhoneBackupFiles.removeSnapshot(copy)
                if case .codeKeyMissing = key { codeKeyMissing = true } else { problem = PhoneBackupWording.problem(.noKey) }
                keep(state.recordingFailure(at: Date()))
                isSaving = false
                return
            }
            // 4. Into the folder; the snapshot's temporary folder is removed in any case.
            let bookmarkNow = defaults.data(forKey: Key.bookmark) ?? bookmark
            let saved = await SummaryModel.runBlockingIO {
                PhoneBackupFiles.save(locked, plain: copy, day: day, bookmark: bookmarkNow, owner: owner,
                                      written: written, damage: damage, clearsOut: clearsOut)
            }
            refresh(saved.freshBookmark, replacing: bookmarkNow)
            switch saved.result {
            case .success(let done):
                let s = done.backup
                let entry = PhoneBackupState.Copy(folder: s.written.folder, day: s.written.day,
                                                  bytes: s.written.bytes, contentSHA256: s.written.contentSHA256,
                                                  fileSHA256: s.written.fileSHA256, damage: s.written.damage, keyID: keyID,
                                                  stays: s.written.stays)
                keep(state.recordingSuccess(at: Date(), day: s.written.day, copy: entry)
                    .recordingCleared(folder: s.written.folder, removed: done.cleared.removed.map(\.day),
                                      staying: done.cleared.staying.map(\.day)))
                keptNotice = s.setAsideName.map(PhoneBackupWording.kept)
                codeKeyMissing = false
                offersCode = isFirstCopy && self.codeKeyID == nil
                isFirstCopy = false
                isSaving = false
                checkUpload()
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

    private func finishBusy(says: Bool) {
        if says { problem = PhoneBackupWording.problem(.busy) }
        isSaving = false
    }
}
