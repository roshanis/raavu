// Sleep debt and bedtime regularity over the last 7 nights. Phone only: the Mac's scores.py has no
// counterpart yet, so nothing here feeds the Sleep, Readiness or Activity scores or their golden files.
// Rules (docs/SCORES.md "Sleep debt and regularity"):
// - A night's length is the sleep record from start to end (awake minutes inside it included), the
//   same "in bed" number as the morning note. Firmware sleep stages are not used: they are unproven.
// - Sleep need is the median length of up to 28 earlier nights, never under 7 h and never over 9 h.
//   With fewer than 7 earlier nights it is 8 h. A need the person set themselves (Ring tab > Your sleep
//   need, 7 h to 9 h 30 m in 15-minute steps) replaces it: the usual night is not always what the body
//   needs (in sleep lab studies, people given room to sleep slept about an hour more than their habit).
// - The picture: the lengths of the last 14 nights, one bar each, against the need.
// - Sleep debt is the sum, over the last 7 nights that have a record, of how far each fell short of the
//   need. Long nights do not pay it back. It needs at least 4 of the 7 nights.
// - Regularity compares bedtimes and wake times over the same 7 nights: the average of their standard
//   deviations in minutes. 100 at 15 minutes or less, 0 at 90 minutes or more, straight between. It
//   needs at least 4 nights.
import RingTime

public struct SleepBalance: Equatable, Sendable {
    /// Nights with a record among the last 7 (the day's own night included).
    public var nights: Int
    /// The need the debt is measured against, in minutes.
    public var needMinutes: Int
    /// True when the need is the person's own (7 or more earlier nights), false when it is the 8 h default.
    public var needIsPersonal: Bool
    /// Minutes short over the last 7 nights, or nil with fewer than `minNights` nights.
    public var debtMinutes: Int?
    /// 0-100, or nil with fewer than `minNights` nights.
    public var regularity: Int?
    /// How much bedtimes and wake times move, in minutes (the average of the two standard deviations).
    public var spreadMinutes: Int?

    /// True when the need is one the person set in the Ring tab.
    public var needIsOwn: Bool
    /// The middle length of the earlier nights the automatic need comes from, not kept between 7 and 9 h;
    /// nil with fewer than 7 of them.
    public var usualMinutes: Int?
    /// The lengths of the last 14 nights, oldest first, the day's own night last; nil for a night with no
    /// usable record (never counted as 0).
    public var pictureNights: [Int?]

    public init(nights: Int, needMinutes: Int, needIsPersonal: Bool, debtMinutes: Int?, regularity: Int?,
                spreadMinutes: Int?, needIsOwn: Bool = false, usualMinutes: Int? = nil, pictureNights: [Int?] = []) {
        self.nights = nights
        self.needMinutes = needMinutes
        self.needIsPersonal = needIsPersonal
        self.debtMinutes = debtMinutes
        self.regularity = regularity
        self.spreadMinutes = spreadMinutes
        self.needIsOwn = needIsOwn
        self.usualMinutes = usualMinutes
        self.pictureNights = pictureNights
    }

    /// Show the hint that the usual night may be shorter than the body needs: only while the need is
    /// automatic and the usual night of the earlier weeks is under 7 h.
    public var showsShortUsualHint: Bool {
        guard !needIsOwn, let usual = usualMinutes else { return false }
        return usual < SleepBalance.shortUsual
    }

    /// The window: the day itself and the 6 days before.
    public static let windowDays = 7
    /// Nights needed in the window.
    public static let minNights = 4
    /// Earlier nights the personal need is taken from, and how many it needs.
    public static let needLookback = 28
    public static let minNeedNights = 7
    public static let defaultNeed = 480
    public static let needFloor = 420
    public static let needCeiling = 540
    /// Nights shorter than this are left out (a ring taken off early, a nap read as a night).
    public static let shortestNight = 180
    /// The nights in the picture (the day's own night included).
    public static let pictureDays = 14
    /// The sleep needs a person can choose: 7 h to 9 h 30 m in 15-minute steps.
    public static let ownNeedChoices: [Int] = Array(stride(from: 420, through: 570, by: 15))
    /// The usual night under which the hint shows (while the need is automatic): the need's floor, 7 h.
    public static let shortUsual = needFloor

    /// A stored own need, or nil for Automatic: 0, a missing value and anything not on the list are Automatic.
    public static func ownNeed(_ stored: Int?) -> Int? {
        guard let stored, ownNeedChoices.contains(stored) else { return nil }
        return stored
    }

    /// Regularity: 100 at or under `steadySpread` minutes, 0 at or over `loosestSpread`.
    public static let steadySpread = 15.0
    public static let loosestSpread = 90.0

    /// The balance for the night that ended on `day`. `nightFor` gives the night that ended on a day
    /// (`store.sleep_for_day`), or nil. `ownNeed` is the need the person set (see `ownNeed(_:)`), or nil.
    public static func compute(day: RingDay, ownNeed: Int? = nil,
                               nightFor: (RingDay) -> SleepRecord?) -> SleepBalance {
        func usable(_ back: Int) -> SleepRecord? {
            guard let d = day.adding(days: -back), let n = nightFor(d), n.lengthMinutes >= shortestNight,
                  n.lengthMinutes <= 16 * 60 else { return nil }
            return n
        }
        let recent = (0..<windowDays).compactMap(usable)
        let earlier = (windowDays..<(windowDays + needLookback)).compactMap(usable).map(\.lengthMinutes)

        let personal = earlier.count >= minNeedNights
        let usual = personal ? median(earlier) : nil
        let own = SleepBalance.ownNeed(ownNeed)
        let need = own ?? (personal ? min(needCeiling, max(needFloor, median(earlier))) : defaultNeed)
        let picture = (0..<pictureDays).reversed().map { usable($0)?.lengthMinutes }

        guard recent.count >= minNights else {
            return SleepBalance(nights: recent.count, needMinutes: need, needIsPersonal: personal,
                                debtMinutes: nil, regularity: nil, spreadMinutes: nil, needIsOwn: own != nil,
                                usualMinutes: usual, pictureNights: picture)
        }
        let debt = recent.reduce(0) { $0 + max(0, need - $1.lengthMinutes) }

        // Bedtimes counted from noon, so 23:30 and 00:30 are an hour apart and not 23 hours; wake times
        // from 18:00, so 11:50 and 12:10 are 20 minutes apart.
        let beds = recent.map { Double(ClockMinutes.since(720, $0.start.minuteOfDay)) }
        let wakes = recent.map { Double(ClockMinutes.since(1080, $0.end.minuteOfDay)) }
        let spread = (standardDeviation(beds) + standardDeviation(wakes)) / 2
        let regularity: Double
        if spread <= steadySpread {
            regularity = 100
        } else if spread >= loosestSpread {
            regularity = 0
        } else {
            regularity = (loosestSpread - spread) / (loosestSpread - steadySpread) * 100
        }
        return SleepBalance(nights: recent.count, needMinutes: need, needIsPersonal: personal,
                            debtMinutes: debt, regularity: Int(regularity.rounded()),
                            spreadMinutes: Int(spread.rounded()), needIsOwn: own != nil, usualMinutes: usual,
                            pictureNights: picture)
    }

    /// The middle value; the lower of the two middle values for an even count (whole minutes, no halves).
    static func median(_ values: [Int]) -> Int {
        let s = values.sorted()
        return s[(s.count - 1) / 2]
    }

    /// Population standard deviation.
    static func standardDeviation(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot()
    }
}

enum ClockMinutes {
    /// Minutes from the last time the clock showed `anchor` (a minute of the day) to `minuteOfDay`:
    /// with the anchor at noon (720), 12:00 is 0, 23:30 is 690, 00:30 is 750 and 11:59 is 1439.
    static func since(_ anchor: Int, _ minuteOfDay: Int) -> Int {
        (minuteOfDay - anchor + 1440) % 1440
    }
}
