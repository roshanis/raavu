import Foundation

/// An app installed with a free Apple ID stops opening when its provisioning profile expires
/// (7 days). The profile is inside the app as embedded.mobileprovision: a signed message whose
/// payload is a property list with an ExpirationDate. This reads only that date.
public enum AppExpiry {
    /// The ExpirationDate inside an embedded.mobileprovision file, or nil if there is none.
    public static func expirationDate(profile data: Data) -> Date? {
        guard let plist = propertyListSlice(data),
              let obj = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil),
              let dict = obj as? [String: Any] else { return nil }
        return dict["ExpirationDate"] as? Date
    }

    /// The XML property list between "<?xml" and "</plist>" in the signed file.
    static func propertyListSlice(_ data: Data) -> Data? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else {
            return nil
        }
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }

    public enum Status: Equatable, Sendable {
        /// Installed from the App Store, a simulator, or a build with no profile.
        case noProfile
        case worksUntil(Date, daysLeft: Int)
        case expired
    }

    public static func status(expiration: Date?, now: Date = Date(), calendar: Calendar = .current) -> Status {
        guard let exp = expiration else { return .noProfile }
        if exp <= now { return .expired }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: exp)).day ?? 0
        return .worksUntil(exp, daysLeft: days)
    }

    /// The line at the bottom of the Today screen. Step 1 has no automatic refresh yet, so it
    /// says only what is true: when the app stops opening, and that the Mac installs it again.
    public static func message(_ status: Status, calendar: Calendar = .current,
                               locale: Locale = .current) -> String? {
        switch status {
        case .noProfile:
            return nil
        case .expired:
            return "This copy of Raavu has expired and needs installing again from your Mac."
        case .worksUntil(let date, let days):
            let until = when(date, calendar: calendar, locale: locale)
            if days <= 1 {
                return "Stops opening after \(until). Plug your phone into your Mac so it can be installed again."
            }
            return "Works until \(until). It needs installing again from your Mac before then."
        }
    }

    private final class FormatterCache: @unchecked Sendable {
        let lock = NSLock()
        var whenFormatters: [String: DateFormatter] = [:]
        var hourMinuteFormatters: [String: DateFormatter] = [:]
    }

    private static let formatterCache = FormatterCache()

    /// The day and time the app stops opening, as `message` and the widget's expiry line write it: the
    /// template "EEE d MMM HH:mm" in the order of `locale`, in `calendar`'s time zone.
    public static func when(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        formatterCache.lock.lock()
        defer { formatterCache.lock.unlock() }
        let style = ClockText.style   // once: the key and the template must be of the same clock
        let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(calendar.timeZone.secondsFromGMT(for: date))|\(locale.identifier)|\(style)"
        let f: DateFormatter
        if let made = formatterCache.whenFormatters[key] {
            f = made
        } else {
            f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = locale
            // The clock every other time in the app uses ("synced 07:42").
            f.setLocalizedDateFormatFromTemplate(style == .hours12 ? "EEE d MMM h:mm a" : "EEE d MMM HH:mm")
            formatterCache.whenFormatters[key] = f
        }
        return f.string(from: date)
    }

    // MARK: the warning notifications

    /// A notification that tells the person, before it happens, that the app is about to stop opening.
    public struct Warning: Equatable, Sendable {
        public var id: String
        public var date: Date
        public var title: String
        public var body: String
    }

    public static let warningIDPrefix = "app-expiry-"

    /// Warnings still in the future: 18:00 on the day before the app stops opening, and 09:00 on that
    /// day when that is at least an hour before it stops. No health numbers, so nothing private shows on
    /// the lock screen.
    public static func warnings(expiration: Date?, now: Date = Date(), calendar: Calendar = .current) -> [Warning] {
        guard let exp = expiration, exp > now else { return [] }
        let at: String = {
            formatterCache.lock.lock()
            defer { formatterCache.lock.unlock() }
            let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(calendar.timeZone.secondsFromGMT(for: exp))"
            let f: DateFormatter
            if let made = formatterCache.hourMinuteFormatters[key] {
                f = made
            } else {
                f = DateFormatter()
                f.calendar = calendar
                f.timeZone = calendar.timeZone
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "HH:mm"   // `ClockText` turns it into the phone's clock
                formatterCache.hourMinuteFormatters[key] = f
            }
            return ClockText.shown(f.string(from: exp))
        }()
        let expDay = calendar.startOfDay(for: exp)
        var out: [Warning] = []
        if let dayBefore = calendar.date(byAdding: .day, value: -1, to: expDay),
           let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: dayBefore),
           evening > now {
            out.append(Warning(id: warningIDPrefix + "day-before", date: evening, title: "Raavu",
                               body: "Raavu stops opening tomorrow at \(at). Plug your phone into your Mac "
                                   + "so it can be installed again. Your data stays."))
        }
        if let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: expDay),
           morning > now, morning.addingTimeInterval(3600) <= exp {
            out.append(Warning(id: warningIDPrefix + "same-day", date: morning, title: "Raavu",
                               body: "Raavu stops opening today at \(at). Plug your phone into your Mac "
                                   + "so it can be installed again. Your data stays."))
        }
        return out
    }
}
