import Foundation

/// Whether Apple's on-device model can run, as the app reads it (`SystemLanguageModel.availability`).
/// Ask Raavu uses it for its optional question suggestions. The morning note no longer asks the model
/// (0.6.0): Today shows the plain note.
public enum AppleModelAvailability: Equatable, Sendable {
    case available, needsNewerSystem, deviceNotEligible, notEnabled, notReady, unknown
}

/// When Ask Raavu asks Apple's model to suggest the closest question on its list. The sheet reads the
/// model's availability (`AppleModel.availability()` in the app) and the person's switch, and decides here.
public enum AskModelUse {
    /// The person's switch for suggestions (`AskSheet.appleKey`), off until turned on.
    public static let switchKey = "ask.appleIntelligence"

    /// The most characters of a question the model gets.
    public static let promptLimit = 300

    /// The model is asked only when the switch is on and the model can run now.
    public static func asksModel(switchOn: Bool, availability: AppleModelAvailability) -> Bool {
        switchOn && availability == .available
    }

    /// The model's suggestion for a typed question, with a reason code (the sheet uses only the
    /// suggestion; the code is for tests): the model is asked
    /// (`model`, given at most 300 characters) only when `asksModel` says so, and once. A failure is
    /// named by `reason` (the app maps the model's errors and its time limit). The app passes Apple's
    /// model; the tests pass a made-up one.
    public static func suggestion(for text: String, switchOn: Bool, availability: AppleModelAvailability,
                                  model: (String) async throws -> String,
                                  reason: (Error) -> String) async -> (sorted: AskRaavu.Sorted?, reason: String) {
        guard asksModel(switchOn: switchOn, availability: availability) else {
            return (nil, switchOn ? "model_unavailable" : "off")
        }
        do {
            let reply = try await model(String(text.prefix(promptLimit)))
            return (AskRaavu.sorted(of: reply), "ok")
        } catch {
            return (nil, reason(error))
        }
    }

    /// The switch can't be turned on while the model can't run; once on, it can always be turned off.
    public static func switchDisabled(switchOn: Bool, availability: AppleModelAvailability) -> Bool {
        !switchOn && availability != .available
    }
}

/// Settings that older versions kept on the phone and that are removed at start.
public enum RetiredSettings {
    /// The Apple-worded morning note's switch and its tries, with the model's words (0.5.x, retired in 0.6.0).
    public static let appleNoteKeys = ["appleNote.on", "appleNote.state"]

    /// Removes every retired key. Safe to run at every start: nothing else is touched.
    public static func removeAll(from defaults: UserDefaults) {
        for key in appleNoteKeys { defaults.removeObject(forKey: key) }
    }
}
