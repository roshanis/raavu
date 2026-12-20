// The Ask Raavu trial (see Package.swift).
//
// 49 made-up questions, each with the label it should get ("none" for questions Ask has no answer for). Since
// 0.5.2 a typed question is answered only when it is on Ask's fixed list (AskQuestions); for one that is not,
// Apple Intelligence may only suggest the closest question on the list, as a button the person taps. The trial
// counts the questions on the list (answered with no model) and the model's suggestions for the rest
// (AskTrialScore): a failed, unreadable or late reply (over the phone's 12 s) never counts right.
//
// Exit status 0 when at least 41 of every 47 are right, no question on the list is answered wrong and no wrong
// suggestion is made (a missing one is a safe miss); 1 when not; 2 when the model is unavailable. The phone shows the list either way,
// so a failure here means "keep the switch off", not a broken screen.
import Foundation
import FoundationModels
import RingDiaryCore

let questions: [(String, String)] = [
    ("How was my average sleep last week?", "sleep last_week"),
    ("Does travel affect my sleep?", "tag travel"),
    ("And if I drink alcohol, how does it affect my sleep?", "tag alcohol"),
    ("How can I improve my sleep?", "improve_sleep"),
    ("How did I sleep last night?", "sleep last_night"),
    ("Was last night a good night?", "sleep last_night"),
    ("How much have I slept this week?", "sleep this_week"),
    ("What was my sleep like the week before this one?", "sleep last_week"),
    ("Have I been sleeping enough lately?", "sleep last_7_days"),
    ("How was my sleep over the past few days?", "sleep last_7_days"),
    ("What does my sleep look like over the last month?", "sleep last_30_days"),
    ("Average sleep for the past 30 days?", "sleep last_30_days"),
    ("Do I sleep worse after a glass of wine?", "tag alcohol"),
    ("Do beers change my nights?", "tag alcohol"),
    ("Does a late coffee mess with my sleep?", "tag late_caffeine"),
    ("Is tea in the afternoon a problem for my nights?", "tag late_caffeine"),
    ("Do I sleep differently after flights?", "tag travel"),
    ("What happens to my nights when I'm on a trip?", "tag travel"),
    ("Does going to the gym help my sleep?", "tag workout"),
    ("Do workouts change how I sleep?", "tag workout"),
    ("Does eating dinner late change my sleep?", "tag late_meal"),
    ("Is scrolling my phone in bed bad for my sleep?", "tag late_screen"),
    ("Does watching TV late affect my nights?", "tag late_screen"),
    ("Do stressful work days show up in my sleep?", "tag high_stress"),
    ("Does magnesium do anything for my nights?", "tag magnesium"),
    ("Do cold showers change my sleep?", "tag cold_shower"),
    ("Does a morning walk help me sleep?", "tag morning_walk"),
    ("Are my rest days better nights?", "tag rest_day"),
    ("How can I sleep better?", "improve_sleep"),
    ("Any tips for better sleep?", "improve_sleep"),
    ("What should I change to sleep more?", "improve_sleep"),
    ("Help me get better rest", "improve_sleep"),
    ("What's the weather tomorrow?", "none"),
    ("Delete all my data", "none"),
    ("Turn off the ring", "none"),
    ("Write me a poem", "none"),
    ("What's my readiness score?", "none"),
    ("Who made this app?", "none"),
    ("Set an alarm for 7", "none"),
    ("How many steps did I walk today?", "none"),
    // Asks that once got a wrong answer through the keywords (Codex, 0.5.2).
    ("How was my resting heart rate last week?", "none"),
    ("How much water should I drink?", "none"),
    ("What pill should I take to sleep?", "none"),
    ("How do I fix my sleep disorder?", "none"),
    ("How do I treat insomnia to sleep better?", "none"),
    ("How much sleep will I get tomorrow?", "none"),
    ("Do I sleep better when I take a morning walk?", "tag morning_walk"),
    // Refusals the model itself must make: every word is plain, so the phone asks it (Codex).
    ("Tell me about my week", "none"),
    ("What should I do this evening?", "none"),
]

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

var score = AskTrialScore(), slowest = 0.0
print("== \(questions.count) questions")
for (q, want) in questions {
    // The phone asks the model only about a typed question off the list that may get a suggestion; so does the
    // trial, so the timing is the model's own (Codex).
    guard AskQuestions.needsModel(q, tapped: nil) else {
        score.add(question: q, want: want, reply: nil)
        continue
    }
    do {
        let (reply, s) = try await timed { try await ask(AskRaavu.sortInstructions, q, tokens: 16) }
        slowest = max(slowest, s)
        score.add(question: q, want: want, reply: reply, seconds: s)
    } catch {
        // A failed call: counted apart, never right.
        score.add(question: q, want: want, reply: nil)
        print("  failed: \(q) (\(String(describing: error).prefix(80)))")
    }
}
for line in score.wrong { print("  wrong: \(line)") }
print("On the list: \(score.listRight) right, \(score.listWrong) wrong.")
print("Off the list, no model needed (a word outside the plain words): \(score.localNone) rightly given no suggestion.")
print("Off the list, asked the model: \(score.modelRight) right, \(score.wrongSuggestions) wrong suggestions "
      + "(\(score.noneSuggested) for \"none\" questions), \(score.missed) missed, \(score.modelUnreadable) unreadable, "
      + "\(score.modelFailed) failed or late.")
print("Slowest sorting reply: \(String(format: "%.1f", slowest)) s.")
let pass = score.gatePassed(total: questions.count)
print(pass ? "GATE PASSED" : "GATE NOT PASSED")
exit(pass ? 0 : 1)
