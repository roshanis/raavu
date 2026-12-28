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
        "Another ring is paired to this phone, so Raavu couldn't reach the ring you chose. The paired ring may not be yours. If it isn't the ring you wear, open Android Settings > Connected devices, tap the gear next to it, then Forget. If it is the ring you wear, tap Choose my ring and choose it again."

    public static let ringNotRecognised =
        "Raavu saw a ring that looks like yours, but this phone can't confirm it's the one you chose, so it didn't connect. Go somewhere with no other rings nearby, then open the Ring tab, tap Choose my ring again and pick yours."

    public static let noRingChosen =
        "Choose your ring first: open the Ring tab and tap Choose my ring."

    /// Ring tab footer matching `RingSettingsSection.swift:238` with Android wording ("the ring you chose").
    public static let ringFooter =
        "Raavu syncs with the ring you chose. Steps-only syncs skip the clock and logging settings. Other syncs check the settings and can restore your choices during that sync or a later one. After reading the history, Raavu can send the ring the local time, usually once a day, and again if travel or daylight saving changes it, or after an update or an interrupted sync."

    public static let loggingConfirmTitle = "Update ring logging settings?"

    public static let loggingSettingsNote =
        "HRV and skin temperature stay on for overnight Readiness. Changes are written to the ring and verified by read-back when you tap Apply or at the next sync that isn't steps-only."

    /// Android-accurate interval descriptions (no 0–21 Cardio load claim on 5 min, nothing waiting for #273).
    public static func intervalDescription(_ minutes: Int) -> String {
        switch minutes {
        case 5: return "Every 5 min gives finer overnight heart rate curves, with noticeably shorter battery life."
        case 10: return "Every 10 min gives sharper overnight heart rate curves, with moderate extra battery use."
        case 15: return "Every 15 min balances detail and battery life."
        default: return "Every 30 min is the standard profile with the longest battery life."
        }
    }

    /// Confirmation message shown after Apply succeeds (mentions the required next sync).
    public static func loggingAppliedMessage(for prefs: RingLoggingPreferences) -> String {
        var extras: [String] = []
        if prefs.spo2Enabled { extras.append("SpO2") }
        if prefs.stressEnabled { extras.append("stress") }
        extras.append("HRV")
        extras.append("temperature")
        let sensorList: String
        switch extras.count {
        case 0: sensorList = ""
        case 1: sensorList = extras[0]
        case 2: sensorList = "\(extras[0]) and \(extras[1])"
        default: sensorList = extras.dropLast().joined(separator: ", ") + " and " + extras.last!
        }
        return "Overnight logging is on: heart rate every \(prefs.hrIntervalMinutes) minutes, plus \(sensorList). Tonight's readings will show after your next sync."
    }

    public static func resolveLocale(_ identifier: String) -> Locale {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .current }
        return Locale(identifier: trimmed)
    }

    /// Plain-language startup error for the Ring tab (never exposes raw error codes).
    public static func startupErrorText(code: String?) -> String {
        if code == "newer_format" {
            return RingWording.dataFromNewerVersion
        }
        return "Raavu couldn't start your ring settings just now. Pull down on Today to try again."
    }

    public static func loggingButtonLabel(prefs: RingLoggingPreferences) -> String {
        prefs == .standard ? "Turn on overnight logging" : "Apply logging settings to ring"
    }

    public static func loggingNotReadText(newerVersion: Bool) -> String {
        newerVersion ? "Not read yet." : "Not read yet. Sync now to see it."
    }

    public static func readingsReceivedText(_ rows: Int?) -> String {
        rows.flatMap { Wording.steps($0) } ?? "–"
    }

    /// "Synced 07:42" / "Synced yesterday 21:10" / "Not synced from this phone yet" (mirrors `RingScreen.swift:124`).
    public static func lastSyncedHeaderText(
        _ atUnixSeconds: Double?,
        now: Date,
        timeZone: TimeZone,
        locale: Locale = .current
    ) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let date = atUnixSeconds.map { Date(timeIntervalSince1970: $0) }
        return RingWording.lastSynced(date, battery: nil, now: now, calendar: cal, locale: locale)
            .replacingOccurrences(of: "Last synced", with: "Synced")
    }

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
