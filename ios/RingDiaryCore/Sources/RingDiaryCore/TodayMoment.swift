import Foundation

/// Four moments of the day on Today: what comes first on today's page follows the clock. Morning puts the
/// night and Readiness first, the day puts steps against the person's own pace first, the evening puts the
/// day's recap and tonight's bedtime first, and the night shows a dim page with no numbers. Every card is
/// still on the page in every moment, only further down; a past day keeps the one fixed order. Display only:
/// no score, sync or stored reading changes. Ring tab > Settings > Display > "Same order all day" turns it off, on this
/// iPhone only. Rules in docs/SCORES.md "Four moments on Today".
public enum TodayMoment {
    public enum Moment: String, CaseIterable, Equatable, Sendable {
        case morning, day, evening, night
    }

    /// The switch: on means the page keeps one order all day (as before). Off unless turned on.
    public static let sameOrderKey = "display.same-order-all-day"
    public static let switchTitle = "Same order all day"
    public static let switchNote = "Keeps Today in one order all day. Off, what comes first follows the time of day: last night in the morning, your steps in the day, tonight's bedtime in the evening and a dim page at night."

    /// The morning starts at 05:00 for everybody (the owner: "Morning can be any time after five am when the app is
    /// opened"), whatever the wake-up time in Settings, which is never earlier. The day starts at 11:00 (the owner asked for
    /// it: at 11:15 the page still said "Good morning"), and the evening at 18:00, the same minute the
    /// Ambient look turns to dusk. The night starts `nightDelay` minutes after bedtime, so tagging the day
    /// at bedtime is never cut off.
    public static let morningMinute = 5 * 60
    public static let dayMinute = 11 * 60
    public static let nightDelay = 30
    public static let eveningMinute = AmbientLook.eveningMinute

    /// Bedtime for the moments: the wake-up time minus the sleep need, as "Tonight's bedtime" counts it,
    /// with the 8 h default need when the need is not known yet.
    public static func bedtimeMinute(wakeMinute: Int, needMinutes: Int?) -> Int {
        let need = needMinutes.flatMap { (60...(20 * 60)).contains($0) ? $0 : nil } ?? 8 * 60
        return TonightBedtime.minute(wakeMinute: wakeMinute, needMinutes: need)
    }

    /// The moment for today's page, or nil when the page keeps its one fixed order: a past day
    /// (`minuteOfDay` nil) or the switch turned on.
    /// - Night: from 30 minutes after bedtime to 05:00.
    /// - Morning: from 05:00 to 11:00.
    /// - Day: from 11:00 to 18:00.
    /// - Evening: from 18:00 to 30 minutes after bedtime, also after midnight when bedtime is later.
    public static func moment(minuteOfDay: Int?, wakeMinute: Int, needMinutes: Int?,
                              sameOrderAllDay: Bool = false) -> Moment? {
        guard !sameOrderAllDay, let minuteOfDay else { return nil }
        let now = (minuteOfDay % 1440 + 1440) % 1440
        if (morningMinute..<dayMinute).contains(now) { return .morning }
        if (dayMinute..<eveningMinute).contains(now) { return .day }
        // What is left is 18:00 to 05:00. Counted from noon, so 23:30 comes before 00:30.
        let bed = bedtimeMinute(wakeMinute: wakeMinute, needMinutes: needMinutes)
        return TonightBedtime.fromNoon(now) < TonightBedtime.fromNoon(bed) + nightDelay ? .evening : .night
    }

    /// Whether the day that the day list calls today (`today`) is over by the clock. The app reads the list again when it
    /// comes back, so for a moment the page is still the day before's, and "Good morning" would stand over yesterday's
    /// scores. Until the morning starts, an evening or a night that goes on after midnight is still that day's.
    public static func isOver(today: String, clockDay: String, minuteOfDay: Int) -> Bool {
        today != clockDay && minuteOfDay >= morningMinute
    }

    /// The places on today's page, by the key Today scrolls to. `hero` is the score card at the top,
    /// `checkin` the morning check-in, `nudges` the reminders, `drift` the early-warning card, `experiments` the line that
    /// opens Experiments and habits; the rest are `CardFolding.cards`. `stepsNow`, `yourDay`, `lightsOut` and `battery` are the moments' own short cards.
    public enum Slot: String, CaseIterable, Equatable, Sendable {
        case hero, checkin, nudges, drift, experiments
        case readiness = "Readiness", sleep = "Sleep", activityScore = "Activity"
        case night, vitals, activity, day, timeline, tags
        case stepsNow, yourDay, lightsOut, battery
    }

    /// The cards every order keeps: the page as it was before the moments.
    public static let fixedOrder: [Slot] = [
        .hero, .checkin, .nudges, .drift, .experiments, .readiness, .sleep, .activityScore, .night, .vitals, .activity, .day,
        .timeline, .tags,
    ]

    /// The page's order for a moment; nil gives the fixed order. The night page is drawn instead of the
    /// cards until "Show today's numbers" is tapped, and then the evening's order follows it.
    public static func order(_ moment: Moment?) -> [Slot] {
        switch moment {
        case nil:
            return fixedOrder
        case .morning:
            return [.hero, .checkin, .nudges, .drift, .experiments, .night, .readiness, .sleep, .activityScore, .vitals,
                    .activity, .day, .timeline, .tags]
        case .day:
            return [.stepsNow, .drift, .hero, .checkin, .nudges, .experiments, .day, .activity, .timeline, .readiness,
                    .sleep, .activityScore, .night, .vitals, .tags]
        case .evening, .night:
            return [.yourDay, .drift, .lightsOut, .experiments, .tags, .battery, .hero, .checkin, .nudges, .day, .activity,
                    .timeline, .readiness, .sleep, .activityScore, .night, .vitals]
        }
    }

    /// Whether the score card at the top shows as one line ("This morning") that opens on a tap.
    public static func heroFolds(_ moment: Moment?) -> Bool {
        moment == .day || moment == .evening || moment == .night
    }

    /// Whether Last night opens by itself (the morning's question is how the night went).
    public static func nightOpens(_ moment: Moment?) -> Bool { moment == .morning }

    // MARK: wording

    /// The page's title for the moment, in place of "Today": "Good morning", "This afternoon", "This
    /// evening". Nil at night (the night page has its own) and for the fixed order.
    public static func title(_ moment: Moment?) -> String? {
        switch moment {
        case .morning: return "Good morning"
        case .day: return "This afternoon"
        case .evening: return "This evening"
        case .night, nil: return nil
        }
    }

    /// A small symbol beside the title, so the moment shows without colour too (Plain, Increase Contrast).
    public static func symbol(_ moment: Moment?) -> String? {
        switch moment {
        case .morning: return "sunrise"
        case .day: return "sun.max"
        case .evening: return "sunset"
        case .night, nil: return nil
        }
    }

    /// The days the person's usual is taken from, the same days `StepPaceComparison` compares with: the same
    /// kind of day (weekday or weekend) when there are 3 of them, else all. Nil with fewer than 3 days with steps.
    static func usualDays(todayISO: String, history: [HourlyStepDay]) -> [HourlyStepDay]? {
        let valid = history.filter { $0.iso != todayISO && $0.hourly.count == 24 && $0.hourly.reduce(0, +) > 0 }
        guard valid.count >= StepPaceComparison.minBaselineDays else { return nil }
        let weekend = StepPaceComparison.isWeekend(todayISO)
        let same = valid.filter { StepPaceComparison.isWeekend($0.iso) == weekend }
        return same.count >= StepPaceComparison.minBaselineDays ? same : valid
    }

    /// The person's usual steps in each hour of the day (24 values, the mean of that hour over `usualDays`).
    public static func usualHourly(todayISO: String, history: [HourlyStepDay]) -> [Int]? {
        guard let days = usualDays(todayISO: todayISO, history: history) else { return nil }
        return (0..<24).map { h in
            Int((Double(days.map { max(0, $0.hourly[h]) }.reduce(0, +)) / Double(days.count)).rounded())
        }
    }

    // MARK: the day ribbon

    /// The hours the day ribbon draws, each as a slice from its start to the next hour: 06:00 to 21:59, so the
    /// axis runs 06 to 22.
    public static let ribbonHours = 6...21

    /// The hours named under the ribbon on a plot `plotWidth` points wide, for labels at most `labelWidth` wide:
    /// every fourth, or fewer when they would run together. The first starts at the left edge, the last ends at
    /// the right one, and the others sit centred under their hour.
    public static func ribbonLabelHours(labelWidth: Double, gap: Double, plotWidth: Double) -> [Int] {
        let first = ribbonHours.lowerBound, last = ribbonHours.upperBound + 1
        let all = [first, 10, 14, 18, last]
        guard plotWidth.isFinite, plotWidth > 0, labelWidth.isFinite else { return all }
        func start(_ h: Int) -> Double {
            let x = Double(h - first) / Double(last - first) * plotWidth
            return h == first ? 0 : h == last ? plotWidth - labelWidth : x - labelWidth / 2
        }
        for hours in [all, [first, 14, last], [first, last]]
        where zip(hours, hours.dropFirst()).allSatisfy({ start($1) - start($0) >= labelWidth + gap }) { return hours }
        return [first]
    }

    /// The afternoon card's day ribbon (after Minard's band whose width is the army): a band from 06:00 to 22:00
    /// whose thickness is the steps in each hour. Today above the middle line, up to the last whole hour read;
    /// the person's usual day below it, all day. Only ever the person against their own days.
    public struct Ribbon: Equatable, Sendable {
        /// Today's steps in each hour, 0 through `throughHour`.
        public let today: [Int]
        /// The usual steps in each hour, 24 values.
        public let usual: [Int]
        public let throughHour: Int
        /// Today's busiest hour so far, when it is on the ribbon and beat the usual for that hour; it gets a label.
        public let todayPeak: Int?
        /// The usual day's busiest hour of the whole day, when it is on the ribbon and still to come; it gets a label.
        public let usualPeakAhead: Int?
        /// The largest hour on either side, so both halves share one scale.
        public var scale: Int { (ribbonHours.map { usual[$0] } + today.indices.filter(ribbonHours.contains).map { today[$0] }).max() ?? 0 }
    }

    /// The ribbon from today's 24 hourly steps, the usual 24 and the last whole hour read (6...21). Nil without
    /// 24 values on either side or with an hour outside the drawn hours.
    public static func ribbon(todayHourly: [Int], usualHourly: [Int], throughHour: Int) -> Ribbon? {
        guard todayHourly.count == 24, usualHourly.count == 24, ribbonHours.contains(throughHour) else { return nil }
        let today = todayHourly[0...throughHour].map { max(0, $0) }
        let usual = usualHourly.map { max(0, $0) }
        // Both peaks are the busiest hour of the whole span they speak of (all of today read so far, the whole
        // usual day), so a label or the spoken sentence never calls an hour "busiest" when another one was
        // bigger. Each gets a label only when it is on the ribbon (06:00 to 21:59).
        let peak = (0...throughHour).max { (today[$0], -$0) < (today[$1], -$1) }
        let todayPeak = peak.flatMap {
            ribbonHours.contains($0) && today[$0] > 0 && today[$0] > usual[$0] ? $0 : nil
        }
        let usualPeak = (0..<24).max { (usual[$0], -$0) < (usual[$1], -$1) }
        let usualPeakAhead = usualPeak.flatMap {
            $0 > throughHour && ribbonHours.contains($0) && usual[$0] > 0 ? $0 : nil
        }
        return Ribbon(today: today, usual: usual, throughHour: throughHour,
                      todayPeak: todayPeak, usualPeakAhead: usualPeakAhead)
    }

    /// Where the ribbon's edge passes: each drawn hour at its middle (12:30 for 12:00 to 12:59), with the first
    /// hour's steps held from 06:00 and the last one's to the end of its hour, so the band starts at 06 and ends
    /// at "now" (or 22). Empty with no hour to draw.
    public static func ribbonPoints(_ hourly: [Int], throughHour: Int) -> [(x: Double, steps: Int)] {
        let last = min(throughHour, ribbonHours.upperBound, hourly.count - 1)
        guard last >= ribbonHours.lowerBound else { return [] }
        let hours = Array(ribbonHours.lowerBound...last)
        let first = hourly[hours[0]]
        return [(x: Double(hours[0]), steps: first)]
            + hours.map { (x: Double($0) + 0.5, steps: hourly[$0]) }
            + [(x: Double(last + 1), steps: hourly[last])]
    }

    /// "1,400 at 12:00", over today's biggest hour.
    public static func ribbonPeakLabel(_ r: Ribbon) -> String? {
        r.todayPeak.map { "\(Wording.steps(r.today[$0]) ?? "\(r.today[$0])") at \(AutoSyncPolicy.clock($0 * 60))" }
    }

    /// "Usually busiest at 17:00", under the usual day's biggest hour still to come.
    public static func ribbonAheadLabel(_ r: Ribbon) -> String? {
        r.usualPeakAhead.map { "Usually busiest at \(AutoSyncPolicy.clock($0 * 60))" }
    }

    /// What VoiceOver reads for the ribbon: "5,072 steps by 14:00. Busiest hour today 12:00 to 13:00, 1,400
    /// steps, more than your usual 900. You usually move most from 17:00 to 18:00."
    public static func ribbonSummary(_ r: Ribbon) -> String {
        let total = r.today.reduce(0, +)
        var text = "\(Wording.steps(total) ?? "\(total)") steps by \(AutoSyncPolicy.clock((r.throughHour + 1) % 24 * 60))."
        if let h = r.todayPeak {
            text += " Busiest hour today \(AutoSyncPolicy.clock(h * 60)) to \(AutoSyncPolicy.clock((h + 1) * 60)), "
                + "\(Wording.steps(r.today[h]) ?? "\(r.today[h])") steps"
            // "more than your usual 0" says nothing: the usual for that hour is only named when it is above 0.
            text += r.usual[h] > 0 ? ", more than your usual \(Wording.steps(r.usual[h]) ?? "\(r.usual[h])")." : "."
        }
        if let h = r.usualPeakAhead {
            text += " You usually move most from \(AutoSyncPolicy.clock(h * 60)) to \(AutoSyncPolicy.clock((h + 1) * 60))."
        }
        return text
    }

    public static let morningTitle = "This morning"

    /// The folded score line: "Readiness 84 · Sleep 91", the parts that have a score; nil with neither.
    public static func morningLine(readiness: Int?, sleep: Int?) -> String? {
        let parts = [readiness.map { "Readiness \($0)" }, sleep.map { "Sleep \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public static let stepsNowTitle = "Steps so far"
    public static let yourDayTitle = "Your day"

    /// The big step number on "Steps so far" and "Your day": "–" until today's steps were read (never a
    /// "0" that was not measured), else the steps, a measured 0 included.
    public static func stepsValue(steps: Int?, read: Bool) -> String {
        guard read else { return "–" }
        return Wording.steps(steps ?? 0) ?? "0"
    }

    /// "Usually 4,600 by 14:00": the person's own usual by the end of the last whole hour counted. No
    /// "ahead" or "behind": the steps are above it, the usual is said beside them, and that is all.
    /// Nil when the usual by then is 0 (early morning): "Usually 0" tells the person nothing.
    public static func paceLine(usualByNow: Int, throughHour: Int) -> String? {
        guard usualByNow > 0 else { return nil }
        let by = AutoSyncPolicy.clock((throughHour + 1) % 24 * 60)
        return "Usually \(Wording.steps(usualByNow) ?? "\(usualByNow)") by \(by)"
    }

    /// "At your usual pace, about 9,100 by tonight." from the projection rounded to 100 steps.
    public static func trackLine(projected: Int) -> String {
        "At your usual pace, about \(Wording.steps(projected) ?? "\(projected)") by tonight."
    }

    /// Without three earlier days with steps there is no usual pace yet.
    public static let noPaceYet = "Your usual pace shows after 3 days with steps."
    /// Before today's first read of the steps: no number at all, never a "0" that is only a sync away.
    public static let noStepsYet = "Today's steps appear after the next sync."
    /// A read of the steps older than this many minutes says when it was and how to update it.
    public static let staleStepsMinutes = 120

    /// "Steps read at 14:05", or "Steps read at 07:42 · pull down to update" once the read is 2 hours old.
    public static func readLine(readMinute: Int, now: Int) -> String {
        let clock = AutoSyncPolicy.clock((readMinute % 1440 + 1440) % 1440)
        return minutesUntil(now, from: readMinute) >= staleStepsMinutes
            ? "Steps read at \(clock) · pull down to update" : "Steps read at \(clock)"
    }

    /// Under the number of the day's active hours, or under "–" without one.
    public static func hoursLabel(_ hours: Int?) -> String { hours == 1 ? "hour with movement" : "hours with movement" }

    public static let tonightTitle = "Tonight"

    /// The night ahead as a window, not a deadline: "23:00 – 06:30".
    public static func bedWindow(bedMinute: Int, wakeMinute: Int) -> String {
        "\(AutoSyncPolicy.clock((bedMinute % 1440 + 1440) % 1440)) – \(AutoSyncPolicy.clock((wakeMinute % 1440 + 1440) % 1440))"
    }

    // MARK: the night page

    public static let nightTitle = "Good night"
    /// Never a claim that the ring is recording right now: the phone has no live link to it at night.
    public static let nightLine = "Rest well. Everything will be here in the morning."
    public static let wakeTitle = "Wake-up"
    public static let batteryTitle = "Ring battery"
    public static let showNumbers = "Show today's numbers"
    public static let backToNight = "Back to Good night"

    /// "06:30": the wake-up time alone, no countdown.
    public static func wakeLine(wakeMinute: Int) -> String {
        AutoSyncPolicy.clock((wakeMinute % 1440 + 1440) % 1440)
    }

    /// "58% · enough through morning" when the battery card's estimate lasts to the wake-up time, else the
    /// level alone ("18%"), never in an alarm colour; nil without a level. `minutesToWake` is how long until
    /// the wake-up time. The estimate counts from the last battery reading, `minutesSinceReading` ago, so
    /// that time is taken off it first: 11 hours left at 10:00 is not enough at 22:00. With the reading's
    /// age unknown (nil) or in the future, there is no assurance, only the level.
    public static func batteryLine(percent: Int?, hoursLeft: Double?, minutesSinceReading: Int?,
                                   minutesToWake: Int) -> String? {
        guard let percent else { return nil }
        guard let hoursLeft, let since = minutesSinceReading, since >= 0,
              hoursLeft * 60 - Double(since) >= Double(minutesToWake) else { return "\(percent)%" }
        return "\(percent)% · enough through morning"
    }

    /// Minutes from `now` to the next `minute` of the day (0 when it is now).
    public static func minutesUntil(_ minute: Int, from now: Int) -> Int {
        ((minute - now) % 1440 + 1440) % 1440
    }
}
