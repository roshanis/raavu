// RingDiaryCore: which parts the Settings page shows and in which order, its short notes, and About's words.
// The Ring tab holds the ring only (status, battery, choosing it, Ring nearby, what it records); since 0.6.0
// everything else is on this page, behind the Settings button at the top of the Ring tab.
// Since 0.6.0 a new person never sees a Mac: the "Your Mac" part shows only on a phone that chose a Mac
// backups folder before, and About says nothing about a Mac or Xcode builds.
import Foundation

public enum SettingsLayout {
    /// The page's title and the button that opens it.
    public static let title = "Settings"

    /// The page's parts, in order.
    public enum Part: String, CaseIterable, Sendable {
        case mornings, notifications, dreams, display, health, allDays, doctorReport
        /// Import from the Mac's backups folder, the folder's name and "Choose the folder again".
        case yourMac
        /// This phone's own backups and Restore from a backup: for everyone.
        case yourBackups
        case setupCheck, deleteAll, about
    }

    /// The parts for a phone that has (or hasn't) a Mac backups folder saved from before 0.6.0. A folder
    /// chosen for this phone's own backups is not a Mac folder and doesn't count.
    public static func parts(hasMacFolder: Bool) -> [Part] {
        Part.allCases.filter { $0 != .yourMac || hasMacFolder }
    }

    /// Under "Wake-up time": when the morning's automatic sync reads the night, and that a lie-in is read again.
    public static func wakeNote(wakeMinute: Int) -> String {
        let policy = AutoSyncPolicy.forWake(wakeMinute)
        return "Raavu reads last night at \(AutoSyncPolicy.clock(wakeMinute)), or sooner if you open it from "
            + "\(AutoSyncPolicy.clock(SmartWakeSync.earlyWakeFloorMinute)) on. If you were still asleep, it reads the "
            + "night again when you open the app or at a later sync that day, until it stops changing: at most \(policy.maxNightRereads) times, before "
            + "\(AutoSyncPolicy.clock(policy.nightRereadEndMinute))."
    }

    /// Under "Morning reminder".
    public static func reminderNote(wakeMinute: Int) -> String {
        "Comes at \(AutoSyncPolicy.clock(wakeMinute + 60)) if last night hasn't synced."
    }

    /// Under the notification switches while they are off because no ring is chosen.
    public static let notificationsNeedARing = "Choose your ring on the Ring tab first."

    /// Under the notification switches after a switch was turned on and iOS said no.
    public static let notificationsOff =
        "Notifications are off for Raavu. Turn them on in iPhone Settings > Notifications > Raavu."

    /// The line to show once the person is back in Raavu, maybe from iPhone Settings: gone when notifications
    /// are allowed now, otherwise what was shown before. The switches stay as the person left them.
    public static func notificationProblem(shown: String?, allowedNow: Bool) -> String? {
        allowedNow ? nil : shown
    }

    /// Under "Privacy mode".
    public static let privacyNote = "Hides the scores and readings on Today, Trends, the doctor report and the widget until you turn it off here."

    /// Under the Display section.
    public static let displayFooter = "These apply on this iPhone only. Your ring data and scores stay the same."

    /// The About card's paragraphs, in order. The app's expiry line (developer builds only, see
    /// `AppExpiry`) is shown above them when there is one.
    public static let about: [String] = [
        "Raavu reads your ring over Bluetooth and works out your scores on this phone. Raavu can send the ring the time for its clock, after reading your data, usually once a day, and again if travel or daylight saving changes the local time, or after an update or an interrupted sync. It can also update the ring's logging settings to match your choices. These control how often the ring records heart rate and whether it records blood oxygen, stress, HRV and skin temperature. \(PhoneBackupWording.aboutInternet) \(HealthWording.aboutSentence)",
        "Scores are simple documented estimates, not any ring maker's own. Sleep stages come from the ring.",
        "Deleting this app deletes everything stored inside it. Folder backups save your ring history, tags, check-ins, experiments and corrected sleep times, not dreams or settings. They open with a key in your keychain or with your recovery code. Updating Raavu keeps your data.",
        Wording.notMedical,
    ]
}
