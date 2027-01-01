import RingDiaryCore
import SwiftUI

/// Ring tab > Settings > Your backups: off, one button that first explains what happens (with the copy's size), then
/// opens the folder picker; on, the folder, the last backup, a problem line when there is one, Back up now, the switch for
/// one a day, the recovery code, Choose another folder and Stop backups. The texts are in `PhoneBackupWording`,
/// `RecoveryCodeWording` and `RestoreWording`. No status colour: a problem is plain text with a small symbol. The folder picker itself is the page's
/// one `.fileImporter` (`SettingsPage`), opened through `choosing`; the sheets are the page's too (`BackupSheets`).
struct BackupSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var backups: PhoneBackupModel
    /// Opens the Settings page's folder picker for this section.
    @Binding var choosing: Bool
    /// Opens one of the Settings page's sheets: the recovery code, or bringing a history back.
    @Binding var sheet: BackupSheet?
    @State private var explaining = false
    @State private var confirmingStop = false
    @State private var databaseBytes: Int64 = 0

    private var busy: Bool { ring.isSyncing || ring.isImporting || ring.isFinding || backups.isSaving }

    var body: some View {
        Section {
            if let name = backups.folderName {
                ValueRow(PhoneBackupWording.folderLabel, value: name)
                    .id("backups")
                ValueRow(PhoneBackupWording.lastBackupLabel,
                         value: PhoneBackupWording.lastBackup(backups.lastBackupAt, now: Date()))
                    .task {
                        // An upload can end, or fail, while the person looks at it.
                        while !Task.isCancelled {
                            backups.checkUpload()
                            try? await Task.sleep(for: .seconds(10))
                        }
                    }
                problemRow
                uploadRow
                keptRow
                savingRow
                Button {
                    Self.backUp(ring)
                } label: {
                    Label(PhoneBackupWording.backUpNow, systemImage: "square.and.arrow.up")
                }
                .disabled(busy || !ring.phoneHasData || !StoreAvailability.canBackUp(ring.syncProblem))
                Toggle(PhoneBackupWording.daily, isOn: Binding(get: { backups.daily }, set: { backups.setDaily($0) }))
                    .tint(Status.good)
                    .settingNote(PhoneBackupWording.dailyNote)
                    .disabled(backups.isSaving)
                codeRows
                chooseButton(PhoneBackupWording.chooseAnother, symbol: "folder")
                restoreButton
                restoreStatusRows
                Button {
                    confirmingStop = true
                } label: {
                    Label(PhoneBackupWording.stop, systemImage: "xmark.circle")
                }
                .disabled(backups.isSaving)
                .alert(PhoneBackupWording.stopTitle, isPresented: $confirmingStop) {
                    Button(PhoneBackupWording.stopConfirm, role: .destructive) { backups.stop() }
                    Button(PhoneBackupWording.stopCancel, role: .cancel) {}
                } message: {
                    Text(PhoneBackupWording.stopMessage)
                }
            } else {
                chooseButton(PhoneBackupWording.chooseFolder, symbol: "folder.badge.plus")
                    .id("backups")
                restoreButton
                restoreStatusRows
                savingRow
                problemRow
                if backups.codeKeyID != nil { codeRows }
            }
        } header: {
            Text(PhoneBackupWording.sectionHeader).foregroundStyle(Ink.secondary)
        } footer: {
            Text(!backups.hasFolder ? PhoneBackupWording.footerOff
                 : backups.daily ? PhoneBackupWording.footerOnDaily : PhoneBackupWording.footerOn)
                .foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }

    /// The person's tap on Back up now, or on the last button of a recovery code that the last copy doesn't open with.
    static func backUp(_ ring: RingSyncModel) { ring.backUpNow() }

    /// A recovery code was saved, or its key brought back. A copy that it doesn't open would be the only one there.
    static func codeSaved(_ ring: RingSyncModel) {
        let backups = ring.backups
        if backups.hasFolder, let id = backups.codeKeyID, !backups.lastCopyOpens(with: id) { backUp(ring) }
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label {
            Text(text).font(.footnote).foregroundStyle(Ink.secondary)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Ink.secondary)
        }
    }

    /// The recovery code: to save it, to see it again, or what to do when its key is gone.
    @ViewBuilder private var codeRows: some View {
        if let id = backups.codeKeyID {
            if backups.codeKeyMissing {
                note(RecoveryCodeWording.keyMissing, symbol: "exclamationmark.triangle")
                codeButton(RecoveryCodeWording.type, .type)
                codeButton(RecoveryCodeWording.makeNew, .new)
            } else {
                if !backups.lastCopyOpens(with: id) { note(RecoveryCodeWording.copyMissing, symbol: "exclamationmark.triangle") }
                codeButton(RecoveryCodeWording.show, .show)
            }
        } else {
            note(RecoveryCodeWording.notSaved, symbol: "exclamationmark.triangle")
            codeButton(RecoveryCodeWording.save, .save)
        }
    }

    private func codeButton(_ title: String, _ purpose: RecoveryCodeModel.Purpose) -> some View {
        Button {
            sheet = .code(purpose)
        } label: {
            Label(title, systemImage: "key")
        }
        .disabled(backups.isSaving)
    }

    /// "Choose a folder for backups" or "Choose another folder": the alert first, then the picker.
    private func chooseButton(_ title: String, symbol: String) -> some View {
        Button {
            Task {
                databaseBytes = await ring.databaseBytes()
                explaining = true
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(backups.isSaving)
        .alert(PhoneBackupWording.alertTitle, isPresented: $explaining) {
            Button(PhoneBackupWording.alertChoose) { choosing = true }
            Button(PhoneBackupWording.alertCancel, role: .cancel) {}
        } message: {
            Text(PhoneBackupWording.alertMessage(databaseBytes: databaseBytes, daily: backups.dailyOnceChosen))
        }
    }

    @ViewBuilder private var problemRow: some View {
        if let problem = backups.problem { note(problem, symbol: "exclamationmark.triangle") }
        if let folder = backups.earlierFolder {
            Button {
                sheet = .restore(folder)
            } label: {
                Label(RestoreWording.fromThisFolder, systemImage: "arrow.counterclockwise")
            }
            .disabled(busy)
        }
    }

    /// The last copy is only on this phone so far.
    @ViewBuilder private var uploadRow: some View {
        if let notice = backups.uploadNotice { note(notice, symbol: "icloud.and.arrow.up") }
    }

    /// Today's earlier copy was kept beside the new one. Nothing went wrong, so it has no warning symbol.
    @ViewBuilder private var keptRow: some View {
        if let notice = backups.keptNotice { note(notice, symbol: "info.circle") }
    }

    @ViewBuilder private var savingRow: some View {
        if backups.isSaving {
            HStack(spacing: Space.s) {
                ProgressView()
                Text(PhoneBackupWording.saving).foregroundStyle(Ink.secondary)
            }
        }
    }

    private var restoreButton: some View {
        Button {
            sheet = .restore(nil)
        } label: {
            Label(PhoneBackupRestoreWording.buttonTitle, systemImage: "arrow.counterclockwise")
        }
        .disabled(busy)
    }

    @ViewBuilder private var restoreStatusRows: some View {
        if ring.isImporting {
            HStack(spacing: Space.s) {
                ProgressView()
                Text(PhoneBackupRestoreWording.restoring).foregroundStyle(Ink.secondary)
            }
        } else if let summary = ring.restoreSummary {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.title).font(.footnote).foregroundStyle(Ink.secondary)
                ForEach(summary.lines, id: \.self) { line in
                    Text(line).font(.footnote).foregroundStyle(Ink.secondary)
                }
            }
        }
    }
}

/// The quiet line on Today when the last backup is long ago (`PhoneBackupPolicy.overdue`). It goes with the next backup.
struct OverdueBackupNote: View {
    @ObservedObject var backups: PhoneBackupModel

    var body: some View {
        if let line = backups.overdueLine(now: Date()) {
            Label(line, systemImage: "externaldrive")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .accessibilityElement(children: .combine)
        }
    }
}

/// What the Settings page opens over Your backups.
enum BackupSheet: Identifiable {
    case code(RecoveryCodeModel.Purpose)
    /// With the folder that Your backups refused as an earlier install's, or none.
    case restore(PickedBackupFolder?)

    var id: String {
        switch self {
        case .code(let purpose): return "code-\(purpose)"
        case .restore: return "restore"
        }
    }
}

/// On the page, not on a row: the rows change while a sheet is open.
struct BackupSheets: ViewModifier {
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var backups: PhoneBackupModel
    @Binding var sheet: BackupSheet?

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .code(let purpose):
                    RecoveryCodeSheet(purpose: purpose) { BackupSection.codeSaved(ring) }
                case .restore(let folder):
                    RestoreView(place: .settings, folder: folder)
                }
            }
            .modifier(CodeOffer(backups: backups, ready: sheet == nil) { sheet = .code(.first) })
    }
}

/// Opens the recovery code by itself, once, when the first copy in a folder is saved (`PhoneBackupModel.offersCode`) and the
/// page is `ready` for it. A page that goes away before that leaves it to the next one.
struct CodeOffer: ViewModifier {
    @ObservedObject var backups: PhoneBackupModel
    let ready: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        content.task(id: backups.offersCode && ready) {
            guard backups.offersCode, ready else { return }
            // The folder picker, or the sheet before this one, is still closing, and two of them can't be on the way at once.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, backups.offersCode else { return }
            backups.codeWasOffered()
            open()
        }
    }
}
