import Foundation

/// A workout that an Apple Watch saved in Apple Health, as the Activity card shows it (issue 222). The app reads it when
/// its day is opened, keeps no copy and uses it in no score.
public struct WatchWorkout: Equatable, Identifiable, Sendable {
    /// The kinds with a name of their own. Health knows many more, and those are "Workout".
    public enum Kind: String, CaseIterable, Sendable {
        case walk, run, cycling, swim, hike, strength, core, intervals, yoga, pilates, dance, rowing, elliptical,
             stairs, climbing, soccer, tennis, badminton, basketball, golf, boxing, martialArts, winterSports, other
    }

    public let id: String
    public let kind: Kind
    public let start: Date
    public let end: Date
    /// How long it lasted without its pauses, as the watch counted.
    public let seconds: Double
    /// Beats per minute; nil when the watch saved none.
    public let averageHR: Double?
    public let highestHR: Double?

    public init(id: String, kind: Kind, start: Date, end: Date, seconds: Double, averageHR: Double?, highestHR: Double?) {
        (self.id, self.kind, self.start, self.end) = (id, kind, start, end)
        (self.seconds, self.averageHR, self.highestHR) = (seconds, averageHR, highestHR)
    }

    /// The switch in the app's settings storage. Off until the person turns it on.
    public static let settingKey = "health.watch-workouts"

    /// Midnight to midnight of a day ("2026-11-14") on this phone; nil when it is not a day.
    public static func interval(of day: String, calendar: Calendar = .current) -> DateInterval? {
        guard let utc = DayFormatters.parse(day) else { return nil }
        var fields = Calendar(identifier: .gregorian)
        fields.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        var phone = Calendar(identifier: .gregorian)
        phone.timeZone = calendar.timeZone
        guard let noon = phone.date(from: { var c = fields.dateComponents([.year, .month, .day], from: utc); c.hour = 12; return c }())
        else { return nil }
        return phone.dateInterval(of: .day, for: noon)
    }

    /// What the card shows of the workouts Health has: those recorded on an Apple Watch that began on the day, the first
    /// one first. One that ran past midnight is only on the day it began. Health names the device that recorded a workout,
    /// as in "Watch6,1", "watch2,4" or "iPhone16,2"; which app did is not asked.
    public static func shown(on day: DateInterval, of found: [(device: String?, workout: WatchWorkout)]) -> [WatchWorkout] {
        found.filter { $0.device?.lowercased().hasPrefix("watch") == true }.map(\.workout)
            .filter { day.start <= $0.start && $0.start < day.end }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }
}

/// The workouts the Activity card holds, and what decides when Health is asked for them.
public struct WatchWorkoutsOnCard: Equatable, Sendable {
    /// A change of any of these starts a new look: the day, the switch, and coming back to the app.
    public struct Look: Equatable, Sendable {
        let day: String
        let isOn: Bool
        let inSight: Bool

        /// `inSight`: the app is in front, App lock's cover is away and the card is the real one.
        public init(day: String, isOn: Bool, inSight: Bool) {
            (self.day, self.isOn, self.inSight) = (day, isOn, inSight)
        }
    }

    /// The day the list was read for, so another day never shows it.
    private var day = ""
    private var list: [WatchWorkout] = []

    public init() {}

    public func workouts(on day: String) -> [WatchWorkout] { day == self.day ? list : [] }

    /// What the card holds after `look`. Health is asked only with the switch on and the card in sight. With the switch off
    /// nothing is held any more, and a read that failed (`read` gives nil) never leaves an older list behind.
    public func after(_ look: Look, read: @Sendable (String) async -> [WatchWorkout]?) async -> WatchWorkoutsOnCard {
        var next = WatchWorkoutsOnCard()
        guard look.isOn else { return next }
        guard look.inSight else { return self }
        (next.day, next.list) = (look.day, await read(look.day) ?? [])
        return next
    }
}

/// The words for workouts on the Activity card.
public enum WatchWorkoutWording {
    public static let title = "Workouts"
    public static let source = "From your Apple Watch, read from Health."

    public static func name(_ kind: WatchWorkout.Kind) -> String {
        switch kind {
        case .walk: return "Walk"
        case .run: return "Run"
        case .cycling: return "Cycling"
        case .swim: return "Swim"
        case .hike: return "Hike"
        case .strength: return "Strength training"
        case .core: return "Core training"
        case .intervals: return "Interval training"
        case .yoga: return "Yoga"
        case .pilates: return "Pilates"
        case .dance: return "Dance"
        case .rowing: return "Rowing"
        case .elliptical: return "Elliptical"
        case .stairs: return "Stairs"
        case .climbing: return "Climbing"
        case .soccer: return "Soccer"
        case .tennis: return "Tennis"
        case .badminton: return "Badminton"
        case .basketball: return "Basketball"
        case .golf: return "Golf"
        case .boxing: return "Boxing"
        case .martialArts: return "Martial arts"
        case .winterSports: return "Winter sports"
        case .other: return "Workout"
        }
    }

    /// "07:05 – 07:52 · 47 m". The minutes leave out the pauses, so they can be fewer than between the two times.
    public static func time(_ w: WatchWorkout, timeZone: TimeZone = .current) -> String {
        let clock = [w.start, w.end].map { RingWording.hourMinute($0, timeZone: timeZone) }.joined(separator: " – ")
        guard w.seconds.isFinite, w.seconds >= 0, w.seconds < 86_400 * 7 else { return clock }
        return clock + " · " + DashboardWording.shortDuration(Int((w.seconds / 60).rounded()))
    }

    /// "Heart rate 118 bpm on average, 151 at the highest"; nil without a reading.
    public static func heartRate(_ w: WatchWorkout) -> String? {
        func bpm(_ value: Double?) -> Int? {
            guard let value, value.isFinite, value >= 1, value < 400 else { return nil }
            return Int(value.rounded())
        }
        let gap = Wording.unitGap
        switch (bpm(w.averageHR), bpm(w.highestHR)) {
        case let (average?, highest?): return "Heart rate \(average)\(gap)bpm on average, \(highest) at the highest"
        case let (average?, nil): return "Heart rate \(average)\(gap)bpm on average"
        case let (nil, highest?): return "Heart rate \(highest)\(gap)bpm at the highest"
        case (nil, nil): return nil
        }
    }
}
