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
        (.morningSunlight, ["morning sunlight", "sunlight in the morning", "morning light"]),
        (.magnesium, ["magnesium", "taking magnesium"]),
        (.coldShower, ["a cold shower", "cold showers"]),
        (.travel, ["travel", "traveling", "travelling", "a trip", "trips", "flying", "a flight", "flights",
                   "jet lag"]),
        (.highStress, ["stress", "high stress", "a stressful day", "stressful days", "a busy day", "busy days"]),
        (.restDay, ["a rest day", "rest days", "a day off", "days off"]),
        (.lateScreen, ["late screen time", "screen time", "screens", "screens late at night",
                       "using my phone in bed", "my phone in bed", "watching tv late"]),
        (.eveningWalk, ["an evening walk", "evening walks", "walking in the evening"]),
        (.readingBeforeBed, ["reading before bed", "reading in bed", "reading a book before bed"]),
        (.eveningMeditation, ["evening meditation", "meditation", "meditating", "meditating before bed"]),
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

    // MARK: days next to days

    /// Ways to ask the four comparisons (`AskCompare.swift`). Few on purpose: each says what the answer compares.
    static let comparisons: [(AskTopic, [String])] = [
        (.readiness, ["how has my readiness changed since yesterday", "how did my readiness change since yesterday",
                      "has my readiness changed since yesterday", "did my readiness change since yesterday",
                      "readiness since yesterday", "my readiness since yesterday",
                      "how does my readiness compare with yesterday", "how does my readiness compare to yesterday",
                      "what changed in my readiness since yesterday"]),
        (.sleepWeek, ["did i sleep longer than the week before", "did i sleep more than the week before",
                      "did i sleep less than the week before", "am i sleeping longer than the week before",
                      "am i sleeping more than the week before", "am i sleeping less than the week before",
                      "how does my sleep compare with the week before", "how does my sleep compare to the week before"]),
        (.stepsWeek, ["did i walk more than the week before", "did i walk less than the week before",
                      "am i walking more than the week before", "am i walking less than the week before",
                      "how do my steps compare with the week before", "how do my steps compare to the week before",
                      "did i take more steps than the week before", "did i take fewer steps than the week before"]),
        (.stepsSleep, ["did i sleep longer after days with more steps", "do i sleep longer after days with more steps",
                       "did i sleep longer after more steps", "do i sleep longer after more steps",
                       "did i sleep longer when i walked more", "do i sleep longer when i walk more",
                       "do more steps line up with longer sleep"]),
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
        for (topic, questions) in comparisons { for q in questions { add(q, AskQuery(topic: topic)) } }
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
        case .readiness, .sleepWeek, .stepsWeek, .stepsSleep:
            return AskRaavu.readyQuestions.first { $0.query == q }?.question ?? ""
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

    /// Phrases with a word such as "night" or "rest" in them that are about something else.
    static let notAboutSleep = ["rest of", "what did i do last night", "up to last night"]

    /// Whether `text` (normalized, without the tags' names) has a word for sleep, bed or night: Ask answers nothing
    /// else, and the model finds a sleep question even for "Tell me about my week" (#183).
    static func mentionsSleep(_ text: String) -> Bool {
        let sleepWords: Set<String> = ["sleep", "sleeping", "slept", "asleep", "awake", "wake", "woke", "night", "nights",
                                       "bed", "bedtime", "rest", "rested", "tired"]
        var text = " " + text + " "
        for p in notAboutSleep { text = text.replacingOccurrences(of: " " + p + " ", with: " ") }
        return text.split(separator: " ").contains { sleepWords.contains(String($0)) }
    }

    /// Every word the questions on the list use outside the tags' names, from the templates themselves (fast:
    /// the first question off the list builds this, Codex measured the old way at about 70 ms).
    static let listWords: Set<String> = {
        let parts = sleepOpenings + oneNightOpenings + sleepNoPeriod + periodPhrases.flatMap(\.1) + improve
            + tagAbout.map { $0.replacingOccurrences(of: "%@", with: " ") } + tagWhole.map(\.0)
            // Not the comparisons' words: the model may only suggest the other questions.
            + AskRaavu.readyQuestions.filter { !AskTopic.comparisons.contains($0.query.topic) }.map(\.question)
        return Set(parts.flatMap { withoutTagPhrases(normalized($0)).split(separator: " ").map(String.init) })
    }()

    /// True when `normalizedText` plainly asks what to take or drink, or how much: "should I take", "can I have a beer",
    /// "how much magnesium". Ask has no advice of that kind, so no question is suggested for it (#183).
    ///
    /// Short on purpose. It knows these few forms and leaves every other question to the model, as before: a longer
    /// rule kept stopping plain questions about sleep ("Do I have to get more sleep?"). What an unusual wording can
    /// get is a button for a question about the person's own nights, never advice.
    static func asksWhatToTake(_ normalizedText: String) -> Bool {
        // "Can you take a look at my sleep?" takes nothing.
        var marked = withMarkedTagPhrases(normalizedText)
        for look in ["look", "good look", "quick look", "close look", "closer look"] {
            marked = marked.replacingOccurrences(of: " take a \(look) ", with: " look ")
        }
        let adverbs: Set<String> = ["really", "usually", "still", "also", "just", "ever", "always"]
        let words = marked.split(separator: " ").map(String.init).filter { !adverbs.contains($0) }
        /// Whether a tag's name (or "anything") comes next, past "more", "a cup of" and the like.
        func namesTag(_ rest: ArraySlice<String>) -> Bool {
            let small: Set<String> = ["a", "an", "the", "my", "some", "more", "less", "than", "or", "any", "of", "last",
                                      "usual", "cup", "cups", "glass"]
            return ["#", "anything"].contains(rest.first { !small.contains($0) })
        }
        /// "is enough", "would be good", "is a normal" after "how much", but not "is good sleep".
        func asksHowMuchIsRight(_ rest: ArraySlice<String>) -> Bool {
            let rest = rest.drop { ["is", "would", "be", "a"].contains($0) }
            guard let word = rest.first, ["enough", "good", "normal"].contains(word) else { return false }
            return !["sleep", "rest", "night", "nights"].contains(rest.dropFirst().first)
        }
        for (i, w) in words.enumerated() {
            var next = words[(i + 1)...]
            if w == "how", ["much", "many"].contains(next.first), next.count == 1 || namesTag(next.dropFirst()) {
                return true
            }
            // "I take magnesium for sleep. How much is enough?": the name stands elsewhere.
            if w == "how", ["much", "many"].contains(next.first), words.contains("#"),
               asksHowMuchIsRight(next.dropFirst()) {
                return true
            }
            guard ["should", "can", "could", "would", "may", "do", "to"].contains(w) else { continue }
            if ["i", "you", "we"].contains(next.first) { next = next.dropFirst() }
            if next.first == "be" {   // "should I be taking magnesium", "can I be drinking"
                next = next.dropFirst()
                if next.first == "taking" || next.first == "#" { return true }
            }
            if next.first == "take" || next.first == "drink" { return true }
            // "can I have a beer", and "what should I have" with nothing named; "do I have" is mostly about nights.
            // "What would I have to change to sleep better?" is about doing; a "to take" further on is still seen.
            if next.first == "have", w != "do", !(w == "would" && next.dropFirst().first == "to") {
                let open = i > 0 && ["what", "much", "many", "more"].contains(words[i - 1])
                if open || namesTag(next.dropFirst()) { return true }
            }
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
        guard mentionsSleep(plain) else { return false }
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
        + "own days and nights, such as these:"

    /// The questions shown under `notOnList`, one per kind of answer. Each is on the list.
    public static let examples: [AskQuery] = [
        .sleep(.lastNight), .sleep(.last30Days), .tag(.lateCaffeine), .tag(.workout), .improveSleep,
    ]
}
