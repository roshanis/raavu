import Foundation
import RingDiaryCore
import RingKit

/// Bringing a history back from a backup (issue 298), in the first setup and in Settings: pick the folder, see the newest
/// copy that opens and from when to when it goes, say that it is yours, and only then add it to this phone. Which copy, and
/// what is in it, RingStore finds out (`PhoneBackupSearch`); the restore itself is `RingSyncModel.restorePhoneBackup`.
@MainActor
final class RestoreModel: ObservableObject {
    enum Stage { case start, looking, code, choose, restoring, done }

    /// The copy the person is asked about: a private one, still locked if it was.
    struct Copy {
        let path: String
        let look: PhoneBackupLook
        /// Which of the folder's copies it is; nil for a single file.
        let opened: PhoneBackupSearch.Opened?
    }

    private enum Source {
        case folder(PickedBackupFolder)
        case file(URL)
    }

    @Published private(set) var stage = Stage.start
    @Published private(set) var problem: String?
    /// The folder's copies, newest first.
    @Published private(set) var copies: [FoundBackup] = []
    @Published private(set) var copy: Copy?
    /// How many newer copies didn't open, and why the newest of them didn't.
    @Published private(set) var newerLine: String?
    /// The keys that a recovery code would bring.
    @Published private(set) var missingKeys: Set<Data> = []
    @Published private(set) var summary: RingSyncModel.ImportSummary?
    /// What didn't work after a restore: new backups don't go into the folder, the first one isn't there yet, or the key of the
    /// typed code wasn't kept.
    @Published private(set) var folderLine: String?
    /// What `restoring` waits for.
    @Published private(set) var waitingFor = PhoneBackupRestoreWording.restoring
    @Published var keepsFolder = true
    /// The codes the person has typed here. Their keys go into the keychain only with a restore: until the person has said that
    /// the history is theirs, the code can be someone else's, and new backups must not be locked with it.
    private var typedCodes: [BackupRecoveryCode] = []
    private var typedKeys: [Data] { typedCodes.map(\.key) }

    private let ring = RingSyncModel.shared
    /// The folder that Your backups refused as an earlier install's. Picking it there was already the wish to save in it.
    private let refused: PickedBackupFolder?
    private var source: Source?
    /// The copy the person chose from the list: a code is typed for this one, and "Look again" means it.
    private var chosen: FoundBackup?
    /// The folder when the copy on the screen was opened (`PhoneBackupAdoption`): which backups it had, and whose it was.
    private var seen = PhoneBackupAdoption.Seen(marker: .notDownloaded, listing: [])
    /// The private copies' own folder in the app's temporary folder, and the sign that stops the search in it.
    private var work: (folder: URL, stop: StopSign)?

    init(folder: PickedBackupFolder? = nil) {
        refused = folder
#if DEBUG && targetEnvironment(simulator)
        showDemo(ProcessInfo.processInfo.environment["RING_DIARY_DEMO_SETUP"])
#endif
    }

    /// Nothing is on the way that must end first.
    var canLeave: Bool { stage != .restoring }

    /// Whether to ask about saving new backups in the same folder: when none is in use, or when the person chose this one.
    var offersFolder: Bool {
        guard case .folder(let picked)? = source, copy?.opened != nil else { return false }
        return !ring.backups.hasFolder || picked == refused
    }

    // MARK: picking and looking

    /// Your backups was asked to save in this folder, so it is known already.
    func lookIntoRefusedFolder() {
        guard stage == .start, source == nil, let refused else { return }
        take(.folder(refused))
    }

    func pickedFolder(_ url: URL) {
        guard let bookmark = PhoneBackupFiles.bookmark(forPicked: url) else {
            problem = RestoreWording.noAccess
            return
        }
        take(.folder(PickedBackupFolder(bookmark: bookmark, name: url.lastPathComponent)))
    }

    func pickedFile(_ url: URL) { take(.file(url)) }

    private func take(_ new: Source) {
        guard canLeave else { return }
        source = new
        chosen = nil
        typedCodes = []
        look(saying: nil)
    }

    /// "Look again", and after a code was typed: the copy that the person chose, or the newest that opens now.
    func lookAgain() { lookAgain(saying: nil) }

    private func lookAgain(saying line: String?) {
        if let chosen { open(chosen, saying: line) } else { look(saying: line) }
    }

    /// Finds the newest copy that opens, with the keys this phone holds now. `line` stands above it.
    private func look(saying line: String?) {
        guard let source, let work = begin() else { return }
        copies = []
        copy = nil
        newerLine = nil
        missingKeys = []
        let typed = typedKeys
        Task {
            switch source {
            case .folder(let picked):
                let found = await SummaryModel.runBlockingIO {
                    PhoneBackupFiles.newest(bookmark: picked.bookmark, work: work.folder, typed: typed, stop: work.stop).result
                }
                guard isCurrent(work.stop) else { return Self.remove(work.folder) }
                switch found {
                case .success(let looked):
                    seen = looked.folder
                    show(looked.found)
                    if stage == .choose { problem = line }
                case .failure: fail(RestoreWording.noAccess)
                }
            case .file(let url):
                let looked = await SummaryModel.runBlockingIO { Self.look(into: url, typed: typed) }
                guard isCurrent(work.stop) else {
                    if case .success(let file) = looked { file.copied.remove() }
                    return
                }
                switch looked {
                case .success(let file):
                    // The search's own folder is empty: a single file comes in a folder of its own.
                    end()
                    self.work = (file.copied.folder, StopSign())
                    show(Copy(path: file.copied.path, look: file.look, opened: nil))
                case .failure(.problem(.noKey(let id))): askForCode([id])
                case .failure(.problem(let problem)): fail(RestoreWording.text(.init(problem)))
                case .failure(.line(let line)): fail(line)
                }
            }
        }
    }

    /// Another copy than the newest, as the person chose it from the list. `line` stands above it.
    func open(_ backup: FoundBackup, saying line: String? = nil) {
        guard case .folder(let picked)? = source, let work = begin() else { return }
        chosen = backup
        copy = nil
        newerLine = nil
        let typed = typedKeys
        Task {
            let opened = await SummaryModel.runBlockingIO {
                PhoneBackupFiles.open(backup, bookmark: picked.bookmark, work: work.folder, typed: typed, stop: work.stop).result
            }
            guard isCurrent(work.stop) else { return Self.remove(work.folder) }
            switch opened {
            case .success(let looked):
                seen = looked.folder
                switch looked.found {
                case .success(let opened):
                    show(Copy(opened))
                    problem = line
                case .failure(.noKey(let id)): askForCode([id])
                case .failure(let problem): fail(RestoreWording.text(.init(problem)))
                }
            case .failure: fail(RestoreWording.noAccess)
            }
        }
    }

    private func show(_ found: PhoneBackupSearch.Found) {
        copies = found.all
        missingKeys = found.missingKeys
        let newest = found.skipped.first
        if let opened = found.opened {
            newerLine = newest.map {
                RestoreWording.newerFailed(found.skipped.count, newest: $0.backup.day.iso, .init($0.problem))
            }
            show(Copy(opened))
        } else if !found.missingKeys.isEmpty {
            askForCode(found.missingKeys)
        } else {
            fail(newest.map {
                RestoreWording.noneOpened(tried: found.skipped.count, of: found.all.count) + " " + RestoreWording.text(.init($0.problem))
            } ?? RestoreWording.noneFound)
        }
    }

    private func show(_ copy: Copy) {
        self.copy = copy
        stage = .choose
    }

    private func askForCode(_ keys: Set<Data>) {
        end()
        missingKeys = keys
        stage = .code
        Task {
            // The key may be there after all.
            let canRead = await SummaryModel.runBlockingIO { (try? BackupKeychain.read()) != nil }
            if !canRead, stage == .code, problem == nil { problem = RecoveryCodeWording.notKept }
        }
    }

    private func fail(_ line: String) {
        end()
        problem = line
        stage = .start
    }

    // MARK: the recovery code

    /// From the copy that opened to the code for the newer ones that didn't.
    func typeCode() {
        guard stage == .choose, !missingKeys.isEmpty else { return }
        problem = nil
        chosen = nil
        stage = .code
    }

    func typed(_ text: String) {
        guard stage == .code else { return }
        problem = nil
        let code: BackupRecoveryCode
        do {
            code = try BackupRecoveryCode(typed: text, for: missingKeys)
        } catch {
            problem = RecoveryCodeWording.text(for: error)
            return
        }
        guard missingKeys.contains(BackupLock.keyID(code.key)) else {
            problem = RecoveryCodeWording.otherBackups
            return
        }
        typedCodes.append(code)
        lookAgain()
    }

    /// The copy was theirs, and so is the key that opened it: new copies get it too, unless another code is saved here. False
    /// when the keychain didn't take the key of a typed code.
    private func keepKey(of copy: Copy) async -> Bool {
        let id = copy.look.keyID
        if let code = typedCodes.first(where: { BackupLock.keyID($0.key) == id }) {
            guard await SummaryModel.runBlockingIO({ BackupKeychain.keep(code.key) }) else { return false }
            // Whoever can type it has saved it. It can also be the one saved here, whose key was gone.
            if ring.backups.codeKeyID == nil || ring.backups.codeKeyID == id { ring.backups.useCode(code) }
        }
        ring.backups.noteKey(id)
        return true
    }

    // MARK: the restore

    /// "Yes, bring it back". Only the copy on the screen is added, from the private file that was looked into.
    func bringBack() {
        guard stage == .choose, let copy else { return }
        let goesOn = offersFolder && keepsFolder
        problem = nil
        waitingFor = PhoneBackupRestoreWording.restoring
        stage = .restoring
        Task {
            guard await datesAreRight(for: copy) else {
                stage = .choose
                return lookAgain(saying: RestoreWording.folderChanged)
            }
            switch await ring.restorePhoneBackup(atPath: copy.path, typed: typedKeys) {
            case .failed(let line):
                problem = line
                stage = .choose
            case .done(let summary):
                self.summary = summary
                let kept = await keepKey(of: copy)
                if goesOn, case .folder(let picked)? = source, let opened = copy.opened {
                    waitingFor = PhoneBackupWording.saving
                    folderLine = kept ? await ring.goOnSaving(in: picked, seen: seen, after: opened)
                        : RestoreWording.folderNotKept(RecoveryCodeWording.notKept)
                } else if !kept {
                    folderLine = RestoreWording.keyNotKept
                } else {
                    // A typed code is the one in use now, and this phone may have a folder already.
                    ring.backUpForCode()
                }
                stage = .done
                end()
            }
        }
    }

    /// The dates on the screen can be old: another phone may have saved in the folder while the page was open. Then nothing comes
    /// back before the person has seen the new ones. Somebody who chose an older copy knows that there are newer ones.
    private func datesAreRight(for copy: Copy) async -> Bool {
        guard case .folder(let picked)? = source, let opened = copy.opened else { return true }
        let before = seen, chosen = self.chosen != nil
        guard let now = await SummaryModel.runBlockingIO({
            PhoneBackupFiles.lookAgain(bookmark: picked.bookmark, since: before, opened: opened, chosen: chosen)
        }) else { return false }
        seen = now
        return true
    }

    // MARK: ending

    /// Back to the first page. Nothing was added yet.
    func startAgain() {
        guard canLeave else { return }
        end()
        source = nil
        chosen = nil
        typedCodes = []
        copies = []
        copy = nil
        problem = nil
        stage = .start
    }

    /// The view is gone. The private copies go with it, unless a restore still reads one: it ends by itself.
    func close() {
        if canLeave { end() }
    }

    /// A new folder for private copies; nil when there is no room for one.
    private func begin() -> (folder: URL, stop: StopSign)? {
        guard canLeave else { return nil }
        end()
        problem = nil
        guard !RingSyncModel.pretendsRings else {
            fail(RingSyncModel.pretendNote)
            return nil
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("phone-restore-" + UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil else {
            fail(PhoneBackupRestoreWording.copyFailed)
            return nil
        }
        stage = .looking
        let made = (folder: folder, stop: StopSign())
        work = made
        return made
    }

    private func isCurrent(_ stop: StopSign) -> Bool { work?.stop === stop && !stop.isSet }

    /// Stops the search and removes the private copies. What a search still writes after this goes when it returns.
    private func end() {
        guard let ended = work else { return }
        work = nil
        ended.stop.set()
        Self.remove(ended.folder)
    }

    private static func remove(_ folder: URL) { try? FileManager.default.removeItem(at: folder) }

    private enum FileProblem: Error {
        case problem(PhoneBackupLook.Problem)
        case line(String)
    }

    nonisolated private static func look(into url: URL, typed: [Data]) -> Result<(copied: MacBackupCopy.Copied, look: PhoneBackupLook), FileProblem> {
        switch MacBackupCopy.copyPickedBackup(url) {
        case .failure(let problem): return .failure(.line(problem.text))
        case .success(let copied):
            do {
                return .success((copied, try PhoneBackupLook.read(copied.path, keys: BackupKeychain.all() + typed, sealer: AESGCMBackupSealer())))
            } catch {
                copied.remove()
                return .failure(.problem(error as? PhoneBackupLook.Problem ?? .notRead))
            }
        }
    }

#if DEBUG && targetEnvironment(simulator)
    /// Made-up states for the screenshots (`RingSyncModel.loadDemoSetup`).
    private func showDemo(_ screen: String?) {
        guard let first = RingDay(iso: "2026-03-03"), let last = RingDay(iso: "2026-12-29") else { return }
        switch screen {
        case "restore-code": stage = .code
        case "restore-found":
            copy = Copy(path: "", look: PhoneBackupLook(firstDay: first, lastDay: last, nights: 287, keyID: nil, bytes: 0, fileSHA256: ""),
                        opened: nil)
            stage = .choose
        case "restore-done":
            summary = .init(title: "Added 214,512 readings from your backup.",
                            lines: ["Nights: 287 new, 0 already here", "Tagged days: 41 new, 0 already here",
                                    "Corrected sleep times: 3 new, 0 already here"])
            stage = .done
        default: break
        }
    }
#endif
}

private extension RestoreModel.Copy {
    init(_ opened: PhoneBackupSearch.Opened) {
        self.init(path: opened.path, look: opened.look, opened: opened)
    }
}

extension RestoreWording.Problem {
    init(_ problem: PhoneBackupLook.Problem) {
        switch problem {
        case .noKey: self = .noKey
        case .password: self = .password
        case .newerVersion: self = .newerVersion
        case .tooLarge: self = .tooLarge
        case .damaged: self = .damaged
        case .empty: self = .empty
        case .notDownloaded: self = .notDownloaded
        case .notRead: self = .notRead
        }
    }
}

extension RecoveryCodeWording {
    /// What is wrong with a code as it was typed.
    static func text(for error: Error) -> String {
        switch error as? BackupRecoveryCode.TypingProblem {
        case .length(let count)?: return length(count, of: BackupRecoveryCode.length)
        case .unknownSign(let sign)?: return unknownSign(sign)
        case .mistyped?, nil: return mistyped
        }
    }
}
