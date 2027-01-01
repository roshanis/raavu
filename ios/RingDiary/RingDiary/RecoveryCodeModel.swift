import Foundation
import RingDiaryCore
import RingKit
import UIKit
import UniformTypeIdentifiers

/// Ring tab > Settings > Your backups > the recovery code: shown, checked that the person has saved it, shown again, or typed
/// to bring its key back. What a code is stands in RingStore's `BackupRecoveryCode`. A code is never kept, logged or sent: it
/// is worked out from the key in the keychain each time.
@MainActor
final class RecoveryCodeModel: ObservableObject {
    enum Purpose {
        /// Right after the first copy in a folder, when the sheet opens by itself, and later from its row.
        case first, save
        /// The saved code's key is gone, and so is the code.
        case new
        case show, type
    }

    enum Stage {
        case loading
        case code(BackupRecoveryCode)
        /// The person types one group of it from where they saved it. Counted from 0.
        case check(BackupRecoveryCode, group: Int)
        case typing
        case failed
    }

    let purpose: Purpose
    @Published private(set) var stage = Stage.loading
    @Published private(set) var problem: String?
    @Published private(set) var copied = false
    /// Set once the code is saved, or typed right.
    @Published private(set) var isDone = false
    private let backups = RingSyncModel.shared.backups

    init(purpose: Purpose) { self.purpose = purpose }

    func load() async {
        guard case .loading = stage else { return }
        switch purpose {
        case .type:
            stage = .typing
            return
        case .new:
            stage = .code(.new())
            return
        case .save, .show:
            guard await DeviceOwner.confirm(RecoveryCodeWording.showReason) == .goAhead else { return fail(RecoveryCodeWording.notShown) }
        case .first: break
        }
        guard let held = await SummaryModel.runBlockingIO({ try? BackupKeychain.read() }) else { return fail(RecoveryCodeWording.notKept) }
        switch BackupKeyChoice.forNewCopy(held: held, codeKeyID: backups.codeKeyID, lastKeyID: backups.lastKeyID) {
        case .use(let key):
            guard let code = BackupRecoveryCode(key: key) else {
                // A key from before 0.7.6 has no code. The new code brings a key of its own, once it is saved.
                stage = .code(.new())
                return
            }
            // The sheet that opens by itself shows only the code of a key made for that copy. One that was there before, from
            // an earlier copy or from iCloud Keychain, is the owner's to see.
            if purpose == .first, !backups.takeNewKey(BackupLock.keyID(key)) {
                guard await DeviceOwner.confirm(RecoveryCodeWording.showReason) == .goAhead else { return fail(RecoveryCodeWording.notShown) }
            }
            stage = .code(code)
        case .makeNew: stage = .code(.new())
        case .codeKeyMissing:
            backups.noteCodeKeyMissing()
            fail(RecoveryCodeWording.keyMissing)
        }
    }

    private func fail(_ line: String) {
        problem = line
        stage = .failed
    }

    /// Copies in the folder that this code doesn't open, for its page.
    func leavesCopies(_ code: BackupRecoveryCode) -> Bool { backups.hasCopies(notOpenedWith: BackupLock.keyID(code.key)) }

    func copy(_ code: BackupRecoveryCode) {
        // Not to the owner's other devices, and gone by itself.
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: code.text]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        copied = true
    }

    func startCheck(_ code: BackupRecoveryCode) {
        problem = nil
        stage = .check(code, group: Int.random(in: 0..<BackupRecoveryCode.groupCount))
    }

    func showAgain(_ code: BackupRecoveryCode) {
        problem = nil
        stage = .code(code)
    }

    /// Only now does the code count, and its key go into the keychain.
    func check(_ typed: String, _ code: BackupRecoveryCode, group: Int) {
        guard code.matches(typed, group: group) else {
            problem = RecoveryCodeWording.wrong(group: group + 1)
            return
        }
        keep(code)
    }

    func bringKeyBack(_ typed: String) {
        guard let id = backups.codeKeyID else { return }
        do {
            let code = try BackupRecoveryCode(typed: typed, for: [id])
            guard BackupLock.keyID(code.key) == id else {
                problem = RecoveryCodeWording.notThisOne
                return
            }
            keep(code)
        } catch {
            problem = RecoveryCodeWording.text(for: error)
        }
    }

    private func keep(_ code: BackupRecoveryCode) {
        guard !RingSyncModel.pretendsRings else {
            problem = RingSyncModel.pretendNote
            return
        }
        problem = nil
        Task {
            guard await SummaryModel.runBlockingIO({ BackupKeychain.keep(code.key) }) else {
                problem = RecoveryCodeWording.notKept
                return
            }
            backups.useCode(code)
            isDone = true
        }
    }
}
