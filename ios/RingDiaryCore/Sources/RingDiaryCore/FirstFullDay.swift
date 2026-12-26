import Foundation

/// The first whole day with version 0.7.1 on this iPhone. What was entered before it may come from 0.7.0, which had fewer
/// tags to tap (`DayTagLog.newTagsSince`, docs/SCORES.md "Daily tags"). The app keeps this one day in its settings.
public enum FirstFullDay {
    public static let key = "app.first-full-day-0.7.1"

    /// What was kept, or the day after `today` when nothing was, as part of today may have been with 0.7.0. That also
    /// takes the place of a day more than 3 ahead, which a wrongly set clock left.
    public static func day(kept: String?, today: String) -> String {
        guard let now = IsoDay.days(today), let next = IsoDay.iso(now + 1) else { return kept ?? today }
        guard let kept, let day = IsoDay.days(kept), day <= now + 3 else { return next }
        return kept
    }
}
