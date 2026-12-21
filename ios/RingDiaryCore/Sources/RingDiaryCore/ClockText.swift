import Foundation

/// Every time of day the app and the widget show: "22:41", or "10:41 PM" on a phone set to the 12-hour
/// clock. Times are stored, compared and exported as before ("22:41"); only the text on the screen, in
/// VoiceOver and in notifications changes. The doctor report keeps the 24-hour clock.
public enum ClockText {
    public enum Style: Sendable { case hours24, hours12 }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var style = Style.hours24
    }
    private static let box = Box()

    /// The clock in use. 24-hour until the app or the widget sets it from the phone (`followPhone`), so
    /// anything else that uses this package, its tests included, reads the same everywhere.
    public static var style: Style {
        get { box.lock.withLock { box.style } }
        set { box.lock.withLock { box.style = newValue } }
    }

    /// The phone's own clock: the region's, or the person's "24-Hour Time" switch, which iOS puts into
    /// `Locale.current`. "j" is the hour as the locale writes it, with an "a" (AM/PM) on a 12-hour clock.
    public static func phoneStyle(_ locale: Locale = .current) -> Style {
        let hour = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? ""
        return hour.contains("a") ? .hours12 : .hours24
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
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 }),
              let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return stored }
        return minute(h * 60 + m, style: style)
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
