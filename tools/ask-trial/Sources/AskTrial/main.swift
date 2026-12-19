// The Ask Raavu trial (see Package.swift).
//
// 1. Sorting: 44 made-up questions, each with the label it should get ("none" for questions Ask does not
//    answer). Scores what the phone would do with the model's reply (AskRaavu.understand: a "none" declines,
//    words Ask has no numbers for decline). Counts right, wrong and declined, and how many the fixed keywords
//    get right on their own, since the phone falls back to them when the model is off.
// 2. Wording: each ready question's facts from the sample nights, a lead (no numbers) written 5 times each with the phone's
//    instructions; counts the replies that pass AskCheck.checkLead and the reason codes of the rest.
// 3. The phone's way: each ready question 4 times, a greedy reply and then up to two sampled ones, keeping
//    the first that passes; counts the answers that would show worded.
//
// Exit status 0 when at most 6 of 44 sort wrong, every "none" question is declined, and at least 13 of 16 answers show worded the phone's way,
// with no reply slower than 15 s and no answer slower than 30 s; 1 when not; 2 when the model is unavailable. The phone falls back to keywords and plain
// numbers either way, so a failure here means "keep the switch off", not a broken screen.
import Foundation
import FoundationModels
import RingDiaryCore
import RingKit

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

var right = 0, wrong = 0, declined = 0, keywordsRight = 0, slowest = 0.0, noneAnswered = 0
print("== Sorting \(questions.count) questions")
for (q, want) in questions {
    let expected = AskRaavu.label(of: want)
    if AskRaavu.understand(q, model: nil) == expected { keywordsRight += 1 }
    do {
        let (reply, s) = try await timed { try await ask(AskRaavu.sortInstructions, q, tokens: 16) }
        slowest = max(slowest, s)
        let got = AskRaavu.understand(q, model: AskRaavu.sorted(of: reply))
        if got == expected { right += 1 } else {
            wrong += 1
            if expected == nil { noneAnswered += 1 }
            print("  wrong: \(q) -> \(reply.trimmingCharacters(in: .whitespacesAndNewlines)) (want \(want))")
        }
    } catch {
        // A refused or failed reply: the phone falls back to the keywords.
        declined += 1
        if AskRaavu.understand(q, model: nil) == expected { right += 1 } else if expected == nil { noneAnswered += 1 }
        print("  declined: \(q) (\(String(describing: error).prefix(80)))")
    }
}
print("Sorting: \(right) right, \(wrong) wrong, \(declined) declined by the model. Questions Ask must decline "
      + "but answered: \(noneAnswered). Keywords alone: \(keywordsRight) right.")

let today = "2026-12-16"
let nights = AskRaavu.sampleNights(today: today)
let tags = AskRaavu.sampleTags(days: AskRaavu.sampleDays(today: today))
var passed = 0, total = 0
var reasons: [String: Int] = [:]
print("== Wording the 4 ready questions 5 times each")
for (question, query) in AskRaavu.readyQuestions {
    let facts = AskRaavu.facts(for: query, nights: nights, tags: tags, today: today, lastNightIn: true)
    let prompt = AskRaavu.wordPrompt(question: question, facts: facts)
    for k in 0..<5 {
        total += 1
        do {
            // The first try greedy, as the phone does; the rest with default sampling, to see the spread.
            let (reply, s) = try await timed { () async throws -> String in
                if k == 0 { return try await ask(AskRaavu.wordInstructions, prompt, tokens: 80) }
                let session = LanguageModelSession(model: SystemLanguageModel.default,
                                                   instructions: AskRaavu.wordInstructions)
                return try await session.respond(to: prompt, options: GenerationOptions(maximumResponseTokens: 80)).content
            }
            slowest = max(slowest, s)
            switch AskCheck.checkLead(reply, lines: facts.lines) {
            case .success(let text):
                passed += 1
                if k == 0 { print("  ok (\(query.label)): \(text)") }
            case .failure(let f):
                reasons[f.rawValue, default: 0] += 1
                var extra = ""
                if f == .newWord {
                    let known = AskCheck.allowedWords.union(facts.lines.flatMap(AskCheck.words)).subtracting(AskCheck.directionWords)
                    extra = " [words: \(Set(AskCheck.words(reply)).subtracting(known).sorted().joined(separator: ", "))]"
                }
                print("  \(f.rawValue)\(extra) (\(query.label)): \(reply.prefix(400))")
            }
        } catch {
            reasons["declined", default: 0] += 1
            print("  declined (\(query.label)): \(String(describing: error).prefix(80))")
        }
    }
}
print("Wording: \(passed) of \(total) passed. Others: \(reasons). Slowest reply: \(String(format: "%.1f", slowest)) s.")

// The phone's way: a greedy reply, then up to two sampled ones, keeping the first that passes.
var shown = 0, asked = 0, slowestAnswer = 0.0
print("== The phone's way: each ready question 4 times, up to 3 tries")
for (question, query) in AskRaavu.readyQuestions {
    let facts = AskRaavu.facts(for: query, nights: nights, tags: tags, today: today, lastNightIn: true)
    let prompt = AskRaavu.wordPrompt(question: question, facts: facts)
    for _ in 0..<4 {
        asked += 1
        let (ok, s) = await timed { () async -> Bool in
            for attempt in 0..<3 {
                let session = LanguageModelSession(model: SystemLanguageModel.default,
                                                   instructions: AskRaavu.wordInstructions)
                let options = attempt == 0
                    ? GenerationOptions(sampling: .greedy, maximumResponseTokens: 80)
                    : GenerationOptions(maximumResponseTokens: 80)
                guard let reply = try? await session.respond(to: prompt, options: options).content else { return false }
                if case .success = AskCheck.checkLead(reply, lines: facts.lines) { return true }
            }
            return false
        }
        slowestAnswer = max(slowestAnswer, s)
        if ok { shown += 1 }
    }
}
print("Phone's way: \(shown) of \(asked) worded answers shown. Slowest answer: \(String(format: "%.1f", slowestAnswer)) s.")
let pass = right >= questions.count - 6 && noneAnswered == 0 && shown >= 13 && slowest < 15 && slowestAnswer < 30
print(pass ? "GATE PASSED" : "GATE NOT PASSED")
exit(pass ? 0 : 1)
