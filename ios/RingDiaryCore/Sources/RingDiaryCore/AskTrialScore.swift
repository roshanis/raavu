// AskTrialScore: how the Mac trial (tools/ask-trial) counts Apple Intelligence's suggestions. Here, not in the
// trial, so it is tested. Since 0.5.2 a typed question is answered only when it is on Ask's fixed list
// (`AskQuestions`); for one that is not, the model may only suggest the closest question on the list, which the
// person taps to ask. So the trial checks two things: every trial question on the list gets its right answer
// without any model, and the model's suggestions for the rest are right. A reply that fails, can't be read or
// comes later than the phone waits (`phoneSeconds`) is never counted right (Codex's review: the trial once passed
// with every model call failing).
import Foundation

public struct AskTrialScore: Equatable, Sendable {
    /// How long the phone waits for the model (`AskWriter.sortSeconds`): a slower reply is a failed one.
    public static let phoneSeconds = 12.0

    /// Questions on the list that get the right answer, no model involved.
    public var listRight = 0
    /// Questions on the list that get a wrong answer (a fault in the list; must be 0).
    public var listWrong = 0
    /// Questions off the list whose model reply leads to the right suggestion (or to none, for a "none" question).
    public var modelRight = 0
    /// Questions off the list whose model reply leads to a wrong suggestion, or none where one was wanted.
    public var modelWrong = 0
    /// Model calls that failed, timed out or came later than the phone waits.
    public var modelFailed = 0
    /// Model replies with no label in them.
    public var modelUnreadable = 0
    /// "none" questions that got a suggestion.
    public var noneSuggested = 0
    /// One line per wrong answer or suggestion.
    public var wrong: [String] = []

    public init() {}

    /// Counts one question: `want` is its label ("none" when Ask has no answer for it), `reply` the model's reply
    /// or nil when the call failed, `seconds` how long the reply took.
    public mutating func add(question: String, want: String, reply: String?, seconds: Double = 0) {
        let expected = AskRaavu.label(of: want)
        if let listed = AskQuestions.answer(question) {
            if listed == expected { listRight += 1 } else {
                listWrong += 1
                wrong.append("\(question) -> on the list as \(listed.label) (want \(want))")
            }
            return
        }
        guard let reply, seconds <= Self.phoneSeconds else { modelFailed += 1; return }
        let sorted = AskRaavu.sorted(of: reply)
        if sorted == .unreadable { modelUnreadable += 1; return }
        let suggested = AskQuestions.suggestion(for: question, model: sorted)
        if suggested == expected {
            modelRight += 1
        } else {
            modelWrong += 1
            if expected == nil { noneSuggested += 1 }
            wrong.append("\(question) -> \(reply.trimmingCharacters(in: .whitespacesAndNewlines)) (want \(want))")
        }
    }

    /// The Apple Intelligence gate: right for at least 41 of every 47 questions (on the list or by a right model
    /// suggestion), no question on the list answered wrong, and no suggestion for a question Ask has no answer for.
    public func gatePassed(total: Int) -> Bool {
        total > 0 && (listRight + modelRight) * 47 >= total * 41 && listWrong == 0 && noneSuggested == 0
    }
}
