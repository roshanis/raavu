import RingDiaryCore
import SwiftUI

/// Ring tab > Settings > Your backups: off, one button that first explains what happens (with the copy's size), then
/// opens the folder picker; on, the folder, the last backup, a problem line when there is one, Back up now,
/// Choose another folder and Stop backups. Every text is in `PhoneBackupWording`. No status colour: a
/// problem is plain text with a small symbol. The folder picker itself is the page's one
/// `.fileImporter` (`SettingsPage`), opened through `choosing`.
struct BackupSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var backups: PhoneBackupModel
    /// Opens the Settings page's folder picker for this section.
    @Binding var choosing: Bool
    /// Opens the Settings page's file picker to restore from an existing phone backup.
    @Binding var restoring: Bool
    @State private var explaining = false
    @State private var confirmingRestore = false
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
                problemRow
                uploadRow
                keptRow
                savingRow
                Button {
                    ring.backUpNow()
                } label: {
                    Label(PhoneBackupWording.backUpNow, systemImage: "square.and.arrow.up")
                }
                .disabled(busy || !ring.phoneHasData || !StoreAvailability.canBackUp(ring.syncProblem))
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
            }
        } header: {
            Text(PhoneBackupWording.sectionHeader).foregroundStyle(Ink.secondary)
        } footer: {
            Text(backups.hasFolder ? PhoneBackupWording.footerOn : PhoneBackupWording.footerOff)
                .foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
        .onAppear { backups.checkUpload() }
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
            Text(PhoneBackupWording.alertMessage(databaseBytes: databaseBytes))
        }
    }

    @ViewBuilder private var problemRow: some View {
        if let problem = backups.problem {
            Label {
                Text(problem).font(.footnote).foregroundStyle(Ink.secondary)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.secondary)
            }
        }
    }

    /// The last copy has not reached iCloud yet (an upload error is set); same style as a problem line.
    @ViewBuilder private var uploadRow: some View {
        if let notice = backups.uploadNotice {
            Label {
                Text(notice).font(.footnote).foregroundStyle(Ink.secondary)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.secondary)
            }
        }
    }

    /// Today's earlier copy was kept beside the new one. Nothing went wrong, so it has no warning symbol.
    @ViewBuilder private var keptRow: some View {
        if let notice = backups.keptNotice {
            Label {
                Text(notice).font(.footnote).foregroundStyle(Ink.secondary)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(Ink.secondary)
            }
        }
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
            confirmingRestore = true
        } label: {
            Label(PhoneBackupRestoreWording.buttonTitle, systemImage: "arrow.counterclockwise")
        }
        .disabled(busy)
        .alert(PhoneBackupRestoreWording.confirmTitle, isPresented: $confirmingRestore) {
            Button(PhoneBackupRestoreWording.confirmChoose) { restoring = true }
            Button(PhoneBackupRestoreWording.confirmCancel, role: .cancel) {}
        } message: {
            Text(PhoneBackupRestoreWording.confirmMessage)
        }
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
