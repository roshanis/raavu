import RingDiaryCore
import SwiftUI
import UniformTypeIdentifiers

/// The Ring tab: the ring's status and battery at the top, with Sync now; the battery's history; then
/// the ring, the reminder, the Mac's backups, this phone's own backups and About, as a native grouped list
/// on the page colour.
/// Every button calls the same RingSyncModel or SummaryModel action as before the design pass.
struct RingScreen: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var dash: DashboardModel
    @State var picking = false
    /// The folder picker is open for Your backups (this phone's own copies), not for the Mac's folder.
    @State var pickingBackups = false
    /// The file picker is open for Ring tab > Your backups > Restore from a backup.
    @State var pickingRestoreFile = false
    /// Which folder the open picker is for, kept apart from the two flags above, which the picker's own
    /// dismissal clears (possibly before its completion runs).
    @State var pickerIsForBackups = false
    /// The open picker is for one backup file to restore from, not for a folder.
    @State var pickerIsForRestore = false
    @State var scrolled = false
    /// Sample mode only: opens the Delete all my data page for a screenshot.
    @State private var demoDelete = false
    @AppStorage(UnitSystem.storageKey) private var unitSystemRaw = UnitSystem.phoneDefault.rawValue
    @AppStorage(DisplayPreferences.compactDashboardKey) private var compactDashboard = false
    @AppStorage(CardFolding.enabledKey) private var foldCards = true
    @AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false
    @AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false
    @AppStorage(AmbientLook.key) private var lookRaw = AmbientLook.defaultLook.rawValue
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @AppStorage(DisplayPreferences.hideCaloriesKey) private var hideCalories = false
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    // The page's own large title, as on Today and Trends: nothing depends on how the
                    // system draws a large title, which left an empty band at the top of this tab.
                    Section {
                        PageHeader(title: "Ring", subtitle: nil)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    Section {
                        RingStatusHeader(battery: dash.index?.battery)
                    }
                    .listRowBackground(Surface.card)

                    if let battery = dash.index?.battery, !battery.levels.isEmpty || !battery.drain.isEmpty {
                        Section {
                            BatteryHistory(battery: battery)
                                .padding(.vertical, Space.s)
                                .id("battery")
                        } header: {
                            Text("Battery history").foregroundStyle(Ink.secondary)
                        }
                        .listRowBackground(Surface.card)
                    }

                    RingSettingsSection()

                    HealthSection()

                    DoctorReportSection()

#if RING_GESTURE_TEST
                    Section {
                        NavigationLink {
                            GestureTestPage()
                        } label: {
                            Label(GestureTestWording.entry, systemImage: "hand.wave")
                        }
                    } footer: {
                        Text(GestureTestWording.entryFooter).foregroundStyle(Ink.secondary)
                    }
                    .listRowBackground(Surface.card)
#endif

                    // Only on a phone that already chose a Mac folder (before 0.6.0). A new install has no Mac
                    // and never sees this section.
                    if RingTabLayout.parts(hasMacFolder: model.hasFolder).contains(.yourMac) {
                        Section {
                            MacImportRows()
                            ValueRow("Backups folder", value: model.folderName ?? "Not checked yet")
                            Button {
                                picking = true
                            } label: {
                                Label("Choose the folder again", systemImage: "folder")
                            }
                        } header: {
                            Text("Your Mac").foregroundStyle(Ink.secondary)
                        } footer: {
                            Text("Import copies the newest daily backup from your backups folder and adds what this phone doesn't have yet. The backup itself is never changed. Today can also show a summary your Mac saved in this folder before, when this phone has no ring data of its own.")
                                .foregroundStyle(Ink.secondary)
                        }
                        .listRowBackground(Surface.card)
                    }

                    BackupSection(backups: ring.backups, choosing: $pickingBackups, restoring: $pickingRestoreFile)

                    SetupCheckSection()

                    Section {
                        // The units in use, so one row is always picked; written only when the person picks.
                        Picker("Units", selection: Binding(get: { UnitSystem.from(raw: unitSystemRaw).rawValue },
                                                           set: { unitSystemRaw = $0 })) {
                            ForEach(UnitSystem.allCases, id: \.rawValue) { unit in
                                Text(unit.label).tag(unit.rawValue)
                            }
                        }
                        Picker(AmbientLook.pickerTitle, selection: $lookRaw) {
                            ForEach(AmbientLook.Look.allCases, id: \.rawValue) { look in
                                Text(look.label).tag(look.rawValue)
                            }
                        }
                        Toggle("Compact dashboard", isOn: $compactDashboard)
                        Toggle("Fold cards on Today", isOn: $foldCards)
                        Toggle(TodayMoment.switchTitle, isOn: $sameOrderAllDay)
                        Toggle(CheckInFirst.switchTitle, isOn: $checkInFirst)
                        Toggle("Hide stress", isOn: $hideStress)
                        Toggle("Hide calorie estimates", isOn: $hideCalories)
                        Toggle("Privacy mode", isOn: $privacyMode)
                            .onChange(of: privacyMode) { _, _ in ring.privacyModeChanged() }
                        if privacyMode && ring.widgetMayShowOldScores {
                            Label(WidgetWrite.oldScoresWarning, systemImage: "exclamationmark.triangle")
                                .font(DashFont.body)
                                .foregroundStyle(Status.fairInk)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Warning. " + WidgetWrite.oldScoresWarning)
                        }
                    } header: {
                        Text("Display").foregroundStyle(Ink.secondary)
                    } footer: {
                        Text("Display choices apply on this iPhone only. Your ring data and scores are unchanged. "
                             + "\(CheckInFirst.switchTitle): \(CheckInFirst.switchNote) "
                             + "\(AmbientLook.pickerTitle): \(AmbientLook.pickerNote) "
                             + "\(TodayMoment.switchTitle): \(TodayMoment.switchNote) "
                             + "Privacy mode: hides the scores and readings on Today, Trends, the doctor report and the widget until you turn it off here.")
                            .foregroundStyle(Ink.secondary)
                    }
                    .listRowBackground(Surface.card)

                    DeleteAllSection()

                    Section {
                        if let line = AppExpiry.message(AppExpiry.status(expiration: model.appExpiryDate)) {
                            Label {
                                Text(line)
                            } icon: {
                                Image(systemName: "clock").foregroundStyle(Ink.secondary)
                            }
                        }
                        ForEach(RingTabLayout.about, id: \.self) { paragraph in
                            Text(paragraph)
                        }
                    } header: {
                        Text("About").foregroundStyle(Ink.secondary)
                    }
                    .font(DashFont.body)
                    .listRowBackground(Surface.card)
                }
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
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top > 44
                } action: { _, isScrolled in
                    scrolled = isScrolled
                }
                .refreshable {
                    await PullToSync.run(summary: model, dash: dash, ring: ring)
                }
                .task {
                    // Sample mode only: the ring's settings, the Your Mac and About sections, Your backups, or the
                    // battery history with its Nights list, for a screenshot.
                    guard model.isDemo, let screen = model.demoScreen,
                          screen == "settings" || screen == "ring-delete" || screen == "ring-mac" || screen == "ring-backups"
                            || screen == "battery-nights" || screen == "doctor-report" else { return }
                    // The battery history is in the list only once the day list has been read (as
                    // TodayView's demoScroll waits for its page).
                    for _ in 0..<30 where screen == "battery-nights" && dash.index == nil {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                    if screen == "ring-delete" {
                        demoDelete = true
                        return
                    }
                    let target: String
                    switch screen {
                    case "settings": target = "ring"
                    case "battery-nights": target = "battery"
                    case "ring-backups": target = "backups"
                    case "doctor-report": target = "doctor"
                    default: target = "mac"
                    }
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            .navigationDestination(isPresented: $demoDelete) { DeleteAllPage() }
            .navigationTitle(scrolled ? "Ring" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Surface.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            // One picker for the tab (Your Mac's folder, this phone's backups folder, or one backup file to
            // restore from), so two pickers never compete in one view.
            .fileImporter(isPresented: Binding(get: { picking || pickingBackups || pickingRestoreFile },
                                               set: { if !$0 { picking = false; pickingBackups = false; pickingRestoreFile = false } }),
                          allowedContentTypes: pickingRestoreFile ? [.data] : [.folder]) { result in
                picking = false
                pickingBackups = false
                pickingRestoreFile = false
                guard case .success(let url) = result else { return }
                if pickerIsForRestore {
                    ring.restorePhoneBackup(from: url)
                } else if pickerIsForBackups {
                    ring.chooseBackupFolder(url)
                } else {
                    model.usePickedFolder(url)
                }
            }
            .onChange(of: picking) { _, open in
                if open { pickerIsForBackups = false; pickerIsForRestore = false }
            }
            .onChange(of: pickingBackups) { _, open in
                if open { pickerIsForBackups = true; pickerIsForRestore = false }
            }
            .onChange(of: pickingRestoreFile) { _, open in
                if open { pickerIsForRestore = true }
            }
        }
    }
}

/// The ring at a glance: its name and last sync, the battery (level, drain, time left) with the
/// estimate's sentence, and Sync now.
struct RingStatusHeader: View {
    @EnvironmentObject var ring: RingSyncModel
    let battery: BatteryPage?

    /// One battery number: the newest of the last sync's reading (by its own measurement time) and the
    /// battery log's last reading, keeping the measurement time whenever the reading came from the log or
    /// an earlier sync.
    var level: BatteryReadingDisplay? {
        BatteryReadingDisplay.choose(
            syncAt: ring.lastSync?.at,
            syncBattery: ring.lastSync?.battery,
            syncBatteryAt: ring.lastSync?.batteryAt,
            loggedPercent: battery?.levels.last?.value,
            loggedISO: battery?.levels.last?.iso
        )
    }

    /// "at 05:00" today, "at 15 Nov 05:00" on another day.
    func whenLine(_ iso: String) -> String? {
        guard let clock = WallClock.shown(iso) else { return nil }
        let day = String(iso.prefix(10))
        if day == String(WallClock.isoMinute(Date()).prefix(10)) { return "at " + clock }
        return "at \(DashboardWording.shortDate(day)) \(clock)"
    }

    static func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var body: some View {
        let left = BatteryWording.timeLeft(hoursLeft: battery?.hoursLeft, daysLeft: battery?.daysLeft)
        let shown = level
        let canSync = ring.hasRing && !ring.isSyncing && !ring.isFinding && StoreAvailability.canSync(ring.syncProblem)
        // No reading at all yet: one plain sentence in place of three dashes and the projection.
        let noReadings = shown == nil && (battery?.levels.isEmpty ?? true)
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ring.ringName ?? "No ring chosen yet")
                    .font(DashFont.cardTitle)
                    .foregroundStyle(Ink.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(RingWording.lastSynced(ring.lastSync?.at, battery: nil)
                    .replacingOccurrences(of: "Last synced", with: "Synced"))
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
            if noReadings {
                EmptyState("No battery readings yet. The ring's level is read at every sync.",
                           symbol: "battery.0percent")
            } else {
                StatRow {
                    if let shown {
                        StatColumn(label: "Level" + (shown.at.flatMap(whenLine).map { " " + $0 } ?? ""),
                                   value: "\(shown.percent)", unit: "%",
                                   symbol: Self.batterySymbol(shown.percent), symbolColor: Metric.battery)
                    } else {
                        StatColumn(label: "Level", value: battery.map { $0.label.capitalizedFirst } ?? "–")
                    }
                    StatDivider()
                    StatColumn(label: "Drain", value: DashboardWording.number(battery?.rate, decimals: 1),
                               unit: battery?.rate == nil ? "" : "%/h")
                    StatDivider()
                    StatColumn(label: "Time left", value: left.value, unit: left.unit)
                }
            }
            if !noReadings, let battery {
                Text(BatteryWording.projection(rate: battery.rate, hoursLeft: battery.hoursLeft,
                                               daysLeft: battery.daysLeft, warn: battery.warn))
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if battery.warn {
                    Label("Charge soon", systemImage: "exclamationmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Status.fairInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Status.fair.opacity(0.10), in: Capsule())   // 4.65:1 in light mode
                }
            }
            VStack(spacing: Space.s) {
                Button {
                    ring.syncNow()
                } label: {
                    // White on deep green in light mode; near-white on a raised green in dark mode, so
                    // the button is never the brightest thing on a dark page. Disabled, the system draws a
                    // grey fill, so the label turns grey too rather than vanishing.
                    Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(canSync ? Ink.onProminent : Ink.secondary)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Surface.prominent)
                .controlSize(.large)
                .disabled(!canSync)
                if let fraction = ring.syncFraction {
                    ProgressView(value: fraction) {
                        Text(ring.syncStageLabel ?? "Reading your ring…")
                            .font(.footnote)
                            .foregroundStyle(Ink.secondary)
                    }
                    .tint(Ink.primary)
                }
            }
        }
        .padding(.vertical, Space.s)
    }
}
