import RingDiaryCore
import RingKit
import RingSync
import SwiftUI

/// The Ring tab's settings: choosing the ring (Choose my ring), Ring nearby, the wake time, the morning reminder and the Monday notification of
/// the weekly summary. Rings are listed by name only; a
/// ring iOS has paired to this phone is marked "Paired to this iPhone", which is normal, unless it can't
/// be shown to be the ring chosen before: then it is marked so, and choosing it asks first. Only the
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
            .confirmationDialog(RingWording.confirmOtherRingTitle,
                                isPresented: Binding(get: { ring.confirming != nil },
                                                     set: { if !$0 { ring.cancelChoosing() } }),
                                titleVisibility: .visible, presenting: ring.confirming) { candidate in
                Button(RingWording.useThisRing) { ring.choose(candidate, confirmed: true) }
                Button("Cancel", role: .cancel) { ring.cancelChoosing() }
            } message: { _ in
                Text(RingWording.confirmOtherRing)
            }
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
                    Text("Looking for rings…").foregroundStyle(Ink.secondary)
                }
            }
            ForEach(ring.candidates) { candidate in
                Button {
                    ring.choose(candidate)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(RingWording.candidateName(candidate.name), systemImage: "circle.circle")
                            .foregroundStyle(Ink.primary)
                        if candidate.pairedToThisPhone {
                            Text(ring.isNotTheChosenRing(candidate) ? RingWording.pairedNotChosenBefore
                                                                    : RingWording.pairedToThisPhone)
                                .font(.footnote)
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                }
                .disabled(ring.isFinding || ring.isSyncing || ring.exclusiveLinkUse)
            }
            if ring.searched && ring.candidates.isEmpty {
                Text(RingWording.nothingFound)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
            if let problem = ring.syncProblemText {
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
            Text("This phone reads the ring at each sync and, if overnight logging is off, turns it on (heart rate every 30 minutes, plus blood oxygen, stress, HRV and skin temperature estimates), changing no other setting. Once a day, after reading your data, it sets the ring's clock to this phone's time. The ring pairs with this iPhone the way it did with your Mac, and Raavu syncs through that link.")
                .foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)

        Section {
            Picker("Wake-up time", selection: Binding(get: { ring.wakeMinute }, set: { ring.setWakeMinute($0) })) {
                ForEach(AutoSyncPolicy.wakeChoices, id: \.self) { minute in
                    Text(AutoSyncPolicy.clock(minute)).monospacedDigit().tag(minute)
                }
            }
            .tint(Ink.secondary)
            Picker(SleepBalanceWording.ownNeedTitle,
                   selection: Binding(get: { ring.ownSleepNeed ?? 0 },
                                      set: { ring.setOwnSleepNeed($0 == 0 ? nil : $0) })) {
                Text(SleepBalanceWording.automatic).tag(0)
                ForEach(SleepBalance.ownNeedChoices, id: \.self) { minute in
                    Text(SleepBalanceWording.needChoice(minute)).monospacedDigit().tag(minute)
                }
            }
            .tint(Ink.secondary)
            Toggle("Morning reminder", isOn: Binding(get: { ring.remindersOn }, set: { ring.setReminders($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
            Toggle("Weekly summary", isOn: Binding(get: { ring.weekReminderOn }, set: { ring.setWeekReminder($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
            Toggle(DriftNotice.switchLabel, isOn: Binding(get: { ring.driftNoticeOn }, set: { ring.setDriftNotice($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
        } header: {
            Text("Mornings").foregroundStyle(Ink.secondary)
        } footer: {
            Text("The phone reads last night at \(AutoSyncPolicy.clock(ring.wakeMinute)), or sooner if you open the app from \(AutoSyncPolicy.clock(SmartWakeSync.earlyWakeFloorMinute)) on. In case you were still asleep then, it reads the night again later in the day, when you open the app or at the next sync, until the night stops changing (at most \(AutoSyncPolicy.forWake(ring.wakeMinute).maxNightRereads) times, and only before \(AutoSyncPolicy.clock(AutoSyncPolicy.forWake(ring.wakeMinute).nightRereadEndMinute))). The reminder comes at \(AutoSyncPolicy.clock(ring.wakeMinute + 60)) if last night hasn't synced. \(WeekReminder.footer(wakeMinute: ring.wakeMinute)) \(DriftNotice.footer) \(SleepBalanceWording.ownNeedFooter)")
                .foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }
}

/// Import history from your Mac: the button, its progress and what it added (the counts behind
/// "Details").
struct MacImportRows: View {
    @EnvironmentObject var ring: RingSyncModel
    @State var showCounts = false

    var body: some View {
        Button {
            ring.importFromMac()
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
