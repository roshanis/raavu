import RingDiaryCore
import SwiftUI

/// The Settings page's "Apple Health" card, styled like Mornings: the switch "Send to Apple Health", the status
/// lines, "About steps in Health", and "Remove what Raavu sent to Health" with its confirmation. Where
/// Apple Health is not available it holds only that line, with no switch. Under it comes the switch for an Apple
/// Watch's workouts. What the card shows is worked out by
/// `HealthCard` (RingDiaryCore); every action goes to HealthExportModel.
struct HealthSection: View {
    @EnvironmentObject var health: HealthExportModel
    @State var confirmingRemove = false
    @State var showSteps = false
    @AppStorage(WatchWorkout.settingKey) private var showsWorkouts = false
    /// Apple's sheet about the workouts is open: the switch looks on, and the setting isn't yet.
    @State private var asksForWorkouts = false

    var body: some View {
        let card = health.card()
        Section {
            if card.showsSwitch {
                Toggle(HealthWording.toggle, isOn: Binding(get: { card.switchOn }, set: { health.setSwitch($0) }))
                    .tint(Status.good)
                    .disabled(!card.switchEnabled)
                    .id("health")
                    .sheet(isPresented: $health.showingStepsNote, onDismiss: { health.stepsNoteDismissed() }) {
                        StepsNoteSheet(onContinue: { health.stepsNoteContinued() },
                                       onCancel: { health.stepsNoteCancelled() })
                    }
                if card.switchOn {
                    Toggle("Export sleep", isOn: Binding(get: { health.exportSleep }, set: { health.setExportSleep($0) }))
                        .tint(Status.good)
                        .disabled(!card.switchEnabled)
                    Toggle("Export steps", isOn: Binding(get: { health.exportSteps }, set: { health.setExportSteps($0) }))
                        .tint(Status.good)
                        .disabled(!card.switchEnabled)
                }
            }
            ForEach(card.lines, id: \.text) { line in
                HealthStatusLine(line: line)
            }
            if card.showsAboutSteps {
                DisclosureGroup(HealthWording.aboutStepsLabel, isExpanded: $showSteps) {
                    Text(HealthWording.stepsNoteBody)
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .tint(Ink.secondary)
            }
            if card.showsRemove {
                Button(role: .destructive) {
                    confirmingRemove = true
                } label: {
                    HStack(spacing: Space.s) {
                        Label(HealthWording.removeButton, systemImage: "trash")
                        if card.removing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(!card.removeEnabled)
                .confirmationDialog(HealthWording.removeConfirmTitle, isPresented: $confirmingRemove,
                                    titleVisibility: .visible) {
                    Button(HealthWording.removeConfirmButton, role: .destructive) { health.remove() }
                    Button(HealthWording.removeCancelButton, role: .cancel) {}
                } message: {
                    Text(HealthWording.removeConfirmMessage)
                }
            }
        } header: {
            Text(HealthWording.sectionHeader).foregroundStyle(Ink.secondary)
        } footer: {
            if let footer = card.footer {
                Text(footer).foregroundStyle(Ink.secondary)
            }
        }
        .listRowBackground(Surface.card)
        .onAppear { health.refreshStatuses() }
        if card.showsSwitch { workouts }
    }

    private var workouts: some View {
        Section {
            Toggle(HealthWording.workoutsToggle,
                   isOn: Binding(get: { showsWorkouts || asksForWorkouts }, set: { setWorkouts($0) }))
                .tint(Status.good)
            if showsWorkouts {
                Text(HealthWording.workoutsMissing)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Text(HealthWording.workoutsNote).foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }

    /// On asks Health first: only once Apple's sheet is answered is the setting on, so that nothing is read before. It
    /// stays off when asking fails. A refusal can't be seen (`HealthWording.workoutsMissing`).
    private func setWorkouts(_ on: Bool) {
        guard on, !RingSyncModel.pretendsRings else {
            asksForWorkouts = false
            showsWorkouts = on
            return
        }
        asksForWorkouts = true
        Task {
            let isAnswered = (try? await HealthKitWorkouts.shared.requestPermission()) != nil
            // Switched off again meanwhile, or answered during a deletion: saves nothing.
            if isAnswered, asksForWorkouts, !DeleteAllRun.shared.blocksWork { showsWorkouts = true }
            asksForWorkouts = false
        }
    }
}

/// One status line: quiet, a problem (as the Ring section shows one), work in progress, or a finished action.
struct HealthStatusLine: View {
    let line: HealthCardLine

    var body: some View {
        switch line.tone {
        case .quiet:
            Text(line.text)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
        case .working:
            HStack(spacing: Space.s) {
                ProgressView()
                Text(line.text).foregroundStyle(Ink.secondary)
            }
        case .problem:
            Label {
                Text(line.text).foregroundStyle(Status.fairInk)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
            }
        case .done:
            Label(line.text, systemImage: "checkmark.circle")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
        }
    }
}

/// The note about steps, before Apple's own sheet on the first switch-on: Continue goes on to Apple's sheet,
/// Cancel leaves the switch off. It cannot be swiped away, so one of the two is always chosen.
struct StepsNoteSheet: View {
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(HealthWording.stepsNoteBody)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.l)
            }
            .background(Surface.page)
            .navigationTitle(HealthWording.stepsNoteTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(HealthWording.stepsNoteCancel, action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(HealthWording.stepsNoteContinue, action: onContinue)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }
}
