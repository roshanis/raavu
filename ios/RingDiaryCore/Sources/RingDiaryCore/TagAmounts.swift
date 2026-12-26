import Foundation

// TagAmounts: how much, how many or how late, for a Daily tag that a personal experiment follows (docs/SCORES.md
// "Personal experiments"). A tap on the tag still means yes. The amount is one more tap, asked only while an experiment
// on that tag covers the day, and no other card reads it.

/// The amounts of one tag, least first, and how an experiment words them.
struct TagDial: Sendable {
    /// "How many drinks?"
    let question: String
    /// The amounts as on the buttons.
    let labels: [String]
    /// The amounts in day-tags.json, after the tag's id and a colon: "alcohol:2".
    let ids: [String]
    /// The three amounts as two steps, cut after the first or after the second.
    let afterFirst: (low: ExperimentStepName, high: ExperimentStepName)
    let afterSecond: (low: ExperimentStepName, high: ExperimentStepName)
    /// What the steps are compared with, after "than" and "as".
    let without: String
    /// Said when each step does more than the one before.
    let more: String
}

/// What the person said about one tag for a day.
public enum TagAnswer: Hashable, Sendable {
    /// Asked, and it did not happen.
    case no
    /// It happened: the amount's place in the dial (0 is the least), nil for a plain yes.
    case yes(Int?)
}

/// One button of the question.
public struct TagAmountChoice: Identifiable, Equatable, Sendable {
    public let answer: TagAnswer
    public let label: String

    public var id: String { label }
}

extension TagKind {
    var dial: TagDial {
        switch self {
        case .alcohol:
            return TagDial(question: "How many drinks?", labels: ["1", "2", "3 or more"], ids: ["1", "2", "3_or_more"],
                           afterFirst: (.init(row: "1 drink", phrase: "after one drink"),
                                        .init(row: "2 or more", phrase: "after two or more")),
                           afterSecond: (.init(row: "1 or 2 drinks", phrase: "after one or two drinks"),
                                         .init(row: "3 or more", phrase: "after three or more")),
                           without: "with none", more: "The more, the bigger the change.")
        case .lateCaffeine:
            return TagDial(question: "When was the last cup?", labels: ["Afternoon", "Evening", "Night"],
                           ids: ["afternoon", "evening", "night"],
                           afterFirst: (.init(row: "Afternoon", phrase: "after a last cup in the afternoon"),
                                        .init(row: "Evening or night", phrase: "after one in the evening or at night")),
                           afterSecond: (.init(row: "Afternoon or evening", phrase: "after a last cup in the afternoon or evening"),
                                         .init(row: "Night", phrase: "after one at night")),
                           without: "without late caffeine", more: "The later, the bigger the change.")
        case .lateMeal:
            return TagDial(question: "When did you eat?", labels: ["Before 8", "8 to 10", "After 10"],
                           ids: ["before_8", "8_to_10", "after_10"],
                           afterFirst: (.init(row: "Before 8", phrase: "after a late meal before 8"),
                                        .init(row: "8 or later", phrase: "after one at 8 or later")),
                           afterSecond: (.init(row: "Up to 10", phrase: "after a late meal up to 10"),
                                         .init(row: "After 10", phrase: "after one past 10")),
                           without: "without one", more: "The later, the bigger the change.")
        case .lateScreen:
            return TagDial(question: "How long?", labels: ["A little", "About an hour", "Longer"],
                           ids: ["little", "hour", "longer"],
                           afterFirst: (.init(row: "A little", phrase: "after a little late screen time"),
                                        .init(row: "About an hour or more", phrase: "after about an hour or more")),
                           afterSecond: (.init(row: "Up to about an hour", phrase: "after up to about an hour of late screen time"),
                                         .init(row: "Longer", phrase: "after more than about an hour")),
                           without: "with none", more: "The longer, the bigger the change.")
        case .workout:
            return TagDial(question: "How hard?", labels: ["Easy", "Medium", "Hard"], ids: ["easy", "medium", "hard"],
                           afterFirst: (.init(row: "Easy", phrase: "after an easy workout"),
                                        .init(row: "Medium or hard", phrase: "after a medium or hard one")),
                           afterSecond: (.init(row: "Easy or medium", phrase: "after an easy or medium workout"),
                                         .init(row: "Hard", phrase: "after a hard one")),
                           without: "without one", more: "The harder, the bigger the change.")
        case .morningWalk, .morningSunlight, .magnesium, .coldShower, .travel, .highStress, .restDay, .eveningWalk,
             .readingBeforeBed, .eveningMeditation:
            return TagDial(question: "How much?", labels: ["A little", "Some", "A lot"], ids: ["little", "some", "a_lot"],
                           afterFirst: (.init(row: "A little", phrase: "after a little"),
                                        .init(row: "Some or a lot", phrase: "after some or a lot")),
                           afterSecond: (.init(row: "A little or some", phrase: "after a little or some"),
                                         .init(row: "A lot", phrase: "after a lot")),
                           without: experimentWords.without, more: "The more, the bigger the change.")
        }
    }

    /// "How many drinks?"
    public var amountQuestion: String { dial.question }

    /// The answers in their order: "No", then the amounts, least first.
    public var amountChoices: [TagAmountChoice] {
        [TagAmountChoice(answer: .no, label: "No")]
            + dial.labels.enumerated().map { TagAmountChoice(answer: .yes($0.offset), label: $0.element) }
    }
}

extension DayTagLog {
    /// The id of an answer in day-tags.json. An older version of the app doesn't know it and keeps it as it is.
    static func answerID(_ answer: TagAnswer, for tag: TagKind) -> String? {
        switch answer {
        case .no: return tag.rawValue + ":no"
        case .yes(let step): return step.flatMap { tag.dial.ids.indices.contains($0) ? "\(tag.rawValue):\(tag.dial.ids[$0])" : nil }
        }
    }

    /// Every id that is an answer about a tag, not a tag itself.
    static let answerIDs: Set<String> = Set(TagKind.allCases.flatMap(answerIDs(for:)))

    static func answerIDs(for tag: TagKind) -> [String] {
        ([.no] + tag.dial.ids.indices.map { .yes($0) }).compactMap { answerID($0, for: tag) }
    }

    /// What was said about `tag` for `day`; nil when nothing was, also on a day with other tags. An amount without its
    /// tag counts for nothing: an older version of the app took the tag off and left it.
    public func answer(for tag: TagKind, on day: String) -> TagAnswer? {
        let ids = days[day] ?? []
        if ids.contains(tag.rawValue) {
            return .yes(tag.dial.ids.indices.last { Self.answerID(.yes($0), for: tag).map(ids.contains) == true })
        }
        return Self.answerID(.no, for: tag).map(ids.contains) == true || nothingCovers(tag, on: day) ? .no : nil
    }

    /// Whether "Nothing to tag" is on for `day` and says that `tag` did not happen: one that 0.7.0 saved doesn't for the
    /// tags it didn't offer.
    private func nothingCovers(_ tag: TagKind, on day: String) -> Bool {
        isNothing(on: day) && (!ExperimentFile.newTags.contains(tag) || days[day]?.contains(Self.newTagsShown) == true)
    }

    /// Whether `day` counts in an experiment on `tag`: the question about it was answered, or the day has an entry that can
    /// say whether it happened.
    public func counts(for tag: TagKind, on day: String) -> Bool {
        answer(for: tag, on: day) != nil || (hasEntry(day) && offers(tag, on: day))
    }

    /// The id that a tap on the card's tags adds to its day since 0.7.1, which has four more. An answer about one tag adds it
    /// only to a day with nothing in it. It stays with the day in a backup, and 0.7.0 keeps it as one it doesn't know.
    static let newTagsShown = "new_tags_shown"

    /// Whether the entry of `day` can say that `tag` did not happen. 0.7.0 didn't offer the four newest tags, so an entry it
    /// made says nothing about them.
    func offers(_ tag: TagKind, on day: String) -> Bool {
        guard ExperimentFile.newTags.contains(tag) else { return true }
        return !Set(days[day] ?? []).isDisjoint(with: [Self.newTagsShown, tag.rawValue] + Self.answerIDs(for: tag))
    }

    /// The days that can say whether `tag` happened.
    func offering(_ tag: TagKind) -> DayTagLog { DayTagLog(days: days.filter { offers(tag, on: $0.key) }) }

    /// Picks an answer for `tag`. An amount puts the tag on, and tapping it again leaves a plain yes. "No" takes the tag
    /// off, and tapping it again leaves the question open. It is about this tag alone, so a day that 0.7.0 saved says no more
    /// about the other new ones than before.
    public mutating func pick(_ answer: TagAnswer, for tag: TagKind, on day: String) {
        // "Nothing to tag" says so already.
        if answer == .no, nothingCovers(tag, on: day) { return }
        let was = days[day] ?? [], now = self.answer(for: tag, on: day)
        var ids = was.filter { ($0 != Self.nothing || answer == .no) && $0 != tag.rawValue && !Self.answerIDs(for: tag).contains($0) }
        if case .yes = answer { ids.append(tag.rawValue) }
        if now != answer, let id = Self.answerID(answer, for: tag) { ids.append(id) }
        if was.isEmpty || was.contains(Self.newTagsShown) { tapped(ids, on: day) } else { setIDs(ids, on: day) }
    }

    /// The amounts said for `day`, for the file of all days: "Alcohol: 3 or more", "Late meal: No".
    public func amounts(on day: String) -> [String] {
        TagKind.allCases.compactMap { tag in
            switch answer(for: tag, on: day) {
            case .no: return nothingCovers(tag, on: day) ? nil : "\(tag.label): No"
            case .yes(let step): return step.map { "\(tag.label): \(tag.dial.labels[$0])" }
            case nil: return nil
            }
        }
    }

    /// Whether an id is an entry of the day by itself: not an answer about one tag, or what a tap adds.
    static func isEntry(_ id: String) -> Bool { id != newTagsShown && !answerIDs.contains(id) }
}

/// A running experiment on the Daily tags card: its day, and the question about the amount.
public struct ExperimentAsk: Equatable, Identifiable, Sendable {
    public let tag: TagKind
    /// "Alcohol experiment · day 6 of 14", "No alcohol · day 6 of 14"
    public let line: String

    public var id: String { tag.rawValue }

    /// The experiments that have `day` among their days, one for each tag.
    public static func all(_ log: ExperimentLog, on day: String) -> [ExperimentAsk] {
        guard let number = IsoDay.days(day) else { return [] }
        var out: [ExperimentAsk] = []
        for e in log.experiments {
            guard let tag = e.habit.tag, let span = e.span, span.contains(number), !out.contains(where: { $0.tag == tag }) else { continue }
            out.append(ExperimentAsk(tag: tag, line: "\(e.mode == .habit ? e.title : tag.label + " experiment") · day \(e.dayText(number - span.lowerBound + 1))"))
        }
        return out
    }

    /// Whether the evening of `day` (18:00, when Today turns to its evening) has come at `minuteOfDay` of `today`, or is
    /// past.
    public static func asks(day: String, today: String, minuteOfDay: Int) -> Bool {
        day < today || (day == today && minuteOfDay >= TodayMoment.eveningMinute)
    }

    /// Whether the question is on the card: once it is answered or the tag is on, and for every day from its evening on
    /// (`evening`), so that a day without the habit is an answer too.
    public func isOpen(_ log: DayTagLog, on day: String, evening: Bool) -> Bool {
        evening || (log.answer(for: tag, on: day) != nil && !log.isNothing(on: day))
    }
}
