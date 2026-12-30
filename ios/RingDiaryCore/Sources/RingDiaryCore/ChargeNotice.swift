import Foundation

/// The optional evening notification for a low ring (#313), so that a night isn't lost because nobody opened the app.
/// Off unless switched on in Raavu's Settings. It goes by the ring's last battery reading and starts no sync of its own.
/// Today's own note about charging (`SmartNudgePolicy`) has a rule of its own and shows whether this is on or not.
public enum ChargeNotice {
    public static let idPrefix = "charge-"
    /// The notification's category identifier: a tap opens Today.
    public static let category = "charge-notice"
    public static let title = "Raavu"
    /// When it comes: in the evening, while there is still time to charge before bed.
    public static let minute = 20 * 60
    /// The level Today's own note calls low.
    public static let lowPercent = SmartNudgePolicy.lowEveningBatteryPercent
    public static let switchLabel = "Charge reminder"
    public static var footer: String {
        "Comes at \(AutoSyncPolicy.clock(minute)) if your ring is probably down to \(lowPercent)% or less by then, going by that day's last battery reading."
    }

    /// The chosen ring's last battery reading, as a sync measured it. The app keeps it in its settings, so that neither a
    /// history that can't be read at the moment, nor imported rows, nor another time zone's clock times come into it.
    public struct Reading: Codable, Equatable, Sendable {
        public var at: Date
        public var percent: Int
        public var charging: Bool
        /// The drain on the Ring tab, in % per hour; nil without an estimate.
        public var ratePerHour: Double?

        public init(at: Date, percent: Int, charging: Bool, ratePerHour: Double? = nil) {
            (self.at, self.percent, self.charging, self.ratePerHour) = (at, percent, charging, ratePerHour)
        }
    }

    /// One notification to schedule.
    public struct Plan: Equatable, Sendable {
        public let id: String
        public let date: Date
        public let body: String
    }

    /// This evening's notification, or nil when none is due. It needs a reading from today, so a ring that hasn't synced for
    /// days isn't brought up every evening. None when the ring was charging at that reading, however long ago that was,
    /// because it has charged since. Without a drain estimate the level counts as it was read. The words name no level, so
    /// they can stand on the Lock Screen, also with Privacy mode on (P2); the level is on the Ring tab.
    public static func plan(now: Date, reading: Reading?, calendar: Calendar) -> Plan? {
        let calendar = WeekReminder.gregorian(calendar)
        let midnight = calendar.startOfDay(for: now)
        guard let reading, !reading.charging, reading.at >= midnight, reading.at <= now,
              let date = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: midnight),
              date > now else { return nil }
        let rate = reading.ratePerHour ?? 0
        let lost = (rate.isFinite ? max(0, rate) : 0) * date.timeIntervalSince(reading.at) / 3600
        guard Double(reading.percent) - lost <= Double(lowPercent) else { return nil }
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        let read = calendar.dateComponents([.hour, .minute], from: reading.at)
        let clock = AutoSyncPolicy.clock((read.hour ?? 0) * 60 + (read.minute ?? 0))
        // "Was": the ring may have been on its charger since, which only another reading would show.
        let body = reading.percent <= lowPercent ? "Your ring was low at \(clock)."
            : "Your ring may be low by now. Its battery was last read at \(clock)."
        return Plan(id: idPrefix + String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0), date: date, body: body)
    }

    /// What to change at iOS for `plan`. `pending`: the ids that wait there; `planned`: the id handed over last.
    /// The one that waits under the same id is not taken away first: adding replaces it, and it stays if that fails.
    /// One that was handed over and waits no more has come already, so that day gets no second one, also when a flight west
    /// brings the evening again.
    public static func changes(_ plan: Plan?, pending: [String], planned: String?) -> (remove: [String], add: Plan?) {
        let ours = pending.filter { $0.hasPrefix(idPrefix) }
        let came = plan.map { $0.id == planned && !ours.contains($0.id) } ?? false
        let add = came ? nil : plan
        return (ours.filter { $0 != add?.id }, add)
    }
}
