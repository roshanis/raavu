import Foundation
import RingDiaryCore
import RingKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask Raavu's one job for Apple's on-device model (Apple Intelligence, iOS 26 and later): sort a typed
/// question into one of `AskRaavu`'s fixed labels. The model writes nothing the screen shows: the answer is
/// always `AskRaavu`'s own sentences (0.5.2). The model runs on the phone; nothing is sent anywhere. One fresh
/// session, plain text (never guided generation, which makes refusals more likely), greedy, with a time limit.
/// A failure returns nil and the caller falls back to the fixed keywords (`AskRaavu.understand`). A "none" from
/// the model is not a failure: Ask declines.
enum AskWriter {
    static let sortSeconds = 12.0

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

#if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func ask(instructions: String, prompt: String, tokens: Int) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: tokens)
        return try await session.respond(to: prompt, options: options).content
    }
#endif
}
