import RingDiaryCore
import RingKit
import RingSync
import SwiftUI

/// A ring in the list, by name: on the Ring tab and in the first setup.
struct RingCandidateLabel: View {
    @EnvironmentObject var ring: RingSyncModel
    let candidate: RingCandidate

    var body: some View {
        // The notes stand in the label's title, so they begin under the name and not under the symbol.
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(RingWording.candidateName(candidate.name)).foregroundStyle(color)
                if let line = RingWording.candidateNote(paired: candidate.pairedToThisPhone, chosen: ring.isChosenRing(candidate)) { note(line) }
                if ring.mustBeAlone(candidate) { note(FirstSetup.looksTheSame) }
                if let line = FirstSetup.modelNote(candidate.name) { note(line) }
            }
        } icon: {
            Image(systemName: "circle.circle").foregroundStyle(color)
        }
    }

    private var color: Color { ring.mustBeAlone(candidate) ? Ink.secondary : Ink.primary }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Ink.secondary)
    }
}

/// The question before a ring that may not be the one chosen before is tried ("Use this ring?"): on the Ring tab, and in
/// the first setup after "Choose another ring".
private struct AnotherRingQuestion: ViewModifier {
    @EnvironmentObject var ring: RingSyncModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(RingWording.confirmOtherRingTitle,
                                isPresented: Binding(get: { ring.confirming != nil },
                                                     set: { if !$0 { ring.cancelChoosing() } }),
                                titleVisibility: .visible, presenting: ring.confirming) { candidate in
                Button(RingWording.useThisRing) { ring.choose(candidate, confirmed: true) }
                Button("Cancel", role: .cancel) { ring.cancelChoosing() }
            } message: { _ in
                Text(RingWording.confirmOtherRing)
            }
    }
}

extension View {
    func asksBeforeAnotherRing() -> some View { modifier(AnotherRingQuestion()) }
}

/// The Ring tab's section for the ring itself: choosing it (Choose my ring), Ring nearby and what it records.
/// Rings are listed by name only; a
/// ring iOS has paired to this phone is marked "Paired to this iPhone", which is normal. Once a ring is chosen,
/// each row says whether it is that ring; one that may not be is asked about first. Only the
/// views changed in the design pass: every button calls the same RingSyncModel action as before.
struct RingSettingsSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @State var showDetails = false
    @State var showLoggingPrefs = false
    @State var confirmLogging = false

    var body: some View {
        Section {
            if let name = ring.ringName {
                ValueRow("Your ring", value: name)
                    .id("ring")
                if ring.pairedToThisPhone {
                    Label {
                        // Plain ink, not grey: it is a status (the green check says so), not a disabled row.
                        Text(RingWording.pairedToThisPhone).foregroundStyle(Ink.primary)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.good)
                    }
                }
            } else {
                Text("No ring chosen yet.")
                    .foregroundStyle(Ink.secondary)
                    .id("ring")
            }
            Button {
                ring.findRing()
            } label: {
                Label(ring.ringName == nil ? "Choose my ring" : "Choose my ring again",
                      systemImage: "dot.radiowaves.left.and.right")
            }
            // Also while Ring nearby still holds the link (up to about 5 s after leaving it): the search would
            // not start then, and a tap that does nothing must not look possible.
            .disabled(ring.isFinding || ring.isSyncing || ring.exclusiveLinkUse)
            .asksBeforeAnotherRing()
            if ring.ringName != nil {
                // Ring nearby: whether this iPhone is connected to the ring now, and closer or further.
                NavigationLink {
                    RingNearbyPage()
                } label: {
                    Label(NearbyWording.entry, systemImage: "wave.3.right")
                }
            }
            if ring.isFinding {
                HStack(spacing: Space.s) {
                    ProgressView()
                    if let tapped = ring.connectingTo {
                        Text(RingWording.connecting(to: tapped.name)).foregroundStyle(Ink.secondary)
                    } else {
                        Text("Looking for rings…").foregroundStyle(Ink.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            // Above the first ring, so it is read before one can be tapped, by eye and with VoiceOver.
            if !ring.candidates.isEmpty && ring.connectingTo == nil {
                Text(RingWording.tapYourRing(ring.loggingPrefs))
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                if ring.candidates.contains(where: { ring.mustBeAlone($0) }) {
                    Text(FirstSetup.sameNamesNote)
                        .font(.footnote)
                        .foregroundStyle(Ink.primary)
                }
            }
            ForEach(ring.candidates) { candidate in
                Button {
                    ring.choose(candidate)
                } label: {
                    RingCandidateLabel(candidate: candidate)
                }
                .disabled(ring.isFinding || ring.isSyncing || ring.exclusiveLinkUse || ring.mustBeAlone(candidate))
            }
            if let message = ring.choiceMessage {
                Label {
                    Text(message).foregroundStyle(Status.fairInk)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
                }
            }
            if ring.searched && ring.candidates.isEmpty {
                Text(RingWording.nothingFound)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
            if RingWording.showsSyncProblem(ring.syncProblem, finding: ring.isFinding, searched: ring.searched),
               let problem = ring.syncProblemText {
                Label {
                    Text(problem).foregroundStyle(Status.fairInk)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
                }
            }
            if let message = ring.message {
                Label {
                    Text(message).foregroundStyle(Status.fairInk)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
                }
            }
            if ring.hasRing {
                // What the ring records between syncs. A new ring often comes with heart rate off.
                VStack(alignment: .leading, spacing: 2) {
                    Text("Overnight logging").foregroundStyle(Ink.primary)
                    // While the stored file is from a newer version no sync can run: no "Sync now" hint.
                    Text(ring.loggingSummary
                         ?? (ring.syncProblem == .dataFromNewerVersion ? "Not read yet." : "Not read yet. Sync now to see it."))
                        .font(.footnote)
                        .foregroundStyle(ring.loggingIsOn == false ? Status.fairInk : Ink.secondary)
                }
                .accessibilityElement(children: .combine)
                if ring.loggingIsOn != true {
                    Button {
                        confirmLogging = true
                    } label: {
                        Label(ring.loggingPrefs == .standard ? "Turn on overnight logging" : "Apply logging settings to ring",
                              systemImage: "waveform.path.ecg")
                    }
                    .disabled(ring.isFinding || ring.isSyncing || ring.syncProblem == .dataFromNewerVersion)
                    .confirmationDialog("Update ring logging settings?", isPresented: $confirmLogging,
                                        titleVisibility: .visible) {
                        Button("Apply") { ring.turnOnLogging() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(ring.loggingPrefs.confirmationMessage)
                    }
                }
                DisclosureGroup("Sensor logging settings", isExpanded: $showLoggingPrefs) {
                    Picker("Heart rate interval", selection: Binding(
                        get: { ring.loggingPrefs.hrIntervalMinutes },
                        set: { minutes in
                            var next = ring.loggingPrefs
                            next.hrIntervalMinutes = minutes
                            ring.setLoggingPreferences(next)
                        }
                    )) {
                        ForEach(RingLoggingPreferences.hrIntervalChoices, id: \.self) { minutes in
                            Text(RingLoggingPreferences.intervalShortLabel(minutes)).tag(minutes)
                        }
                    }
                    .tint(Ink.secondary)
                    Text(RingLoggingPreferences.intervalDescription(ring.loggingPrefs.hrIntervalMinutes))
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                    Toggle("Blood oxygen (SpO2)", isOn: Binding(
                        get: { ring.loggingPrefs.spo2Enabled },
                        set: { on in
                            var next = ring.loggingPrefs
                            next.spo2Enabled = on
                            ring.setLoggingPreferences(next)
                        }
                    ))
                    .tint(Status.good)
                    Toggle("Daytime stress", isOn: Binding(
                        get: { ring.loggingPrefs.stressEnabled },
                        set: { on in
                            var next = ring.loggingPrefs
                            next.stressEnabled = on
                            ring.setLoggingPreferences(next)
                        }
                    ))
                    .tint(Status.good)
                    Text("HRV and skin temperature stay on for overnight Readiness. Changes are written to the ring and verified by read-back when you tap Apply or at the next full sync.")
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
                .tint(Ink.secondary)
            }
            DisclosureGroup("Last sync details", isExpanded: $showDetails) {
                ValueRow("Readings received", value: ring.lastSync.flatMap { Wording.steps($0.rows) } ?? "–")
            }
            .tint(Ink.secondary)
        } header: {
            Text("Ring").foregroundStyle(Ink.secondary)
        } footer: {
            Text("Raavu syncs with the ring paired to this iPhone. Steps-only syncs skip the clock and logging settings. Other syncs check the settings and can restore your choices during that sync or a later one. After reading the history, Raavu can send the ring the local time, usually once a day, and again if travel or daylight saving changes it, or after an update or an interrupted sync.")
                .foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }
}

/// Import history from your Mac: the button, its progress and what it added (the counts behind
/// "Details").
struct MacImportRows: View {
    @EnvironmentObject var ring: RingSyncModel
    @EnvironmentObject var model: SummaryModel
    @State var showCounts = false

    var body: some View {
        Button {
            ring.importFromMac { model.folderWasFound($0) }
        } label: {
            Label("Import history from your Mac", systemImage: "square.and.arrow.down")
        }
        .disabled(ring.isImporting || ring.isSyncing)
        .id("mac")
        if ring.isImporting {
            HStack(spacing: Space.s) {
                ProgressView()
                Text("Copying and importing the newest backup…").foregroundStyle(Ink.secondary)
            }
        }
        if let summary = ring.importSummary {
            // A result, not a button: quiet, with a check.
            Label(summary.title, systemImage: "checkmark.circle")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
            if !summary.lines.isEmpty {
                DisclosureGroup("What was imported", isExpanded: $showCounts) {
                    ForEach(summary.lines, id: \.self) { line in
                        Text(line)
                            .font(.footnote)
                            .foregroundStyle(Ink.secondary)
                    }
                }
                .tint(Ink.secondary)
            }
        }
    }
}
