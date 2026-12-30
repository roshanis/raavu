import Charts
import CoreText
import RingDiaryCore
import SwiftUI
import UIKit

// The app's design system (docs/APP-DESIGN.md, sections 2 and 3): the cards, charts and other shared
// views, and every screen uses these instead of its own values. The tokens they use (every colour, type
// style, space and radius, with the colour rules) are in Shared/Palette.swift, which the home screen
// widget compiles too.

// MARK: - Cards and page chrome

/// The one card style: padding 20, white (or dark green) card, continuous corners, a hairline edge, no
/// shadow. Nothing inside a card has a fill of its own.
struct DashCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Surface.hairline, lineWidth: 0.5))
    }
}

extension View {
    func dashCard() -> some View { modifier(DashCardStyle()) }

    /// A tab's scrolling page: the warm page colour, 16 at the sides, and a navigation bar that stays
    /// on the page colour once cards scroll under it.
    /// `barAlwaysShown` false (Today's moment colour behind the top of the page): the bar is clear at the
    /// top of the page, so the colour shows behind the title, and takes the page colour once cards scroll
    /// under it.
    func dashPage(barAlwaysShown: Bool = true) -> some View {
        self
            .contentMargins(.horizontal, Space.l, for: .scrollContent)
            .background(Surface.page)
            .toolbarBackground(Surface.page, for: .navigationBar)
            .toolbarBackground(barAlwaysShown ? .visible : .automatic, for: .navigationBar)
    }
}

/// A card with a title, an optional line on the right, and its modules 24 apart.
struct DashCard<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                    Spacer(minLength: Space.s)
                    if let trailing { Text(trailing).font(DashFont.body).foregroundStyle(Ink.secondary) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                    if let trailing { Text(trailing).font(DashFont.body).foregroundStyle(Ink.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Space.xxl) {
                content
            }
        }
        .dashCard()
    }
}

/// The Through-the-day pattern, used everywhere: a title with its value on the right, the content
/// (usually a chart) under it, and one plain grey sentence. With `info`, a small info button after the
/// title opens that metric's explainer card.
struct Module<Content: View>: View {
    let title: String
    var value: String? = nil
    var ink: Color = Ink.primary
    var caption: String? = nil
    var info: Explainer? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ChartTitle(title: title, value: value, color: ink, info: info)
            content
            if let caption { ChartCaption(caption) }
        }
    }
}

/// A module's title, with its value on the right in the metric's ink, on one baseline. The words are
/// hidden from VoiceOver (the chart's own summary says them); the info button, when there is one, is not.
struct ChartTitle: View {
    let title: String
    let value: String?
    var color: Color = Ink.primary
    var info: Explainer? = nil

    var body: some View {
        // Title and value on one line while both fit whole; otherwise (large text sizes) the value goes
        // on its own line under the title, so "latest 36.5 °C" is never cut to "latest 36…".
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                heading
                Spacer(minLength: Space.s)
                valueText
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                heading
                valueText
            }
        }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(title).font(DashFont.moduleTitle).foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            if let info { ExplainerButton(explainer: info) }
        }
    }

    @ViewBuilder private var valueText: some View {
        if let value {
            Text(value).font(DashFont.moduleValue).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }
}

/// The one plain line under every chart: what it shows.
struct ChartCaption: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(DashFont.caption)
            .foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What a card or module says when it has nothing to show: a quiet symbol and the sentence, centred,
/// with a minimum height so the card doesn't collapse. `context` names the metric for VoiceOver ("HRV.
/// No data in these days.") where the chart title is hidden from it.
struct EmptyState: View {
    let text: String
    let symbol: String
    let context: String?

    init(_ text: String, symbol: String = "waveform.path", context: String? = nil) {
        self.text = text
        self.symbol = symbol
        self.context = context
    }

    var body: some View {
        VStack(spacing: Space.s) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Ink.secondary)
            Text(text)
                .font(DashFont.body)
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 96)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(context.map { "\($0). \(text)" } ?? text)
    }
}

/// Privacy mode (promise P2): while it is on, the readings are not drawn at all and this cover stands in
/// their place, so no number, chart, ring, colour, animation, explainer or VoiceOver label can show them.
/// `.redacted` alone left charts, colours and spoken labels in place. (From Codex's PR 71.)
struct PrivacyCoverModifier: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        Group {
            if let cover = DisplayPreferences.privacyCover(enabled: enabled) {
                VStack(spacing: Space.s) {
                    Image(systemName: cover.symbol)
                        .font(.title2)
                        .foregroundStyle(Ink.secondary)
                    Text(cover.title)
                        .font(DashFont.body.weight(.semibold))
                        .foregroundStyle(Ink.secondary)
                    Text(cover.detail)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(cover.title). \(cover.detail)")
            } else {
                content
            }
        }
        // No animation may carry the last reading across the switch.
        .transaction { if enabled { $0.disablesAnimations = true; $0.animation = nil } }
    }
}

extension View {
    /// Puts the Privacy mode cover in place of this view while `enabled` (promise P2).
    func privacyCover(_ enabled: Bool) -> some View { modifier(PrivacyCoverModifier(enabled: enabled)) }
}

/// A settings row: the label, and its value in `Ink.secondary` (the system's secondary grey is about
/// 3.4:1 on the page and the card, below AA).
struct ValueRow: View {
    let label: String
    let value: String

    init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        LabeledContent {
            Text(value).foregroundStyle(Ink.secondary)
        } label: {
            Text(label)
        }
    }
}

/// A coloured square for a stage name.
struct Swatch: View {
    let color: Color
    @ScaledMetric(relativeTo: .footnote) var size: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(color).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A hairline between rows.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Surface.hairline).frame(height: 0.5).accessibilityHidden(true)
    }
}

/// A thin horizontal bar, 0 to 100, on the track (`Surface.track`).
struct PercentBar: View {
    let value: Int
    let color: Color
    @ScaledMetric private var height: CGFloat

    init(value: Int, color: Color, height: CGFloat = 6) {
        self.value = value
        self.color = color
        _height = ScaledMetric(wrappedValue: height, relativeTo: .body)
    }

    var body: some View {
        Capsule()
            .fill(Surface.track)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Capsule().fill(color).frame(width: g.size.width * CGFloat(max(0, min(value, 100))) / 100)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Score ring and brand mark

/// A score's ring: a flat arc in the metric's mark colour on the track (`Surface.track`), the number inside.
/// Today's Activity in progress ("In progress") draws its arc faded, so a morning score never reads as
/// final. With no score, only the track and an en dash.
struct ScoreRing: View {
    let score: Int?
    let color: Color
    var inProgress = false
    @ScaledMetric private var scaled: CGFloat
    /// The ring stops growing here with larger text (the hero's three must fit a 375pt-wide phone).
    let maxSize: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var shown = false

    init(score: Int?, color: Color, inProgress: Bool = false, size: CGFloat = 84,
         maxSize: CGFloat = .infinity) {
        self.score = score
        self.color = color
        self.inProgress = inProgress
        self.maxSize = maxSize
        _scaled = ScaledMetric(wrappedValue: size, relativeTo: .title)
    }

    private var size: CGFloat { min(scaled, maxSize) }

    private var fraction: CGFloat { CGFloat(max(0, min(score ?? 0, 100))) / 100 }

    var body: some View {
        let line = size * 0.10
        ZStack {
            // The track and the arc (Shared/ScoreArc.swift, shared with the widget); the animation stays here.
            ScoreArc(fraction: score == nil ? nil : (shown ? fraction : 0), color: color, lineWidth: line,
                     faded: inProgress ? inProgressOpacity(colorScheme) : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: score)
            Text(score.map(String.init) ?? "–")
                .font(DashFont.heroNumber)
                .foregroundStyle(score == nil ? Ink.secondary : Ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: size * 0.7)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: score)
        }
        .frame(width: size, height: size)
        .onAppear {
            if reduceMotion {
                shown = true
            } else {
                withAnimation(.spring(duration: 0.8)) { shown = true }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The app's mark: three concentric arcs in the three score colours (Readiness, Sleep, Activity).
struct BrandMark: View {
    var size: CGFloat = 96
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var shown = false

    var body: some View {
        // 8pt strokes with 5pt gaps at 96pt: diameters 96, 70 and 44, so the inner arc reads as a ring.
        let line = size * 8 / 96
        let step = 2 * (line + size * 5 / 96)
        ZStack {
            arc(Metric.readiness, trim: 0.9, diameter: size, line: line)
            arc(Metric.sleep, trim: 0.75, diameter: size - step, line: line)
            arc(Metric.activity, trim: 0.6, diameter: size - 2 * step, line: line)
        }
        .frame(width: size, height: size)
        .onAppear {
            if reduceMotion {
                shown = true
            } else {
                withAnimation(.spring(duration: 1.0)) { shown = true }
            }
        }
        .accessibilityHidden(true)
    }

    private func arc(_ color: Color, trim: CGFloat, diameter: CGFloat, line: CGFloat) -> some View {
        ZStack {
            Circle().strokeBorder(Surface.track, lineWidth: line)
            Circle()
                .inset(by: line / 2)
                .trim(from: 0, to: shown ? trim : 0)
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: diameter, height: diameter)
    }
}

// MARK: - Stats, banner, calibrating

/// A label over a number and its unit, with no box around it (battery level, drain, time left).
/// A third of a phone's row is narrow: "100" with a battery symbol and "%" did not fit and the number
/// wrapped ("10" over "0"). The number and its unit are one Text on one line: the symbol gives way
/// first, and only then do the number and unit shrink together (never the unit alone to "…").
struct StatColumn: View {
    let label: String
    let value: String
    var unit: String = ""
    var symbol: String? = nil
    var symbolColor: Color = Ink.secondary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote).foregroundStyle(Ink.secondary)
            ViewThatFits(in: .horizontal) {
                if symbol != nil { reading(withSymbol: true) }
                reading(withSymbol: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func reading(withSymbol: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if withSymbol, let symbol {
                Image(systemName: symbol).font(.body).foregroundStyle(symbolColor).accessibilityHidden(true)
            }
            valueAndUnit
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    /// "100 %" as one Text, so it scales as a whole and the unit is never cut off on its own.
    private var valueAndUnit: Text {
        let number = Text(verbatim: value).font(DashFont.statNumber).foregroundStyle(Ink.primary)
        guard !unit.isEmpty else { return number }
        let unitText = Text(verbatim: unit).font(DashFont.unit).foregroundStyle(Ink.secondary)
        return Text("\(number) \(unitText)").font(DashFont.unit)
    }
}

/// A row of StatColumns with hairlines between them; a column at accessibility sizes.
struct StatRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) var typeSize
    @ViewBuilder var content: Content

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.m) { content }
        } else {
            HStack(alignment: .top, spacing: Space.m) { content }
        }
    }
}

/// A text and what belongs at the other end of its line; below each other at accessibility sizes, where neither
/// has the width for its longest word.
struct EndsRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) var typeSize
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.xs) {
                leading
                trailing
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                leading
                Spacer(minLength: Space.s)
                trailing
            }
        }
    }
}

/// The hairline between two StatColumns (hidden when they stack).
struct StatDivider: View {
    @Environment(\.dynamicTypeSize) var typeSize

    var body: some View {
        if !typeSize.isAccessibilitySize {
            Rectangle().fill(Surface.hairline).frame(width: 0.5, height: 32).accessibilityHidden(true)
        }
    }
}

/// Something that needs attention: a card with a thin amber edge, its symbol and one sentence, and
/// optionally the one button that does what the sentence asks ("Show this phone's data").
struct Banner: View {
    let text: String
    let symbol: String
    var actionTitle: String? = nil
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: symbol).foregroundStyle(Status.fairInk).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                Text(text)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle {
                    Button(actionTitle, action: action)
                        .font(DashFont.body.weight(.semibold))
                        .tint(Ink.primary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, Space.m)
        .overlay(alignment: .leading) {
            Capsule().fill(Status.fair).frame(width: 3)
        }
        .dashCard()
        .accessibilityElement(children: actionTitle == nil ? .combine : .contain)
    }
}

/// A settings row's label with its symbol in one column, so rows with wide symbols
/// (dot.radiowaves.left.and.right) and narrow ones (folder) start their words at the same place.
struct RowIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowIconLabel(icon: configuration.icon, title: configuration.title)
    }
}

/// The symbols grow with the text size, so their column does too: at the largest sizes a fixed one let the
/// wide symbol run into the words.
private struct RowIconLabel<Icon: View, Title: View>: View {
    let icon: Icon
    let title: Title
    /// The widest symbol at the text size in use (about 23pt at the standard size).
    @ScaledMetric(relativeTo: .body) private var widest: CGFloat = 23

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            icon.frame(width: max(28, widest), alignment: .center)
            title
        }
    }
}

/// While Readiness has fewer than 3 nights to compare with: "Calibrating · 2 of 3 nights · Readiness is
/// a rough estimate until then" with a small bar, so the honest words are on screen. VoiceOver reads the
/// full sentence. The words alone (`uncounted`) while the line under the score counts the nights learned.
struct CalibratingPill: View {
    let nights: Int
    var uncounted = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(uncounted ? DashboardWording.calibratingUncounted : DashboardWording.calibratingShort(nights: nights))
                .font(.footnote)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !uncounted {
                ProgressView(value: Double(max(0, min(nights, 3))), total: 3)
                    .tint(Metric.readiness)
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Surface.track, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(uncounted ? DashboardWording.spokenCalibratingUncounted
                                      : DashboardWording.calibrating(nights: nights))
    }
}

/// Placeholder content while the first read runs: shaped like the real cards, gently pulsing (still
/// with Reduce Motion), never a bare spinner.
struct LoadingPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    func body(content: Content) -> some View {
        Group {
            if reduceMotion {
                content.redacted(reason: .placeholder).opacity(0.7)
            } else {
                content
                    .redacted(reason: .placeholder)
                    .phaseAnimator([0.55, 1.0]) { view, phase in
                        view.opacity(phase)
                    } animation: { _ in
                        .easeInOut(duration: 1.2)
                    }
            }
        }
    }
}

// MARK: - Charts

/// One point of a line, on a time or on a day's label. Points with the same `segment` are joined; a new
/// segment starts after a gap, so a line never bridges missing readings.
struct LinePoint<X: Plottable>: Identifiable {
    let id: Int
    let x: X
    let y: Double
    let segment: Int
}

/// The one way every line is drawn: 2pt, round caps, monotone (it never overshoots a real reading),
/// broken at gaps, a dot for a lone reading, and a ringed dot on the last point. No other dots.
struct DashLine<X: Plottable>: ChartContent {
    let points: [LinePoint<X>]
    let color: Color
    var endDot = true

    /// Readings with no neighbour in their segment: drawn as a small dot, or they would not show.
    private var lonely: [LinePoint<X>] {
        var counts: [Int: Int] = [:]
        for p in points { counts[p.segment, default: 0] += 1 }
        return points.filter { counts[$0.segment] == 1 }
    }

    var body: some ChartContent {
        ForEach(points) { p in
            LineMark(x: .value("X", p.x), y: .value("Value", p.y), series: .value("Segment", p.segment))
                .foregroundStyle(color)
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        ForEach(lonely) { p in
            PointMark(x: .value("X", p.x), y: .value("Value", p.y))
                .foregroundStyle(color)
                .symbolSize(16)
        }
        if endDot, let last = points.last {
            PointMark(x: .value("X", last.x), y: .value("Value", last.y))
                .foregroundStyle(Surface.card)
                .symbolSize(90)
            PointMark(x: .value("X", last.x), y: .value("Value", last.y))
                .foregroundStyle(color)
                .symbolSize(36)
        }
    }
}

/// Where a chart's selection crosshair is: a thin grey rule.
struct ScrubRule<X: Plottable>: ChartContent {
    let x: X?

    var body: some ChartContent {
        if let x {
            RuleMark(x: .value("Selected", x))
                .foregroundStyle(Ink.secondary.opacity(0.4))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }
}

/// The width of every chart's right-hand label column. One value for every chart, so plots stacked in
/// one card (the hypnogram over the overnight heart rate, the three Through-the-day charts) line up.
// The same 40 as `AxisColumn.base` in RingDiaryCore (tests/test_large_text_charts.py checks they match).
let axisLabelColumn: CGFloat = 40

/// The text size and weight a chart's axis labels are drawn at: the view's own `dynamicTypeSize` and Bold
/// Text (`legibilityWeight`), read from its environment. A view that draws an axis reads both, so turning
/// either on draws it again with new widths, and a preview or container that sets them is measured with
/// what it set.
struct AxisText: Equatable {
    let typeSize: DynamicTypeSize
    let bold: Bool

    init(typeSize: DynamicTypeSize, legibility: LegibilityWeight?) {
        self.typeSize = typeSize
        self.bold = legibility == .bold
    }

    /// `DashFont.axis` at this size and weight, to measure labels.
    var font: UIFont { axisDateFont(typeSize, bold: bold) }

    /// The label column: `axisLabelColumn` until the usual widest labels (`AxisColumn.samples`, in the
    /// app's chart number format, `DashboardWording.number`) no longer fit in it, then as wide as they
    /// are. At the largest sizes the 40 points cut every temperature to "3…". Still one width for every
    /// chart, so stacked plots keep lining up.
    var columnWidth: CGFloat {
        let font = font
        return CGFloat(AxisColumn.width(samples: AxisColumn.samples, measure: { axisDateWidth($0, font: font) }))
    }

    /// What the app takes off a chart's width to get its plot's width: `NightAxis.plotInset` at the
    /// default text size, and as much more as the label column has grown.
    var plotInset: Double { NightAxis.plotInset + Double(columnWidth - axisLabelColumn) }
}

/// The y axis of every chart: labels on the right in a fixed-width column (so stacked plots line up),
/// a hairline at each tick, no ticks. A label longer than the usual ones ("7 h 30 m", "12,000") shrinks to
/// fit the column rather than being cut.
func dashYAxis(_ ticks: [Double], text: AxisText, format: @escaping (Double) -> String) -> some AxisContent {
    let width = text.columnWidth
    return AxisMarks(position: .trailing, values: ticks) { v in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
            .foregroundStyle(Surface.hairline)
        AxisValueLabel {
            if let d = v.as(Double.self) {
                Text(format(d))
                    .font(DashFont.axis)
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: width, alignment: .leading)
            }
        }
    }
}

/// The labels of a time axis that fit (`AxisThinning.shown`): only those that stay inside the plot from
/// their line, then every one, or every second, third, ..., so that none
/// runs into the next at this text size on a chart `chartWidth` points wide (its y axis column included),
/// measured on the widest of `names` in this view's font. The lines are drawn for every value either way.
func thinnedLabels<T>(_ values: [T], positions: [Double], names: [String], chartWidth: CGFloat,
                      text: AxisText) -> [T] {
    let font = text.font
    let widest = names.map { axisDateWidth($0, font: font) }.max() ?? 0
    return AxisThinning.shown(values, positions: positions, labelWidth: widest, gap: NightAxis.labelGap,
                              plotWidth: Double(chartWidth) - text.plotInset)
}

/// A clock label that starts at its line and runs right, whole: never cut to "00…" (`fixedSize`), and never
/// moved by Swift Charts (`thinnedLabels` has already kept only the labels that fit).
@AxisContentBuilder
func clockLabels(_ values: [Date]) -> some AxisContent {
    AxisMarks(values: values) { value in
        AxisValueLabel(centered: false, anchor: .topLeading, collisionResolution: .disabled) {
            if let date = value.as(Date.self) {
                Text(DashboardDates.clock(date)).font(DashFont.axis).foregroundStyle(Ink.secondary)
                    .fixedSize()
            }
        }
    }
}

/// A time axis on the ring's clock every `hours` hours, labelled "00:00", "06:00", with a dashed
/// vertical line at each hour (they let the eye read across the stacked charts). A screenshot of the app
/// shows each label starting just to the right of its line and running to the right. At large text sizes
/// only every second (or third...) line is labelled, so labels never run together; stacked charts of the
/// same width make the same choice.
@AxisContentBuilder
func clockAxis(every hours: Int, domain: ClosedRange<Date>, chartWidth: CGFloat, text: AxisText) -> some AxisContent {
    let lines = NightAxis.lines(every: hours, domain: domain, calendar: DashboardDates.calendar)
    let labels = thinnedLabels(lines, positions: lines.map { AxisThinning.position($0, in: domain) },
                               names: lines.map(DashboardDates.clock), chartWidth: chartWidth, text: text)
    AxisMarks(values: lines) { _ in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            .foregroundStyle(Surface.hairline)
    }
    clockLabels(labels)
}

/// The night charts' time axis, styled as `clockAxis`: a dashed line at every hour of `NightAxis.lines`
/// inside `domain`, and a label only at the hours of `NightAxis.labels`, the ones with at least
/// `labelRoom` of the domain (a share, from `NightAxis.labelRoom`) between them and its end. A label
/// starts just to the right of its line, so the app asks for room before the right end of the plot
/// ("07:00" for a night that ended at 07:10 showed as "…"), and none at the left end. Both night charts
/// get the same domain, so their lines line up.
/// At large text sizes the labels that are left also thin out (`thinnedLabels`), so none runs into the next.
@AxisContentBuilder
func nightClockAxis(every hours: Int, domain: ClosedRange<Date>, labelRoom: Double, chartWidth: CGFloat,
                    text: AxisText) -> some AxisContent {
    let room = NightAxis.labels(every: hours, domain: domain, calendar: DashboardDates.calendar, labelRoom: labelRoom)
    let labels = thinnedLabels(room, positions: room.map { AxisThinning.position($0, in: domain) },
                               names: room.map(DashboardDates.clock), chartWidth: chartWidth, text: text)
    AxisMarks(values: NightAxis.lines(every: hours, domain: domain, calendar: DashboardDates.calendar)) { _ in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            .foregroundStyle(Surface.hairline)
    }
    clockLabels(labels)
}

/// The share of a night chart's plot that the app asks a clock label to have before the plot's right end,
/// for `nightClockAxis`: the label's width (`labelWidth`, which the caller scales with the text size) and
/// `NightAxis.labelGap`, over the chart's width less `text.plotInset` (the label column at this text size
/// and the space beside it).
func nightLabelRoom(chartWidth: CGFloat, labelWidth: CGFloat, text: AxisText) -> Double {
    NightAxis.labelRoom(labelWidth: Double(labelWidth), gap: NightAxis.labelGap,
                        plotWidth: Double(chartWidth) - text.plotInset)
}

/// The trend charts' x axis: one category per day, a few dates, and no vertical lines (they would fall
/// between days). `DayAxis.labels` picks the dates: every day up to 6 days, 4 from 7 days, fewer when
/// they would not fit at the current text size, always today, the first date moved inwards to stay inside
/// the card and the last to end before the y axis column (a large "Dec 20" touched its "0"). Picking 4 of 5 by count alone once left a wide gap where a day seemed to be missing.
///
/// The picked dates are checked again inside the label, which draws text only for them: on an iPhone the
/// 30-day charts drew all 30 dates on top of each other, because Swift Charts placed a label at every day
/// although the values named only 4. `chartWidth` is the whole chart's width, its y axis column included.
/// `text` is the view's own text size and Bold Text setting, so turning either on measures again.
func dayAxis(_ labels: [String], chartWidth: CGFloat, text: AxisText) -> some AxisContent {
    let font = text.font
    let placed = DayAxis.labels(labels, plotWidth: Double(chartWidth) - text.plotInset,
                                width: { axisDateWidth($0, font: font) })
    let byLabel = Dictionary(placed.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
    return AxisMarks(values: placed.map(\.label)) { value in
        AxisValueLabel(centered: true, collisionResolution: .disabled) {
            if let label = value.as(String.self), let p = byLabel[label] {
                // The width DayAxis gave it: the measured width, or less when today alone is wider than
                // the whole room (the largest text sizes, a long month name), and then the text shrinks.
                Text(label).font(DashFont.axis).foregroundStyle(Ink.secondary)
                    .lineLimit(1).minimumScaleFactor(0.3)
                    .frame(width: CGFloat(p.width.rounded(.up)) + 2)
                    .offset(x: p.shift)
            }
        }
    }
}

/// `DashFont.axis` (caption2, digits of equal width) as a UIKit font at `typeSize`, to measure dates. With
/// Bold Text on, the bold weight the system draws: a bold date is wider than a regular one.
func axisDateFont(_ typeSize: DynamicTypeSize, bold: Bool) -> UIFont {
    let traits = UITraitCollection { t in
        t.preferredContentSizeCategory = UIContentSizeCategory(typeSize)
        t.legibilityWeight = bold ? .bold : .regular
    }
    let base = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
    let digits = base.fontDescriptor.addingAttributes([
        .featureSettings: [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]],
    ])
    return UIFont(descriptor: digits, size: base.pointSize)
}

/// A date's width in `font`, in points, rounded up.
func axisDateWidth(_ text: String, font: UIFont) -> Double {
    Double((text as NSString).size(withAttributes: [.font: font]).width.rounded(.up))
}

/// The smallest step-aligned range that holds the values (and bands), at least `minSpan` wide, with an
/// even number of steps so the middle tick lands on a step. Only the view changes, never a value.
func niceDomain(_ values: [Double], band: [ClosedRange<Double>] = [], minSpan: Double,
                step: Double) -> ClosedRange<Double> {
    let all = values + band.flatMap { [$0.lowerBound, $0.upperBound] }
    guard step > 0, let mn = all.min(), let mx = all.max() else { return 0...max(minSpan, 1) }
    var lo = (mn / step).rounded(.down) * step
    var hi = (mx / step).rounded(.up) * step
    if hi <= lo { hi = lo + step }
    var growTop = true
    while hi - lo < minSpan - 1e-9 {
        if growTop { hi += step } else { lo -= step }
        growTop.toggle()
    }
    if Int(((hi - lo) / step).rounded()) % 2 == 1 {
        if hi - mx <= mn - lo { hi += step } else { lo -= step }
    }
    if lo < 0 && mn >= 0 {
        hi -= lo
        lo = 0
    }
    return lo...hi
}

/// Bottom, middle and top of a domain: three ticks.
func threeTicks(_ d: ClosedRange<Double>) -> [Double] {
    [d.lowerBound, (d.lowerBound + d.upperBound) / 2, d.upperBound]
}

/// Steps-style axis labels: "0", "5k", "10k" (or "750" under a thousand).
func compactCount(_ v: Double) -> String {
    if abs(v) >= 1000 {
        let k = v / 1000
        return k == k.rounded() ? "\(Int(k))k" : DashboardWording.number(k, decimals: 1) + "k"
    }
    return DashboardWording.number(v, decimals: 0)
}

/// A clock time "14:20" for a chart position on the ring's clock (see DashboardDates).
func ringClockMinute(_ date: Date) -> String {
    let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: date)
    return ClockText.minute((c.hour ?? 0) * 60 + (c.minute ?? 0))
}
