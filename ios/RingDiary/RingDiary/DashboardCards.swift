import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI

// The phone's dashboard cards: what the Mac's dashboard shows, laid out for a phone with the design
// system in DesignSystem.swift (docs/APP-DESIGN.md). Every chart has a one-line caption saying what it
// is, and a VoiceOver label with a summary of its values. Nothing here changes a number.

// MARK: - The day header

/// The chosen day as a large title that opens the list of days with data, and one quiet line under it
/// ("Mon 16 Nov · synced 07:42"). Swipe on the cards, or VoiceOver's adjust, moves a day.
struct DayHeader: View {
    @ObservedObject var dash: DashboardModel
    let store: PhoneRingStore?
    let subtitle: String?
    var updating = false
    /// Today's page in a moment of the day: "Good morning", "This afternoon", "This evening" in place of
    /// "Today" (TodayMoment.title). The day menu lists the days by their usual names.
    var momentTitle: String? = nil
    /// The moment's small symbol beside that title (TodayMoment.symbol), so it shows without colour too.
    var momentSymbol: String? = nil
    /// The moment whose strong colour sits behind this header (`MomentGlow`), or nil for none. On it the
    /// symbol, the chevron and the date line are in `Ink.primary`: grey is too weak there (V3).
    var momentGlow: TodayMoment.Moment? = nil

    /// Grey on the plain page, `Ink.primary` on the moment's colour.
    private var quietInk: Color { momentGlow == nil ? Ink.secondary : Ink.primary }

    func title(_ iso: String) -> String {
        DashboardWording.dayTitle(iso, today: dash.today ?? iso)
    }

    private var canJumpToToday: Bool {
        guard let today = dash.today else { return false }
        return dash.selected != today && dash.days.contains(today)
    }

    private func jumpToToday() {
        guard let today = dash.today, dash.selected != today, dash.days.contains(today) else { return }
        dash.choose(today, store: store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Menu {
                    Picker("Day", selection: Binding(get: { dash.selected ?? "" },
                                                     set: { dash.choose($0, store: store) })) {
                        ForEach(dash.days.reversed(), id: \.self) { iso in
                            Text(title(iso)).tag(iso)
                        }
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let momentSymbol {
                            Image(systemName: momentSymbol)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(quietInk)
                                .accessibilityHidden(true)
                        }
                        Text(momentTitle ?? dash.selected.map(title) ?? "Today")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Image(systemName: "chevron.down")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(quietInk)
                            .accessibilityHidden(true)
                    }
                }
                .tint(Ink.primary)
                .accessibilityLabel("Day shown")
                .accessibilityValue(dash.selected.map { DashboardWording.longDay($0) } ?? "")
                .accessibilityHint("Swipe up or down to move between days with ring data.")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: dash.move(1, store: store)
                    case .decrement: dash.move(-1, store: store)
                    @unknown default: break
                    }
                }
                if canJumpToToday {
                    Spacer(minLength: Space.xs)
                    Button("Today") { jumpToToday() }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Surface.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Surface.hairline, lineWidth: 1))
                        .accessibilityLabel("Return to today")
                }
            }
            SubtitleLine(text: subtitle, updating: updating, ink: quietInk)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let momentGlow { MomentGlow(moment: momentGlow) }
        }
    }
}

/// A screen's large title without a day menu.
struct PageHeader: View {
    let title: String
    let subtitle: String?
    var updating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            SubtitleLine(text: subtitle, updating: updating)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Mon 16 Nov · synced 07:42", or "… · updating…" with a small spinner while a sync runs.
struct SubtitleLine: View {
    let text: String?
    var updating = false
    /// Grey, or `Ink.primary` when the line sits on the moment's colour (DayHeader.momentGlow).
    var ink: Color = Ink.secondary

    var body: some View {
        if text != nil || updating {
            HStack(spacing: 6) {
                if let text {
                    Text(text).font(.footnote).foregroundStyle(ink)
                }
                if updating {
                    ProgressView().controlSize(.mini)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Scores

/// One of the three scores at the top of Today.
struct HeroScore: Identifiable {
    var id: String { title }
    let title: String
    let score: Int?
    let color: Color
    let band: String
    /// What Readiness or Sleep rests on (`ScoreBlock.basis`), so it is only compared with days scored alike. That of
    /// the score on the page: right after a sync the day's trend row can already be a newer one.
    var basis: ScoreBasis? = nil
    /// Today's Activity until its steps were read at or after 21:00: "In progress", faded ring, never a
    /// band colour.
    var inProgress = false
    /// Today's Activity: when its steps were read, added to the explainer's "Yours" line.
    var asOf: Date? = nil
    /// Today's Activity while in progress: the day's steps so far, shown at the top of Today in place of
    /// a score that is low only because the day has just begun. A tap on Activity still says the score so far.
    var stepsSoFar: Int? = nil

    /// The score's colour as text: the ink variant, which passes contrast in light mode.
    var ink: Color {
        switch title {
        case "Readiness": return Metric.readinessInk
        case "Sleep": return Metric.sleepInk
        case "Activity": return Metric.activityInk
        default: return color
        }
    }
}

/// The top of Today: the first score (Readiness) as one large, calm number inside a ring of starlings, with
/// "Compared with you: 5 above your usual" under it (`UsualComparison`: the person's own last 28 days, never other people), the other
/// scores (Sleep, Activity) smaller in one row below, the vitals strip (this phone's own days only), the
/// morning note's first sentence, and the calibrating pill. Nothing was removed from the three-ring hero:
/// the same three scores, bands, taps and long presses. Tapping a score, or a column of the strip, opens
/// its explainer card (MetricExplainers.swift). VoiceOver reads the scores as one element, with one action
/// per score that opens its card, then one sentence per vital, then the note. At accessibility text sizes
/// the scores stack as rows with their rings, as before.
struct ScoreHero: View {
    let heading: String
    let scores: [HeroScore]
    let note: TodaySummary.Note?
    /// The strip's vitals (`DayPage.stripVitals`). Empty for the short summary, which has none, and then
    /// the strip is left out. A missing value shows as "–" ("no reading yet"), even when all four are.
    var vitals: [VitalBlock] = []
    var calibratingNights: Int? = nil
    /// "Learning your usual range: 3 of 28 nights" in someone's first weeks (`RingHistory.learnedNights`), else nil.
    var learningLine: String? = nil
    /// The day shown and the trend series, for long-press score comparisons (yesterday, 7-day, 30-day).
    var dayISO: String? = nil
    var trends: [TrendDay] = []
    /// Today's date as the day list has it. The line against the usual is shown only for a day whose 28
    /// earlier days are all among `trends` (`UsualComparison.windowIsLoaded`): today and yesterday.
    var todayISO: String? = nil
    /// The first score's card data (its parts and one-line reason), for "Why this score?". Nil where the
    /// parts are not known (the short summary, the loading placeholder), and then the link is left out.
    var leadBlock: ScoreBlock? = nil
    /// Sample mode only (screenshots): the card that opens by itself once the hero is on screen
    /// (TodayView.demoExplainer). Always nil in normal use.
    var demoExplainer: Explainer? = nil
    /// The same for "Why this score?".
    var demoPoints = false
    /// The clock now as a minute of the day, for today's page only (nil for any other day): from 18:00
    /// the Ambient look shows the evening page (`AmbientLook`).
    var minuteOfDay: Int? = nil
    /// The day's steps, for the evening recap.
    var daySteps: Int? = nil
    /// The morning's starlings (`Arrival`): the first score and its words show once they have gathered around it, or at a tap.
    var arrival: Arrival.Moment? = nil
    @State private var arriving = Arriving()
    @AppStorage(AmbientLook.key) private var lookRaw = AmbientLook.defaultLook.rawValue
    /// Sample mode only: the demo card has opened once this launch, so a later appear (back from another
    /// tab, a swipe to another day) never opens it again.
    @MainActor private static var demoCardOpened = false
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.redactionReasons) private var redactionReasons
    @State var noteExpanded = false
    @State var explainer: ExplainerRequest? = nil
    @State var pointsRequest: ScorePointsRequest? = nil

    /// The first score's parts as points, when they are known and the score is not in progress.
    private var leadPoints: ScorePointsRequest? {
        // With Privacy mode on the page shows placeholders, so the sheet with its numbers is not offered.
        guard !redactionReasons.contains(.placeholder),
              let lead = scores.first, !lead.inProgress, let block = leadBlock,
              let points = ScorePoints.compute(score: lead.score,
                                               parts: block.parts.map { (name: $0.name, value: $0.value) })
        else { return nil }
        return ScorePointsRequest(title: lead.title, points: points, color: lead.color, usual: usual(for: lead),
                                  notCompared: unlike(for: lead)?.detail, insight: block.insight)
    }

    /// What changed overnight next to the person's own usual (`OvernightChange`), from the day's row of the
    /// trend series and the nights before it, and what held a high score up on a night when all of that was
    /// off. Nil without that row, with too little history, or for a day whose 28 earlier days were not all
    /// read (as the usual line).
    private var overnightLine: String? {
        guard let dayISO, usualWindowLoaded, let day = trends.first(where: { $0.iso == dayISO }) else { return nil }
        return OvernightChange.sentence(
            // Mid-sync the page can be newer than the trends: no credit then, since the night's words may be the older ones.
            readiness: day.readiness == scores.first?.score ? day.readiness : nil,
            parts: leadBlock?.parts.map { (name: $0.name, value: $0.value) } ?? [],
            flagged: leadBlock?.flagged ?? [], asksAboutRingFit: leadBlock?.asksAboutRingFit ?? false,
            basis: leadBlock?.basis, learning: learning != nil,
            day: dayISO, asleepMinutes: day.asleepMinutes,
            nights: trends.map { OvernightChange.Night(iso: $0.iso, asleepMinutes: $0.asleepMinutes) },
            restingHR: .init(value: day.restingHR, usual: day.restingBand),
            hrv: .init(value: day.hrv, usual: day.hrvBand),
            temperature: .init(value: day.temp, usual: day.tempBand))
    }

    /// The Ambient backdrop for this day, from where the first score stands next to the person's usual
    /// and, for today, the clock. Nil for Plain, and nil while the page is covered (Privacy mode, the
    /// check-in wait): a tint would give away what the placeholders hide.
    private var mood: AmbientLook.Mood? {
        guard !redactionReasons.contains(.placeholder) else { return nil }
        return AmbientLook.mood(look: AmbientLook.look(stored: lookRaw),
                                standing: scores.first.flatMap { usual(for: $0) }?.standing,
                                minuteOfDay: minuteOfDay)
    }

    /// The first score is the person's highest of the 28 days before. Never while covered, in progress, or for a
    /// day whose window was not read.
    private var isBest: Bool {
        guard !redactionReasons.contains(.placeholder), let dayISO, usualWindowLoaded,
              let lead = scores.first, !lead.inProgress else { return false }
        return AmbientLook.isPersonalBest(day: dayISO, score: lead.score, basis: lead.basis, points: points(for: lead))
    }

    /// The sentence under the scores: what changed overnight, or from 18:00 on today's page in the
    /// Ambient look the day's short recap. One slot, so the page keeps its shape through the day.
    private var dayLine: String? {
        if mood == .evening, let lead = scores.first,
           let recap = AmbientLook.eveningRecap(steps: daySteps, readiness: lead.score, usual: usual(for: lead)) {
            return recap
        }
        return overnightLine
    }

    var body: some View {
        let ax = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: Space.l) {
            Group {
                if ax {
                    VStack(alignment: .leading, spacing: Space.l) {
                        ForEach(scores) { s in scoreButton(s) { column(s) } }
                    }
                } else {
                    VStack(spacing: Space.l) {
                        if let lead = scores.first {
                            scoreButton(lead) { leadColumn(lead) }
                        }
                        if scores.count > 1 {
                            Hairline()
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(Array(scores.dropFirst().enumerated()), id: \.element.id) { item in
                                    if item.offset > 0 { StatDivider() }
                                    scoreButton(item.element) { smallColumn(item.element) }
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenLabel)
            .accessibilityActions {
                ForEach(scores) { s in
                    Button("About \(s.title)") { explain(s) }
                }
                FlyAgainButton(moment: landing, arriving: arriving)
            }
            if let line = dayLine {
                Text(line)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .multilineTextAlignment(ax ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: ax ? .leading : .center)
            }
            if let request = leadPoints {
                Button { pointsRequest = request } label: {
                    HStack(spacing: 4) {
                        Text("Why this score?")
                        Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !vitals.isEmpty {
                Hairline()
                VitalStrip(vitals: vitals) { kind in
                    explainer = ExplainerRequest(explainer: Explainer(kind),
                                                 vital: vitals.first { $0.kind == kind })
                }
            }
            if let note {
                Hairline()
                noteView(note)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Wording.forScreen(note.text))
            }
            if let calibratingNights {
                // Its own VoiceOver element: the full calibrating sentence.
                CalibratingPill(nights: calibratingNights, uncounted: learning != nil)
            }
        }
        // The card style (DashCardStyle), written out so the Ambient look's backdrop sits between the
        // card's fill and its text: the artwork is painted behind every label, never over one.
        .padding(Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Surface.card
                if let mood { AmbientBackdrop(mood: mood) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .strokeBorder(Surface.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .sheet(item: $explainer) { r in
            ExplainerCard(explainer: r.explainer, current: r.current, asOf: r.asOf, vital: r.vital)
        }
        .sheet(item: $pointsRequest) { r in
            ScorePointsSheet(request: r)
        }
        .opensSheet(explainer != nil || pointsRequest != nil)
        // Privacy mode turned on while the sheet is open: the sheet goes too.
        .onChange(of: redactionReasons.contains(.placeholder)) { _, hidden in
            if hidden { pointsRequest = nil }
        }
        .task {
            // Sample mode only: open one card, as a tap would, once the page has settled. Once per launch.
            guard demoExplainer != nil || demoPoints, !Self.demoCardOpened else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, !Self.demoCardOpened, explainer == nil else { return }
            Self.demoCardOpened = true
            guard let demo = demoExplainer else { return pointsRequest = leadPoints }
            if let s = scores.first(where: { Explainer(score: $0.title) == demo }) {
                explain(s)
            } else {
                explainer = ExplainerRequest(explainer: demo,
                                             vital: vitals.first { Explainer($0.kind) == demo })
            }
        }
    }

    /// At accessibility text sizes the scores are rows, and nothing flies into them.
    private var landing: Arrival.Moment? { typeSize.isAccessibilitySize ? nil : arrival }

    /// A tap on the first score while the birds are on their way shows it. Every other tap opens its card.
    private func tapped(_ s: HeroScore) {
        if s.id == scores.first?.id, arriving.hides(landing) { arriving.finish(landing) } else { explain(s) }
    }

    /// Opens a score's explainer card, with the score it was opened from ("Today: 82 out of 100 · Good").
    private func explain(_ s: HeroScore) {
        guard let e = Explainer(score: s.title) else { return }
        explainer = ExplainerRequest(explainer: e,
                                     current: s.score.map { "\(heading): \($0) out of 100 · \(s.band)" },
                                     asOf: s.asOf)
    }

    /// Yesterday, 7-day average, and 30-day average for the long-press menu on a score ring.
    private func comparison(for s: HeroScore) -> ScoreComparison? {
        guard let dayISO, !trends.isEmpty else { return nil }
        return ScoreComparison.compute(day: dayISO, points: points(for: s))
    }

    /// A score as a button: a tap opens its card, a long press shows yesterday and the averages, and lets the birds fly into
    /// the first one again.
    private func scoreButton<Content: View>(_ s: HeroScore, @ViewBuilder label: () -> Content) -> some View {
        Button { tapped(s) } label: { label() }
            .buttonStyle(.plain)
            .contextMenu {
                if let comp = comparison(for: s) {
                    Section(s.title) {
                        ForEach(comp.lines, id: \.self) { item in
                            Text(item)
                        }
                    }
                    Divider()
                }
                Button("About \(s.title)") { explain(s) }
                if s.id == scores.first?.id { FlyAgainButton(moment: landing, arriving: arriving) }
            }
    }

    /// The day's score next to the person's own usual (the 28 days before), or nil: no score, a score
    /// still in progress, too few earlier days, or a Readiness or Sleep that too few of them were scored like.
    private func usual(for s: HeroScore) -> UsualComparison? {
        guard let dayISO, !s.inProgress, usualWindowLoaded else { return nil }
        return UsualComparison.compute(day: dayISO, score: s.score, basis: s.basis, points: points(for: s))
    }

    /// Set when Readiness can't be put next to a usual because too few days counted the same parts.
    private func unlike(for s: HeroScore) -> UsualComparison.Unlike? {
        guard s.score != nil, let dayISO, usualWindowLoaded else { return nil }
        return UsualComparison.unlike(day: dayISO, basis: s.basis, points: points(for: s))
    }

    /// The day's 28 earlier days are all in `trends` (it holds `DashboardDay.defaultDays` calendar days
    /// ending today).
    private var usualWindowLoaded: Bool {
        guard let dayISO, let todayISO else { return false }
        return UsualComparison.windowIsLoaded(day: dayISO, today: todayISO, loadedDays: DashboardDay.defaultDays)
    }

    private func points(for s: HeroScore) -> [TrendScorePoint] {
        trends.map { d in
            switch s.title {
            case "Readiness": return TrendScorePoint(iso: d.iso, score: d.readiness, basis: d.readinessBasis)
            case "Sleep": return TrendScorePoint(iso: d.iso, score: d.sleep, basis: d.sleepBasis)
            case "Activity": return TrendScorePoint(iso: d.iso, score: d.activity)
            default: return TrendScorePoint(iso: d.iso, score: nil)
            }
        }
    }

    /// The score the starlings stand around. None while the page is covered (Privacy mode, the check-in wait): how tight the
    /// ring is would give the score away.
    private func ringed(_ s: HeroScore) -> Int? { redactionReasons.contains(.placeholder) ? nil : s.score }

    /// The first score: its name, one large number with the starlings' ring around it, the band word and the line against the
    /// person's usual. The line's place is always kept (the learning line, or an empty line), so the layout never shifts, and
    /// so is the ring's while last night is read.
    private func leadColumn(_ s: HeroScore) -> some View {
        let lines = usualLines(s), ringed = ringed(s)
        let line = lines.line ?? " "
        let room = ringed != nil || landing?.reading == true ? StandingFlock.height : nil
        return VStack(spacing: Space.xs) {
            Text(s.title.uppercased())
                .font(.footnote.weight(.medium))
                .tracking(1.4)
                .foregroundStyle(Ink.secondary)
            Text(s.score.map(String.init) ?? "–")
                .font(DashFont.leadNumber)
                .foregroundStyle(s.score == nil ? Ink.secondary : Ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity, minHeight: room, maxHeight: room)
                .background {
                    // Not beside the ones in the air: when they have landed, it takes their place.
                    if let ringed { StandingFlock(score: ringed, color: s.color).opacity(arriving.flight == nil ? 1 : 0) }
                }
                .arrives(landing, arriving, number: s.score.map(String.init) ?? "–", around: ringed)
            VStack(spacing: Space.xs) {
                bandLine(s)
                Text(line)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, 6)
                    .background(Surface.hairline.opacity(line == " " ? 0 : 0.6), in: Capsule())
                    .padding(.top, Space.xs)
                ForEach([lines.small, isBest ? AmbientLook.bestLine : nil].compactMap { $0 }, id: \.self) { small in
                    Text(small)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .waits(landing, with: arriving)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    /// The learning line where it is shown: with a score, on a day whose earlier days were read.
    private var learning: String? {
        scores.first?.score != nil && usualWindowLoaded ? learningLine : nil
    }

    /// "Compared with you: 5 above your usual", or in the first weeks "Learning your usual range: 3 of 28 nights"
    /// (`TodayHeroWording.usualLines`). No line when there is nothing to say; its place is kept.
    private func usualLines(_ s: HeroScore) -> (line: String?, small: String?) {
        let learningDays = dayISO.flatMap { day in
            s.score != nil && !trends.isEmpty && usualWindowLoaded
                ? UsualComparison.learningLine(day: day, points: points(for: s)) : nil
        }
        return TodayHeroWording.usualLines(compared: usual(for: s)?.line, learning: learning,
                                           notCompared: unlike(for: s)?.line, learningDays: learningDays)
    }

    /// A smaller score under the first: the number in the score's ink, its name, and "3 above usual" (or
    /// the band word when there is no usual yet, or "In progress").
    private func smallColumn(_ s: HeroScore) -> some View {
        let steps = TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar)
        return VStack(spacing: 2) {
            Text(steps ?? s.score.map(String.init) ?? "–")
                .font(DashFont.heroNumber)
                .foregroundStyle(steps == nil && s.score == nil ? Ink.secondary : s.ink)
                .opacity(steps == nil && s.inProgress ? inProgressOpacity(colorScheme) : 1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            Text(s.title).font(.footnote).foregroundStyle(Ink.secondary)
            if steps != nil {
                Text(TodayHeroWording.stepsSoFarCaption)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                bandLine(s)
            }
            if let u = usual(for: s) {
                Text(u.shortLine)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    /// Accessibility text sizes: one row per score, its ring beside its name, band and usual line.
    private func column(_ s: HeroScore) -> some View {
        let isLead = s.id == scores.first?.id
        let steps = isLead ? nil : TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar)
        let lead: (line: String?, small: String?) = isLead ? usualLines(s) : (usual(for: s)?.shortLine, nil)
        // The same sentences as at standard sizes, so large text loses nothing.
        let lines = [lead.line, lead.small, isLead && isBest ? AmbientLook.bestLine : nil].compactMap { $0 }
        return HStack(spacing: Space.m) {
            if let steps {
                // As at standard sizes: the steps so far, never a score that is low only because the day
                // has just begun.
                Text(steps)
                    .font(DashFont.heroNumber)
                    .foregroundStyle(s.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                ScoreRing(score: s.score, color: s.color, inProgress: s.inProgress, size: 56)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.footnote).foregroundStyle(Ink.secondary)
                if steps != nil {
                    Text(TodayHeroWording.stepsSoFarCaption)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Ink.secondary)
                } else {
                    bandLine(s)
                }
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// The band word in plain ink; a small symbol only when it needs attention.
    @ViewBuilder private func bandLine(_ s: HeroScore) -> some View {
        let band = Wording.band(s.score)
        HStack(spacing: 3) {
            if !s.inProgress && (band == .fair || band == .low) {
                Image(systemName: "exclamationmark.circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(band == .low ? Status.low : Status.fair)
            }
            Text(s.band)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(s.inProgress ? Ink.secondary : Ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder private func noteView(_ note: TodaySummary.Note) -> some View {
        // The note arrives worded ("7h 54m"): shown with the phone's own gap ("7 h 54 m").
        let text = Wording.forScreen(note.text)
        let parts = DashboardWording.firstSentence(text)
        VStack(alignment: .leading, spacing: Space.s) {
            if noteExpanded || parts.rest.isEmpty {
                Text(text)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // The first sentence with a quiet "More" at its end, not a bold button on a line of its own.
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { noteExpanded = true }
                } label: {
                    (Text(parts.first + "  ").foregroundStyle(Ink.primary)
                        + Text("More").foregroundStyle(Ink.secondary))
                        .font(DashFont.body)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
            }
            Text(Wording.noteAuthor(note))
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
            if note.newerData {
                Text("Newer data arrived after this note was written. The scores above show the latest.")
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The rings' one sentence. The calibrating pill and the note are their own elements after it.
    private var spokenLabel: String {
        var parts = [heading]
        for s in scores {
            if s.id != scores.first?.id,
               let steps = TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar) {
                parts.append(TodayHeroWording.spokenStepsSoFar(title: s.title, steps: steps))
                continue
            }
            var part = "\(s.title) \(s.score.map(String.init) ?? "no score"), \(s.band.lowercased())"
            if s.id == scores.first?.id {
                // What stands under the large number: the usual, or "Learning your usual range: 3 of 28 nights".
                let lines = usualLines(s)
                for line in [lines.line, lines.small, isBest ? AmbientLook.bestLine : nil].compactMap({ $0 }) {
                    part += ". \(line)"
                }
            } else if let u = usual(for: s) {
                part += ", \(u.shortLine)"
            }
            parts.append(part)
        }
        return parts.joined(separator: ". ")
    }
}

/// A score's card under the hero: the 07 header ("Readiness … **90** Good"), the one-line reason, two
/// contributor rows (any the reason names as outside its normal range first, then the weakest), and the
/// rest behind "All contributors". A contributor with a note (HRV and
/// resting heart rate against the normal range) shows it under its bar; a block with a method note
/// ends with it, collapsed ("How Readiness works").
struct ScoreDetailCard: View {
    let title: String
    let block: ScoreBlock
    let color: Color
    let ink: Color
    let label: String
    /// Today's Activity in progress (`DashboardWording.activityInProgress`): its contributor bars are
    /// faded like the hero's ring, never amber or red, because a morning is not a failure.
    let inProgress: Bool
    /// The day's steps, for Activity in progress: the header shows them in place of the score, as the top of Today does.
    let steps: Int?
    @SceneStorage var expanded: Bool
    @State private var methodExpanded = false

    init(title: String, block: ScoreBlock, color: Color, ink: Color, label: String, inProgress: Bool = false,
         steps: Int? = nil) {
        self.title = title
        self.block = block
        self.color = color
        self.ink = ink
        self.label = label
        self.inProgress = inProgress
        self.steps = steps
        _expanded = SceneStorage(wrappedValue: false, "contributors.\(title)")
    }

    /// The rows above "All contributors": the flagged ones first (the insight names them, so their bars
    /// are never hidden), then the weakest of the rest, two rows in all (DashboardWording.shownContributors).
    /// Under the disclosure: the others in the Mac's order.
    private var split: (weakest: [ScoreBlock.Part], rest: [ScoreBlock.Part]) {
        let names = DashboardWording.shownContributors(block.parts.map { (name: $0.name, value: $0.value) },
                                                       flagged: block.flagged)
        let shown = names.compactMap { name in block.parts.first { $0.name == name } }
        return (shown, block.parts.filter { !names.contains($0.name) })
    }

    var body: some View {
        let parts = split
        VStack(alignment: .leading, spacing: Space.l) {
            ScoreHeader(title: title, score: block.score, ink: ink, label: label,
                        stepsSoFar: TodayHeroWording.stepsSoFar(inProgress: inProgress, steps: steps))
            if let confidence = block.confidence, !inProgress {
                Label {
                    Text(confidence.line)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                }
            }
            Text(ClockText.inText(block.insight))
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !parts.weakest.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    ForEach(parts.weakest) { part in
                        ContributorRow(name: DashboardWording.partLabel(part.name), value: part.value, color: color,
                                       inProgress: inProgress, note: block.notes[part.name])
                    }
                }
            }
            if !parts.rest.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: Space.m) {
                        ForEach(parts.rest) { part in
                            ContributorRow(name: DashboardWording.partLabel(part.name), value: part.value,
                                           color: color, inProgress: inProgress, note: block.notes[part.name])
                        }
                    }
                    .padding(.top, Space.m)
                } label: {
                    Text("All contributors").font(DashFont.body).foregroundStyle(Ink.secondary)
                }
                .tint(Ink.secondary)
            }
            if let methodTitle = block.methodTitle, !block.method.isEmpty {
                DisclosureGroup(isExpanded: $methodExpanded) {
                    VStack(alignment: .leading, spacing: Space.s) {
                        ForEach(Array(block.method.enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, Space.s)
                } label: {
                    Text(methodTitle).font(DashFont.body).foregroundStyle(Ink.secondary)
                }
                .tint(Ink.secondary)
            }
        }
        .dashCard()
    }
}

/// "Readiness                **90** Good": the card title, the score in the metric's ink, the band
/// in grey. VoiceOver keeps "out of 100". Today's Activity in progress: "Activity   **534** steps so far", never a
/// score that is low only because the day has just begun.
struct ScoreHeader: View {
    let title: String
    let score: Int?
    let ink: Color
    let label: String
    var stepsSoFar: String? = nil

    var body: some View {
        // At large text sizes the score and band move under the title rather than squeezing it.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                titleText
                Spacer(minLength: Space.s)
                scoreText
                labelText
            }
            VStack(alignment: .leading, spacing: 2) {
                titleText
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    scoreText
                    labelText
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(stepsSoFar.map { "\(label), \($0) \(TodayHeroWording.stepsSoFarCaption)" }
                            ?? score.map { "\($0) out of 100, \(label)" } ?? label)
        .accessibilityAddTraits(.isHeader)
    }

    private var titleText: some View {
        Text(title).font(DashFont.cardTitle).foregroundStyle(Ink.primary)
    }

    private var scoreText: some View {
        Text(stepsSoFar ?? score.map(String.init) ?? "–")
            .font(DashFont.rowNumber)
            .lineLimit(1)
            .foregroundStyle(stepsSoFar == nil && score == nil ? Ink.secondary : ink)
    }

    private var labelText: some View {
        Text(stepsSoFar == nil ? label : TodayHeroWording.stepsSoFarCaption).font(DashFont.body).foregroundStyle(Ink.secondary)
    }
}

/// One contributor: its name and value, with a full-width bar under them. A weak part's bar turns
/// amber or red (the Mac's rule); a good one stays in the score's colour. While the score is still in
/// progress, every bar is the score's colour, faded. An optional note (the normal-range status) sits
/// under the bar in grey, with no colour of its own; VoiceOver reads it after the value.
struct ContributorRow: View {
    let name: String
    let value: Int
    let color: Color
    var inProgress = false
    var note: String?
    @Environment(\.colorScheme) var colorScheme

    private var barColor: Color {
        if inProgress { return color.opacity(inProgressOpacity(colorScheme)) }
        switch DashboardWording.partTone(value) {
        case .good: return color
        case .fair: return Status.fair
        case .low: return Status.low
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(DashFont.body).foregroundStyle(Ink.primary)
                Spacer(minLength: Space.s)
                Text("\(value)").font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.secondary)
            }
            PercentBar(value: value, color: barColor)
            if let note {
                Text(note)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(note.map { "\(value) out of 100. \($0)" } ?? "\(value) out of 100")
    }
}

// MARK: - Last night

struct LastNightCard: View {
    @Environment(\.legibilityWeight) var legibilityWeight
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let page: DayPage
    /// The wake-up time from Ring tab > Settings on today's page, nil on any other day: "Tonight's bedtime" shows only
    /// with it.
    var wakeMinute: Int? = nil
    /// The ring is being read and may still bring this night, so without one the card doesn't ask to wear the ring yet.
    var syncing = false
    /// The day this evening belongs to, with "Same order all day" on: that page has no Tonight card, so "Before you go
    /// to bed" opens from here.
    var evening: String? = nil
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 160
    @ScaledMetric(relativeTo: .body) var hrHeight: CGFloat = 160
    /// The width of a night chart's clock label ("02:00"), grown with the text size as the label's
    /// caption2 font is (`NightAxis.labelWidth` at the default size).
    @ScaledMetric(relativeTo: .caption2) var axisLabelWidth: CGFloat = CGFloat(NightAxis.labelWidth)
    @Environment(\.dynamicTypeSize) var typeSize

    /// A connector between two spans that sit on different rows, so the night reads as one line.
    struct Connector: Identifiable {
        let id: Int
        let time: Date
        let from: Double
        let to: Double
    }

    static func row(_ stage: String) -> Double {
        switch stage {
        case "deep": return 0
        case "rem": return 2
        case "awake": return 3
        default: return 1   // only readable stages are drawn (drawnSpans); light's row is the fallback
        }
    }

    static func rowLabel(_ row: Double) -> String {
        switch Int(row.rounded()) {
        case 0: return "Deep"
        case 2: return "REM"
        case 3: return "Awake"
        default: return "Light"
        }
    }

    /// Awake spans are drawn at least 3 minutes wide, or a short waking would vanish.
    /// A span that can't be read stays a gap of its true length (`SleepStagesState.drawnEnd`).
    static func drawnEnd(_ s: NightBlock.Span, in spans: [NightBlock.Span]) -> Date {
        guard let k = spans.firstIndex(where: { $0.id == s.id }) else { return max(s.end, s.start.addingTimeInterval(180)) }
        return Date(timeIntervalSinceReferenceDate: SleepStagesState.drawnEnd(
            k, stages: spans.map(\.stage), starts: spans.map { $0.start.timeIntervalSinceReferenceDate },
            ends: spans.map { $0.end.timeIntervalSinceReferenceDate }))
    }

    /// Step lines between neighbouring readable spans of different stages (`SleepStagesState.connectors`): none
    /// into or out of a span whose stage code the app can't read, which is left as a gap.
    static func connectors(_ spans: [NightBlock.Span]) -> [Connector] {
        SleepStagesState.connectors(spans.map(\.stage)).map { k in
            Connector(id: k, time: spans[k].start, from: row(spans[k - 1].stage), to: row(spans[k].stage))
        }
    }

    /// The spans the chart draws: only readable stages (`SleepStagesState.drawnSpans`).
    static func drawnSpans(_ spans: [NightBlock.Span]) -> [NightBlock.Span] {
        SleepStagesState.drawnSpans(spans.map(\.stage)).map { spans[$0] }
    }

    var body: some View {
        DashCard(title: "Last night", trailing: inBedLine) {
            if let night = page.night, !night.spans.isEmpty,
               case .unreadable = SleepStagesState.of(totals: night.totals),
               let line = SleepStagesState.of(totals: night.totals).line {
                // Only stage codes the app can't read (#22): the session's times stay in the title row,
                // but no chart, no "Asleep" and no score, so nothing unknown is shown as sleep or as awake.
                EmptyState(line, symbol: "questionmark.circle")
                if page.isCorrected { SleepTimesRow(day: page.iso, recorded: page.recordedNight) }   // the way back
            } else if let night = page.night, !night.spans.isEmpty {
                Module(title: "Sleep stages", info: .sleepStages) {
                    hypnogram(night)
                }
                .id("chart-stages")   // the sample screen "chart-stages" scrolls here
                VStack(alignment: .leading, spacing: Space.l) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text("Asleep").font(DashFont.body).foregroundStyle(Ink.secondary)
                        Text(Wording.duration(minutes: night.asleep) ?? "–")
                            .font(DashFont.statNumber).foregroundStyle(Ink.primary)
                            .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)   // "12 h 30 m" never wraps
                    }
                    .accessibilityElement(children: .combine)
                    LazyVGrid(columns: typeSize.isAccessibilitySize
                                  ? [GridItem(.flexible(), alignment: .leading)]
                                  : [GridItem(.flexible(), spacing: Space.l, alignment: .topLeading),
                                     GridItem(.flexible(), spacing: Space.l, alignment: .topLeading)],
                              alignment: .leading, spacing: Space.l) {
                        ForEach(DashboardWording.stages, id: \.self) { stage in
                            StageTotalView(stage: stage, minutes: night.totals[stage] ?? 0, asleep: night.asleep)
                        }
                    }
                    if let unread = SleepStagesState.of(totals: night.totals).line {
                        Text(unread)
                            .font(.footnote)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    SleepTimesRow(day: page.iso, recorded: page.recordedNight)
                }
            } else {
                EmptyState(syncing ? "No sleep from this night yet. Your ring is syncing…"
                               : "No sleep recorded for this night. Wear the ring to bed and sync in the morning.",
                           symbol: "moon.zzz")
            }
            if let balance = page.balance { sleepBalance(balance) }
            if let bedtime = tonightBedtime {
                VStack(alignment: .leading, spacing: 0) {
                    bedtimeModule(bedtime)
                    if let evening { NightPreviewButton(evening: evening, bedMinute: bedtime.minute) }
                }
            }
            overnightHeartRate
        }
    }

    /// The wake-up time from Ring tab > Settings minus the sleep need Sleep debt uses, on today's page only, with enough
    /// nights for Sleep debt, not on the note's body-signals day, and never a time that points another way
    /// from the page's other bedtime lines: none on a day the note suggests the usual bedtime, and when the
    /// note, the Sleep card (a short night, low REM or a late or irregular bedtime) or a Sleep debt of 2 hours
    /// or more says early nights help, only a time earlier than last night's bedtime (docs/SCORES.md "Sleep
    /// debt and regularity").
    private var tonightBedtime: TonightBedtime.Line? { page.tonightBedtime(wakeMinute: wakeMinute) }

    /// "Tonight's bedtime" with its time on the right and the line that says how it is counted.
    private func bedtimeModule(_ line: TonightBedtime.Line) -> some View {
        Module(title: TonightBedtime.title, value: line.value, caption: line.caption) {
            EmptyView()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TonightBedtime.title)
        .accessibilityValue(line.accessibilityValue)
    }

    /// One sentence on when the heart rate came within 2 bpm of its lowest inside the sleep record, or that
    /// it stayed in a narrow band (docs/SCORES.md "Overnight heart rate sentence"). Nil without a sleep
    /// record with stages (the card then says "No sleep recorded"), with a record under 3 or over 16 hours or
    /// too few readings in it, when the chart's lowest point is not inside the record, within 30 to 180 bpm
    /// and the lowest of the readings the sentence uses, and for a steady night when the chart draws a
    /// reading inside the record outside 30 to 180 bpm.
    private var overnightSentence: String? {
        guard let night = page.night, !night.spans.isEmpty else { return nil }
        func reading(_ p: ChartPoint) -> OvernightReading { OvernightReading(time: p.time, iso: p.iso, bpm: p.value) }
        return OvernightHRCurve.sentence(page.overnightHR.map(reading),
                                         record: OvernightRecord(start: night.start, end: night.end,
                                                                 startISO: night.startISO, endISO: night.endISO),
                                         chartLowest: page.lowestHR.map(reading))
    }

    /// Sleep debt and regularity over the last 7 nights: two titled rows with a line under each, then the
    /// last 14 nights as one bar each against the sleep need (no red, no total).
    private func sleepBalance(_ b: SleepBalance) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.l) {
                Module(title: SleepBalanceWording.debtTitle, value: SleepBalanceWording.debtValue(b.debtMinutes),
                       caption: SleepBalanceWording.debtCaption(debt: b.debtMinutes, nights: b.nights,
                                                                need: b.needMinutes, needIsPersonal: b.needIsPersonal,
                                                                needIsOwn: b.needIsOwn)) {
                    EmptyView()
                }
                Module(title: SleepBalanceWording.regularityTitle,
                       value: SleepBalanceWording.regularityValue(b.regularity),
                       caption: SleepBalanceWording.regularityCaption(score: b.regularity, spread: b.spreadMinutes,
                                                                      nights: b.nights)) {
                    EmptyView()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sleep debt and regularity")
            .accessibilityValue(SleepBalanceWording.spoken(debt: b.debtMinutes, regularity: b.regularity, nights: b.nights))
            if b.pictureNights.compactMap({ $0 }).count >= SleepBalanceWording.pictureMinNights {
                SleepNightsPicture(nights: b.pictureNights, need: b.needMinutes)
                    .id("chart-sleep-need")   // the sample screen "chart-sleep-need" scrolls here
            }
            if b.showsShortUsualHint, let usual = b.usualMinutes {
                ChartCaption(SleepBalanceWording.shortUsualHint(usual: usual))
            }
        }
        .id("sleep-need")   // the sample screen "sleep-need" scrolls here
    }

    /// "22:59 → 05:35 · 6 h 36 m in bed": the whole night, awake minutes included (the morning note's
    /// number), so it never seems to contradict "Asleep 6 h 29 m" under it.
    private var inBedLine: String? {
        guard let night = page.night,
              let window = DashboardWording.sleepWindow(start: night.startISO, end: night.endISO) else { return nil }
        let minutes = Int((night.end.timeIntervalSince(night.start) / 60).rounded())
        return minutes > 0 ? window + " · " + DashboardWording.shortDuration(minutes) + " in bed" : window
    }

    /// One time axis for both night charts, so a moment in the stages sits right above the same moment
    /// in the heart rate.
    private var nightDomain: ClosedRange<Date>? {
        var times = page.overnightHR.map(\.time)
        if let night = page.night { times += [night.start, night.end] }
        guard let lo = times.min(), let hi = times.max(), lo < hi else { return nil }
        return lo...hi
    }

    private func hypnogram(_ night: NightBlock) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // The reader gives the chart's width, for the room its clock labels need (`nightClockAxis`).
            GeometryReader { geo in
                Chart {
                    ForEach(Self.connectors(night.spans)) { c in
                        RuleMark(x: .value("Time", c.time), yStart: .value("Stage", c.from), yEnd: .value("Stage", c.to))
                            .foregroundStyle(Ink.secondary.opacity(0.3))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                    ForEach(Self.drawnSpans(night.spans)) { s in
                        RectangleMark(xStart: .value("Start", s.start), xEnd: .value("End", Self.drawnEnd(s, in: night.spans)),
                                      yStart: .value("Stage", Self.row(s.stage) - 0.36),
                                      yEnd: .value("Stage", Self.row(s.stage) + 0.36))
                            .foregroundStyle(Stage.color(s.stage))
                            .cornerRadius(Radius.mark)
                    }
                }
                .chartYScale(domain: -0.5...3.5)
                .chartYAxis {
                    // The stage names sit in the same right-hand column as every other chart's labels, so the
                    // hypnogram's plot lines up with the overnight heart rate under it.
                    AxisMarks(position: .trailing, values: [0.0, 1.0, 2.0, 3.0]) { v in
                        AxisValueLabel {
                            if let d = v.as(Double.self) {
                                Text(Self.rowLabel(d))
                                    .font(DashFont.axis)
                                    .foregroundStyle(Ink.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)   // "Awake" stays whole at the largest text sizes
                                    .frame(width: axisText.columnWidth, alignment: .leading)
                            }
                        }
                    }
                }
                .chartXScale(domain: nightDomain ?? night.start...night.end)
                .chartXAxis {
                    nightClockAxis(every: 2, domain: nightDomain ?? night.start...night.end,
                                   labelRoom: nightLabelRoom(chartWidth: geo.size.width, labelWidth: axisLabelWidth, text: axisText),
                                   chartWidth: geo.size.width, text: axisText)
                }
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Sleep stages")
                .accessibilityValue(stagesSummary(night))
            }
            .frame(height: chartHeight)
            ChartCaption(DashboardWording.Caption.hypnogram)
        }
    }

    private func stagesSummary(_ night: NightBlock) -> String {
        let parts = DashboardWording.stages.map { s in
            "\(DashboardWording.stageLabel(s)) \(Wording.duration(minutes: max(0, night.totals[s] ?? 0)) ?? "–")"
        }
        return "Asleep \(Wording.duration(minutes: night.asleep) ?? "–"). " + parts.joined(separator: ", ")
    }

    /// The person's 14-day average resting heart rate, for the dashed "14-day avg" line.
    private var usualRestingHR: Double? {
        page.vitals.first { $0.kind == .restingHR }?.mean
    }

    @ViewBuilder private var overnightHeartRate: some View {
        let low = page.lowestHR
        Module(title: "Overnight heart rate",
               value: low.map { DashboardWording.lowestHeartRate($0.value, at: $0.iso) }, ink: Metric.heartRateInk,
               caption: overnightSentence, info: .restingHeartRate) {
            if page.overnightHR.isEmpty {
                EmptyState("No overnight heart-rate readings.", context: "Overnight heart rate")
            } else {
                overnightChart(low: low)
            }
        }
        .id("chart-overnight-hr")   // the sample screen "chart-overnight-hr" scrolls here, title included
    }

    private func overnightChart(low: ChartPoint?) -> some View {
        let values = page.overnightHR.map(\.value)
        let usual = usualRestingHR
        let lo = ((min(values.min() ?? 40, usual ?? 300) - 3) / 5).rounded(.down) * 5
        let top = ((max(values.max() ?? 80, usual ?? 0) + 3) / 5).rounded(.up) * 5
        // An even number of 5s, so the middle label is a whole number.
        let hi = lo + ((top - lo) / 10).rounded(.up) * 10
        let floor = lo
        let first = page.overnightHR.map(\.time).min() ?? Date(timeIntervalSince1970: 0)
        let xDomain = nightDomain ?? first...first.addingTimeInterval(3600)
        let points = page.overnightHR.map { LinePoint(id: $0.id, x: $0.time, y: $0.value, segment: $0.segment) }
        return VStack(alignment: .leading, spacing: Space.s) {
            // The reader gives the chart's width, for the room its clock labels need (`nightClockAxis`).
            GeometryReader { geo in
                Chart {
                    ForEach(page.overnightHR) { p in
                        AreaMark(x: .value("Time", p.time), yStart: .value("Floor", floor), yEnd: .value("Heart rate", p.value),
                                 series: .value("Segment", p.segment))
                            .foregroundStyle(LinearGradient(colors: [Metric.heartRate.opacity(0.22), Metric.heartRate.opacity(0)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    DashLine(points: points, color: Metric.heartRate, endDot: false)
                    if let usual {
                        RuleMark(y: .value("14-day average", usual))
                            .foregroundStyle(Ink.secondary.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        // Its number is in the key under the chart, not in the plot: inside the plot it could
                        // print over the lowest point's number when the two are close (Codex, PR 189).
                    }
                    if let low {
                        PointMark(x: .value("Time", low.time), y: .value("Heart rate", low.value))
                            .foregroundStyle(Surface.card)
                            .symbolSize(120)
                        PointMark(x: .value("Time", low.time), y: .value("Heart rate", low.value))
                            .foregroundStyle(Metric.heartRate)
                            .symbolSize(50)
                            .annotation(position: .bottom) {
                                Text(DashboardWording.number(low.value, decimals: 0))
                                    .font(DashFont.axis).foregroundStyle(Metric.heartRateInk)
                            }
                    }
                }
                .chartYScale(domain: lo...hi)
                .chartXScale(domain: xDomain)
                .chartYAxis { dashYAxis(threeTicks(lo...hi), text: axisText) { DashboardWording.number($0, decimals: 0) } }
                .chartXAxis {
                    nightClockAxis(every: 2, domain: xDomain,
                                   labelRoom: nightLabelRoom(chartWidth: geo.size.width, labelWidth: axisLabelWidth, text: axisText),
                                   chartWidth: geo.size.width, text: axisText)
                }
                .frame(height: hrHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Overnight heart rate")
                .accessibilityValue(DashboardWording.rangeSummary(values, unit: "bpm")
                    + (low.map { ". " + DashboardWording.lowestHeartRate($0.value, at: $0.iso) } ?? ""))
            }
            .frame(height: hrHeight)
            if let usual { AverageLineKey(value: usual) }
            ChartCaption(DashboardWording.Caption.overnightHR)
        }
    }
}

/// The key to the overnight chart's dashed line: a short dash and "14-day avg 49", on its own row under the
/// plot, so it never meets the lowest point's number however close the two values are.
struct AverageLineKey: View {
    let value: Double

    var body: some View {
        HStack(spacing: Space.s) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0.5))
                p.addLine(to: CGPoint(x: 18, y: 0.5))
            }
            .stroke(Ink.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .frame(width: 18, height: 1)
            Text("14-day avg\u{00A0}\(DashboardWording.number(value, decimals: 0))")
                .font(DashFont.axis).foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dashed line: 14-day average \(DashboardWording.number(value, decimals: 0)) bpm")
    }
}

/// One stage's total: its swatch and name, the time, and its line (its share of the time asleep and its
/// guide, with a tick when the guide is met; `DashboardWording.stageLine`).
struct StageTotalView: View {
    let stage: String
    let minutes: Int
    let asleep: Int

    var body: some View {
        let line = DashboardWording.stageLine(stage, minutes: minutes, asleep: asleep)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Swatch(color: Stage.color(stage))
                Text(DashboardWording.stageLabel(stage)).font(.footnote).foregroundStyle(Ink.secondary)
            }
            Text(DashboardWording.shortDuration(minutes)).font(DashFont.rowNumber).foregroundStyle(Ink.primary)
                .lineLimit(1).minimumScaleFactor(0.8)   // "1 h 50 m" in half a row never wraps
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: line.onTarget ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(line.onTarget ? Status.good : Status.fair)
                    .accessibilityHidden(true)
                Text(line.text)
                    .font(.footnote)
                    .foregroundStyle(line.onTarget ? Ink.secondary : Status.fairInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Vitals

/// The five vitals as rows against the person's 14-day average. Tapping a row opens that vital's explainer card.
struct VitalsCard: View {
    let page: DayPage
    var isToday = false
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @State var explainer: ExplainerRequest? = nil

    private var shownVitals: [VitalBlock] {
        hideStress ? page.vitals.filter { $0.kind != .stress } : page.vitals
    }

    var body: some View {
        // The caption under the rows says what they are compared with; the header doesn't repeat it.
        DashCard(title: "Readings") {
            VStack(alignment: .leading, spacing: 0) {
                if shownVitals.allSatisfy({ $0.value == nil }) {
                    EmptyState("No readings for this day.")
                } else {
                    if shownVitals.allSatisfy({ $0.mean == nil }) {
                        Text("Calibrating: your 14-day average appears once a value was recorded on 3 of the 14 days before.")
                            .font(.footnote).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, Space.s)
                    }
                    ForEach(Array(shownVitals.enumerated()), id: \.element.id) { k, vital in
                        if k > 0 { Hairline() }
                        // Tapping a row opens that vital's explainer card. Stress is not in the strip, so on Today this
                        // row is the way to its card.
                        Button {
                            explainer = ExplainerRequest(explainer: Explainer(vital.kind), vital: vital)
                        } label: {
                            VitalRow(vital: vital, isToday: isToday)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens a card that explains it.")
                    }
                }
                ChartCaption(DashboardWording.Caption.vitals)
                    .padding(.top, Space.s)
            }
        }
        .sheet(item: $explainer) { r in
            ExplainerCard(explainer: r.explainer, current: r.current, asOf: r.asOf, vital: r.vital)
        }
        .opensSheet(explainer != nil)
    }
}

/// One vital, in three lines that each get the row's full width beside the symbol, so nothing can squeeze
/// the name:
///   1. its symbol (in the metric's colour) and name on the left, the value and unit on the right (the
///      value never wraps; the name wraps at word boundaries if it must);
///   2. how it compares with the person's 14-day average ("↗ 4 bpm above your 14-day average 60"), under
///      the name and aligned with it;
///   3. why it matters, in grey.
/// At accessibility sizes the value moves under the name. With no value, one quiet line in its place.
struct VitalRow: View {
    let vital: VitalBlock
    var isToday = false
    @Environment(\.units) private var unitSystem
    @Environment(\.dynamicTypeSize) var typeSize


    private var displayValue: Double? {
        guard let v = vital.value else { return nil }
        return vital.kind == .temperature ? UnitFormatting.temperatureValue(celsius: v, system: unitSystem) : v
    }

    private var displayUnit: String {
        vital.kind == .temperature ? UnitFormatting.temperatureUnit(system: unitSystem) : vital.kind.unit
    }

    private func comparisonMessage(_ c: VitalComparison) -> String {
        if vital.kind == .temperature && unitSystem == .imperial, let v = vital.value {
            return UnitFormatting.temperatureComparisonLine(valueC: v, meanC: vital.mean, system: .imperial)
        }
        return c.text
    }

    /// A shape per vital, so two similar colours (resting heart rate, skin temperature) never have to
    /// tell the rows apart on their own.
    static func symbol(_ kind: VitalKind) -> String {
        switch kind {
        case .restingHR: return "heart.fill"
        case .hrv: return "waveform.path"
        case .temperature: return "thermometer.medium"
        case .spo2: return "drop.fill"
        case .stress: return "brain.head.profile"
        }
    }

    /// What the value's place says when the day has no value: today's stress simply hasn't been
    /// recorded yet in the morning.
    private var missingText: String {
        isToday && vital.kind == .stress ? "Not yet today" : "No reading"
    }

    var body: some View {
        let k = vital.kind
        let c = vital.comparison
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: Self.symbol(k))
                .font(.footnote)
                .foregroundStyle(Metric.vital(k))
                .frame(width: 18)
                .accessibilityHidden(true)
            // Everything after the symbol shares one leading edge, so the comparison and the hint line up
            // with the name's text and use the whole width of the row.
            VStack(alignment: .leading, spacing: Space.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    titleLine(k)
                    if vital.value != nil {
                        comparison(c)
                    }
                }
                Text(k.why)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(k.label)
        .accessibilityValue(displayValue == nil ? missingText
            : "\(DashboardWording.number(displayValue, decimals: k.decimals)) \(displayUnit). \(comparisonMessage(c)). \(k.why)")
    }

    /// The name with the value on its right; at accessibility sizes, the value under the name.
    @ViewBuilder private func titleLine(_ k: VitalKind) -> some View {
        let name = Text(k.label)
            .font(DashFont.body.weight(.semibold))
            .foregroundStyle(Ink.primary)
            .fixedSize(horizontal: false, vertical: true)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                name
                reading(k)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                name
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Short by construction ("64 bpm", "36.5 °C", "No reading"): sized first and kept on one
                // line, and the name takes the rest of the row.
                reading(k)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    /// The value and its unit, or one quiet line when there is none (not a bold dash: it reads as a
    /// minus sign). Next to the name it is kept on one line (see titleLine); under the name, at
    /// accessibility sizes, "No reading" and "Not yet today" may wrap between words rather than be cut
    /// short on a narrow phone. The number itself never wraps.
    @ViewBuilder private func reading(_ k: VitalKind) -> some View {
        if displayValue == nil {
            Text(missingText).font(.footnote).foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: displayUnit == "%" ? 1 : 3) {
                Text(DashboardWording.number(displayValue, decimals: k.decimals))
                    .font(DashFont.rowNumber).foregroundStyle(Ink.primary)
                if !displayUnit.isEmpty {
                    Text(displayUnit).font(DashFont.unit).foregroundStyle(Ink.secondary)
                }
            }
            .lineLimit(1)
        }
    }

    /// Steady is plain grey; better is green with an arrow; notable is amber with an arrow. While there
    /// is no 14-day average yet, just "Calibrating". The sentence wraps at word boundaries under the name.
    @ViewBuilder private func comparison(_ c: VitalComparison) -> some View {
        let up = (vital.value ?? 0) > (vital.mean ?? 0)
        let summary = comparisonMessage(c)
        if vital.value != nil && vital.mean == nil {
            Text("Calibrating").font(.footnote).foregroundStyle(Ink.secondary)
        } else {
            switch c.tone {
            case .better, .notable:
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: up ? "arrow.up.right" : "arrow.down.right").imageScale(.small)
                    Text(summary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(c.tone == .better ? Status.goodInk : Status.fairInk)
            case .steady, .none:
                Text(summary).font(.footnote).foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The vitals strip in Today's hero, between the score rings and the morning note: resting heart rate,
/// HRV, skin temperature and blood oxygen, each with its symbol (mark colour) and short name (ink), the
/// value large, and a tiny comparison with the person's 14-day average under it ("↓3", "↑2", "same"; nothing
/// while calibrating). The values are the Vitals card's own blocks, so both always agree. Tapping any
/// column opens that vital's explainer card. One row of four where it fits; two by two at larger text
/// sizes or on a narrow phone; one under the other at the largest sizes. VoiceOver reads one sentence per
/// column.
struct VitalStrip: View {
    let vitals: [VitalBlock]
    var onTap: (VitalKind) -> Void = { _ in }
    @Environment(\.units) private var unitSystem

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // Each column at its own width, the room left shared out between them.
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(vitals.enumerated()), id: \.element.id) { k, vital in
                    if k > 0 { Spacer(minLength: Space.s) }
                    column(vital, wraps: false)
                }
            }
            Grid(alignment: .topLeading, horizontalSpacing: Space.l, verticalSpacing: Space.m) {
                GridRow {
                    cell(0)
                    cell(1)
                }
                GridRow {
                    cell(2)
                    cell(3)
                }
            }
            VStack(alignment: .leading, spacing: Space.m) {
                ForEach(vitals) { vital in
                    column(vital, wraps: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func cell(_ k: Int) -> some View {
        if vitals.indices.contains(k) {
            column(vitals[k], wraps: false)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func column(_ vital: VitalBlock, wraps: Bool) -> some View {
        let k = vital.kind
        return Button { onTap(k) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: VitalRow.symbol(k))
                        .imageScale(.small)
                        .foregroundStyle(Metric.vital(k))
                    Text(k.shortLabel)
                        .foregroundStyle(Metric.vitalInk(k))
                        .lineLimit(wraps ? nil : 1)
                }
                .font(.footnote.weight(.semibold))
                if let raw = vital.value {
                    let value = k == .temperature ? UnitFormatting.temperatureValue(celsius: raw, system: unitSystem) : raw
                    let unit = k == .temperature ? UnitFormatting.temperatureUnit(system: unitSystem) : k.unit
                    HStack(alignment: .firstTextBaseline, spacing: unit == "%" ? 1 : 2) {
                        Text(DashboardWording.number(value, decimals: k.decimals))
                            .font(DashFont.rowNumber)
                            .foregroundStyle(Ink.primary)
                        Text(unit)
                            .font(DashFont.unit)
                            .foregroundStyle(Ink.secondary)
                    }
                    .lineLimit(1)
                } else {
                    // A quiet dash, never a bold one (it would read as a minus sign).
                    Text("–")
                        .font(.system(.title3, design: .rounded))
                        .foregroundStyle(Ink.secondary)
                }
                let shortDelta = (k == .temperature && unitSystem == .imperial)
                    ? UnitFormatting.temperatureShortDelta(valueC: vital.value, meanC: vital.mean, system: .imperial)
                    : vital.short
                if let short = shortDelta {
                    Text(short)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Self.toneInk(vital.comparison.tone))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: false, vertical: wraps)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(vital.spoken(unitSystem))
        .accessibilityHint("Opens a card that explains it.")
    }

    /// The same colours as the Vitals card's comparison: better in green, notable in amber (each with
    /// its arrow), steady in grey.
    static func toneInk(_ tone: VitalComparison.Tone) -> Color {
        switch tone {
        case .better: return Status.goodInk
        case .notable: return Status.fairInk
        case .steady, .none: return Ink.secondary
        }
    }
}

// MARK: - Activity

/// One workout from the Apple Watch: its name, when and how long, and its heart rate. VoiceOver reads the three as one.
struct WatchWorkoutRow: View {
    let workout: WatchWorkout

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(WatchWorkoutWording.name(workout.kind)).font(DashFont.body).foregroundStyle(Ink.primary)
            Text(WatchWorkoutWording.time(workout)).font(.footnote).foregroundStyle(Ink.secondary)
            if let beats = WatchWorkoutWording.heartRate(workout) {
                Text(beats).font(.footnote).foregroundStyle(Ink.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct ActivityCard: View {
    @State var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let page: DayPage
    var isToday = false
    /// When today's steps were last read from the ring, already checked by the caller
    /// (`TodayView.todaysStepsReadAt`, `DashboardWording.stepsAsOfShown`): set only on today's card, for a
    /// read made today. The steps then say "As of 07:42" and the steps chart shades the hours since then
    /// as not synced yet, so they never look like hours without steps.
    var stepsReadAt: Date? = nil
    /// The page holds all of the last sync, and no other tab, page or sheet is in front of it: the starlings may rise.
    var birdsMayStart = false
    /// Sample mode only: this moment of their flight, held still for a picture.
    var birdsHeldAt: Double? = nil
    @Environment(\.units) private var unitSystem
    @AppStorage(DisplayPreferences.hideCaloriesKey) private var hideCalories = false
    @AppStorage(StepBirds.playedDayKey) private var birdsDay = ""
    @State private var birds: SwarmFlight?
    @State private var bar = CGSize.zero
    @State private var lineInSight = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appCovered) private var appCovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.redactionReasons) private var redactionReasons
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120
    @AppStorage(WatchWorkout.settingKey) private var showsWorkouts = false
    @State private var workouts = WatchWorkoutsOnCard()

    private var workoutsLook: WatchWorkoutsOnCard.Look {
        .init(day: page.iso, isOn: showsWorkouts,
              inSight: scenePhase == .active && !appCovered && !redactionReasons.contains(.placeholder))
    }

    /// `stepsReadAt`, on today's card only.
    private var asOf: Date? { isToday ? stepsReadAt : nil }

    /// "As of 07:42": the steps are what the ring had counted then.
    private func asOfLine(_ read: Date) -> some View {
        Text(DashboardWording.stepsAsOf(RingWording.hourMinute(read)))
            .font(.footnote).foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        DashCard(title: "Activity") {
            if let steps = page.steps {
                let target = dailyTarget
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(Wording.steps(steps) ?? "0").font(DashFont.statNumber).foregroundStyle(Ink.primary)
                            .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)   // "10,000" never wraps
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: steps)
                        // The day's own target (the line below names it), not the Activity score's fixed
                        // 10,000 reference: one goal for the count, the bar and VoiceOver (issue 23). A day
                        // with no Readiness score has no target: the count alone, no bar, nothing made up.
                        if let target {
                            Text("of \(Wording.steps(target.stepGoal) ?? "\(target.stepGoal)") steps")
                                .font(DashFont.body).foregroundStyle(Ink.secondary)
                        } else {
                            Text("steps").font(DashFont.body).foregroundStyle(Ink.secondary)
                        }
                    }
                    .staysClear(of: birds)
                    if let target {
                        PercentBar(value: target.barPercent(steps: steps), color: Metric.activity, height: 8)
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { bar = $0 }
                            .background { flight }
                            // Behind the words around it.
                            .zIndex(-1)
                        if isWellPast { wellPastLine.staysClear(of: birds) }
                    }
                    Text(UnitFormatting.activityDetails(distanceM: page.distanceM, kcal: page.kcal,
                                                        activeHours: page.activeHours,
                                                        system: unitSystem,
                                                        hideCalories: hideCalories))
                        .font(.footnote).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .staysClear(of: birds)
                    if let pace = stepPace {
                        Text(pace.summaryLine)
                            .font(.footnote).foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .staysClear(of: birds)
                    }
                    Text(targetLine(target))
                        .font(.footnote).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .staysClear(of: birds)
                    if let asOf { asOfLine(asOf).staysClear(of: birds) }
                }
                .compositingGroup()   // for `staysClear`
                .accessibilityElement(children: .combine)
                if let hourly = page.hourly {
                    Module(title: "Steps per hour", value: DashboardWording.busiestTitle(hourly),
                           ink: Metric.activityInk, info: .stepsCalories) {
                        stepsChart(hourly)
                    }
                    .id("chart-steps")   // the sample screen "chart-steps" scrolls here
                }
            } else {
                EmptyState("No step data for this day.", symbol: "figure.walk")
                // Today before the first steps: the time of the read, so "nothing counted yet" never looks
                // like "not synced".
                if let asOf { asOfLine(asOf) }
            }
            if showsWorkouts, !workouts.workouts(on: page.iso).isEmpty {
                Module(title: WatchWorkoutWording.title, caption: WatchWorkoutWording.source) {
                    ForEach(workouts.workouts(on: page.iso)) { WatchWorkoutRow(workout: $0) }
                }
                .id("workouts")   // the sample screen "workouts" scrolls here
            }
        }
        .task(id: workoutsLook) {
            let next = await workouts.after(workoutsLook) { await HealthKitWorkouts.load(day: $0) }
            if !Task.isCancelled { workouts = next }
        }
        .onChange(of: birdsMoment, initial: true) { _, now in
            if !now.wellPast { lineInSight = false }   // the line is gone, and says so itself only while it is there
            if !now.goesOn(playedDay: birdsDay), birdsHeldAt == nil { birds = nil }
        }
        .task(id: birdsMoment) {
            let now = birdsMoment
            guard now.starts(playedDay: birdsDay) else { return }
            try? await Task.sleep(for: .seconds(StepBirds.settles))
            guard !Task.isCancelled, bar.width > 0 else { return }   // the moment has changed, or the card is gone
            birdsDay = now.day
            birds = overTheBar()
        }
        .onChange(of: bar.width > 0, initial: true) { _, measured in
            guard measured, let birdsHeldAt else { return }
            birds = overTheBar()
            birds?.hold(at: birdsHeldAt)
        }
    }

    private var isWellPast: Bool {
        !redactionReasons.contains(.placeholder) && dailyTarget?.isWellPast(steps: page.steps) == true
    }

    /// What `StepBirds` decides on, read again with every change of the card.
    private var birdsMoment: StepBirds.Moment {
        StepBirds.Moment(day: page.iso, isToday: isToday, wellPast: isWellPast,
                         moves: !reduceMotion && !PowerMode.shared.isLow,
                         inSight: lineInSight && scenePhase == .active && !appCovered, complete: birdsMayStart)
    }

    /// How far they fly around the bar.
    private var air: CGSize { CGSize(width: bar.width + 2 * Space.m, height: 156) }

    private func overTheBar() -> SwarmFlight { .overTheBar(long: bar.width, thick: bar.height, canvas: air) }

    /// They rise from the full bar and land on it again. VoiceOver has the words under it.
    @ViewBuilder private var flight: some View {
        if let birds, birdsHeldAt != nil || birdsMoment.goesOn(playedDay: birdsDay) {
            SwarmView(flight: birds)
                .frame(width: air.width, height: air.height)
                .task(id: ObjectIdentifier(birds)) {
                    guard birdsHeldAt == nil else { return }
                    try? await Task.sleep(for: .seconds(StepBirds.flight.seconds))
                    if !Task.isCancelled { self.birds = nil }   // cancelled, it may be another flight's
                }
        }
    }

    /// What stays on a day well past its target, today's and any earlier day's (issue 168): a small bird that
    /// doesn't move, and the words, which VoiceOver reads. Nothing counts these days.
    private var wellPastLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "bird").accessibilityHidden(true)
            Text(DailyTargetWording.wellPastLine).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote).foregroundStyle(Metric.activityInk)
        .transition(.identity)
        .onScrollVisibilityChange(threshold: 0.9) { lineInSight = $0 }
    }

    /// Today's steps against the same hours of the 14 days before (`StepPaceComparison`), through the last
    /// whole hour before the steps were read, so a morning read is never compared with a whole afternoon.
    /// Nil before 07:00's read, after 22:00, or with fewer than 3 days to compare with.
    private var stepPace: StepPaceSummary? {
        guard isToday, let hourly = page.hourly, let history = page.stepHistory, let read = stepsReadAt,
              let readAt = WallMinute(instant: read, timeZone: .current), readAt.ringDay.iso == page.iso
        else { return nil }
        let throughHour = readAt.hour - 1
        return StepPaceComparison.compute(todayISO: page.iso, todayHourly: hourly, throughHour: throughHour,
                                          history: history)
    }

    /// Daily step target aligned with Readiness, normal-range flags, and body signals (D9); nil on a
    /// day with no Readiness score (issue 23).
    private var dailyTarget: DynamicDailyTarget? {
        DynamicDailyTarget.forDayIfReady(
            readiness: page.readiness.score,
            flagged: page.bodySignals || !page.readiness.flagged.isEmpty,
            earlyWarning: page.drift != nil
        )
    }

    /// The day's step target, after the minutes of raised heart rate when readings are close enough together.
    private func targetLine(_ target: DynamicDailyTarget?) -> String {
        let resting = page.vitals.first { $0.kind == .restingHR }
        let readings = page.dayHR.map { p -> RaisedHeartRate.Reading in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: p.time)
            return RaisedHeartRate.Reading(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), bpm: p.value)
        }
        let raised = RaisedHeartRate.compute(readings, restingHR: resting?.mean ?? resting?.value ?? 60)
        return DailyTargetWording.line(raised: raised, target: target, soFar: isToday)
    }

    /// The hour of the day now on the ring's wall clock, for the "now" line on today's chart.
    private var nowHour: Double { DashboardDates.nowHour() }

    private func stepsChart(_ hourly: [Int]) -> some View {
        let top = Double(hourly.max() ?? 0)
        let hi = max(1000, (top / 1000).rounded(.up) * 1000)
        // Only hours with steps get a column, from 0 up to the hour's steps. An hour with none (or one
        // that hasn't happened yet) stays empty, so the space right of "now" reads as "not yet".
        let walked = hourly.indices.filter { hourly[$0] > 0 }
        // Today: from the last read of the steps to now, lightly shaded, so hours the ring has not handed
        // over yet never look like hours without steps.
        let now = nowHour
        var unsynced: ClosedRange<Double>? = nil
        var spoken = DashboardWording.busiestHour(hourly)
        if let read = asOf,
           let span = DashboardWording.unsyncedSpan(readHour: DashboardDates.nowHour(read), nowHour: now) {
            unsynced = span
            spoken += ". " + DashboardWording.notSyncedSince(RingWording.hourMinute(read))
        }
        return VStack(alignment: .leading, spacing: Space.s) {
            Chart {
                if let span = unsynced {
                    RectangleMark(xStart: .value("Hour", span.lowerBound), xEnd: .value("Hour", span.upperBound),
                                  yStart: .value("Steps", 0.0), yEnd: .value("Steps", hi))
                        .foregroundStyle(Surface.band)
                    // Named in the caption below; VoiceOver reads it in the chart's value (`spoken`), as
                    // the chart is one element.
                }
                ForEach(walked, id: \.self) { h in
                    RectangleMark(xStart: .value("Hour", Double(h) + 0.15), xEnd: .value("Hour", Double(h) + 0.85),
                                  yStart: .value("Steps", 0.0), yEnd: .value("Steps", Double(hourly[h])))
                        .foregroundStyle(Metric.activity)
                        .cornerRadius(3)
                }
                if isToday {
                    RuleMark(x: .value("Now", now))
                        .foregroundStyle(Ink.secondary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        // Kept inside the plot across (never over the y axis numbers) and inside the chart's frame
                        // up and down (never into the module's title above).
                        .annotation(position: .top, alignment: .center, spacing: 2,
                                    overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .chart))) {
                            Text("now").font(DashFont.axis).foregroundStyle(Ink.secondary)
                        }
                }
            }
            .chartXScale(domain: 0.0...24.0)
            .chartYScale(domain: 0...hi)
            .chartXAxis {
                // A line every 6 hours; at large text sizes only the labels that fit (`thinnedLabels`).
                AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .foregroundStyle(Surface.hairline)
                }
                AxisMarks(values: thinnedLabels([0.0, 6.0, 12.0, 18.0], positions: [0, 0.25, 0.5, 0.75],
                                                names: [0, 6, 12, 18].map { ClockText.hour($0) }, chartWidth: chartWidth, text: axisText)) { value in
                    AxisValueLabel(centered: false, anchor: .topLeading, collisionResolution: .disabled) {
                        if let h = value.as(Double.self) {
                            Text(ClockText.hour(Int(h))).font(DashFont.axis).foregroundStyle(Ink.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
            .chartYAxis { dashYAxis(threeTicks(0...hi), text: axisText) { Wording.steps(Int($0)) ?? "0" } }
            .frame(height: chartHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Steps per hour")
            .accessibilityValue(spoken)
            ChartCaption(unsynced == nil ? DashboardWording.Caption.stepsPerHour : DashboardWording.stepsPerHourShaded)
        }
    }
}

// MARK: - Through the day

/// Stress, HRV and skin temperature through the chosen day: three modules on one 24-hour axis. One
/// crosshair runs across all three while a finger moves on any of them.
struct ThroughTheDayCard: View {
    let page: DayPage
    /// Called while the crosshair moves, so the day swipe can ignore that drag.
    var onScrub: () -> Void = {}
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @Environment(\.units) private var unitSystem
    @State var scrub: Date? = nil


    private var tempPoints: [ChartPoint] {
        guard unitSystem == .imperial else { return page.temp }
        return page.temp.map { p in
            ChartPoint(id: p.id, time: p.time,
                       value: UnitFormatting.temperatureValue(celsius: p.value, system: .imperial),
                       iso: p.iso, segment: p.segment)
        }
    }

    var body: some View {
        let shownStress = hideStress ? [] : page.stress
        let temps = tempPoints
        DashCard(title: "Through the day") {
            if shownStress.isEmpty && page.hrv.isEmpty && temps.isEmpty {
                EmptyState("No daytime readings for this day.")
            } else {
                if !hideStress {
                    SeriesChart(title: "Stress", points: page.stress, unit: "", decimals: 0, color: Metric.stress,
                                ink: Metric.stressInk, start: page.windowStart, end: page.windowEnd,
                                domain: 0...100, caption: DashboardWording.Caption.stress, scrub: $scrub,
                                haptics: true, info: .stress)
                }
                SeriesChart(title: "HRV", points: page.hrv, unit: "ms", decimals: 0, color: Metric.hrv,
                            ink: Metric.hrvInk, start: page.windowStart, end: page.windowEnd,
                            domain: niceDomain(page.hrv.map(\.value), minSpan: 20, step: 10),
                            caption: DashboardWording.Caption.hrv, scrub: $scrub, info: .hrv)
                SeriesChart(title: "Skin temperature", points: temps,
                            unit: UnitFormatting.temperatureUnit(system: unitSystem), decimals: 1,
                            color: Metric.temperature, ink: Metric.temperatureInk, start: page.windowStart,
                            end: page.windowEnd,
                            // 2 °C (or 4 °F) tall: a normal night's few tenths stay a gentle line, not a zigzag.
                            domain: niceDomain(temps.map(\.value), minSpan: unitSystem == .imperial ? 4.0 : 2.0, step: 1.0),
                            caption: DashboardWording.Caption.temperature, scrub: $scrub,
                            info: .skinTemperature)
            }
        }
        .onChange(of: scrub) { _, new in
            if new != nil { onScrub() }
        }
        .onChange(of: page.iso) { _, _ in scrub = nil }
    }
}

// MARK: - Daily tags

/// day-tags.json, next to ring.db in Library/Application Support/Ring: the folder is made as ring.db's
/// is, protected until the phone is first unlocked after a restart.
enum DayTagStore {
    static func url() throws -> URL {
        try RingFolder.file(DayTagFile.name)
    }

    static func read() -> DayTagFile.Contents {
        guard let file = try? url() else { return .unreadable }
        return DayTagFile.read(file)
    }
}

/// The Daily tags card (docs/SCORES.md "Daily tags"): the tags for `day`, those tapped most often with the rest behind
/// "More" (`TagShortList`), then each tag with enough nights next to the other nights, or, before any has enough, how
/// far along they are: in one sentence, and with the whole rule once "More" is open. A running experiment on a tag has a row
/// under the tags that asks how much or how late (docs/SCORES.md "Personal experiments"). The tags are read from
/// day-tags.json when the card appears (not with `readsFile` false: sample mode) and written after each tap.
/// With `saves` false (sample mode, and the dimmed copy of the previous day) a tap changes the screen only.
struct DailyTagsCard: View {
    /// The day the taps go to (`TagComparison.tagDay`): the page's day, or yesterday on today's page
    /// before the wake-up time, when `note` says so.
    let day: String
    let note: String?
    /// The day the card's clock is on (not the day the day list was last read on), and whether last night is
    /// in at that moment: which nights are compared.
    let today: String
    let lastNightIn: Bool
    /// The trend days (the last 30 days with data): the nights compared.
    let trends: [TrendDay]
    let saves: Bool
    let readsFile: Bool
    /// Whether the evening of `day` has come, or is past: a running experiment asks from then on.
    let evening: Bool
    /// Goes up when a restored backup added entries, so that the card reads them.
    let version: Int
    /// Starts with every tag on the card, for a screenshot in sample mode.
    var opensMore = false
    /// Nil until the file is read.
    @State private var contents: DayTagFile.Contents? = nil
    @State private var experiments = ExperimentLog()
    @State private var saveFailed = false
    /// This day before the last tap on it, for one-tap undo.
    @State private var undo: DayTagUndo? = nil
    /// Whether every tag is on the card, with the whole rule of the comparisons under them. Kept nowhere.
    @State private var more = false
    /// The tags tapped for `day` while the card is on the screen: one that is tapped off again stays where it is.
    @State private var tapped: Set<TagKind> = []

    var body: some View {
        DashCard(title: "Daily tags") {
            if let contents, let log = contents.shownLog {
                let rows = TagComparison.rows(log: log, nights: nights, today: today, lastNightIn: lastNightIn)
                VStack(alignment: .leading, spacing: Space.m) {
                    if let notice = contents.notice {
                        ChartCaption(notice)
                    }
                    ChartCaption(TagComparison.prompt(day: day))
                    if let note {
                        ChartCaption(note)
                    }
                    let asks = ExperimentAsk.all(experiments, on: day)
                    let short = TagShortList.tags(log, on: day, today: today, always: tapped.union(asks.map(\.tag)))
                    TagFlow(spacing: Space.s) {
                        ForEach(more ? TagKind.allCases : short, id: \.self) { tag in
                            TagButton(label: tag.label, symbol: tag.symbol, isOn: log.tags(on: day).contains(tag)) {
                                change { $0.toggle(tag, on: day) }
                            }
                        }
                        TagButton(label: DayTagLog.nothingLabel, symbol: "minus.circle", isOn: log.isNothing(on: day)) {
                            change { $0.toggleNothing(on: day) }
                        }
                        // With every tag on the card and a comparison under them, it would have nothing to show. "Less" stays
                        // until it is tapped, so it doesn't vanish when the last of the tags is tapped.
                        let hidesTags = short.count < TagKind.allCases.count
                        if more || hidesTags || rows.isEmpty {
                            MoreTagsButton(isOpen: $more, hidesTags: hidesTags)
                        }
                    }
                    ForEach(asks) { ask in
                        ExperimentAskRow(ask: ask, answer: log.answer(for: ask.tag, on: day),
                                         isOpen: ask.isOpen(log, on: day, evening: evening)) { answer in
                            change { $0.pick(answer, for: ask.tag, on: day) }
                        }
                    }
                    let unknown = log.unknownIDs(on: day).count
                    if unknown > 0 {
                        ChartCaption(TagComparison.unknownLine(unknown))
                    }
                    if saveFailed {
                        ChartCaption(TagComparison.saveFailed)
                    }
                    if let undo {
                        HStack(spacing: Space.s) {
                            Text("Tag updated")
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                            Button("Undo") {
                                change({ undo.apply(to: &$0) }, recordUndo: false)
                            }
                            .font(DashFont.caption.weight(.semibold))
                        }
                    }
                }
                comparisons(rows, log)
            } else if contents == .unreadable {
                VStack(spacing: Space.s) {
                    EmptyState(TagComparison.unreadable, symbol: "tag", context: "Daily tags")
                    Button { load() } label: {
                        Text("Try again")
                            .font(DashFont.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear {
            load()
            if opensMore { more = true }
        }
        .onChange(of: version) { _, _ in load() }
        .onChange(of: day) { _, _ in
            saveFailed = false
            undo = nil
            tapped = []
        }
    }

    /// Reads the tags and the experiments. Sample mode reads no file: it starts without tags and keeps what is tapped
    /// while the card is there.
    private func load() {
        guard readsFile else {
            contents = contents ?? DayTagFile.Contents.none
            experiments = ExperimentSample(today: today).log
            return
        }
        let read = DayTagStore.read()
        // Tags that are on the screen stay there when the file can't be read just now; a tap reads it again.
        if read != .unreadable || contents == nil { contents = read }
        // A restored backup can have brought back the day that Undo would change.
        if let log = read.shownLog, undo?.holds(in: log) == false { undo = nil }
        experiments = ExperimentStore.read().shownLog ?? ExperimentLog()
    }

    private var nights: [TagComparison.Night] {
        trends.map { TagComparison.Night(day: $0.iso, inBedMinutes: $0.nightMinutes, restingHR: $0.restingHR) }
    }

    /// Each tag with enough nights, one sentence for each measure, then the footer; before that, the line
    /// that says how far along the tags are.
    @ViewBuilder private func comparisons(_ rows: [TagComparison.Row], _ log: DayTagLog) -> some View {
        if rows.isEmpty {
            let progress = TagComparison.progress(log: log, nights: nights, today: today, lastNightIn: lastNightIn)
            ChartCaption(more ? TagComparison.progressLine(days: progress.days, tags: progress.tags, later: progress.later)
                         : TagComparison.progressShort(days: progress.days))
        } else {
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach(rows, id: \.tag) { row in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(row.tag.label).font(DashFont.moduleTitle).foregroundStyle(Ink.primary)
                        ForEach(row.comparisons, id: \.measure) { comparison in
                            Text(TagComparison.sentence(comparison))
                                .font(DashFont.body)
                                .foregroundStyle(Ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                ChartCaption(TagComparison.footer)
            }
        }
    }

    /// Changes the tags and saves them. The screen changes only once the save worked, so it never shows a
    /// tap the file does not have; a failed save is said under the tags and read out by VoiceOver. The change is made
    /// to what the file has now, not to what the card read: a backup may have brought back days since.
    private func change(_ edit: (inout DayTagLog) -> Void, recordUndo: Bool = true) {
        guard let was = saves ? DayTagStore.read() : contents, var log = was.shownLog else { return failed() }
        let previous = log
        edit(&log)
        // "No" under "Nothing to tag" says what that says already.
        guard log != previous else {
            if !recordUndo { undo = nil }
            return
        }
        let next = recordUndo ? DayTagUndo(day: day, before: previous, after: log) : nil
        tapped.formUnion(previous.tags(on: day).union(log.tags(on: day)))
        guard saves else {
            (contents, undo) = (.log(log), next)
            return
        }
        do {
            try DayTagFile.save(log, to: try DayTagStore.url(), was: was)
            (contents, undo) = (.log(log), next)
            saveFailed = false
        } catch {
            failed()
        }
    }

    private func failed() {
        saveFailed = true
        AccessibilityNotification.Announcement(TagComparison.saveFailed).post()
    }
}

/// A running experiment under the tags: which day of it this is and, once `isOpen`, how much or how late, with "No"
/// first. Leaving it open is fine: a tap on the tag alone is a yes.
private struct ExperimentAskRow: View {
    let ask: ExperimentAsk
    let answer: TagAnswer?
    let isOpen: Bool
    let pick: (TagAnswer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(ask.line)
                .font(DashFont.caption.weight(.semibold))
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isOpen {
                Text(ask.tag.amountQuestion)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                TagFlow(spacing: Space.s) {
                    ForEach(ask.tag.amountChoices) { choice in
                        TagButton(label: choice.label, symbol: "circle", isOn: answer == choice.answer) { pick(choice.answer) }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(ask.tag.label). \(ask.tag.amountQuestion)")
            }
        }
    }
}

/// One tag: its symbol and name, outlined (nothing in a card has a fill of its own). A tag that is on has
/// a checkmark in place of its symbol and a dark, thicker edge, so on and off differ in shape, not only
/// in colour. Both symbols are laid out, one of them hidden, so a tap never changes the button's width
/// and never moves a tag to another row.
struct TagButton: View {
    let label: String
    let symbol: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xs) {
                ZStack {
                    Image(systemName: symbol).opacity(isOn ? 0 : 1)
                    Image(systemName: "checkmark").opacity(isOn ? 1 : 0)
                }
                .accessibilityHidden(true)
                Text(label)
            }
            .font(DashFont.body)
            .foregroundStyle(Ink.primary)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.xs)
            .frame(minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous)
                .strokeBorder(isOn ? Ink.primary : Surface.hairline, lineWidth: isOn ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// "More" at the end of the tags, and "Less" once everything is there. It has no outline, so it doesn't look like one more tag.
private struct MoreTagsButton: View {
    @Binding var isOpen: Bool
    /// Whether there are tags behind it, or only the rule of the comparisons.
    let hidesTags: Bool

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: Space.xs) {
                Text(isOpen ? "Less" : "More")
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").imageScale(.small).accessibilityHidden(true)
            }
            .font(DashFont.body)
            .foregroundStyle(Ink.secondary)
            .padding(.horizontal, Space.m)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOpen ? "Less, Daily tags" : "More, Daily tags")
        .accessibilityHint(isOpen ? "" : hidesTags ? "Shows the rest of the tags, before this button" : "Shows how the comparisons work")
    }
}

/// Views in rows, as many to a row as fit, each row from the leading edge (the tags). A view wider than
/// the row gets the row's width.
struct TagFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let laid = arrangement(width: width, sizes: measured(subviews, width: width))
        return CGSize(width: proposal.width ?? laid.size.width, height: laid.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measured(subviews, width: bounds.width)
        let laid = arrangement(width: bounds.width, sizes: sizes)
        for (k, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + laid.origins[k].x, y: bounds.minY + laid.origins[k].y),
                       anchor: .topLeading, proposal: ProposedViewSize(sizes[k]))
        }
    }

    /// Each view's own size, or its size at the row's width when it is wider than that.
    private func measured(_ subviews: Subviews, width: CGFloat) -> [CGSize] {
        subviews.map { view in
            let ideal = view.sizeThatFits(.unspecified)
            return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    /// Where each view goes, from the top leading corner, and the size of the whole.
    private func arrangement(width: CGFloat, sizes: [CGSize]) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for size in sizes {
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}

/// One series through time, in the module pattern: title and latest value (or the crosshair's reading),
/// the line, its caption, and a VoiceOver summary. Draws nothing when the series is empty.
struct SeriesChart: View {
    @State var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let title: String
    let points: [ChartPoint]
    let unit: String
    let decimals: Int
    let color: Color
    let ink: Color
    let start: Date
    let end: Date
    let domain: ClosedRange<Double>
    let caption: String
    @Binding var scrub: Date?
    var haptics = false
    /// The explainer card behind the info button next to the title.
    var info: Explainer? = nil
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    // A no-break space: at large text sizes "°C" never wraps onto a line of its own.
    private var unitSuffix: String { unit.isEmpty ? "" : "\u{00A0}" + unit }

    /// The reading nearest the crosshair, if one is within the gap that would break the line.
    private var selected: ChartPoint? {
        guard let scrub,
              let p = points.min(by: { abs($0.time.timeIntervalSince(scrub)) < abs($1.time.timeIntervalSince(scrub)) }),
              abs(p.time.timeIntervalSince(scrub)) <= DashboardDates.gapSeconds else { return nil }
        return p
    }

    private var titleValue: String {
        if let scrub {
            let p = selected
            let value = p.map { DashboardWording.number($0.value, decimals: decimals) + unitSuffix } ?? "no reading"
            return ringClockMinute(p?.time ?? scrub) + " · " + value
        }
        return "latest " + DashboardWording.number(points.last?.value, decimals: decimals) + unitSuffix
    }

    var body: some View {
        if !points.isEmpty {
            Module(title: title, value: titleValue, ink: ink, info: info) {
                Chart {
                    DashLine(points: points.map { LinePoint(id: $0.id, x: $0.time, y: $0.value, segment: $0.segment) },
                             color: color)
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: start...end)
                .chartYScale(domain: domain)
                .chartXAxis { clockAxis(every: 6, domain: start...end, chartWidth: chartWidth, text: axisText) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                .chartYAxis { dashYAxis(threeTicks(domain), text: axisText) { DashboardWording.number($0, decimals: decimals) } }
                .chartXSelection(value: $scrub)
                .frame(height: chartHeight)
                .sensoryFeedback(.selection, trigger: haptics ? selected?.id : nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(DashboardWording.rangeSummary(points.map(\.value), unit: unit, decimals: decimals))
                ChartCaption(caption)
            }
        }
    }
}

// MARK: - Trends

/// The 14-day range of one day, for the trend charts' neutral band.
struct TrendBand: Identifiable {
    var id: String { iso }
    let iso: String
    let label: String
    let low: Double
    let high: Double
}

/// A trend's points, one per day with a value, broken where a day has none.
func trendPoints(_ days: [TrendDay], _ value: (TrendDay) -> Double?) -> [LinePoint<String>] {
    trendPoints(days.map { (label: $0.label, value: value($0)) })
}

func trendPoints(_ days: [(label: String, value: Double?)]) -> [LinePoint<String>] {
    var out: [LinePoint<String>] = []
    var segment = 0
    for (k, d) in days.enumerated() {
        if let v = d.value {
            out.append(LinePoint(id: k, x: d.label, y: v, segment: segment))
        } else if let last = out.last, last.segment == segment {
            segment += 1
        }
    }
    return out
}

/// How a trend chart's y axis is set: a fixed range with its labels, or the smallest tidy range.
enum TrendScale {
    case fixed(ClosedRange<Double>, ticks: [Double])
    case nice(minSpan: Double, step: Double)

    func resolve(_ values: [Double], bands: [ClosedRange<Double>]) -> (domain: ClosedRange<Double>, ticks: [Double]) {
        switch self {
        case .fixed(let d, let ticks):
            return (d, ticks)
        case .nice(let span, let step):
            let d = niceDomain(values, band: bands, minSpan: span, step: step)
            return (d, threeTicks(d))
        }
    }
}

struct ScoreTrendRow: View {
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let title: String
    let color: Color
    let ink: Color
    let days: [TrendDay]
    let value: (TrendDay) -> Int?
    let showsAxis: Bool
    let inProgress: Bool
    /// The explainer card behind the info button next to the title.
    var info: Explainer? = nil
    /// Starlings land on the days when the row first shows and when the range changes (`NightBirds`).
    var birds = false
    @State var scrub: String? = nil
    /// The chart's width, for the dates that fit under it (`dayAxis`).
    @State var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    @ScaledMetric(relativeTo: .body) var rowHeight: CGFloat = 56

    var body: some View {
        let row = ScoreTrend(scores: days.map(value), labels: days.map(\.label), inProgress: inProgress)
        // The line is the finished days only: today's score in progress is a hollow dot on its own, or,
        // when it is under the row, only the title's "7 so far".
        let finished = trendPoints(zip(days, row.finished).map { (label: $0.label, value: $1.map(Double.init)) })
        VStack(alignment: .leading, spacing: Space.s) {
            ChartTitle(title: title, value: row.title(chosen: scrub), color: ink, info: info)
                .zIndex(1)   // in front of the birds
            if finished.isEmpty && row.today == nil {
                Text("No scores in these days.").font(.footnote).foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            } else {
                let chart = Chart {
                    DashLine(points: finished, color: color)
                    if let dot = row.todayDot, let day = days.last?.label {
                        PointMark(x: .value("X", day), y: .value("Value", dot))
                            .foregroundStyle(color)
                            .symbolSize(64)
                        PointMark(x: .value("X", day), y: .value("Value", dot))
                            .foregroundStyle(Surface.card)
                            .symbolSize(22)
                    }
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: days.map(\.label))
                .chartYScale(domain: row.domain)
                .chartYAxis { dashYAxis(row.ticks, text: axisText) { DashboardWording.number($0, decimals: 0) } }
                .chartXSelection(value: $scrub)
                .chartBackground { proxy in
                    if birds { nightBirds(finished, proxy) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title) over \(days.count) days")
                .accessibilityValue(row.spoken)
                if showsAxis {
                    chart
                        .chartXAxis { dayAxis(days.map(\.label), chartWidth: chartWidth, text: axisText) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                        .frame(height: rowHeight + 18)
                } else {
                    chart
                        .chartXAxis(.hidden)
                        .frame(height: rowHeight)
                }
            }
        }
    }

    /// Where the birds land: on the days' own points.
    private func nightBirds(_ points: [LinePoint<String>], _ proxy: ChartProxy) -> NightBirds {
        NightBirds(range: days.count, places: { (plot: CGRect) -> [CGPoint] in
            points.compactMap { (point: LinePoint<String>) -> CGPoint? in
                guard let x = proxy.position(forX: point.x), let y = proxy.position(forY: point.y) else { return nil }
                return CGPoint(x: plot.minX + x, y: plot.minY + y)
            }
        }, plot: proxy.plotFrame)
    }
}

/// The three scores as three small rows in the module pattern (each row's title is its legend).
/// Today's Activity in progress (until its steps were read at or after 21:00) is a hollow dot with no line
/// to it, "so far" (`ScoreTrend`).
struct ScoresTrendCard: View {
    let days: [TrendDay]
    /// The last day is today and its Activity is still in progress.
    let activityInProgress: Bool

    var body: some View {
        DashCard(title: "Scores") {
            if days.allSatisfy({ $0.readiness == nil && $0.sleep == nil && $0.activity == nil }) {
                EmptyState("No scores in these days.", context: "Scores")
            } else {
                VStack(alignment: .leading, spacing: Space.l) {
                    ScoreTrendRow(title: "Readiness", color: Metric.readiness, ink: Metric.readinessInk, days: days,
                                  value: { $0.readiness }, showsAxis: false, inProgress: false, info: .readiness)
                    ScoreTrendRow(title: "Sleep", color: Metric.sleep, ink: Metric.sleepInk, days: days,
                                  value: { $0.sleep }, showsAxis: false, inProgress: false, info: .sleep, birds: true)
                        // The birds fly behind the words of the rows around this one.
                        .zIndex(-1)
                    ScoreTrendRow(title: "Activity", color: Metric.activity, ink: Metric.activityInk, days: days,
                                  value: { $0.activity }, showsAxis: true,
                                  inProgress: activityInProgress, info: .activity)
                    ChartCaption(DashboardWording.Caption.scoresTrend)
                }
            }
        }
    }
}

/// One measure over the chosen days, in the module pattern, with the person's usual range as a neutral
/// band where there is one.
struct TrendChart: View {
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let title: String
    let unit: String
    let decimals: Int
    let color: Color
    let ink: Color
    let days: [TrendDay]
    let value: (TrendDay) -> Double?
    let band: (TrendDay) -> ClosedRange<Double>?
    let scale: TrendScale
    let caption: String
    /// The explainer card behind the info button next to the title.
    var info: Explainer? = nil
    @State var scrub: String? = nil
    /// The chart's width, for the dates that fit under it (`dayAxis`).
    @State var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    private var unitSuffix: String { unit.isEmpty ? "" : (unit == "%" ? "%" : "\u{00A0}" + unit) }

    private func titleValue(_ pts: [LinePoint<String>]) -> String? {
        if let scrub {
            let v = days.first { $0.label == scrub }.flatMap(value)
            return scrub + " · " + (v.map { DashboardWording.number($0, decimals: decimals) + unitSuffix } ?? "no data")
        }
        guard let last = pts.last else { return nil }
        let v = DashboardWording.number(last.y, decimals: decimals) + unitSuffix
        // "latest 39" only when it is the last day shown; otherwise say which day it is ("15 Nov · 39").
        return last.x == days.last?.label ? "latest " + v : last.x + " · " + v
    }

    var body: some View {
        let pts = trendPoints(days, value)
        let bands = days.compactMap { d in
            band(d).map { TrendBand(iso: d.iso, label: d.label, low: $0.lowerBound, high: $0.upperBound) }
        }
        let axis = scale.resolve(pts.map(\.y), bands: bands.map { $0.low...$0.high })
        Module(title: title, value: titleValue(pts), ink: ink, info: info) {
            if pts.isEmpty {
                EmptyState("No data in these days.", context: title)
            } else {
                Chart {
                    ForEach(bands) { b in
                        AreaMark(x: .value("Day", b.label), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                            .foregroundStyle(Surface.band)
                            .interpolationMethod(.linear)
                    }
                    DashLine(points: pts, color: color)
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: days.map(\.label))
                .chartYScale(domain: axis.domain)
                .chartXAxis { dayAxis(days.map(\.label), chartWidth: chartWidth, text: axisText) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                .chartYAxis { dashYAxis(axis.ticks, text: axisText) { DashboardWording.number($0, decimals: decimals) } }
                .chartXSelection(value: $scrub)
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title) over \(days.count) days")
                .accessibilityValue(DashboardWording.rangeSummary(pts.map(\.y), unit: unit, decimals: decimals))
            }
            ChartCaption(caption)
        }
    }
}

/// Steps per day, against the dashed 10,000 line, the Activity score's fixed reference (labelled on the axis). Today's bar, until its steps
/// were read at or after 21:00, is faded and called "so far", the same rule as today's Activity score.
struct StepsTrend: View {
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let days: [TrendDay]
    var inProgress = false
    @Environment(\.colorScheme) var colorScheme
    @State var scrub: String? = nil
    /// The chart's width, for the dates that fit under it (`dayAxis`).
    @State var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    private struct Bar: Identifiable {
        /// The day's place in `days`.
        let id: Int
        let label: String
        let value: Double
    }

    var body: some View {
        let bars = days.enumerated().compactMap { k, d in d.steps.map { Bar(id: k, label: d.label, value: Double($0)) } }
        let top = max(Double(DashboardWording.stepGoal), bars.map(\.value).max() ?? 0)
        let goal = Double(DashboardWording.stepGoal)
        let hi = (top / 5000).rounded(.up) * 5000
        // Three labels with the reference always one of them, so the dashed line has its number.
        let ticks: [Double] = hi > goal ? [0, goal, hi] : [0, goal / 2, goal]
        let trend = StepsTrendDays(steps: days.map(\.steps), labels: days.map(\.label), inProgress: inProgress)
        Module(title: "Steps", value: trend.title(chosen: scrub), ink: Metric.activityInk, info: .stepsCalories) {
            if bars.isEmpty {
                EmptyState("No steps in these days.", symbol: "figure.walk", context: "Steps")
            } else {
                Chart {
                    ForEach(bars) { b in
                        BarMark(x: .value("Day", b.label), y: .value("Steps", b.value), width: .ratio(0.6))
                            .foregroundStyle(Metric.activity.opacity(trend.isFaded(b.id) ? inProgressOpacity(colorScheme) : 1))
                            .cornerRadius(3)
                    }
                    RuleMark(y: .value("Activity score reference", goal))
                        .foregroundStyle(Ink.secondary.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: days.map(\.label))
                .chartYScale(domain: 0...hi)
                .chartXAxis { dayAxis(days.map(\.label), chartWidth: chartWidth, text: axisText) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                .chartYAxis { dashYAxis(ticks, text: axisText) { compactCount($0) } }
                .chartXSelection(value: $scrub)
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Steps over \(days.count) days")
                .accessibilityValue(trend.spoken)
            }
            ChartCaption(DashboardWording.Caption.stepsTrend)
        }
    }
}

extension String {
    /// "very low" -> "Very low"; "76%" stays.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Sleep need picture

/// The last 14 nights as one bar each (time in bed, in hours) against a dashed line at the sleep need.
/// One colour for every bar: a short night is a shorter bar, never a red one. A night with no record
/// has no bar (it is not drawn as 0).
struct SleepNightsPicture: View {
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.legibilityWeight) var legibilityWeight
    /// The axis labels' text size and Bold Text, from this view's environment.
    private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }
    let nights: [Int?]
    let need: Int
    @ScaledMetric(relativeTo: .body) private var chartHeight: CGFloat = 120

    private struct Bar: Identifiable {
        let id: Int
        let hours: Double?
    }

    var body: some View {
        let bars = nights.enumerated().map { Bar(id: $0.offset, hours: $0.element.map { Double($0) / 60 }) }
        let needHours = Double(need) / 60
        // At least 1.5 h above the need, so the need's label and the top label never touch.
        let top = max(10, ceil((bars.compactMap(\.hours).max() ?? 0) + 0.5), ceil(needHours + 1.5))
        Module(title: SleepBalanceWording.pictureTitle) {
            Chart {
                ForEach(bars) { b in
                    if let h = b.hours {
                        // Each bar takes 60% of its night's slot in x units (Doubles, like the scale's domain), so
                        // at any width and text size bars never touch or cover a missing night's gap.
                        // RectangleMark, not BarMark(xStart:xEnd:y:), which is a floating horizontal pill at y
                        // (docs/APP-DESIGN.md, the hourly steps chart).
                        RectangleMark(xStart: .value("Night", Double(b.id) - 0.3), xEnd: .value("Night", Double(b.id) + 0.3),
                                      yStart: .value("Hours", 0.0), yEnd: .value("Hours", h))
                            .foregroundStyle(Metric.sleep)
                            .cornerRadius(3)
                    }
                }
                RuleMark(y: .value("Sleep need", needHours))
                    .foregroundStyle(Ink.secondary.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .chartXScale(domain: -0.5...Double(nights.count) - 0.5)
            .chartXAxis(.hidden)
            .chartYScale(domain: 0...top)
            .chartYAxis { dashYAxis([0, needHours, top], text: axisText) { $0 == 0 ? "0" : DashboardWording.shortDuration(Int(($0 * 60).rounded())) } }
            .frame(height: chartHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SleepBalanceWording.pictureTitle)
            .accessibilityValue(SleepBalanceWording.pictureSpoken(nights, need: need))
            ChartCaption(SleepBalanceWording.pictureCaption(need: need))
        }
    }
}
