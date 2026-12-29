import RingDiaryCore
import SwiftUI

/// Raavu (docs/IPHONE.md): reads the ring over Bluetooth (its only writes are the ring's clock, once a day, and the ring's logging settings), and works out the scores on the phone (RingSyncModel). It makes no
/// network requests of its own.
@main
struct RingDiaryApp: App {
    /// Ring tab > Settings > Delete all my data. While a deletion is not finished, nothing below is opened or started.
    @StateObject private var deletion = DeleteAllRun.shared
    /// Ring tab > Settings > App lock. It reads only its own switch.
    @ObservedObject private var lock = AppLock.shared

    init() {
        ClockText.followPhone()
        RingSyncModel.requireOwnBundleID()
        guard !DeleteAllRun.shared.blocksWork else { return }
        // At every launch, also a background one for Bluetooth or a refresh: the ring link must exist
        // early so iOS can hand back a pending connect (state restoration).
        RingSyncModel.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if deletion.state.hidesApp {
                    DeleteAllScreen(run: deletion)
                } else {
                    // While Face ID is asked nothing on the screens can be tapped, so nothing new is added that the
                    // deletion would take along.
                    AppWithData()
                        .disabled(deletion.blocksWork)
                        .accessibilityHidden(deletion.blocksWork)
                        .environment(\.appCovered, deletion.blocksWork || lock.cover != .none)
                        .overlay { if deletion.blocksWork { DeleteAllScreen(run: deletion) } }
                }
            }
            .accessibilityHidden(lock.cover != .none)
            .overlay { if lock.cover != .none { AppLockCover(lock: lock) } }
        }
        .backgroundTask(.appRefresh(RingBackground.refreshTaskID)) {
            guard await !DeleteAllRun.shared.blocksWork else { return }
            await RingSyncModel.shared.backgroundRefresh()
        }
    }
}

/// The app with its models, which read the phone's data and settings when they are made: only once no
/// deletion is left to finish.
struct AppWithData: View {
    @StateObject private var model = SummaryModel()
    @StateObject private var ring = RingSyncModel.shared
    /// Sending sleep and steps to Apple Health, off until turned on (Ring tab > Settings > Apple Health).
    @StateObject private var health = HealthExportModel.shared
    @Environment(\.scenePhase) private var scenePhase
    /// The person's pick of units; nil until they pick.
    @AppStorage(UnitSystem.storageKey) private var pickedUnits: String?
    /// The phone's own units, looked at again on coming back: they count while nothing is picked.
    @State private var phoneUnits = UnitSystem.phoneDefault

    var body: some View {
        RootView()
            .environment(\.units, UnitSystem.from(raw: pickedUnits, phone: phoneUnits))
            .environmentObject(model)
            .environmentObject(ring)
            .environmentObject(health)
            // Also the phase it starts with: after a finished deletion the app is on screen already.
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    ClockText.followPhone()   // the 24-Hour Time switch may have changed
                    followPhoneUnits()
                    ring.appBecameActive()
                }
            }
            // The phone can tell of a new measurement system or clock after the app is on screen, or while it stays there.
            .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
                .receive(on: RunLoop.main)) { _ in
                    guard !DeleteAllRun.shared.blocksWork else { return }
                    ClockText.followPhone()
                    ring.refreshWidgetClock(foreground: false)
                    followPhoneUnits()
                }
    }

    private func followPhoneUnits() {
        if phoneUnits != .phoneDefault { phoneUnits = .phoneDefault }
    }
}

private struct UnitsKey: EnvironmentKey {
    static let defaultValue = UnitSystem.metric
}

private struct AppCoveredKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PageInFrontKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// App lock's cover or the deletion's screen is in front of the whole app.
    var appCovered: Bool {
        get { self[AppCoveredKey.self] }
        set { self[AppCoveredKey.self] = newValue }
    }

    /// Nothing is in front of this page: no other tab, page or sheet, a card's own sheet included (`opensSheet`). What moves
    /// on a page (`SwarmView`) isn't drawn behind one.
    var pageInFront: Bool {
        get { self[PageInFrontKey.self] }
        set { self[PageInFrontKey.self] = newValue }
    }

    /// The units on screen, worked out in one place (RingDiaryApp) and handed to every screen and sheet, so a
    /// change of the phone's units reaches them all without making a screen again.
    var units: UnitSystem {
        get { self[UnitsKey.self] }
        set { self[UnitsKey.self] = newValue }
    }
}

/// Whether a card of the page has opened a sheet.
struct SheetOpenKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

extension View {
    /// Beside the `.sheet` of a card: its page hears that something is in front of it (`pageInFront`).
    func opensSheet(_ isOpen: Bool) -> some View {
        transformPreference(SheetOpenKey.self) { $0 = $0 || isOpen }
    }
}

struct RootView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        Group {
            // The first setup until its last screen, then the tabs. A ring database from a newer version also
            // opens the tabs, so Today can say to update Raavu.
            if !FirstSetup.isShown(step: ring.setupStep,
                                   inUse: model.hasFolder || ring.startedWithRing || ring.hasRing
                                       || ring.phoneSummary != nil || ring.phoneHasData,
                                   newerDatabase: ring.syncProblem == .dataFromNewerVersion) {
                MainTabs()
            } else {
                SetupView()
                    // The first screen has no tabs: a tab asked for by a notification tap is dropped at once,
                    // so it can never switch the tabs when they appear later.
                    .onChange(of: ring.requestedTab, initial: true) { _, requested in
                        if requested != nil {
                            ring.requestedDreams = false
                            ring.requestedTab = nil
                        }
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
