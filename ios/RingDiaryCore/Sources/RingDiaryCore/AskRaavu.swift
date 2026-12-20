import Foundation

// AskRaavu: "Ask Raavu", questions about your own nights. The person taps a ready question or types one.
// Everything that decides the answer is here, in plain Swift: which question it is (`AskQuery`, `understand`)
// and the facts for it from the last 30 days on this phone (`facts`). Apple Intelligence, when the person turns it
// on, has one job: it sorts a typed question into one of the fixed labels (`sorted(of:)` reads its reply). It
// writes nothing the screen shows (0.5.2): the answer is always the facts as written here. Without it, or when
// it fails or replies with no label, typed questions go through `match` (fixed keywords). A question about
// something Ask has no numbers for, a time to come, what to take, or a period it doesn't have is declined on
// every route (`outsideAsk`). Nothing leaves the phone. It changes no score and no data.

/// What a question asks.
public enum AskTopic: String, CaseIterable, Sendable {
    /// Average sleep over a period.
    case sleep
    /// The nights after days with one Daily tag, next to the other nights.
    case tag
    /// What stands out in the person's own nights, each with one fixed tip.
    case improveSleep = "improve_sleep"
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
        case .improveSleep: return topic.rawValue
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

    public init(day: String, asleepMinutes: Int?, inBedMinutes: Int?, bedtimeMinute: Int?, wakeMinute: Int?,
                restingHR: Double?) {
        self.day = day
        self.asleepMinutes = asleepMinutes
        self.inBedMinutes = inBedMinutes
        self.bedtimeMinute = bedtimeMinute
        self.wakeMinute = wakeMinute
        self.restingHR = restingHR
    }
}

/// The answer's facts: a short title and the lines, each a whole sentence. Always shown as they are: the
/// model never writes any of the answer (0.5.2).
public struct AskFacts: Equatable, Sendable {
    public var title: String
    public var lines: [String]

    public init(title: String, lines: [String]) {
        self.title = title
        self.lines = lines
    }

    public var plain: String { lines.joined(separator: " ") }
}

public enum AskRaavu {
    // MARK: the ready questions

    /// The questions on the screen, in order: the owner's first four (2026-12-16).
    public static let readyQuestions: [(question: String, query: AskQuery)] = [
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

    /// The day numbers a period covers, and its name with dates.
    static func range(_ period: AskPeriod, today: String, lastNightIn: Bool,
                      locale: Locale) -> (days: ClosedRange<Int>, name: String)? {
        guard let t = IsoDay.days(today) else { return nil }
        let last = lastNightIn ? t : t - 1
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

    /// The mean of minutes of day around midnight: an evening 23:30 and a 00:30 average to 00:00, not noon.
    /// Minutes before noon count as the next day. Nil for none.
    static func meanClock(_ minutes: [Int]) -> Int? {
        guard !minutes.isEmpty else { return nil }
        let shifted = minutes.map { Double($0 < 720 ? $0 + 1440 : $0) }
        let m = Int(WeekReview.mean(shifted).rounded())
        return ((m % 1440) + 1440) % 1440
    }

    /// The sample standard deviation of bedtimes around midnight, in whole minutes.
    static func clockSpread(_ minutes: [Int]) -> Int {
        let shifted = minutes.map { Double($0 < 720 ? $0 + 1440 : $0) }
        return WeekReview.wholeNumber(WeekReview.sampleSD(shifted).rounded())
    }

    static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    static func average(_ values: [Int]) -> Int {
        WeekReview.wholeNumber(WeekReview.mean(values.map(Double.init)).rounded())
    }

    // MARK: facts

    /// The facts that answer `query` from `nights` (the trend days) and `tags`.
    public static func facts(for query: AskQuery, nights: [AskNight], tags: DayTagLog, today: String,
                             lastNightIn: Bool, locale: Locale = .current) -> AskFacts {
        let nights = consistent(nights)
        switch query.topic {
        case .sleep:
            return sleepFacts(query.period ?? .last7Days, nights: nights, today: today, lastNightIn: lastNightIn,
                              locale: locale)
        case .tag:
            return tagFacts(query.tag ?? .travel, nights: nights, tags: tags, today: today, lastNightIn: lastNightIn)
        case .improveSleep:
            return improveFacts(nights: nights, tags: tags, today: today, lastNightIn: lastNightIn)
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
        guard !these.isEmpty else {
            return AskFacts(title: title, lines: ["\(r.name): no nights were recorded."])
        }
        let asleep = average(these.compactMap(\.asleepMinutes))
        let inBed = average(these.compactMap(\.inBedMinutes))
        var lines: [String] = []
        let count = these.count == 1 ? "1 night recorded" : "\(these.count) nights recorded"
        lines.append("\(r.name): \(count).")
        lines.append((these.count == 1 ? "Time asleep: " : "Average time asleep: ")
                     + DashboardWording.shortDuration(asleep) + ", out of "
                     + DashboardWording.shortDuration(inBed) + " in bed.")
        if let bed = meanClock(these.compactMap(\.bedtimeMinute)),
           let wake = meanClock(these.compactMap(\.wakeMinute)) {
            lines.append((these.count == 1 ? "Bedtime " : "Average bedtime ") + clock(bed)
                         + (these.count == 1 ? ", wake-up " : ", average wake-up ") + clock(wake) + ".")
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
        let progress = TagComparison.progress(log: tags, nights: tagNights, today: today, lastNightIn: lastNightIn)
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
                     + "\(TagComparison.minOther) other days with a tap; there \(other == 1 ? "is" : "are") \(other) now.")
        lines.append("Tap Daily tags on Today each evening, including Nothing to tag, and this answer fills in.")
        return AskFacts(title: title, lines: lines)
    }

    /// The tags that may line up with shorter nights, checked for "How can I sleep better?".
    static let eveningTags: [TagKind] = [.lateCaffeine, .alcohol, .lateMeal, .lateScreen, .highStress]

    /// Up to three findings from the person's own nights, each with one fixed tip, the largest first.
    static func improveFacts(nights: [AskNight], tags: DayTagLog, today: String, lastNightIn: Bool) -> AskFacts {
        let title = "Ideas from your own nights"
        let all = usable(nights, today: today, lastNightIn: lastNightIn).sorted { $0.key < $1.key }
        guard all.count >= 7 else {
            return AskFacts(title: title, lines: [
                "There \(all.count == 1 ? "is" : "are") \(all.count) recorded \(all.count == 1 ? "night" : "nights") "
                    + "in the last \(windowDays) days. Ideas start once there are 7.",
                AskTips.steady,
            ])
        }
        var lines: [String] = []
        let asleep = all.compactMap(\.value.asleepMinutes)
        let short = asleep.filter { $0 < 420 }.count
        let avg = average(asleep)
        // 1. Bedtimes that move around.
        let beds = all.compactMap(\.value.bedtimeMinute)
        let spread = beds.count >= 7 ? clockSpread(beds) : 0
        if spread >= 45, let earliest = beds.map({ $0 < 720 ? $0 + 1440 : $0 }).min(),
           let latest = beds.map({ $0 < 720 ? $0 + 1440 : $0 }).max() {
            lines.append("Your bedtime moves around: it ranged from \(clock(earliest % 1440)) to "
                         + "\(clock(latest % 1440)) over \(beds.count) nights, about \(spread) minutes either side "
                         + "of your average.")
            lines.append(AskTips.regularBedtime)
        }
        // 2. Short nights.
        if short * 3 >= asleep.count {
            lines.append("\(short) of your \(asleep.count) nights had under 7\(Wording.unitGap)h asleep; your average was "
                         + DashboardWording.shortDuration(avg) + ".")
            lines.append(AskTips.earlierBedtime)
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
            lines.append("After days you tagged \(hit.0.label), time in bed was "
                         + DashboardWording.shortDuration(hit.1.tagged) + ", against "
                         + DashboardWording.shortDuration(hit.1.other) + " on your other tagged days.")
            lines.append(AskTips.tagWeek(hit.0))
        }
        // 4. Weekend wake-ups much later than weekdays.
        let weekday = all.filter { IsoDay.weekday(days: $0.key) < 5 }.compactMap(\.value.wakeMinute)
        let weekend = all.filter { IsoDay.weekday(days: $0.key) >= 5 }.compactMap(\.value.wakeMinute)
        if lines.count < 6, weekday.count >= 4, weekend.count >= 2,
           let a = meanClock(weekday), let b = meanClock(weekend) {
            let shift = ((b - a) + 1440) % 1440
            if shift >= 60, shift < 720 {
                lines.append("On weekends you woke at \(clock(b)) on average, against \(clock(a)) on weekdays.")
                lines.append(AskTips.weekendWake)
            }
        }
        if lines.isEmpty {
            lines.append("Your \(all.count) usable nights in the last \(windowDays) days look steady: an average of "
                         + DashboardWording.shortDuration(avg) + " asleep, with regular bedtimes.")
            lines.append(AskTips.steady)
        }
        return AskFacts(title: title, lines: Array(lines.prefix(6)))
    }

    // MARK: understanding a typed question

    /// What the model's sorting reply says: one of the labels, a plain "none" (the question is not one Ask
    /// answers), or something that is neither.
    public enum Sorted: Equatable, Sendable {
        case query(AskQuery)
        case declined
        case unreadable
    }

    /// Reads the model's reply. "none" is a refusal and stays one, whatever follows it ("none!", "none\r\n",
    /// "none, it's about steps"): it is never retried through the keywords. Otherwise only a reply that is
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
            return .query(.sleep(.last7Days))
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

    /// The question Ask answers for a typed text, or nil to say it can't answer that yet. A text about
    /// something Ask has no numbers for is declined whatever the model said. The model's "none" is declined
    /// too. Only when the model is off, failed, or replied something unreadable do the fixed keywords decide.
    public static func understand(_ text: String, model: Sorted?) -> AskQuery? {
        if outsideAsk(text) { return nil }
        let found: AskQuery?
        switch model {
        case .query(let q): found = q
        case .declined: found = nil
        case .unreadable, nil: found = match(text)
        }
        guard let found, fits(found, text) else { return nil }
        return found
    }

    /// What a typed text names: the Daily tags, the periods, and whether it asks for ways to sleep better.
    struct Signature: Equatable {
        var tags: Set<TagKind> = []
        var periods: Set<AskPeriod> = []
        var advice = false
        var sleepWord = false
    }

    /// The phrases that name each period. "past week", "past few days" and "lately" are the last 7 days.
    static let periodPhrases: [(AskPeriod, [String])] = [
        (.lastNight, ["last night", "yesterday"]),
        (.thisWeek, ["this week"]),
        (.lastWeek, ["last week", "previous week", "week before"]),
        (.last7Days, [" 7 day", " 7 night", "seven day", "seven night", "past week", "past few days", "lately",
                      "last few days", "recent days", "recently"]),
        (.last30Days, ["month", " 30 day", " 30 night", "thirty day", "thirty night"]),
    ]

    static func signature(_ text: String) -> Signature {
        // An energy drink is caffeine, not alcohol.
        let t = padded(text).replacingOccurrences(of: " energy drinks ", with: " caffeine ")
            .replacingOccurrences(of: " energy drink ", with: " caffeine ")
        var sig = Signature()
        for (tag, keys) in tagWords where keys.contains(where: { t.contains($0) }) { sig.tags.insert(tag) }
        for (period, keys) in periodPhrases where keys.contains(where: { t.contains($0) }) { sig.periods.insert(period) }
        // "week before last" is last week, not last week and this week.
        sig.sleepWord = ["sleep", "slept", "night", " bed", " rest "].contains(where: t.contains)
        // Advice: words that ask for it, or an opening that asks how to sleep better, more, longer or faster.
        // Asking to see history ("How can I see my sleep last week?") or a yes-or-no look back ("Do I sleep
        // better after a workout?", "Did I sleep more?") is not advice.
        let history = [" see ", " show ", " view ", " look at ", " did i ", " was my ", " were my ", " have i ",
                       " had i ", " how did i ", " how was my ", " how much i ", " how long i "]
            .contains(where: t.contains)
        let asksAdvice = ["improve", " tips ", " tip ", "advice", "help me sleep better", "help me sleep more",
                          "help me get", "fall asleep faster",
                          "should i change", "what can i change", "what can i do", "what should i do"]
            .contains(where: t.contains)
        let howTo = [" how can i ", " how do i ", " how could i ", " how to ", " what can i ", " what should i ",
                     " any way to ", " ways to "].contains(where: t.contains)
            && [" better ", " more ", " longer ", " faster ", " deeper ", " well "].contains(where: t.contains)
        sig.advice = !history && (asksAdvice || howTo)
        return sig
    }

    /// Whether a label answers what the text asks: a Daily tag's answer covers only that one tag over the last
    /// 30 days; a sleep answer covers the one period named (or none named) and no tag; ideas answer a request for
    /// advice. Anything else is declined, whichever route chose the label (Codex's reviews of 0.5.2: "How did I
    /// sleep last week after a workout?" must not show all of last week, nor a 30-day workout comparison).
    static func fits(_ q: AskQuery, _ text: String) -> Bool {
        let sig = signature(text)
        if sig.periods.count > 1 { return false }
        switch q.topic {
        case .tag:
            guard let tag = q.tag else { return false }
            return !sig.advice && (sig.tags.isEmpty || sig.tags == [tag]) && sig.periods.isSubset(of: [.last30Days])
        case .sleep:
            guard let p = q.period else { return false }
            return !sig.advice && sig.tags.isEmpty && sig.periods.isSubset(of: [p])
        case .improveSleep:
            return sig.advice
        }
    }


    /// Words for things Ask has no numbers for, or that ask what to take or use. A question with any of them
    /// is declined, even when it also says sleep ("How was my resting heart rate last week?", "How much water
    /// should I drink?").
    static let outsideWords = [
        "heart", "pulse", "bpm", "hrv", "resting", "oxygen", "spo2", "blood", "temperature", "breath",
        "steps", "step count", "calorie", "weight", "readiness", "score",
        "water", "hydrat", "juice", "milk", "soda",
        "pill", "medicine", "medication", "prescri", "drug", "supplement", "cure", "disorder",
        "doctor",
        // Stems of named conditions and sleep aids, so a question about one is declined on every route,
        // the model's included (Antigravity's review of 0.5.2). Stems, so the app's texts hold no such name.
        "insomn", "apne", "apnoe", "narcolep", "melaton", "diagno", "sympt", "snor", "restless leg",
    ]

    /// Words that ask about a time to come. Ask only has nights that already happened, so "How much sleep will I
    /// get tomorrow?" is declined, never answered with last week (Codex's review of 0.5.2). Only phrases that
    /// predict: "going to the gym" is a place, not a forecast.
    static let futureWords = ["tomorrow", "tonight", "next week", "next month", "next night", " will i ", " will my ",
                              " i ll ", " am i going to ", " is it going to ", " are my nights going to ", "predict",
                              "forecast"]

    /// Questions that ask for a count Ask doesn't have ("How many times did I wake up last night?").
    static let countWords = ["how many times", "how often", " count ", "how many nights", "how many days",
                              "how many weeks", "number of nights", "number of days", "how many of my"]

    /// Openings that ask what to do, and verbs of taking something. A question with both, the verb not looking
    /// back ("after taking", "before using", "when I take"), asks what to take or use and is declined on every
    /// route: "Should I take magnesium?", "May I use magnesium to sleep?", "Is it good to take...", "Should I
    /// drink alcohol to sleep?". "How much sleep did I get after taking magnesium?" and "Do I sleep better when I
    /// take a morning walk?" look back at a tag and are answered (Codex's reviews of 0.5.2).
    static let requestOpenings = [" should i ", " should we ", " can i ", " could i ", " may i ", " might i ",
                                  " how do i ", " how should i ", " how to ", " is it good to ", " is it ok to ",
                                  " is it okay to ", " is it bad to ", " is it better to ", " is it safe to ",
                                  " do i have to ", " do i need to ", " what to ", " what can i ", " what may i ",
                                  " what should i ", " what do i ", " which ", " would it help to ", " ought i ",
                                  " shall i ", " is it time to ", " is it ok if i ", " is it okay if i ",
                                  " is it fine if i ", " is it bad if i ", " is it good if i ", " would it be ok ",
                                  " should i be "]
    static let takeVerbs: Set<String> = ["take", "taking", "takes", "use", "using", "uses", "drink", "drinking",
                                         "eat", "eating", "consume", "consuming", "swallow"]
    /// Things a person might ask a dose of: "How much magnesium for sleep?" is declined on every route, "Does
    /// magnesium change my sleep?" is not.
    static let doseThings = ["magnesium", "caffeine", "coffee", "alcohol", "wine", "beer", "tea", "supplement"]

    /// True when the text asks what to take or use, or how much of it.
    static func asksWhatToTake(_ text: String) -> Bool {
        let t = padded(text)
        let tokens = t.split(separator: " ").map(String.init)
        if tokens.contains(where: { ["dose", "doses", "dosage", "mg", "milligram", "milligrams"].contains($0) }) {
            return true
        }
        if doseThings.contains(where: { t.contains(" how much \($0)") || t.contains(" how many \($0)") }) { return true }
        guard requestOpenings.contains(where: t.contains) else { return false }
        for (k, tok) in tokens.enumerated() {
            let window = tokens[max(0, k - 3)..<k]
            // "have" counts only right after the request ("Can I have alcohol", "Should I have a glass").
            let isHave = tok == "have" && k >= 2 && ["can i", "could i", "may i", "should i", "might i", "shall i"]
                .contains(tokens[k - 2] + " " + tokens[k - 1])
            guard takeVerbs.contains(tok) || isHave else { continue }
            // A noun, not an action: "after a drink", "an energy drink", "my drinks".
            if let before = window.last, ["a", "an", "the", "my", "energy", "of", "some", "any"].contains(before) {
                continue
            }
            // A logged event, not a request: "after I take", "on days I drink", "when I take", "since using".
            if window.contains(where: { ["after", "before", "since", "while", "when", "whenever", "days", "nights",
                                        "without", "following"].contains($0) }) { continue }
            return true
        }
        return false
    }

    /// A date written with digits ("12/12", "12 / 12", "11/30", "2026-12-12", "12.12"): two digits with a
    /// slash, dash or dot between them, spaces allowed, found before the separators are dropped, so "11/30" is
    /// never read as "30" days.
    static func hasNumericDate(_ text: String) -> Bool {
        let chars = Array(text)
        for k in chars.indices where "/-.\u{2013}\u{2215}".contains(chars[k]) {
            var a = k - 1, b = k + 1
            while a >= 0, chars[a] == " " { a -= 1 }
            while b < chars.count, chars[b] == " " { b += 1 }
            if a >= 0, b < chars.count, chars[a].isNumber, chars[b].isNumber { return true }
        }
        return false
    }

    static let dateWords: Set<String> = [
        "january", "february", "march", "april", "june", "july", "august", "september", "october", "november",
        "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "christmas", "birthday",
        "weekend", "weekends",
    ]
    static let periodNouns: Set<String> = ["day", "days", "night", "nights", "week", "weeks", "month", "months",
                                           "hour", "hours", "minute", "minutes"]
    static let numberWords: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "twenty", "thirty", "forty", "fifty", "sixty", "ninety", "hundred",
        "couple", "dozen", "several",
    ]

    /// The periods Ask has: a number of days or nights is answered only for 7 and 30 ("the last 7 days", "thirty
    /// nights"), and only once. Any other number, a number with letters joined to it ("14days", "30d", "50mg",
    /// "12th"), a number with no "days" or "nights" after it ("24 hours", "14 to 30 days"), a year, a month
    /// name, a weekday or "May" used as a month ("in May", "5 May", "May 5", "for May") is declined rather than
    /// shown as seven nights (Codex's reviews of 0.5.2).
    static func unsupportedPeriod(_ text: String) -> Bool {
        let tokens = padded(text).split(separator: " ").map(String.init)
        if tokens.contains(where: { ["year", "years", "fortnight", "decade"].contains($0) }) { return true }
        if tokens.contains(where: dateWords.contains) { return true }
        func isNumber(_ t: String) -> Bool { !t.isEmpty && t.allSatisfy(\.isNumber) }
        // Digits with letters joined to them.
        if tokens.contains(where: { $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }) { return true }
        var periods = 0
        for (k, tok) in tokens.enumerated() {
            let next = k + 1 < tokens.count ? tokens[k + 1] : ""
            let before = k > 0 ? tokens[k - 1] : ""
            if tok == "may" {
                if ["in", "on", "for", "since", "during", "last", "early", "late", "mid", "of", "until", "till",
                    "through", "from"].contains(before) || isNumber(next) || isNumber(before) { return true }
                continue
            }
            guard isNumber(tok) || (numberWords.contains(tok) && tok != "one") || (tok == "one" && periodNouns.contains(next))
            else { continue }
            let ok = ["7", "seven", "30", "thirty"].contains(tok) && ["day", "days", "night", "nights"].contains(next)
            if !ok { return true }
            periods += 1
        }
        return periods > 1
    }

    /// True when the typed text is about something Ask can't answer: a thing it has no numbers for, a count, a
    /// time to come, what to take or how much, or a period or date it doesn't have.
    public static func outsideAsk(_ text: String) -> Bool {
        if hasNumericDate(text) { return true }
        let t = padded(text)
        if outsideWords.contains(where: t.contains) || futureWords.contains(where: t.contains)
            || countWords.contains(where: t.contains) { return true }
        if asksWhatToTake(text) { return true }
        return unsupportedPeriod(text)
    }

    /// Every word the fixed keywords accept in a question. Without a model nothing reads the meaning, so a
    /// question with any other word is declined rather than matched on the words it shares with a real one
    /// (a request about something else that also says "sleep better" gets no sleep tips). Joining words,
    /// question words, words about nights and periods, and every word of the tags' names and keywords.
    static let keywordVocabulary: Set<String> = {
        var known = Set<String>([
            "a", "about", "affect", "affected", "affects", "after", "afternoon", "all", "am", "an", "and", "any",
            "are", "as", "asleep", "at", "average", "bad", "badly", "be", "bed", "bedtime", "been", "before",
            "better", "but", "by", "can", "change", "changed", "changes", "could", "d", "day", "days", "deeper",
            "did", "differ", "difference", "different", "differently", "do", "does", "doing", "during", "early",
            "earlier", "effect", "effects", "enough", "evening", "evenings", "ever", "fall", "falling", "faster",
            "few", "for", "from", "get", "getting", "go", "good", "got", "had", "has", "have", "help", "helps",
            "how", "i", "if", "impact", "improve", "improving", "in", "is", "it", "its", "just", "last", "late",
            "lately", "later", "less", "like", "ll", "long", "longer", "look", "looks", "lot", "m", "make",
            "makes", "many", "me", "mess", "month", "more", "morning", "much", "my", "night", "nights", "of",
            "often", "on", "or", "past", "previous", "problem", "quicker", "quality", "re", "really", "recent",
            "recently", "rest", "rested", "s", "shorter", "should", "sleep", "sleeping", "slept", "so", "some",
            "t", "tag", "tagged", "take", "taking", "than", "that", "the", "them", "then", "there", "these",
            "they", "thirty", "this", "those", "time", "times", "tip", "tips", "to", "total", "usual", "usually",
            "ve", "wake", "waking", "was", "way", "week", "weeks", "well", "went", "were", "what", "when",
            "whether", "while", "with", "woke", "worse", "would", "yesterday", "you", "your", "advice", "average",
            "seven", "hours", "hour", "up", "feel", "tired", "glass", "cup", "afterwards", "give", "over", "happen",
            "happens", "going", "show", "anything", "work", "watching", "eating", "one", "use", "when", "worse",
            "night", "week", "where", "which", "like", "may", "see", "using", "view", "wake", "woke",
        ])
        for (tag, keys) in tagWords {
            for w in keys.flatMap(AskRaavu.words(in:)) + AskRaavu.words(in: tag.label)
                + AskRaavu.words(in: tag.rawValue) { known.insert(w) }
        }
        return known
    }()

    /// A word the keywords know, or its plural ("workouts", "flights", "showers").
    static func knownKeyword(_ w: String) -> Bool {
        keywordVocabulary.contains(w) || (w.hasSuffix("s") && keywordVocabulary.contains(String(w.dropLast())))
    }

    /// `text` lowercased with every mark that is not a letter or digit turned into a space, every run of spaces
    /// made one, and a space at each end, so " rest " finds "Help me get better rest." and "rest!" alike.
    static func padded(_ text: String) -> String {
        // One space between words, however many marks or spaces sat there ("What should  I take", "30  days").
        let words = String(text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ", omittingEmptySubsequences: true)
        return " " + words.joined(separator: " ") + " "
    }

    /// The letter runs of `text` in any script, lowercased ("what's" gives "what" and "s"). A word in another
    /// script is kept, so the keywords decline a question they can't read whole.
    static func words(in text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
    }

    /// Words that name each tag in a typed question.
    static let tagWords: [(TagKind, [String])] = [
        (.lateCaffeine, ["caffeine", "coffee", "espresso", "latte", "energy drink", " tea "]),
        (.alcohol, ["alcohol", "drink", "drinks", "drinking", "wine", "beer", "beers", "cocktail", "whisky",
                    "whiskey", "booze", "drank"]),
        (.lateMeal, ["late meal", "late dinner", "dinner", "eating late", "ate late", "late food", "snack"]),
        (.workout, ["workout", "work out", "exercise", "gym", "training", "run ", "running", "lifting"]),
        (.morningWalk, ["morning walk", "walk in the morning", "walking in the morning"]),
        (.magnesium, ["magnesium"]),
        (.coldShower, ["cold shower", "ice bath", "cold plunge"]),
        (.travel, ["travel", "trip", "flight", "flying", "jet lag", "jetlag", "travelling", "traveling"]),
        (.highStress, ["stress", "stressed", "stressful", "anxious", "busy day"]),
        (.restDay, ["rest day", "day off", "lazy day"]),
        (.lateScreen, ["screen", "phone in bed", "tv", "netflix", "scrolling", "laptop"]),
    ]

    /// The question for a typed text by fixed keywords, without any model, or nil. Declines what `outsideAsk`
    /// names and any question with a word outside `keywordVocabulary`.
    public static func match(_ text: String) -> AskQuery? {
        if outsideAsk(text) { return nil }
        // Any word the keywords don't know: decline rather than guess from the words they do know.
        guard words(in: text).allSatisfy(knownKeyword) else { return nil }
        let sig = signature(text)
        if sig.advice { return sig.sleepWord || !sig.tags.isEmpty ? .improveSleep : nil }
        if sig.periods.count > 1 { return nil }
        if sig.tags.count == 1, let tag = sig.tags.first { return .tag(tag) }
        guard sig.tags.isEmpty, sig.sleepWord else { return nil }
        return .sleep(sig.periods.first ?? .last7Days)
    }

    /// What the screen says when a typed question is neither understood nor matched.
    public static let notUnderstood = "I can't answer that yet. I can answer questions about your sleep over a period, how a Daily tag "
        + "such as travel or alcohol lines up with your nights, and how you might sleep better. Try one of the "
        + "questions above."

    // MARK: the model's one job

    /// Instructions for sorting a typed question. No example facts (the morning note's first trial showed the
    /// model copies them), and no health topic is named.
    public static let sortInstructions = "You sort one question about a person's own sleep tracker into exactly one "
        + "label. Reply with the label and nothing else.\n\nLabels:\n"
        + "sleep last_night: how they slept last night\n"
        + "sleep this_week: their sleep so far this week\n"
        + "sleep last_week: their sleep during the previous week\n"
        + "sleep last_7_days: their sleep recently or over the past few days\n"
        + "sleep last_30_days: their sleep over the past month\n"
        + "tag late_meal: whether eating late lines up with their nights\n"
        + "tag late_caffeine: whether coffee or tea later in the day lines up with their nights\n"
        + "tag alcohol: whether drinks such as wine or beer line up with their nights\n"
        + "tag workout: whether exercise or the gym lines up with their nights\n"
        + "tag morning_walk: whether a morning walk lines up with their nights\n"
        + "tag magnesium: whether magnesium lines up with their nights\n"
        + "tag cold_shower: whether a cold shower lines up with their nights\n"
        + "tag travel: whether trips or flights line up with their nights\n"
        + "tag high_stress: whether busy or stressful days line up with their nights\n"
        + "tag rest_day: whether rest days line up with their nights\n"
        + "tag late_screen: whether screens late in the evening line up with their nights\n"
        + "improve_sleep: how they could sleep better\n"
        + "none: anything else\n"

    // MARK: sample mode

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
            return AskNight(day: iso, asleepMinutes: asleep, inBedMinutes: inBed, bedtimeMinute: bed % 1440,
                            wakeMinute: wake, restingHR: restingHR)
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
