// AskCheck: the check every answer Apple Intelligence words for Ask Raavu must pass before the iPhone shows it
// (the facts come from RingDiaryCore's AskRaavu; the model may only word them). It lives here, next to the
// morning note's own checks (NoteWording), and works the same way: a list of the words an answer may use.
import Foundation

public enum AskCheck {
    public enum Failure: String, Error, Equatable, Sendable {
        case empty, tooLong = "too_long", newNumber = "new_number", newWord = "new_word", noNumber = "no_number",
            negation, wrongUnit = "wrong_unit"
    }
    /// The longest worded answer shown.
    public static let maxCharacters = 700
    /// Words an answer may use besides those in the facts: joining words and plain nouns and verbs about
    /// nights. Words that say which way something went or how it compares (more, less, earlier, later,
    /// higher, lower, longer, shorter, better, same, different, not, no, after, before and the like) are
    /// left out on purpose, so they pass only where the facts hold them: an answer cannot turn "less" into
    /// "more" with a word of its own. A word outside both fails the check, as the morning note's own check
    /// does (`NoteWording.allowedWords`), so the model cannot bring in a word about health either.
    /// Not caught: an answer that keeps the facts' own words and numbers but puts two numbers in each
    /// other's places, or uses "more" and "less" the wrong way round where the facts hold both; "Show the
    /// numbers" sits under every worded answer for that reason.
    public static let allowedWords: Set<String> = [
        "a", "about", "across", "again", "against", "all", "also", "am", "an", "and", "any", "are", "around", "as",
        "at", "asleep", "average", "averaged", "bed", "bedtime", "be", "been", "being", "between", "both", "by",
        "can", "come", "compare", "compared", "comparing", "consider", "could", "data", "day", "days", "did", "do",
        "does", "each", "either", "else", "evening", "evenings", "every", "few", "for", "from", "fully",
        "generally", "get", "getting", "had", "has", "have", "help", "helps", "here", "hour", "hours", "how", "i",
        "idea", "if", "in", "into", "is", "it", "its", "just", "keep", "keeping", "last", "like", "likely",
        "little", "look", "looked", "looks", "m", "h", "bpm", "made", "makes", "many", "may", "maybe", "means",
        "might", "minute", "minutes", "morning", "mornings", "my", "next", "night", "nights", "notice", "noticed", "now",
        "of", "often", "on", "one", "or", "other", "others", "our", "out", "own", "overall", "past", "pattern",
        "per", "perhaps", "period", "recent", "recently", "recorded", "rest", "rested", "roughly", "routine", "saw",
        "see", "seem", "seems", "should", "show", "showed", "shows", "since", "slept", "sleep", "sleeping", "so",
        "some", "such", "than", "that", "the", "their", "them", "then", "there", "these", "they", "this", "those",
        "time", "times", "to", "together", "total", "tracker", "try", "trying", "typical", "typically", "usual", "usually", "was",
        "way", "we", "week", "weekend", "weekends", "weeks", "went", "were", "what", "when", "where", "whether",
        "which", "while", "with", "within", "woke", "wake", "waking", "worth", "would", "you", "your", "yours", "s",
        "t", "re", "ve", "ll", "d",
    ]

    /// The words of `text`: runs of ASCII letters, lowercased ("you're" gives "you" and "re").
    public static func words(_ text: String) -> [String] {
        var out: [String] = [], run = ""
        for ch in text.lowercased() {
            if ch.isASCII && ch.isLetter { run.append(ch) } else if !run.isEmpty { out.append(run); run = "" }
        }
        if !run.isEmpty { out.append(run) }
        return out
    }

    /// The words of `text` with a letter outside ASCII in them, whole and lowercased: runs of letters and
    /// marks of any script ("Dernière" gives "dernière", "ഉറക്കം" one word). ASCII-only words are `words`'.
    public static func otherWords(_ text: String) -> [String] {
        var out: [String] = [], run = "", other = false
        func end() {
            if other { out.append(run.lowercased()) }
            run = ""; other = false
        }
        for ch in text {
            let mark = ch.unicodeScalars.first.map {
                [.nonspacingMark, .spacingMark, .enclosingMark].contains($0.properties.generalCategory)
            } ?? false
            if ch.isLetter || mark {
                run.append(ch)
                if !ch.isASCII { other = true }
            } else {
                end()
            }
        }
        end()
        return out
    }

    /// The characters of `text` outside ASCII that are pictures or symbols ("💊", "⚠️", "→"): any with an
    /// emoji look (an emoji, or a mark such as "‼️", "⁉️" or "#️⃣" drawn as one with U+FE0F or the keycap
    /// U+20E3), and any other that is no letter, digit, white space, punctuation ("’", "–", "…") or lone
    /// mark or format character.
    public static func symbols(_ text: String) -> [Character] {
        text.filter { ch in
            guard !ch.isASCII else { return false }
            if ch.unicodeScalars.contains(where: {
                $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3
            }) { return true }
            if ch.isLetter || ch.isNumber || ch.isWhitespace || ch.isPunctuation { return false }
            return !ch.unicodeScalars.allSatisfy {
                [.nonspacingMark, .spacingMark, .enclosingMark, .format].contains($0.properties.generalCategory)
            }
        }
    }

    /// Every run of ASCII digits in `text`.
    public static func numbers(_ text: String) -> [String] {
        var out: [String] = [], run = ""
        for ch in text {
            if ch.isASCII && ch.isNumber { run.append(ch) } else if !run.isEmpty { out.append(run); run = "" }
        }
        if !run.isEmpty { out.append(run) }
        return out
    }
    /// Words that turn a sentence round. They pass only inside a sentence copied whole from the facts, so
    /// "Time in bed was not shorter" fails even when a fact's footer says "does not show".
    public static let negations: Set<String> = [
        "not", "no", "never", "nor", "none", "nothing", "neither", "nobody", "nowhere", "cannot", "t", "without",
    ]

    /// The quantities of `text`: runs of ASCII digits, joined across a ".", "," or ":" that sits between two
    /// digits ("6.52", "23:05", "7,500"), each digit group without its leading zeros ("07:14" -> "7:14"),
    /// with its unit: the first unit word among the next three words, before any digit or punctuation ("h",
    /// "m", "bpm", "%", "night", "day"; "hours", "minutes", "nights" and "days" count as "h", "m", "night" and
    /// "day"), or "date" for a month name, so "7 recorded nights" is a night count and "7 Dec" a date.
    public static func quantities(_ text: String) -> [(number: String, unit: String?)] {
        let chars = Array(text)
        var out: [(String, String?)] = []
        var i = 0
        while i < chars.count {
            guard chars[i].isASCII, chars[i].isNumber else { i += 1; continue }
            var groups: [String] = [], seps: [Character] = [], run = ""
            while i < chars.count {
                let c = chars[i]
                if c.isASCII, c.isNumber { run.append(c); i += 1; continue }
                if ".,:".contains(c), i + 1 < chars.count, chars[i + 1].isASCII, chars[i + 1].isNumber, !run.isEmpty {
                    groups.append(plain(run)); seps.append(c); run = ""; i += 1; continue
                }
                break
            }
            groups.append(plain(run))
            var number = groups[0]
            for (k, sep) in seps.enumerated() { number.append(sep); number += groups[k + 1] }
            // The unit: the first unit word or month among the next few words, before any digit or mark
            // ("7 recorded nights" is a night count, "7 Dec" a date, "20 of your 30 nights" neither).
            var j = i, unit: String? = nil, seen = 0
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            if j < chars.count, chars[j] == "%" { unit = "%" }
            while unit == nil, seen < unitLookahead, j < chars.count, chars[j].isASCII, chars[j].isLetter {
                var word = ""
                while j < chars.count, chars[j].isASCII, chars[j].isLetter { word.append(chars[j]); j += 1 }
                seen += 1
                let w = word.lowercased()
                if let u = unitNames[w] { unit = u } else if months.contains(w) { unit = "date" }
                while j < chars.count, chars[j] == " " || chars[j] == "\u{00A0}" || chars[j] == "\u{202F}" { j += 1 }
            }
            out.append((number, unit))
        }
        return out
    }
    /// How many words after a number may hold its unit ("7 recorded nights", "20 other nights").
    static let unitLookahead = 3
    static let months: Set<String> = [
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec", "january",
        "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
    ]
    static let unitNames: [String: String] = [
        "h": "h", "hr": "h", "hrs": "h", "hour": "h", "hours": "h",
        "m": "m", "min": "m", "mins": "m", "minute": "m", "minutes": "m",
        "bpm": "bpm", "%": "%",
        "night": "night", "nights": "night", "day": "day", "days": "day",
    ]

    /// `text` lowercased, every run of white space one space, for finding a fact sentence copied whole.
    static func flat(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The older whole-answer check (0.5.0 and 0.5.1): kept for the Mac trial's comparison and the chaos rules,
    /// but the app no longer shows a model-written number; it shows a lead checked by `checkLead` and then the
    /// facts as Raavu wrote them.
    /// The worded answer, trimmed, when it may be shown: not empty, not too long, every number one of the
    /// facts' own quantities ("07" and "7" count as the same; "6.52" is not "6" and "52"; no digits from
    /// other scripts), each with the same unit, or none, as somewhere in the facts, at least one number when the facts have one,
    /// every word from the facts (`lines`) or `allowedWords` (a word with a letter outside ASCII, or a
    /// picture or symbol, only when the facts hold it whole), and no negation outside a fact sentence copied
    /// whole. The question's words are not allowed: "Does
    /// travel change my sleep?" must not let "travel changed your sleep" through.
    public static func check(_ reply: String, lines: [String]) -> Result<String, Failure> {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        guard text.count <= maxCharacters else { return .failure(.tooLong) }
        // A digit from another script ("９") is a number the facts do not hold.
        if text.contains(where: { $0.isNumber && !$0.isASCII }) { return .failure(.newNumber) }
        let facts = lines.flatMap(quantities)
        let found = quantities(text)
        let factNumbers = Set(facts.map(\.number))
        guard found.allSatisfy({ factNumbers.contains($0.number) }) else { return .failure(.newNumber) }
        if !facts.isEmpty && found.isEmpty { return .failure(.noNumber) }
        // Every number with the unit after it (or none) exactly as somewhere in the facts: "52 h" and
        // "52 nights" fail where the facts say "52 m", "7 nights" fails where 7 is only "7 h", and a bare
        // "52" fails where 52 only ever has a unit.
        func key(_ q: (number: String, unit: String?)) -> String { q.number + " " + (q.unit ?? "-") }
        let pairs = Set(facts.map(key))
        if found.contains(where: { !pairs.contains(key($0)) }) { return .failure(.wrongUnit) }
        let known = allowedWords.union(lines.flatMap(words))
        if words(text).contains(where: { !known.contains($0) }) { return .failure(.newWord) }
        // `words` reads ASCII letters only, so a word in another script ("бессонница", "失眠") or alphabet
        // ("ｉｎｓｏｍｎｉａ") and a picture ("💊") pass only when the facts hold them whole (a month in the
        // phone's own language). Finding 3 in docs/CHAOS.md.
        let factOther = Set(lines.flatMap(otherWords)), factSymbols = Set(lines.flatMap(symbols))
        if otherWords(text).contains(where: { !factOther.contains($0) }) { return .failure(.newWord) }
        if symbols(text).contains(where: { !factSymbols.contains($0) }) { return .failure(.newWord) }
        // Negations only inside a fact sentence copied whole.
        var rest = flat(text)
        let sentences = lines.flatMap { $0.split(separator: ".", omittingEmptySubsequences: true) }
            .map { flat(String($0)) }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        for s in sentences where words(s).contains(where: negations.contains) {
            rest = rest.replacingOccurrences(of: s, with: " ")
        }
        if words(rest).contains(where: negations.contains) { return .failure(.negation) }
        return .success(text)
    }
    // MARK: the lead (0.5.2)

    /// The longest lead shown.
    public static let maxLeadCharacters = 240

    /// Words that say which way something went, how it compares or how good it was. A lead may use none of
    /// them, even where the facts hold them: the app's own sentences say that, with the numbers.
    public static let directionWords: Set<String> = [
        "more", "less", "fewer", "most", "least", "longer", "shorter", "long", "short", "earlier", "later",
        "early", "late", "higher", "lower", "high", "low", "better", "worse", "best", "worst", "good", "bad",
        "well", "poor", "poorly", "same", "different", "differ", "differs", "similar", "above", "below", "up",
        "down", "over", "under", "increase", "increased", "decrease", "decreased", "rose", "fell", "dropped",
        "gained", "lost", "extra", "enough", "steady", "regular", "irregular", "improved", "improve", "worsened",
        "much", "too", "slightly", "barely", "rested", "likely", "seems", "seem", "help", "helps",
    ]

    /// The lead Apple Intelligence may put before the app's own sentences, trimmed, when it may be shown: one
    /// or two short sentences with no number of any kind, no word that says which way anything went
    /// (`directionWords`), no negation, no word in another script and no picture, and every other word from
    /// `allowedWords` or the facts. The numbers, and every word about how they compare, are only ever the
    /// app's own sentences (`lines`), shown right after the lead, so the model cannot swap two numbers, put
    /// a number with the wrong measure or turn "less" into "more" (Codex's review of 0.5.1).
    public static func checkLead(_ reply: String, lines: [String]) -> Result<String, Failure> {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        guard text.count <= maxLeadCharacters else { return .failure(.tooLong) }
        if text.contains(where: { $0.isNumber }) { return .failure(.newNumber) }
        let ws = words(text)
        if ws.contains(where: negations.contains) { return .failure(.negation) }
        let known = allowedWords.union(lines.flatMap(words)).subtracting(directionWords)
        if ws.contains(where: { !known.contains($0) }) { return .failure(.newWord) }
        if !otherWords(text).isEmpty || !symbols(text).isEmpty { return .failure(.newWord) }
        // One or two sentences.
        let ends = text.filter { ".!?".contains($0) }.count
        if ends > 2 { return .failure(.tooLong) }
        return .success(text)
    }

    /// A run of digits without its leading zeros ("07" -> "7", "0" stays "0").
    static func plain(_ digits: String) -> String {
        let trimmed = digits.drop(while: { $0 == "0" })
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
}
