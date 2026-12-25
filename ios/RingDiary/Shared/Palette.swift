import RingDiaryCore
import SwiftUI
import UIKit

// The app's design tokens (docs/APP-DESIGN.md, section 2): every colour, type style, space and radius,
// compiled into both the app and its home screen widget. Moved here unchanged from DesignSystem.swift,
// which keeps the cards, charts and other shared views.
//
// Colour rules:
// - A metric's mark colour (lines, bars, rings, swatches) is never used for text. Text in a metric's
//   colour uses its darker "ink" variant, and only on a card (it passes WCAG AA there, 5.1:1 or more).
// - Status colours are for state only, never a series, and always come with a symbol or a word.
// - Every other text is Ink.primary or Ink.secondary (never the system .secondary, about 3.4:1).

// MARK: - Colour

extension Color {
    /// A colour with a hand-picked dark-mode version (0xRRGGBB each), optionally see-through.
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        self.init(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let v = isDark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

/// One colour per metric, shared with the Mac's dashboard. `x` marks data; `xInk` is the same hue,
/// darker in light mode, for the one number that sums a module up.
enum Metric {
    static let readiness = Color(light: 0x16A37F, dark: 0x34C79B)
    static let readinessInk = Color(light: 0x0E7C60, dark: 0x34C79B)
    static let sleep = Color(light: 0x5866F2, dark: 0x8590FF)
    static let sleepInk = Color(light: 0x3F4BD8, dark: 0x8590FF)
    static let activity = Color(light: 0xEF8A1F, dark: 0xF6A24C)
    static let activityInk = Color(light: 0xA85600, dark: 0xF6A24C)
    static let heartRate = Color(light: 0xE2475F, dark: 0xF26D82)
    static let heartRateInk = Color(light: 0xC02A43, dark: 0xF26D82)
    /// HRV has its own teal. It is close to Readiness green and SpO2 blue, so those pairs never share a
    /// plot (each sits in its own titled chart).
    static let hrv = Color(light: 0x0F9AAE, dark: 0x3FC6D6)
    static let hrvInk = Color(light: 0x0B7686, dark: 0x3FC6D6)
    static let spo2 = Color(light: 0x3A8FD6, dark: 0x62AEEE)
    static let spo2Ink = Color(light: 0x1F6FB0, dark: 0x62AEEE)
    static let stress = Color(light: 0x9A6BD1, dark: 0xB690E8)
    static let stressInk = Color(light: 0x7A4BB5, dark: 0xB690E8)
    static let temperature = Color(light: 0xC75B86, dark: 0xE47FA6)
    static let temperatureInk = Color(light: 0xA8406B, dark: 0xE47FA6)
    /// The battery is equipment, not the body: neutral, so a full battery never reads as "good".
    static let battery = Color(light: 0x8E9196, dark: 0x8E9196)
    static let batteryInk = Color(light: 0x5F6368, dark: 0xA0A2A8)

    static func vital(_ kind: VitalKind) -> Color {
        switch kind {
        case .restingHR: return heartRate
        case .hrv: return hrv
        case .temperature: return temperature
        case .spo2: return spo2
        case .stress: return stress
        }
    }

    /// A vital's ink, for text in its colour (the vitals strip's names).
    static func vitalInk(_ kind: VitalKind) -> Color {
        switch kind {
        case .restingHR: return heartRateInk
        case .hrv: return hrvInk
        case .temperature: return temperatureInk
        case .spo2: return spo2Ink
        case .stress: return stressInk
        }
    }
}

/// The sleep stages: a depth ramp (Deep darkest). REM is orchid, so it never matches Light for
/// red-blind viewers (validated, docs/APP-DESIGN.md 2.2).
enum Stage {
    static let deep = Color(light: 0x2D3AA8, dark: 0x5664E0)
    static let light = Color(light: 0x8A97FF, dark: 0x97A2FF)
    static let rem = Color(light: 0xD46BC0, dark: 0xE66BC9)
    static let awake = Color(light: 0xF0B440, dark: 0xF0B440)

    static func color(_ stage: String) -> Color {
        switch stage {
        case "deep": return deep
        case "rem": return rem
        case "awake": return awake
        default: return light   // an unknown stage sits with light sleep, as on the Mac
        }
    }
}

/// State, never a series colour, and always with a symbol or a word.
enum Status {
    static let good = Color(light: 0x16A37F, dark: 0x34C79B)
    static let goodInk = Color(light: 0x0E7C60, dark: 0x34C79B)
    static let fair = Color(light: 0xD9822B, dark: 0xF0A04B)
    static let fairInk = Color(light: 0xA8590F, dark: 0xF0A04B)
    static let low = Color(light: 0xD64545, dark: 0xF06A6A)
}

/// Surfaces. Light mode has the Mac dashboard's page, card and line colours. Dark mode is dark green,
/// except the band (docs/APP-DESIGN.md, section 8); the Mac's dashboard keeps its own dark colours.
enum Surface {
    static let page = Color(light: 0xF4F3EF, dark: 0x0B1A13)
    static let card = Color(light: 0xFFFFFF, dark: 0x12261C)
    /// Card edges, gridlines and dividers.
    static let hairline = Color(light: 0xE6E4DE, dark: 0x24392E)
    /// The empty part of rings and bars.
    static let track = Color(light: 0xECEBE6, dark: 0x1F3329)
    /// The neutral "usual range" band on trend charts.
    static let band = Color(light: 0x17181A, dark: 0xF1F1F2, lightAlpha: 0.06, darkAlpha: 0.09)
    /// The fill of the one prominent button on a screen (Sync now, Set up with my ring): deep green in
    /// light mode, a raised green in dark mode, so it is never the brightest thing on a dark page.
    static let prominent = Color(light: 0x14352A, dark: 0x1E3A2C)
}

/// Text colours (and the app's monochrome tint: every hue already means a metric).
enum Ink {
    static let primary = Color(light: 0x17181A, dark: 0xF1F1F2)
    static let secondary = Color(light: 0x67696E, dark: 0xA0A2A8)
    static let accent = primary
    /// A prominent button's label on `Surface.prominent`: white, or near-white in dark mode (10.9:1 or more).
    static let onProminent = Color(light: 0xFFFFFF, dark: 0xF1F1F2)
}

/// How a score or bar that is still in progress (today's Activity until its steps were read after 21:00) is faded. Dark mode fades
/// less: orange at 45% over the dark track turns a muddy brown.
func inProgressOpacity(_ scheme: ColorScheme) -> Double {
    scheme == .dark ? 0.7 : 0.45
}

// MARK: - Type, space, radius

enum DashFont {
    /// 20, card headers.
    static let cardTitle = Font.title3.weight(.semibold)
    /// 15, a module's title (as in Through the day).
    static let moduleTitle = Font.subheadline.weight(.semibold)
    /// 15, a module's "latest 37", in the metric's ink.
    static let moduleValue = Font.subheadline.monospacedDigit()
    /// 76, the one large score at the top of Today (at accessibility text sizes the scores are rows instead).
    static let leadNumber = Font.system(size: 76, weight: .light, design: .rounded).monospacedDigit()
    /// 28, inside the score rings and the smaller scores at the top of Today.
    static let heroNumber = Font.system(.title, design: .rounded, weight: .semibold).monospacedDigit()
    /// 22, steps, battery, time asleep.
    static let statNumber = Font.system(.title2, design: .rounded, weight: .semibold).monospacedDigit()
    /// 20, vitals rows, stage totals, a score card's header.
    static let rowNumber = Font.system(.title3, design: .rounded, weight: .semibold).monospacedDigit()
    /// 15, insights, contributor names, sentences.
    static let body = Font.subheadline
    /// 13, after a number, in Ink.secondary.
    static let unit = Font.footnote
    /// 13, captions under charts.
    static let caption = Font.footnote
    /// 11, chart axes only.
    static let axis = Font.caption2.monospacedDigit()
}

enum Space {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 20, xxl: CGFloat = 24
}

enum Radius {
    static let card: CGFloat = 22, inner: CGFloat = 14, mark: CGFloat = 4
}
