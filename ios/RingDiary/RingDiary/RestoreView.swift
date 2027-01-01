import RingDiaryCore
import RingKit
import SwiftUI
import UniformTypeIdentifiers

/// "I've used Raavu before" in the first setup, and "Restore from a backup" in Settings: `RestoreModel`'s pages, laid out like
/// the setup's.
struct RestoreView: View {
    enum Place { case setup, settings }

    let place: Place
    @StateObject private var model: RestoreModel
    @EnvironmentObject private var ring: RingSyncModel
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    /// The picker is open for one file, not for a folder.
    @State private var picksFile = false
    @State private var typed = ""
    @State private var showsCode = false

    init(place: Place, folder: PickedBackupFolder? = nil) {
        self.place = place
        _model = StateObject(wrappedValue: RestoreModel(folder: folder))
    }

    var body: some View {
        SetupPage(back: model.stage == .done || !model.canLeave ? nil : { back() }) {
            SetupTitle(title)
            if let problem = model.problem { SetupProblem(problem) }
            switch model.stage {
            case .start:
                SetupText(PhoneBackupRestoreWording.confirmMessage)
                if place == .setup { SetupNote(RestoreWording.noBackup) }
                otherCopies
            case .looking:
                SetupWaiting(text: RestoreWording.looking)
            case .code: code
            case .choose: yours
            case .restoring:
                SetupWaiting(text: model.waitingFor)
            case .done: done
            }
        } buttons: {
            buttons
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: picksFile ? [.data] : [.folder]) { result in
            guard case .success(let url) = result else { return }
            if picksFile { model.pickedFile(url) } else { model.pickedFolder(url) }
        }
        .interactiveDismissDisabled(!model.canLeave)
        .modifier(CodeOffer(backups: ring.backups, ready: model.stage == .done) { showsCode = true })
        .sheet(isPresented: $showsCode) { RecoveryCodeSheet(purpose: .first) { BackupSection.codeSaved(ring) } }
        .onAppear { model.lookIntoRefusedFolder() }
        .onChange(of: model.stage) { typed = "" }
        .onDisappear { model.close() }
    }

    private var title: String {
        switch model.stage {
        case .start: return RestoreWording.startTitle
        case .looking: return RestoreWording.lookingTitle
        case .code: return RestoreWording.codeTitle
        case .choose: return RestoreWording.yoursTitle
        case .restoring: return RestoreWording.restoringTitle
        case .done: return RestoreWording.doneTitle
        }
    }

    private func back() {
        if model.stage != .start { model.startAgain() } else if place == .setup { ring.backToQuestion() } else { dismiss() }
    }

    private func pick(file: Bool) {
        picksFile = file
        picking = true
    }

    // MARK: the pages

    @ViewBuilder private var code: some View {
        SetupText(RestoreWording.code)
        CodeField(note: RecoveryCodeWording.codeField, text: $typed)
        SetupNote(RestoreWording.codeWait)
        otherCopies
    }

    @ViewBuilder private var yours: some View {
        if let copy = model.copy {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(RestoreWording.goes(from: copy.look.firstDay.iso, to: copy.look.lastDay.iso, nights: copy.look.nights))
                    .font(DashFont.cardTitle)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let backup = copy.opened?.backup {
                    SetupNote(RestoreWording.saved(on: backup.day.iso, setAside: backup.setAside))
                }
            }
            .dashCard()
        }
        if let line = model.newerLine {
            SetupProblem(line)
            if !model.missingKeys.isEmpty { Button(RecoveryCodeWording.type) { model.typeCode() } }
        }
        SetupText(RestoreWording.yoursNote)
        if model.offersFolder {
            VStack(alignment: .leading, spacing: Space.s) {
                Toggle(RestoreWording.keepFolder, isOn: $model.keepsFolder).tint(Status.good)
                SetupNote(RestoreWording.keepFolderNote(daily: ring.backups.dailyOnceChosen))
            }
            .dashCard()
        }
        otherCopies
    }

    /// The folder's newest copies. An older one can still be picked as a single file.
    @ViewBuilder private var otherCopies: some View {
        if !model.copies.isEmpty {
            Menu(RestoreWording.otherCopy) {
                Section(RestoreWording.otherCopies) {
                    ForEach(model.copies.prefix(30)) { backup in
                        Button(RestoreWording.saved(on: backup.day.iso, setAside: backup.setAside)) { model.open(backup) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var done: some View {
        if let summary = model.summary {
            VStack(alignment: .leading, spacing: Space.s) {
                SetupText(summary.title)
                ForEach(summary.lines, id: \.self) { SetupNote($0) }
            }
            .dashCard()
        }
        if let line = model.folderLine { SetupProblem(line) }
    }

    @ViewBuilder private var buttons: some View {
        switch model.stage {
        case .start:
            SetupMainButton(RestoreWording.chooseFolder) { pick(file: false) }
            if place == .setup { SetupSecondButton(RestoreWording.withoutBackup) { ring.startWithRing() } }
            Button(PhoneBackupRestoreWording.confirmChoose) { pick(file: true) }
                .frame(minHeight: 44)
        case .code:
            SetupMainButton(RestoreWording.open) { model.typed(typed) }
                .disabled(typed.isEmpty)
            SetupSecondButton(RestoreWording.lookAgain) { model.lookAgain() }
            Button(RestoreWording.otherFolder) { pick(file: false) }
                .frame(minHeight: 44)
        case .choose:
            SetupMainButton(RestoreWording.yes) { model.bringBack() }
            SetupSecondButton(RestoreWording.otherFolder) { pick(file: false) }
        case .done:
            if place == .setup {
                SetupMainButton(RestoreWording.setUpRing) { ring.startWithRing() }
            } else {
                SetupMainButton(RestoreWording.done) { dismiss() }
            }
        case .looking, .restoring: EmptyView()
        }
    }
}

/// Where a recovery code, or a part of it, is typed. `note` says how long it is, under the field: there it wraps at large
/// text sizes and stays while the person types.
struct CodeField: View {
    let note: String
    @Binding var text: String
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TextField(RecoveryCodeWording.placeholder, text: $text, axis: .vertical)
                // iOS keeps a picture of the page for the app switcher: without the code.
                .opacity(scenePhase == .active ? 1 : 0)
                .font(.body.monospaced())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .privacySensitive()
                .dashCard()
                .accessibilityHint(note)
            SetupNote(note)
                .accessibilityHidden(true)
        }
    }
}
