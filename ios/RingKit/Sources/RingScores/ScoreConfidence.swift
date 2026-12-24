// RingScores: how much of a Readiness score rests on readings, shown as one line on its card.
// Rules in docs/SCORES.md "How much data a Readiness score rests on". Phone only; the Mac's dashboard
// does not show it. No score changes because of it.
import Foundation

/// One line under the Readiness score when part of its weight had no reading. Nil when 85 % or more
/// of the weight had readings, while Readiness is calibrating (the calibrating pill says that), or with
/// no score.
public struct ScoreConfidence: Equatable, Sendable {
    public enum Level: String, Equatable, Sendable {
        case moderate, limited
    }

    public let level: Level
    /// Share of Readiness's weight (resting heart rate 25, HRV 25, temperature 15, sleep 25, activity
    /// balance 10) that had a reading, 0 to 100.
    public let coveragePercent: Int
    /// The contributors without a reading, in plain words, in Readiness's order.
    public let missing: [String]

    /// "Moderate data · Not counted: HRV and temperature." or "Limited data · Not counted: resting heart rate,
    /// HRV and temperature." A part can have a reading tonight and still not count, while it has no baseline.
    public var line: String {
        let names = ScoreConfidence.joined(missing)
        switch level {
        case .moderate: return "Moderate data \u{00B7} Not counted: \(names)."
        case .limited: return "Limited data \u{00B7} Not counted: \(names)."
        }
    }

    /// Readiness's weights, as in `Scores.readinessScore`.
    public static let readinessWeights: [(name: String, weight: Int)] = [
        ("resting_hr", 25), ("hrv", 25), ("temperature", 15), ("sleep", 25), ("activity_balance", 10),
    ]

    public static func readiness(score: Int?, parts: [ScorePart], calibrating: Bool) -> ScoreConfidence? {
        guard score != nil, !parts.isEmpty, !calibrating else { return nil }
        let have = Set(parts.map(\.name))
        let total = readinessWeights.reduce(0) { $0 + $1.weight }
        let covered = readinessWeights.filter { have.contains($0.name) }.reduce(0) { $0 + $1.weight }
        let pct = covered * 100 / total
        guard pct < 85 else { return nil }
        let missing = readinessWeights.filter { !have.contains($0.name) }.map { plainName($0.name) }
        return ScoreConfidence(level: pct >= 50 ? .moderate : .limited, coveragePercent: pct, missing: missing)
    }

    static func plainName(_ key: String) -> String {
        switch key {
        case "resting_hr": return "resting heart rate"
        case "hrv": return "HRV"
        case "temperature": return "temperature"
        case "sleep": return "last night's sleep"
        case "activity_balance": return "activity balance"
        default: return key
        }
    }

    static func joined(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }
}
