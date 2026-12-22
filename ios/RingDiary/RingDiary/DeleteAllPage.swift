import RingDiaryCore
import SwiftUI

/// The Settings page's last row before About: opens the page below.
struct DeleteAllSection: View {
    var body: some View {
        Section {
            NavigationLink {
                DeleteAllPage()
            } label: {
                Label(DeleteAllWording.title, systemImage: "trash")
            }
        }
        .font(DashFont.body)
        .listRowBackground(Surface.card)
    }
}

/// What is deleted, what stays, the choice for Apple Health, and the button with its confirmation
/// (`DeleteAllRun`).
struct DeleteAllPage: View {
    @EnvironmentObject var health: HealthExportModel
    @ObservedObject private var run = DeleteAllRun.shared
    @State private var removeFromHealth = false
    @State private var confirming = false

    var body: some View {
        let offersHealth = health.card().showsRemove
        List {
            Section {
                Text(DeleteAllWording.intro)
            }
            .listRowBackground(Surface.card)
            Section {
                ForEach(DeleteAllWording.stays, id: \.self) { Text($0) }
                if !offersHealth { Text(DeleteAllWording.staysInHealth) }
            } header: {
                Text(DeleteAllWording.staysHeader).foregroundStyle(Ink.secondary)
            }
            .listRowBackground(Surface.card)
            if offersHealth {
                Section {
                    Toggle(DeleteAllWording.healthToggle, isOn: $removeFromHealth)
                        .tint(Status.good)
                        .disabled(run.blocksWork)
                } footer: {
                    Text(DeleteAllWording.healthNote).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)
            }
            Section {
                Button(role: .destructive) {
                    confirming = true
                } label: {
                    HStack(spacing: Space.s) {
                        Text(run.blocksWork ? DeleteAllWording.working : DeleteAllWording.button)
                        if run.blocksWork {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(run.blocksWork)
                .confirmationDialog(DeleteAllWording.confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
                    Button(DeleteAllWording.confirmButton, role: .destructive) {
                        Task { await run.start(removeFromHealth: offersHealth && removeFromHealth) }
                    }
                    Button(DeleteAllWording.cancel, role: .cancel) {}
                } message: {
                    Text(DeleteAllWording.confirmMessage)
                }
                if let message = run.message {
                    Label {
                        Text(message).foregroundStyle(Status.fairInk)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
                    }
                }
            }
            .listRowBackground(Surface.card)
        }
        .font(DashFont.body)
        .scrollContentBackground(.hidden)
        .background(Surface.page)
        .contentMargins(.bottom, Space.xxl + Space.xl, for: .scrollContent)
        .navigationTitle(DeleteAllWording.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(run.blocksWork)
        .onAppear { health.refreshStatuses() }
    }
}

/// The only screen while a deletion runs, is finished, needs an answer, has failed, or waits for the app to be closed.
struct DeleteAllScreen: View {
    @ObservedObject var run: DeleteAllRun
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                switch run.state {
                case .none, .working, .erasing:
                    heading(DeleteAllWording.working)
                    ProgressView()
                case .finishing:
                    heading(DeleteAllWording.finishingTitle)
                    ProgressView()
                case .removingFromHealth:
                    heading(DeleteAllWording.healthRemoving)
                    Text(DeleteAllWording.healthKeepsData)
                    ProgressView()
                case .unknown:
                    heading(DeleteAllWording.unknownTitle)
                    Text(DeleteAllWording.unknownBody)
                    tryAgain(DeleteAllWording.tryAgain)
                case .healthLeft(let left):
                    let couldNotGoOn = left == .couldNotGoOn
                    heading(couldNotGoOn ? DeleteAllWording.couldNotGoOnTitle : DeleteAllWording.healthTitle)
                    Text(DeleteAllWording.healthBody(left))
                    if !couldNotGoOn { Text(DeleteAllWording.healthByHand) }
                    tryAgain(couldNotGoOn ? DeleteAllWording.tryAgain : DeleteAllWording.healthAgain)
                    Button(DeleteAllWording.keepData) { run.keepData() }
                        .buttonStyle(.bordered)
                    if !couldNotGoOn {
                        Button(DeleteAllWording.deleteHere, role: .destructive) { Task { await run.deleteOnPhoneOnly() } }
                            .buttonStyle(.bordered)
                        Text(DeleteAllWording.healthStays).font(DashFont.caption).foregroundStyle(Ink.secondary)
                    }
                    if let message = run.message { Text(message).foregroundStyle(Status.fairInk) }
                case .closeRaavu:
                    heading(DeleteAllWording.doneTitle)
                    Text(DeleteAllWording.doneBody)
                case .failed(let left):
                    heading(DeleteAllWording.failedTitle)
                    Text(DeleteAllWording.failedBody(left))
                    tryAgain(DeleteAllWording.tryAgain)
                }
            }
            .font(DashFont.body)
            .foregroundStyle(Ink.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.xl)
        }
        .background(Surface.page)
        // On screen means the phone is unlocked, so the settings and the keychain can be reached.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active, run.state == .finishing || run.state == .unknown { Task { await run.retry() } }
        }
    }

    private func tryAgain(_ title: String) -> some View {
        Button(title) { Task { await run.retry() } }
            .buttonStyle(.bordered)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(DashFont.cardTitle).accessibilityAddTraits(.isHeader)
    }
}
