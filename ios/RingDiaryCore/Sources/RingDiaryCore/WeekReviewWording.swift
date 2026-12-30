import Foundation

/// The words for the weekly summary ("Last week"). Fixed sentences with the numbers of a `WeekReview`
/// in their slots; no other text is built. The rules behind the numbers: docs/SCORES.md "Weekly summary".
public enum WeekReviewWording {
    public static let title = "Last week"
    public static let moreTitle = "More about last week"

    /// While the week is not ready (`WeekReview.isSettled`).
    public static let waiting = "Last week's summary appears after the next sync, once Sunday's steps are in."

    /// The closing caption.
    public static let caption = "Each number is an average of last week's days with data, next to the average "
        + "of the 4 weeks before. Look for the direction over several weeks, not a single week."

    /// While the week has fewer than `WeekReview.minWeekDays` days with data.
    public static func notEnough(daysWithData: Int) -> String {
        "The ring recorded \(daysWithData) of \(WeekReview.weekDays) days last week. "
            + "A summary needs at least \(WeekReview.minWeekDays)."
    }

    /// "9 Nov–15 Nov" (or "Nov 9–Nov 15", in the order of `locale`).
    public static func range(_ r: WeekReview, locale: Locale = .current) -> String {
        DashboardWording.shortDate(r.weekStart, locale: locale) + "–"
            + DashboardWording.shortDate(r.weekEnd, locale: locale)
    }

    /// The coverage line: how many days of the week had data, and the week's first and last day.
    public static func coverage(_ r: WeekReview, locale: Locale = .current) -> String {
        "Based on \(r.daysWithData) of \(WeekReview.weekDays) days with data, "
            + "\(DashboardWording.longDay(r.weekStart, locale: locale)) to "
            + "\(DashboardWording.longDay(r.weekEnd, locale: locale))."
    }

    /// The three score rows in their order.
    static let scoreKinds: [WeekReview.Kind] = [.readiness, .sleep, .activity]

    /// The headline sentence. A score row is compared when both its values exist. First match wins: no
    /// score row with a week value; none compared and no score row with a value for the 4 weeks before;
    /// none compared; every compared one about the same; or else the one that moved most (a tie goes to
    /// the first of Readiness, Sleep, Activity).
    public static func headline(_ r: WeekReview) -> String {
        guard scoreKinds.contains(where: { fact(r, $0).week != nil }) else {
            return "Readiness, Sleep and Activity each had too few days last week for an average."
        }
        let compared = scoreKinds.filter { fact(r, $0).direction != nil }
        guard !compared.isEmpty else {
            guard scoreKinds.contains(where: { fact(r, $0).before != nil }) else {
                return "Not enough days in the 4 weeks before to compare with. Each number is last week's average."
            }
            if fact(r, .readiness).unlike, fact(r, .sleep).unlike {
                return "Readiness and Sleep can't be compared this week, because other readings counted on some days, and "
                    + "Raavu scored some nights against your own usual hours and some against fixed ones. "
                    + "Each number is last week's average."
            }
            if fact(r, .readiness).unlike {
                return "Readiness can't be compared this week, because other readings counted on some days. "
                    + "Each number is last week's average."
            }
            if fact(r, .sleep).unlike {
                return "Sleep can't be compared this week, because Raavu scored some nights against your own usual hours "
                    + "and some against fixed ones. Each number is last week's average."
            }
            return "Too few days last week or in the 4 weeks before to compare with. "
                + "Each number is last week's average."
        }
        let moved = compared.filter { fact(r, $0).direction != .same }
        guard var top = moved.first else {
            return "A steady week: \(list(compared.map(name))) stayed close to the 4 weeks before."
        }
        for k in moved.dropFirst() where (fact(r, k).difference ?? 0) > (fact(r, top).difference ?? 0) {
            top = k
        }
        let f = fact(r, top)
        let way = f.direction == .higher ? "higher" : "lower"
        return "\(name(top)) was \(f.difference ?? 0) points \(way) than the 4 weeks before."
    }

    /// One row: its title, value and caption, and what VoiceOver reads.
    public struct Row: Equatable, Sendable {
        public var id: String                  // "readiness", ..., "regularity", "extremes"
        public var title: String
        public var value: String               // "–" without a week value, "" for the extremes row
        public var caption: String
        public var spoken: String
        /// Why there is no week value, in a few words for `missingLine`: "3 of the 4 needed nights". Nil for a row that
        /// has one, and for the extremes row, which has no value to miss.
        public var missing: String?

        init(id: String, title: String, value: String, caption: String, missing: String? = nil) {
            self.id = id
            self.title = title
            self.value = value
            self.caption = caption
            self.missing = missing
            // "{title}, {value or "no average"}. {caption}"; the extremes row has no value to read.
            let shown = value == "–" ? "no average" : value
            let head = shown.isEmpty ? title + "." : "\(title), \(shown)."
            self.spoken = caption.isEmpty ? head : head + " " + caption
        }
    }

    /// The three score rows: Readiness, Sleep and Activity.
    public static func mainRows(_ r: WeekReview, locale: Locale = .current) -> [Row] {
        scoreKinds.map { factRow(r, $0) }
    }

    /// The rows under "More about last week", in this order: time asleep, bed and wake times, resting
    /// heart rate, HRV, steps, and Readiness's highest and lowest day when there are both.
    public static func moreRows(_ r: WeekReview, locale: Locale = .current) -> [Row] {
        var rows = [factRow(r, .asleep), regularityRow(r), factRow(r, .restingHR), factRow(r, .hrv),
                    factRow(r, .steps)]
        if let high = r.highestReadiness, let low = r.lowestReadiness {
            rows.append(Row(id: "extremes", title: "Readiness high and low", value: "",
                            caption: "Highest \(DashboardWording.longDay(high.iso, locale: locale)) (\(high.value)). "
                                + "Lowest \(DashboardWording.longDay(low.iso, locale: locale)) (\(low.value))."))
        }
        return rows
    }

    /// The rows without a week value in one line, for the end of a list that draws only the others (the iPhone's card):
    /// "No value for last week: Readiness (still learning your usual on 7 of 7 days with a score) and Activity (3 of the
    /// 4 needed days with steps and a score)." Nil when every row has a value.
    public static func missingLine(_ rows: [Row]) -> String? {
        let without = rows.compactMap { row in row.missing.map { "\(row.title) (\($0))" } }
        return without.isEmpty ? nil : "No value for last week: \(list(without))."
    }

    // MARK: the parts

    static func fact(_ r: WeekReview, _ kind: WeekReview.Kind) -> WeekFact {
        r.facts[kind] ?? WeekFact(week: nil, weekCount: 0, before: nil, beforeCount: 0, limit: nil,
                                  direction: nil, difference: nil)
    }

    static func name(_ kind: WeekReview.Kind) -> String {
        switch kind {
        case .readiness: return "Readiness"
        case .sleep: return "Sleep"
        case .activity: return "Activity"
        case .asleep: return "Time asleep"
        case .restingHR: return "Resting heart rate"
        case .hrv: return "HRV"
        case .steps: return "Steps"
        }
    }

    /// "Readiness", "Sleep and Activity", "Readiness, Sleep and Activity".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// What is counted, in the captions: "days with a score", "nights", ...
    static func nouns(_ kind: WeekReview.Kind) -> String {
        switch kind {
        case .readiness, .sleep: return "days with a score"
        case .activity: return "days with steps and a score"
        case .asleep: return "nights"
        case .restingHR, .hrv: return "nights with a reading"
        case .steps: return "days with steps"
        }
    }

    /// A shown value of `kind` with its unit: "78", "7 h 05 m", "54 bpm", "46 ms", "8,400".
    static func amount(_ kind: WeekReview.Kind, _ v: Int) -> String {
        switch kind {
        case .readiness, .sleep, .activity: return "\(v)"
        case .asleep: return DashboardWording.shortDuration(v)
        case .restingHR: return "\(v) bpm"
        case .hrv: return "\(v) ms"
        case .steps: return Wording.steps(v) ?? "\(v)"
        }
    }

    /// "7 points higher", "25 m more a night", "3 bpm lower", "400 fewer a day".
    static func change(_ kind: WeekReview.Kind, _ d: Int, higher: Bool) -> String {
        switch kind {
        case .readiness, .sleep, .activity: return "\(d) points " + (higher ? "higher" : "lower")
        case .asleep: return DashboardWording.shortDuration(d) + (higher ? " more a night" : " less a night")
        case .restingHR, .hrv: return amount(kind, d) + (higher ? " higher" : " lower")
        case .steps: return amount(kind, d) + (higher ? " more a day" : " fewer a day")
        }
    }

    /// A row for one fact: its value, or "–" with what it lacked.
    static func factRow(_ r: WeekReview, _ kind: WeekReview.Kind) -> Row {
        let f = fact(r, kind)
        let id = kind.rawValue, title = name(kind)
        guard let w = f.week else {
            // Days left out while Readiness was learning are the reason only when they would have made enough days. With
            // fewer it is short of days with a score, like any other, whether it was learning or not.
            let learning = kind == .readiness ? r.readinessLeftOut : 0, scored = f.weekCount + learning
            if learning > 0 && scored >= WeekReview.minWeekDays {
                return Row(id: id, title: title, value: "–",
                           caption: "Readiness was still calibrating or learning your usual range on "
                               + "\(learning) of \(scored) days with a score, so it has no weekly "
                               + "average yet.",
                           missing: "still learning your usual on \(learning) of \(scored) days with a score")
            }
            return Row(id: id, title: title, value: "–",
                       caption: "Only \(scored) of \(WeekReview.weekDays) \(nouns(kind)) last week. "
                           + "An average needs \(WeekReview.minWeekDays).",
                       missing: "\(scored) of the \(WeekReview.minWeekDays) needed \(nouns(kind))")
        }
        var caption: String
        if let b = f.before, let dir = f.direction {
            if dir == .same {
                caption = "About the same as the 4 weeks before (\(amount(kind, b)))."
            } else {
                caption = change(kind, f.difference ?? 0, higher: dir == .higher)
                    + " than the 4 weeks before (\(amount(kind, b)))."
            }
        } else if f.unlike {
            caption = "Not compared with the 4 weeks before (\(amount(kind, f.before ?? 0))): "
                + (kind == .sleep ? "some nights were scored against your own usual hours and some against fixed ones, "
                    : "other readings counted on some days, ")
                + "and that alone can move the score."
        } else if kind == .readiness {
            caption = "Not enough to compare with: \(f.beforeCount) of the \(WeekReview.minBeforeDays) "
                + "days needed in the 4 weeks before. Calibrating and learning days do not count."
        } else {
            caption = "Not enough to compare with: \(f.beforeCount) of the \(WeekReview.minBeforeDays) "
                + "\(nouns(kind)) needed in the 4 weeks before."
        }
        switch kind {
        case .readiness where r.readinessLeftOut > 0:
            let days = r.readinessLeftOut == 1 ? "day" : "days"
            caption += " \(r.readinessLeftOut) \(days) left out while Readiness was still calibrating or learning "
                + "your usual range."
        case .asleep:
            caption += " From the ring's sleep stages, an estimate."
        case .steps:
            caption += " \(amount(.steps, WeekReview.stepGoal)) steps on \(r.goalDays ?? 0) of \(f.weekCount) days."
        default:
            break
        }
        return Row(id: id, title: title, value: amount(kind, w), caption: caption)
    }

    /// Bed and wake times: the week's regularity and its band, with no comparison.
    static func regularityRow(_ r: WeekReview) -> Row {
        let title = "Bed and wake times"
        guard let value = SleepBalanceWording.regularityValue(r.regularity) else {
            return Row(id: "regularity", title: title, value: "–",
                       caption: "Only \(r.regularityNights) of \(WeekReview.weekDays) nights last week. "
                           + "Regularity needs \(WeekReview.minWeekDays).",
                       missing: "\(r.regularityNights) of the \(WeekReview.minWeekDays) needed nights")
        }
        var caption = ""
        if let bed = r.bedtimeMinute, let wake = r.wakeTimeMinute {
            caption = "Bedtime around \(AutoSyncPolicy.clock(bed)), wake time around \(AutoSyncPolicy.clock(wake))."
        }
        return Row(id: "regularity", title: title, value: value, caption: caption)
    }
}

/// The Monday notification of the weekly summary, for a phone whose person turned it on. Generic on
/// purpose: no numbers on the lock screen. Its identifiers start with `idPrefix`, which differs from the
/// morning reminder's (`MorningReminder.idPrefix`) and the expiry warnings' (`AppExpiry.warningIDPrefix`), so
/// each planner removes only its own.
public enum WeekReminder {
    public static let idPrefix = "week-"
    /// The notification's category identifier.
    public static let category = "week-review"
    public static let title = "Raavu"
    public static let body = "Tap to see your week"
    /// It comes this long after the wake time: 09:00 for 07:30, half an hour after the morning reminder.
    public static let minutesAfterWake = 90
    /// How many Mondays are kept scheduled.
    public static let ahead = 2

    /// The next `count` Mondays at the wake time plus `minutesAfterWake`, each later than `now`, leaving
    /// out the Monday whose week end (the Sunday before it) is `seenWeekEnd`. Days and times are read on
    /// the Gregorian calendar in `calendar`'s time zone, as `WeekReview.isSettled` reads them; Mondays are
    /// found from the day number with `IsoDay.weekday`, not from the calendar's own weekday numbering.
    public static func dates(now: Date, wakeMinute: Int, seenWeekEnd: String?, calendar: Calendar,
                             count: Int = ahead) -> [Date] {
        let g = gregorian(calendar)
        let c = g.dateComponents([.year, .month, .day], from: now)
        guard let y = c.year, let m = c.month, let d = c.day else { return [] }
        let today = IsoDay.daysFromCivil(year: y, month: m, day: d)
        let firstMonday = today + (7 - IsoDay.weekday(days: today)) % 7
        let seen = seenWeekEnd.flatMap { IsoDay.days($0) }
        let minute = wakeMinute + minutesAfterWake
        var out: [Date] = []
        // Today's time may be past and one Monday may be seen: at most two Mondays are passed over.
        for k in 0..<(max(0, count) + 2) where out.count < count {
            let monday = firstMonday + 7 * k
            if let seen, monday - 1 == seen { continue }
            let day = IsoDay.civil(monday)
            guard let fire = g.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                         hour: minute / 60, minute: minute % 60)),
                  fire > now else { continue }
            out.append(fire)
        }
        return out
    }

    /// The identifier of the notification on the day of `date` (a Monday from `dates`): "week-2026-11-23".
    /// The day is read as `dates` reads it.
    public static func id(_ date: Date, calendar: Calendar) -> String {
        let c = gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        return idPrefix + String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The identifier of the notification for the week that ends on `weekEnd` (its Monday is the day
    /// after): "2026-11-22" gives "week-2026-11-23". Nil for a text that is not a day.
    public static func id(weekEnd: String) -> String? {
        guard let end = IsoDay.days(weekEnd), let monday = IsoDay.iso(end + 1) else { return nil }
        return idPrefix + monday
    }

    /// The sentence in Ring tab > Settings for this wake time: "The weekly summary comes on Mondays at 09:00, even
    /// after a week the ring barely recorded."
    public static func footer(wakeMinute: Int) -> String {
        "The weekly summary comes on Mondays at \(AutoSyncPolicy.clock(wakeMinute + minutesAfterWake)), "
            + "even after a week the ring barely recorded."
    }

    /// The Gregorian calendar in `calendar`'s time zone.
    static func gregorian(_ calendar: Calendar) -> Calendar {
        var g = Calendar(identifier: .gregorian)
        g.timeZone = calendar.timeZone
        return g
    }
}
