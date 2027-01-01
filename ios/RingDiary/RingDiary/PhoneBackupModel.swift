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
    /// "Back up once a day". On for the first folder chosen since 0.7.6, whose alert says so. For one from before it is off until the
    /// person turns it on: they were told that nothing is saved by itself and nothing is ever deleted there. Once it is off, it
    /// is off in another folder too.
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
    /// The first copy in a folder just chosen, or gone on with after a restore, is saved and there is no code yet: its sheet
    /// opens by itself, once (`CodeOffer`).
    @Published private(set) var offersCode = false
    /// The folder just picked holds the backups of an earlier install or of another phone, so nothing was saved there. The
    /// person can restore from it.
    @Published private(set) var earlierFolder: PickedBackupFolder?
    private var isFirstCopy = false
    /// The backup that runs, or the last one.
    private var saving: Task<Void, Never>?
    /// The key that was made for the first copy just saved. Only its code is shown without asking for the owner, once.
    private var newKeyID: Data?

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
        // A folder from before 0.7.6. Written down, so that the daily one stays off when the same folder is picked again.
        if hasFolder, !deleting, defaults.object(forKey: Key.daily) == nil { defaults.set(false, forKey: Key.daily) }
        daily = defaults.bool(forKey: Key.daily)
        checkCodeKey()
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

    private var written: [WrittenCopy] { state.written.map(Self.written) }

    nonisolated private static func written(_ copy: PhoneBackupState.Copy) -> WrittenCopy {
        WrittenCopy(folder: copy.folder, day: copy.day, bytes: copy.bytes, contentSHA256: copy.contentSHA256, fileSHA256: copy.fileSHA256,
                    damage: copy.damage, stays: copy.stays)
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
        setDaily(dailyOnceChosen)
    }

    /// The switch in a folder chosen from now on, for the texts before that.
    var dailyOnceChosen: Bool { defaults.object(forKey: Key.daily) as? Bool ?? true }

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
    /// marker gets this install's number (`PhoneBackupAdoption`) if it is still the one from their look into it, `marker`,
    /// then the first backup runs, as after choosing a folder. Returns once that is saved, or the line that says what didn't
    /// work.
    func goOn(in folder: PickedBackupFolder, seen marker: PhoneBackupFolder.MarkerRead, after opened: PhoneBackupSearch.Opened,
              current: () -> (store: PhoneRingStore?, hasData: Bool, busy: Bool, unavailable: String?)) async -> String? {
        guard !isDemo, !isSaving, !deleting else { return RestoreWording.folderNotKept(PhoneBackupWording.problem(.busy)) }
        let owner = self.owner
        let day = Self.day(Date())
        isSaving = true
        problem = nil
        earlierFolder = nil
        let taken = await SummaryModel.runBlockingIO {
            PhoneBackupFiles.adopt(bookmark: folder.bookmark, seen: marker, owner: owner, today: day)
        }
        isSaving = false
        guard !deleting else { return nil }
        let adopted: PhoneBackupAdoption.Adopted
        switch taken.result {
        case .failure(.notReadable): return RestoreWording.folderStillDownloading
        case .failure(let p): return RestoreWording.folderNotKept(Self.text(p, folderInUse: false))
        case .success(let a): adopted = a
        }
        startUsing(PickedBackupFolder(bookmark: taken.freshBookmark ?? folder.bookmark, name: folder.name))
        keep(state.recordingAdopted(at: Date(), todays: adopted.todaysBytes.map { .init(folder: adopted.folder, day: day.iso, bytes: $0) },
                                    keyID: opened.look.keyID?.hexText))
        isFirstCopy = true
        let now = current()
        await backUpNow(store: now.store, hasData: now.hasData, busy: now.busy, unavailable: now.unavailable)?.value
        guard state.lastBackupAt == nil, !deleting else { return nil }
        return RestoreWording.firstCopyMissing(codeKeyMissing ? RecoveryCodeWording.keyMissing : problem)
    }

    /// A history was brought back from a copy that the key `id` opens, and nothing has been saved here yet: the first copy
    /// gets that key too, not one that came later. The key of the code saved here can be back by now.
    func noteKey(_ id: Data?) {
        guard !isDemo else { return }
        checkCodeKey()
        guard state.keyID == nil, let id else { return }
        var next = state
        next.keyID = id.hexText
        keep(next)
    }

    // MARK: the recovery code

    /// The person has saved `code`, or typed it: its key is in the keychain and locks every copy from now on, also one that is
    /// being made now, if it isn't locked yet (`save`).
    func useCode(_ code: BackupRecoveryCode) {
        guard !isDemo, !deleting else { return }
        let id = BackupLock.keyID(code.key)
        codeKeyID = id
        defaults.set(id, forKey: Key.codeKeyID)
        codeKeyMissing = false
        offersCode = false
    }

    /// Whether the saved code's key is still in the keychain: at launch, while the section is on the screen, after a restore, and
    /// after each sync while it is gone. A keychain that can't be read now says nothing.
    private func checkCodeKey() {
        guard let id = codeKeyID else { return }
        Task {
            guard let held = await SummaryModel.runBlockingIO({ try? BackupKeychain.read() }), codeKeyID == id else { return }
            codeKeyMissing = !held.contains { BackupLock.keyID($0) == id }
        }
    }

    func noteCodeKeyMissing() { codeKeyMissing = codeKeyID != nil }
    func codeWasOffered() { offersCode = false }
    /// Whether `id` is the key made for the first copy just saved. True once: after that its code is shown like any other.
    func takeNewKey(_ id: Data) -> Bool {
        defer { newKeyID = nil }
        return newKeyID == id
    }

    /// Before a recovery code is saved: the key in use, and that of the last copy, which is another one while the first is gone.
    var keysInUse: [Data] { [state.keyID, state.lastCopy?.keyID].compactMap { $0.flatMap(Data.init(hexText:)) } }

    var codeForSetupCheck: SetupCheck.Facts.RecoveryCode {
        guard let id = codeKeyID else { return .notSaved }
        return codeKeyMissing ? .keyMissing : lastCopyOpens(with: id) ? .opensLastCopy : .newerThanLastCopy
    }

    /// Whether the last copy opens with the key `id`; true before the first one.
    func lastCopyOpens(with id: Data) -> Bool { state.lastCopyOpens(with: id.hexText) }
    /// The saved code opens nothing yet: no copy was saved, or the last one has another key.
    var needsCopyForCode: Bool {
        guard hasFolder, let codeKeyID else { return false }
        return state.lastBackupAt == nil || !lastCopyOpens(with: codeKeyID)
    }
    /// Returns when no backup is being saved any more.
    func whenSaved() async { await saving?.value }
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
        checkCodeKey()
        Task { await refreshUploadNotice() }
    }

    /// The last copy, if old ones may go for its sake after the next backup (`PhoneBackupPolicy.clearsOut`).
    @discardableResult
    private func refreshUploadNotice() async -> WrittenCopy? {
        guard let copy = state.lastCopy, let day = RingDay(iso: copy.day),
              let bookmark = defaults.data(forKey: Key.bookmark) else {
            uploadNotice = nil
            return nil
        }
        let name = PhoneBackupName(day: day, compressed: copy.contentSHA256 != nil).fileName
        let read = await SummaryModel.runBlockingIO {
            PhoneBackupFiles.upload(bookmark: bookmark, name: name)
        }
        refresh(read.freshBookmark, replacing: bookmark)
        let expectedBookmark = read.freshBookmark ?? bookmark
        guard hasFolder, defaults.data(forKey: Key.bookmark) == expectedBookmark, state.lastCopy == copy else {
            return nil
        }
        guard case .success(let upload) = read.result else {
            uploadNotice = nil
            return nil
        }
        uploadNotice = PhoneBackupWording.upload(PhoneBackupPolicy.upload(
            lastCopy: copy, fileBytes: upload.bytes, uploadError: upload.uploadError, isUploaded: upload.isUploaded))
        let clearsOut = PhoneBackupPolicy.clearsOut(lastCopy: copy, fileBytes: upload.bytes, isInCloud: upload.isInCloud,
                                                    uploadError: upload.uploadError, isUploaded: upload.isUploaded)
        return clearsOut ? Self.written(copy) : nil
    }

    // MARK: Back up now

    /// Saves a backup now, if `PhoneBackupPolicy.backUpNow` allows it (the app in front, nothing else
    /// running on the ring's data, a folder, some ring data on the phone); otherwise shows the line it gives.
    /// With no open history (`store` nil) it shows `unavailable`, the reason (`StoreAvailability`), never
    /// nothing.
    /// The task ends with the backup.
    @discardableResult
    func backUpNow(store: PhoneRingStore?, hasData: Bool, busy: Bool, unavailable: String?) -> Task<Void, Never>? {
        let foreground = UIApplication.shared.applicationState == .active
        guard !isDemo, !isSaving, !deleting, let bookmark = defaults.data(forKey: Key.bookmark) else { return nil }
        guard let store else {
            problem = unavailable ?? StoreAvailability.backupBlockedLine(nil)
            return nil
        }
        switch PhoneBackupPolicy.backUpNow(foreground: foreground, busy: busy, hasFolder: true, hasData: hasData) {
        case .backUp:
            break
        case .explain(let line):
            problem = PhoneBackupWording.problem(line)
            return nil
        case .notNow:
            return nil
        }
        return save(store, in: bookmark, byItself: false)
    }

    /// At the end of a sync: a backup by itself, if `PhoneBackupPolicy.byItself` allows it. No line when it doesn't.
    func backUpByItself(store: PhoneRingStore?, synced: Bool, hasData: Bool, busy: Bool) {
        // Back by the next sync, if iCloud Keychain has brought it.
        if !isDemo, codeKeyMissing { checkCodeKey() }
        guard !isDemo, !isSaving, !deleting, let store, let bookmark = defaults.data(forKey: Key.bookmark),
              PhoneBackupPolicy.byItself(on: daily, synced: synced, foreground: UIApplication.shared.applicationState == .active,
                                         busy: busy, hasFolder: true, hasData: hasData, codeKeyID: codeKeyID?.hexText,
                                         codeKeyMissing: codeKeyMissing, state: state, now: Date()) else { return }
        save(store, in: bookmark, byItself: true)
    }

    @discardableResult
    private func save(_ store: PhoneRingStore, in bookmark: Data, byItself: Bool) -> Task<Void, Never> {
        let owner = self.owner
        let written = self.written
        let day = Self.day(Date())
        isSaving = true
        problem = nil
        earlierFolder = nil
        keptNotice = nil
        // Someone who leaves the app now doesn't cut the copy off.
        let grace = BackgroundGrace.begin("Your backups")
        let task = Task {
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
            let keeper = await refreshUploadNotice()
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
            var key = BackupKeychain.Current.unavailable
            var lockedCopy: (copy: PhoneBackupCopy, keyID: Data, isNew: Bool)?
            var lockedFor: Data?
            repeat {
                let codeKeyID = self.codeKeyID, inUse = keysInUse
                lockedFor = codeKeyID
                lockedCopy = nil
                key = await SummaryModel.runBlockingIO { BackupKeychain.current(codeKeyID: codeKeyID, inUse: inUse) }
                if case .key(let key, let isNew) = key {
                    let copyWithKey = await SummaryModel.runBlockingIO {
                        try? BackupLock.lockCopy(copy, key: key, sealer: AESGCMBackupSealer())
                    }
                    lockedCopy = copyWithKey.map { ($0, BackupLock.keyID(key), isNew) }
                }
                // Once more with the key of a recovery code that was saved meanwhile.
            } while codeKeyID != lockedFor
            guard let (locked, keyID, isNew) = lockedCopy else {
                PhoneBackupFiles.removeSnapshot(copy)
                if case .codeKeyMissing = key { codeKeyMissing = true } else { problem = PhoneBackupWording.problem(.noKey) }
                keep(state.recordingFailure(at: Date()))
                isSaving = false
                return
            }
            // 4. Into the folder; the snapshot's temporary folder is removed in any case, at the end.
            defer { PhoneBackupFiles.removeSnapshot(copy) }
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
                                                  fileSHA256: s.written.fileSHA256, damage: s.written.damage, keyID: keyID.hexText,
                                                  stays: s.written.stays)
                // Before the clearing out, which can take a while: a copy that isn't on record would never count as this
                // phone's own again, and nothing more could be saved that day.
                keep(state.recordingSuccess(at: Date(), day: s.written.day, copy: entry))
                keptNotice = s.setAsideName.map(PhoneBackupWording.kept)
                codeKeyMissing = false
                newKeyID = isNew && isFirstCopy ? keyID : nil
                offersCode = isFirstCopy && self.codeKeyID == nil
                isFirstCopy = false
                if daily, let keeper {
                    await clearOut(keeper: keeper, today: day, snapshot: copy, bookmark: saved.freshBookmark ?? bookmarkNow)
                }
                isSaving = false
                checkUpload()
            case .failure(let p):
                finish(failed: p)
            }
        }
        saving = task
        return task
    }

    /// 5. This install's own old copies go that `keeper` holds all of. What became of them is on record afterwards; one that can't
    /// be reached waits.
    private func clearOut(keeper: WrittenCopy, today: RingDay, snapshot: PhoneBackupCopy, bookmark: Data) async {
        let written = self.written, owner = self.owner
        let cleared = await SummaryModel.runBlockingIO {
            PhoneBackupFiles.clearOut(keeper: keeper, today: today, snapshot: snapshot, bookmark: bookmark, owner: owner, written: written)
        }
        guard case .success(let done) = cleared.result else { return }
        keep(state.recordingCleared(folder: keeper.folder, removed: done.removed.map(\.day), staying: done.staying.map(\.day)))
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
