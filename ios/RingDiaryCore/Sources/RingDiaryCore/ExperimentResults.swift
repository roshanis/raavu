import Foundation

// ExperimentResults: what a personal experiment found (docs/SCORES.md "Personal experiments"). The nights of its days
// are put in up to three steps, none, some and a lot, and each step is compared with the first. A difference is named
// only when it passes the floor and the spread of the nights, and still holds between like days (`DayTypeCheck`). How
// the nights are split into steps depends on how many there are, never on how they went.

/// A day as the ring read it: its steps, and the night that ended that morning.
public struct ExperimentDay: Equatable, Sendable {
    public var day: String
    /// Start to end of the sleep record, awake minutes included.
    public var inBedMinutes: Int?
    /// Light, deep and REM minutes.
    public var asleepMinutes: Int?
    /// Minute of day (0..<1440) the sleep record started.
    public var bedtimeMinute: Int?
    public var restingHR: Double?
    public var hrv: Double?
    /// The steps of `day` itself, once the ring has sent the whole day (`RingHistory.wholeStepDays`). Nil until then.
    public var steps: Int?
    /// How many nights in a row up to this one the early warning named that morning (`BodyDrift.nights`), 0 without one.
    public var warningNights: Int

    public init(day: String, inBedMinutes: Int?, asleepMinutes: Int? = nil, bedtimeMinute: Int? = nil,
                restingHR: Double?, hrv: Double? = nil, steps: Int? = nil, warningNights: Int = 0) {
        self.day = day
        self.inBedMinutes = inBedMinutes
        self.asleepMinutes = asleepMinutes
        self.bedtimeMinute = bedtimeMinute
        self.restingHR = restingHR
        self.hrv = hrv
        self.steps = steps
        self.warningNights = warningNights
    }
}

/// What a night is judged on.
public enum ExperimentMeasure: String, CaseIterable, Sendable {
    case restingHR, felt, inBed, asleep, bedtime, hrv

    public var title: String {
        switch self {
        case .restingHR: return "Resting heart rate"
        case .felt: return "Mornings you felt Good or Great"
        case .inBed: return "Time in bed"
        case .asleep: return "Time asleep"
        case .bedtime: return "Bedtime"
        case .hrv: return "HRV"
        }
    }

    /// The smallest difference not called "about the same": 2 bpm, 20 minutes and 3 ms as elsewhere on the phone, and
    /// a quarter of the mornings.
    var floor: Int {
        switch self {
        case .restingHR: return TagComparison.restingHRFloor
        case .felt: return 25
        case .inBed, .asleep, .bedtime: return TagComparison.inBedFloor
        case .hrv: return WeekReview.hrvFloor
        }
    }

    /// The readings in the order the headline takes them: the first one with enough nights. The order is fixed for
    /// each habit, so the headline is never the reading that happened to move.
    public static func order(for habit: ExperimentHabit) -> [ExperimentMeasure] {
        let first: [ExperimentMeasure]
        switch habit {
        case .tag(.alcohol), .tag(.highStress): first = [.restingHR, .felt, .inBed]
        case .tag(.lateMeal), .tag(.workout), .tag(.restDay): first = [.restingHR, .inBed, .felt]
        case .tag(.lateScreen): first = [.bedtime, .inBed, .felt]
        case .steps, .bedtime, .tag: first = [.inBed, .felt, .restingHR]
        }
        // Bedtime is what a bedtime experiment sorts by, so it is no finding there.
        return first + allCases.filter { !first.contains($0) && !(habit == .bedtime && $0 == .bedtime) }
    }
}

/// How sure an answer is, by the number of nights alone.
public enum ExperimentConfidence: String, Equatable, Sendable {
    /// Not enough nights for an answer.
    case early
    /// An answer, but not enough nights for `clear`.
    case moderate
    /// At least 7 nights in every step, and 7 pairs of nights from the same kind of day.
    case clear

    public var label: String {
        switch self {
        case .early: return "Collecting nights"
        case .moderate: return "Early answer"
        case .clear: return "Enough nights"
        }
    }
}

/// A step against the first one.
public struct ExperimentChange: Equatable, Sendable {
    /// Signed, this step minus the first, as shown: whole minutes, bpm or ms; percentage points for `felt`.
    public let difference: Int
    /// The smallest difference named for these nights.
    public let limit: Int
    /// `.notClear` too when the difference reaches the limit but `dayType` doesn't hold, or one night decides it.
    public var direction: TagComparison.Direction
    /// Set for a difference that reaches the limit, and always when the nights can't be compared fairly.
    public var dayType: DayTypeCheck? = nil
    /// Pairs of nights from the same kind of day, weekday or weekend (`DayTypeCheck`).
    var likePairs = 0
    /// The difference would be named, but not any more with one of the nights left out.
    var onOneNight = false

    public var named: Bool { direction == .higher || direction == .lower }
}

/// One step of an answer, as a row: "2 or more", "61 bpm", "4 bpm higher".
public struct ExperimentStep: Equatable, Sendable {
    public let name: String
    /// Where the step begins or ends, "from 9,300 steps", when the name doesn't say.
    public let detail: String?
    public let nights: Int
    /// The average as shown.
    public let value: String
    /// Against the first step; empty on the first step itself.
    public let note: String
    /// Nil on the first step.
    public let change: ExperimentChange?
    /// The step where the change begins.
    public var begins = false
    /// Where each night sits between the lowest and the highest of all steps, 0 to 1. Empty for how you felt.
    public let dots: [Double]
}

/// One reading over the steps, two or three of them.
public struct ExperimentAnswer: Equatable, Sendable {
    public let measure: ExperimentMeasure
    /// The first is what the others are compared with.
    public let steps: [ExperimentStep]
    public let sentence: String
    /// What the weekday check adds to a step's difference: the nights it rests on, when nights of one kind of day are on
    /// one side alone, or, of three steps, why a step has no clear change. It names its step.
    public let basis: String?
    /// The last of three steps against the one before it.
    let rise: ExperimentChange?
}

/// Evaluated progress and results for one `PersonalExperiment`.
public struct ExperimentOutcome: Equatable, Sendable {
    public let experiment: PersonalExperiment
    public let daysElapsed: Int
    public let isComplete: Bool
    /// Nights that count, without the habit (or its first step) and with it.
    public let otherNights: Int
    public let habitNights: Int
    /// The habit's own reading (`ExperimentMeasure.order`), nil without enough nights.
    public let headline: ExperimentAnswer?
    /// Every other reading with enough nights, for "Show the numbers".
    public let others: [ExperimentAnswer]
    public let confidence: ExperimentConfidence
    public let progressLine: String
    public let summaryLine: String
    public let detailNote: String

    public func answer(_ measure: ExperimentMeasure) -> ExperimentAnswer? {
        ([headline].compactMap { $0 } + others).first { $0.measure == measure }
    }
}

/// How one step is worded: the row, "after a late meal" in a sentence, and, on the first step, what the others are
/// compared with, after "than" and "as": "without one".
struct ExperimentStepName: Equatable, Sendable {
    var row: String
    var detail: String? = nil
    var phrase: String
}

/// Evaluates personal experiments over the tags, the morning check-ins and the ring's days.
public enum ExperimentEvaluator {
    /// Nights the first step needs, and the only other one.
    public static let minNightsPerGroup = 4
    /// Nights each of two further steps needs. With fewer they are put together.
    public static let minNightsPerStep = 3
    /// Nights a habit kept every day needs from before it, and from its own days: a week of them, so that weekdays and a
    /// weekend are both there.
    public static let minNightsBefore = 10, minNightsKept = 7
    /// Nights for `ExperimentConfidence.clear`.
    public static let clearNightsPerGroup = 7
    /// Single-experiment chance allowance (matches Weekly Summary's 2x spread factor).
    public static let noiseFactor = 2.0
    /// Nights needed to sort the person's own days into lighter, usual and bigger ones.
    public static let minNightsToSort = 12
    /// The least the bigger days must be above the lighter ones: steps as in Ask Raavu, and minutes of bedtime.
    static let stepsApart = AskRaavu.stepGap, bedtimeApart = 30

    public static let caveat = "Other factors may explain part of this difference."
    public static let chanceNote = "The more readings you look at, the more likely it is that one of them differs by chance."
    public static let damagedNotice = "Your earlier experiments could not be read by this version of the app. "
        + "They are kept on this iPhone, and new experiments start a new list."
    public static let someDamagedNotice = "Some of your experiments could not be read by this version of the app. "
        + "They are kept on this iPhone."
    public static let unreadableNotice = "Your experiments, tags or check-ins could not be read just now. They are still on this iPhone."
    public static let saveFailedNotice = "That change could not be saved. Try again."

    /// A night that counts: its length is within 3 to 16 hours, and it ended by `today`.
    struct Night: Equatable {
        var weekend: Bool
        var values: [ExperimentMeasure: Double]
        /// The tags of the day before it, nil when nothing was tapped.
        var tags: Set<TagKind>? = nil
        /// The tags that this day's entry can't say anything about (`DayTagLog.offers`).
        var notOffered: Set<TagKind> = []
        /// Among the nights an early warning named.
        var warned = false

        func reading(_ measure: ExperimentMeasure) -> DayTypeCheck.Reading? {
            values[measure].map { DayTypeCheck.Reading(value: $0, weekend: weekend) }
        }
    }

    struct Group {
        var name: ExperimentStepName
        var nights: [Night]
    }

    /// The nights sorted: `base` against `steps`, or against `all` of them together when there are too few for steps.
    struct Sorted {
        var base: Group
        var all: Group
        var steps: [Group] = []
        /// "The more, the bigger the change."
        var more = "The more, the bigger the change."
        /// How a weekday or weekend night of a step is named in a `DayTypeCheck` note.
        var side = "after"
        /// What the steps are compared with in a sentence, when it isn't the base's own phrase: "with none".
        var stepsAgainst: String?
        /// Nights with the habit that are in none of the steps, because no amount was given.
        var unsorted = 0
        /// Why there is no answer, when it isn't the number of nights on each side.
        var missing: String?
        /// Nights a reading needs on the first side, and on the other when it isn't in steps.
        var leastBase = minNightsPerGroup, leastAll = minNightsPerGroup
    }

    public static func evaluate(
        _ experiment: PersonalExperiment,
        log: DayTagLog,
        checkIns: MorningCheckInLog = MorningCheckInLog(),
        days: [ExperimentDay],
        today: String,
        lastNightIn: Bool,
        locale: Locale = .current
    ) -> ExperimentOutcome {
        let span = experiment.span ?? 0...0, firstDay = experiment.readSpan?.lowerBound ?? 0
        let now = IsoDay.days(today) ?? span.lowerBound - 1
        let complete = experiment.isOver(today: today, lastNightIn: lastNightIn)
        let elapsed = max(0, min(now, span.upperBound) - span.lowerBound + 1)

        // By the morning each night ended on; today's only once last night is in.
        var byDay: [Int: ExperimentDay] = [:]
        for d in days {
            if let number = IsoDay.days(d.day), firstDay...(span.upperBound + 1) ~= number { byDay[number] = d }
        }
        let lastMorning = min(span.upperBound + 1, lastNightIn ? now : now - 1)
        var kept = experiment.mode == .habit ? experiment.habit.tag.map { Kept($0, log: log, span: span, planned: experiment.targetDays, now: now) } : nil
        let keptDays = kept?.days
        /// Whether the night after a day counts. Any other one would move the average bedtime.
        func counts(_ day: Int) -> Bool {
            if let keptDays { return day < span.lowerBound || keptDays.contains(day) }
            switch experiment.habit {
            case .tag(let tag): return IsoDay.iso(day).map { log.counts(for: tag, on: $0) } == true
            case .steps: return byDay[day]?.steps.map { $0 > 0 } == true
            case .bedtime: return true
            }
        }
        // In their order, so that the same nights always give the same average bedtime to the last digit.
        let mornings = byDay.filter { number, d in
            number > firstDay && number <= lastMorning && counts(number - 1)
                && d.inBedMinutes.map(TagComparison.nightMinutes.contains) == true
        }.sorted { $0.key < $1.key }
        let bedtimes = mornings.compactMap(\.value.bedtimeMinute).filter { (0..<1440).contains($0) }
        let center = AskRaavu.meanClock(bedtimes)
        // Today's early warning counts once last night is in, as its night does.
        let warned = Set(byDay.flatMap { number, d in d.warningNights > 0 && number <= lastMorning ? Array(number - d.warningNights + 1...number) : [] })
        var nights: [(day: Int, night: Night)] = []
        for (number, d) in mornings {
            let day = IsoDay.iso(number - 1) ?? ""
            nights.append((number - 1, Night(weekend: StepPaceComparison.isWeekend(d.day),
                                             values: values(d, feeling: checkIns.feeling(on: d.day), center: center),
                                             tags: log.hasEntry(day) ? Set(log.tags(on: day)) : nil,
                                             notOffered: log.hasEntry(day) ? ExperimentFile.newTags.filter { !log.offers($0, on: day) } : [],
                                             warned: warned.contains(number))))
        }

        let sorted: Sorted
        switch experiment.habit {
        case .tag(let tag):
            if let habit = kept?.sort(nights, before: experiment.targetDays) {
                sorted = habit
                break
            }
            var with: [(amount: Int?, night: Night)] = [], without: [Night] = []
            for n in nights {
                guard let day = IsoDay.iso(n.day) else { continue }
                if case .yes(let amount) = log.answer(for: tag, on: day) { with.append((amount, n.night)) } else { without.append(n.night) }
            }
            sorted = sort(tag, with: with, without: without)
        case .steps:
            sorted = sortBySteps(nights.compactMap { n in byDay[n.day]?.steps.map { ($0, n.night) } })
        case .bedtime:
            // Without an average bedtime they can't be put in order, but they are still counted.
            sorted = sortByBedtime(center == nil ? nights.filter { byDay[$0.day + 1]?.bedtimeMinute.map((0..<1440).contains) == true }.map { (0, $0.night) }
                                   : nights.compactMap { n in
                n.night.values[.bedtime].map { (WeekReview.wholeNumber($0) + (center ?? 0), n.night) }
            }, allOver: center == nil)
        }

        let answers = sorted.missing != nil ? [] : ExperimentMeasure.order(for: experiment.habit).compactMap {
            answer($0, sorted, center: center ?? 0)
        }
        let headline = answers.first
        return ExperimentOutcome(
            experiment: experiment,
            daysElapsed: elapsed,
            isComplete: complete,
            otherNights: sorted.base.nights.count,
            habitNights: sorted.all.nights.count,
            headline: headline,
            others: Array(answers.dropFirst()),
            confidence: confidence(headline),
            progressLine: progress(experiment, elapsed: elapsed, complete: complete, now: now, span: span,
                                   sorted: sorted, kept: kept, locale: locale),
            summaryLine: headline?.sentence ?? sorted.missing
                ?? "Needs at least \(minNightsPerGroup) nights \(sorted.all.name.phrase) and \(minNightsPerGroup) \(sorted.base.name.phrase) to compare.",
            detailNote: headline.map { answer in
                let mix = kept.map { ExperimentMix.sentences(experiment, sorted, headline: answer, taggedBefore: $0.taggedBefore) }
                    ?? [ExperimentMix.sentence(experiment.habit, sorted, headline: answer) ?? caveat]
                return ([answer.basis, answer.steps.count > 2 ? leftOut(sorted.unsorted) : nil].compactMap { $0 } + mix).joined(separator: " ")
            } ?? kept?.needed(complete: complete) ?? needed(experiment, sorted: sorted, complete: complete)
        )
    }

    /// The night's readings that can be used. A night with more time asleep than in bed keeps no time asleep, as in
    /// Ask Raavu. Bedtime is kept as minutes from the average bedtime, so that times on both sides of midnight add up.
    static func values(_ d: ExperimentDay, feeling: MorningFeeling?, center: Int?) -> [ExperimentMeasure: Double] {
        var out: [ExperimentMeasure: Double] = [:]
        if let minutes = d.inBedMinutes {
            out[.inBed] = Double(minutes)
            if let asleep = d.asleepMinutes, asleep > 0, asleep <= minutes { out[.asleep] = Double(asleep) }
        }
        if let bpm = d.restingHR, bpm.isFinite, bpm > 0 { out[.restingHR] = bpm }
        if let ms = d.hrv, ms.isFinite, ms > 0 { out[.hrv] = ms }
        if let feeling { out[.felt] = feeling == .good || feeling == .great ? 100 : 0 }
        if let bed = d.bedtimeMinute, (0..<1440).contains(bed), let center {
            out[.bedtime] = Double(AskRaavu.offsets([bed], from: center)[0])
        }
        return out
    }

    // MARK: the steps

    /// The nights with the habit by their amount (its place in the tag's dial, nil for a plain yes). Three amounts make
    /// two steps, cut where the two hold the most even numbers of nights, and lower down when both cuts are as even. How
    /// the nights went has no part in it. There are steps only when most of the nights have an amount.
    static func sort(_ tag: TagKind, with: [(amount: Int?, night: Night)], without: [Night]) -> Sorted {
        let words = tag.experimentWords, dial = tag.dial
        var out = Sorted(base: Group(name: .init(row: "Without", phrase: words.without), nights: without),
                         all: Group(name: .init(row: tag.label, phrase: words.after), nights: with.map(\.night)))
        let given = with.compactMap { w in w.amount.map { (amount: $0, night: w.night) } }
        func part(_ keep: (Int) -> Bool) -> [Night] { given.filter { keep($0.amount) }.map(\.night) }
        let first = (low: part { $0 < 1 }, high: part { $0 >= 1 }), second = (low: part { $0 < 2 }, high: part { $0 >= 2 })
        let lower = min(first.low.count, first.high.count) >= min(second.low.count, second.high.count)
        let (cut, names) = lower ? (first, dial.afterFirst) : (second, dial.afterSecond)
        guard given.count * 2 > with.count, min(cut.low.count, cut.high.count) >= minNightsPerStep else { return out }
        out.steps = [Group(name: names.low, nights: cut.low), Group(name: names.high, nights: cut.high)]
        out.more = dial.more
        out.stepsAgainst = dial.without
        out.unsorted = with.count - given.count
        return out
    }

    private static func leftOut(_ nights: Int) -> String? {
        nights == 0 ? nil : nights == 1 ? "1 night without an amount is left out." : "\(nights) nights without an amount are left out."
    }

    /// The person's own days in thirds by their steps. Days with the same number go to the same step.
    static func sortBySteps(_ nights: [(value: Int, night: Night)]) -> Sorted {
        // The cuts are rounded outwards to whole hundreds, as "up to 5,300 steps" reads better than 5,214.
        sortByOwn(nights, apart: stepsApart, cut: 100, tooFew: "days with steps",
                  cutText: { (Wording.steps($0) ?? "\($0)") + " steps" }) { low, high in
            (base: .init(row: "Lighter days", detail: "up to \(low)", phrase: "after lighter ones"),
             all: .init(row: "Other days", phrase: "after your other days"),
             middle: .init(row: "Usual days", phrase: "after your usual days"),
             top: .init(row: "Bigger days", detail: "from \(high)", phrase: "after your bigger days"),
             alike: "Most of your days were too much alike to compare lighter with bigger ones.")
        }
    }

    /// The person's own nights in thirds by bedtime, earliest first. A bedtime after midnight is over 1440 here.
    /// `allOver`: they are spread over the whole day, so there is no earlier or later.
    static func sortByBedtime(_ nights: [(value: Int, night: Night)], allOver: Bool = false) -> Sorted {
        var out = sortByOwn(nights, apart: bedtimeApart, cut: 5, tooFew: "nights with a bedtime",
                            cutText: { ClockText.minute(($0 % 1440 + 1440) % 1440) }) { low, high in
            (base: .init(row: "Earlier", detail: "up to \(low)", phrase: "with earlier ones"),
             all: .init(row: "Later", phrase: "with your other bedtimes"),
             middle: .init(row: "Usual", phrase: "with your usual bedtimes"),
             top: .init(row: "Later", detail: "from \(high)", phrase: "with your later bedtimes"),
             alike: "Most of your bedtimes were too much alike to compare earlier with later ones.")
        }
        out.more = "The later, the bigger the change."
        out.side = "with them"
        if allOver, nights.count >= minNightsToSort { out.missing = "Your bedtimes are too far apart to compare earlier with later ones." }
        return out
    }

    private typealias OwnNames = (base: ExperimentStepName, all: ExperimentStepName, middle: ExperimentStepName,
                                  top: ExperimentStepName, alike: String)

    private static func sortByOwn(_ nights: [(value: Int, night: Night)], apart: Int, cut: Int, tooFew: String,
                                  cutText: (Int) -> String, names: (String, String) -> OwnNames) -> Sorted {
        let ordered = nights.map(\.value).sorted()
        let third = ordered.count / 3
        guard ordered.count >= minNightsToSort else {
            let n = names("", "")
            return Sorted(base: Group(name: n.base, nights: []), all: Group(name: n.all, nights: nights.map(\.night)),
                          missing: "Needs at least \(minNightsToSort) \(tooFew) in the 28 days. There are \(ordered.count).")
        }
        func down(_ x: Int) -> Int { Int((Double(x) / Double(cut)).rounded(.down)) * cut }
        var low = -down(-ordered[third - 1]), high = down(ordered[ordered.count - third])
        // Rounded, two cuts close together can pass each other, or leave the days between them on their outer sides.
        if ordered.filter({ $0 > low && $0 < high }).count < minNightsPerStep { (low, high) = (ordered[third - 1], ordered[ordered.count - third]) }
        let n = names(cutText(low), cutText(high))
        func part(_ keep: (Int) -> Bool) -> [Night] { nights.filter { keep($0.value) }.map(\.night) }
        let base = nights.filter { $0.value <= low }, top = nights.filter { $0.value >= high }
        // The middle one of each, so that a single day far from the others doesn't set them apart.
        func middle(_ side: [(value: Int, night: Night)]) -> Double {
            let v = side.map(\.value).sorted()
            return Double(v[(v.count - 1) / 2] + v[v.count / 2]) / 2
        }
        var out = Sorted(base: Group(name: n.base, nights: base.map(\.night)),
                         all: Group(name: n.all, nights: part { $0 > low }))
        guard low < high, middle(top) - middle(base) >= Double(apart) else {
            out.missing = n.alike
            return out
        }
        out.steps = [Group(name: n.middle, nights: part { $0 > low && $0 < high }),
                     Group(name: n.top, nights: top.map(\.night))]
        return out
    }

    // MARK: one reading

    /// A reading over the steps when each has enough nights that can be compared fairly, else over the two sides, else
    /// nil. `center` is the minute of day that bedtimes are counted from.
    static func answer(_ measure: ExperimentMeasure, _ sorted: Sorted, center: Int) -> ExperimentAnswer? {
        let base = sorted.base.nights.compactMap { $0.reading(measure) }
        guard base.count >= sorted.leastBase else { return nil }
        func change(_ group: Group, least: Int) -> (readings: [DayTypeCheck.Reading], change: ExperimentChange)? {
            let readings = group.nights.compactMap { $0.reading(measure) }
            guard readings.count >= least else { return nil }
            return (readings, compare(measure, readings, with: base, side: sorted.side))
        }
        let ladder = sorted.steps.compactMap { change($0, least: minNightsPerStep) }
        var names = sorted.steps.map(\.name), found = ladder, against = sorted.base.name
        if let phrase = sorted.stepsAgainst { against.phrase = phrase }
        if ladder.count < 2 || ladder.contains(where: { $0.change.dayType?.canCompare == false }) {
            guard let both = change(sorted.all, least: sorted.leastAll) else { return nil }
            (names, found, against) = ([sorted.all.name], [both], sorted.base.name)
        }
        let every = (base + found.flatMap(\.readings)).map(\.value)
        let low = every.min() ?? 0, width = (every.max() ?? 0) - low
        func dots(_ readings: [DayTypeCheck.Reading]) -> [Double] {
            measure == .felt ? [] : readings.map { width > 0 ? ($0.value - low) / width : 0.5 }
        }
        var steps = [ExperimentStep(name: sorted.base.name.row, detail: sorted.base.name.detail, nights: base.count, value: shown(measure, base, center: center),
                                    note: "", change: nil, dots: dots(base))]
        for (name, f) in zip(names, found) {
            steps.append(ExperimentStep(name: name.row, detail: name.detail, nights: f.readings.count,
                                        value: shown(measure, f.readings, center: center),
                                        note: ExperimentWording.note(measure, f.change), change: f.change, dots: dots(f.readings)))
        }
        // The last step against the one before it: what is said about the two of them rests on their own nights.
        let rise = found.count == 2 ? compare(measure, found[1].readings, with: found[0].readings, side: sorted.side) : nil
        let story = ExperimentWording.story(measure, base: against, steps: Array(zip(names, found.map(\.change))),
                                            rise: rise, values: steps.map(\.value), more: sorted.more)
        if let begins = story.begins { steps[begins + 1].begins = true }
        return ExperimentAnswer(measure: measure, steps: steps, sentence: story.sentence,
                                basis: ExperimentWording.basis(zip(names, found).map { ($0, $1.change) }, begins: story.begins, rise: rise),
                                rise: rise)
    }

    /// One step against the first. The averages are compared as they are and rounded only to be shown. The allowance for
    /// chance takes the larger of the two sides' spreads, so nights that differ a lot after the habit don't pass as a finding.
    /// A difference is named only when it still would be with any one night left out.
    static func compare(_ measure: ExperimentMeasure, _ step: [DayTypeCheck.Reading], with base: [DayTypeCheck.Reading],
                        side: String = "after") -> ExperimentChange {
        var out = compareOnce(measure, step, with: base, side: side)
        guard out.change.named else { return out.change }
        func still(_ step: [DayTypeCheck.Reading], _ base: [DayTypeCheck.Reading]) -> Bool {
            // One night can take two pairs of like nights with it. The two that are left then have to show it by themselves.
            let left = compareOnce(measure, step, with: base, side: side, minPairs: DayTypeCheck.minPairs - 1)
            return left.direction == out.direction && left.change.dayType?.verdict == .holds
        }
        /// `nights` with one of them left out, for each. Of over 100, only the lowest and highest of each kind of day: one of
        /// the others hardly moves so many. Two nights alike need one try.
        func oneLeftOut(_ nights: [DayTypeCheck.Reading]) -> [[DayTypeCheck.Reading]] {
            var tries: [DayTypeCheck.Reading] = []
            for kind in [nights.filter(\.weekend), nights.filter { !$0.weekend }] {
                let sorted = kind.sorted { $0.value < $1.value }
                for r in nights.count > 100 ? [sorted.first, sorted.last].compactMap({ $0 }) : sorted where tries.last != r { tries.append(r) }
            }
            return tries.compactMap { r in
                nights.firstIndex(of: r).map { Array(nights[..<$0] + nights[($0 + 1)...]) }
            }
        }
        if !oneLeftOut(step).allSatisfy({ still($0, base) }) || !oneLeftOut(base).allSatisfy({ still(step, $0) }) {
            out.change.onOneNight = true
            out.change.direction = .notClear
        }
        return out.change
    }

    /// `direction` is that of the averages, before the weekday check.
    static func compareOnce(_ measure: ExperimentMeasure, _ step: [DayTypeCheck.Reading], with base: [DayTypeCheck.Reading],
                                    side: String, minPairs: Int = DayTypeCheck.minPairs) -> (change: ExperimentChange, direction: TagComparison.Direction) {
        let a = WeekReview.mean(step.map(\.value)), b = WeekReview.mean(base.map(\.value))
        let spread = max(WeekReview.sampleSD(step.map(\.value)), WeekReview.sampleSD(base.map(\.value)))
        let noise = noiseFactor * spread * (1 / Double(step.count) + 1 / Double(base.count)).squareRoot()
        let limit = max(measure.floor, WeekReview.wholeNumber(noise.rounded(.up)))
        // Of the averages as shown, so that the numbers on the card add up.
        let difference = WeekReview.wholeNumber(a.rounded()) - WeekReview.wholeNumber(b.rounded())
        let gap = abs(a - b) + DayTypeCheck.hair
        var out = ExperimentChange(difference: difference, limit: limit,
                                   direction: gap < Double(measure.floor) ? .aboutTheSame : gap < Double(limit) ? .notClear
                                       : a > b ? .higher : .lower)
        let direction = out.direction
        var check = DayTypeCheck.of(difference: a - b, tagged: step, other: base, floor: measure.floor, noiseFactor: noiseFactor,
                                    rounds: false, minPairs: minPairs)
        check.side = side
        out.likePairs = check.pairs
        // A small difference is said too when like days clearly turn it round.
        guard out.named || !check.canCompare || check.verdict == .reversed else { return (out, direction) }
        out.dayType = check
        if check.verdict != .holds { out.direction = .notClear }
        return (out, direction)
    }

    private static func shown(_ measure: ExperimentMeasure, _ readings: [DayTypeCheck.Reading], center: Int) -> String {
        let mean = WeekReview.wholeNumber(WeekReview.mean(readings.map(\.value)).rounded())
        switch measure {
        case .restingHR: return "\(mean)\(Wording.unitGap)bpm"
        case .hrv: return "\(mean)\(Wording.unitGap)ms"
        case .inBed, .asleep: return DashboardWording.shortDuration(mean)
        case .bedtime: return ClockText.minute(((mean + center) % 1440 + 1440) % 1440)
        case .felt: return "\(readings.filter { $0.value > 0 }.count) of \(readings.count)"
        }
    }

    /// By the nights of the headline alone; a check that failed keeps it at `moderate`.
    static func confidence(_ headline: ExperimentAnswer?) -> ExperimentConfidence {
        guard let headline else { return .early }
        func enoughAlike(_ change: ExperimentChange?) -> Bool {
            change.map { $0.likePairs >= clearNightsPerGroup && $0.dayType?.note == nil && !$0.onOneNight } ?? true
        }
        let enough = headline.steps.allSatisfy { $0.nights >= clearNightsPerGroup && enoughAlike($0.change) } && enoughAlike(headline.rise)
        return enough ? .clear : .moderate
    }

    // MARK: the lines around it

    private static func progress(_ experiment: PersonalExperiment, elapsed: Int, complete: Bool, now: Int,
                                 span: ClosedRange<Int>, sorted: Sorted, kept: Kept?, locale: Locale) -> String {
        let total = sorted.base.nights.count + sorted.all.nights.count
        let last = IsoDay.iso(span.upperBound).map { DashboardWording.shortDate($0, locale: locale) } ?? ""
        guard experiment.habit.tag != nil else {
            return (complete ? "The \(span.count) days to \(last)" : "Waiting for last night") + " · \(total) \(total == 1 ? "night" : "nights")"
        }
        let number = experiment.dayText(elapsed), day: String
        if complete {
            day = "Finished \(last)" + (kept == nil ? " · \(elapsed) \(elapsed == 1 ? "day" : "days")" : "")
        } else if now > span.upperBound {
            day = "Day \(number) · waiting for last night"
        } else if now == span.upperBound {
            day = "Day \(number) · ends after tonight"
        } else {
            day = "Day \(number)" + (elapsed > experiment.targetDays ? " · counts on until you finish it" : "")
        }
        if let kept { return kept.asked == 0 ? day : "\(day) · \(kept.line)" }
        let with = sorted.all.nights.count
        return "\(day) · \(with) \(with == 1 ? "night" : "nights") with, \(sorted.base.nights.count) without"
    }

    /// What is still missing for an answer.
    private static func needed(_ experiment: PersonalExperiment, sorted: Sorted, complete: Bool) -> String {
        guard experiment.habit.tag != nil else {
            return "This looks back over what the ring recorded, so there is nothing to tag."
        }
        if complete {
            let few = [sorted.all, sorted.base].filter { $0.nights.count < minNightsPerGroup }.map(\.name.phrase)
            return "There were too few nights \(few.joined(separator: " and ")) for an answer."
        }
        let with = max(0, minNightsPerGroup - sorted.all.nights.count)
        let without = max(0, minNightsPerGroup - sorted.base.nights.count)
        let parts = [with > 0 ? "\(with) more with it" : nil, without > 0 ? "\(without) more without" : nil].compactMap { $0 }
        return "Still needed: \(parts.joined(separator: " and ")). Today asks about it from the evening on. A day without it "
            + "also counts once you tap any other tag, or \(DayTagLog.nothingLabel)."
    }
}

extension TagKind {
    /// "after a late meal", and what it is compared with: "without one".
    var experimentWords: (after: String, without: String) {
        switch self {
        case .lateMeal: return ("after a late meal", "without one")
        case .lateCaffeine: return ("after late caffeine", "without it")
        case .alcohol: return ("after alcohol", "without it")
        case .workout: return ("after a workout", "without one")
        case .morningWalk: return ("after a morning walk", "without one")
        case .morningSunlight: return ("after morning sunlight", "without it")
        case .magnesium: return ("after magnesium", "without it")
        case .coldShower: return ("after a cold shower", "without one")
        case .travel: return ("after travel", "without it")
        case .highStress: return ("after high stress", "without it")
        case .restDay: return ("after a rest day", "without one")
        case .lateScreen: return ("after late screen time", "without it")
        case .eveningWalk: return ("after an evening walk", "without one")
        case .readingBeforeBed: return ("after reading before bed", "without it")
        case .eveningMeditation: return ("after evening meditation", "without it")
        }
    }
}

/// The sentences and notes of an answer.
enum ExperimentWording {
    /// "25 min", "1 h 05 m".
    static func minutes(_ n: Int) -> String {
        n < 60 ? "\(n)\(Wording.unitGap)min" : DashboardWording.shortDuration(n)
    }

    private static func amount(_ measure: ExperimentMeasure, _ difference: Int) -> String {
        let n = abs(difference), up = difference > 0
        switch measure {
        case .restingHR: return "\(n)\(Wording.unitGap)bpm \(up ? "higher" : "lower")"
        case .hrv: return "\(n)\(Wording.unitGap)ms \(up ? "higher" : "lower")"
        case .inBed: return "\(minutes(n)) \(up ? "longer" : "shorter")"
        case .asleep: return "\(minutes(n)) \(up ? "more" : "less")"
        case .bedtime: return "\(minutes(n)) \(up ? "later" : "earlier")"
        case .felt: return up ? "more often" : "less often"
        }
    }

    /// The note of a row.
    static func note(_ measure: ExperimentMeasure, _ change: ExperimentChange) -> String {
        switch change.direction {
        case .aboutTheSame: return "about the same"
        case .notClear: return "no clear change"
        case .higher, .lower: return amount(measure, change.difference)
        }
    }

    /// What the reading does by `difference`; `again` when the sentence before named it.
    private static func does(_ measure: ExperimentMeasure, _ difference: Int, again: Bool = false) -> String {
        let much = amount(measure, difference)
        switch measure {
        case .restingHR: return (again ? "it" : "your resting heart rate") + " runs \(much)"
        case .hrv: return (again ? "it" : "your HRV") + " runs \(much)"
        case .inBed: return (again ? "they" : "your nights") + " run \(much)"
        case .asleep: return "you sleep \(much)"
        case .bedtime: return "you go to bed \(much)"
        case .felt: return "you feel Good or Great \(much)"
        }
    }

    /// Up to the word "as".
    private static func same(_ measure: ExperimentMeasure) -> String {
        switch measure {
        case .restingHR: return "your resting heart rate is about the same"
        case .hrv: return "your HRV is about the same"
        case .inBed: return "your nights are about as long"
        case .asleep: return "you sleep about as long"
        case .bedtime: return "you go to bed at about the same time"
        case .felt: return "you feel Good or Great about as often"
        }
    }

    private static func thing(_ measure: ExperimentMeasure) -> String {
        switch measure {
        case .restingHR: return "your resting heart rate"
        case .hrv: return "your HRV"
        case .inBed: return "the length of your nights"
        case .asleep: return "your time asleep"
        case .bedtime: return "your bedtime"
        case .felt: return "how you feel in the morning"
        }
    }

    private static func start(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// What the weekday check adds, with its step when there are two of them; the sentence of a single one has its note.
    /// The last step against the one before it is named when like days turn that round, because the rows then show a change
    /// that the days alike do not. Not when the last step has that note itself.
    static func basis(_ steps: [(name: ExperimentStepName, change: ExperimentChange)], begins: Int?, rise: ExperimentChange?) -> String? {
        guard steps.count > 1 else { return steps.first.flatMap { $0.change.onOneNight ? nil : $0.change.dayType?.basis } }
        // Where the steps don't line up nothing is claimed, so nothing holds.
        let zigzag = steps[0].change.named && begins == nil
        func small(_ text: String) -> String { text.prefix(1).lowercased() + text.dropFirst() }
        var lines = steps.compactMap { step -> String? in
            if step.change.onOneNight { return "\(start(step.name.phrase)), a single night decides the difference." }
            guard let check = step.change.dayType else { return nil }
            return check.note.map { "\(start(step.name.phrase)): \(small($0))" }
                ?? (zigzag ? nil : check.basis).map { "\(start(step.name.phrase)), \(small($0))" }
        }
        if steps[1].change.dayType?.verdict != .reversed, let check = rise?.dayType, check.verdict == .reversed, let note = check.note {
            lines.append("Between the last two rows: \(small(note))")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// The headline's words, one or two sentences, and the step where the change begins (0 is the first after the base),
    /// nil when nothing is named, the steps don't line up, or the nights don't show at which step it begins. `rise` is the
    /// last step against the one before it: without a change there too, none begins at the last one.
    static func story(_ measure: ExperimentMeasure, base: ExperimentStepName, steps: [(name: ExperimentStepName, change: ExperimentChange)],
                      rise: ExperimentChange?, values: [String], more: String) -> (sentence: String, begins: Int?) {
        guard let last = steps.last else { return ("", nil) }
        guard steps.count == 2 else { return two(measure, base: base, step: last, values: values) }
        let (a, b) = (steps[0], last)
        let zigzag = "The steps don't line up, so this is no clear answer."
        let unclear = "there is no clear change in \(thing(measure))"
        if !a.change.named, !b.change.named {
            let alike = "\(same(measure)) as \(base.phrase)", against = "\(unclear) against nights \(base.phrase)"
            if a.change.direction == b.change.direction {
                return ("\(start(a.name.phrase)) and \(b.name.phrase), \(a.change.direction == .aboutTheSame ? alike : against).", nil)
            }
            return ("\(start(a.name.phrase)), \(a.change.direction == .aboutTheSame ? alike : against). "
                    + "\(start(b.name.phrase)), \(b.change.direction == .aboutTheSame ? alike : against).", nil)
        }
        guard a.change.named else {
            let begins = rise?.direction == b.change.direction ? 1 : nil, alike = a.change.direction == .aboutTheSame
            let later = "\(start(b.name.phrase)), \(does(measure, b.change.difference, again: alike || measure == .restingHR || measure == .hrv))"
            if alike, begins != nil { return ("\(start(a.name.phrase)), \(same(measure)) as \(base.phrase). \(later).", begins) }
            return ("\(start(a.name.phrase)), \(alike ? "\(same(measure)) as \(base.phrase)" : unclear). \(later) than \(base.phrase).", begins)
        }
        let first = "\(start(a.name.phrase)), \(does(measure, a.change.difference)) than \(base.phrase)"
        guard b.change.named else {
            let same = b.change.direction == .aboutTheSame
            // The rows go back only when the last one is that much closer to the first again. Else it is just less sure.
            let back = rise.map { abs($0.difference) >= measure.floor && ($0.difference > 0) != (a.change.difference > 0) } ?? true
            return ("\(first), but \(b.name.phrase) \(same ? "about the same" : "there is no clear change")"
                    + (back ? ". \(zigzag)" : ", so this is no clear answer."), nil)
        }
        if a.change.direction != b.change.direction {
            return ("\(first), but \(b.name.phrase) \(amount(measure, b.change.difference)). \(zigzag)", nil)
        }
        let much = amount(measure, b.change.difference)
        switch rise?.direction {
        case b.change.direction:
            return ("\(first), and \(b.name.phrase) \(measure == .felt ? "even " : "")\(much). \(more)", 0)
        case .higher, .lower:
            return ("\(first), but \(b.name.phrase) the difference is smaller. \(zigzag)", nil)
        case .aboutTheSame:
            return ("\(first). \(start(b.name.phrase)), the change is about as big.", 0)
        case .notClear, nil:
            // Both differ from the first step. Whether the last one does more isn't clear, so nothing is said about it.
            if measure == .felt { return ("\(start(a.name.phrase)) and \(b.name.phrase), \(does(measure, b.change.difference)) than \(base.phrase).", 0) }
            return ("\(first), and \(b.name.phrase) \(much).", 0)
        }
    }

    private static func two(_ measure: ExperimentMeasure, base: ExperimentStepName, step: (name: ExperimentStepName, change: ExperimentChange),
                            values: [String]) -> (sentence: String, begins: Int?) {
        let after = start(step.name.phrase)
        switch step.change.direction {
        case .higher, .lower:
            return ("\(after), \(does(measure, step.change.difference)) than \(base.phrase).", 0)
        case .aboutTheSame:
            return ("\(after), \(same(measure)) as \(base.phrase).", nil)
        case .notClear:
            if step.change.onOneNight {
                return ("\(after), \(does(measure, step.change.difference)) than \(base.phrase), but a single night decides that.", nil)
            }
            guard let note = step.change.dayType?.note else {
                return ("\(after), \(does(measure, step.change.difference)) than \(base.phrase), but your nights differ by that much anyway.", nil)
            }
            let what = measure == .felt ? "You felt Good or Great on" : "\(measure.title) averaged"
            return ("\(what) \(values[1]) \(measure == .felt ? "mornings " : "")\(step.name.phrase) and \(values[0]) \(base.phrase). \(note)", nil)
        }
    }
}
