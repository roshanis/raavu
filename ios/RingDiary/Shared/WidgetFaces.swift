import RingDiaryCore
import SwiftUI
import WidgetKit

/// The sizes the widget comes in: small and medium on the Home Screen, and the three Lock Screen sizes
/// (`AccessoryFace`).
enum FaceSize {
    case small, medium, circular, rectangular, inline
}

/// The home screen widget's face for one state (docs/APP-DESIGN.md 3.15), drawn by the widget and by the
/// app's debug gallery. Every rule and every text comes from RingDiaryCore (`WidgetDisplay`,
/// `WidgetWording`); this file only lays them out. Colour only marks data: the arcs are in the metrics' mark
/// colours, every text is `Ink.primary` or `Ink.secondary`. A nil `state` is the placeholder, drawn before the
/// widget has its data, and on a locked phone: empty tracks and no numbers. When iOS hides the face instead
/// (`redactionReasons` not empty), it is drawn as the placeholder whatever the state, so an arc's length never
/// tells a score and no header, message or footer shows.
/// The Lock Screen sizes hand over to `AccessoryFace`.
struct WidgetFace: View {
    let state: WidgetState?
    let expiry: WidgetExpiry?
    let size: FaceSize
    /// A tinted or clear Home Screen: the arcs take the accent and the track is a faint white.
    let accented: Bool
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.dynamicTypeSize) private var textSize

    /// iOS draws a hidden copy of the face (a locked phone, or its own placeholder): the placeholder, with no
    /// arc, number, header, band, message or footer, and VoiceOver reads the placeholder's words.
    private var scoresHidden: Bool { !redactionReasons.isEmpty }

    private var calendar: Calendar { .current }
    private var locale: Locale { .current }

    var body: some View {
        switch size {
        case .small, .medium:
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
        case .circular:
            AccessoryFace(state: state, expiry: expiry, face: .circular)
        case .rectangular:
            AccessoryFace(state: state, expiry: expiry, face: .rectangular)
        case .inline:
            AccessoryFace(state: state, expiry: expiry, face: .inline)
        }
    }

    private var spoken: String {
        guard let state, !scoresHidden else { return WidgetWording.spokenPlaceholder }
        return WidgetWording.spoken(state, expiry, calendar: calendar, locale: locale)
    }

    @ViewBuilder private var content: some View {
        switch scoresHidden ? nil : state {
        case nil:
            scores(nil)
        case .scores(let s)?:
            scores(s)
        case let other?:
            message(other)
        }
    }

    // MARK: scores

    /// At a text size where the lines don't fit the widget they are drawn at the first smaller one where they do, and
    /// in the end with the footer shrunk to one line. The small size stops growing at the first Accessibility size: beyond
    /// it the number leaves no room for "Readiness".
    @ViewBuilder private func scores(_ s: WidgetScores?) -> some View {
        if size == .small {
            scoreLines(s).dynamicTypeSize(...DynamicTypeSize.accessibility1)
        } else {
            ViewThatFits(in: .vertical) {
                scoreLines(s)
                scoreLines(s).dynamicTypeSize(.accessibility1)
                scoreLines(s).dynamicTypeSize(.xxxLarge)
                scoreLines(s).dynamicTypeSize(.large)
                scoreLines(s, wholeFooter: false).dynamicTypeSize(.large)
            }
        }
    }

    /// The header (small: "Needs your Mac" in place of "Today" near the app's expiry), the two rings
    /// and, on the medium size, one footer line. `scores` nil: the placeholder, with no header, band or footer.
    private func scoreLines(_ s: WidgetScores?, wholeFooter: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: size == .small ? Space.s : 6) {
            if let s, !scoresHidden, let title = header(s) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(size == .small ? 0.5 : 0.8)   // "Needs your Mac" at the largest text sizes
            }
            if size == .small, textSize.isAccessibilitySize {
                // The 52pt rings can still fit, but their names would be cut to "Re…".
                textRows(s)
            } else if size == .small {
                // Both axes: the 60pt rings need 132pt of width, more than the 148pt and 158pt small widgets hold.
                ViewThatFits(in: [.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: Space.m) {
                        smallRing(WidgetWording.readinessName, s?.readiness, color: Metric.readiness)
                        smallRing(WidgetWording.sleepName, s?.sleep, color: Metric.sleep)
                    }
                    // Narrower small widgets: 52pt rings, 2 x 52 + 8 = 112pt.
                    HStack(alignment: .top, spacing: Space.s) {
                        compactRing(WidgetWording.readinessName, s?.readiness, color: Metric.readiness)
                        compactRing(WidgetWording.sleepName, s?.sleep, color: Metric.sleep)
                    }
                    // The largest text sizes: two rows of text, no rings.
                    textRows(s)
                }
            } else {
                // Width only: the 72pt rings keep their height, and the footer or the text size gives way (design 3.15).
                ViewThatFits(in: .horizontal) {
                    mediumColumns(s, bands: true)
                    // The band words go first when the text is large.
                    mediumColumns(s, bands: false)
                    // Then the rings shrink to 60pt (a 321pt medium widget at a large text size).
                    mediumColumns(s, bands: false, diameter: 60)
                    // At the Accessibility text sizes even the 60pt columns are wider than the widget: two rows
                    // of text, no rings, as on the small size.
                    textRows(s)
                }
                if let s, !scoresHidden,
                   let footer = WidgetWording.footer(.scores(s), expiry, calendar: calendar, locale: locale) {
                    Text(footer)
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(wholeFooter ? nil : 1)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: wholeFooter)
                }
            }
        }
    }

    /// The small size's header ("Needs your Mac" in place of "Today" when the app stops opening within a day,
    /// which has no footer there), or the medium size's ("Today", "Yesterday" or "Example"; its expiry line is
    /// the footer). The Lock Screen sizes never come here (`AccessoryFace`).
    private func header(_ s: WidgetScores) -> String? {
        switch size {
        case .small: return WidgetWording.smallHeader(.scores(s), expiry)
        case .medium, .circular, .rectangular, .inline: return WidgetWording.header(s)
        }
    }

    /// A 60pt ring with the number inside and the name under it. The name is held to 66pt, the room the 170pt
    /// small widget leaves it (60 + 12 + 66 = 138pt), so a larger text size alone does not switch to 52pt rings.
    private func smallRing(_ name: String, _ score: Int?, color: Color) -> some View {
        VStack(spacing: Space.xs) {
            ring(score, color: color, diameter: 60)
            Text(name)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: 66)
        }
    }

    /// The same with a 52pt ring, for the narrower small widgets. The name shrinks to the ring's width, so the
    /// ring's width is the column's.
    private func compactRing(_ name: String, _ score: Int?, color: Color) -> some View {
        VStack(spacing: Space.xs) {
            ring(score, color: color, diameter: 52)
            Text(name)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .frame(maxWidth: 52)
        }
    }

    /// The two scores as rows of text, no rings.
    private func textRows(_ s: WidgetScores?) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            textRow(WidgetWording.readinessName, s?.readiness)
            textRow(WidgetWording.sleepName, s?.sleep)
        }
    }

    /// "Readiness 86", for the largest text sizes. The number keeps layout priority so a narrow widget
    /// shrinks the label before it ever drops the score.
    private func textRow(_ name: String, _ score: Int?) -> some View {
        let shown = scoresHidden ? nil : score
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(name)
                .lineLimit(1)
                .minimumScaleFactor(size == .small ? 0.4 : 0.7)
            Text(WidgetWording.number(shown))
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
        }
        .font(DashFont.body.weight(.semibold))
        .foregroundStyle(Ink.primary)
        .privacySensitive()
    }

    /// Readiness and Sleep side by side, each a 72pt ring (or `diameter`) with its name and, with `bands`, its
    /// band word to its right.
    private func mediumColumns(_ s: WidgetScores?, bands: Bool, diameter: CGFloat = 72) -> some View {
        HStack(spacing: Space.l) {
            mediumColumn(WidgetWording.readinessName, s?.readiness, calibrating: s?.calibrating ?? false,
                         color: Metric.readiness, band: bands && s != nil && !scoresHidden, diameter: diameter)
            mediumColumn(WidgetWording.sleepName, s?.sleep, calibrating: false, color: Metric.sleep,
                         band: bands && s != nil && !scoresHidden, diameter: diameter)
        }
    }

    private func mediumColumn(_ name: String, _ score: Int?, calibrating: Bool, color: Color,
                              band: Bool, diameter: CGFloat) -> some View {
        HStack(spacing: Space.s) {
            ring(score, color: color, diameter: diameter)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                if band {
                    HStack(spacing: 3) {
                        if let attention = WidgetDisplay.attentionBand(score, calibrating: calibrating) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .imageScale(.small)
                                .foregroundStyle(attention == .low ? Status.low : Status.fair)
                        }
                        Text(WidgetWording.band(score, calibrating: calibrating))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            .fixedSize()
        }
    }

    /// The ring: the arc (`ScoreArc`, no animation, since a widget is drawn once) with the number inside, or
    /// the track alone and an en dash for a missing score. Hidden: the track alone and no number.
    private func ring(_ score: Int?, color: Color, diameter: CGFloat) -> some View {
        let shown = scoresHidden ? nil : score
        return ZStack {
            ScoreArc(fraction: WidgetDisplay.fraction(shown).map { CGFloat($0) }, color: color,
                     lineWidth: diameter * 0.10, track: accented ? Color.white.opacity(0.25) : Surface.track,
                     accentable: accented)
            if !scoresHidden {
                Text(WidgetWording.number(score))
                    .font(DashFont.heroNumber)
                    .foregroundStyle(score == nil ? Ink.secondary : Ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: diameter * 0.7)
            }
        }
        .frame(width: diameter, height: diameter)
        .privacySensitive()
    }

    // MARK: the states without scores

    /// The state's symbol, then its lines, as the app's empty states; the expiry line under them on the medium
    /// size, and "Needs your Mac" over them on the small one. No rings. At a text size where they don't fit the
    /// widget they are drawn at the first smaller one where they do, in the end without the symbol.
    private func message(_ state: WidgetState) -> some View {
        ViewThatFits(in: .vertical) {
            messageLines(state)
            messageLines(state).dynamicTypeSize(.xxxLarge)
            messageLines(state).dynamicTypeSize(.large)
            messageLines(state, symbol: false).dynamicTypeSize(.large)
        }
    }

    private func messageLines(_ state: WidgetState, symbol: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if size == .small, let title = WidgetWording.smallHeader(state, expiry) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            if symbol, let name = WidgetDisplay.symbol(state) {
                Image(systemName: name)
                    .font(.title2)
                    .foregroundStyle(Ink.secondary)
            }
            ForEach(Array(WidgetWording.lines(state, locale: locale).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if size == .medium, let footer = WidgetWording.footer(state, expiry, calendar: calendar, locale: locale) {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
    }
}
