import Foundation

/// `OvernightChange`'s sentences for where they stand on Today: under Readiness.
/// - A resting heart rate or HRV that is outside its range alone says which direction that usually is.
/// - Under a high Readiness, on a night when everything the sentences name was off, what held the score up comes first.
///   Otherwise the number and the words seem to disagree.
///
/// A reading inside its range is as usual, so it gets no direction, and neither does skin temperature, which has no
/// better one. No score changes.
extension OvernightChange {
    /// `flagged`: the parts that the Readiness card names as outside their usual range (`ScoreBlock.flagged`).
    /// `learning`: the line above counts the nights learned, so there is no usual range to name yet.
    public static func sentence(readiness: Int?, parts: [(name: String, value: Int)], flagged: [String], basis: ScoreBasis?,
                                learning: Bool, day: String, asleepMinutes: Int?, nights: [Night],
                                restingHR: Reading, hrv: Reading, temperature: Reading) -> String? {
        let none = Reading(value: nil, usual: nil)
        // `off`: a higher resting heart rate or a lower HRV; nil in the middle of its range.
        let heart: [(part: String, name: String, place: Reading.Place?, off: Bool?)] = [
            ("resting_hr", "resting heart rate", restingHR.place, restingHR.place?.isHigh),
            ("hrv", "HRV", hrv.place, hrv.place?.isHigh.map { !$0 }),
        ]
        let outside = heart.filter { $0.place?.isOutside == true }
        let temperatureIsOutside = temperature.place?.isOutside == true
        var lines: [String] = []
        // For each thing the lines name, whether it was off.
        var named: [Bool] = []

        if let line = sleepLine(day: day, asleepMinutes: asleepMinutes, nights: nights),
           let minutes = sleepDelta(day: day, asleepMinutes: asleepMinutes, nights: nights) {
            lines.append(line)
            named.append(minutes <= -sameMinutes)
        }
        if outside.count == 1, let one = outside.first {
            // Not "better" beside the card's "Check ring fit": a 7-night average so far below its range that it costs points.
            let tooLow = one.part == "resting_hr" && one.off == false && isAverage(one.part, basis)
                && !flagged.contains(one.part) && parts.contains { $0.name == one.part && $0.value < 100 }
            lines.append("Your \(one.name) was \(one.place == .above ? "above" : "below") your usual range"
                + (tooLow ? "." : ", usually the \(one.off == true ? "less good" : "better") direction."))
        } else if outside.count == 2, let line = readingLine(restingHR: restingHR, hrv: hrv, temperature: none) {
            lines.append(line)
        }
        if outside.isEmpty, let line = readingLine(restingHR: restingHR, hrv: hrv, temperature: temperature) {
            lines.append(line)
            // It names a temperature outside its range, else the first of the two that leans to one side, else that
            // all was usual.
            named.append(temperatureIsOutside || heart.compactMap(\.off).first == true)
        } else {
            named += outside.map { $0.off == true }
            if temperatureIsOutside, let line = readingLine(restingHR: none, hrv: none, temperature: temperature) {
                lines.append(line)
                named.append(true)
            }
        }
        guard !lines.isEmpty else { return nil }
        // What the Readiness card or last night's own reading calls off isn't also what held the score up.
        let candidates = parts.filter { part in
            !flagged.contains(part.name) && !(temperatureIsOutside && part.name == "temperature")
                && !(heart.contains { $0.part == part.name && $0.off == true } && !isAverage(part.name, basis))
        }
        if !named.contains(false), let line = heldUp(readiness: readiness, parts: candidates, basis: basis) {
            lines.insert(line, at: 0)
        }
        let text = lines.joined(separator: " ")
        return learning ? text.replacingOccurrences(of: "your usual range", with: "your range so far") : text
    }

    /// "Your Sleep score and 7-night average of HRV held Readiness up.": one or two parts that are higher than the score
    /// (or full), those that gave the most points. Nil below 85, and when none of the three large parts is the first.
    static func heldUp(readiness: Int?, parts: [(name: String, value: Int)], basis: ScoreBasis?) -> String? {
        guard Wording.band(readiness) == .good, let readiness else { return nil }
        let points = { (part: (name: String, value: Int)) in (ScorePoints.weights[part.name] ?? 0) * part.value }
        // Equal isn't enough: both numbers are rounded, so such a part can have pulled the score down.
        let high = parts.enumerated().filter { $0.element.value > readiness || $0.element.value == 100 }.sorted { a, b in
            let (x, y) = (points(a.element), points(b.element))
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element.name)
        guard let first = high.first, ["resting_hr", "hrv", "sleep"].contains(first) else { return nil }
        let shown = high.prefix(2)
        var words = shown.filter { !isAverage($0, basis) }.map(heldUpName)
        let averages = shown.filter { isAverage($0, basis) }.map(heldUpName)
        if !averages.isEmpty {
            words.append("7-night average\(averages.count == 1 ? "" : "s") of \(averages.joined(separator: " and "))")
        }
        return "Your \(words.joined(separator: " and ")) held Readiness up."
    }

    /// Once the usual range is known, HRV and resting heart rate count as the average of the last 7 nights, which one night
    /// moves only a little. The words say so, since last night's own reading is named right after them.
    private static func isAverage(_ part: String, _ basis: ScoreBasis?) -> Bool {
        basis?.part(part).map(ScoreBasis.isRange) ?? false
    }

    private static func heldUpName(_ part: String) -> String {
        switch part {
        case "hrv": return "HRV"
        case "sleep": return "Sleep score"
        default: return ScorePoints.inSentence(DashboardWording.partLabel(part))
        }
    }
}

private extension OvernightChange.Reading.Place {
    var isOutside: Bool { self == .below || self == .above }

    /// Above the range or on its higher side; nil in its middle.
    var isHigh: Bool? {
        switch self {
        case .above, .highSide: return true
        case .below, .lowSide: return false
        case .middle: return nil
        }
    }
}
