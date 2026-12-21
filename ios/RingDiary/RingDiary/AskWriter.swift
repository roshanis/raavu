import Foundation
import RingDiaryCore
import RingKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask Raavu's one job for Apple's on-device model (Apple Intelligence, iOS 26 and later): for a typed question
/// that is not on Ask's fixed list, sort it into one of `AskRaavu`'s labels so the sheet can suggest the closest
/// question on the list (`AskQuestions.suggestion`). The model answers nothing and writes nothing the screen
/// shows (0.5.2). The model runs on the phone; nothing is sent anywhere. One fresh session, plain text (never
/// guided generation, which makes refusals more likely), greedy, with a time limit. A failure or a "none" means
/// no suggestion.
enum AskWriter {
    static let sortSeconds = 12.0

    /// Whether the model can run now, as the phone reads it. Whether Ask asks it is `AskModelUse` (RingDiaryCore).
    static var availability: AppleModelAvailability { AppleModel.availability() }
    static var available: Bool { availability == .available }

    /// What the model made of `text`, or nil when the model is unavailable or fails. A "none" reply comes back as
    /// `.declined`, so the caller can tell a refusal from a missing model.
    /// The switch and availability decide in RingDiaryCore (`AskModelUse.suggestion`, tested there with a
    /// made-up model); this only hands it Apple's model.
    static func sort(_ text: String, switchOn: Bool) async -> (sorted: AskRaavu.Sorted?, reason: String) {
#if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { return (nil, "model_unavailable") }
        return await AskModelUse.suggestion(
            for: text, switchOn: switchOn, availability: availability,
            model: { prompt in
                try await AppleModel.withTimeout(sortSeconds) {
                    try await ask(instructions: AskRaavu.sortInstructions, prompt: prompt, tokens: 16)
                }
            },
            reason: { $0 is AppleModel.TimedOut ? "timeout" : AppleModel.reasonCode($0) })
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
