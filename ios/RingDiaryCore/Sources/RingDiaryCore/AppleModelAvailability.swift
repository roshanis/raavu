import Foundation

/// Whether Apple's on-device model can run, as the app reads it (`SystemLanguageModel.availability`).
/// Ask Raavu uses it for its optional question suggestions. The morning note no longer asks the model
/// (0.6.0): Today shows the plain note.
public enum AppleModelAvailability: Equatable, Sendable {
    case available, needsNewerSystem, deviceNotEligible, notEnabled, notReady, unknown
}
