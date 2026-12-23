import RingDiaryCore
import SwiftUI

/// The Ring tab holds the ring only: its status and battery at the top, with Sync now; the battery's history;
/// then choosing the ring, Ring nearby and what it records. Everything else is on the Settings page, which
/// the button at the top opens (`SettingsPage`).
/// Every button calls the same RingSyncModel or SummaryModel action as before the design pass.
struct RingScreen: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var dash: DashboardModel
    @State var scrolled = false
    /// The Settings page, opened by the button at the top (and by the sample screens that show it).
    @State private var showingSettings = false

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
                }
                .groupedPage()
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top > 44
                } action: { _, isScrolled in
                    scrolled = isScrolled
                }
                .refreshable {
                    await PullToSync.run(summary: model, dash: dash, ring: ring)
                }
                .task {
                    // Sample mode only: the Settings page, the ring's own section, or the battery history with its
                    // Nights list, for a screenshot.
                    guard model.isDemo, let screen = model.demoScreen else { return }
                    if SettingsPage.demoScreens.contains(screen) {
                        try? await Task.sleep(for: .milliseconds(600))
                        showingSettings = true
                        return
                    }
                    guard screen == "ring-section" || screen == "battery-nights" else { return }
                    // The battery history is in the list only once the day list has been read (as
                    // TodayView's demoScroll waits for its page).
                    for _ in 0..<30 where screen == "battery-nights" && dash.index == nil {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo(screen == "battery-nights" ? "battery" : "ring", anchor: .top)
                }
            }
            .navigationDestination(isPresented: $showingSettings) { SettingsPage() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label(SettingsLayout.title, systemImage: "gearshape")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .navigationTitle(scrolled ? "Ring" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Surface.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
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
