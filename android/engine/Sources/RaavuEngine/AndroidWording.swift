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

    public static let pendingLoggingChangesSuffix =
        " Your newer logging changes still need to be applied."

    /// Confirmation shown when Apply succeeded for `prefs`, while newer edits were made mid-sync
    /// and still need to be applied to the ring.
    public static func loggingAppliedWithPendingChangesMessage(for prefs: RingLoggingPreferences) -> String {
        loggingAppliedMessage(for: prefs) + pendingLoggingChangesSuffix
    }

    /// Normalizes a BCP-47 locale tag to English with the phone's region only (`en-US`, `en-DE`,
    /// `en-EG`, or plain `en` without a region), stripping non-English languages, scripts, and
    /// extensions (e.g. `-u-nu-arab`) so the English-only app never mixes foreign day/month names
    /// or non-ASCII digits into English sentences.
    public static func englishRegionIdentifier(from identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }
        let base = trimmed.split(separator: "@", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = base.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard parts.count >= 2 else { return "en" }
        for part in parts.dropFirst() {
            // Stop before BCP-47 singleton extensions (`-u-...`, `-t-...`, `-x-...`).
            if part.count == 1 { break }
            let upper = part.uppercased()
            let isAlpha2 = upper.count == 2 && upper.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
            let isUnM49 = upper.count == 3 && upper.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
            if isAlpha2 || isUnM49 {
                return "en-\(upper)"
            }
        }
        return "en"
    }

    public static func resolveLocale(_ identifier: String) -> Locale {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.isEmpty ? Locale.current.identifier : trimmed
        return Locale(identifier: englishRegionIdentifier(from: raw))
    }

    /// Plain-language startup error for the Ring tab (never exposes raw error codes).
    public static func startupErrorText(code: String?) -> String {
        if code == "newer_format" {
            return RingWording.dataFromNewerVersion
        }
        return "Raavu couldn't start your ring settings just now. Pull down to try again."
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

    /// Tonight's bedtime caption (Settings exists in Part 4a, so the shared caption stands as-is).
    public static func tonightBedtimeCaption(from sharedCaption: String) -> String {
        sharedCaption
    }

    /// Hint under Sleep debt when usual sleep is under 7 h (Settings exists in Part 4a).
    public static func shortUsualHint(usual: Int) -> String {
        SleepBalanceWording.shortUsualHint(usual: usual)
    }

    // MARK: - Part 4a Android Setup, Settings, Sleep Times & Score Revision Wording

    public static let setupPromise =
        "See how you slept and get a daily Readiness estimate. No account. No ads. Your scores are worked out on this phone."

    public static let setupChooseAnotherNote =
        "What Raavu has read from the ring saved now stays on this phone and counts as yours. If that ring is yours too, that's fine. "
        + "If it's someone else's, open Ring tab > Settings > Delete all my data first, then choose your own ring."

    public static let setupPairedFirst =
        "The first ring is already paired to this phone. Check that it's yours."

    public static let setupSteps: [String] = [
        "Charge your ring, then wear it or keep it next to this phone.",
        "Make sure no other phone or computer is connected to it.",
        "Tap \(FirstSetup.RingPhase.ready.search ?? "Look for my ring"). If Android asks, allow Nearby devices.",
    ]

    public static func setupChanges(_ prefs: RingLoggingPreferences) -> [String] {
        FirstSetup.changes(prefs).map {
            $0.replacingOccurrences(of: "this iPhone's", with: "this phone's")
        }
    }

    public static func firstSyncChanges(_ prefs: RingLoggingPreferences) -> [String] {
        RingWording.firstSyncChanges(prefs).map {
            $0.replacingOccurrences(of: "this iPhone's", with: "this phone's")
        }
    }

    public static let setupKeepClose =
        "Keep your ring close to this phone. This takes a few seconds."

    public static let setupAllowNearbyDevicesTitle = "Allow Nearby devices first"

    public static let setupAllowBluetoothHow =
        "Allow Nearby devices for Raavu in Android Settings > Apps > Raavu > Permissions."

    public static let setupOpenSettings = "Open Android Settings"

    public static func setupProblemText(_ problem: SyncProblem?) -> String? {
        switch problem {
        case .anotherRingPaired?:
            return "Another ring is paired to this phone, so Raavu couldn't reach the ring you chose. The paired ring may not be yours. "
                + "If it isn't the ring you wear, open Android Settings > Connected devices, tap the gear next to it, then Forget. "
                + "If it is the ring you wear, tap \(FirstSetup.chooseAnother) and choose it again."
        case .ringNotRecognised?:
            return "Raavu saw a ring that looks like yours, but this phone can't confirm it's the one you chose, so it didn't connect. "
                + "Go somewhere with no other rings nearby, then tap \(FirstSetup.chooseAnother) and pick yours."
        case .partial?:
            return FirstSetup.partial
        default:
            return syncProblemText(for: problem)
        }
    }

    /// Wake-up time description accurate for Android 0.7.5 (no background auto-sync claim,
    /// and clearly separating the early window from the 3-read post-wake cap).
    public static func wakeNote(wakeMinute: Int) -> String {
        let policy = AutoSyncPolicy.forWake(wakeMinute)
        let wakeClock = AutoSyncPolicy.clock(policy.wakeMinute)
        return "Used for Today's morning and night views and Tonight's bedtime. If you slept in, a sync can read last night again: "
            + "between \(AutoSyncPolicy.clock(SmartWakeSync.earlyWakeFloorMinute)) and \(wakeClock), "
            + "and at most \(policy.maxNightRereads) times from \(wakeClock) to \(AutoSyncPolicy.clock(policy.nightRereadEndMinute))."
    }

    public static let privacyNote =
        "Hides the scores and readings on Today and Trends, and blocks screenshots and app-switcher previews, until you turn it off here."

    public static let displayFooter =
        "These apply on this phone only. Your ring data and scores stay the same."

    public static let aboutParagraphs: [String] = [
        "Raavu reads your ring over Bluetooth and works out your scores on this phone. Raavu can send the ring the time for its clock, after reading your data, usually once a day, and again if travel or daylight saving changes the local time, or after an update or an interrupted sync. It can also update the ring's logging settings to match your choices. These control how often the ring records heart rate and whether it records blood oxygen, stress, HRV and skin temperature. Raavu has no internet permission, so it can't upload your data. Backups go only into the folder you choose.",
        "Scores are simple documented estimates, not any ring maker's own. Sleep stages come from the ring.",
        "Deleting this app deletes everything stored inside it: folder backups save your ring history locked with your backup password, not corrected sleep times or settings. Updating Raavu keeps your data.",
        Wording.notMedical,
    ]

    public static let sleepTimesFooter =
        "For a night the ring began while you were still awake, or ended after you got up. Scores and averages use the times you save. What the ring recorded is kept, and you can go back to it."

    public static let sleepTimesShortNight =
        "Under 3 hours, the length of a night is left out of averages. Its scores and overnight readings still count elsewhere."

    public static let sleepTimesEarlierLost =
        "Sleep times you corrected earlier can't be read by this version of the app, so the ring's own times count again. What you saved is kept on this phone, and new times start a new list."

    public static func scoreRevisionCaption(previousRecordedAt: String, updatedAt: String) -> String {
        "Recorded at \(ClockText.shown(previousRecordedAt)), updated at \(ClockText.shown(updatedAt)). Stored only on this phone."
    }

    // MARK: - Part 4b Android Backup, Restore & Delete All Wording

    public static let backupSectionHeader = PhoneBackupWording.sectionHeader
    public static let backupChooseFolder = PhoneBackupWording.chooseFolder
    public static let backupFooterOff =
        "Raavu can keep a copy of this phone's ring history in a folder you choose. Each copy is locked on this phone with a backup password you choose before it is written. Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them. Nothing is copied until you choose a folder."

    public static let backupAlertTitle = PhoneBackupWording.alertTitle
    public static let backupAlertChoose = PhoneBackupWording.alertChoose
    public static let backupAlertCancel = PhoneBackupWording.alertCancel

    public static func backupAlertMessage(databaseBytes: Int64) -> String {
        "Raavu will save a copy of this phone's ring history in the folder you choose: once when you choose it, and again each time you tap Back up now. Each copy is about \(PhoneBackupWording.megabytes(databaseBytes)) MB. Each copy is locked on this phone with your backup password before it is saved. Nobody can recover that password, and without it your backups can't be opened. Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them. Make a new folder that only you use: anyone you share the folder with can see the copies."
    }

    public static let backupFolderLabel = PhoneBackupWording.folderLabel
    public static let backupLastBackupLabel = PhoneBackupWording.lastBackupLabel
    public static let backupNotYet = PhoneBackupWording.notYet
    public static let backupSaving = PhoneBackupWording.saving
    public static let backupNow = PhoneBackupWording.backUpNow
    public static let backupChooseAnother = PhoneBackupWording.chooseAnother
    public static let backupStop = PhoneBackupWording.stop
    public static let backupStopTitle = PhoneBackupWording.stopTitle
    public static let backupStopMessage =
        "Copies already in the folder stay there. You can delete them in your file manager."
    public static let backupStopConfirm = PhoneBackupWording.stopConfirm
    public static let backupStopCancel = PhoneBackupWording.stopCancel
    public static let backupFooterOn =
        "Raavu saves a copy of this phone's ring history in this folder each time you tap Back up now, one file per day. A later copy takes the place of that day's earlier one only when it holds everything the earlier one has. Otherwise the earlier copy is kept. Raavu deletes no other backup in this folder. Each copy is locked with your backup password. Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them."
    public static func backupSetAsideMessage(setAsideName: String) -> String {
        "An earlier backup was kept as \(setAsideName), and the new copy was saved."
    }
    public static func backupSetAsideUncheckedMessage(setAsideName: String) -> String {
        "The new copy was saved. Raavu tried to keep the earlier backup as \(setAsideName) but couldn't check it, so it may not open."
    }
    public static func backupFailedKeptAs(_ setAsideName: String) -> String {
        "The new backup couldn't be saved. Your earlier backup is still safe as \(setAsideName) in your backups folder."
    }
    public static let backupFailedEarlierCopyUnchecked =
        "The new backup couldn't be saved, and Raavu couldn't check the earlier copy. Leave the files in your backups folder as they are."
    public static let backupConfigNewerVersion =
        "Your backup settings were saved by a newer version of Raavu, so this version can't read or change them. Update Raavu to use your backups again."
    public static let backupConfigUnreadable =
        "Your backup settings couldn't be read, so Raavu stopped backups. Start backup settings again to choose a folder."
    public static let backupResetConfigButton = "Start backup settings again"
    public static let backupResetConfigConfirmTitle = "Start backup settings again?"
    public static let backupResetConfigConfirmMessage =
        "Raavu will keep the unreadable backup settings file aside and let you choose a new backup folder. Copies already in any folder stay untouched."
    public static let backupResetConfigConfirmButton = "Start again"
    public static let backupResetConfigFailed =
        "Raavu couldn't start backup settings again just now. Check that storage isn't full and try again."
    public static let backupFolderChanged =
        "Your backups folder changed before this copy was saved. Tap Back up now to save to the folder chosen now."
    public static let backupFolderNumberMismatch =
        "This folder doesn't match the backups folder Raavu saved earlier, so nothing was written. Tap Choose another folder and pick the folder you want to use."
    public static let backupRecordSaveFailed =
        "The backup was saved in your folder, but Raavu couldn't record it on this phone. Free up space if storage is full. Later backups won't delete that copy."
    public static let backupRecordSaveFailedSkipped =
        "Your latest backup is already in your folder, but Raavu couldn't update its record on this phone. Free up space if storage is full."
    public static let backupNoSpaceOnPhone =
        "There isn't enough free space on this phone to save a backup. Free up space on this phone and tap Back up now again."
    public static let backupNoSpaceInFolder =
        "There isn't enough free space where your backups folder is stored. Free up space there and tap Back up now again."
    public static let backupNoSpace = backupNoSpaceOnPhone
    public static let backupOutOfMemory =
        "This phone ran out of memory while locking the backup, so nothing was saved. Close other apps and try again."
    public static let backupLockedTooLarge =
        "This phone's backup copy is larger than the 32 MB limit Raavu can lock at once on Android. Nothing was saved."

    // Backup password creation & Keystore recovery wording
    public static let backupPasswordCreateTitle = "Choose a backup password"
    public static let backupPasswordCreateBody =
        "This password locks every backup Raavu saves. Nobody can recover it, and without it your backups can't be opened on this phone or a new one. Keep it somewhere safe. Older copies already in your backups folder stay as they are and keep their old password."
    public static let backupPasswordCreateCorruptBody =
        "Raavu couldn't read its saved backup key on this phone, so choose a new backup password. Nobody can recover it, and without it your new backups can't be opened on this phone or a new one. Older copies already in your backups folder stay as they are and keep their old password."
    public static let backupPasswordLabel = "Backup password"
    public static let backupPasswordConfirmLabel = "Enter the password again"
    public static let backupPasswordSaveButton = "Save password and back up"
    public static let backupPasswordTooShort = "Use at least 8 characters for your backup password."
    public static let backupPasswordMismatch = "The two passwords don't match. Enter the same password twice."
    public static let backupPasswordSaveFailed =
        "Raavu couldn't lock the backup key in Android's keystore just now. Nothing was saved. Try again."

    public static let backupPasswordReenterTitle = "Enter your backup password again"
    public static let backupPasswordReenterBody =
        "Android's keystore no longer has the key that unlocks your saved backup key on this phone. Enter your backup password again so Raavu can keep saving backups."
    public static let backupPasswordReenterButton = "Unlock and back up"
    public static let backupPasswordReenterWrong =
        "That password doesn't match the backup password saved earlier. Try again, or choose a new password for future backups."
    public static let backupPasswordUseNewButton = "Choose a new password instead"

    // Restore wording
    public static let restoreButtonTitle = PhoneBackupRestoreWording.buttonTitle
    public static let restoreWorking = PhoneBackupRestoreWording.restoring
    public static let restoreConfirmTitle = PhoneBackupRestoreWording.confirmTitle
    public static let restoreConfirmMessage =
        "Choose a backup file (its name starts with ring-phone-) to add any ring history this phone doesn't have yet. A backup locked with a password asks for it. Nothing already on this phone is overwritten or deleted, and the backup file isn't changed."
    public static let restoreConfirmChoose = PhoneBackupRestoreWording.confirmChoose
    public static let restoreConfirmCancel = PhoneBackupRestoreWording.confirmCancel
    public static let restoreUnlockReason = "Confirm that you want to restore a backup into Raavu."
    public static let restoreNoScreenLockNote =
        "This phone has no screen lock set, so Android won't ask for one."
    public static let restoreNotConfirmed = "Not confirmed, so nothing was changed."
    public static let restorePromptUnavailable =
        "Android couldn't show the screen-lock prompt just now, so nothing was changed. Try again."
    public static let restorePasswordTitle = "Enter the backup password"
    public static let restorePasswordBody =
        "Enter the password that locked this backup. Nothing is changed if it doesn't match."
    public static let restorePasswordButton = "Restore"
    public static let restoreWrongPassword =
        "That password didn't open the backup. Nothing was changed. Try again."
    public static let restoreCopyFailed =
        "Raavu couldn't read that backup file. Nothing was changed. Try again."
    public static let restoreNewerVersion = PhoneBackupRestoreWording.newerVersion
    public static let restoreDamaged = PhoneBackupRestoreWording.damaged
    public static let restoreTooLarge = PhoneBackupRestoreWording.tooLarge
    public static let restoreLockedTooLarge =
        "That locked backup is larger than the 32 MB limit Raavu can open on this phone. Nothing was changed."
    public static let restoreOutOfMemory =
        "This phone ran out of memory while opening that backup. Nothing was changed. Close other apps and try again."
    public static let restoreNotABackup = PhoneBackupRestoreWording.notABackup
    public static let restoreFailed = PhoneBackupRestoreWording.restoreFailed
    public static let restoreSameDatabase = "That is this phone's own data. Nothing was changed."
    /// Returned ONLY when a user selects an Apple key-kind-1 backup file during Restore.
    public static let restoreIPhoneKeyLocked =
        "That backup was locked on an iPhone with a key Android can't have. Nothing was changed."

    public static func backupProblem(_ problem: PhoneBackupWording.Problem) -> String {
        switch problem {
        case .noAccess:
            return "Raavu can't reach your backups folder. Tap Choose another folder and pick it again."
        case .noAccessPicked:
            return "Raavu can't reach that folder. Choose the folder again, or make a new one."
        case .notSaved:
            return "The last backup couldn't be saved. Check that storage has space and the folder is still available, then tap Back up now again."
        case .notReadable:
            return "Raavu couldn't read this folder yet. Try again in a minute."
        case .macFolder:
            return "This is your Mac's backups folder. Make a new folder for this phone's backups and choose that one."
        case .otherOwnerFirst:
            return "This folder already holds Raavu backups that Raavu can't confirm as this phone's own, so it doesn't save its copies there. Make a new folder for this phone's backups and choose that one."
        case .otherOwnerLater:
            return "This folder holds Raavu backups that Raavu can't confirm as this phone's own, so this phone stopped saving there. Make a new folder for this phone's backups and choose that one."
        case .todayTaken:
            return "Raavu couldn't confirm that today's copy in this folder was saved by this install, so it was left as it is. Tap Back up now again tomorrow."
        case .busy:
            return "A ring sync or backup task is running. Try again when it's done."
        case .noData:
            return "There's nothing to back up yet. Back up now works after this phone's first ring sync."
        case .noKey:
            return "Raavu couldn't unlock your backup key on this phone, so nothing was saved. Enter your backup password and try again."
        case .noEntries:
            return "The last backup couldn't be saved. Try again."
        }
    }

    // Delete all my data (D8) Android wording
    public static let deleteAllTitle = DeleteAllWording.title
    public static let deleteAllIntro =
        "This deletes everything Raavu keeps on this phone: your ring history and scores, corrected sleep times, settings, your saved ring, clock memory, temporary copies, and the keys in Android's keystore that only Raavu uses. It can't be undone."
    public static let deleteAllStaysHeader = DeleteAllWording.staysHeader
    public static let deleteAllStays: [String] = [
        "Your ring's own memory. It holds its last few days, and Raavu reads them again if you set the ring up again.",
        "Backup files in folders you chose. They stay in that folder and still open with your backup password. Delete them in your file manager if you want them gone.",
        "The ring's entry in Android Settings > Connected devices, if it is paired there.",
    ]
    public static let deleteAllButton = DeleteAllWording.button
    public static let deleteAllConfirmTitle = DeleteAllWording.confirmTitle
    public static let deleteAllConfirmMessage =
        "Everything Raavu keeps on this phone will be deleted. Backup files in folders you chose stay there and still open with your password. This can't be undone."
    public static let deleteAllConfirmButton = DeleteAllWording.confirmButton
    public static let deleteAllCancel = DeleteAllWording.cancel
    public static let deleteAllUnlockReason = DeleteAllWording.unlockReason
    public static let deleteAllNoScreenLockNote =
        "This phone has no screen lock set, so Android won't ask for one."
    public static let deleteAllWorking = DeleteAllWording.working
    public static let deleteAllBusy = DeleteAllWording.busy
    public static let deleteAllNotConfirmed = DeleteAllWording.notConfirmed
    public static let deleteAllPromptUnavailable =
        "Android couldn't show the screen-lock prompt just now. Nothing in Raavu was deleted. Try again."
    public static let deleteAllCouldNotStart =
        "Couldn't start deleting. Nothing in Raavu was deleted. Restart your phone and try again."
    public static let deleteAllUnknownTitle = DeleteAllWording.unknownTitle
    public static let deleteAllUnknownBody =
        "Android couldn't say whether a deletion is still unfinished, so Raavu opens nothing and deletes nothing. Try again. If it keeps failing, restart your phone."
    public static let deleteAllDoneTitle = DeleteAllWording.doneTitle
    public static let deleteAllDoneBody =
        "Close Raavu to finish. Tap Close Raavu below, or open your recent apps list and swipe Raavu away. The next time you open it, it starts like new."
    public static let deleteAllCloseButton = "Close Raavu"
    public static let deleteAllFinishingTitle = DeleteAllWording.finishingTitle
    public static let deleteAllFinishingBody =
        "Finishing deleting your data from this phone. Nothing will open until it's done."
    public static let deleteAllFailedTitle = DeleteAllWording.failedTitle
    public static let deleteAllTryAgain = DeleteAllWording.tryAgain

    public static func deleteAllFailedBody(_ left: [DeleteAllData.Left]) -> String {
        let names = left.map { part -> String in
            switch part {
            case .ringData: return "ring data"
            case .temporaryCopies: return "temporary copies"
            case .settings: return "settings and keys"
            case .mark: return "Raavu's note that a deletion was started"
            case .widget, .notifications, .healthNote: return "app state"
            }
        }
        let unique = Array(NSOrderedSet(array: names)).compactMap { $0 as? String }
        let what = unique.isEmpty ? "" : " Still here: \(unique.joined(separator: ", "))."
        return "Raavu couldn't delete everything.\(what) Try again. If it keeps failing, restart your phone."
    }
}
