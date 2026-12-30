import Foundation

/// The optional evening notification for a low ring (#313), so that a night isn't lost because nobody opened the app.
/// Off unless switched on in Raavu's Settings. It goes by the battery level the last sync read and starts no sync of its
/// own. Today's own note (`SmartNudgePolicy`) shows whether it is on or not.
public enum ChargeNotice {
    public static let idPrefix = "charge-"
    /// The notification's category identifier: a tap opens Today, where the note about charging is.
    public static let category = "charge-notice"
    public static let title = "Raavu"
    /// When it comes: in the evening, while there is still time to charge before bed.
    public static let minute = 20 * 60
    /// Low is what Today's own note calls low.
    public static let lowPercent = SmartNudgePolicy.lowEveningBatteryPercent
    public static let switchLabel = "Charge reminder"
    public static var footer: String {
        "Comes at \(AutoSyncPolicy.clock(minute)) if your ring is probably down to \(lowPercent)% or less by then, going by that day's last sync."
    }

    /// One notification to schedule.
    public struct Plan: Equatable, Sendable {
        public let id: String
        public let date: Date
        public let body: String
    }

    /// The evening's notification, or nil when none is due. It belongs to the day of the reading: one reading gives at most
    /// one, a later reading replaces it (same id), and a ring that hasn't synced for days isn't brought up every evening.
    /// `percent` is the last level read, on the day `readDay` ("2026-12-30") at `readMinute` of the wall clock. `charging`
    /// is what the ring said last: on the charger there is none, however long ago that was, because it has charged since.
    /// `ratePerHour` is the battery card's drain, nil without an estimate: the level read is then taken as it is.
    public static func plan(now: Date, percent: Int, readDay: String, readMinute: Int, charging: Bool?, ratePerHour: Double?,
                            calendar: Calendar) -> Plan? {
        guard charging != true, readMinute <= minute,
              let day = IsoDay.days(readDay), let start = IsoDay.startOfDay(day, calendar: calendar),
              let date = WeekReminder.gregorian(calendar).date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: start),
              date > now else { return nil }
        let lost = max(0, ratePerHour ?? 0) * Double(minute - readMinute) / 60
        guard Double(percent) - lost <= Double(lowPercent) else { return nil }
        // "Was": the ring may have been on its charger since, which only a sync would show.
        let first = percent <= lowPercent ? "Your ring was low at the last sync" : "Your ring may be low by now"
        return Plan(id: idPrefix + readDay, date: date,
                    body: "\(first): \(percent)% at \(AutoSyncPolicy.clock(readMinute)).")
    }
}
