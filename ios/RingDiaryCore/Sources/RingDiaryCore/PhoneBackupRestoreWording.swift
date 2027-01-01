// RingDiaryCore: wording for Ring tab > Settings > Your backups > Restore from a backup.
// Wellness wording only, no em-dashes.
import Foundation

public enum PhoneBackupRestoreWording {
    public static let buttonTitle = "Restore from a backup"
    public static let restoring = "Restoring backup\u{2026}"
    public static let confirmTitle = "Restore from a backup?"
    public static let confirmMessage =
        "Choose the folder your Raavu backups are in. You see from when to when the newest one goes, then Raavu adds any history, tags, check-ins, experiments and corrected sleep times this phone doesn't have yet. Nothing already on this phone is overwritten or deleted, and the backup isn't changed."
    public static let confirmChoose = "Choose a backup file"
    public static let confirmCancel = "Cancel"
    public static let stillDownloading =
        "That backup is still downloading from iCloud. Try again in a minute, with the phone online."
    public static let copyFailed =
        "The app couldn't read that backup file. Try again in a minute, with the phone online."
    public static let noKey =
        "This phone doesn't have the key that locked that backup, so nothing was changed. The key comes with iCloud Keychain on the Apple account that made the backup, or with its recovery code."
    public static let newerVersion =
        "That backup was made by a newer version of the app. Update the app, then try again. Nothing was changed."
    public static let damaged =
        "That backup file didn't pass its check. Nothing was changed. Try another backup."
    public static let tooLarge =
        "That backup is larger than the 4 GiB import limit. Nothing was changed."
    public static let notABackup =
        "That file isn't a ring backup. Nothing was changed."
    public static let restoreFailed =
        "The restore didn't work, and nothing was changed. Try again later."
}
