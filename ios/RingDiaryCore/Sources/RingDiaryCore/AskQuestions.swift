import Foundation

// AskQuestions: the fixed list of questions Ask Raavu answers (0.5.2). A typed question is answered only when it is
// one of these, word for word, once case, punctuation, apostrophes, spacing, a leading or trailing "please" and
// the number words "seven" and "thirty" are set aside (`normalized`). Anything else is declined, with the
// questions Ask does answer shown as buttons. Nine review rounds showed that guessing what free text means from
// its words keeps letting wrong answers through ("Does exercise improve my sleep?" got tips, "When should I take
// magnesium?" got a comparison); a fixed list can't: every question on it is checked against its answer in
// `AskQuestionsTests`, and nothing off the list is answered.
//
// Apple Intelligence (when switched on) may suggest the closest question on the list for a typed question that
// is not on it (`suggestion`). The suggestion is a button with the question written out; nothing is answered until
// the person taps it, and then the tapped question is answered like any other on the list.

public enum AskQuestions {
    // MARK: periods

    /// The words that name each period inside a sleep question. "past week" is the last 7 days; "last week" is the
    /// calendar week before this one.
    static let periodPhrases: [(AskPeriod, [String])] = [
        (.lastNight, ["last night"]),
        (.thisWeek, ["this week", "so far this week"]),
        (.lastWeek, ["last week", "the week before this one"]),
        (.last7Days, ["in the last 7 days", "over the last 7 days", "the last 7 days", "last 7 days",
                      "in the past 7 days", "over the past 7 days", "the past 7 days", "past 7 days",
                      "in the past week", "over the past week", "the past week", "past week",
                      "lately", "recently", "in the last 7 nights", "over the last 7 nights", "the last 7 nights",
                      "last 7 nights"]),
        (.last30Days, ["in the last 30 days", "over the last 30 days", "the last 30 days", "last 30 days",
                       "in the past 30 days", "over the past 30 days", "the past 30 days", "past 30 days",
                       "in the past month", "over the past month", "the past month", "past month",
                       "in the last 30 nights", "over the last 30 nights", "the last 30 nights", "last 30 nights"]),
    ]

    /// Sleep questions over a period: each opening is followed by one of the period's words. The answer gives
    /// the time asleep and in bed (an average over more than one night), the bedtime and wake-up, and the usual.
    static let sleepOpenings = [
        "how did i sleep", "how was my sleep", "how has my sleep been", "how is my sleep",
        "how was my average sleep", "what was my average sleep", "average sleep", "my sleep",
        "how much did i sleep on average", "how long did i sleep on average",
        "what time did i go to bed", "when did i go to bed", "what was my bedtime", "what was my average bedtime",
        "when did i wake up", "what time did i wake up",
        "show me my sleep", "show my sleep",
    ]

    /// Openings asked about one night only: a total for one night is the night's own figure, never an average.
    static let oneNightOpenings = [
        "how much did i sleep", "how much sleep did i get", "how long did i sleep", "how many hours did i sleep",
        "how many hours of sleep did i get",
    ]

    /// Sleep questions with no period of their own: the last 7 days.
    static let sleepNoPeriod = [
        "how have i been sleeping", "how am i sleeping", "how is my sleep", "how is my sleep lately",
        "how was last night",
    ]

    // MARK: Daily tags

    /// How each tag is named. `things` fit "Does ___ change my sleep?" and "How did I sleep after ___?".
    static let tagThings: [(TagKind, [String])] = [
        (.lateCaffeine, ["late caffeine", "caffeine", "coffee", "tea", "late coffee", "a late coffee", "a coffee",
                         "coffee late in the day", "caffeine late in the day", "an energy drink", "energy drinks",
                         "drinking coffee", "drinking tea"]),
        (.alcohol, ["alcohol", "drinking alcohol", "drinking", "a drink", "drinks", "wine", "a glass of wine",
                    "beer", "a beer", "beers"]),
        (.lateMeal, ["a late meal", "late meals", "eating late", "a late dinner", "late dinners", "eating dinner late"]),
        (.workout, ["a workout", "workouts", "exercise", "exercising", "working out", "the gym", "going to the gym",
                    "a run", "running"]),
        (.morningWalk, ["a morning walk", "morning walks", "walking in the morning"]),
        (.magnesium, ["magnesium", "taking magnesium"]),
        (.coldShower, ["a cold shower", "cold showers"]),
        (.travel, ["travel", "traveling", "travelling", "a trip", "trips", "flying", "a flight", "flights",
                   "jet lag"]),
        (.highStress, ["stress", "high stress", "a stressful day", "stressful days", "a busy day", "busy days"]),
        (.restDay, ["a rest day", "rest days", "a day off", "days off"]),
        (.lateScreen, ["late screen time", "screen time", "screens", "screens late at night",
                       "using my phone in bed", "my phone in bed", "watching tv late"]),
    ]

    /// "Does ___ change my sleep?" and the like: the answer compares the nights after tagged days with the others.
    static let tagAbout = [
        "does %@ change my sleep", "how does %@ change my sleep", "do %@ change my sleep",
        "does %@ affect my sleep", "how does %@ affect my sleep", "do %@ affect my sleep",
        "does %@ help my sleep", "do %@ help my sleep", "does %@ improve my sleep", "do %@ improve my sleep",
        "does %@ hurt my sleep", "do %@ hurt my sleep", "does %@ make my sleep worse", "do %@ make my sleep worse",
        "what does %@ do to my sleep", "what do %@ do to my sleep",
        "does %@ change my nights", "do %@ change my nights", "does %@ affect my nights", "do %@ affect my nights",
        "how do i sleep after %@", "how did i sleep after %@", "how is my sleep after %@",
        "how was my sleep after %@", "my sleep after %@",
        "do i sleep better after %@", "do i sleep worse after %@", "do i sleep differently after %@",
        "do i sleep less after %@", "do i sleep more after %@",
    ]

    /// Said only one way, from the owner's first questions (2026-12-16).
    static let tagWhole: [(String, TagKind)] = [
        ("and if i drink alcohol how does it affect my sleep", .alcohol),
        ("if i drink alcohol how does it affect my sleep", .alcohol),
    ]

    // MARK: ideas

    /// Ways to ask for ideas to sleep better: the answer names what stands out in the person's own nights and
    /// picks from Raavu's fixed ideas.
    static let improve = [
        "how can i sleep better", "how could i sleep better", "how do i sleep better", "how to sleep better",
        "how can i improve my sleep", "how do i improve my sleep", "how to improve my sleep",
        "how can i get better sleep", "how do i get better sleep", "how can i get more sleep",
        "how can i sleep more", "what can i do to sleep better", "what can i do to improve my sleep",
        "what can i change to sleep better", "what should i change to sleep better", "help me sleep better",
        "tips for better sleep", "any tips for better sleep", "sleep tips", "give me a sleep tip",
        "give me sleep tips", "ideas to sleep better", "any ideas to sleep better",
    ]

    // MARK: the list

    /// Every question on the list, as `normalized` writes it, and its answer.
    public static let all: [String: AskQuery] = {
        var out: [String: AskQuery] = [:]
        func add(_ q: String, _ a: AskQuery) {
            let n = normalized(q)
            precondition(out[n] == nil || out[n] == a, "two answers for \(n)")
            out[n] = a
        }
        for (period, phrases) in periodPhrases {
            for phrase in phrases {
                for opening in sleepOpenings { add(opening + " " + phrase, .sleep(period)) }
                if period == .lastNight {
                    for opening in oneNightOpenings { add(opening + " " + phrase, .sleep(period)) }
                }
            }
        }
        for q in sleepNoPeriod {
            add(q, q.contains("last night") ? .sleep(.lastNight) : .sleep(.last7Days))
        }
        for (tag, things) in tagThings {
            for thing in things {
                for form in tagAbout { add(form.replacingOccurrences(of: "%@", with: thing), .tag(tag)) }
            }
        }
        for (q, tag) in tagWhole { add(q, .tag(tag)) }
        for q in improve { add(q, .improveSleep) }
        for r in AskRaavu.readyQuestions { add(r.question, r.query) }
        return out
    }()

    /// The answer for a typed question, or nil when it is not on the list. Only an exact match is answered.
    public static func answer(_ text: String) -> AskQuery? {
        all[normalized(text)]
    }

    /// `text` lowercased, apostrophes dropped ("what's" is "whats"), every other mark a space, one space between
    /// words, a leading or trailing "please" dropped, and "seven" and "thirty" as 7 and 30.
    public static func normalized(_ text: String) -> String {
        let plain = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "'", with: "")
        var words = String(plain.map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ").map(String.init)
        if words.first == "please" { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        words = words.map { $0 == "seven" ? "7" : $0 == "thirty" ? "30" : $0 }
        return words.joined(separator: " ")
    }

    // MARK: suggestions and the decline

    /// The question written out for an answer, as the "Did you mean" button and the examples show it. Every one is
    /// on the list (`AskQuestionsTests`).
    public static func written(_ q: AskQuery) -> String {
        switch q.topic {
        case .sleep:
            switch q.period ?? .last7Days {
            case .lastNight: return "How did I sleep last night?"
            case .thisWeek: return "How did I sleep this week?"
            case .lastWeek: return "How did I sleep last week?"
            case .last7Days: return "How did I sleep in the last 7 days?"
            case .last30Days: return "How did I sleep in the last 30 days?"
            }
        case .tag:
            let thing = tagThings.first { $0.0 == (q.tag ?? .travel) }?.1.first ?? "travel"
            return "Does " + thing + " change my sleep?"
        case .improveSleep:
            return "How can I sleep better?"
        }
    }

    /// Word stems after which no question is suggested: Ask has nothing to say about medicines, named conditions
    /// or the heart, and a suggestion next to them could read as if it had.
    static let noSuggestionStems = ["insomn", "apne", "apnoe", "narcolep", "diagno", "sympt", "disorder", "medic",
                                    "pill", "prescri", "drug", "dose", "dosag", "melaton", "supplement", "doctor",
                                    "cure", "heart", "pulse", "blood", "oxygen", "pregnan"]

    /// The question to suggest for a typed text that is not on the list: the model's label written out, or nil
    /// (the text is on the list, the model said none, gave no label, failed, or the text names a medicine,
    /// condition or the heart). Never an answer: the person taps it to ask it.
    public static func suggestion(for text: String, model: AskRaavu.Sorted?) -> AskQuery? {
        guard answer(text) == nil, case .query(let q)? = model else { return nil }
        let n = normalized(text)
        if noSuggestionStems.contains(where: { n.contains($0) }) { return nil }
        return q
    }

    /// What the screen says when a typed question is not on the list.
    public static let notOnList = "I can't answer that yet. Ask Raavu answers a fixed set of questions about your "
        + "own nights, such as these:"

    /// The questions shown under `notOnList`, one per kind of answer. Each is on the list.
    public static let examples: [AskQuery] = [
        .sleep(.lastNight), .sleep(.last30Days), .tag(.lateCaffeine), .tag(.workout), .improveSleep,
    ]
}
