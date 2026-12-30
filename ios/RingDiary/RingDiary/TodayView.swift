import Charts
import RingDiaryCore
import SwiftUI

/// The three tabs, once there is something to show: Today (how am I today?), Trends (the last 7 or 30
/// days) and Ring (the ring and its battery, with Settings behind a button). Trends and the battery don't depend on the
/// chosen day, so the tabs share one DashboardModel.
enum AppTab: Hashable {
    case today, trends, ring
}

struct MainTabs: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @StateObject var dash = DashboardModel()
    @State var tab: AppTab = .today
    /// Experiments and habits, opened from its line on Today.
    @State var showExperiments = false
    @State private var news: [Feature] = []
    @State private var showingNews = false
    @AppStorage(CheckInFirst.openDayKey) private var scoresOpenDay = ""
    @Environment(\.scenePhase) private var scenePhase

    /// Trends and the Ring tab aren't covered for the check-in: a check-in after them is not before the score.
    private func noteOtherTab() {
        if !model.isDemo, let day = DashboardDates.wallDay(Date()) { scoresOpenDay = CheckInFirst.noted(day, was: scoresOpenDay) }
    }

    /// Re-tapping the Today tab while already on Today jumps back to the current date.
    private var tabSelection: Binding<AppTab> {
        Binding(get: { tab }, set: { next in
            if next == .today && tab == .today, let today = dash.today, dash.selected != today,
               dash.days.contains(today) {
                dash.choose(today, store: ring.dashboardStore)
            }
            tab = next
        })
    }

    var body: some View {
        TabView(selection: tabSelection) {
            TodayView(dash: dash, showExperiments: $showExperiments, inFront: tab == .today && !showingNews)
                .tabItem { Label("Today", systemImage: "sun.max") }
                .tag(AppTab.today)
            TrendsScreen(dash: dash, inFront: tab == .trends && !showingNews)
                .tabItem { Label("Trends", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppTab.trends)
            RingScreen(dash: dash)
                .tabItem { Label("Ring", systemImage: "circle.circle") }
                .tag(AppTab.ring)
        }
        .task(id: ring.phoneDataVersion) {
            dash.reload(store: ring.dashboardStore, data: PageData(version: ring.phoneDataVersion, stepsReadAt: ring.stepsReadAt))
        }
        .task {
            // "New in Raavu", once after an update that brought something; new people have had the tour. A page that is
            // open already stays: its features count as shown by then.
            if !showingNews {
                news = model.demoScreen == "whats-new" ? FeatureTour.unseen(seen: nil) : model.isDemo ? [] : ring.newFeatures
                showingNews = !news.isEmpty
            }
            // Sample mode only (screenshots): open the tab the screenshot shows.
            guard model.isDemo, let screen = model.demoScreen else { return }
            switch screen {
            case "trends", "trends-day", "trends-recovery", "trends-30", "trends-week", "trends-week-more",
                 "trends-scores", "trends-scores-low", "dream-diary": tab = .trends
            case "battery", "ring-section", "settings", "settings-display", "settings-about", "features", "ring-mac", "ring-backups", "ring-delete", "doctor-report": tab = .ring
            default: break
            }
        }
        .sheet(isPresented: $showingNews) { FeatureNewsSheet(features: news) { ring.noteFeaturesSeen() } }
        // A tap on the Monday notification (NotificationRouter): open the tab it asked for, also when the
        // tap came before the tabs appeared (a tap that launched the app), and clear the request.
        .onChange(of: ring.requestedTab, initial: true) { _, requested in
            guard let requested else { return }
            if requested == .today { showExperiments = false }
            tab = requested
            ring.requestedTab = nil
        }
        // Coming from another tab counts as well: it may have been open since the day before.
        .onChange(of: tab) { _, _ in noteOtherTab() }
        .onChange(of: scenePhase) { _, _ in if tab != .today { noteOtherTab() } }
        // A tap on the home screen widget: Today, on the day the tile showed. Opening the app this way runs
        // exactly what opening it from its icon runs; no sync rule changes.
        .onOpenURL { url in
            guard WidgetShare.opensToday(url) else { return }
            showExperiments = false
            tab = .today
            dash.open(day: WidgetShare.requestedDay(url), store: ring.dashboardStore)
        }
    }
}

/// Pull down to sync, the same on Today, Trends and the Ring tab: this phone's days
/// are read again (also the retry after a failed read), and with a ring chosen "Sync now" starts and is
/// awaited until finished, the one the Ring tab's button starts (`RingSyncModel.syncNowAndWait`). It asks
/// the ring nothing else.
@MainActor
enum PullToSync {
    static func run(dash: DashboardModel, ring: RingSyncModel) async {
        dash.reload(store: ring.dashboardStore)
        if ring.hasRing { await ring.syncNowAndWait() }
    }
}

/// When the chart crosshair last moved, so a horizontal drag on a chart never also swipes the day.
/// A plain reference: writing it never redraws the screen.
final class ScrubClock {
    var at = Date.distantPast
}

/// The Today tab. With ring data on this phone it shows the phone's own dashboard for any of the last
/// 30 days with data. Without it, it says what comes next.
struct TodayView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var dash: DashboardModel
    @Binding var showExperiments: Bool
    /// This tab is the one on screen.
    var inFront = true
    /// Ask Raavu's sheet, from the toolbar.
    @State var asking = false
    /// The made-up morning, while no ring is set up.
    @State var showingExample = false
    @State var scrolled = false
    @State var scrubClock = ScrubClock()
    /// Score revision detail sheet when the user taps a "score changed" notice.
    @State var shownRevision: ScoreRevision? = nil
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @AppStorage(DisplayPreferences.compactDashboardKey) private var compactDashboard = false
    /// "Check in before the score" (CheckInFirst): the switch, the day skipped, and today's answer as the
    /// check-in card last reported it.
    @AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false
    @AppStorage(CheckInFirst.skippedDayKey) private var checkInSkippedDay = ""
    @AppStorage(CheckInFirst.openDayKey) private var scoresOpenDay = ""
    @State private var checkInAnswer = CheckInFirst.Answer.unknown
    /// The dream diary (DreamDiary): its switches and the morning "I don't remember" was tapped for.
    @AppStorage(DreamDiary.enabledKey) private var dreamDiary = false
    @AppStorage(DreamDiary.nightKey) private var dreamsAtNight = false
    @AppStorage(DreamDiary.skippedDayKey) private var dreamSkippedDay = ""
    /// The morning whose question left by itself after 30 seconds (`DreamQuestionStay`).
    @AppStorage(DreamDiary.leftDayKey) private var dreamLeftDay = ""
    /// It left in the night: it comes back when Raavu is opened again.
    @State private var dreamLeftForNow = false
    @ObservedObject private var dreams = DreamDiaryModel.shared
    /// The dream being written: its editor belongs to Today as a whole, never to the question's card (`dreamEditor`).
    @State private var newDream: NewDream?
    /// A card's own sheet is in front of the page.
    @State private var sheetOpen = false
    /// The day whose scores stood here before the dashboard was read: nothing flies into a score that was there already.
    @State private var summaryDay = ""
    /// The day `checkInAnswer` was reported for: it counts for that day only.
    @State private var checkInAnswerDay: String? = nil
    /// "Same order all day" (TodayMoment): on keeps one order; off lets the moment of the day choose.
    @AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false
    /// In the day and the evening, the morning's scores are one line until tapped; this is that tap.
    @State var morningOpen = false
    /// The day whose numbers were asked for on the night page ("Show today's numbers").
    @State var nightNumbersDay: String? = nil
    /// When the page's moment was last read: on opening Today and on coming back to the app, never while
    /// the page is being read, so the cards never move under someone's finger. The next open shows the new
    /// moment.
    @State var momentClock = Date()
    /// The sleep need the moment was read with, and the day it belongs to (`holdMoment`).
    @State var momentNeed: Int? = nil
    @State var momentNeedDay: String? = nil
    /// The sleep need was changed in Settings since the moment was last read (`holdMoment`).
    @State var needChosen = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appCovered) private var appCovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AmbientLook.key) private var lookRaw = AmbientLook.defaultLook.rawValue
    @Environment(\.colorScheme) private var colorScheme
    /// Increase Contrast: no colour behind the header, as for the wash behind the cards.
    @Environment(\.colorSchemeContrast) private var contrast

    /// The moment of the page on screen now (TodayMoment): nil unless today's page from this phone is shown.
    struct ShownMoment {
        var moment: TodayMoment.Moment? = nil
        /// The dim night page shows in place of the cards: the whole page turns dark.
        var nightPage = false
        /// The moment whose colour the top of the page takes: Ambient look only, never while the page is
        /// covered (Privacy mode, the check-in wait), never on the night page's "today's numbers".
        var tinted: TodayMoment.Moment? = nil
        /// "Good morning", "This afternoon", "This evening" in place of "Today", with its small symbol.
        var title: String? = nil
        var symbol: String? = nil
        /// "Check in before the score" is still covering today's numbers.
        var waiting = false
    }

    /// Whether today's page is still the day before's: the app came back on a new day and the day list isn't read yet
    /// (`TodayMoment.isOver`). By the clock that the moment is read from, so a page that stays open keeps its day.
    private var todayIsOver: Bool {
        guard !ring.isDemo, let today = dash.index?.today, dash.selected == today,
              let clockDay = DashboardDates.wallDay(momentClock) else { return false }
        return TodayMoment.isOver(today: today, clockDay: clockDay, minuteOfDay: DashboardDates.nowMinute(momentClock))
    }

    /// The chosen day's page. Nil while it is read, and while today's is still the day before's.
    private var currentPage: DayPage? { todayIsOver ? nil : dash.shownPage }

    /// The new day is being read: neither did that fail, nor does a sync keep the data to itself.
    private var readingNewDay: Bool { todayIsOver && !dash.failed && !dash.busy }

    /// Coming back to the app reads the day list again (`refreshPhoneSummary` raises `phoneDataVersion`). A page that was in
    /// front past midnight has no such read.
    private func readNewDay() {
        guard todayIsOver else { return }
        dash.reload(store: ring.dashboardStore, data: PageData(version: ring.phoneDataVersion, stepsReadAt: ring.stepsReadAt))
    }

    func shownMoment(now: Date) -> ShownMoment {
        guard source == .ring, let index = dash.index, let page = currentPage else { return ShownMoment() }
        let isToday = page.iso == index.today
        let waiting = checkInWaits(day: page.iso, isToday: isToday,
                                   demoCheckIn: ring.isDemo && model.demoScreen == "checkin-first")
        let moment = todayMoment(page, isToday: isToday, live: true, waiting: waiting, now: now)
        let nightPage = moment == .night && nightNumbersDay != page.iso
        let ambient = AmbientLook.look(stored: lookRaw) == .ambient && !privacyMode && moment != .night
        return ShownMoment(moment: moment, nightPage: nightPage, tinted: ambient ? moment : nil,
                           title: TodayMoment.title(moment), symbol: TodayMoment.symbol(moment), waiting: waiting)
    }

    /// Ask Raavu is offered only on this phone's own data, and never while its numbers are hidden: Privacy
    /// mode, the night page, a page still loading, or today's check-in wait. Ask reads every night through
    /// today whichever day is shown, so the wait is today's own, not the shown page's.
    func askOffered(_ shown: ShownMoment) -> Bool {
        guard source == .ring, let index = dash.index, currentPage != nil, !privacyMode, !shown.nightPage
        else { return false }
        return !checkInWaits(day: index.today, isToday: true,
                             demoCheckIn: ring.isDemo && model.demoScreen == "checkin-first")
    }

    /// The check-in card's report for `day`. An answer cleared after it was given counts as a skip, so
    /// numbers already seen are not covered again.
    private func noteCheckIn(_ answer: CheckInFirst.Answer, day: String) {
        let was = CheckInFirst.answer(for: day, reportedDay: checkInAnswerDay, reported: checkInAnswer)
        if CheckInFirst.clearedAfterAnswer(was: was, now: answer) { checkInSkippedDay = day }
        checkInAnswer = answer
        checkInAnswerDay = day
    }

    /// Whether `day`'s numbers wait for the check-in (CheckInFirst), on the dashboard and on the phone
    /// summary shown before the dashboard is read.
    private func checkInWaits(day: String, isToday: Bool, demoCheckIn: Bool = false) -> Bool {
        CheckInFirst.waits(enabled: checkInFirst || demoCheckIn, isToday: isToday,
                           sample: ring.isDemo && !demoCheckIn,
                           answer: CheckInFirst.answer(for: day, reportedDay: checkInAnswerDay, reported: checkInAnswer),
                           skippedDay: checkInSkippedDay, day: day)
    }

    /// For `CheckInFirst.order`.
    private var openDay: String? {
        CheckInFirst.openDay(source: TodaySource.shown(source, problem: ring.syncProblem), clockDay: DashboardDates.wallDay(Date()),
                             today: dash.index?.today, selected: dash.selected, asking: asking, summary: ring.phoneSummary != nil,
                             waits: { checkInWaits(day: $0, isToday: true) })
    }

    private var sectionSpacing: CGFloat { compactDashboard ? Space.m : Space.xl }

    var source: TodaySource { ring.source }

    /// The day the cards show: "Today", "Yesterday" or "Sat 14 Nov".
    var screenTitle: String {
        guard source == .ring, let day = dash.selected, let today = dash.today else { return "Today" }
        return DashboardWording.dayTitle(day, today: today)
    }

    var body: some View {
        NavigationStack {
            // Read again every minute: the moment of the day tints the top of the page (Ambient look), and at
            // night the whole page turns dark while the night page shows.
            TimelineView(.everyMinute) { _ in
            let shown = shownMoment(now: DashboardDates.fixedNow ?? momentClock)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: sectionSpacing) {
                        // A file from a newer version: whatever the source, only the header and the banner that
                        // says to update (`noneContent`).
                        switch TodaySource.shown(source, problem: ring.syncProblem) {
                        case .ring:
                            phoneContent(proxy, shown: shown)
                        case .none:
                            noneContent
                        }
                    }
                    .padding(.top, Space.xs)
                    .padding(.bottom, Space.xxl)
                    .onPreferenceChange(SheetOpenKey.self) { sheetOpen = $0 }
                    .modifier(DreamQuestionStay(day: dreamDay, morning: dreamMorning, pageSeen: dreamPageSeen,
                                                writing: newDream != nil, leave: { dreamQuestionLeaves() }))
                }
                .background(alignment: .top) {
                    if shown.nightPage {
                        MomentWash(moment: .night)
                    } else if let tinted = shown.tinted {
                        MomentWash(moment: tinted)
                    }
                }
                .dashPage(barAlwaysShown: shown.tinted == nil && !shown.nightPage)
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top > 56
                } action: { _, isScrolled in
                    scrolled = isScrolled
                }
                .refreshable {
                    await PullToSync.run(dash: dash, ring: ring)
                }
                .task { await demoScroll(proxy) }
            }
            .onChange(of: openDay, initial: true) { _, day in
                if let day, !ring.isDemo { scoresOpenDay = CheckInFirst.noted(day, was: scoresOpenDay) }
            }
            .environment(\.colorScheme, shown.nightPage ? .dark : colorScheme)
            .toolbarColorScheme(shown.nightPage ? .dark : nil, for: .navigationBar, .tabBar)
            }
            .onAppear { holdMoment(); readNewDay() }
            .onChange(of: dash.shownPage?.iso) { _, _ in holdMoment(); readNewDay() }
            // A sleep need chosen in Settings is the person's own choice, not a sync: once the page read
            // with it arrives, the moment is read again. A need changed by a sync still waits for the next open.
            .onChange(of: ring.ownSleepNeed) { _, _ in needChosen = true }
            // A question that left in the night comes back for the morning, also when Raavu stays open.
            .onChange(of: dreamMorning) { _, _ in dreamLeftForNow = false }
            .onChange(of: dash.shownPage?.balance?.needMinutes) { _, _ in
                if needChosen { holdMoment() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { holdMoment() }
                // Leaving the app ends "Show today's numbers": the next look at night is the night page.
                if phase == .background { nightNumbersDay = nil; morningOpen = false; dreamLeftForNow = false }
            }
            .navigationTitle(scrolled ? screenTitle : "")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $shownRevision) { rev in
                ScoreRevisionSheet(revision: rev)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    // Empty at the top of the page (the day header is the title there), so no stray
                    // chevron sits in the bar. Once the header has scrolled away: the day, and its menu.
                    BarDayTitle(shown: scrolled, title: screenTitle,
                                menu: source == .ring && !dash.days.isEmpty,
                                dash: dash, store: ring.dashboardStore)
                }
                // Ask Raavu: only on this phone's own data, and never while the numbers are hidden.
                if askOffered(shownMoment(now: DashboardDates.fixedNow ?? momentClock)) {
                    ToolbarItem(placement: .primaryAction) {
                        Button { asking = true } label: {
                            Image(systemName: "sparkles")
                        }
                        .accessibilityLabel("Ask Raavu")
                    }
                }
            }
            .navigationDestination(isPresented: $showExperiments) { ExperimentsPage(dash: dash) }
            .sheet(isPresented: $asking) { askSheet() }
            .onChange(of: privacyMode) { _, hidden in if hidden { asking = false } }
        }
        .dreamEditor($newDream)
    }

    /// Ask Raavu with the trend days (the last 30 days) and the Daily tags. In sample mode the tags are
    /// made up (`AskRaavu.sampleTags`) and never saved, as the trend days are.
    @ViewBuilder func askSheet() -> some View {
        let trends = dash.index?.trends ?? [], whole = dash.index?.wholeStepDays ?? []
        let now = Date()
        let tags = ring.isDemo ? AskRaavu.sampleTags(days: trends.map(\.iso))
            : (DayTagStore.read().shownLog ?? DayTagLog())
        AskSheet(nights: trends.map {
                    AskNight(day: $0.iso, asleepMinutes: $0.asleepMinutes, inBedMinutes: $0.nightMinutes,
                             bedtimeMinute: $0.bedtimeMinute, wakeMinute: $0.wakeMinute, restingHR: $0.restingHR,
                             steps: ring.isDemo || whole.contains($0.iso) ? $0.steps : nil,
                             readiness: $0.askReadiness)
                 },
                 tags: tags, today: DashboardDates.wallDay(now) ?? dash.index?.today ?? "",
                 lastNightIn: ring.lastNightIn(at: now),
                 demoDeclined: model.isDemo && model.demoScreen == "ask-declined",
                 demoQuery: model.isDemo && model.demoScreen == "ask-numbers" ? AskQuery(topic: .stepsSleep) : nil)
    }

    // MARK: this phone

    @ViewBuilder func phoneContent(_ proxy: ScrollViewProxy, shown: ShownMoment = ShownMoment()) -> some View {
        if let index = dash.index {
            let shownDay = dash.selected ?? index.today
            let daySub: String? = {
                if todayIsOver { return readingNewDay ? "Reading your ring data…" : nil }
                if ring.isSyncing && shownDay == index.today, let stage = ring.syncStageLabel {
                    let long = DashboardWording.longDay(shownDay)
                    return DashboardWording.dayTitle(shownDay, today: index.today) == long ? stage : "\(long) · \(stage)"
                }
                return DashboardWording.daySubtitle(shownDay, today: index.today, synced: syncedClock,
                                                    updating: ring.isSyncing)
            }()
            // The night page has no header: only the moon, the wake-up time and the battery.
            if !shown.nightPage {
                DayHeader(dash: dash, store: ring.dashboardStore,
                          subtitle: daySub,
                          updating: readingNewDay || (ring.isSyncing && shownDay == index.today),
                          momentTitle: shown.title, momentSymbol: shown.symbol,
                          momentGlow: contrast == .increased ? nil : shown.tinted)
            }
            banners
            dreamQuestion
            if let page = currentPage {
                dayCards(page, today: index.today, proxy: proxy)
                    .privacyCover(privacyMode)
                    .environment(\.pageInFront, nothingInFront)
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
                        // A drag that moved a chart's crosshair is not a swipe.
                        guard Date().timeIntervalSince(scrubClock.at) > 0.6 else { return }
                        let dx = v.translation.width, dy = v.translation.height
                        guard abs(dx) > 80, abs(dx) > abs(dy) * 2 else { return }
                        dash.move(dx < 0 ? 1 : -1, store: ring.dashboardStore)
                    })
            } else if dash.busy {
                // Never the previous day's cards under this day's title.
                dayNotice("Your ring is syncing… this day appears when it ends.", spinning: true)
            } else if dash.failed {
                dayNotice(Self.readFailed, spinning: false)
            } else if let previous = dash.page {
                // The chosen day, or a new today, is being read (a moment): the previous day stays in place, dimmed,
                // so the screen doesn't jump. VoiceOver skips it, so it is never read as this day.
                dayCards(previous, today: index.today, proxy: proxy, live: false)
                    .privacyCover(privacyMode)
                    .opacity(0.4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                LoadingCards(text: "Reading your ring data…")
            }
        } else if ring.phoneSummary != nil, ring.dashboardStore != nil, !dash.busy, !dash.failed {
            // The dashboard is being read, a moment only. The scores come with it, so that none is there first and waits for
            // the starlings then.
            PageHeader(title: "Today", subtitle: "Reading your ring data…", updating: true)
            banners
            dreamQuestion
            LoadingCards(text: "Reading your ring data…")
        } else if let s = ring.phoneSummary {
            // No dashboard yet (a sync runs on a phone without WAL, or it couldn't be read): the scores as before.
            PageHeader(title: "Today", subtitle: ring.lastSync.map { RingWording.fromRing(syncedAt: $0.at) },
                       updating: ring.isSyncing)
            banners
            dreamQuestion
            // The same check-in decision as the dashboard, so this page never shows the morning's numbers
            // first. It is today's page by its title; Privacy mode covers it as well.
            let day = String(WallClock.isoMinute(DashboardDates.fixedNow ?? Date()).prefix(10))
            let waiting = checkInWaits(day: day, isToday: true)
            // Today's own Readiness is among them: yesterday's, or a dash, takes nothing from today's first score.
            let scored = s.latest.map { $0.date == day && $0.readiness != nil } ?? false
            if waiting {
                MorningCheckInCard(day: day, trends: [], saves: !ring.isDemo, readsFile: !ring.isDemo, waiting: true,
                                   onAnswer: { noteCheckIn($0, day: day) }, onSkip: { checkInSkippedDay = day })
            }
            Group {
                if waiting { CoveredCards() } else { summaryCards(s, proxy: proxy) }
            }
            .privacyCover(privacyMode)
            .onChange(of: scored && !waiting && !privacyMode, initial: true) { _, shows in if shows { summaryDay = day } }
        } else if dash.failed || ring.syncProblem == .cannotOpenData {
            PageHeader(title: "Today", subtitle: nil)
            banners
            dreamQuestion
            dayNotice(Self.readFailed, spinning: false)
        } else if ring.syncProblem == .dataFromNewerVersion {
            // The store was not opened, so nothing will load: no spinner. The banner says why and what to do.
            PageHeader(title: "Today", subtitle: nil)
            banners
        } else {
            PageHeader(title: "Today", subtitle: dash.busy ? "Your ring is syncing…" : "Reading your ring data…",
                       updating: true)
            banners
            dreamQuestion
            LoadingCards(text: dash.busy ? "Your ring is syncing…" : "Reading your ring data…")
        }
        footer(lastSync: nil)
            .id("end")
    }

    static let readFailed = "Couldn't read your ring data just now. Pull down to try again."

    /// "07:42", or "yesterday 07:42": when this phone last synced the ring.
    var syncedClock: String? {
        guard let last = ring.lastSync else { return nil }
        return String(RingWording.lastSynced(last.at, battery: nil).dropFirst("Last synced ".count))
    }

    /// The app's expiry, only when it is close (2 days or less): otherwise it lives in the Ring tab.
    var expiryLine: String? {
        let status = AppExpiry.status(expiration: model.appExpiryDate)
        switch status {
        case .expired:
            return AppExpiry.message(status)
        case .worksUntil(_, let daysLeft):
            return daysLeft <= 2 ? AppExpiry.message(status) : nil
        case .noProfile:
            return nil
        }
    }

    @ViewBuilder var banners: some View {
        if let line = expiryLine {
            Banner(text: line, symbol: "clock.badge.exclamationmark")
        }
        if let problem = ring.syncProblemText {
            Banner(text: problem, symbol: "link")
        }
    }

    /// The dream diary's question, above everything else because a dream is gone first: also while the ring is
    /// syncing, before the check-in, and on the night page when "Also at night" is on. Only with today shown.
    @ViewBuilder var dreamQuestion: some View {
        if dash.selected == nil || dash.selected == dash.today { dreamCard }
    }

    /// The question by itself, for the page without a day to choose: no readings yet.
    /// Not covered by Privacy mode: it shows how many dreams were saved, never one of them or a reading.
    @ViewBuilder var dreamCard: some View {
        let day = dreamDay
        let minute = DreamDiary.Told(Date(), calendar: .current).minute
        let asks = ring.isDemo ? model.demoScreen == "dream-question"
            : DreamDiary.asks(enabled: dreamDiary, atNight: dreamsAtNight, minute: minute, wakeMinute: ring.wakeMinute,
                              skippedDay: dreamSkippedDay, leftDay: dreamLeftDay, day: day)
        // A recording that runs or starts keeps its Stop button when the question's time ends.
        if asks && !dreamLeftForNow || ((dreams.recordingSince != nil || dreams.starting) && !ring.isDemo) {
            DreamQuestionCard(day: day, sample: ring.isDemo, onWrite: {
                newDream = NewDream(dark: shownMoment(now: DashboardDates.fixedNow ?? momentClock).nightPage)
            }) {
                dreamSkippedDay = day
                ring.planDreamNotices()
            }
        }
    }

    /// The morning a dream told now belongs to.
    private var dreamDay: String { DreamDiaryModel.day(DreamDiary.Told(Date(), calendar: .current)) }

    /// The question is the morning's, not the night's ("Also at night").
    private var dreamMorning: Bool {
        DreamDiary.staysAway(minute: DreamDiary.Told(Date(), calendar: .current).minute, wakeMinute: ring.wakeMinute)
    }

    /// Whether the question's 30 seconds may count.
    private var dreamPageSeen: Bool { nothingInFront && scenePhase == .active && !appCovered }

    /// Nobody tapped the question for 30 seconds. It isn't answered, so the morning notification stays as planned.
    /// Sample mode saves nothing.
    private func dreamQuestionLeaves() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
            if !ring.isDemo, dreamMorning {
                dreamLeftDay = dreamDay
            } else {
                dreamLeftForNow = true
            }
        }
    }

    /// In place of a day's cards: a sync is running, or the read failed.
    func dayNotice(_ text: String, spinning: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if spinning { ProgressView().controlSize(.small) }
            Text(text)
                .font(DashFont.body)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .dashCard()
        .accessibilityElement(children: .combine)
    }

    /// The band word under a hero ring ("No score" when there is none).
    static func heroBand(_ score: Int?) -> String {
        score == nil ? "No score" : Wording.band(score).rawValue
    }

    /// Today's moment (TodayMoment) at `now`, or nil for the one fixed order: a past day, a page that is not
    /// live (the dimmed previous day), the switch "Same order all day", or numbers covered for the check-in.
    func todayMoment(_ page: DayPage, isToday: Bool, live: Bool, waiting: Bool, now: Date) -> TodayMoment.Moment? {
        // Privacy mode: one neutral page (P2). The title, the colour and the night page all follow the
        // bedtime, which comes from the sleep need, so with the readings covered none of them is shown.
        guard isToday, live, !waiting, !privacyMode else { return nil }
        // Sample mode keeps the fixed order, so the other screenshots stay as they were; the sample screens
        // "moment-morning", "moment-day", "moment-evening" and "moment-night" show the four moments.
        if ring.isDemo, !(model.demoScreen ?? "").hasPrefix("moment-") { return nil }
        // The sleep need as it was when the moment was last read (`holdMoment`): a sync that changes it
        // while the page is open does not move the cards.
        let need = momentNeedDay == page.iso ? momentNeed : page.balance?.needMinutes
        return TodayMoment.moment(minuteOfDay: DashboardDates.nowMinute(now), wakeMinute: ring.wakeMinute,
                                  needMinutes: need, sameOrderAllDay: sameOrderAllDay)
    }

    /// Reads the clock and the shown day's sleep need for the page's moment: on opening Today, on coming
    /// back to the app and when another day's page arrives. Between those the moment stays as it is.
    func holdMoment() {
        needChosen = false
        momentClock = Date()
        momentNeedDay = dash.shownPage?.iso
        momentNeed = dash.shownPage?.balance?.needMinutes
    }

    /// Nothing is in front of this page: no other tab, page or sheet.
    private var nothingInFront: Bool {
        inFront && !showExperiments && !asking && shownRevision == nil && newDream == nil && !sheetOpen
    }

    /// Whether today's starlings may rise from the step bar: this page is in front, and it was read after the last sync's
    /// end. The card asks for the rest (`StepBirds.Moment`). In sample mode they would use up the real day's flight.
    private var birdsMayStart: Bool {
        nothingInFront && !ring.isDemo && dash.pageData.isLast(ring.phoneDataVersion, whole: ring.phoneDataIsWhole)
    }

    /// Whether a score for last night may still come: the starlings are in the air until the page with it is there, not only
    /// until the sync is over.
    private var nightMayCome: Bool {
        dash.pageData.waits(for: ring.phoneDataVersion, whole: ring.phoneDataIsWhole, syncing: ring.isSyncing, failed: dash.failed)
    }

    /// What flies into the first thing on today's page at this time of day (`Arrival`). `known`: its number is there. Nil
    /// without a moment, so on a past day, in Privacy mode and while the check-in waits (`todayMoment`), and in sample mode.
    /// Its day comes from the clock that the moment comes from, not from the one that goes on every minute.
    private func arrival(_ moment: TodayMoment.Moment?, at part: TodayMoment.Moment, known: Bool, reading: Bool = false,
                         page: DayPage) -> Arrival.Moment? {
        guard let moment, moment == part, !ring.isDemo || ArrivalSample.isOn else { return nil }
        let held = DashboardDates.fixedNow ?? momentClock
        guard let clockDay = DashboardDates.wallDay(held),
              let day = Arrival.day(page: page.iso, clockDay: clockDay, minuteOfDay: DashboardDates.nowMinute(held))
        else { return nil }
        var now = Arrival.Moment(day: day, part: moment, known: known, reading: reading,
                                 moves: !reduceMotion && !PowerMode.shared.isLow, movesWhenAsked: !reduceMotion,
                                 inSight: nothingInFront && scenePhase == .active && !appCovered)
        // In the morning the summary may have shown the score already. Then they fly into it only when somebody asks.
        if part == .morning, summaryDay == page.iso { now.moves = false }
        return now
    }

    /// The day's cards in the order of today's moment (TodayMoment.order).
    /// `live` is false for the previous day's dimmed copy while the chosen day is read: that copy never
    /// opens a sample-mode card.
    @ViewBuilder func dayCards(_ page: DayPage, today: String, proxy: ScrollViewProxy,
                               live: Bool = true) -> some View {
        let isToday = page.iso == today
        // Today's Activity is "In progress" until its steps were read at or after 21:00 (the time of the
        // read, not the clock now: a 19:35 snapshot seen at 22:30 is not the whole day). The page's own read:
        // a sync's newer one says nothing about the score that is still here. Trends uses the same rule.
        let activityLabel = DashboardWording.scoreBand(
            page.activity.score,
            inProgress: DashboardWording.activityInProgress(day: page.iso, today: today, stepsReadAt: dash.pageData.stepsAsOf))
        // When today's steps were read, for today's Activity ("As of 07:42"); nil on a past day. From then on the cards
        // show a number, also a 0, and something can fly into it.
        let stepsAsOf = todaysStepsReadAt(page, today: today)
        // With "Check in before the score" on, today's page asks first and keeps its numbers covered until
        // an answer or Skip (CheckInFirst). The sample screen "checkin-first" shows that state.
        let demoCheckIn = ring.isDemo && model.demoScreen == "checkin-first"
        let waiting = checkInWaits(day: page.iso, isToday: isToday, demoCheckIn: demoCheckIn)
        // The clock is read again every minute, so today's page turns to its evening look at 18:00 while
        // it stays open (and on the first frame back from the background), and what comes first follows the
        // moment of the day (TodayMoment). A past day gets no clock.
        TimelineView(.everyMinute) { context in
        let now = DashboardDates.fixedNow ?? context.date
        let minute = DashboardDates.nowMinute(now)
        let moment = todayMoment(page, isToday: isToday, live: live, waiting: waiting,
                                 now: DashboardDates.fixedNow ?? momentClock)
        // At night the page is the dim night card until "Show today's numbers" is tapped for this day.
        let nightPage = moment == .night && nightNumbersDay != page.iso
        VStack(alignment: .leading, spacing: sectionSpacing) {
            if waiting {
                MorningCheckInCard(day: page.iso, trends: dash.index?.trends ?? [],
                                   saves: live && !ring.isDemo, readsFile: !ring.isDemo, waiting: true,
                                   onAnswer: { noteCheckIn($0, day: page.iso) }, onSkip: { checkInSkippedDay = page.iso })
                    .id("checkin")
                CoveredCards()
            } else if nightPage {
                NightPageCard(wakeMinute: ring.wakeMinute,
                              batteryLine: tonightBattery(minute: minute, now: now),
                              arrival: arrival(moment, at: .night, known: true, page: page),
                              onShow: { nightNumbersDay = page.iso })
            } else {
            if moment == .night {
                BackToNightButton { nightNumbersDay = nil }
            }
            // Under the scores every card is one line until tapped (FoldCard); sample mode shows them all.
            // Its one screenshot of the folded page is the sample screen "folded".
            let open = ring.isDemo && model.demoScreen != "folded" && !(model.demoScreen ?? "").hasPrefix("moment-")
            ForEach(TodayMoment.order(moment), id: \.self) { slot in
            switch slot {
            case .hero:
                if TodayMoment.heroFolds(moment), !morningOpen {
                    MorningScoresRow(line: TodayMoment.morningLine(readiness: page.readiness.score,
                                                                   sleep: page.sleep.score),
                                     open: $morningOpen)
                } else {
                ScoreHero(heading: TodayMoment.heroFolds(moment) ? TodayMoment.morningTitle : screenTitle,
                          scores: [
                              HeroScore(title: "Readiness", score: page.readiness.score, color: Metric.readiness,
                                        band: Self.heroBand(page.readiness.score), basis: page.readiness.basis),
                              HeroScore(title: "Sleep", score: page.sleep.score, color: Metric.sleep,
                                        band: Self.heroBand(page.sleep.score), basis: page.sleep.basis),
                              HeroScore(title: "Activity", score: page.activity.score, color: Metric.activity,
                                        band: activityLabel.muted ? activityLabel.text : Self.heroBand(page.activity.score),
                                        inProgress: activityLabel.muted,
                                        asOf: stepsAsOf,
                                        stepsSoFar: activityLabel.muted ? page.steps : nil),
                          ],
                          note: isToday && ring.phoneSummary?.note?.day == page.iso ? ring.phoneSummary?.note : nil,
                          vitals: page.stripVitals,
                          calibratingNights: page.calibrating ? page.nights : nil,
                          learningLine: page.learningLine,
                          dayISO: page.iso,
                          trends: dash.index?.trends ?? [],
                          todayISO: today,
                          leadBlock: page.readiness,
                          demoExplainer: live ? demoExplainer : nil,
                          demoPoints: live && ring.isDemo && model.demoScreen == "why-readiness",
                          minuteOfDay: isToday ? DashboardDates.nowMinute(DashboardDates.fixedNow ?? context.date) : nil,
                          daySteps: page.steps,
                          arrival: arrival(moment, at: .morning, known: page.readiness.score != nil, reading: nightMayCome,
                                           page: page))
                if TodayMoment.heroFolds(moment) {
                    MorningFoldButton(open: $morningOpen)
                }
                if live, !ring.isDemo, let rev = dash.revisions[page.iso] {
                    ScoreRevisionNoticeCard(revision: rev) {
                        shownRevision = rev
                    }
                }
                }
            case .checkin:
                if isToday {
                    // Near the top, folded to one line once answered (docs/SCORES.md "Morning check-in").
                    MorningCheckInCard(day: page.iso, trends: dash.index?.trends ?? [],
                                       saves: live && !ring.isDemo, readsFile: !ring.isDemo,
                                       scoreShown: page.readiness.score != nil,
                                       onAnswer: { noteCheckIn($0, day: page.iso) })
                        .id("checkin")
                }
            case .nudges:
                if live, isToday, !ring.isDemo {
                    let daysSinceSync: Int? = ring.lastSync.map { Int(now.timeIntervalSince($0.at) / 86_400) }
                    let nudges = SmartNudgePolicy.evaluate(
                        nowMinute: minute,
                        wakeMinute: ring.wakeMinute,
                        batteryPercent: dash.index?.battery.lastPercent ?? ring.lastSync?.battery,
                        // From the latest reading's own charging state, never the label's text (issue 146).
                        isCharging: dash.index?.battery.chargingConfirmed(now: now) == true,
                        hoursLeft: dash.index?.battery.hoursLeft,
                        daysSinceLastSync: daysSinceSync
                    )
                    ForEach(nudges) { nudge in
                        SmartNudgeRow(nudge: nudge)
                    }
                }
            case .drift:
                if let drift = page.drift { BodyDriftCard(drift: drift).id("drift") }
            case .experiments:
                if isToday {
                    ExperimentsRow(today: DashboardDates.wallDay(now) ?? today, sample: ring.isDemo) { showExperiments = true }
                }
            case .readiness:
                FoldCard(key: "Readiness", summary: CardFolding.scoreSummary(
                    score: page.readiness.score, label: DashboardWording.scoreLabel(page.readiness.score)),
                         alwaysOpen: open) {
                    ScoreDetailCard(title: "Readiness", block: page.readiness, color: Metric.readiness,
                                    ink: Metric.readinessInk, label: DashboardWording.scoreLabel(page.readiness.score))
                }
                .id("Readiness")
            case .sleep:
                FoldCard(key: "Sleep", summary: CardFolding.scoreSummary(
                    score: page.sleep.score, label: DashboardWording.scoreLabel(page.sleep.score)), alwaysOpen: open) {
                    ScoreDetailCard(title: "Sleep", block: page.sleep, color: Metric.sleep, ink: Metric.sleepInk,
                                    label: DashboardWording.scoreLabel(page.sleep.score))
                }
                .id("Sleep")
            case .activityScore:
                FoldCard(key: "Activity", summary: CardFolding.scoreSummary(
                    score: page.activity.score, label: activityLabel.text, inProgress: activityLabel.muted),
                         alwaysOpen: open) {
                    ScoreDetailCard(title: "Activity", block: page.activity, color: Metric.activity,
                                    ink: Metric.activityInk, label: activityLabel.text, inProgress: activityLabel.muted,
                                    steps: page.steps)
                }
                .id("Activity")
            case .night:
                // The Ring tab's wake-up time, for today's bedtime line only. Open by itself in the morning.
                FoldCard(key: "night", alwaysOpen: open || TodayMoment.nightOpens(moment)) {
                    LastNightCard(page: page, wakeMinute: isToday ? ring.wakeMinute : nil,
                                  syncing: moment == .morning && nightMayCome,
                                  evening: isToday && sameOrderAllDay
                                      ? evening(page, today: today, minute: minute, now: now) : nil)
                }
                .id("night")
            case .vitals:
                FoldCard(key: "vitals", alwaysOpen: open) { VitalsCard(page: page, isToday: isToday) }.id("vitals")
            case .activity:
                FoldCard(key: "activity", summary: CardFolding.stepsSummary(page.steps), alwaysOpen: open) {
                    ActivityCard(page: page, isToday: isToday, stepsReadAt: stepsAsOf,
                                 birdsMayStart: live && birdsMayStart,
                                 birdsHeldAt: ring.isDemo && model.demoScreen == "activity-birds" ? 3 : nil)
                }
                .id("activity")
            case .day:
                FoldCard(key: "day", alwaysOpen: open) {
                    ThroughTheDayCard(page: page, onScrub: { scrubClock.at = Date() })
                }
                .id("day")
            case .timeline:
                FoldCard(key: "timeline", alwaysOpen: open) {
                    DailyTimelineCard(page: page, readsTags: !ring.isDemo, onScrub: { scrubClock.at = Date() })
                }
                .id("timeline")
            case .tags:
                // The card follows the clock, read again every minute: before the wake-up time, today's card is for
                // yesterday (an evening's tags tapped after midnight). Its day, its nights and whether last night is
                // in all come from that one moment, never from the day the day list was last read on, so a page
                // left open past midnight keeps its own day.
                FoldCard(key: "tags", alwaysOpen: open || moment == .evening || moment == .night) {
                    let clockDay = DashboardDates.wallDay(now) ?? today
                    let tags = TagComparison.tagDay(page: page.iso, today: clockDay,
                                                    minuteOfDay: minute, wakeMinute: ring.wakeMinute)
                    DailyTagsCard(day: tags.day, note: tags.note, today: clockDay, lastNightIn: ring.lastNightIn(at: now),
                                  trends: dash.index?.trends ?? [], saves: live && !ring.isDemo, readsFile: !ring.isDemo,
                                  evening: ExperimentAsk.asks(day: tags.day, today: clockDay, minuteOfDay: minute),
                                  version: ring.entriesVersion,
                                  opensMore: ring.isDemo && model.demoScreen == "all-tags")
                }
                .id("tags")
            case .stepsNow:
                StepsNowCard(page: page, stepsReadAt: stepsAsOf, minuteOfDay: minute,
                             arrival: arrival(moment, at: .day, known: stepsAsOf != nil, page: page))
            case .yourDay:
                YourDayCard(page: page, stepsReadAt: stepsAsOf, activityInProgress: activityLabel.muted,
                            arrival: arrival(moment, at: .evening, known: stepsAsOf != nil, page: page))
            case .lightsOut:
                if let line = page.tonightBedtime(wakeMinute: ring.wakeMinute) {
                    TonightCard(line: line, wakeMinute: ring.wakeMinute,
                                evening: evening(page, today: today, minute: minute, now: now))
                }
            case .battery:
                if let line = tonightBattery(minute: minute, now: now) {
                    TonightBatteryRow(line: line)
                }
            }
            }
            }
        }
        }
    }

    /// The day tonight belongs to: after midnight, until the wake-up time, still the evening before, as for the tags.
    private func evening(_ page: DayPage, today: String, minute: Int, now: Date) -> String {
        TagComparison.tagDay(page: page.iso, today: DashboardDates.wallDay(now) ?? today,
                             minuteOfDay: minute, wakeMinute: ring.wakeMinute).day
    }

    /// The ring's battery for the evening card and the night page: its level, and "enough through morning"
    /// when the battery card's estimate, counted from its last reading, still lasts until the wake-up time.
    func tonightBattery(minute: Int, now: Date) -> String? {
        let battery = dash.index?.battery
        // Both on the ring's wall clock: its times are not real instants.
        let since = battery?.minutesSinceLastReading(now: now)
        return TodayMoment.batteryLine(percent: battery?.lastPercent ?? ring.lastSync?.battery,
                                       hoursLeft: battery?.hoursLeft, minutesSinceReading: since,
                                       minutesToWake: TodayMoment.minutesUntil(ring.wakeMinute, from: minute))
    }

    /// When today's steps were last read from the ring, for today's page only, and only when that read
    /// was today (the Activity card's "As of" and its "not synced yet" shading). It is the read that the page's own steps
    /// come from: the ring's newest one can be there a moment before its steps are.
    func todaysStepsReadAt(_ page: DayPage, today: String) -> Date? {
        guard let read = dash.pageData.stepsReadAt,
              DashboardWording.stepsAsOfShown(readDay: DashboardDates.wallDay(read), day: page.iso, today: today)
        else { return nil }
        return read
    }

    // MARK: this phone's short summary

    /// The three scores, the note and the 7 days from this phone's short summary, until the dashboard is read:
    /// the same hero as there.
    @ViewBuilder func summaryCards(_ s: TodaySummary, heading: String = "Today", proxy: ScrollViewProxy) -> some View {
        if let day = s.latest {
            // Judged at the moment the summary was made, not now: an Activity score from 08:02 is a morning's
            // score ("In progress").
            let written = WallClock.clock(s.generatedAt) != nil ? String(s.generatedAt.prefix(10))
                                                                 : String(WallClock.isoMinute(Date()).prefix(10))
            let hour = WallClock.clock(s.generatedAt).flatMap { Int($0.prefix(2)) } ?? Int(DashboardDates.nowHour())
            let activityLabel = DashboardWording.scoreBand(day.activity, activityToday: day.date == written, hour: hour)
            ScoreHero(heading: heading,
                      scores: [
                          HeroScore(title: "Readiness", score: day.readiness, color: Metric.readiness,
                                    band: Self.heroBand(day.readiness)),
                          HeroScore(title: "Sleep", score: day.sleep, color: Metric.sleep,
                                    band: Self.heroBand(day.sleep)),
                          HeroScore(title: "Activity", score: day.activity, color: Metric.activity,
                                    band: activityLabel.muted ? activityLabel.text : Self.heroBand(day.activity),
                                    inProgress: activityLabel.muted,
                                    stepsSoFar: activityLabel.muted ? day.steps : nil),
                      ],
                      note: s.note)
            ScoreCard(title: "Readiness", score: day.readiness, ink: Metric.readinessInk,
                      label: Wording.band(day.readiness).rawValue, reason: day.insights.readiness,
                      footnote: day.calibrating ? "Still learning your 14-day average." : nil)
                .id("Readiness")
            ScoreCard(title: "Sleep", score: day.sleep, ink: Metric.sleepInk, label: Wording.band(day.sleep).rawValue,
                      reason: day.insights.sleep, footnote: sleepLine(day))
                .id("Sleep")
            ScoreCard(title: "Activity", score: day.activity, ink: Metric.activityInk, label: activityLabel.text,
                      reason: DashboardWording.activityInsight(day.insights.activity), footnote: nil,
                      stepsSoFar: TodayHeroWording.stepsSoFar(inProgress: activityLabel.muted, steps: day.steps))
                .id("Activity")
        } else if let note = s.note {
            NoteCard(note: note)
        }
        WeekStrip(days: s.days)
    }

    func sleepLine(_ d: TodaySummary.Day) -> String? {
        guard let w = d.sleepWindow, w.count == 2,
              let a = WallClock.shown(w[0]), let b = WallClock.shown(w[1]) else { return nil }
        return "In bed \(a) to \(b)"
    }

    // MARK: nothing yet

    @ViewBuilder var noneContent: some View {
        PageHeader(title: "Today", subtitle: nil)
        banners
        if ring.syncProblem != .dataFromNewerVersion { dreamCard }
        if ring.syncProblem == .dataFromNewerVersion {
            // The banner says it: nothing loads and a sync can't start, so no other advice.
            EmptyView()
        } else {
            // Nothing to fetch, only the ring to find or sync, or the first night to wait for.
            dayNotice(FirstSetup.firstDay(hasRing: ring.hasRing, sync: ring.firstSync), spinning: ring.isSyncing)
            if !ring.hasRing {
                SetupMainButton(FirstSetup.haveRing) { ring.startWithRing() }
                SetupSecondButton(ExampleMorning.open) { showingExample = true }
                    .sheet(isPresented: $showingExample) { ExampleMorningSheet() }
                    .opensSheet(showingExample)
            }
        }
    }

    func footer(lastSync: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lastSync {
                Text(lastSync)
            }
            Text("Scores are simple documented estimates, not any ring maker's own. Sleep stages come from the ring.")
            Text(Wording.notMedical)
        }
        .font(.footnote)
        .foregroundStyle(Ink.secondary)
        .padding(.horizontal, 4)
        .padding(.top, Space.s)
        // Room below the last line, inside the view that "end" scrolls to, so the page always ends with
        // clear space above the floating tab bar.
        .padding(.bottom, Space.xl)
    }

    // MARK: sample mode

    /// Sample mode only: the explainer card a screenshot opens over the top of Today ("card-readiness",
    /// "card-hrv"). Always nil outside sample mode.
    var demoExplainer: Explainer? {
        guard model.isDemo else { return nil }
        switch model.demoScreen ?? "" {
        case "card-readiness": return .readiness
        case "card-hrv": return .hrv
        default: return nil
        }
    }

    /// Sample mode only: scroll to one part of Today for a screenshot.
    func demoScroll(_ proxy: ScrollViewProxy) async {
        if model.isDemo, ["ask", "ask-declined", "ask-numbers"].contains(model.demoScreen) {
            for _ in 0..<30 where dash.index == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            asking = true
        }
        if model.isDemo, model.demoScreen.flatMap(ExperimentsList.Demo.init(rawValue:)) != nil {
            for _ in 0..<30 where dash.index == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            showExperiments = true
        }
        guard model.isDemo, let screen = model.demoScreen,
              ["note", "scores", "folded", "drift", "night", "sleep-need", "vitals", "activity", "activity-today", "activity-birds", "workouts", "day", "timeline", "tags", "end", "evening-tags", "all-tags",
               "chart-stages", "chart-overnight-hr", "chart-steps", "chart-sleep-need"]
                  .contains(screen)
        else { return }
        for _ in 0..<30 where dash.page == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if ["activity", "activity-birds", "workouts", "day", "timeline", "chart-steps"].contains(screen) {
            // A whole day: yesterday. This morning's today has only begun (the sample sync is at 07:42),
            // as it would on a real phone at that hour.
            let today = dash.page?.iso
            dash.move(-1, store: ring.dashboardStore)
            for _ in 0..<30 where dash.shownPage == nil || dash.shownPage?.iso == today {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        try? await Task.sleep(for: .milliseconds(400))
        switch screen {
        case "end", "evening-tags", "all-tags": proxy.scrollTo("end", anchor: .bottom)
        // The score cards from the Readiness card down (the hero, now with the vitals strip, is too tall
        // to keep in view as well).
        case "scores", "folded": proxy.scrollTo("Readiness", anchor: .top)
        case "note": proxy.scrollTo("Sleep", anchor: .top)
        // Today so far: the steps "As of 07:42" (the sample sync) and 07:42 to 10:15 (this screen's sample
        // "now") shaded as not synced yet.
        case "activity-today", "activity-birds": proxy.scrollTo("activity", anchor: .top)
        // Sleep debt, Regularity and the last 14 nights, inside the Last night card.
        case "sleep-need": proxy.scrollTo("sleep-need", anchor: .center)
        // They come once their card is there, so the card is brought in first.
        case "workouts":
            proxy.scrollTo("activity", anchor: .bottom)
            try? await Task.sleep(for: .seconds(1))
            proxy.scrollTo("workouts", anchor: .center)
        default: proxy.scrollTo(screen, anchor: .top)
        }
        // The large-text shots (08f): each chart from its title down. The cards above are laid out lazily and
        // grow at large text sizes once they are measured, so the first scroll can stop short: scroll again.
        // Daily tags (10a2) the same way.
        if screen.hasPrefix("chart-") || screen == "tags" {
            try? await Task.sleep(for: .milliseconds(600))
            proxy.scrollTo(screen, anchor: .top)
        }
    }
}

/// The bar's title once the day header has scrolled away: the day, which also opens the list of days.
/// Nothing at all while the header is on screen. It always sits in the same toolbar item, so showing it
/// never rebuilds the page under it (the scroll position stays).
struct BarDayTitle: View {
    let shown: Bool
    let title: String
    let menu: Bool
    @ObservedObject var dash: DashboardModel
    let store: PhoneRingStore?

    var body: some View {
        if shown {
            if menu {
                Menu {
                    Picker("Day", selection: Binding(get: { dash.selected ?? "" },
                                                     set: { dash.choose($0, store: store) })) {
                        ForEach(dash.days.reversed(), id: \.self) { iso in
                            Text(DashboardWording.dayTitle(iso, today: dash.today ?? iso)).tag(iso)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Ink.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .tint(Ink.primary)
                .accessibilityLabel("Day shown")
                .accessibilityValue(title)
            } else {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

/// The hero's shape without a score, whose taps open nothing.
private struct EmptyHero: View {
    var heading = ""
    let band: String

    var body: some View {
        ScoreHero(heading: heading,
                  scores: [
                      HeroScore(title: "Readiness", score: nil, color: Metric.readiness, band: band),
                      HeroScore(title: "Sleep", score: nil, color: Metric.sleep, band: band),
                      HeroScore(title: "Activity", score: nil, color: Metric.activity, band: band),
                  ],
                  note: nil)
            .allowsHitTesting(false)
    }
}

/// In place of the day's cards while the page waits for the check-in. It is given nothing of the day's, so it looks the
/// same whatever the scores are: a redacted card still draws its rings, bars and colours.
struct CoveredCards: View {
    var body: some View {
        EmptyHero(band: "Covered").redacted(reason: .placeholder).accessibilityHidden(true)
    }
}

/// While the first read runs: the hero and a score card's shapes, gently pulsing, never a bare
/// spinner. VoiceOver hears the one sentence.
struct LoadingCards: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            // The real hero takes its place as soon as the day is read, and would close a card opened from this one.
            EmptyHero(heading: text, band: "Loading")
            VStack(alignment: .leading, spacing: Space.l) {
                ScoreHeader(title: "Readiness", score: nil, ink: Ink.secondary, label: "Loading")
                Text("Your scores and what shaped them appear here in a moment.")
                    .font(DashFont.body)
                ContributorRow(name: "Resting heart rate", value: 80, color: Surface.track)
                ContributorRow(name: "HRV balance", value: 80, color: Surface.track)
            }
            .dashCard()
        }
        .redacted(reason: .placeholder)
        .modifier(LoadingPulse())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// One of the short summary's three scores: the same header as the phone's score cards, and its reason.
struct ScoreCard: View {
    let title: String
    let score: Int?
    let ink: Color
    let label: String
    let reason: String?
    let footnote: String?
    var stepsSoFar: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ScoreHeader(title: title, score: score, ink: ink, label: label, stepsSoFar: stepsSoFar)
            if let r = reason {
                Text(Wording.forScreen(r))   // arrives worded ("7h 05m"): the phone's own gap
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let f = footnote {
                Text(f).font(.footnote).foregroundStyle(Ink.secondary)
            }
        }
        .dashCard()
        .accessibilityElement(children: .combine)
    }
}

/// The morning note on its own, for a summary with a note but no scores yet.
struct NoteCard: View {
    let note: TodaySummary.Note

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Morning note").font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            Text(Wording.forScreen(note.text)).font(DashFont.body).foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(Wording.noteAuthor(note))
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
            if note.newerData {
                Text("Newer data arrived after this note was written. The scores above show the latest.")
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
            }
        }
        .dashCard()
    }
}

/// The short summary's last 7 days: Readiness and Sleep as two lines, named in the title row (no legend dots).
struct WeekStrip: View {
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let days: [TodaySummary.Day]
    /// The chart's width, for the dates that fit under it (`dayAxis`).
    @State var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 140

    /// One line, broken where a day has no score. `offset` keeps the two lines' segments apart.
    func line(_ value: (TodaySummary.Day) -> Int?, offset: Int) -> [LinePoint<String>] {
        var out: [LinePoint<String>] = []
        var segment = offset
        for (k, d) in days.enumerated() {
            if let v = value(d) {
                out.append(LinePoint(id: k, x: WallClock.shortDay(d.date), y: Double(v), segment: segment))
            } else if let last = out.last, last.segment == segment {
                segment += 1
            }
        }
        return out
    }

    var body: some View {
        let readiness = line({ $0.readiness }, offset: 0)
        let sleep = line({ $0.sleep }, offset: 1_000)
        let labels = days.map { WallClock.shortDay($0.date) }
        let lowest = (readiness + sleep).map(\.y).min() ?? 50
        let lo = max(0, min(50, ((lowest - 10) / 10).rounded(.down) * 10))
        let spoken: String = (readiness.map { p -> String in "\(p.x) Readiness \(Int(p.y))" }
            + sleep.map { p -> String in "\(p.x) Sleep \(Int(p.y))" }).joined(separator: ", ")
        DashCard(title: "Last 7 days") {
            if readiness.isEmpty && sleep.isEmpty {
                EmptyState("No scores yet.")
            } else {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(spacing: 0) {
                        Text("Readiness").foregroundStyle(Metric.readinessInk)
                        Text("  ·  ").foregroundStyle(Ink.secondary)
                        Text("Sleep").foregroundStyle(Metric.sleepInk)
                    }
                    .font(DashFont.moduleTitle)
                    .accessibilityHidden(true)
                    Chart {
                        DashLine(points: readiness, color: Metric.readiness)
                        DashLine(points: sleep, color: Metric.sleep)
                    }
                    .chartXScale(domain: labels)
                    .chartYScale(domain: lo...100)
                    .chartXAxis { dayAxis(labels, chartWidth: chartWidth, text: axisText) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                    .chartYAxis { dashYAxis(threeTicks(lo...100), text: axisText) { DashboardWording.number($0, decimals: 0) } }
                    .frame(height: chartHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Readiness and Sleep over the last 7 days")
                    .accessibilityValue(spoken)
                    ChartCaption(DashboardWording.Caption.weekStrip)
                }
            }
        }
    }
}

// MARK: - Score revision notice & smart nudges

private struct ScoreRevisionNoticeCard: View {
    let revision: ScoreRevision
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: Space.s) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(DashFont.body)
                    .foregroundStyle(Metric.sleepInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(revision.headline)
                        .font(DashFont.body.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(revision.reasonLine)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.xs)
                Image(systemName: "chevron.right")
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashCard()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows what changed between syncs.")
    }
}

private struct ScoreRevisionSheet: View {
    let revision: ScoreRevision
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    Text(revision.headline)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                    Text(revision.reasonLine)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Grid(alignment: .leading, horizontalSpacing: Space.l, verticalSpacing: Space.s) {
                        GridRow {
                            Text("Measurement").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                            Text("Previous").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                            Text("Updated").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                        }
                        ForEach(revision.rows) { row in
                            GridRow {
                                Text(row.label).font(DashFont.body).foregroundStyle(Ink.secondary)
                                Text(row.previousValue).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                                Text(row.updatedValue).font(DashFont.body.monospacedDigit().weight(.semibold)).foregroundStyle(Ink.primary)
                            }
                        }
                    }
                    .dashCard()
                    ChartCaption("Recorded at \(ClockText.shown(revision.previous.recordedAt)), updated at \(ClockText.shown(revision.updatedAt)). Stored only on this iPhone.")
                }
                .padding(Space.l)
            }
            .dashPage()
            .navigationTitle("Why this score changed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct SmartNudgeRow: View {
    let nudge: SmartNudge

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: nudge.symbol)
                .font(DashFont.body)
                .foregroundStyle(Status.fairInk)
            Text(nudge.message)
                .font(DashFont.caption)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashCard()
    }
}

// MARK: - Interactive daily timeline

private struct DailyTimelineCard: View {
    let page: DayPage
    let readsTags: Bool
    var onScrub: () -> Void = {}

    /// The crosshair's hour (0 to 24), from the chart's own selection, as on the other day charts: a drag
    /// that starts on the chart still scrolls the page.
    @State private var scrubHour: Double? = nil
    private var scrubMinute: Int? { scrubHour.map { Int((max(0.0, min(23.98, $0)) * 60.0).rounded()) } }
    @State private var tagsForDay: [TagKind] = []
    @ScaledMetric(relativeTo: .body) private var chartHeight: CGFloat = 110

    private var timeline: DailyTimeline {
        let wakeMinute: Int? = page.night.map { n in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: n.end)
            return (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
        let hrPts = page.dayHR.map { p -> TimelinePoint in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: p.time)
            return TimelinePoint(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), value: p.value)
        }
        let stressPts = page.stress.map { p -> TimelinePoint in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: p.time)
            return TimelinePoint(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), value: p.value)
        }
        return DailyTimelineBuilder.build(
            wakeMinute: wakeMinute,
            asleepMinutes: page.night?.asleep,
            hourlySteps: page.hourly,
            dayHR: hrPts,
            dayStress: stressPts,
            tags: tagsForDay
        )
    }

    var body: some View {
        let tl = timeline
        if tl.hasContent {
            let maxStep = max(500.0, Double(tl.hourlySteps.max() ?? 0))
            DashCard(title: "Daily timeline") {
                VStack(alignment: .leading, spacing: Space.m) {
                    if let m = scrubMinute {
                        Text(tl.reading(at: m).summaryLine)
                            .font(DashFont.caption.monospacedDigit())
                            .foregroundStyle(Ink.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ChartCaption("Drag across the timeline to inspect heart rate, stress and steps.")
                    }

                    Chart {
                        ForEach(0..<24, id: \.self) { h in
                            if h < tl.hourlySteps.count, tl.hourlySteps[h] > 0 {
                                let norm = min(100.0, Double(tl.hourlySteps[h]) / maxStep * 85.0)
                                RectangleMark(
                                    xStart: .value("Hour", Double(h) + 0.15),
                                    xEnd: .value("Hour", Double(h) + 0.85),
                                    yStart: .value("Level", 0.0),
                                    yEnd: .value("Level", norm)
                                )
                                .foregroundStyle(Metric.activity.opacity(0.32))
                                .cornerRadius(2)
                            }
                        }
                        ForEach(Array(tl.stressPoints.enumerated()), id: \.offset) { _, p in
                            PointMark(
                                x: .value("Hour", Double(p.minuteOfDay) / 60.0),
                                y: .value("Level", min(100.0, p.value))
                            )
                            .foregroundStyle(Metric.stress)
                            .symbolSize(24)
                        }
                        ForEach(Array(tl.hrPoints.enumerated()), id: \.offset) { _, p in
                            let normHR = max(0.0, min(100.0, (p.value - 40.0) / 140.0 * 100.0))
                            LineMark(
                                x: .value("Hour", Double(p.minuteOfDay) / 60.0),
                                y: .value("Level", normHR)
                            )
                            .foregroundStyle(Metric.heartRate)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                        }
                        if let m = scrubMinute {
                            RuleMark(x: .value("Selected", Double(m) / 60.0))
                                .foregroundStyle(Ink.primary.opacity(0.65))
                                .lineStyle(StrokeStyle(lineWidth: 1.5))
                        }
                    }
                    .chartXScale(domain: 0.0...24.0)
                    .chartYScale(domain: 0.0...100.0)
                    .chartYAxis(.hidden)
                    .chartXAxis {
                        AxisMarks(values: [0, 6, 12, 18, 24]) { val in
                            AxisValueLabel {
                                if let h = val.as(Int.self) {
                                    Text(ClockText.hour(h == 24 ? 0 : h))
                                        .font(DashFont.axis)
                                        .foregroundStyle(Ink.secondary)
                                }
                            }
                        }
                    }
                    .frame(height: chartHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Daily timeline of heart rate, steps and stress")
                    .accessibilityValue(tl.events.isEmpty
                        ? "Readings recorded through the day."
                        : tl.events.map { "\($0.timeLabel) \($0.title)" }.joined(separator: ", "))
                    .chartXSelection(value: $scrubHour)
                    .onChange(of: scrubHour) { _, new in
                        if new != nil { onScrub() }
                    }

                    ChartCaption("Heart rate, hourly steps and stress from midnight to midnight.")

                    HStack(spacing: Space.m) {
                        Label("HR", systemImage: "heart.fill").foregroundStyle(Metric.heartRateInk)
                        Label("Steps", systemImage: "figure.walk").foregroundStyle(Metric.activityInk)
                        Label("Stress", systemImage: "waveform.path.ecg").foregroundStyle(Metric.stressInk)
                    }
                    .font(DashFont.caption)

                    if !tl.events.isEmpty {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            ForEach(tl.events) { ev in
                                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                    Text(ev.timeLabel)
                                        .font(DashFont.caption.monospacedDigit())
                                        .foregroundStyle(Ink.secondary)
                                        .fixedSize()
                                        .frame(minWidth: ClockText.style == .hours12 ? 62 : 44, alignment: .leading)
                                    Image(systemName: ev.kind.symbol)
                                        .font(DashFont.caption)
                                        .foregroundStyle(Ink.secondary)
                                        .frame(width: 16)
                                    Text(ev.detail.map { "\(ev.title) (\($0))" } ?? ev.title)
                                        .font(DashFont.body)
                                        .foregroundStyle(Ink.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }

                    if !tl.loggedTags.isEmpty {
                        ChartCaption("Logged tags: \(tl.loggedTags.map(\.label).joined(separator: ", ")).")
                    }
                }
            }
            .onAppear { loadTags() }
            .onChange(of: page.iso) { _, _ in
                scrubHour = nil
                loadTags()
            }
        }
    }

    private func loadTags() {
        guard readsTags else { tagsForDay = []; return }
        if let log = DayTagStore.read().shownLog {
            tagsForDay = TagKind.allCases.filter { log.tags(on: page.iso).contains($0) }
        } else {
            tagsForDay = []
        }
    }
}

// MARK: - Morning check-in

enum MorningCheckInStore {
    static func url() throws -> URL {
        try RingFolder.file(MorningCheckInFile.name)
    }

    static func read() -> MorningCheckInFile.Contents {
        guard let file = try? url() else { return .unreadable }
        return MorningCheckInFile.read(file)
    }
}

private struct MorningCheckInCard: View {
    let day: String
    let trends: [TrendDay]
    let saves: Bool
    let readsFile: Bool
    /// Today's numbers are covered until this card is answered or skipped (CheckInFirst).
    var waiting = false
    /// The page shows the day's Readiness.
    var scoreShown = false
    /// Tells Today what is known about the day's answer, after each read and each pick.
    var onAnswer: (CheckInFirst.Answer) -> Void = { _ in }
    var onSkip: () -> Void = {}

    @EnvironmentObject private var ring: RingSyncModel
    @State private var contents: MorningCheckInFile.Contents? = nil
    @State private var saveFailed = false
    /// Open again after an answer, to change it.
    @State private var changing = false
    /// For `CheckInFirst.order`. Until iOS has said that there is no widget, there may be one.
    @State private var widget = true
    @AppStorage(CheckInFirst.openDayKey) private var scoresOpenDay = ""
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The four answers side by side; at the accessibility text sizes one under the other, where a word would not fit
    /// a quarter of the card.
    private var answers: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.s)) : AnyLayout(HStackLayout(spacing: Space.s))
    }

    private var readinessByDay: [String: Int] {
        var out: [String: Int] = [:]
        for t in trends {
            if let r = t.readiness { out[t.iso] = r }
        }
        return out
    }

    var body: some View {
        DashCard(title: "Morning check-in") {
            if let contents, let log = contents.shownLog, let answered = log.feeling(on: day), !changing {
                EndsRow {
                    Label("This morning: \(answered.label)", systemImage: answered.symbol)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                } trailing: {
                    Button("Change") { changing = true }
                        .font(DashFont.caption.weight(.semibold))
                }
            } else if let contents, let log = contents.shownLog {
                VStack(alignment: .leading, spacing: Space.m) {
                    if let notice = contents.notice {
                        ChartCaption(notice)
                    }
                    ChartCaption(CheckInFirst.prompt)
                    answers {
                        ForEach(MorningFeeling.allCases) { feeling in
                            let selected = log.feeling(on: day) == feeling
                            Button {
                                pick(feeling)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: feeling.symbol)
                                        .font(DashFont.body)
                                    Text(feeling.label)
                                        .font(DashFont.caption.weight(selected ? .semibold : .regular))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(selected ? Ink.onProminent : Ink.primary)
                                .background(selected ? Surface.prominent : Surface.track,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    if let agreement = CheckInAgreement.evaluate(log: log, readinessByDay: readinessByDay) {
                        Text(agreement.summaryLine)
                            .font(DashFont.caption)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !log.days.isEmpty {
                        ChartCaption("Log at least \(CheckInAgreement.minPairedDays) mornings to see how Readiness lines up with how you feel.")
                    }
                    if saveFailed {
                        ChartCaption("That check-in could not be saved. Try again.")
                    }
                    if waiting {
                        ChartCaption(CheckInFirst.waitingLine)
                        Button(CheckInFirst.skip) { onSkip() }
                            .font(DashFont.body)
                            .frame(minHeight: 44)
                            .accessibilityHint(CheckInFirst.spokenCovered)
                    }
                }
            } else if contents == .unreadable {
                VStack(alignment: .leading, spacing: Space.s) {
                    ChartCaption("Your check-ins could not be read just now.")
                    Button("Try again") { load() }
                        .font(DashFont.body)
                }
            }
        }
        .onAppear { load() }
        .task(id: scenePhase) {
            widget = true
            guard waiting else { return }
            let placed = await PlacedWidget.exists()
            if !Task.isCancelled { widget = placed }
        }
        // A new day (midnight with the app open) reads again, so Today learns that day's answer; and so does a restored
        // backup that added answers.
        .onChange(of: day) { _, _ in load() }
        .onChange(of: ring.entriesVersion) { _, _ in load() }
    }

    private func load() {
        saveFailed = false
        contents = readsFile ? MorningCheckInStore.read() : .none
        report()
    }

    private func report() {
        guard let log = contents?.shownLog else { return onAnswer(.unreadable) }
        onAnswer(log.feeling(on: day) == nil ? .notYet : .answered)
    }

    private func pick(_ feeling: MorningFeeling) {
        // To what the file has now: a restored backup may have added answers since the card read it.
        guard let was = saves ? MorningCheckInStore.read() : contents, var log = was.shownLog else {
            saveFailed = true
            return
        }
        log.select(feeling, on: day, order: CheckInFirst.order(day: day, covered: waiting, scoreShown: scoreShown,
                                                               openDay: scoresOpenDay, widget: widget))
        changing = false
        guard saves else {
            contents = .log(log)
            saveFailed = false
            report()
            return
        }
        do {
            try MorningCheckInFile.save(log, to: try MorningCheckInStore.url(), was: was)
            contents = .log(log)
            saveFailed = false
            report()
        } catch {
            saveFailed = true
        }
    }
}
