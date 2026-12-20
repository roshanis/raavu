import Foundation
import RingDiaryCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (Apple Intelligence, the Foundation Models framework, iOS 26 and later), as
/// Ask Raavu uses it (`AskWriter`): whether it can run, a time limit and the reason code of an error. The
/// model runs on the phone itself: nothing here sends anything anywhere. The morning note no longer uses
/// it (0.6.0): Today shows the plain note.
enum AppleModel {
    /// Whether the model can run now.
    static func availability() -> AppleModelAvailability {
#if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .deviceNotEligible
                case .appleIntelligenceNotEnabled: return .notEnabled
                case .modelNotReady: return .notReady
                @unknown default: return .unknown
                }
            @unknown default:
                return .unknown
            }
        }
#endif
        return .needsNewerSystem
    }

    struct TimedOut: Error {}

    /// `work`, or `TimedOut` after `seconds`, whichever comes first. Not a task group, which would wait
    /// for `work` to finish even after the time ran out if the model ignores cancellation: here the caller
    /// gets `TimedOut` on time, `work` is cancelled, and whatever it returns later is dropped.
    static func withTimeout<T: Sendable>(_ seconds: Double,
                                                 _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once()
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            let worker = Task {
                do {
                    let value = try await work()
                    if once.claim() { done.resume(returning: value) }
                } catch {
                    if once.claim() { done.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if once.claim() {
                    worker.cancel()
                    done.resume(throwing: TimedOut())
                }
            }
        }
    }

    /// True for the first caller only, so the continuation above is resumed exactly once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }

    /// The reason code of an error from the framework, matched by name so that it holds across SDKs that
    /// spell the error type differently (`LanguageModelSession.GenerationError`, `LanguageModelError`).
    static func reasonCode(_ error: Error) -> String {
        let text = String(describing: error).lowercased()
        if text.contains("refusal") { return "model_refused" }
        if text.contains("guardrail") { return "guardrail" }
        if text.contains("context") { return "context_too_long" }
        if text.contains("rate") { return "rate_limited" }
        if text.contains("assets") || text.contains("unavailable") { return "model_unavailable" }
        return "model_error"
    }
}
