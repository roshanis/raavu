import RingDiaryCore
import SwiftUI

/// Raavu (docs/IPHONE.md). Step 1: shows the scores and morning note that the Mac worked out,
/// read from today.json in the iCloud Drive folder "Colmi Ring Backups". Step 2: reads the ring itself
/// over Bluetooth (its only writes are the ring's clock, once a day, and the ring's logging settings), and works out the scores on the phone (RingSyncModel). It makes no
/// network requests of its own.
@main
struct RingDiaryApp: App {
    @StateObject private var model = SummaryModel()
    @StateObject private var ring = RingSyncModel.shared
    /// Sending sleep and steps to Apple Health, off until turned on (the Ring tab's "Apple Health" card).
    @StateObject private var health = HealthExportModel.shared
    @Environment(\.scenePhase) private var scenePhase
    /// The phone's own units. When they change while the app is suspended, the screens are made again, because each
    /// keeps the default it was first made with. Only for someone who never picked units would it show.
    @State private var phoneUnits = UnitSystem.phoneDefault

    init() {
        ClockText.followPhone()
        // At every launch, also a background one for Bluetooth or a refresh: the ring link must exist
        // early so iOS can hand back a pending connect (state restoration).
        RingSyncModel.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(phoneUnits)
                .environmentObject(model)
                .environmentObject(ring)
                .environmentObject(health)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        ClockText.followPhone()   // the 24-Hour Time switch may have changed
                        if phoneUnits != .phoneDefault { phoneUnits = .phoneDefault }
                        model.reload()
                        ring.appBecameActive()
                    }
                }
        }
        .backgroundTask(.appRefresh(RingBackground.refreshTaskID)) {
            await RingSyncModel.shared.backgroundRefresh()
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        Group {
            // A ring database from a newer version also opens the tabs, so Today can say to update Raavu
            // (the first screen has nowhere to say it).
            if model.hasFolder || ring.startedWithRing || ring.hasRing || ring.phoneSummary != nil || ring.phoneHasData
                || ring.syncProblem == .dataFromNewerVersion {
                MainTabs()
            } else {
                SetupView()
                    // The first screen has no tabs: a tab asked for by a notification tap is dropped at once,
                    // so it can never switch the tabs when they appear later.
                    .onChange(of: ring.requestedTab, initial: true) { _, requested in
                        if requested != nil { ring.requestedTab = nil }
                    }
            }
        }
        // Monochrome: every hue already means a metric, so buttons and controls are near-black
        // (near-white in dark mode). The one prominent button on a screen has its own green fill
        // (Surface.prominent) while it is enabled. Toggles keep green (a black switch reads as off).
        .tint(Ink.accent)
#if DEBUG && targetEnvironment(simulator)
        // Sample mode only: RING_DIARY_DEMO_SCREEN=widget (and its pages) draws the widget's faces over it.
        .overlay { WidgetGalleryScreen() }
#endif
    }
}
