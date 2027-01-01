// RingDiaryCore: the words of the recovery code (Ring tab > Settings > Your backups) and of bringing a history back from a
// backup, in the first setup ("I've used Raavu before") and in Settings (issue 298). Wellness wording only.
import Foundation

public enum RecoveryCodeWording {
    // MARK: the rows in Your backups

    public static let row = "Recovery code"
    public static let save = "Save your recovery code"
    public static let show = "Show your recovery code"
    public static let notSaved =
        "No recovery code saved yet. Without one, your backups open only where the key in your keychain is."
    /// The saved code's key is there, but the newest copy was locked with another one.
    public static let copyMissing = "Your last copy doesn't open with this code yet. Tap Back up now."
    /// The saved code's key is gone from the keychain: no copy is saved (RingKit's `BackupKeyChoice.codeKeyMissing`).
    public static let keyMissing =
        "The key for your recovery code is no longer on this iPhone, so nothing was saved. Type the code to bring the key back, or make a new one."
    public static let type = "Type your recovery code"
    public static let makeNew = "Make a new recovery code"

    // MARK: the code

    public static let title = "Save your recovery code"
    public static let what =
        "This code opens your backups when your keychain can't, for example on another Apple account. Write it down, or keep it in a password manager. Don't keep it only on this iPhone."
    public static let care =
        "Anyone who has the code and one of your backups can read your history. If you lose the code, Raavu can't send it to you."
    /// Copies made before the code, or with another key.
    public static let earlierCopies =
        "It opens the copies you make from now on. Earlier ones in your folder may still need the key in your keychain."
    public static let copy = "Copy"
    public static let copied = "Copied for two minutes"
    public static let saved = "I've saved it"
    public static let done = "Done"
    public static let notNow = "Not now"
    public static let showReason = "Confirm that you want to see your recovery code."
    public static let notShown = "Not confirmed, so the code isn't shown."

    // MARK: the check that it was saved

    public static let checkTitle = "Check your copy of the code"
    /// `group` counts from 1.
    public static func check(group: Int, of count: Int) -> String {
        "Look at the code where you saved it, and type group \(group) of \(count)."
    }
    /// Under the field.
    public static let field = "4 letters or digits"
    public static let checkButton = "Check"
    public static let again = "Show the code again"
    public static func wrong(group: Int) -> String { "That isn't group \(group). Look at the code again." }

    // MARK: typing it

    /// In an empty field: short, because iOS cuts it off at the largest text sizes.
    public static let placeholder = "Code"
    /// Under the field.
    public static let codeField = "28 letters and digits"
    public static func length(_ count: Int, of all: Int) -> String {
        "A recovery code has \(all) letters and digits. This one has \(count)."
    }
    public static func unknownSign(_ sign: Character) -> String { "\"\(sign)\" is never part of a recovery code. Check that letter or digit." }
    public static let mistyped = "At least one letter or digit is wrong. Compare the code with your copy of it."
    public static let otherBackups = "This is a recovery code, but not the one for these backups."
    public static let notThisOne = "This is a recovery code, but not the one you saved here."
    public static let notKept = "Raavu couldn't use the keychain. Unlock this iPhone and try again."
}

public enum RestoreWording {
    // MARK: the start, which also says `PhoneBackupRestoreWording.confirmMessage`

    public static let startTitle = "Bring your history back"
    public static let noBackup =
        "No backup? Your ring still holds its last few days, and Raavu reads them when you set it up."
    public static let chooseFolder = "Choose my backups folder"
    public static let withoutBackup = "Set up my ring without a backup"
    /// In Your backups, under the line that a folder belongs to an earlier install.
    public static let fromThisFolder = "Restore from this folder"

    // MARK: looking

    public static let lookingTitle = "Looking at your backups"
    public static let looking = "This can take a few minutes if they have to be downloaded first."

    public static let noAccess = "Raavu can't open that folder. Choose it again."
    public static let noneFound = "There are no Raavu backups in that folder. Their names start with ring-phone-."
    /// None opened. Raavu looks at the newest `tried` of the folder's `all`, and some of these may not be downloaded.
    public static func noneOpened(tried: Int, of all: Int) -> String {
        tried < all ? "None of the newest \(tried) of the \(all) backups in that folder could be opened."
            : all == 1 ? "The one backup in that folder couldn't be opened." : "None of the \(all) backups in that folder could be opened."
    }

    // MARK: the recovery code

    public static let codeTitle = "Type your recovery code"
    public static let code =
        "The key for these backups isn't on this iPhone, so nothing was changed. Type the recovery code you saved with them."
    public static let codeWait =
        "On the same Apple account, with iCloud Keychain on, the key can also arrive by itself. That can take a few minutes. Locked backups from before Raavu 0.7.6 have no code, so they need the key. Without the key or the code, nobody can open these backups."
    public static let open = "Open my backups"
    public static let lookAgain = "Look again"

    // MARK: is it yours?

    public static let yoursTitle = "Is this yours?"
    /// "This backup goes from 3 Mar 2026 to 29 Dec 2026, with 287 nights." `first` and `last` as "YYYY-MM-DD".
    public static func goes(from first: String, to last: String, nights: Int, locale: Locale = .current) -> String {
        "This backup goes from \(date(first, locale)) to \(date(last, locale)), with \(nights == 1 ? "1 night" : "\(nights) nights")."
    }
    public static let yoursNote =
        "Someone who shares your Apple account can have backups that open here too, so check the dates. Nothing already on this phone is overwritten or deleted. Dreams and settings aren't in a backup."
    public static let yes = "Yes, bring it back"
    public static let otherFolder = "Choose another folder"
    public static let otherCopy = "Choose another backup"
    public static let otherCopies = "Backups in this folder"
    /// A row of that list.
    public static func saved(on day: String, setAside: Int?, locale: Locale = .current) -> String {
        "Saved \(date(day, locale))" + (setAside.map { ", kept copy \($0)" } ?? "")
    }

    /// The newer copies that didn't open, above an older one that did: `first` is the newest of them.
    public static func newerFailed(_ count: Int, newest first: String, _ problem: Problem, locale: Locale = .current) -> String {
        (count == 1 ? "A newer backup, saved \(date(first, locale)), couldn't be opened. "
                    : "\(count) newer backups couldn't be opened, the newest saved \(date(first, locale)). ") + text(problem) + " Nothing was changed."
    }

    /// Why one copy can't be opened (RingKit's `PhoneBackupLook.Problem`).
    public enum Problem: Equatable, Sendable, CaseIterable {
        case noKey, password, newerVersion, tooLarge, damaged, empty, notDownloaded, notRead
    }

    public static func text(_ problem: Problem) -> String {
        switch problem {
        case .noKey: return "It is locked with a key that isn't on this iPhone."
        case .password: return "It is locked with a password, as Raavu for Android does. This version can't open it."
        case .newerVersion: return "It was made by a newer version of Raavu. Update Raavu, then try again."
        case .tooLarge: return "It is larger than the 4 GiB limit."
        case .damaged: return "It isn't a whole Raavu backup."
        case .empty: return "It has no readings in it."
        case .notDownloaded: return "It hasn't been downloaded to this iPhone yet. Try again in a few minutes, with the phone online."
        case .notRead: return "Raavu couldn't read the file."
        }
    }

    // MARK: going on with the folder

    public static let keepFolder = "Go on saving backups in this folder"
    /// `daily`: whether one a day will be on (`PhoneBackupWording.alertMessage`).
    public static func keepFolderNote(daily: Bool) -> String {
        (daily ? "Raavu then saves a copy there once a day, after a sync."
            : "Raavu then saves a copy there now, and each time you tap Back up now.")
            + " If another phone saves its backups there, that one stops."
    }
    /// After the restore, when the folder couldn't be taken over. `why` is the folder's own line.
    public static func folderNotKept(_ why: String) -> String { "Raavu doesn't save new backups in that folder. \(why)" }
    /// The same, when iCloud hasn't brought its marker, today's copy or the one that was opened.
    public static let folderStillDownloading =
        folderNotKept("It is still downloading from iCloud. To use it, choose it again later in Ring tab > Settings > Your backups.")
    /// The same, when another phone saved there, or took it over, while the history came back.
    public static let folderChangedMeanwhile =
        folderNotKept("It changed while your history came back: another phone may be saving there. To use it, choose it again in Ring tab > Settings > Your backups.")
    /// After "Yes, bring it back", before anything was added: a newer backup came while the page was open, or this one was saved again.
    public static let folderChanged = "The backups in that folder have changed since you looked, so nothing was added yet. Check the dates again."
    /// After the restore, when the keychain didn't take the key of the code that was typed, and no folder is gone on with.
    public static let keyNotKept = "Raavu couldn't keep the key of your recovery code, so new backups won't open with that code."
    /// After the restore, when the folder is this phone's now and its first copy isn't in it.
    public static func firstCopyMissing(_ why: String?) -> String {
        "New backups go into that folder from now on, but the first one isn't there yet. "
            + (why ?? "Tap Back up now in Ring tab > Settings > Your backups.")
    }

    // MARK: done

    public static let restoringTitle = "Bringing your history back"
    public static let doneTitle = "Your history is back"
    public static let setUpRing = "Set up my ring"
    public static let done = "Done"
    public static let cancel = "Cancel"

    private static func date(_ day: String, _ locale: Locale) -> String { DayFormatters.format(day, template: "d MMM yyyy", locale: locale) }
}
