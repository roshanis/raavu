import Foundation

// ExperimentStart: what the list says about a tag before an experiment on it starts (docs/SCORES.md "Personal
// experiments"): a first look at nights that are already on the phone, and how long to make it. It is shown for a tag
// once the person opened it, never for all of them: among many habits one would differ by chance.

public struct ExperimentStart: Equatable, Sendable {
    /// The last 28 days under the rules of an experiment.
    public let firstLook: String
    /// What an answer says under its rows, and that the experiment is on new days. Nil without an answer.
    public let firstLookNote: String?
    /// 14 or 28.
    public let suggestedDays: Int
    /// Why, nil when fewer than 14 of those days were tagged, with anything.
    public let lengthHint: String?

    static let shortDays = 14

    public init(_ tag: TagKind, log: DayTagLog, checkIns: MorningCheckInLog, days: [ExperimentDay], today: String, lastNightIn: Bool) {
        let back = PersonalExperiment.defaultDays, now = IsoDay.days(today) ?? 0
        let first = IsoDay.iso(now - back) ?? today, log = log.offering(tag)
        let found = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(tag), startDay: first, targetDays: back), log: log,
                                                 checkIns: checkIns, days: days, today: today, lastNightIn: lastNightIn)
        if let answer = found.headline {
            firstLook = answer.sentence
            firstLookNote = found.detailNote + " An experiment tests it on new days."
        } else {
            let n = found.habitNights
            firstLook = "\(n) \(n == 1 ? "night" : "nights") \(tag.experimentWords.after) and \(found.otherNights) "
                + "\(tag.experimentWords.without) are too few to compare."
            firstLookNote = nil
        }

        let last = (now - back..<now).compactMap(IsoDay.iso)
        let tagged = last.filter { if case .yes = log.answer(for: tag, on: $0) { return true } else { return false } }.count
        let least = ExperimentEvaluator.minNightsPerGroup
        let line = "You tagged \(tag.label) on \(tagged) of the last \(back) days"
        // A day with nothing tapped is on neither side. A shorter one should have about 5 nights on each.
        let without = last.filter { log.counts(for: tag, on: $0) }.count - tagged
        let isShort = min(tagged, without) >= 10
        suggestedDays = isShort ? Self.shortDays : back
        if tagged + without < Self.shortDays {
            lengthHint = nil
        } else if tagged < least {
            lengthHint = "\(line). An answer needs at least \(least) nights with it."
        } else if without < least {
            lengthHint = "\(line). An answer needs at least \(least) nights without it."
        } else {
            lengthHint = isShort ? "\(line), so \(Self.shortDays) days can be enough." : "\(line), so \(back) days is the better length."
        }
    }
}
