import Foundation

// AskRaavu: "Ask Raavu", questions about your own nights. The person taps a ready question or types one.
// Everything that decides the answer is in plain Swift: which question it is (`AskQuestions`, a fixed list:
// a typed question is answered only when it is one of them, word for word once case, punctuation and spacing
// are set aside) and the facts for it from the last 30 days on this phone (`facts`). Apple Intelligence, when
// the person turns it on, never answers: for a question that is not on the list it may only suggest the
// closest one ("Did you mean ...?"), which the person taps to ask (`sorted(of:)` reads its reply). The answer is
// always the facts as written here (0.5.2). Nothing leaves the phone. It changes no score and no data.

/// What a question asks.
public enum AskTopic: String, CaseIterable, Sendable {
    /// Average sleep over a period.
    case sleep
    /// The nights after days with one Daily tag, next to the other nights.
    case tag
    /// What stands out in the person's own nights, each with one fixed tip.
    case improveSleep = "improve_sleep"
    /// Today's Readiness next to yesterday's, by its parts (`AskCompare.swift`, as the three below).
    case readiness = "readiness_since_yesterday"
    /// The last seven nights next to the same weekdays a week earlier.
    case sleepWeek = "sleep_week_before"
    /// The last seven whole days of steps next to the same weekdays a week earlier.
    case stepsWeek = "steps_week_before"
    /// The nights after days with more steps next to those after days with fewer.
    case stepsSleep = "sleep_after_steps"

    /// The four questions that put days next to days. Apple Intelligence is never asked about them, so it can't suggest one.
    public static let comparisons: [AskTopic] = [.readiness, .sleepWeek, .stepsWeek, .stepsSleep]
}

/// The nights a sleep question covers. Weeks start on Monday, and the answer always names its dates.
public enum AskPeriod: String, CaseIterable, Sendable {
    case lastNight = "last_night"
    case thisWeek = "this_week"
    case lastWeek = "last_week"
    case last7Days = "last_7_days"
    case last30Days = "last_30_days"
}

/// One question the app can answer.
public struct AskQuery: Equatable, Sendable {
    public var topic: AskTopic
    public var period: AskPeriod?
    public var tag: TagKind?

    public init(topic: AskTopic, period: AskPeriod? = nil, tag: TagKind? = nil) {
        self.topic = topic
        self.period = period
        self.tag = tag
    }

    public static func sleep(_ period: AskPeriod) -> AskQuery { AskQuery(topic: .sleep, period: period) }
    public static func tag(_ tag: TagKind) -> AskQuery { AskQuery(topic: .tag, tag: tag) }
    public static let improveSleep = AskQuery(topic: .improveSleep)

    /// The fixed label for this question ("sleep last_week", "tag alcohol", "improve_sleep").
    public var label: String {
        switch topic {
        case .sleep: return "sleep " + (period ?? .last7Days).rawValue
        case .tag: return "tag " + (tag ?? .travel).rawValue
        case .improveSleep, .readiness, .sleepWeek, .stepsWeek, .stepsSleep: return topic.rawValue
        }
    }
}

/// One night as Ask reads it: the night that ended on `day`.
public struct AskNight: Equatable, Sendable {
    public var day: String
    /// Light + deep + REM minutes.
    public var asleepMinutes: Int?
    /// Start to end of the sleep record.
    public var inBedMinutes: Int?
    /// Minute of day (0..<1440) the sleep record started and ended.
    public var bedtimeMinute: Int?
    public var wakeMinute: Int?
    public var restingHR: Double?
    /// The steps of `day` itself, once the ring has sent the whole day (`RingHistory.wholeStepDays`). Nil until then.
    public var steps: Int?
    public var readiness: AskReadiness?

    public init(day: String, asleepMinutes: Int?, inBedMinutes: Int?, bedtimeMinute: Int?, wakeMinute: Int?,
                restingHR: Double?, steps: Int? = nil, readiness: AskReadiness? = nil) {
        self.day = day
        self.asleepMinutes = asleepMinutes
        self.inBedMinutes = inBedMinutes
        self.bedtimeMinute = bedtimeMinute
        self.wakeMinute = wakeMinute
        self.restingHR = restingHR
        self.steps = steps
        self.readiness = readiness
    }
}

/// The answer's facts: a short title and the lines, each a whole sentence. Always shown as they are: the
/// model never writes any of the answer (0.5.2).
public struct AskFacts: Equatable, Sendable {
    public var title: String
    public var lines: [String]
    /// The figures behind the lines, a line each, for "Show the numbers". Empty when the lines have them all.
    public var numbers: [String]

    public init(title: String, lines: [String], numbers: [String] = []) {
        self.title = title
        self.lines = lines
        self.numbers = numbers
    }

    public var plain: String { lines.joined(separator: " ") }
}

public enum AskRaavu {
    // MARK: the ready questions

    /// The questions on the screen, in order: the four that compare days (issue 151), then the owner's first four
    /// (2026-12-16).
    public static let readyQuestions: [(question: String, query: AskQuery)] = [
        ("How has my Readiness changed since yesterday?", AskQuery(topic: .readiness)),
        ("Did I sleep longer than the week before?", AskQuery(topic: .sleepWeek)),
        ("Did I walk more than the week before?", AskQuery(topic: .stepsWeek)),
        ("Did I sleep longer after days with more steps?", AskQuery(topic: .stepsSleep)),
        ("How was my sleep last week?", .sleep(.lastWeek)),
        ("Does travel change my sleep?", .tag(.travel)),
        ("Does alcohol change my sleep?", .tag(.alcohol)),
        ("How can I sleep better?", .improveSleep),
    ]

    // MARK: the nights

    /// Nights shorter or longer than this are left out, as Daily tags and Sleep debt leave them out.
    public static let nightMinutes = TagComparison.nightMinutes
    /// Days the answers look back over, today included.
    public static let windowDays = TagComparison.windowDays

    /// The nights every answer may use: a night with more time asleep than in bed is damaged (the ring's
    /// stages can add up to more than its length; the store keeps such nights up to twice their length plus
    /// an hour) and is left out of every answer, the sleep figures, the Daily tag comparisons and the ideas
    /// alike, so none reads "9 h asleep out of 6 h in bed" or rests on such nights (finding 4 in
    /// docs/CHAOS.md). A night with time in bed but no time asleep is kept: the tag comparisons use its
    /// time in bed.
    static func consistent(_ nights: [AskNight]) -> [AskNight] {
        nights.filter { n in
            guard let a = n.asleepMinutes, let b = n.inBedMinutes else { return true }
            return a <= b
        }
    }

    /// The usable nights of the last `windowDays` days up to `today` (the one ending today only once last
    /// night is in), by day number: some time asleep, no more of it than time in bed, and a usual length.
    static func usable(_ nights: [AskNight], today: String, lastNightIn: Bool) -> [Int: AskNight] {
        guard let t = IsoDay.days(today) else { return [:] }
        let window = (t - windowDays + 1)...(lastNightIn ? t : t - 1)
        var out: [Int: AskNight] = [:]
        for n in nights {
            // `a <= b` again here, for callers that skip `consistent` (finding 4 in docs/CHAOS.md).
            guard let d = IsoDay.days(n.day), window.contains(d), let a = n.asleepMinutes, a > 0,
                  let b = n.inBedMinutes, nightMinutes.contains(b), a <= b else { continue }
            out[d] = n
        }
        return out
    }

    /// Said when last night belongs in the period asked about but has not reached this iPhone yet.
    public static let pendingLine = "Last night isn't counted yet: Raavu waits for the morning's full sync before "
        + "using it."

    /// The day numbers a period covers, and its name with dates. Every period but last week ends with last night,
    /// synced or not, so the dates are the same before and after the morning sync; before it, the answer says last
    /// night isn't counted yet (`pendingLine`).
    static func range(_ period: AskPeriod, today: String, lastNightIn: Bool,
                      locale: Locale) -> (days: ClosedRange<Int>, name: String)? {
        guard let t = IsoDay.days(today) else { return nil }
        let last = t
        let monday = t - IsoDay.weekday(days: t)
        func span(_ a: Int, _ b: Int) -> String {
            guard let x = IsoDay.iso(a), let y = IsoDay.iso(b) else { return "" }
            return DashboardWording.longDay(x, locale: locale) + " to " + DashboardWording.longDay(y, locale: locale)
        }
        switch period {
        case .lastNight:
            guard let x = IsoDay.iso(t) else { return nil }
            return (t...t, "Last night (ending " + DashboardWording.longDay(x, locale: locale) + ")")
        case .thisWeek:
            return (monday...max(monday, last), "This week (" + span(monday, max(monday, last)) + ")")
        case .lastWeek:
            return ((monday - 7)...(monday - 1), "Last week (" + span(monday - 7, monday - 1) + ")")
        case .last7Days:
            return ((last - 6)...last, "The last 7 nights (" + span(last - 6, last) + ")")
        case .last30Days:
            return ((t - windowDays + 1)...last, "The last 30 days (" + span(t - windowDays + 1, last) + ")")
        }
    }

    /// The mean of minutes of day on the 24-hour clock face, so times on both sides of any hour average to
    /// that hour: 23:30 and 00:30 to 00:00, and 11:50 and 12:10 to 12:00 (Codex: the old way, which moved only
    /// times before noon past midnight, gave 00:00 for the second pair). Nil for none, or when the times are
    /// spread so evenly round the clock that no average means anything.
    static func meanClock(_ minutes: [Int]) -> Int? {
        guard !minutes.isEmpty else { return nil }
        let angles = minutes.map { Double($0) / 1440 * 2 * Double.pi }
        let s = angles.map(sin).reduce(0, +) / Double(angles.count)
        let c = angles.map(cos).reduce(0, +) / Double(angles.count)
        // Times right at the limit have an average, whichever way the last digit of the sum falls.
        guard (s * s + c * c).squareRoot() >= 0.3 - DayTypeCheck.hair else { return nil }
        let m = Int((atan2(s, c) / (2 * Double.pi) * 1440).rounded())
        return ((m % 1440) + 1440) % 1440
    }

    /// How far each time sits from `center` on the clock face, in minutes, -720 to 719 (a 23:50 is -10 from
    /// 00:00, an 00:10 is +10).
    static func offsets(_ minutes: [Int], from center: Int) -> [Int] {
        minutes.map { (($0 - center) % 1440 + 1440 + 720) % 1440 - 720 }
    }

    /// The sample standard deviation of times around their own clock-face average (`meanClock`), in whole
    /// minutes, so 11:50 and 12:10 are 10 minutes either side of 12:00 and 23:50 and 00:10 either side of 00:00
    /// (Codex: the old way moved only times before noon to the next day). Nil when the times have no average.
    static func clockSpread(_ minutes: [Int]) -> Int? {
        guard let c = meanClock(minutes) else { return nil }
        let d = offsets(minutes, from: c).map(Double.init)
        return WeekReview.wholeNumber(WeekReview.sampleSD(d).rounded())
    }

    static func clock(_ minute: Int) -> String {
        ClockText.minute(minute)
    }

    static func average(_ values: [Int]) -> Int {
        WeekReview.wholeNumber(WeekReview.mean(values.map(Double.init)).rounded())
    }

    // MARK: facts

    /// The facts that answer `query` from `nights` (the trend days) and `tags`.
    public static func facts(for query: AskQuery, nights: [AskNight], tags: DayTagLog, today: String,
                             lastNightIn: Bool, locale: Locale = .current) -> AskFacts {
        // The comparisons get every day: a damaged night leaves `usable`, and its day keeps its steps and Readiness.
        switch query.topic {
        case .readiness: return readinessFacts(nights: nights, today: today, lastNightIn: lastNightIn, locale: locale)
        case .sleepWeek: return sleepWeekFacts(nights: nights, today: today, lastNightIn: lastNightIn, locale: locale)
        case .stepsWeek: return stepsWeekFacts(nights: nights, today: today, locale: locale)
        case .stepsSleep: return stepsSleepFacts(nights: nights, today: today, lastNightIn: lastNightIn, locale: locale)
        case .sleep, .tag, .improveSleep: break
        }
        let nights = consistent(nights)
        switch query.topic {
        case .sleep:
            return sleepFacts(query.period ?? .last7Days, nights: nights, today: today, lastNightIn: lastNightIn,
                              locale: locale)
        case .tag:
            return tagFacts(query.tag ?? .travel, nights: nights, tags: tags, today: today, lastNightIn: lastNightIn)
        case .improveSleep:
            return improveFacts(nights: nights, tags: tags, today: today, lastNightIn: lastNightIn)
        case .readiness, .sleepWeek, .stepsWeek, .stepsSleep:
            return AskFacts(title: "Ask Raavu", lines: [])   // answered above
        }
    }

    static func sleepFacts(_ period: AskPeriod, nights: [AskNight], today: String, lastNightIn: Bool,
                           locale: Locale) -> AskFacts {
        let title = "Your sleep"
        let all = usable(nights, today: today, lastNightIn: lastNightIn)
        guard let r = range(period, today: today, lastNightIn: lastNightIn, locale: locale) else {
            return AskFacts(title: title, lines: ["There are no nights recorded on this iPhone yet."])
        }
        let these = all.filter { r.days.contains($0.key) }.sorted { $0.key < $1.key }.map(\.value)
        // Last night belongs in this period but has not reached this iPhone yet: say so, rather than "no nights"
        // (Codex: before the morning sync, last night and Monday's "this week" read as if nothing was recorded).
        // Every period but last week ends with last night.
        let pending = !lastNightIn && period != .lastWeek
        guard !these.isEmpty else {
            guard pending else { return AskFacts(title: title, lines: ["\(r.name): there are no nights to count."]) }
            // A period of more than last night says that it has no earlier nights either (#183). "To count", because
            // a night can be recorded and still be left out: a nap, or one with damaged times.
            let earlier = r.days.count > 1 ? "there are no earlier nights to count. " : ""
            return AskFacts(title: title, lines: ["\(r.name): " + earlier + pendingLine])
        }
        let asleep = average(these.compactMap(\.asleepMinutes))
        let inBed = average(these.compactMap(\.inBedMinutes))
        var lines: [String] = []
        let count = these.count == 1 ? "1 night counted" : "\(these.count) nights counted"
        lines.append("\(r.name): \(count)." + (pending ? " " + pendingLine : ""))
        lines.append((these.count == 1 ? "Time asleep: " : "Average time asleep: ")
                     + DashboardWording.shortDuration(asleep) + ", out of "
                     + DashboardWording.shortDuration(inBed) + " in bed.")
        // Bedtime and wake-up each on their own, so one spread too widely to average never hides the other
        // (Codex).
        let one = these.count == 1
        let beds = these.compactMap(\.bedtimeMinute), wakes = these.compactMap(\.wakeMinute)
        if let bed = meanClock(beds) {
            lines.append((one ? "Bedtime " : "Average bedtime ") + clock(bed) + ".")
        } else if !beds.isEmpty {
            lines.append("Bedtimes were spread too widely around the clock to give an average.")
        }
        if let wake = meanClock(wakes) {
            lines.append((one ? "Wake-up " : "Average wake-up ") + clock(wake) + ".")
        } else if !wakes.isEmpty {
            lines.append("Wake-ups were spread too widely around the clock to give an average.")
        }
        // The usual: every other usable night of the last 30 days.
        let others = all.filter { !r.days.contains($0.key) }.map(\.value)
        if period != .last30Days, others.count >= 7 {
            let usual = average(others.compactMap(\.asleepMinutes))
            let gap = asleep - usual
            let line = "Your usual over your other \(others.count) nights of the last 30 days: "
                + DashboardWording.shortDuration(usual) + " asleep"
            if abs(gap) < 10 {
                lines.append(line + ", so about the same.")
            } else {
                lines.append(line + ", so " + DashboardWording.shortDuration(abs(gap))
                             + (gap > 0 ? " more" : " less") + " sleep than usual.")
            }
        }
        return AskFacts(title: title, lines: lines)
    }

    static func tagFacts(_ tag: TagKind, nights: [AskNight], tags: DayTagLog, today: String,
                         lastNightIn: Bool) -> AskFacts {
        let title = tag.label + " and your nights"
        let tagNights = nights.map { TagComparison.Night(day: $0.day, inBedMinutes: $0.inBedMinutes,
                                                         restingHR: $0.restingHR) }
        let rows = TagComparison.rows(log: tags, nights: tagNights, today: today, lastNightIn: lastNightIn)
        if let row = rows.first(where: { $0.tag == tag }) {
            var lines = ["Comparing the nights after days you tagged \(tag.label) with your other tagged days, "
                         + "over the last \(windowDays) days."]
            lines += row.comparisons.map(TagComparison.sentence)
            lines.append(TagComparison.footer)
            return AskFacts(title: title, lines: lines)
        }
        let progress = TagComparison.progress(log: tags.offering(tag), nights: tagNights, today: today, lastNightIn: lastNightIn)
        let tappedDays = TagComparison.progress(log: tags, nights: tagNights, today: today, lastNightIn: lastNightIn).days
        let have = progress.tags.first(where: { $0.0 == tag })?.1 ?? 0
        let other = progress.days - have
        var lines: [String] = []
        // Days the tag was tapped in the period, whether or not a usable night follows: "not tagged" is said
        // only when there are none. Tapped days whose nights are missing or left out (a damaged night,
        // finding 4) get their own sentence (Codex's review).
        let tapped = IsoDay.days(today).map { t in
            ((t - windowDays)...t).filter { IsoDay.iso($0).map { tags.tags(on: $0).contains(tag) } ?? false }.count
        } ?? 0
        lines.append(have == 0 && tapped == 0
                     ? "You have not tagged \(tag.label) on any day of the last \(windowDays) days yet."
                     : have == 0
                     ? "No \(tag.label) days have a usable night afterward in the last \(windowDays) days."
                     : "You have tagged \(tag.label) on \(have) \(have == 1 ? "day" : "days") with a night after "
                        + "it in the last \(windowDays) days.")
        lines.append("A comparison starts once \(tag.label) has \(TagComparison.minTagged) such days and there are "
                     + "\(TagComparison.minOther) other days with a tap; there \(other == 1 ? "is" : "are") \(other) now."
                     + (tappedDays == progress.days ? "" : " " + TagComparison.laterNote(tag)))
        lines.append("Tap Daily tags on Today each evening, including Nothing to tag, and this answer fills in.")
        return AskFacts(title: title, lines: lines)
    }

    /// The tags that may line up with shorter nights, checked for "How can I sleep better?".
    static let eveningTags: [TagKind] = [.lateCaffeine, .alcohol, .lateMeal, .lateScreen, .highStress]

    /// The most lines an answer with ideas has.
    static let improveLines = 6

    /// What stands out in the person's own nights, each finding with its one fixed tip, in a fixed order. A
    /// finding that no longer fits in `improveLines` is left out together with its tip (#183: a plain cut at six
    /// lines once kept the weekend finding and dropped its tip).
    static func improveFacts(nights: [AskNight], tags: DayTagLog, today: String, lastNightIn: Bool) -> AskFacts {
        let title = "Ideas from your own nights"
        let all = usable(nights, today: today, lastNightIn: lastNightIn).sorted { $0.key < $1.key }
        guard all.count >= 7 else {
            return AskFacts(title: title, lines: [
                "\(all.count) \(all.count == 1 ? "night" : "nights") in the last \(windowDays) days "
                    + "\(all.count == 1 ? "counts" : "count") for this. Ideas start once there are 7.",
                AskTips.steady,
            ])
        }
        var lines: [String] = []
        func add(_ finding: String...) {
            if lines.count + finding.count <= improveLines { lines += finding }
        }
        let asleep = all.compactMap(\.value.asleepMinutes)
        let short = asleep.filter { $0 < 420 }.count
        let avg = average(asleep)
        // 1. Bedtimes that move around.
        let beds = all.compactMap(\.value.bedtimeMinute)
        // The spread, the earliest and the latest all around the same clock-face average. Bedtimes count as
        // regular only when there are 7 or more and their spread is measured under 45 minutes; with no average
        // (spread right round the clock) they are said to be too spread out to measure (Codex).
        let bedsRegular = beds.count >= 7 && (clockSpread(beds).map { $0 < 45 } ?? false)
        if beds.count >= 7, meanClock(beds) == nil {
            add("Your bedtimes over \(beds.count) nights were spread too widely around the clock to say "
                + "how regular they are.")
        }
        if beds.count >= 7, let center = meanClock(beds), let spread = clockSpread(beds), spread >= 45,
           let lo = offsets(beds, from: center).min(), let hi = offsets(beds, from: center).max() {
            let earliest = ((center + lo) % 1440 + 1440) % 1440, latest = ((center + hi) % 1440 + 1440) % 1440
            add("Your bedtime moves around: it ranged from \(clock(earliest)) to "
                + "\(clock(latest)) over \(beds.count) nights, about \(spread) minutes either side "
                + "of your average.", AskTips.regularBedtime)
        }
        // 2. Short nights.
        if short * 3 >= asleep.count {
            add("\(short) of your \(asleep.count) nights had under 7\(Wording.unitGap)h asleep; your average was "
                + DashboardWording.shortDuration(avg) + ".", AskTips.earlierBedtime)
        }
        // 3. An evening tag that lines up with shorter time in bed.
        let tagNights = nights.map { TagComparison.Night(day: $0.day, inBedMinutes: $0.inBedMinutes,
                                                         restingHR: $0.restingHR) }
        let rows = TagComparison.rows(log: tags, nights: tagNights, today: today, lastNightIn: lastNightIn)
        if let hit = eveningTags.lazy.compactMap({ tag -> (TagKind, TagComparison.Comparison)? in
            guard let c = rows.first(where: { $0.tag == tag })?.comparisons.first(where: { $0.measure == .inBed }),
                  c.direction == .lower else { return nil }
            return (tag, c)
        }).first {
            add("After days you tagged \(hit.0.label), time in bed was "
                + DashboardWording.shortDuration(hit.1.tagged) + ", against "
                + DashboardWording.shortDuration(hit.1.other) + " on your other tagged days." + (hit.1.dayType?.basis.map { " " + $0 } ?? ""), AskTips.tagWeek(hit.0))
        }
        // 4. Weekend wake-ups much later than weekdays.
        let weekday = all.filter { IsoDay.weekday(days: $0.key) < 5 }.compactMap(\.value.wakeMinute)
        let weekend = all.filter { IsoDay.weekday(days: $0.key) >= 5 }.compactMap(\.value.wakeMinute)
        if weekday.count >= 4, weekend.count >= 2,
           let a = meanClock(weekday), let b = meanClock(weekend) {
            let shift = ((b - a) + 1440) % 1440
            if shift >= 60, shift < 720 {
                add("On weekends you woke at \(clock(b)) on average, against \(clock(a)) on weekdays.",
                    AskTips.weekendWake)
            }
        }
        if lines.isEmpty {
            lines.append("Your \(all.count) usable nights in the last \(windowDays) days look steady: an average of "
                         + DashboardWording.shortDuration(avg) + " asleep"
                         + (bedsRegular ? ", with regular bedtimes." : "."))
            lines.append(AskTips.steady)
        }
        return AskFacts(title: title, lines: lines)
    }

    // MARK: reading the model's reply (a suggestion only, see AskQuestions)

    /// What the model's sorting reply says: one of the labels, a plain "none" (the question is not one Ask
    /// answers), or something that is neither.
    public enum Sorted: Equatable, Sendable {
        case query(AskQuery)
        case declined
        case unreadable
    }

    /// Reads the model's reply. "none" is a refusal and stays one, whatever follows it ("none!", "none\r\n",
    /// "none, it's about steps"): no suggestion is shown. Otherwise only a reply that is
    /// exactly one label is read ("sleep last_week", "`tag alcohol`.", "cold_shower"); a label with a period or
    /// tag that does not exist ("sleep next_year", "tag pizza"), two labels ("sleep last_week or last_night")
    /// or any extra words are unreadable, not a guess at the nearest label.
    public static func sorted(of reply: String) -> Sorted {
        let words = reply.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).map(String.init)
        guard let first = words.first else { return .unreadable }
        if first == "none" { return .declined }
        switch (first, words.count) {
        case ("sleep", 1):
            return .unreadable   // no period: not a label, and no period is made up for it (Codex)
        case ("sleep", 2):
            return AskPeriod(rawValue: words[1]).map { .query(.sleep($0)) } ?? .unreadable
        case ("tag", 2):
            return TagKind(rawValue: words[1]).map { .query(.tag($0)) } ?? .unreadable
        case ("improve_sleep", 1):
            return .query(.improveSleep)
        case (_, 1):
            // A label without its first word ("cold_shower", "last_week"), as the model sometimes replies.
            if let t = TagKind(rawValue: first) { return .query(.tag(t)) }
            if let p = AskPeriod(rawValue: first) { return .query(.sleep(p)) }
            return .unreadable
        default:
            return .unreadable
        }
    }

    /// Reads the model's reply as a label ("sleep last_week", "tag alcohol", "improve_sleep"), or nil for
    /// "none" and anything else.
    public static func label(of reply: String) -> AskQuery? {
        if case .query(let q) = sorted(of: reply) { return q }
        return nil
    }

    // MARK: the model's one job

    /// Instructions for sorting a typed question. No example facts (the morning note's first trial showed the
    /// model copies them), and no health topic is named. Each line ends with its label: when the label came first, the
    /// model often copied the whole line, and the wrong one (#183). Tried on a Mac against four other wordings, before
    /// 0.7.1 added four tags; those are not in it, so they have only the fixed questions.
    public static let sortInstructions = "You sort one question about a person's own sleep tracker into exactly one "
        + "label. Reply with the label and nothing else. If the question is not clearly about one of these, reply "
        + "none.\n\n"
        + "how they slept last night = sleep last_night\n"
        + "their sleep so far this week = sleep this_week\n"
        + "their sleep during the previous week = sleep last_week\n"
        + "their sleep recently or over the past few days = sleep last_7_days\n"
        + "their sleep over the past month = sleep last_30_days\n"
        + "whether eating late lines up with their nights = tag late_meal\n"
        + "whether coffee or tea later in the day lines up with their nights = tag late_caffeine\n"
        + "whether drinks such as wine or beer line up with their nights = tag alcohol\n"
        + "whether exercise or the gym lines up with their nights = tag workout\n"
        + "whether a morning walk lines up with their nights = tag morning_walk\n"
        + "whether magnesium lines up with their nights = tag magnesium\n"
        + "whether a cold shower lines up with their nights = tag cold_shower\n"
        + "whether trips or flights line up with their nights = tag travel\n"
        + "whether busy or stressful days line up with their nights = tag high_stress\n"
        + "whether rest days line up with their nights = tag rest_day\n"
        + "whether screens late in the evening line up with their nights = tag late_screen\n"
        + "how they could sleep better = improve_sleep\n"
        + "anything else = none\n"

    // MARK: sample mode

    /// What Ask answers from. With `sample` off (always, in a Release build, where the switch does not
    /// exist): exactly the nights, tags and last-night state the phone gave, however few. With it on: the
    /// made-up `sampleNights` and `sampleTags`, with last night counted. Nothing is mixed.
    public struct Inputs: Equatable, Sendable {
        public var nights: [AskNight]
        public var tags: DayTagLog
        public var lastNightIn: Bool
    }

    public static func inputs(sample: Bool, today: String, nights: [AskNight], tags: DayTagLog,
                              lastNightIn: Bool) -> Inputs {
        guard sample else { return Inputs(nights: nights, tags: tags, lastNightIn: lastNightIn) }
        return Inputs(nights: sampleNights(today: today), tags: sampleTags(days: sampleDays(today: today)),
                      lastNightIn: true)
    }

    /// Made-up Daily tags for sample mode, so the tag questions have something to compare: Alcohol on
    /// every third day, Travel on every fourth from the second, Nothing to tag on the rest. Never saved.
    public static func sampleTags(days: [String]) -> DayTagLog {
        var log = DayTagLog()
        for (i, day) in days.sorted().enumerated() {
            if i % 3 == 0 { log.toggle(.alcohol, on: day) }
            if i % 4 == 1 { log.toggle(.travel, on: day) }
            if !log.hasEntry(day) { log.toggleNothing(on: day) }
        }
        return log
    }

    /// Made-up nights for "Try with sample nights", for showing Ask on a phone without real history: the 30
    /// nights up to `today`, steady with small day-to-day changes, later on weekends, shorter after the
    /// days `sampleTags` marks Alcohol and later after the days it marks Travel. Never saved.
    /// The days `sampleNights` and its tags cover: the 30 nights up to `today` and the day before the first.
    public static func sampleDays(today: String) -> [String] {
        guard let t = IsoDay.days(today) else { return [] }
        return ((t - windowDays)...t).compactMap(IsoDay.iso)
    }

    public static func sampleNights(today: String) -> [AskNight] {
        guard let t = IsoDay.days(today) else { return [] }
        let days = (t - windowDays)...t
        let tags = sampleTags(days: sampleDays(today: today))
        return days.dropFirst().compactMap { d -> AskNight? in
            guard let iso = IsoDay.iso(d), let before = IsoDay.iso(d - 1) else { return nil }
            let k = d - days.lowerBound
            var asleep = 425 + (k * 37 % 41) - 20
            var bed = 23 * 60 + 5 + (k * 53 % 31) - 15
            var restingHR = 57.0 + Double(k * 7 % 5) - 2
            let dayBefore = tags.tags(on: before)
            if dayBefore.contains(.alcohol) { asleep -= 55; restingHR += 5 }
            if dayBefore.contains(.travel) { bed += 75; asleep -= 60 }
            var wakeShift = 0
            if IsoDay.weekday(days: d) >= 5 { wakeShift = 75; asleep += 30 }
            let inBed = asleep + 45 + wakeShift / 3
            let wake = (bed + inBed) % 1440
            let hrv = 70 + k * 11 % 31
            let parts = [(name: "resting_hr", value: 95 - Int(restingHR - 55) * 5), (name: "hrv", value: hrv),
                         (name: "sleep", value: min(100, asleep / 5))]
            let score = parts.map(\.value).reduce(0, +) / parts.count
            return AskNight(day: iso, asleepMinutes: asleep, inBedMinutes: inBed, bedtimeMinute: bed % 1440,
                            wakeMinute: wake, restingHR: restingHR,
                            steps: d == t ? nil : 6_200 + k * 1_700 % 5_300,
                            readiness: ScorePoints.compute(score: score, parts: parts).map {
                                AskReadiness(points: $0, basis: ScoreBasis(parts: Set(parts.map(\.name))))
                            })
        }
    }
}

/// The fixed tips "How can I sleep better?" may give, each checked against the wellness wording rules
/// (docs/PROMISES.md#wording). They are shown as written; the model never words them (0.5.2).
public enum AskTips {
    public static let regularBedtime = "Idea: pick one bedtime and keep within about 30 minutes of it for a "
        + "week, weekends included, then ask again to compare."
    public static let earlierBedtime = "Idea: start winding down 30 minutes earlier for a week, and see whether "
        + "your time asleep goes up."
    public static let weekendWake = "Idea: keep weekend wake-ups within an hour of your weekday ones, so "
        + "Monday nights come easier."
    public static let steady = "Idea: keep your current routine, and tap Daily tags each evening so later "
        + "answers can show what lines up with your better nights."

    public static func tagWeek(_ tag: TagKind) -> String {
        "Idea: try a week with fewer \(tag.label.lowercased()) days, keep tagging, and compare your nights after."
    }
}

/// Which Ask request may still show its answer. Each question starts a new request; switching to or from
/// sample nights, or Apple Intelligence on or off, ends the running one, so an answer worked out from the
/// other nights can never land on screen after the switch.
public struct AskRequests: Equatable, Sendable {
    public private(set) var current = 0
    public init() {}
    /// A new request; the one before it can no longer show its answer.
    public mutating func start() -> Int {
        current += 1
        return current
    }
    /// Ends the running request without starting another.
    public mutating func invalidate() { current += 1 }
    public func isCurrent(_ id: Int) -> Bool { id == current }
}
