import Foundation

/// When the phone sets the ring's clock. The ring keeps a plain wall clock and files every reading under
/// it, so after a daylight-saving change or a trip it must be told the new local time; moving it
/// backwards was seen to discard that day's activity on the ring (docs/PROTOCOL.md §4). So the phone sets
/// it only:
/// - in a full sync, after the whole history was pulled and stored (the sync engine and the guard
///   enforce the order), so whatever the ring discards is already on the phone;
/// - at most once a local day (the first full sync of the day, usually the morning one, when the day's
///   own activity is smallest), or at once when the phone's UTC offset changed since the last set
///   (daylight saving, a new time zone): the next whole sync is then a full pull (`zoneChanged`), the only
///   kind that sets the clock (issue 191).
public struct RingClockPolicy: Equatable, Sendable {
    /// The local day ("2026-11-18") of the last clock set, or nil if the phone never set it.
    public var lastSetDay: String?
    /// The phone's UTC offset in seconds at the last clock set.
    public var lastSetOffset: Int?

    public init(lastSetDay: String?, lastSetOffset: Int?) {
        self.lastSetDay = lastSetDay
        self.lastSetOffset = lastSetOffset
    }

    /// Whether this sync should set the clock. `full` is false for a steps-only sync.
    public func shouldSet(full: Bool, today: String, offset: Int) -> Bool {
        guard full else { return false }
        guard let day = lastSetDay, let last = lastSetOffset else { return true }
        return day != today || last != offset
    }

    /// Whether the phone's UTC offset changed since the last clock set, so the ring's clock keeps another zone.
    /// The next whole sync is then a full pull, whatever `AutoSyncPolicy.scope` says, so it can set the clock.
    /// False when no set is known: the ring is taken to keep the phone's zone.
    public func zoneChanged(offset: Int) -> Bool {
        guard let last = lastSetOffset else { return false }
        return last != offset
    }

    /// The local day text the policy compares, for `date` in `timeZone`.
    public static func dayText(_ date: Date, timeZone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let d = c.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    }
}
