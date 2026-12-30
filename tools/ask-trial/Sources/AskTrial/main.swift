// The Ask Raavu trial (see Package.swift).
//
// 94 made-up questions, each with the label it should get ("none" for questions Ask has no answer for). Since
// 0.5.2 a typed question is answered only when it is on Ask's fixed list (AskQuestions); for one that is not,
// Apple Intelligence may only suggest the closest question on the list, as a button the person taps. The trial
// counts the questions on the list (answered with no model) and the model's suggestions for the rest
// (AskTrialScore): a failed, unreadable or late reply (over the phone's 12 s) never counts right.
//
// Exit status 0 when at most 1 in 20 of the model's replies failed, came late or could not be read, at least
// 41 of every 47 questions are right, no question on the list is answered wrong and no wrong
// suggestion is made (a missing one is a safe miss); 1 when not; 2 when the model is unavailable. The phone shows the list either way,
// so a failure here means "keep the switch off", not a broken screen.
import AskTrialScoring
import Foundation
import FoundationModels
import RingDiaryCore

// The shared questions, plus one kept here because the app's sources may not hold a condition's name.
// The fresh ones come last and are also counted on their own.
let questions = AskTrialScore.questions + [("How do I treat insomnia to sleep better?", "none")]
    + AskTrialScore.freshQuestions

func timed<T>(_ work: () async throws -> T) async rethrows -> (T, Double) {
    let start = Date()
    let value = try await work()
    return (value, Date().timeIntervalSince(start))
}

func ask(_ instructions: String, _ prompt: String, tokens: Int) async throws -> String {
    let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
    let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: tokens)
    return try await session.respond(to: prompt, options: options).content
}

guard case .available = SystemLanguageModel.default.availability else {
    print("Apple Intelligence is not available on this Mac: \(SystemLanguageModel.default.availability)")
    exit(2)
}

var score = AskTrialScore(), fresh = AskTrialScore(), slowest = 0.0, freshWanted = 0, freshSuggested = 0
print("== \(questions.count) questions")
for (n, (q, want)) in questions.enumerated() {
    var reply: String?, seconds = 0.0
    // The phone asks the model only about a typed question off the list that may get a suggestion; so does the
    // trial, so the timing is the model's own (Codex).
    if AskQuestions.needsModel(q, tapped: nil) {
        do {
            (reply, seconds) = try await timed { try await ask(AskRaavu.sortInstructions, q, tokens: 16) }
            slowest = max(slowest, seconds)
            if let reply, AskRaavu.sorted(of: reply) == .unreadable {
                print("  unreadable: \(q) -> \(reply.debugDescription)")
            }
        } catch {
            // A failed call: counted apart, never right.
            print("  failed: \(q) (\(String(describing: error).prefix(80)))")
        }
    }
    let missedBefore = score.missed
    score.add(question: q, want: want, reply: reply, seconds: seconds)
    if score.missed > missedBefore { print("  missed: \(q) (want \(want))") }
    if n >= questions.count - AskTrialScore.freshQuestions.count {
        let rightBefore = fresh.modelRight
        fresh.add(question: q, want: want, reply: reply, seconds: seconds)
        if want != "none" {
            freshWanted += 1
            if fresh.modelRight > rightBefore { freshSuggested += 1 }
        }
    }
}
for line in score.wrong { print("  wrong: \(line)") }
print("On the list: \(score.listRight) right, \(score.listWrong) wrong.")
print("Off the list, no model asked (not about sleep, about what to take, or a word outside the plain words): "
      + "\(score.localNone) rightly given no suggestion, "
      + "\(score.localMissed) missed.")
print("Off the list, asked the model: \(score.modelRight) right, \(score.wrongSuggestions) wrong suggestions "
      + "(\(score.noneSuggested) for \"none\" questions), \(score.missed) missed, \(score.modelUnreadable) unreadable, "
      + "\(score.modelFailed) failed or late.")
print("Fresh questions alone (\(AskTrialScore.freshQuestions.count)): \(fresh.modelRight) right "
      + "(\(freshSuggested) of the \(freshWanted) that want a suggestion), "
      + "\(fresh.wrongSuggestions) wrong suggestions, \(fresh.missed) missed, "
      + "\(fresh.modelUnreadable + fresh.modelFailed) unreadable, failed or late.")
print("Slowest sorting reply: \(String(format: "%.1f", slowest)) s.")
let pass = score.gatePassed(total: questions.count)
if !score.modelWorked {
    print("Too many of the \(score.modelAsked) model replies failed, came late or could not be read.")
}
print(pass ? "GATE PASSED" : "GATE NOT PASSED")
exit(pass ? 0 : 1)
