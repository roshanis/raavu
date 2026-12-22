import Foundation

/// Plain wording for the Today screen. Wellness wording only: no medical words.
public enum Wording {
    /// The bands from docs/SCORES.md: 85 and up, 70 to 84, under 70.
    public enum Band: String, Sendable {
        case good = "Good"
        case fair = "Fair"
        case low = "Low"
        case none = "No score yet"
    }

    public static func band(_ score: Int?) -> Band {
        guard let s = score else { return .none }
        if s >= 85 { return .good }
        if s >= 70 { return .fair }
        return .low
    }

    /// The gap between a number and its unit in a length of time, and between its hours and minutes
    /// ("7 h 10 m", "0 m"): a no-break space, so "0 m" cannot read as "Om" and a length never wraps in
    /// the middle of a line.
    public static let unitGap = "\u{00A0}"

    /// 430 -> "7 h 10 m"
    public static func duration(minutes: Int?) -> String? {
        guard let m = minutes, m >= 0 else { return nil }
        return "\(m / 60)\(unitGap)h\(unitGap)\(String(format: "%02d", m % 60))\(unitGap)m"
    }

    /// A text that arrives already worded (the note and the score lines from the shared wording, the
    /// Mac's summary, a note stored by an earlier version), with every length of time in it spaced the
    /// way the phone's own are. The shared wording writes a length in two shapes, and these are the two
    /// that change: hours with minutes ("7h 54m" becomes "7 h 54 m") and hours alone ("7h+" becomes
    /// "7 h+", "7–9h" becomes "7–9 h"). Minutes alone ("45m") are not a shape it writes, and stay as they
    /// came. A length straight after a colon or a full stop is one too ("was:7h 54m"); a clock time or a
    /// decimal is not ("23:30h", "1.5.7h"). For display only: the shared and stored texts keep their
    /// form, which the Mac and the note's checks read. A text that is spaced already comes back unchanged.
    public static func spacedDurations(_ text: String) -> String {
        let before = #"(?<![\p{L}\p{N}])(?<!\d[.:])"#, after = #"(?![\p{L}\p{N}])"#
        return text
            .replacingOccurrences(of: before + #"(\d+)h (\d{1,2})m"# + after,
                                  with: "$1\(unitGap)h\(unitGap)$2\(unitGap)m", options: .regularExpression)
            .replacingOccurrences(of: before + #"(\d+(?:\.\d+)?)h"# + after,
                                  with: "$1\(unitGap)h", options: .regularExpression)
    }

    /// A worded text from the shared wording as the screen and VoiceOver give it: lengths spaced
    /// (`spacedDurations`) and times on the phone's clock (`ClockText.inText`). The text itself is kept as it came.
    public static func forScreen(_ text: String) -> String { ClockText.inText(spacedDurations(text)) }

    /// "2026-11-17 08:02" or "2026-11-17T08:02" with its time on the phone's clock and its date kept.
    public static func stampForScreen(_ stamp: String) -> String {
        ClockText.inText(stamp.replacingOccurrences(of: #"(\d)T(\d\d:\d\d)"#, with: "$1 $2", options: .regularExpression))
    }

    /// 12345 -> "12,345" (always with a comma, like the Mac's notes)
    public static func steps(_ n: Int?) -> String? {
        guard let n = n, n >= 0 else { return nil }
        var digits = Array(String(n))
        var out = ""
        while digits.count > 3 {
            out = "," + String(digits.suffix(3)) + out
            digits.removeLast(3)
        }
        return String(digits) + out
    }

    /// Who wrote the morning note, as the card says it. It never names a model.
    public static func noteAuthor(_ note: TodaySummary.Note) -> String {
        if note.writtenByClaude { return "Written on your Mac" }
        switch note.author {
        case TodaySummary.Note.phoneAuthor: return "From this phone"
        case TodaySummary.Note.phoneClaudeAuthor: return "Worded by Claude from this phone's facts"
        case TodaySummary.Note.phoneAppleAuthor: return "Worded on this phone by Apple Intelligence"
        default: return "Plain note from your Mac"
        }
    }

    /// The phone's texts for the Claude note's reason codes (the morning note spec, section 3.11): the
    /// Mac's texts where the code means the same on the phone (note_facts.py REASON_TEXT), and the
    /// phone's own for the rest. Nil for a code with no text: `ok` (the reply was used) and any code
    /// this version does not know.
    public static func noteReason(_ code: String) -> String? {
        if let name = noteCheckNames[code] {
            return "Claude's wording did not pass the safety check \"\(name)\", so the plain note is shown."
        }
        return noteReasonTexts[code]
    }

    /// Whether the person can do something about `code` (a key, credit, or the build's model setting):
    /// Today then shows its text under the note.
    public static func noteReasonIsActionable(_ code: String) -> Bool {
        actionableNoteReasons.contains(code)
    }

    static let actionableNoteReasons: Set<String> = [
        "key_missing", "key_rejected", "key_refused", "key_needs_workspace", "credit_needed", "model_unavailable",
        "model_not_set",
    ]

    /// The checks of a reply (3 to 16) and their names, as the Mac's texts say them.
    static let noteCheckNames: [String: String] = [
        "check_layout": "layout", "check_charset": "characters", "check_length": "length",
        "check_placeholder": "placeholders", "check_phrase": "fixed words", "check_binding": "sentence order",
        "check_number": "numbers", "check_meta": "error text", "check_medical": "health words",
        "check_judgement": "comparisons", "check_advice": "advice", "check_feeling": "feelings",
        "check_words": "word list", "check_final": "final",
    ]

    static let noteReasonTexts: [String: String] = [
        // The Mac's texts, unchanged.
        "none": "Nothing was sent to Claude for this note.",
        "nothing_to_send": "Last night's sleep record was missing, under 3 hours or over 16 hours, so nothing was sent.",
        "body_signals": "Today's note uses fixed wording, so nothing was sent.",
        "service_busy": "Claude was busy, so the plain note is shown.",
        "timeout": "Claude took too long, so the plain note is shown.",
        "empty_reply": "Claude's reply was empty.",
        "odd_reply": "Claude's reply could not be read.",
        "error_reply": "Claude reported a problem.",
        "declined": "Claude did not write a note that met the rules.",
        // The phone's own.
        "internal_error": "Something went wrong in this app's note code, so the plain note is shown.",
        "model_not_set": "This copy of the app has no note model set, so nothing was sent. Your Mac sets it when it installs the app.",
        "key_missing": "No key is saved on this iPhone, so nothing was sent.",
        "key_rejected": "Anthropic did not accept the key, so the plain note is shown. Paste a new key on the Ring tab, or switch the Claude note off.",
        "key_refused": "Anthropic refused this request for this key or account, so the plain note is shown. Check the account at platform.claude.com.",
        "key_needs_workspace": "This key can be used in more than one workspace. Make a new key at platform.claude.com, choose one workspace for it, and paste it on the Ring tab.",
        "credit_needed": "Your Anthropic credit has run out or needs attention, so the plain note is shown.",
        "model_unavailable": "Claude did not accept the note's model setting, so the plain note is shown. Your Mac can set a new one at the next install.",
        "usage_limit": "Anthropic's limit for this key was reached, so the plain note is shown.",
        "no_network": "This iPhone could not reach Claude, so the plain note is shown.",
        "interrupted": "The app left the screen while Claude was answering, so the plain note is shown.",
        "started": "The request did not finish, so the plain note is shown.",
        "recomputed": "The data for this day changed after Claude worded the note, so the plain note is shown.",
        "too_many_tests": "You have tried the test 5 times today. Try again tomorrow.",
    ]

    public static let notMedical = "For general wellness only. Not a medical device."
}

/// Wall-clock times as the Mac writes them ("2026-11-13T08:02", "2026-11-13 08:02", "2026-11-13").
public enum WallClock {
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var parsers: [String: DateFormatter] = [:]
        var shortDayFormatters: [String: DateFormatter] = [:]
    }

    private static let cache = Cache()
    private static let utc = TimeZone(identifier: "UTC")!
    private static let gregorian = Calendar(identifier: .gregorian)
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let formats = ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"]

    static func parser(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = posix
        f.calendar = gregorian
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    private static func cachedParser(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let key = format + "|" + timeZone.identifier + "|" + String(timeZone.secondsFromGMT())
        if let made = cache.parsers[key] { return made }
        let f = parser(format, timeZone)
        cache.parsers[key] = f
        return f
    }

    /// Runs `body` with the cached formatter for `format` in `timeZone`, under the cache's lock. `body` must
    /// not call back into `WallClock` and must not change the formatter.
    static func withParser<T>(_ format: String, _ timeZone: TimeZone, _ body: (DateFormatter) -> T) -> T {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return body(cachedParser(format, timeZone))
    }

    /// Read a Mac wall-clock time as a time in `timeZone` (the phone's own, by default).
    public static func date(_ text: String?, timeZone: TimeZone = .current) -> Date? {
        guard let text = text else { return nil }
        cache.lock.lock()
        defer { cache.lock.unlock() }
        for format in formats {
            if let d = cachedParser(format, timeZone).date(from: text) { return d }
        }
        return nil
    }

    /// "2026-11-13" -> "Fri 13" or "13 Fri", in the order of `locale`, for the 7-day chart.
    /// Falls back to the text itself.
    public static func shortDay(_ text: String, locale: Locale = .current) -> String {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        guard let d = cachedParser("yyyy-MM-dd", utc).date(from: String(text.prefix(10))) else { return text }
        let f: DateFormatter
        if let made = cache.shortDayFormatters[locale.identifier] {
            f = made
        } else {
            f = DateFormatter()
            f.locale = locale
            f.calendar = gregorian
            f.timeZone = utc
            f.setLocalizedDateFormatFromTemplate("EEE d")
            cache.shortDayFormatters[locale.identifier] = f
        }
        return f.string(from: d)
    }

    /// A time as the Mac writes it, "2026-11-13T08:02", in `timeZone`.
    public static func isoMinute(_ date: Date, timeZone: TimeZone = .current) -> String {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return cachedParser("yyyy-MM-dd'T'HH:mm", timeZone).string(from: date)
    }

    /// The day of `now` in `timeZone` as the app writes days, "2026-11-13" (`isoMinute`'s first ten
    /// characters).
    public static func today(timeZone: TimeZone = .current, now: Date = Date()) -> String {
        String(isoMinute(now, timeZone: timeZone).prefix(10))
    }

    /// "2026-11-13T08:02" -> "08:02"
    public static func clock(_ text: String?) -> String? {
        guard let text = text, text.count >= 16 else { return nil }
        let start = text.index(text.startIndex, offsetBy: 11)
        let end = text.index(start, offsetBy: 5)
        let slice = text[start..<end]
        let bytes = Array(slice.utf8)
        guard bytes.count == 5,
              bytes[0] >= 0x30 && bytes[0] <= 0x39,
              bytes[1] >= 0x30 && bytes[1] <= 0x39,
              bytes[2] == 0x3A,
              bytes[3] >= 0x30 && bytes[3] <= 0x39,
              bytes[4] >= 0x30 && bytes[4] <= 0x39 else { return nil }
        return String(slice)
    }
}

/// Is the summary from today, and how old is it?
public enum Freshness: Equatable, Sendable {
    case today
    case olderBy(days: Int)
    case unknown

    public static func of(_ summary: TodaySummary, now: Date = Date(), calendar: Calendar = .current) -> Freshness {
        guard let day = WallClock.date(summary.day, timeZone: calendar.timeZone) else { return .unknown }
        let a = calendar.startOfDay(for: day), b = calendar.startOfDay(for: now)
        let n = calendar.dateComponents([.day], from: a, to: b).day ?? 0
        return n <= 0 ? .today : .olderBy(days: n)
    }

    public var message: String? {
        switch self {
        case .today, .unknown:
            return nil
        case .olderBy(let days):
            let when = days == 1 ? "yesterday" : "\(days) days ago"
            return "This is from \(when). Your Mac hasn't made today's summary yet. It usually does after its \(ClockText.minute(8 * 60)) sync."
        }
    }
}
