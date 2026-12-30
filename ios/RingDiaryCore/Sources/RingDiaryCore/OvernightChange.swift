import Foundation

/// One natural sentence or two on what changed overnight, next to the person's own usual, for the top of
/// Today: "You slept 32 minutes longer than your usual. Your resting heart rate was on the lower side of
/// your usual range." It reads numbers the app already shows (time asleep on the 28 days before, and the
/// usual ranges of the readings) and changes no score. General wellness wording only: it says where a
/// reading sits in the person's usual range and never what that means for their health.
public enum OvernightChange {
    /// A reading and the person's usual range for it (the page's own range), both optional.
    public struct Reading: Equatable, Sendable {
        public let value: Double?
        public let usual: ClosedRange<Double>?

        public init(value: Double?, usual: ClosedRange<Double>?) {
            self.value = value
            self.usual = usual
        }

        enum Place { case below, lowSide, middle, highSide, above }

        /// Where the value sits; nil without a value or a range.
        var place: Place? {
            guard let value, let usual else { return nil }
            if value < usual.lowerBound { return .below }
            if value > usual.upperBound { return .above }
            let width = usual.upperBound - usual.lowerBound
            guard width > 0 else { return .middle }
            let at = (value - usual.lowerBound) / width
            return at <= 0.25 ? .lowSide : (at >= 0.75 ? .highSide : .middle)
        }
    }

    /// Nights needed before time asleep is compared with a usual, and how far back they count.
    public static let minimumNights = 7
    public static let windowNights = 28
    /// A difference under this many minutes reads as "about as long as your usual".
    public static let sameMinutes = 15

    /// A night before the day shown: the day it ended on and its time asleep (nil when there was none).
    public struct Night: Equatable, Sendable {
        public let iso: String
        public let asleepMinutes: Int?

        public init(iso: String, asleepMinutes: Int?) {
            self.iso = iso
            self.asleepMinutes = asleepMinutes
        }
    }

    /// The sentence(s), or nil when there is nothing to compare with yet.
    /// - Parameters:
    ///   - day: the day shown.
    ///   - asleepMinutes: its night's time asleep.
    ///   - nights: the other nights the caller holds, in any order. Only nights that ended 1 to 28 calendar
    ///     days before `day` count, by date and before missing ones are dropped (as `UsualComparison`), so
    ///     a gap never pulls in an older night.
    public static func sentence(day: String, asleepMinutes: Int?, nights: [Night], restingHR: Reading,
                                hrv: Reading, temperature: Reading) -> String? {
        var parts: [String] = []
        if let line = sleepLine(day: day, asleepMinutes: asleepMinutes, nights: nights) { parts.append(line) }
        if let line = readingLine(restingHR: restingHR, hrv: hrv, temperature: temperature) { parts.append(line) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func sleepLine(day: String, asleepMinutes: Int?, nights: [Night]) -> String? {
        guard let delta = sleepDelta(day: day, asleepMinutes: asleepMinutes, nights: nights) else { return nil }
        if abs(delta) < sameMinutes { return "You slept about as long as your usual." }
        return "You slept \(duration(abs(delta))) \(delta > 0 ? "longer" : "less") than your usual."
    }

    /// Minutes asleep above (or, negative, below) the usual; nil with too few nights before.
    static func sleepDelta(day: String, asleepMinutes: Int?, nights: [Night]) -> Int? {
        guard let asleepMinutes, asleepMinutes > 0, let target = DayFormatters.parse(day) else { return nil }
        let earlier: [Int] = nights.compactMap { night in
            guard let minutes = night.asleepMinutes, minutes > 0, let date = DayFormatters.parse(night.iso)
            else { return nil }
            let daysBack = Int((target.timeIntervalSince(date) / 86_400).rounded())
            return (1...windowNights).contains(daysBack) ? minutes : nil
        }
        guard earlier.count >= minimumNights else { return nil }
        return asleepMinutes - UsualComparison.median(earlier)
    }

    /// "32 minutes", "1 hour", "1 hour 5 minutes", "2 hours 10 minutes".
    static func duration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        var words: [String] = []
        if h > 0 { words.append(h == 1 ? "1 hour" : "\(h) hours") }
        if m > 0 || h == 0 { words.append(m == 1 ? "1 minute" : "\(m) minutes") }
        return words.joined(separator: " ")
    }

    /// The readings worth a sentence: every one outside its usual range first (resting heart rate, HRV,
    /// skin temperature, in that order; those above and those below are both named), then a resting heart
    /// rate or HRV on one side of its range, else that all were in their usual range. Nil when no reading
    /// has a range yet.
    static func readingLine(restingHR: Reading, hrv: Reading, temperature: Reading) -> String? {
        let all: [(name: String, place: Reading.Place?)] = [
            ("resting heart rate", restingHR.place), ("HRV", hrv.place), ("skin temperature", temperature.place),
        ]
        let known = all.filter { $0.place != nil }
        guard !known.isEmpty else { return nil }
        let above = known.filter { $0.place == .above }.map(\.name)
        let below = known.filter { $0.place == .below }.map(\.name)
        switch (above.isEmpty, below.isEmpty) {
        case (false, true): return "Your \(list(above)) \(verb(above)) above your usual range."
        case (true, false): return "Your \(list(below)) \(verb(below)) below your usual range."
        case (false, false):
            // Both directions on one night: name both, so the line never tells half of it.
            return "Your \(list(above)) \(verb(above)) above your usual range and your \(list(below)) "
                + "\(verb(below)) below it."
        case (true, true): break
        }
        if let side = known.first(where: { $0.name != "skin temperature" && ($0.place == .lowSide || $0.place == .highSide) }) {
            return "Your \(side.name) was on the \(side.place == .lowSide ? "lower" : "higher") side of your usual range."
        }
        return known.count == 1 ? "Your \(known[0].name) was in your usual range."
                                : "Your overnight readings were in your usual range."
    }

    /// "HRV", "resting heart rate and HRV", "resting heart rate, HRV and skin temperature".
    static func list(_ names: [String]) -> String {
        guard names.count > 2 else { return names.joined(separator: " and ") }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    private static func verb(_ names: [String]) -> String { names.count == 1 ? "was" : "were" }
}
