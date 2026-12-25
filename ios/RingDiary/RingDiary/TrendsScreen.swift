import Charts
import RingDiaryCore
import SwiftUI

/// The Trends tab: the last 7 or 30 days with data, as three cards. Scores (three small rows),
/// Recovery (resting heart rate, HRV, skin temperature, blood oxygen, each against its 14-day range),
/// and Stress and steps. The same values as the Mac's trend charts. Above them, once there is a week to
/// show, the "Last week" card (WeekReviewCard).
struct TrendsScreen: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var dash: DashboardModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @Environment(\.units) private var unitSystem
    @State var range = 7
    @State var scrolled = false
    @State private var showDreams = false
    private var showsSampleDreams: Bool { model.isDemo && model.demoScreen == "dream-diary" }

    /// What last week's read depends on: new data, a new day, and whether the app is in front (a read
    /// starts only then). A struct, because a mixed array literal would not be Equatable.
    struct WeekLoadKey: Equatable {
        let version: Int
        let today: String?
        let active: Bool
    }

    /// The week end while the card shows its rows (the week is ready and has enough days), else nil.
    private var shownWeek: String? {
        // Covered by Privacy mode, the week's rows are not shown, so the week is not marked as read (P2).
        guard !privacyMode, let week = dash.week, week.enoughDays, ring.weekSettled(week.weekEnd) else { return nil }
        return week.weekEnd
    }

    private var pageSubtitle: String? {
        // No day list yet: while a sync runs, the header's spinner gets the words Today uses for it, so
        // it never turns alone.
        guard dash.index != nil else { return ring.isSyncing ? "Your ring is syncing…" : nil }
        if ring.isSyncing, let stage = ring.syncStageLabel { return stage }
        let span = range == 7 ? "The last 7 days with data" : "The last 30 days with data"
        if ring.source(macSummary: model.summary) == .mac {
            return "From this phone · " + span
        }
        return span
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        // The page's own large title, as on Today: nothing depends on how the system
                        // draws a large title, which left an empty band at the top of this tab.
                        PageHeader(title: "Trends", subtitle: pageSubtitle, updating: ring.isSyncing)
                        // Why the last sync did not finish, as on Today: a pull down here starts one too.
                        if let problem = ring.syncProblemText {
                            Banner(text: problem, symbol: "link")
                        }
                        if let week = dash.week {
                            WeekReviewCard(review: week, settled: ring.weekSettled(week.weekEnd),
                                           openMore: model.isDemo ? (model.demoScreen == "trends-week"
                                               || model.demoScreen == "trends-week-more") : nil)
                                .privacyCover(privacyMode)
                        }
                        if let index = dash.index {
                            Picker("Range", selection: $range) {
                                Text("7 days").tag(7)
                                Text("30 days").tag(30)
                            }
                            .pickerStyle(.segmented)
                            content(index)
                                .privacyCover(privacyMode)
                        } else if ring.syncProblem == .dataFromNewerVersion {
                            // The banner above already says why and what to do; nothing loads, so no card.
                            EmptyView()
                        } else if dash.failed || ring.syncProblem == .cannotOpenData {
                            DashCard(title: "Trends") {
                                EmptyState(TodayView.readFailed, symbol: "chart.line.uptrend.xyaxis")
                            }
                        } else if ring.phoneHasData || ring.isSyncing || dash.busy {
                            LoadingCards(text: (dash.busy || ring.isSyncing) ? "Your ring is syncing…" : "Reading your ring data…")
                        } else {
                            DashCard(title: "Trends") {
                                EmptyState("No trends yet. They fill in as the ring records more days.",
                                           symbol: "chart.line.uptrend.xyaxis")
                            }
                        }
                        // Whatever the last days hold: both are about older nights too. Neither shows a reading.
                        if ring.syncProblem != .dataFromNewerVersion {
                            DreamDiaryCard(forced: showsSampleDreams) { showDreams = true }
                            if ring.phoneHasData && ring.syncProblem != .cannotOpenData || model.isDemo { TreeRingCard() }
                        }
                    }
                    .padding(.top, Space.xs)
                    .padding(.bottom, Space.xxl + Space.xl)
                }
                .dashPage()
                .onAppear { if !showsSampleDreams { DreamDiaryModel.shared.load(sample: model.isDemo) } }
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top > 44
                } action: { _, isScrolled in
                    scrolled = isScrolled
                }
                .refreshable {
                    await PullToSync.run(summary: model, dash: dash, ring: ring)
                }
                .task(id: WeekLoadKey(version: ring.phoneDataVersion, today: dash.index?.today,
                                      active: scenePhase == .active)) {
                    // A read of last week starts only while the app is in front.
                    guard scenePhase == .active else { return }
                    dash.loadWeek(store: ring.dashboardStore)
                }
                .task(id: shownWeek) {
                    // The card showed this week's rows: remembered here, never while the body is drawn.
                    guard let end = shownWeek else { return }
                    ring.markWeekSeen(end)
                }
                .task {
                    // Sample mode only: the lower cards, the lower half of Recovery, or the open "More
                    // about last week", for a screenshot. It waits, up to 3 seconds, for the days and for
                    // last week, so a card that arrives in that time does not move the anchor down; the
                    // limit keeps the shot working when there is no week.
                    guard model.isDemo, let screen = model.demoScreen,
                          screen == "trends-day" || screen == "trends-recovery" || screen == "trends-30"
                            || screen == "trends-week-more" || screen == "trends-scores"
                            || screen == "trends-scores-low"
                    else { return }
                    // "trends-30": the 30-day charts, for the shot that checks their date labels.
                    if screen == "trends-30" { range = 30 }
                    for _ in 0..<30 where dash.index == nil || dash.week == nil {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    try? await Task.sleep(for: .milliseconds(400))
                    if screen == "trends-scores-low" {
                        proxy.scrollTo("trends-scores", anchor: .bottom)   // the Activity row and its axis
                        return
                    }
                    proxy.scrollTo(screen == "trends-30" ? "trends-recovery" : screen, anchor: .top)
                }
            }
            .onChange(of: ring.requestedDreams, initial: true) { _, requested in
                guard requested else { return }
                // Where the diary's card is hidden too: the banner is the only thing to do then.
                showDreams = ring.syncProblem != .dataFromNewerVersion
                ring.requestedDreams = false
            }
            .navigationDestination(isPresented: $showDreams) {
                DreamDiaryPage(trends: dash.index?.trends ?? [], sample: model.isDemo)
            }
            .task {
                // Sample mode only: the diary with two made-up dreams, for a screenshot.
                guard showsSampleDreams else { return }
                for _ in 0..<30 where dash.index == nil { try? await Task.sleep(for: .milliseconds(100)) }
                guard let days = dash.index?.trends.suffix(2).map(\.iso), days.count == 2 else { return }
                DreamDiaryModel.shared.showSample([
                    Dream(id: "\(days[1])-074100", day: days[1], minute: 461,
                          text: "A train that ran along the sea. Everyone on board knew the song.", recorded: false),
                    Dream(id: "\(days[0])-073200", day: days[0], minute: 452, text: "", recorded: true),
                ])
                showDreams = true
            }
            .navigationTitle(scrolled ? "Trends" : "")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// Sample mode's "trends-scores-low" only: the last days' Activity as 80, 5, 70 and today's 1 so far, so
    /// the picture shows today's hollow dot inside the row. Otherwise the days as they are.
    private func sampleLowActivity(_ days: [TrendDay]) -> [TrendDay] {
#if DEBUG && targetEnvironment(simulator)
        guard model.isDemo, model.demoScreen == "trends-scores-low" else { return days }
        var days = days
        for (k, score) in zip(days.indices.suffix(4), [80, 5, 70, 1]) { days[k].activity = score }
        return days
#else
        return days
#endif
    }

    @ViewBuilder func content(_ index: DashboardIndex) -> some View {
        let shown = sampleLowActivity(Array(index.trends.suffix(range)))
        // Today is still in progress until its steps were read at or after 21:00 (the same rule as the
        // score's band on Today): judged by the time of the read, not the clock now.
        let todayInProgress = DashboardWording.activityInProgress(day: index.today, today: index.today,
                                                                  stepsReadAt: ring.stepsAsOf)
        let activityInProgress = shown.last?.iso == index.today && shown.last?.activity != nil && todayInProgress
        // Today's steps are "so far" by the same rule (steps can come without a score).
        let stepsInProgress = shown.last?.iso == index.today && todayInProgress
        // 90 to 100 for ordinary nights (values of 95 to 98 then fill the chart instead of hugging its
        // top); lower, in steps of 5, only when a night needs it. Only the view changes, never a value.
        let spo2Low = min(90, (((shown.compactMap(\.spo2).min() ?? 90) - 2) / 5).rounded(.down) * 5)
        if shown.allSatisfy({ $0.sleep == nil && $0.readiness == nil && $0.activity == nil && $0.steps == nil
            && $0.restingHR == nil }) {
            DashCard(title: "Trends") {
                EmptyState("No trends yet. They fill in as the ring records more days.",
                           symbol: "chart.line.uptrend.xyaxis")
            }
        } else {
            ScoresTrendCard(days: shown, activityInProgress: activityInProgress)
                .id("trends-scores")
            DashCard(title: "Recovery") {
                TrendChart(title: "Resting heart rate", unit: "bpm", decimals: 0, color: Metric.heartRate,
                           ink: Metric.heartRateInk, days: shown, value: { $0.restingHR }, band: { $0.restingBand },
                           scale: .nice(minSpan: 12, step: 5), caption: DashboardWording.Caption.restingHRTrend,
                           info: .restingHeartRate)
                TrendChart(title: "HRV", unit: "ms", decimals: 0, color: Metric.hrv, ink: Metric.hrvInk,
                           days: shown, value: { $0.hrv }, band: { $0.hrvBand },
                           scale: .nice(minSpan: 20, step: 10), caption: DashboardWording.Caption.hrvTrend,
                           info: .hrv)
                let tempSystem = unitSystem
                TrendChart(title: "Skin temperature", unit: UnitFormatting.temperatureUnit(system: tempSystem),
                           decimals: 1, color: Metric.temperature,
                           ink: Metric.temperatureInk, days: shown,
                           value: { $0.temp.map { UnitFormatting.temperatureValue(celsius: $0, system: tempSystem) } },
                           band: {
                               guard let b = $0.tempBand else { return nil }
                               return UnitFormatting.temperatureValue(celsius: b.lowerBound, system: tempSystem)
                                   ... UnitFormatting.temperatureValue(celsius: b.upperBound, system: tempSystem)
                           },
                           scale: .nice(minSpan: tempSystem == .imperial ? 2.0 : 1.0,
                                        step: tempSystem == .imperial ? 1.0 : 0.5),
                           caption: DashboardWording.Caption.tempTrend,
                           info: .skinTemperature)
                    .id("trends-recovery")
                TrendChart(title: "Blood oxygen estimate", unit: "%", decimals: 0, color: Metric.spo2, ink: Metric.spo2Ink,
                           days: shown, value: { $0.spo2 }, band: { _ in nil },
                           scale: .fixed(spo2Low...100, ticks: [spo2Low, 100]),
                           caption: DashboardWording.Caption.spo2Trend, info: .bloodOxygen)
            }
            DashCard(title: hideStress ? "Steps" : "Stress and steps") {
                if !hideStress {
                    TrendChart(title: "Stress", unit: "", decimals: 0, color: Metric.stress, ink: Metric.stressInk,
                               days: shown, value: { $0.stress }, band: { _ in nil },
                               scale: .fixed(0...100, ticks: [0, 50, 100]), caption: DashboardWording.Caption.stressTrend,
                               info: .stress)
                }
                StepsTrend(days: shown, inProgress: stepsInProgress)
            }
            .id("trends-day")
            let now = DashboardDates.fixedNow ?? Date()
            let clockDay = DashboardDates.wallDay(now) ?? index.today
            PersonalExperimentsCard(
                today: clockDay,
                lastNightIn: ring.lastNightIn(at: now),
                trends: index.trends,
                saves: !model.isDemo,
                readsFile: !model.isDemo
            )
            WeekendSleepCard(trends: index.trends)
            DataCoverageCard(trends: index.trends, throughISO: index.today)
        }
    }
}

// MARK: - Personal experiments

/// experiments.json next to ring.db and day-tags.json in Library/Application Support/Ring.
enum ExperimentStore {
    static func url() throws -> URL {
        try RingFolder.file(ExperimentFile.name)
    }

    static func read() -> ExperimentFile.Contents {
        guard let file = try? url() else { return .unreadable }
        return ExperimentFile.read(file)
    }
}

/// Intentional 14- or 28-day personal wellness experiments backed by existing Daily tags.
struct PersonalExperimentsCard: View {
    let today: String
    let lastNightIn: Bool
    let trends: [TrendDay]
    let saves: Bool
    let readsFile: Bool

    @State private var contents: ExperimentFile.Contents? = nil
    @State private var tagLog: DayTagLog = DayTagLog()
    @State private var saveFailed = false
    @State private var showPicker = false
    @State private var chosenDays = 14
    /// The experiment whose Remove was tapped, waiting for the confirmation.
    @State private var removing: PersonalExperiment? = nil

    private var nights: [TagComparison.Night] {
        trends.map { TagComparison.Night(day: $0.iso, inBedMinutes: $0.nightMinutes, restingHR: $0.restingHR) }
    }

    var body: some View {
        DashCard(title: "Personal experiments") {
            if let contents, let log = contents.shownLog {
                VStack(alignment: .leading, spacing: Space.m) {
                    if contents.isDamaged {
                        ChartCaption(ExperimentEvaluator.damagedNotice)
                    }
                    if log.experiments.isEmpty {
                        ChartCaption("Pick one habit to test over 14 or 28 days using your Daily tags on Today.")
                    } else {
                        ForEach(log.experiments) { exp in
                            experimentRow(exp)
                        }
                    }
                    if saveFailed {
                        ChartCaption(ExperimentEvaluator.saveFailedNotice)
                    }
                    DisclosureGroup(isExpanded: $showPicker) {
                        VStack(alignment: .leading, spacing: Space.s) {
                            Picker("Length", selection: $chosenDays) {
                                Text("14 days").tag(14)
                                Text("28 days").tag(28)
                            }
                            .pickerStyle(.segmented)
                            ForEach(ExperimentTemplate.curated) { tpl in
                                Button {
                                    startExperiment(tpl)
                                } label: {
                                    HStack(spacing: Space.s) {
                                        Image(systemName: tpl.tag.symbol)
                                            .foregroundStyle(Metric.sleepInk)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tpl.title)
                                                .font(DashFont.body)
                                                .foregroundStyle(Ink.primary)
                                            Text(tpl.prompt)
                                                .font(DashFont.caption)
                                                .foregroundStyle(Ink.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer(minLength: Space.xs)
                                        Text("Start")
                                            .font(DashFont.caption.weight(.semibold))
                                            .foregroundStyle(Metric.sleepInk)
                                    }
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, Space.s)
                    } label: {
                        Text(log.experiments.isEmpty ? "Start an experiment" : "Start another experiment")
                            .font(DashFont.body)
                            .foregroundStyle(Ink.primary)
                    }
                }
            } else if contents == .unreadable {
                VStack(alignment: .leading, spacing: Space.s) {
                    ChartCaption(ExperimentEvaluator.unreadableNotice)
                    Button("Try again") { load() }
                        .font(DashFont.body)
                }
            }
        }
        .onAppear { load() }
        .confirmationDialog("Remove this experiment?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let id = removing?.id { mutate { $0.remove(id: id) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Your daily tags stay as they are.")
        }
    }

    private func experimentRow(_ exp: PersonalExperiment) -> some View {
        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: tagLog,
            nights: nights,
            today: today,
            lastNightIn: lastNightIn
        )
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                Label(exp.title, systemImage: exp.tag.symbol)
                    .font(DashFont.body.weight(.semibold))
                    .foregroundStyle(Ink.primary)
                Spacer(minLength: Space.s)
                Text(outcome.confidence.label)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
            }
            Text(outcome.progressLine)
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(outcome.summaryLine)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(outcome.detailNote)
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.m) {
                if !outcome.isComplete {
                    Button("Finish") {
                        mutate { $0.finish(id: exp.id, on: today) }
                    }
                    .font(DashFont.caption.weight(.semibold))
                }
                Button("Remove", role: .destructive) {
                    removing = exp
                }
                .font(DashFont.caption)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, Space.xs)
    }

    private func load() {
        saveFailed = false
        if readsFile {
            contents = ExperimentStore.read()
            tagLog = DayTagStore.read().shownLog ?? DayTagLog()
        } else {
            contents = ExperimentFile.Contents.none   // not `.none`, which is nil here: the card would stay empty
            tagLog = DayTagLog()
        }
    }

    private func startExperiment(_ template: ExperimentTemplate) {
        mutate { $0.start(tag: template.tag, title: template.title, startDay: today, targetDays: chosenDays) }
        showPicker = false
    }

    private func mutate(_ edit: (inout ExperimentLog) -> Void) {
        guard let was = contents, var log = was.shownLog else { return }
        edit(&log)
        guard saves else {
            contents = .log(log)
            saveFailed = false
            return
        }
        do {
            try ExperimentFile.save(log, to: try ExperimentStore.url(), was: was)
            contents = .log(log)
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }
}

// MARK: - Weekend vs weekday sleep

struct WeekendSleepCard: View {
    let trends: [TrendDay]

    private var summary: WeekendSleepSummary? {
        let timing: [SleepTimingDay] = trends.compactMap { d in
            guard let bed = d.bedtimeMinute, let wake = d.wakeMinute, let mins = d.nightMinutes else { return nil }
            return SleepTimingDay(iso: d.iso, bedtimeMinute: bed, wakeMinute: wake,
                                  inBedMinutes: mins, asleepMinutes: d.asleepMinutes)
        }
        return WeekendSleepComparison.compute(days: timing)
    }

    var body: some View {
        if let s = summary {
            DashCard(title: "Weekdays vs weekends") {
                VStack(alignment: .leading, spacing: Space.m) {
                    Text(s.summaryLine)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Grid(alignment: .leading, horizontalSpacing: Space.m, verticalSpacing: Space.xs) {
                        GridRow {
                            Text("")
                            Text("Weekdays").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                            Text("Weekends").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                        }
                        GridRow {
                            Text("Bedtime").font(DashFont.body).foregroundStyle(Ink.secondary)
                            Text(s.weekdayBedtime).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                            Text(s.weekendBedtime).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                        }
                        GridRow {
                            Text("Wake time").font(DashFont.body).foregroundStyle(Ink.secondary)
                            Text(s.weekdayWake).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                            Text(s.weekendWake).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                        }
                        GridRow {
                            Text(s.usesAsleepMinutes ? "Time asleep" : "Time in bed")
                                .font(DashFont.body).foregroundStyle(Ink.secondary)
                            Text(Wording.duration(minutes: s.weekdayDurationMinutes) ?? "")
                                .font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                            Text(Wording.duration(minutes: s.weekendDurationMinutes) ?? "")
                                .font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                        }
                    }
                    ChartCaption("From \(s.weekdayNights) weekday nights and \(s.weekendNights) weekend nights in the last 30 days.")
                }
            }
        }
    }
}

// MARK: - Data coverage calendar

struct DataCoverageCard: View {
    let trends: [TrendDay]
    let throughISO: String
    @Environment(\.units) private var unitSystem
    @State private var selectedID: CoverageCell.ID? = nil

    private var grid: CoverageGrid {
        let inputs = trends.map { d in
            CoverageDayInput(
                iso: d.iso,
                sleepMinutes: d.nightMinutes,
                hasSleepScore: d.sleep != nil,
                restingHR: d.restingHR,
                hrv: d.hrv,
                steps: d.steps,
                temperature: d.temp
            )
        }
        return DataCoverageCalendar.build(days: inputs, throughISO: throughISO, windowDays: 7,
                                          units: unitSystem)
    }

    private func dotColor(_ state: CoverageState) -> Color {
        switch state {
        case .recorded: return Status.goodInk
        case .partial: return Status.fairInk
        case .missing: return Ink.secondary.opacity(0.35)
        }
    }

    var body: some View {
        let g = grid
        DashCard(title: "Data coverage") {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(g.summaryLine)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .center, horizontalSpacing: Space.s, verticalSpacing: Space.xs) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        ForEach(g.dayHeaders, id: \.iso) { header in
                            Text(header.weekdayShort)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                    ForEach(g.rows) { row in
                        GridRow {
                            Text(row.metric.label)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                                .gridColumnAlignment(.leading)
                            ForEach(row.cells) { cell in
                                Button {
                                    selectedID = selectedID == cell.id ? nil : cell.id
                                } label: {
                                    Circle()
                                        .fill(dotColor(cell.state))
                                        .frame(width: 14, height: 14)
                                        .overlay {
                                            if selectedID == cell.id {
                                                Circle().stroke(Ink.primary, lineWidth: 1.5)
                                            }
                                        }
                                        .padding(4)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(cell.metric.fullLabel), \(cell.weekdayShort), \(cell.state.label)")
                            }
                        }
                    }
                }
                if let cell = g.cell(id: selectedID) {
                    Text(cell.explanation)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ChartCaption("Tap any dot to see what was recorded on that day.")
                }
            }
        }
        // The same wellness line as Today's footer: this page holds every night reading's chart.
        VStack(alignment: .leading, spacing: 6) {
            Text("These are estimates from a consumer ring. Tap the info button next to a chart to see how it is worked out.")
            Text(Wording.notMedical)
        }
        .font(.footnote)
        .foregroundStyle(Ink.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.top, Space.s)
    }
}
