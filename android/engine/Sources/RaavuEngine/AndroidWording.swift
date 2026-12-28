import Foundation
import RingDiaryCore

/// Android-accurate wording overrides kept in `android/engine` so shared `ios/RingDiaryCore`
/// stays untouched while Android never shows iPhone-only instructions or links to unavailable
/// Part 4 Settings screens.
public enum AndroidWording {
    public static let bluetoothOff =
        "Bluetooth is off. Turn it on in Quick Settings or in Android's Settings."

    public static let bluetoothNotAllowed =
        "Raavu isn't allowed to use Bluetooth. Allow Nearby devices for Raavu in Android Settings > Apps > Raavu > Permissions."

    public static let anotherRingPaired =
        "Another ring is paired to this phone, so Raavu couldn't reach the ring you chose. The paired ring may not be yours. If it isn't the ring you wear, open Android Settings > Connected devices, tap the gear next to it, then Forget. If it is the ring you wear, tap Search for rings and choose it again."

    public static let ringNotRecognised =
        "Raavu saw a ring that looks like yours, but this phone can't confirm it's the one you chose, so it didn't connect. Go somewhere with no other rings nearby, then open the Ring tab, tap Search for rings again and pick yours."

    public static let noRingChosen =
        "Choose your ring first: open the Ring tab and tap Search for rings."

    /// Android-appropriate line for a sync problem, replacing only the iPhone-specific messages
    /// while reusing shared platform-neutral sentences from `RingDiaryCore.RingWording`.
    public static func syncProblemText(for problem: SyncProblem?) -> String? {
        guard let problem else { return nil }
        switch problem {
        case .bluetoothOff: return bluetoothOff
        case .bluetoothNotAllowed: return bluetoothNotAllowed
        case .anotherRingPaired: return anotherRingPaired
        case .ringNotRecognised: return ringNotRecognised
        case .noRingChosen: return noRingChosen
        case .notFound, .partial, .interrupted, .cannotOpenData, .dataFromNewerVersion:
            return RingWording.text(for: problem)
        }
    }

    public static let pairedToThisPhone = "Paired to this phone"

    /// Choose-my-ring subtitle matching `RingWording.candidateNote`, naming "this phone" instead of "this iPhone".
    public static func candidateNote(paired: Bool, chosen: Bool?) -> String? {
        RingWording.candidateNote(paired: paired, chosen: chosen)?
            .replacingOccurrences(of: RingWording.pairedToThisPhone, with: pairedToThisPhone)
    }

    /// Ring-chooser intro matching `RingWording.tapYourRing`, naming "this phone" instead of "this iPhone".
    public static func tapYourRing(_ prefs: RingLoggingPreferences) -> String {
        RingWording.tapYourRing(prefs).replacingOccurrences(of: "this iPhone's", with: "this phone's")
    }

    /// Interim Part 3a caption for Tonight's bedtime (strips the pointer to Ring tab > Settings
    /// until Part 4 adds Settings to the Ring tab).
    public static func tonightBedtimeCaption(from sharedCaption: String) -> String {
        sharedCaption.replacingOccurrences(of: " in Ring tab > Settings.", with: ".")
    }

    /// Interim Part 3a hint under Sleep debt when usual sleep is under 7 h (keeps the factual
    /// sleep-lab observation without pointing to Ring tab > Settings until Part 4).
    public static func shortUsualHint(usual: Int) -> String {
        "Your usual night lately is \(DashboardWording.shortDuration(usual)). That may be less than your body "
            + "needs: in sleep lab studies, people given room to sleep slept about an hour more than their habit on average."
    }
}
