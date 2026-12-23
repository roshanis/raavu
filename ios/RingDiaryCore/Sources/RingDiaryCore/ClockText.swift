import Foundation
import Observation

/// Every time of day the app and the widget show: "22:41", or "10:41 PM" on a phone set to the 12-hour
/// clock. Times are stored, compared and exported as before ("22:41"); only the text on the screen, in
/// VoiceOver and in notifications changes. The doctor report keeps the 24-hour clock.
public enum ClockText {
    public enum Style: Sendable { case hours24, hours12 }

    /// Observed: a view that words a time while it draws is drawn again when the clock changes, also inside a
    /// sheet that was open all along. So a time that is kept for later is kept as a `Date` or in its stored
    /// form, never as the finished text.
    private final class Box: @unchecked Sendable, Observable {
        private let lock = NSLock()
        private let registrar = ObservationRegistrar()
        private var kept = Style.hours24
        var style: Style {
            get {
                registrar.access(self, keyPath: \.style)
                return lock.withLock { kept }
            }
            set {
                guard lock.withLock({ kept }) != newValue else { return }
                registrar.withMutation(of: self, keyPath: \.style) { lock.withLock { kept = newValue } }
            }
        }
    }
    private static let box = Box()

    /// The clock in use. 24-hour until the app or the widget sets it from the phone (`followPhone`), so
    /// anything else that uses this package, its tests included, reads the same everywhere.
    public static var style: Style {
        get { box.style }
        set { box.style = newValue }
    }

    /// The phone's own clock: the region's, or the person's "24-Hour Time" switch, which iOS puts into
    /// `Locale.current`. Read from the locale's hour cycle, not from its pattern: Hindi and Traditional
    /// Chinese use the 12-hour clock with a part of the day ("B") where English has AM and PM ("a").
    public static func phoneStyle(_ locale: Locale = .current) -> Style {
        switch locale.hourCycle {
        case .oneToTwelve, .zeroToEleven: return .hours12
        case .zeroToTwentyThree, .oneToTwentyFour: return .hours24
        @unknown default: return .hours24
        }
    }

    /// Called when the app starts or comes back to the front, and by the widget before it draws.
    public static func followPhone() { style = phoneStyle() }

    /// "06:30" or "6:30 AM" for a minute of the day. 1440 is the end of the day: "24:00", or "12:00 AM".
    public static func minute(_ minute: Int, style: Style = ClockText.style) -> String {
        switch style {
        case .hours24: return String(format: "%02d:%02d", minute / 60, minute % 60)
        case .hours12:
            let (hour, half) = twelve(minute / 60)
            return "\(hour):\(String(format: "%02d", minute % 60))\u{00A0}\(half)"
        }
    }

    /// A whole hour, for chart axes: "06:00" or "6 AM".
    public static func hour(_ hour: Int, style: Style = ClockText.style) -> String {
        guard style == .hours12 else { return minute(hour * 60, style: style) }
        let (h, half) = twelve(hour)
        return "\(h)\u{00A0}\(half)"
    }

    /// A stored "22:41" as shown. Anything that is not a time of day comes back unchanged.
    public static func shown(_ stored: String, style: Style = ClockText.style) -> String {
        let parts = stored.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return stored }
        return minute(h * 60 + m, style: style)
    }

    private static let storedTimes = try? NSRegularExpression(pattern: #"(?<![\d:.])([01]\d|2[0-3]):[0-5]\d(?![\d:])"#)

    /// A text that arrives with stored times in it ("from 22:59 to 05:35"), with each one as shown. A longer
    /// time ("21:40:05") or a number with a colon in it ("1:22:41") is not one and stays.
    public static func inText(_ text: String, style: Style = ClockText.style) -> String {
        guard style == .hours12, let times = storedTimes else { return text }
        var out = text
        for match in times.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: out) else { continue }
            out.replaceSubrange(range, with: shown(String(out[range]), style: style))
        }
        return out
    }

    private static func twelve(_ hour: Int) -> (Int, String) {
        let h = ((hour % 24) + 24) % 24
        return (h % 12 == 0 ? 12 : h % 12, h < 12 ? "AM" : "PM")
    }
}

extension WallClock {
    /// The time of day in a stored time, as shown: "2026-11-13T08:02" is "08:02" or "8:02 AM".
    /// `clock` is the same in the stored form, for comparing and calculating.
    public static func shown(_ text: String?) -> String? { clock(text).map { ClockText.shown($0) } }
}
