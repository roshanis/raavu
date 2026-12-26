import Foundation

/// Made-up experiments for sample mode and the app's pictures: one running, one finished and a habit from some weeks ago,
/// with made-up days, tags and check-ins. The same for the same day, and never kept.
public struct ExperimentSample: Equatable, Sendable {
    public var log = ExperimentLog()
    public var tags = DayTagLog(newTagsSince: "")
    public var checkIns = MorningCheckInLog()
    public var days: [ExperimentDay] = []

    /// Days since "No alcohol" began.
    private static let habitBack = 40

    public init(today: String) {
        guard let now = IsoDay.days(today) else { return }
        for back in stride(from: 60, through: 0, by: -1) {
            guard let day = IsoDay.iso(now - back), let before = IsoDay.iso(now - back - 1) else { continue }
            // Two patterns of different lengths, so that habits, steps and weekends don't fall together.
            let walk = [2, 0, 1, 1, 2, 0, 2, 1, 0][back % 9], walkBefore = [2, 0, 1, 1, 2, 0, 2, 1, 0][(back + 1) % 9]
            let late = [true, false, false, true, false][back % 5]
            let jitter = [0, 7, -6, 3, -9, 5, -2][(back * 3) % 7]
            // Late meals before 8 change nothing here, later ones do.
            let hour = back % 5 == 0 ? 0 : 1 + back / 5 % 2, later = late && hour > 0
            if late { tags.pick(.yes(hour), for: .lateMeal, on: before) } else { tags.toggle(.morningWalk, on: before) }
            // The two weeks before "No alcohol" had some.
            let drank = Self.habitBack + 1...Self.habitBack + 14 ~= back + 1 && back % 5 != 2
            if drank { tags.toggle(.alcohol, on: before) }
            let feelings: [MorningFeeling] = later ? [.okay, .low, .good, .okay] : [.good, .great, .good, .okay, .good]
            if back % 6 != 1 { checkIns.select(feelings[back % feelings.count], on: day) }
            let minutes = 432 + [0, 4, 31][walkBefore] + jitter
            days.append(ExperimentDay(
                day: day, inBedMinutes: minutes, asleepMinutes: minutes - 38 - abs(jitter),
                bedtimeMinute: (23 * 60 + 5 + jitter * 3 + 1440) % 1440,
                restingHR: Double((later ? 60 : 55) + (drank ? 6 : 0) + jitter / 4), hrv: Double((later ? 40 : 46) + jitter / 3),
                steps: back == 0 ? nil : 3_900 + walk * 3_100 + (jitter + 9) * 40))
        }
        if let start = IsoDay.iso(now - Self.habitBack), let end = IsoDay.iso(now - Self.habitBack + 13),
           let habit = log.start(.tag(.alcohol), today: start, targetDays: 14, mode: .habit) {
            log.finish(id: habit.id, on: end)
        }
        log.start(.steps, today: IsoDay.iso(now - 3) ?? today)
        if let start = IsoDay.iso(now - 23) { log.start(.tag(.lateMeal), today: start) }
    }
}
