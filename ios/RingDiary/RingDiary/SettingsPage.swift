import RingDiaryCore
import RingKit
import SwiftUI
import UniformTypeIdentifiers

/// Opens the Settings page: the same gear in the same corner of Today, Trends and the Ring tab. On Today without its word,
/// because the day and Ask Raavu stand in that bar too; VoiceOver says "Settings" on all three.
struct SettingsButton: View {
    var showsTitle = true
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            let label = Label(SettingsLayout.title, systemImage: "gearshape")
            if showsTitle { label.labelStyle(.titleAndIcon) } else { label.labelStyle(.iconOnly) }
        }
    }
}

/// The Settings page, opened by that gear on any tab: everything that is not the ring itself,
/// in the order of `SettingsLayout.Part`. Moved here from the Ring tab in 0.6.0 with the same actions.
struct SettingsPage: View {
    /// Sample mode's screens that show this page or something on it.
    static let demoScreens: Set<String> = ["settings", "settings-display", "ring-backups", "ring-delete",
                                           "settings-help", "settings-about", "features",
                                           "doctor-report"]

    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    /// The folder picker is open for Your backups.
    @State var pickingBackups = false
    /// The file picker is open for Ring tab > Settings > Your backups > Restore from a backup.
    @State var pickingRestoreFile = false
    /// Whether the open picker is for one backup file to restore from, not for a folder. Kept apart from the two flags
    /// above, which the picker's own dismissal clears (possibly before its completion runs).
    @State var pickerIsForRestore = false
    /// Sample mode only: opens the Delete all my data page for a screenshot.
    @State private var demoDelete = false
    /// Sample mode only: opens What Raavu can do.
    @State private var demoFeatures = false
    @Environment(\.units) private var unitSystem
    @AppStorage(UnitSystem.storageKey) private var pickedUnits: String?
    @AppStorage(DisplayPreferences.compactDashboardKey) private var compactDashboard = false
    @AppStorage(CardFolding.enabledKey) private var foldCards = true
    @AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false
    @AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false
    @AppStorage(AmbientLook.key) private var lookRaw = AmbientLook.defaultLook.rawValue
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @AppStorage(DisplayPreferences.hideCaloriesKey) private var hideCalories = false
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false

    var body: some View {
        ScrollViewReader { proxy in
            List {
                MorningsSection()

                NotificationsSection()

                DreamSection()

                Section {
                    // The units in use, so one row is always picked; written only when the person picks.
                    Picker("Units", selection: Binding(get: { unitSystem.rawValue },
                                                       set: { pickedUnits = $0 })) {
                        ForEach(UnitSystem.allCases, id: \.rawValue) { unit in
                            Text(unit.label).tag(unit.rawValue)
                        }
                    }
                    .id("display")
                    Picker(AmbientLook.pickerTitle, selection: $lookRaw) {
                        ForEach(AmbientLook.Look.allCases, id: \.rawValue) { look in
                            Text(look.label).tag(look.rawValue)
                        }
                    }
                    .settingNote(AmbientLook.pickerNote)
                    Toggle("Compact dashboard", isOn: $compactDashboard)
                        .tint(Status.good)
                    Toggle("Fold cards on Today", isOn: $foldCards)
                        .tint(Status.good)
                    Toggle(TodayMoment.switchTitle, isOn: $sameOrderAllDay)
                        .tint(Status.good)
                        .settingNote(TodayMoment.switchNote)
                    Toggle(CheckInFirst.switchTitle, isOn: $checkInFirst)
                        .tint(Status.good)
                        .settingNote(CheckInFirst.switchNote)
                    Toggle("Hide stress", isOn: $hideStress)
                        .tint(Status.good)
                    Toggle("Hide calorie estimates", isOn: $hideCalories)
                        .tint(Status.good)
                    Toggle("Privacy mode", isOn: $privacyMode)
                        .tint(Status.good)
                        .onChange(of: privacyMode) { _, _ in ring.privacyModeChanged() }
                        .settingNote(SettingsLayout.privacyNote)
                    AppLockRow()
                    if ring.widgetMayShowOldScores {
                        Label(WidgetWrite.oldScoresWarning, systemImage: "exclamationmark.triangle")
                            .font(DashFont.body)
                            .foregroundStyle(Status.fairInk)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Warning. " + WidgetWrite.oldScoresWarning)
                    }
                } header: {
                    Text("Display").foregroundStyle(Ink.secondary)
                } footer: {
                    Text(SettingsLayout.displayFooter)
                        .foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)

                HealthSection()

                AllDaysSection()

                DoctorReportSection()

                BackupSection(backups: ring.backups, choosing: $pickingBackups, restoring: $pickingRestoreFile)

                HelpSection()

                DeleteAllSection()

                Section {
                    ReleaseRows()
                    NavigationLink(FeatureTour.title) { FeatureListPage() }
                    AddressLink(title: HelpWording.privacyTitle, address: HelpWording.privacy, symbol: "hand.raised", url: HelpWording.privacyLink)
                    AddressLink(title: HelpWording.termsTitle, address: HelpWording.terms, symbol: "doc.plaintext", url: HelpWording.termsLink)
                    if let line = AppExpiry.message(AppExpiry.status(expiration: model.appExpiryDate)) {
                        Label {
                            Text(line)
                        } icon: {
                            Image(systemName: "clock").foregroundStyle(Ink.secondary)
                        }
                    }
                    ForEach(SettingsLayout.about, id: \.self) { paragraph in
                        Text(paragraph)
                    }
                } header: {
                    Text("About").foregroundStyle(Ink.secondary)
                }
                .font(DashFont.body)
                .listRowBackground(Surface.card)
            }
            .groupedPage()
            .task {
                // Sample mode only: scroll to what the screenshot shows.
                guard model.isDemo, let screen = model.demoScreen else { return }
                try? await Task.sleep(for: .milliseconds(800))
                switch screen {
                case "settings-display": proxy.scrollTo("display", anchor: .top)
                case "settings-help": proxy.scrollTo("help", anchor: .top)
                case "settings-about": proxy.scrollTo("about", anchor: .top)
                case "ring-backups": proxy.scrollTo("backups", anchor: .top)
                case "doctor-report": proxy.scrollTo("doctor", anchor: .top)
                case "ring-delete": demoDelete = true
                case "features": demoFeatures = true
                default: break
                }
            }
        }
        .navigationDestination(isPresented: $demoDelete) { DeleteAllPage() }
        .navigationDestination(isPresented: $demoFeatures) { FeatureListPage() }
        .navigationTitle(SettingsLayout.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Surface.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // One picker for the page (this phone's backups folder, or one backup file to restore from), so two
        // pickers never compete in one view.
        .fileImporter(isPresented: Binding(get: { pickingBackups || pickingRestoreFile },
                                           set: { if !$0 { pickingBackups = false; pickingRestoreFile = false } }),
                      allowedContentTypes: pickingRestoreFile ? [.data] : [.folder]) { result in
            pickingBackups = false
            pickingRestoreFile = false
            guard case .success(let url) = result else { return }
            if pickerIsForRestore {
                ring.restorePhoneBackup(from: url)
            } else {
                ring.chooseBackupFolder(url)
            }
        }
        .onChange(of: pickingBackups) { _, open in
            if open { pickerIsForRestore = false }
        }
        .onChange(of: pickingRestoreFile) { _, open in
            if open { pickerIsForRestore = true }
        }
    }
}

/// When you get up and how much sleep you need: what the morning's sync and Sleep debt go by.
struct MorningsSection: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        Section {
            Picker("Wake-up time", selection: Binding(get: { ring.wakeMinute }, set: { ring.setWakeMinute($0) })) {
                ForEach(AutoSyncPolicy.wakeChoices, id: \.self) { minute in
                    Text(AutoSyncPolicy.clock(minute)).monospacedDigit().tag(minute)
                }
            }
            .tint(Ink.secondary)
            .settingNote(SettingsLayout.wakeNote(wakeMinute: ring.wakeMinute))
            Picker(SleepBalanceWording.ownNeedTitle,
                   selection: Binding(get: { ring.ownSleepNeed ?? 0 },
                                      set: { ring.setOwnSleepNeed($0 == 0 ? nil : $0) })) {
                Text(SleepBalanceWording.automatic).tag(0)
                ForEach(SleepBalance.ownNeedChoices, id: \.self) { minute in
                    Text(SleepBalanceWording.needChoice(minute)).monospacedDigit().tag(minute)
                }
            }
            .tint(Ink.secondary)
            .settingNote(SleepBalanceWording.ownNeedFooter)
        } header: {
            Text("Mornings").foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }
}

/// The four optional notifications, each off until turned on, and what to do when iOS doesn't allow them.
struct NotificationsSection: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        Section {
            Toggle("Morning reminder", isOn: Binding(get: { ring.remindersOn }, set: { ring.setReminders($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
                .settingNote(SettingsLayout.reminderNote(wakeMinute: ring.wakeMinute))
            Toggle("Weekly summary", isOn: Binding(get: { ring.weekReminderOn }, set: { ring.setWeekReminder($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
                .settingNote(WeekReminder.footer(wakeMinute: ring.wakeMinute))
            Toggle(DriftNotice.switchLabel, isOn: Binding(get: { ring.driftNoticeOn }, set: { ring.setDriftNotice($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
                .settingNote(DriftNotice.footer)
            Toggle(ChargeNotice.switchLabel, isOn: Binding(get: { ring.chargeNoticeOn }, set: { ring.setChargeNotice($0) }))
                .tint(Status.good)
                .disabled(!ring.hasRing)
                .settingNote(ChargeNotice.footer)
            if let problem = ring.notificationProblem {
                Label {
                    Text(problem).foregroundStyle(Status.fairInk)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
                }
            }
        } header: {
            Text("Notifications").foregroundStyle(Ink.secondary)
        } footer: {
            if !ring.hasRing { Text(SettingsLayout.notificationsNeedARing).foregroundStyle(Ink.secondary) }
        }
        .listRowBackground(Surface.card)
    }
}

extension View {
    /// A setting's row with one short note under it, in the row itself, so the words sit beside the switch
    /// they are about.
    func settingNote(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            self
            Text(note)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The look the Ring tab's list and the Settings page share.
    func groupedPage() -> some View {
        self
            // Every symbol in the settings rows in one 28pt column, so the words line up.
            .labelStyle(RowIconLabelStyle())
            // The same 16pt sides and 20pt between cards as Today and Trends, so the card edges don't
            // jump between tabs.
            .contentMargins(.horizontal, Space.l, for: .scrollContent)
            // The same room under the last card as on Today and Trends, so the floating tab bar never
            // sits on its last lines.
            .contentMargins(.bottom, Space.xxl + Space.xl, for: .scrollContent)
            .listSectionSpacing(Space.xl)
            .scrollContentBackground(.hidden)
            .background(Surface.page)
    }
}
