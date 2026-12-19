import Foundation
import RingDiaryCore
import RingKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask Raavu's two small jobs for Apple's on-device model (Apple Intelligence, iOS 26 and later): sort a
/// typed question into one of `AskRaavu`'s fixed labels, and write a short lead with no numbers for the facts,
/// which the screen shows after it as Raavu wrote them. The model runs
/// on the phone; nothing is sent anywhere. Each job is one fresh session, plain text (never guided generation,
/// which makes refusals more likely), with a time limit. Sorting is greedy; wording tries greedy first and then up
/// to two sampled replies, keeping the first that passes `AskCheck.checkLead`. Every failure returns nil, and the caller
/// falls back to the fixed keywords and the plain facts (`AskRaavu.understand`, `AskFacts.plain`). A "none" from
/// the model is not a failure: Ask declines.
enum AskWriter {
    static let sortSeconds = 12.0
    static let wordSeconds = 20.0

    static var available: Bool { AppleNoteWriter.availability() == .available }

    /// What the model made of `text`, or nil when the model is unavailable or fails. A "none" reply comes back as
    /// `.declined`, so the caller can tell a refusal from a missing model.
    static func sort(_ text: String) async -> (sorted: AskRaavu.Sorted?, reason: String) {
#if canImport(FoundationModels)
        guard #available(iOS 26.0, *), available else { return (nil, "model_unavailable") }
        do {
            let reply = try await AppleNoteWriter.withTimeout(sortSeconds) {
                try await ask(instructions: AskRaavu.sortInstructions, prompt: String(text.prefix(300)), tokens: 16)
            }
            return (AskRaavu.sorted(of: reply), "ok")
        } catch is AppleNoteWriter.TimedOut {
            return (nil, "timeout")
        } catch {
            return (nil, AppleNoteWriter.reasonCode(error))
        }
#else
        return (nil, "model_unavailable")
#endif
    }

    /// Wording tries: one greedy reply, then sampled ones, all within `wordSeconds`. The first that passes the
    /// check is shown.
    static let wordTries = 3

    /// The lead, already through `AskCheck.checkLead`, or nil. It holds no number; the facts follow it on screen.
    static func word(question: String, facts: AskFacts) async -> String? {
#if canImport(FoundationModels)
        guard #available(iOS 26.0, *), available else { return nil }
        let prompt = AskRaavu.wordPrompt(question: question, facts: facts)
        let lines = facts.lines
        // One limit for all the tries together, so the plain facts never wait longer than wordSeconds.
        return try? await AppleNoteWriter.withTimeout(wordSeconds) { () async throws -> String? in
            for attempt in 0..<wordTries {
                let reply = try await ask(instructions: AskRaavu.wordInstructions, prompt: prompt, tokens: 80,
                                          greedy: attempt == 0)
                if let shown = try? AskCheck.checkLead(reply, lines: lines).get() { return shown }
            }
            return nil
        }
#else
        return nil
#endif
    }

#if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func ask(instructions: String, prompt: String, tokens: Int, greedy: Bool = true) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        let options = greedy
            ? GenerationOptions(sampling: .greedy, maximumResponseTokens: tokens)
            : GenerationOptions(maximumResponseTokens: tokens)
        return try await session.respond(to: prompt, options: options).content
    }
#endif
}
