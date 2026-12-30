import RingDiaryCore
import RingKit
import SwiftUI

/// The recovery code's sheet over Settings (`RecoveryCodeModel`), laid out like the setup's pages.
struct RecoveryCodeSheet: View {
    /// The code is saved, or its key is back.
    let onDone: () -> Void
    @StateObject private var model: RecoveryCodeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var typed = ""

    init(purpose: RecoveryCodeModel.Purpose, onDone: @escaping () -> Void) {
        self.onDone = onDone
        _model = StateObject(wrappedValue: RecoveryCodeModel(purpose: purpose))
    }

    var body: some View {
        SetupPage(back: { dismiss() }) {
            SetupTitle(title)
            if let problem = model.problem { SetupProblem(problem) }
            switch model.stage {
            case .loading: ProgressView()
            case .failed: EmptyView()
            case .code(let code): page(of: code)
            case .check(_, let group):
                SetupText(RecoveryCodeWording.check(group: group + 1, of: BackupRecoveryCode.groupCount))
                CodeField(prompt: RecoveryCodeWording.field, text: $typed)
            case .typing:
                CodeField(prompt: RecoveryCodeWording.codeField, text: $typed)
            }
        } buttons: {
            buttons
        }
        .task { await model.load() }
        .onChange(of: model.isDone) { _, isDone in
            guard isDone else { return }
            onDone()
            dismiss()
        }
    }

    private var title: String {
        switch (model.stage, model.purpose) {
        case (.check, _): return RecoveryCodeWording.checkTitle
        case (_, .type): return RecoveryCodeWording.type
        case (_, .show): return RecoveryCodeWording.row
        default: return RecoveryCodeWording.title
        }
    }

    @ViewBuilder private func page(of code: BackupRecoveryCode) -> some View {
        SetupText(RecoveryCodeWording.what)
        // iOS keeps a picture of the page for the app switcher: without the code.
        CodeGroups(groups: scenePhase == .active ? code.groups : code.groups.map { _ in "····" })
        Button {
            model.copy(code)
        } label: {
            Label(model.copied ? RecoveryCodeWording.copied : RecoveryCodeWording.copy, systemImage: "doc.on.doc")
        }
        .frame(minHeight: 44)
        SetupText(RecoveryCodeWording.care)
        if model.leavesCopies(code) { SetupNote(RecoveryCodeWording.earlierCopies) }
    }

    @ViewBuilder private var buttons: some View {
        switch model.stage {
        case .loading: EmptyView()
        case .failed: SetupMainButton(RecoveryCodeWording.done) { dismiss() }
        case .code(let code):
            if model.purpose == .show {
                SetupMainButton(RecoveryCodeWording.done) { dismiss() }
            } else {
                SetupMainButton(RecoveryCodeWording.saved) {
                    typed = ""
                    model.startCheck(code)
                }
                SetupSecondButton(RecoveryCodeWording.notNow) { dismiss() }
            }
        case .check(let code, let group):
            SetupMainButton(RecoveryCodeWording.checkButton) { model.check(typed, code, group: group) }
                .disabled(typed.isEmpty)
            SetupSecondButton(RecoveryCodeWording.again) { model.showAgain(code) }
        case .typing:
            SetupMainButton(RecoveryCodeWording.checkButton) { model.bringKeyBack(typed) }
                .disabled(typed.isEmpty)
        }
    }
}

/// The code in its seven groups, numbered for the check. VoiceOver reads each sign.
private struct CodeGroups: View {
    let groups: [String]
    @ScaledMetric(relativeTo: .title3) private var width: CGFloat = 84

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), alignment: .leading)], alignment: .leading, spacing: Space.l) {
            ForEach(Array(groups.enumerated()), id: \.offset) { at, group in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(at + 1)").font(.caption).foregroundStyle(Ink.secondary)
                    Text(group)
                        .font(.title3.monospaced().weight(.semibold))
                        .foregroundStyle(Ink.primary)
                        .speechSpellsOutCharacters()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .privacySensitive()
        .dashCard()
    }
}
