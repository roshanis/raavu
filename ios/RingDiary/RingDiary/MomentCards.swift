import RingDiaryCore
import Charts
import RingKit
import SwiftUI

// The short cards the four moments put first on today's page (TodayMoment): steps against the person's own
// pace in the day, the day's recap, tonight's bedtime and the ring's battery in the evening, and the dim
// night page. They show numbers the page already has; nothing here is stored or scored.

/// Today's steps against the same hours of the 14 days before (`StepPaceComparison`), through the last
/// whole hour before the steps were read, as the Activity card counts it. Nil on a past day, before 07:00's
/// read, after 22:00, or with fewer than 3 days to compare with.
func stepPace(page: DayPage, stepsReadAt: Date?) -> StepPaceSummary? {
    guard let hourly = page.hourly, let history = page.stepHistory, let read = stepsReadAt,
          let readAt = WallMinute(instant: read, timeZone: .current), readAt.ringDay.iso == page.iso
    else { return nil }
    return StepPaceComparison.compute(todayISO: page.iso, todayHourly: hourly, throughHour: readAt.hour - 1,
                                      history: history)
}

/// The big number at the top of a moment card, with its small capital label above it and, where it has one, its unit under it.
private struct MomentNumber: View {
    let label: String
    let value: String
    var unit: String? = nil
    var ink: Color = Ink.primary
    /// What flies into it at this time of day: the number shows once it has landed, or at a tap. A long press lets it fly again.
    var arrival: Arrival.Moment? = nil
    @State private var arriving = Arriving()

    var body: some View {
        VStack(spacing: Space.xs) {
            Text(label.uppercased())
                .font(DashFont.caption)
                .tracking(1.5)
                .foregroundStyle(Ink.secondary)
                .staysClear(of: arriving.flight)
            Text(value)
                .font(DashFont.leadNumber)
                .foregroundStyle(ink)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .arrives(arrival, arriving, number: value)
            if let unit {
                Text(unit).font(DashFont.body).foregroundStyle(Ink.secondary).staysClear(of: arriving.flight)
            }
        }
        .frame(maxWidth: .infinity)
        .compositingGroup()   // for `staysClear`
        .contentShape(Rectangle())
        .onTapGesture { arriving.finish(arrival) }
        // Said at once, also while the number is still hidden.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value)" + (unit.map { " \($0)" } ?? ""))
        .contextMenu { FlyAgainButton(moment: arrival, arriving: arriving) }
    }
}

/// Two small figures side by side under a moment card's number.
private struct MomentPair: View {
    let left: (value: String, label: String)
    let right: (value: String, label: String)?

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Surface.hairline)
            HStack(spacing: 0) {
                figure(left)
                if let right {
                    Divider().overlay(Surface.hairline)
                    figure(right)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Space.m)
        }
    }

    private func figure(_ f: (value: String, label: String)) -> some View {
        VStack(spacing: 2) {
            Text(f.value).font(DashFont.statNumber).foregroundStyle(Ink.primary)
            Text(f.label).font(DashFont.caption).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The pill under a moment number: "Compared with you: 600 ahead of your usual by 14:00".
private struct MomentPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DashFont.body)
            .foregroundStyle(Ink.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .background(Surface.band, in: Capsule())
    }
}

/// Day: "Steps so far", the person's own usual by this hour beside it, where the day is heading. Before
/// today's first read of the steps there is no number at all, only when they will appear.
struct StepsNowCard: View {
    let page: DayPage
    let stepsReadAt: Date?
    /// The clock the page's moment was read at, for how old the read is.
    let minuteOfDay: Int
    /// The butterflies (`Arrival`).
    var arrival: Arrival.Moment? = nil

    var body: some View {
        let pace = stepPace(page: page, stepsReadAt: stepsReadAt)
        VStack(spacing: Space.m) {
            MomentNumber(label: TodayMoment.stepsNowTitle,
                         value: TodayMoment.stepsValue(steps: page.steps, read: stepsReadAt != nil),
                         ink: Metric.activityInk, arrival: arrival)
            if stepsReadAt == nil {
                Text(TodayMoment.noStepsYet).font(DashFont.caption).foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            } else if let pace {
                if let usual = TodayMoment.paceLine(usualByNow: pace.usualByNow, throughHour: pace.throughHour) {
                    MomentPill(text: usual)
                }
                if let hourly = page.hourly, let history = page.stepHistory,
                   let usual = TodayMoment.usualHourly(todayISO: page.iso, history: history),
                   let ribbon = TodayMoment.ribbon(todayHourly: hourly, usualHourly: usual, throughHour: pace.throughHour) {
                    DayRibbon(ribbon: ribbon, caption: TodayMoment.trackLine(projected: pace.projectedTotal))
                } else {
                    Text(TodayMoment.trackLine(projected: pace.projectedTotal))
                        .font(DashFont.caption).foregroundStyle(Ink.secondary)
                }
            } else {
                Text(TodayMoment.noPaceYet).font(DashFont.caption).foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            }
            if let read = stepsReadAt {
                Text(TodayMoment.readLine(readMinute: DashboardDates.nowMinute(read), now: minuteOfDay))
                    .font(DashFont.caption).foregroundStyle(Ink.secondary)
            }
            if let hours = page.activeHours, stepsReadAt != nil {
                MomentPair(left: ("\(hours)", TodayMoment.hoursLabel(hours)), right: nil)
            }
        }
        .frame(maxWidth: .infinity)
        .dashCard()
        .id("stepsNow")
    }
}

/// The day ribbon (after Minard's map of the march on Moscow, where the band's width is the army): one band
/// from 06:00 to 22:00 whose thickness is the steps in each hour. Today runs above the middle line, up to the
/// last whole hour read; the person's usual day runs below it to 22:00, so the hours still to come show what
/// usually follows. Both halves share one scale. Each half has an edge line in a darker ink and a word in the
/// key above, so it never relies on colour alone (Plain, Increase Contrast). At most two labels: today's
/// biggest hour when it beat the usual, and the usual's busiest hour still ahead.
struct DayRibbon: View {
    let ribbon: TodayMoment.Ribbon
    let caption: String
    @State private var chartWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibility

    /// The hours whose labels fit at this text size; the chart has no y axis, so its plot is its whole width.
    private var labelHours: [Int] {
        let font = AxisText(typeSize: typeSize, legibility: legibility).font
        let widest = [6, 10, 14, 18, 22].map { axisDateWidth(ClockText.hour($0), font: font) }.max() ?? 0
        return TodayMoment.ribbonLabelHours(labelWidth: Double(widest), gap: NightAxis.labelGap,
                                            plotWidth: Double(chartWidth))
    }

    var body: some View {
        let top = Double(max(ribbon.scale, 1)) * 1.3
        let mine = TodayMoment.ribbonPoints(ribbon.today, throughHour: ribbon.throughHour)
        let usual = TodayMoment.ribbonPoints(ribbon.usual, throughHour: TodayMoment.ribbonHours.upperBound)
        VStack(spacing: Space.s) {
            HStack(spacing: Space.m) {
                RibbonKey(text: "Today, above", fill: Metric.activity, edge: Metric.activityInk)
                RibbonKey(text: "Your usual, below", fill: Ink.secondary.opacity(0.3), edge: Ink.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            Chart {
                ForEach(usual, id: \.x) { p in
                    AreaMark(x: .value("Hour", p.x), yStart: .value("Steps", -Double(p.steps)), yEnd: .value("Steps", 0.0),
                             series: .value("Kind", "usual"))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Ink.secondary.opacity(0.3))
                    LineMark(x: .value("Hour", p.x), y: .value("Steps", -Double(p.steps)), series: .value("Kind", "usual edge"))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Ink.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
                ForEach(mine, id: \.x) { p in
                    AreaMark(x: .value("Hour", p.x), yStart: .value("Steps", 0.0), yEnd: .value("Steps", Double(p.steps)),
                             series: .value("Kind", "today"))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Metric.activity)
                    LineMark(x: .value("Hour", p.x), y: .value("Steps", Double(p.steps)), series: .value("Kind", "today edge"))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Metric.activityInk)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                RuleMark(y: .value("Middle", 0.0))
                    .foregroundStyle(Ink.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 0.5))
                RuleMark(x: .value("Now", Double(ribbon.throughHour + 1)))
                    .foregroundStyle(Ink.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                if let h = ribbon.todayPeak, let label = TodayMoment.ribbonPeakLabel(ribbon) {
                    PointMark(x: .value("Hour", Double(h) + 0.5), y: .value("Steps", Double(ribbon.today[h])))
                        .symbolSize(0)
                        .annotation(position: .top, spacing: 2) {
                            Text(label).font(DashFont.caption.weight(.semibold)).foregroundStyle(Metric.activityInk)
                        }
                }
                if let h = ribbon.usualPeakAhead, let label = TodayMoment.ribbonAheadLabel(ribbon) {
                    PointMark(x: .value("Hour", Double(h) + 0.5), y: .value("Steps", -Double(ribbon.usual[h])))
                        .symbolSize(0)
                        .annotation(position: .bottom, spacing: 2) {
                            Text(label).font(DashFont.caption).foregroundStyle(Ink.secondary)
                        }
                }
            }
            .chartXScale(domain: Double(TodayMoment.ribbonHours.lowerBound)...Double(TodayMoment.ribbonHours.upperBound + 1))
            .chartYScale(domain: -top...top)
            .chartXAxis {
                // Each hour's label centred under its mark (the default sits to its right and drops the 22 at the
                // edge); the last one ends at the edge.
                AxisMarks(values: labelHours.map(Double.init)) { v in
                    let h = v.as(Double.self) ?? 0
                    AxisValueLabel(anchor: h >= 22 ? .topTrailing : h <= 6 ? .topLeading : .top,
                                   collisionResolution: .disabled) {
                        Text(ClockText.hour(Int(h))).font(DashFont.axis).foregroundStyle(Ink.secondary).fixedSize()
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
            .chartYAxis(.hidden)
            .frame(height: 170)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Steps today hour by hour against your usual day")
            .accessibilityValue(TodayMoment.ribbonSummary(ribbon))
            ChartCaption(caption)
        }
    }
}

/// One entry in the ribbon's key: a small swatch with its edge, and the words that say which half is which.
private struct RibbonKey: View {
    let text: String
    let fill: Color
    let edge: Color

    var body: some View {
        HStack(spacing: Space.xs) {
            RoundedRectangle(cornerRadius: 2).fill(fill)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(edge, lineWidth: 1))
                .frame(width: 14, height: 8)
            Text(text).font(DashFont.caption).foregroundStyle(Ink.secondary)
        }
    }
}

/// Evening: the day's steps, hours with movement and Activity.
struct YourDayCard: View {
    let page: DayPage
    let stepsReadAt: Date?
    /// "In progress" while today's steps were last read before 21:00 (`DashboardWording.activityInProgress`).
    let activityInProgress: Bool
    /// The water (`Arrival`).
    var arrival: Arrival.Moment? = nil

    var body: some View {
        let pace = stepPace(page: page, stepsReadAt: stepsReadAt)
        VStack(spacing: Space.m) {
            MomentNumber(label: TodayMoment.yourDayTitle,
                         value: TodayMoment.stepsValue(steps: page.steps, read: stepsReadAt != nil),
                         unit: stepsReadAt == nil ? nil : page.steps == 1 ? "step" : "steps", arrival: arrival)
            if stepsReadAt == nil {
                // Never "0 steps" for a day whose steps were not read: the same line as the afternoon card.
                Text(TodayMoment.noStepsYet).font(DashFont.caption).foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            }
            if let pace {
                if let usual = TodayMoment.paceLine(usualByNow: pace.usualByNow, throughHour: pace.throughHour) {
                    MomentPill(text: usual)
                }
            }
            let activity: (value: String, label: String)? = {
                if activityInProgress { return ("…", "Activity, in progress") }
                return page.activity.score.map { ("\($0)", "Activity") }
            }()
            MomentPair(left: (page.activeHours.map { "\($0)" } ?? "–", TodayMoment.hoursLabel(page.activeHours)),
                       right: activity)
        }
        .frame(maxWidth: .infinity)
        .dashCard()
        .id("yourDay")
    }
}

/// Evening: tonight as a window, "23:00 – 06:30", from the Last night card's own "Tonight's bedtime" line
/// to the wake-up time. A window, not a deadline, and no countdown. Not shown when that line is not (too few
/// nights, or another line on the page already speaks of bedtime).
struct TonightCard: View {
    let line: TonightBedtime.Line
    let wakeMinute: Int
    /// The day this evening belongs to, also after midnight; the night ends on the next one.
    let evening: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(TodayMoment.tonightTitle).font(DashFont.moduleTitle).foregroundStyle(Ink.primary)
                Text(TodayMoment.bedWindow(bedMinute: line.minute, wakeMinute: wakeMinute))
                    .font(DashFont.heroNumber)
                    .foregroundStyle(Ink.primary)
                Text(line.caption).font(DashFont.caption).foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            NightPreviewButton(evening: evening, bedMinute: line.minute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashCard()
        .id("lightsOut")
    }
}

/// Evening: one line on the ring's battery for tonight.
struct TonightBatteryRow: View {
    let line: String

    var body: some View {
        HStack {
            Text(TodayMoment.batteryTitle).font(DashFont.body).foregroundStyle(Ink.primary)
            Spacer(minLength: Space.s)
            Text(line).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.secondary)
        }
        .dashCard()
        .accessibilityElement(children: .combine)
        .id("battery")
    }
}

/// Day and evening: the morning's scores as one line that opens the score card in place ("Show less" under
/// the opened card folds it again, `MorningFoldButton`).
struct MorningScoresRow: View {
    let line: String?
    @Binding var open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if reduceMotion { open = true } else { withAnimation(.easeInOut(duration: 0.25)) { open = true } }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(TodayMoment.morningTitle).font(DashFont.body.weight(.semibold)).foregroundStyle(Ink.primary)
                Spacer(minLength: Space.s)
                if let line {
                    Text(line).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.secondary).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dashCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([TodayMoment.morningTitle, line, "folded"].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(CardFolding.openHint)
        .accessibilityAddTraits(.isButton)
    }
}

/// Under the opened morning scores in the day and the evening: folds them back to one line.
struct MorningFoldButton: View {
    @Binding var open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if reduceMotion { open = false } else { withAnimation(.easeInOut(duration: 0.25)) { open = false } }
        } label: {
            HStack(spacing: 4) {
                Text(CardFolding.showLess)
                Image(systemName: "chevron.up").imageScale(.small).accessibilityHidden(true)
            }
            .font(DashFont.caption)
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(CardFolding.showLess), \(TodayMoment.morningTitle)")
    }
}

/// At night with today's numbers shown: one quiet pill at the top that goes back to the night page.
struct BackToNightButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(TodayMoment.backToNight, systemImage: "moon")
                .font(DashFont.body)
                // The numbers page is back in the phone's own appearance: ink that follows it, not the night
                // page's amber (about 1.8:1 on the light pill).
                .foregroundStyle(Ink.primary)
                .padding(.horizontal, Space.l)
                .frame(minHeight: 44)
                .background(Surface.band, in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }
}

/// Night: a dim amber page with no scores and no charts. "Show today's numbers" opens the page.
struct NightPageCard: View {
    let wakeMinute: Int
    let batteryLine: String?
    /// The fireflies (`Arrival`): they make a moon, and once they have gone out the small one stands there again.
    var arrival: Arrival.Moment? = nil
    let onShow: () -> Void
    @State private var arriving = Arriving()

    static let amber = Color(red: 0.85, green: 0.63, blue: 0.40)
    static let amberDim = Color(red: 0.60, green: 0.48, blue: 0.33)
    static let ground = Color(red: 0.02, green: 0.03, blue: 0.024)

    var body: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "moon")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Self.amber)
                .arrives(arrival, arriving, number: nil)
                .frame(maxWidth: .infinity)
                .frame(height: SwarmFlight.moon * 2 + Space.xxl)
                .contentShape(Rectangle())
                .onTapGesture { arriving.finish(arrival) }
                .contextMenu { FlyAgainButton(moment: arrival, arriving: arriving) }
                .accessibilityHidden(true)
            Text(TodayMoment.nightTitle)
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .foregroundStyle(Self.amber)
                // VoiceOver doesn't stop at the moon.
                .accessibilityActions { FlyAgainButton(moment: arrival, arriving: arriving) }
            Text(TodayMoment.nightLine)
                .font(DashFont.body)
                .foregroundStyle(Self.amberDim)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                row(TodayMoment.wakeTitle, TodayMoment.wakeLine(wakeMinute: wakeMinute))
                if let batteryLine { row(TodayMoment.batteryTitle, batteryLine) }
            }
            .padding(.top, Space.l)
            Button(action: onShow) {
                Text(TodayMoment.showNumbers)
                    .font(DashFont.body)
                    .foregroundStyle(Self.amberDim)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, Space.xxl)
        }
        .padding(Space.xl)
        .padding(.top, Space.xxl)
        .frame(maxWidth: .infinity)
        .environment(\.colorScheme, .dark)
        .id("nightPage")
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Divider().overlay(Self.amberDim.opacity(0.3))
            HStack {
                Text(title).foregroundStyle(Self.amberDim)
                Spacer()
                Text(value).fontWeight(.semibold).foregroundStyle(Self.amber).monospacedDigit()
            }
            .font(DashFont.body)
            .padding(.vertical, Space.m)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The colour of the moment of the day behind the top of today's page (Ambient look): a warm amber morning,
/// a fresh green day, a dusk violet evening, fading out down the page; at night the whole page is near-black
/// (the night page). It sits behind every card, takes no taps, is hidden from VoiceOver, never moves, and is
/// left out with Increase Contrast on. The opacities keep the page's grey text at 4.5:1 or more over the
/// strongest point in light and dark, so the tint is stronger in dark mode than in light
/// (tests/test_four_moments.py does the sum). Plain, Privacy mode and the check-in wait have none.
struct MomentWash: View {
    let moment: TodayMoment.Moment
    @Environment(\.colorSchemeContrast) private var contrast

    static func tint(_ moment: TodayMoment.Moment) -> Color {
        switch moment {
        case .morning: return Color(light: 0xE9A23B, dark: 0xF0B45A, lightAlpha: 0.10, darkAlpha: 0.20)
        case .day: return Color(light: 0x2FA36F, dark: 0x3FC6A0, lightAlpha: 0.06, darkAlpha: 0.20)
        case .evening: return Color(light: 0x6C63C7, dark: 0x8C84E0, lightAlpha: 0.05, darkAlpha: 0.26)
        case .night: return NightPageCard.ground
        }
    }

    /// The strong colour behind the day header (`MomentGlow`): amber in the morning, green in the
    /// afternoon, violet in the evening. Far stronger than `tint`, so everything written on it (the title,
    /// its symbol and chevron, the date line) is in `Ink.primary`, which keeps 4.5:1 or more over it in
    /// light and dark (tests/test_four_moments.py does the sum, with `tint` under it).
    static func glow(_ moment: TodayMoment.Moment) -> Color {
        switch moment {
        case .morning: return Color(light: 0xE9A23B, dark: 0xF0B45A, lightAlpha: 0.55, darkAlpha: 0.34)
        case .day: return Color(light: 0x2FA36F, dark: 0x3FC6A0, lightAlpha: 0.42, darkAlpha: 0.36)
        case .evening: return Color(light: 0x6C63C7, dark: 0x8C84E0, lightAlpha: 0.48, darkAlpha: 0.42)
        case .night: return NightPageCard.ground
        }
    }

    var body: some View {
        if moment == .night {
            // The night page is dark whatever the contrast setting: dark is the point of it.
            NightPageCard.ground
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if contrast != .increased {
            let tint = Self.tint(moment)
            LinearGradient(stops: [.init(color: tint, location: 0),
                                   .init(color: tint.opacity(0.55), location: 0.45),
                                   .init(color: tint.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 620)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The strong colour of the moment behind the day header. It belongs to the header and scrolls away with
/// it, so no other text ever passes over it: it fills the screen's width, reaches up behind the status bar
/// and the navigation bar (clear at the top of a tinted page) and fades out over the header's last points,
/// into the faint `MomentWash` behind the cards. Decoration only: takes no taps, hidden from VoiceOver.
struct MomentGlow: View {
    let moment: TodayMoment.Moment
    /// How far above the header the colour reaches: past the bars and a pull-down.
    static let reach: CGFloat = 900
    /// The fade at the bottom, in points.
    static let fade: CGFloat = 44

    var body: some View {
        let glow = MomentWash.glow(moment)
        VStack(spacing: 0) {
            glow
            LinearGradient(colors: [glow, glow.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.fade)
        }
        .padding(.top, -Self.reach)
        .padding(.horizontal, -200)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
