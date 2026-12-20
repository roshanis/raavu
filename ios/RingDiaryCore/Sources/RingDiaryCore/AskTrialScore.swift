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
    /// Questions off the list the phone rightly gives no suggestion without asking the model (a word outside the
    /// list's and the plain everyday words): counted apart, so the trial shows how many refusals the model made.
    public var localNone = 0
    /// Questions off the list that got a suggestion button for the wrong question (or any, for a "none"
    /// question). Must be 0: a wrong button is shown to the person.
    public var wrongSuggestions = 0
    /// Questions off the list that got no suggestion where one was wanted: a safe miss, within the error budget.
    public var missed = 0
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
        // A question that can't get a suggestion: the phone asks no model, and shows no button.
        let sorted: AskRaavu.Sorted?
        let asked = AskQuestions.needsModel(question, tapped: nil)
        if asked {
            guard let reply, seconds <= Self.phoneSeconds else { modelFailed += 1; return }
            sorted = AskRaavu.sorted(of: reply)
            if sorted == .unreadable { modelUnreadable += 1; return }
        } else {
            sorted = nil
        }
        let suggested = AskQuestions.suggestion(for: question, model: sorted)
        if suggested == expected {
            if asked { modelRight += 1 } else { localNone += 1 }
        } else if suggested == nil {
            missed += 1
        } else {
            wrongSuggestions += 1
            if expected == nil { noneSuggested += 1 }
            wrong.append("\(question) -> \(reply ?? "-") (want \(want))")
        }
    }

    /// The Apple Intelligence gate: right for at least 41 of every 47 questions (on the list, a right suggestion,
    /// or rightly none), no question on the list answered wrong, and no wrong suggestion button at all (Codex: a
    /// wrong topic must fail the gate, while a missing suggestion is a safe miss).
    public func gatePassed(total: Int) -> Bool {
        total > 0 && (listRight + modelRight + localNone) * 47 >= total * 41 && listWrong == 0 && wrongSuggestions == 0
    }
}
