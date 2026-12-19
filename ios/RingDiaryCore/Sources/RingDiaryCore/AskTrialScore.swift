// AskTrialScore: how the Mac trial (tools/ask-trial) counts Apple Intelligence's sorting. Here, not in the
// trial, so it is tested: a reply that fails or can't be read is never counted right, even when the phone's
// keyword fallback would get the question right (Codex's review of 0.5.2: the trial once passed with every model
// call failing). The fallback is counted on its own.
import Foundation

public struct AskTrialScore: Equatable, Sendable {
    /// Readable model replies that led to the right answer (or the right decline).
    public var modelRight = 0
    /// Readable model replies that led to a wrong answer.
    public var modelWrong = 0
    /// Model calls that failed (an error or a time-out).
    public var modelFailed = 0
    /// Model replies with no label in them.
    public var modelUnreadable = 0
    /// Questions Ask must decline that a readable model reply answered.
    public var noneAnswered = 0
    /// Questions the keywords alone (model off) get right.
    public var keywordsRight = 0
    /// One line per wrong model answer.
    public var wrong: [String] = []

    public init() {}

    /// Counts one question: `want` is its label ("none" for a decline), `reply` the model's reply or nil when the
    /// call failed.
    public mutating func add(question: String, want: String, reply: String?) {
        let expected = AskRaavu.label(of: want)
        if AskRaavu.understand(question, model: nil) == expected { keywordsRight += 1 }
        guard let reply else { modelFailed += 1; return }
        let sorted = AskRaavu.sorted(of: reply)
        if sorted == .unreadable { modelUnreadable += 1; return }
        if AskRaavu.understand(question, model: sorted) == expected {
            modelRight += 1
        } else {
            modelWrong += 1
            if expected == nil { noneAnswered += 1 }
            wrong.append("\(question) -> \(reply.trimmingCharacters(in: .whitespacesAndNewlines)) (want \(want))")
        }
    }

    /// The Apple Intelligence gate: a right, readable model reply for at least 41 of every 47 questions (at
    /// most 6 of the trial's 47 without one), and no question Ask must decline answered.
    public func gatePassed(total: Int) -> Bool {
        total > 0 && modelRight * 47 >= total * 41 && noneAnswered == 0
    }
}
