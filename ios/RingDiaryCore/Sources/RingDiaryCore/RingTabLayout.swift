// RingDiaryCore: which parts the Ring tab shows, and the About card's words.
// Since 0.6.0 a new person never sees a Mac: the "Your Mac" part shows only on a phone that chose a Mac
// backups folder before, and About says nothing about a Mac or Xcode builds.
import Foundation

public enum RingTabLayout {
    /// The Ring tab's parts below the battery history, in order.
    public enum Part: String, CaseIterable, Sendable {
        case ring, appleIntelligence, health, doctorReport
        /// Import from the Mac's backups folder, the folder's name and "Choose the folder again".
        case yourMac
        /// This phone's own backups and Restore from a backup: for everyone.
        case yourBackups
        case setupCheck, display, deleteAll, about
    }

    /// The parts for a phone that has (or hasn't) a Mac backups folder saved from before 0.6.0. A folder
    /// chosen for this phone's own backups is not a Mac folder and doesn't count.
    public static func parts(hasMacFolder: Bool) -> [Part] {
        Part.allCases.filter { $0 != .yourMac || hasMacFolder }
    }

    /// The About card's paragraphs, in order. The app's expiry line (developer builds only, see
    /// `AppExpiry`) is shown above them when there is one.
    public static let about: [String] = [
        "Raavu reads your ring over Bluetooth and works out your scores on this phone. It changes two things on the ring: its clock, once a day, after reading your data, and the ring's logging settings (how often it records heart rate, and whether it records blood oxygen and stress), when overnight logging is off or you change them here. \(PhoneBackupWording.aboutInternet) \(HealthWording.aboutSentence)",
        "Scores are simple documented estimates, not any ring maker's own. Sleep stages come from the ring.",
        "Deleting this app deletes everything stored inside it: folder backups save your ring history (ring.db, locked with a key in iCloud Keychain), not tags, check-ins, experiments or settings. Updating Raavu keeps your data.",
        Wording.notMedical,
    ]
}
