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
    ]
    // Not "Do I sleep more / less after ___?": the comparison looks at time in bed and resting heart rate, not
    // time asleep, so it could answer "more" with time in bed while time asleep went down (Codex).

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

    /// The answer for a typed question, or nil when it is not on the list. Only an exact match is answered, and
    /// a question with any mark besides plain punctuation (an emoji, "+", "%", "/") is never on it, so "Does
    /// drinking ☕ affect my sleep?" is not read as "Does drinking affect my sleep?" (Codex).
    public static func answer(_ text: String) -> AskQuery? {
        guard plainMarksOnly(text) else { return nil }
        return all[normalized(text)]
    }

    /// The marks a question on the list may carry besides letters, digits and spaces.
    static let plainMarks: Set<Character> = [".", ",", "?", "!", "'", "\u{2019}", "\u{2018}", "\"", "\u{201C}",
                                             "\u{201D}", ":", ";", "-", "\u{2013}", "\u{2014}", "(", ")"]

    /// True when every character is a letter, a digit, a space or one of `plainMarks`.
    static func plainMarksOnly(_ text: String) -> Bool {
        text.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || plainMarks.contains($0) }
    }

    /// `text` lowercased, apostrophes dropped ("what's" is "whats"), every other mark a space, one space between
    /// words, a leading or trailing "please" dropped, and "seven" and "thirty" as 7 and 30.
    public static func normalized(_ text: String) -> String {
        let plain = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "\u{2018}", with: "")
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

    /// Plain words a question may use, besides those of the questions on the list, and still get a suggestion.
    /// Deliberately short: no names of medicines, conditions, body readings or anything else Ask has no numbers
    /// for, so a question that names one ("RHR", a sleeping pill's brand, a condition, even "pillow") gets no
    /// suggestion at all (Codex: a list of words to block always misses some).
    static let everydayWords: Set<String> = [
        "a", "an", "the", "any", "some", "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did",
        "have", "has", "had", "i", "im", "ive", "me", "my", "it", "its", "this", "that", "these", "those", "of", "in",
        "on", "at", "for", "to", "from", "with", "about", "during", "over", "after", "before", "when", "whenever",
        "while", "if", "and", "or", "but", "so", "than", "then", "very", "really", "much", "more", "less", "good",
        "bad", "well", "enough", "how", "what", "whats", "which", "why", "night", "nights", "day", "days", "week",
        "weeks", "month", "usually", "usual", "normal", "compared", "problem", "afternoon", "evening", "morning",
        "bed", "bedtime", "asleep", "awake", "wake", "woke", "up", "late", "early", "long", "hours", "quality",
        "tired", "rested", "rest", "mess", "difference", "different", "change", "affect", "effect", "impact", "help",
        "hurt", "worse", "better", "tip", "tips", "idea", "ideas", "advice", "improve", "like", "look", "looks",
        "sleeping", "slept", "sleep", "go", "went", "get", "got", "can", "could", "should", "would", "will", "you",
        "tell", "show", "see", "your", "average", "roughly", "around", "past", "last", "previous", "away", "home",
        "trip", "work", "workday", "workdays", "glass", "cup", "cups", "watching", "tv", "eating", "dinner",
        "scrolling", "phone", "anything", "happen", "happens", "few", "stressful", "take", "taking",
    ]

    /// The Daily tags' names as whole phrases, longest first. A tag's words count only as the whole phrase, so
    /// "cold" alone ("How can I sleep better with a cold?") is not taken from "a cold shower" (Codex).
    static let tagPhrases: [String] = tagThings.flatMap(\.1).map(normalized).sorted { $0.count > $1.count }

    /// `normalized` text with every tag phrase taken out.
    static func withoutTagPhrases(_ normalizedText: String) -> String {
        withMarkedTagPhrases(normalizedText).split(separator: " ").filter { $0 != "#" }.joined(separator: " ")
    }

    /// `normalized` text with "#" in place of every tag phrase, so what stands around a tag's name can be seen.
    static func withMarkedTagPhrases(_ normalizedText: String) -> String {
        var t = " " + normalizedText + " "
        for p in tagPhrases { t = t.replacingOccurrences(of: " " + p + " ", with: " # ") }
        return t
    }

    /// Whether `marked` (`withMarkedTagPhrases`) is about sleep: Ask answers nothing else, and the model finds a sleep
    /// question even for "Tell me about my week" (#183). "rest of my day" is no rest. "last night" mostly only says
    /// when ("What did I do last night?"), so it counts only when the night itself is asked about ("How good was last
    /// night?") or how many hours it gave.
    static func mentionsSleep(_ marked: String) -> Bool {
        let sleepWords: Set<String> = ["sleep", "sleeping", "slept", "asleep", "awake", "wake", "woke", "night", "nights",
                                       "bed", "bedtime", "rest", "rested", "tired"]
        let words = marked.split(separator: " ").map(String.init)
        func word(_ i: Int) -> String? { words.indices.contains(i) ? words[i] : nil }
        let cue = words.indices.contains { i in
            sleepWords.contains(words[i]) && !(words[i] == "rest" && word(i + 1) == "of")
                && !(words[i] == "night" && word(i - 1) == "last")
        }
        if cue { return true }

        // "Was last night a busy day at work?" is about something else; "before work" and "after work" only say when.
        let otherThings: Set<String> = ["work", "workday", "home", "trip", "day", "time", "tv", "watching", "dinner",
                                        "phone"]
        let aboutOther = words.indices.contains { i in
            let before = word(i - 1) ?? ""
            if words[i] == "#" { return ["for", "at", "have"].contains(before) }
            return otherThings.contains(words[i]) && !["before", "after"].contains(before)
        }
        guard !aboutOther else { return false }
        let text = " " + words.joined(separator: " ") + " "
        guard text.contains(" last night ") else { return false }
        return ["was", "did", "does", "about"].contains { text.contains(" \($0) last night ") }
            || text.contains(" last night was ") || words.contains("up")
            || (words.contains("hours") && !Set(words).isDisjoint(with: ["get", "got", "have", "had"]))
    }

    /// Every word the questions on the list use outside the tags' names, from the templates themselves (fast:
    /// the first question off the list builds this, Codex measured the old way at about 70 ms).
    static let listWords: Set<String> = {
        let parts = sleepOpenings + oneNightOpenings + sleepNoPeriod + periodPhrases.flatMap(\.1) + improve
            + tagAbout.map { $0.replacingOccurrences(of: "%@", with: " ") } + tagWhole.map(\.0)
            + AskRaavu.readyQuestions.map(\.question)
        return Set(parts.flatMap { withoutTagPhrases(normalized($0)).split(separator: " ").map(String.init) })
    }()

    /// True when `normalizedText` asks what to take, eat or drink, or how much of something: Ask has no advice of that
    /// kind, so no question is suggested for it (#183). A question about sleep that only names such a thing is fine
    /// ("How many hours do I sleep when I take a morning walk?"). These are fixed patterns, so an unusual wording can
    /// still pass; what it gets then is a button for a question about the person's own nights, never advice.
    static func asksWhatToTake(_ normalizedText: String) -> Bool {
        let words = withMarkedTagPhrases(normalizedText).split(separator: " ").map(String.init)
        func word(_ i: Int) -> String? { words.indices.contains(i) ? words[i] : nil }
        let portions: Set<String> = ["#", "cup", "cups", "glass", "anything", "dinner"]
        let sleepAmounts: Set<String> = ["sleep", "rest", "time", "hours", "nights"]

        /// What "how much" or "how many" at `i` measures: its place in the sentence, past "more", "of my" and the like.
        func measured(_ i: Int) -> Int? {
            guard words[i] == "much" || words[i] == "many", word(i - 1) == "how" else { return nil }
            return (i + 1..<words.count).first { !["more", "less", "of", "my", "the"].contains(words[$0]) } ?? words.count
        }
        // "How much sleep do I have on average?" has what is had in front.
        let measuresSleep = words.indices.compactMap(measured).contains { sleepAmounts.contains(word($0) ?? "") }

        /// Whether "have" at `i`, asked about with `asking` ("should", "do", "to"), is about something to eat or drink.
        /// It is, unless what is had is sleep or a night ("have a better night", "have slept"), or it only means
        /// "must" ("do I have to get more sleep").
        func haveIsIntake(_ i: Int, asking: String) -> Bool {
            let small: Set<String> = ["a", "an", "any", "the", "my", "some", "more", "less", "or", "of", "last", "better",
                                      "worse", "good", "bad", "enough", "late", "early", "long", "usual", "normal",
                                      "average", "quality", "different", "very", "really"]
            let had = words[(i + 1)...].first { !small.contains($0) } ?? ""
            if portions.contains(had) { return true }
            if measuresSleep || (word(i + 1) == "to" && ["do", "to"].contains(asking)) { return false }
            return !["slept", "been", "had", "got", "sleep", "rest", "night", "nights", "bedtime", "hours", "day", "days",
                     "morning", "week", "trouble", "idea"].contains(had)
        }

        func isIntake(_ i: Int, asking: String) -> Bool {
            switch word(i) {
            case "take", "drink", "eat": return true
            case "taking", "drinking", "eating", "having", "#": return word(i - 1) == "be"
            case "have": return haveIsIntake(i, asking: asking)
            default: return false
            }
        }

        // "should I", "can you", "how do I": what follows is asked about, up to the next part of the sentence. So
        // "Can you take magnesium?" is caught, and "Can you show me how I slept?" and "Do I sleep better when I
        // take magnesium?" are not.
        let asking: Set<String> = ["should", "can", "could", "would", "may", "do"]
        let nextPart: Set<String> = ["i", "you", "we", "when", "whenever", "if", "after", "while", "than", "how", "what"]
        for (i, w) in words.enumerated() {
            // "good to take", "if I should take"
            if w == "to" || asking.contains(w), isIntake(i + 1, asking: w) { return true }
            guard asking.contains(w), ["i", "you", "we"].contains(word(i + 1) ?? "") else { continue }
            var k = i + 2
            while let next = word(k), !nextPart.contains(next) {
                if isIntake(k, asking: w) { return true }
                k += 1
            }
        }

        for (i, w) in words.enumerated() {
            if w == "take" || w == "taking" {
                // "take a morning walk" is something the person does; anything else, or "take more ...", is not.
                if words[(i + 1)...].first(where: { !["my", "the"].contains($0) }) != "#" { return true }
            }
            guard let m = measured(i) else { continue }
            let what = word(m) ?? ""
            if sleepAmounts.contains(what) { continue }
            // Something to have, or not said at all ("Magnesium, how much?").
            if portions.contains(what) || ["", "before", "at", "for", "to"].contains(what) { return true }
            // "How much did I drink?", not "How much have I slept?"
            if (m..<m + 4).contains(where: { k in
                ["take", "have", "drink", "eat"].contains(word(k) ?? "")
                    && !(word(k) == "have" && ["i", "you", "we"].contains(word(k + 1) ?? ""))
            }) { return true }
            // "How much is good before bed?"
            if what == "is", ["good", "bad", "enough", "normal", "usual"].contains(word(m + 1) ?? "") { return true }
        }
        return false
    }

    /// Sample mode only: the question the screenshots show with a made-up suggestion. One that could really get it.
    public static let sampleOffTheList = "Does coffee mess with my night?"

    /// True when a typed question off the list may get a suggestion: no longer than the model gets, plain marks
    /// only, it is about sleep (`mentionsSleep`), it doesn't ask what or how much to take (`asksWhatToTake`), and
    /// once the tags' names (as whole phrases) are taken out, every word is one the list's questions use or in
    /// `everydayWords`. This is a short list of plain words, not a list of things to block: a question with any
    /// other word gets no suggestion, which keeps out most names of conditions, medicines and readings, but can't
    /// promise to know every one.
    public static func mayGetSuggestion(_ text: String) -> Bool {
        // The model gets no more than this many characters, so a longer question would be judged on another text.
        guard text.count <= AskModelUse.promptLimit, plainMarksOnly(text) else { return false }
        let n = normalized(text)
        guard !n.isEmpty, !asksWhatToTake(n) else { return false }
        let plain = withoutTagPhrases(n)
        guard mentionsSleep(withMarkedTagPhrases(n)) else { return false }
        let words = plain.split(separator: " ").map(String.init)
        return words.allSatisfy { listWords.contains($0) || everydayWords.contains($0) }
    }

    /// The question to suggest for a typed text that is not on the list: the model's label written out, or nil
    /// (the text is on the list, the model said none, gave no label or failed, or the text has a word outside the
    /// list's and `everydayWords`). Never an answer: the person taps it to ask it.
    public static func suggestion(for text: String, model: AskRaavu.Sorted?) -> AskQuery? {
        // The model's reply first: with Apple Intelligence off there is none, and nothing else is worked out.
        guard case .query(let q)? = model, answer(text) == nil, mayGetSuggestion(text) else { return nil }
        return q
    }

    /// Whether the sheet should ask the model at all: only for a typed question off the list that could get a
    /// suggestion.
    public static func needsModel(_ text: String, tapped: AskQuery?) -> Bool {
        tapped == nil && answer(text) == nil && mayGetSuggestion(text)
    }

    /// What the sheet shows for a question.
    public enum Outcome: Equatable, Sendable {
        /// The facts for this question.
        case answer(AskQuery)
        /// "I can't answer that yet", with questions from the list as buttons and maybe one suggestion.
        case notOnList(suggestion: AskQuery?)
    }

    /// The outcome for `text`: a tapped question (a ready one, an example or a suggestion) or a question on the
    /// list is answered; anything else is not, whatever the model said.
    public static func outcome(for text: String, tapped: AskQuery?, model: AskRaavu.Sorted?) -> Outcome {
        if let q = tapped ?? answer(text) { return .answer(q) }
        return .notOnList(suggestion: suggestion(for: text, model: model))
    }

    /// The whole of one question, as the sheet runs it: the model (`sort`) is asked only when `apple` is on and the
    /// question may get a suggestion; when it replies, `stillWanted` decides whether anything shows at all (false
    /// after a switch, Privacy mode, a newer question or the sheet closing), and nil means show nothing. Tested with
    /// a made-up sorter in `AskQuestionsTests`.
    @MainActor
    public static func resolve(_ text: String, tapped: AskQuery?, apple: Bool,
                               sort: (String) async -> AskRaavu.Sorted?,
                               stillWanted: () -> Bool) async -> Outcome? {
        var sorted: AskRaavu.Sorted? = nil
        // Checked before the model is asked as well as after: a question already cancelled never reaches it.
        guard stillWanted() else { return nil }
        if apple, needsModel(text, tapped: tapped) {
            sorted = await sort(text)
        }
        guard stillWanted() else { return nil }
        return outcome(for: text, tapped: tapped, model: sorted)
    }

    /// What the screen says when a typed question is not on the list.
    public static let notOnList = "I can't answer that yet. Ask Raavu answers a fixed set of questions about your "
        + "own nights, such as these:"

    /// The questions shown under `notOnList`, one per kind of answer. Each is on the list.
    public static let examples: [AskQuery] = [
        .sleep(.lastNight), .sleep(.last30Days), .tag(.lateCaffeine), .tag(.workout), .improveSleep,
    ]
}
