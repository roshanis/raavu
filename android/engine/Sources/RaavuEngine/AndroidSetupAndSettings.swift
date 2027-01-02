#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import RingDiaryCore
import RingKit
import RingScores
import RingTime

// MARK: - Payloads for Settings, Setup, Example Morning, Feature Tour, Privacy Cover, and Sleep Times

public struct SettingsOptionPayload: Codable, Equatable, Sendable {
    public let value: String
    public let label: String
}

public struct SettingsMorningsSectionPayload: Codable, Equatable, Sendable {
    public let title: String
    public let wakeTitle: String
    public let wakeMinute: Int
    public let wakeValueLabel: String
    public let wakeNote: String
    public let wakeChoices: [SettingsOptionPayload]
    public let sleepNeedTitle: String
    public let sleepNeedMinutes: Int?
    public let sleepNeedValueLabel: String
    public let sleepNeedFooter: String
    public let sleepNeedChoices: [SettingsOptionPayload]
}

public struct SettingsDisplaySectionPayload: Codable, Equatable, Sendable {
    public let title: String
    public let unitsTitle: String
    public let effectiveUnits: String
    public let unitsChoices: [SettingsOptionPayload]
    public let lookTitle: String
    public let effectiveLook: String
    public let lookNote: String
    public let lookChoices: [SettingsOptionPayload]
    public let compactTitle: String
    public let compactDashboard: Bool
    public let foldCardsTitle: String
    public let foldCards: Bool
    public let sameOrderTitle: String
    public let sameOrderNote: String
    public let sameOrderAllDay: Bool
    public let hideStressTitle: String
    public let hideStress: Bool
    public let hideCaloriesTitle: String
    public let hideCalories: Bool
    public let privacyModeTitle: String
    public let privacyModeNote: String
    public let privacyMode: Bool
    public let footer: String
}

public struct SettingsBackupsSectionPayload: Codable, Equatable, Sendable {
    public let title: String
    public let hasFolder: Bool
    public let folderUri: String?
    public let folderName: String?
    public let folderLabel: String
    public let lastBackupLabel: String
    public let lastBackupText: String
    public let databaseBytes: Int64
    public let canBackUp: Bool
    public let hasRingData: Bool
    public let configProblemCode: String?
    public let configProblemMessage: String?
    public let canResetConfig: Bool
    public let resetConfigButtonLabel: String
    public let resetConfigConfirmTitle: String
    public let resetConfigConfirmMessage: String
    public let resetConfigConfirmButton: String
    public let chooseFolderLabel: String
    public let chooseAnotherLabel: String
    public let backUpNowLabel: String
    public let savingLabel: String
    public let stopLabel: String
    public let stopTitle: String
    public let stopMessage: String
    public let stopConfirmLabel: String
    public let stopCancelLabel: String
    public let alertTitle: String
    public let alertMessage: String
    public let alertChooseLabel: String
    public let alertCancelLabel: String
    public let footer: String
    public let passwordCreateTitle: String
    public let passwordCreateBody: String
    public let passwordCreateCorruptBody: String
    public let passwordLabel: String
    public let passwordConfirmLabel: String
    public let passwordSaveButton: String
    public let passwordTooShort: String
    public let passwordMismatch: String
    public let passwordSaveFailed: String
    public let passwordReenterTitle: String
    public let passwordReenterBody: String
    public let passwordReenterButton: String
    public let passwordReenterWrong: String
    public let passwordUseNewButton: String
    public let restoreButtonTitle: String
    public let restoreWorkingLabel: String
    public let restoreConfirmTitle: String
    public let restoreConfirmMessage: String
    public let restoreConfirmChooseLabel: String
    public let restoreConfirmCancelLabel: String
    public let restoreUnlockReason: String
    public let restoreNoScreenLockNote: String
    public let restoreNotConfirmed: String
    public let restorePromptUnavailable: String
    public let restorePasswordTitle: String
    public let restorePasswordBody: String
    public let restorePasswordButton: String
    public let restoreCopyFailed: String
}

public struct SettingsDeleteAllSectionPayload: Codable, Equatable, Sendable {
    public let title: String
    public let intro: String
    public let staysHeader: String
    public let stays: [String]
    public let buttonLabel: String
    public let confirmTitle: String
    public let confirmMessage: String
    public let confirmButtonLabel: String
    public let cancelLabel: String
    public let unlockReason: String
    public let noScreenLockNote: String
    public let workingLabel: String
}

public struct SettingsAboutSectionPayload: Codable, Equatable, Sendable {
    public let title: String
    public let versionLabel: String
    public let versionText: String
    public let whatRaavuCanDoLabel: String
    public let paragraphs: [String]
}

public struct SetupNextLinePayload: Codable, Equatable, Sendable {
    public let title: String
    public let detail: String
}

public struct SetupStatePayload: Codable, Equatable, Sendable {
    public let isShown: Bool
    public let step: String?
    public let phase: String
    public let title: String
    public let promise: String
    public let notMedical: String
    public let question: String
    public let supported: String
    public let yesLabel: String
    public let noLabel: String
    public let backLabel: String
    public let laterLabel: String
    public let chooseAnotherLabel: String
    public let chooseAnotherTitle: String
    public let chooseAnotherNote: String
    public let keepSavedLabel: String
    public let pairedFirstNote: String
    public let steps: [String]
    public let beforeTheSearch: String
    public let changesTitle: String
    public let changes: [String]
    public let exactChangesLabel: String
    public let exactChangesLines: [String]
    public let onlyYours: String
    public let keepClose: String
    public let searchButtonLabel: String?
    public let allowBluetoothTitle: String
    public let allowBluetoothHow: String
    public let openSettingsLabel: String
    public let bluetoothRefused: Bool
    public let ringSavedLabel: String
    public let firstSyncRunning: Bool
    public let firstSyncDone: Bool
    public let firstSyncOffersSync: Bool
    public let firstSyncReadInWhole: Bool
    public let firstSyncUnfinishedLine: String
    public let firstSyncDetailsLabel: String
    public let firstSyncResultLines: [String]
    public let firstSyncRunningNote: String
    public let firstSyncProblemText: String?
    public let firstSyncNeedsSettingsButton: Bool
    public let nextLines: [SetupNextLinePayload]
    public let goOnLabel: String
    public let syncAgainLabel: String
    public let doneLabel: String
    public let openWithoutRingLabel: String
    public let haveRingLabel: String
}

public struct ExampleMorningRowPayload: Codable, Equatable, Sendable {
    public let name: String
    public let value: String
    public let usual: String
}

public struct ExampleMorningPayload: Codable, Equatable, Sendable {
    public let title: String
    public let label: String
    public let openLabel: String
    public let readiness: Int
    public let readinessBand: String
    public let sleep: Int
    public let sleepBand: String
    public let activity: Int
    public let activityBand: String
    public let comparedWithYou: String
    public let note: String
    public let nightTitle: String
    public let night: [ExampleMorningRowPayload]
    public let usual: String
}

public struct FeatureItemPayload: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let line: String
    public let place: String
    public let symbol: String
}

public struct FeatureTourPagePayload: Codable, Equatable, Sendable {
    public let title: String
    public let features: [FeatureItemPayload]
}

public struct FeatureTourPayload: Codable, Equatable, Sendable {
    public let title: String
    public let staysIn: String
    public let nextLabel: String
    public let skipLabel: String
    public let newsTitle: String
    public let seeAllLabel: String
    public let currentPage: Int
    public let positionLabel: String
    public let pages: [FeatureTourPagePayload]
    public let unseenFeatures: [FeatureItemPayload]
}

public struct PrivacyCoverPayload: Codable, Equatable, Sendable {
    public let title: String
    public let detail: String
    public let symbol: String
}

public struct SettingsSnapshotPayload: Codable, Equatable, Sendable {
    public let settingsTitle: String
    public let settingsProblemCode: String?
    public let settingsProblemMessage: String?
    public let canSaveSettings: Bool
    public let privacyMode: Bool
    public let compactDashboard: Bool
    public let foldCards: Bool
    public let sameOrderAllDay: Bool
    public let hideStress: Bool
    public let hideCalories: Bool
    public let effectiveUnits: String
    public let effectiveLook: String
    public let wakeMinute: Int
    public let ownSleepNeedMinutes: Int?
    public let tourSeen: Bool
    public let mornings: SettingsMorningsSectionPayload
    public let display: SettingsDisplaySectionPayload
    public let backups: SettingsBackupsSectionPayload
    public let deleteAll: SettingsDeleteAllSectionPayload
    public let about: SettingsAboutSectionPayload
    public let setup: SetupStatePayload
    public let exampleMorning: ExampleMorningPayload
    public let tour: FeatureTourPayload
    public let privacyCover: PrivacyCoverPayload
}

/// Patch JSON passed from Kotlin to `nativeUpdateSettings(...)`.
public struct SettingsUpdatePatch: Codable, Equatable, Sendable {
    /// Optional setup/tour transition action:
    /// `"start_with_ring"`, `"show_example"`, `"back_to_question"`, `"keep_saved_ring"`,
    /// `"leave_setup"`, `"finish_setup"`, `"turn_tour"`, `"note_features_seen"`, `"reset_settings"`.
    public var action: String?
    /// Used with `"reset_settings"`: keeps setup marked complete when resetting from Settings.
    public var keepSetupCompleted: Bool?
    public var wakeMinute: Int?
    /// `0` resets Your sleep need to Automatic (`nil`); positive minutes select a custom need; `nil` leaves unchanged.
    public var ownSleepNeedMinutes: Int?
    public var pickedUnits: String?
    public var look: String?
    public var compactDashboard: Bool?
    public var foldCards: Bool?
    public var sameOrderAllDay: Bool?
    public var hideStress: Bool?
    public var hideCalories: Bool?
    public var privacyMode: Bool?
    public var tourPage: Int?

    public var appVersion: String?
    public var buildNumber: String?
    public var use24HourClock: Bool?
    public var phoneUseImperial: Bool?
    public var localeId: String?
    public var timeZoneId: String?

    public init(
        action: String? = nil,
        keepSetupCompleted: Bool? = nil,
        wakeMinute: Int? = nil,
        ownSleepNeedMinutes: Int? = nil,
        pickedUnits: String? = nil,
        look: String? = nil,
        compactDashboard: Bool? = nil,
        foldCards: Bool? = nil,
        sameOrderAllDay: Bool? = nil,
        hideStress: Bool? = nil,
        hideCalories: Bool? = nil,
        privacyMode: Bool? = nil,
        tourPage: Int? = nil,
        appVersion: String? = nil,
        buildNumber: String? = nil,
        use24HourClock: Bool? = nil,
        phoneUseImperial: Bool? = nil,
        localeId: String? = nil,
        timeZoneId: String? = nil
    ) {
        self.action = action
        self.keepSetupCompleted = keepSetupCompleted
        self.wakeMinute = wakeMinute
        self.ownSleepNeedMinutes = ownSleepNeedMinutes
        self.pickedUnits = pickedUnits
        self.look = look
        self.compactDashboard = compactDashboard
        self.foldCards = foldCards
        self.sameOrderAllDay = sameOrderAllDay
        self.hideStress = hideStress
        self.hideCalories = hideCalories
        self.privacyMode = privacyMode
        self.tourPage = tourPage
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.use24HourClock = use24HourClock
        self.phoneUseImperial = phoneUseImperial
        self.localeId = localeId
        self.timeZoneId = timeZoneId
    }
}

// MARK: - Sleep times sheet payloads

public struct SleepTimeOptionPayload: Codable, Equatable, Sendable {
    public let iso: String
    public let label: String
}

public struct SleepTimeChoicesPayload: Codable, Equatable, Sendable {
    public let dayIso: String
    public let available: Bool
    public let sheetTitle: String
    public let fellAsleepLabel: String
    public let wokeUpLabel: String
    public let useRingsLabel: String
    public let notNowMessage: String
    public let notSavedMessage: String
    public let nothingToChooseMessage: String
    public let tooShortMessage: String
    public let shortNightMessage: String
    public let defaultFooterMessage: String
    public let earlierLost: Bool
    public let earlierLostMessage: String
    public let corrected: Bool
    public let currentStartIso: String?
    public let currentEndIso: String?
    public let starts: [SleepTimeOptionPayload]
    public let ends: [SleepTimeOptionPayload]
    /// `fitsMatrix[startIndex][endIndex]` — pre-evaluated in Swift via `SleepTimeChoices.fits`.
    public let fitsMatrix: [[Bool]]
    /// `shortMatrix[startIndex][endIndex]` — pre-evaluated in Swift via `SleepTimeChoices.isShort`.
    public let shortMatrix: [[Bool]]
}

public struct SleepTimeCorrectionResultPayload: Codable, Equatable, Sendable {
    public let saved: Bool
    public let errorMessage: String?
    public let refreshedChoices: SleepTimeChoicesPayload?
}

// MARK: - Builders

public enum AndroidSettingsBuilder {
    public static func buildSnapshot(
        storageDir: String,
        appVersion: String,
        buildNumber: String,
        use24HourClock: Bool,
        phoneUseImperial: Bool,
        localeID: String = "",
        timeZoneID: String = "",
        now: Date = Date(),
        liveController: AndroidSyncController? = nil,
        fallbackDBPath: String? = nil
    ) -> EngineEnvelope<SettingsSnapshotPayload> {
        guard !storageDir.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Storage path contains an embedded NUL byte.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage path is empty.")
        }

        let fileState = AndroidSettingsStore.read(storageDir: trimmedStorage)
        let settings = fileState.effectiveSettings
        let resolvedLocale = AndroidWording.resolveLocale(localeID)

        let syncStatus: SyncStatusSnapshot?
        let syncCtx: TodayPageBuilder.SyncContext
        if let liveController,
           liveController.stateStore.fileURL.deletingLastPathComponent().path == URL(fileURLWithPath: trimmedStorage).path {
            syncStatus = liveController.statusSnapshot(use24HourClock: use24HourClock, locale: resolvedLocale)
            syncCtx = liveController.todaySyncContext()
        } else {
            syncStatus = nil
            syncCtx = readDiskSyncContext(storageDir: trimmedStorage)
        }

        let dbProbe: DatabaseProbe = {
            if let syncStatus {
                if syncStatus.hasData { return .hasReadings }
                if syncStatus.syncProblemCode == "cannotOpenData" || syncStatus.syncProblemCode == "dataFromNewerVersion" {
                    return .unreadableOrNewer
                }
                return .empty
            }
            return probeDatabasePresence(storageDir: trimmedStorage, fallbackDBPath: fallbackDBPath)
        }()

        let hasRing = syncStatus?.hasRing ?? syncCtx.hasRing
        let hasData = (syncStatus?.hasData ?? false) || (dbProbe == .hasReadings)
        let backupHasRingData: Bool = {
            if let liveController,
               liveController.stateStore.fileURL.deletingLastPathComponent().path == URL(fileURLWithPath: trimmedStorage).path {
                return liveController.dbHasReadingsSync()
            }
            return probeDatabasePresence(storageDir: trimmedStorage, fallbackDBPath: fallbackDBPath) == .hasReadings
        }()
        let newerDatabase = (syncCtx.stateErrorCode == "newer_format")
            || (syncStatus?.syncProblemCode == "dataFromNewerVersion")
            || (syncCtx.syncProblemCode == "dataFromNewerVersion")
        let cannotTellHistory = (dbProbe == .unreadableOrNewer)
            || (syncCtx.stateErrorCode != nil)
            || (syncStatus?.syncProblemCode == "cannotOpenData")
        let inUse = hasRing || hasData || settings.startedWithRing || cannotTellHistory
        let setupStep = settings.resolvedSetupStep
        let isSetupShown = FirstSetup.isShown(step: setupStep, inUse: inUse, newerDatabase: newerDatabase)

        let finding = syncStatus?.isFinding ?? false
        let connecting = syncStatus?.connectingToName != nil
        let searched = syncStatus?.searched ?? false
        let candidateCount = syncStatus?.candidates.count ?? 0
        let ringPhase = FirstSetup.phase(
            ringSaved: hasRing,
            finding: finding,
            connecting: connecting,
            searched: searched,
            found: candidateCount
        )

        let syncRunning = syncStatus?.isSyncing ?? syncCtx.isSyncing
        let firstSync = FirstSetup.FirstSync(
            running: syncRunning,
            stepsOnly: false,
            readInWhole: syncCtx.syncLog.lastFullSync != nil,
            loggingIsOn: syncStatus?.loggingIsOn ?? syncCtx.loggingIsOn,
            timeSent: syncCtx.clockSent
        )

        let choiceMsg = syncStatus?.choiceMessage
        let btNotAllowedText = AndroidWording.bluetoothNotAllowed
        let btRefusedOnChoice = (choiceMsg == btNotAllowedText)
        let btRefusedOnSync = (syncStatus?.syncProblemCode == "bluetoothNotAllowed") && !btRefusedOnChoice
        let refusedReady = (ringPhase == .ready && btRefusedOnChoice)

        let setupTitle: String = {
            if ringPhase == .saved {
                return FirstSetup.savedTitle(firstSync)
            }
            if refusedReady {
                return AndroidWording.setupAllowNearbyDevicesTitle
            }
            return ringPhase.title
        }()

        let prefs = syncStatus?.loggingPrefs ?? .standard
        let syncProblemEnum: SyncProblem? = {
            switch syncStatus?.syncProblemCode {
            case "bluetoothOff": return .bluetoothOff
            case "bluetoothNotAllowed": return .bluetoothNotAllowed
            case "anotherRingPaired": return .anotherRingPaired
            case "ringNotRecognised": return .ringNotRecognised
            case "noRingChosen": return .noRingChosen
            case "notFound": return .notFound
            case "partial": return .partial
            case "interrupted": return .interrupted
            case "cannotOpenData": return .cannotOpenData
            case "dataFromNewerVersion": return .dataFromNewerVersion
            default: return nil
            }
        }()
        let firstSyncProblem = syncStatus?.message ?? AndroidWording.setupProblemText(syncProblemEnum)

        // Read backup metadata, timezone, and database bytes OUTSIDE TodayPageBuilder.formatLock
        // so formatLock remains strictly a leaf lock (never acquiring AndroidSyncController.lock).
        let backupConfigState = AndroidBackupStore.readState(storageDir: trimmedStorage)
        let backupConfig = backupConfigState.config ?? AndroidBackupConfig()
        let backupConfigProblemCode = backupConfigState.problemCode
        let backupConfigProblemMessage = backupConfigState.problemMessage
        let resolvedTimeZone: TimeZone = {
            if !timeZoneID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let parsed = EngineBridge.resolveTimeZone(timeZoneID) {
                return parsed
            }
            if let liveController {
                return liveController.currentTimeZone
            }
            return TimeZone.current
        }()
        let dbBytes: Int64 = {
            if let liveController,
               liveController.stateStore.fileURL.deletingLastPathComponent().path == URL(fileURLWithPath: trimmedStorage).path {
                return liveController.databaseBytesSync()
            }
            let path = fallbackDBPath
                ?? URL(fileURLWithPath: trimmedStorage, isDirectory: true)
                    .appendingPathComponent("ring.db", isDirectory: false).path
            var total: Int64 = 0
            for p in [path, path + "-wal"] {
                var st = stat()
                if stat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                    total += Int64(st.st_size)
                }
            }
            return total
        }()

        let payload = TodayPageBuilder.formatLock.withLock { () -> SettingsSnapshotPayload in
            let previousStyle = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }

            let wakeChoices = AutoSyncPolicy.wakeChoices.map {
                SettingsOptionPayload(value: "\($0)", label: AutoSyncPolicy.clock($0))
            }
            var sleepNeedChoices: [SettingsOptionPayload] = [
                SettingsOptionPayload(value: "0", label: SleepBalanceWording.automatic)
            ]
            for mins in SleepBalance.ownNeedChoices {
                sleepNeedChoices.append(
                    SettingsOptionPayload(value: "\(mins)", label: SleepBalanceWording.needChoice(mins))
                )
            }
            let effectiveUnits = settings.effectiveUnits(phoneUseImperial: phoneUseImperial)
            let unitsChoices = UnitSystem.allCases.map {
                SettingsOptionPayload(value: $0.rawValue, label: $0.label)
            }
            let lookChoices = AmbientLook.Look.allCases.map {
                SettingsOptionPayload(value: $0.rawValue, label: $0.label)
            }

            let mornings = SettingsMorningsSectionPayload(
                title: "Mornings",
                wakeTitle: "Wake-up time",
                wakeMinute: settings.wakeMinute,
                wakeValueLabel: AutoSyncPolicy.clock(settings.wakeMinute),
                wakeNote: AndroidWording.wakeNote(wakeMinute: settings.wakeMinute),
                wakeChoices: wakeChoices,
                sleepNeedTitle: SleepBalanceWording.ownNeedTitle,
                sleepNeedMinutes: settings.ownSleepNeedMinutes,
                sleepNeedValueLabel: SleepBalanceWording.needChoice(settings.ownSleepNeedMinutes),
                sleepNeedFooter: SleepBalanceWording.ownNeedFooter,
                sleepNeedChoices: sleepNeedChoices
            )

            let display = SettingsDisplaySectionPayload(
                title: "Display",
                unitsTitle: "Units",
                effectiveUnits: effectiveUnits.rawValue,
                unitsChoices: unitsChoices,
                lookTitle: AmbientLook.pickerTitle,
                effectiveLook: settings.resolvedLook.rawValue,
                lookNote: AmbientLook.pickerNote,
                lookChoices: lookChoices,
                compactTitle: "Compact dashboard",
                compactDashboard: settings.compactDashboard,
                foldCardsTitle: "Fold cards on Today",
                foldCards: settings.foldCards,
                sameOrderTitle: TodayMoment.switchTitle,
                sameOrderNote: TodayMoment.switchNote,
                sameOrderAllDay: settings.sameOrderAllDay,
                hideStressTitle: "Hide stress",
                hideStress: settings.hideStress,
                hideCaloriesTitle: "Hide calorie estimates",
                hideCalories: settings.hideCalories,
                privacyModeTitle: "Privacy mode",
                privacyModeNote: AndroidWording.privacyNote,
                privacyMode: settings.privacyMode,
                footer: AndroidWording.displayFooter
            )

            let resolvedVersion = appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedBuild = buildNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            let versionText: String
            if !resolvedVersion.isEmpty && !resolvedBuild.isEmpty {
                versionText = ReleaseNotes.versionText(app: resolvedVersion, build: resolvedBuild)
            } else if !resolvedVersion.isEmpty {
                versionText = resolvedVersion
            } else {
                versionText = "0.7.5"
            }

            let about = SettingsAboutSectionPayload(
                title: "About",
                versionLabel: ReleaseNotes.versionLabel,
                versionText: versionText,
                whatRaavuCanDoLabel: FeatureTour.title,
                paragraphs: AndroidWording.aboutParagraphs
            )

            var backupCal = Calendar(identifier: .gregorian)
            backupCal.timeZone = resolvedTimeZone
            let lastBackupText = PhoneBackupWording.lastBackup(
                backupConfig.state.lastBackupAt,
                now: now,
                calendar: backupCal,
                locale: resolvedLocale
            )
            let backups = SettingsBackupsSectionPayload(
                title: AndroidWording.backupSectionHeader,
                hasFolder: backupConfigProblemCode == nil && backupConfig.hasFolder,
                folderUri: backupConfigProblemCode == nil ? backupConfig.folderUri : nil,
                folderName: backupConfigProblemCode == nil ? backupConfig.folderName : nil,
                folderLabel: AndroidWording.backupFolderLabel,
                lastBackupLabel: AndroidWording.backupLastBackupLabel,
                lastBackupText: lastBackupText,
                databaseBytes: dbBytes,
                canBackUp: backupConfigProblemCode == nil && StoreAvailability.canBackUp(syncProblemEnum),
                hasRingData: backupHasRingData,
                configProblemCode: backupConfigProblemCode,
                configProblemMessage: backupConfigProblemMessage,
                canResetConfig: backupConfigState == .damaged || backupConfigState == .unreadable,
                resetConfigButtonLabel: AndroidWording.backupResetConfigButton,
                resetConfigConfirmTitle: AndroidWording.backupResetConfigConfirmTitle,
                resetConfigConfirmMessage: AndroidWording.backupResetConfigConfirmMessage,
                resetConfigConfirmButton: AndroidWording.backupResetConfigConfirmButton,
                chooseFolderLabel: AndroidWording.backupChooseFolder,
                chooseAnotherLabel: AndroidWording.backupChooseAnother,
                backUpNowLabel: AndroidWording.backupNow,
                savingLabel: AndroidWording.backupSaving,
                stopLabel: AndroidWording.backupStop,
                stopTitle: AndroidWording.backupStopTitle,
                stopMessage: AndroidWording.backupStopMessage,
                stopConfirmLabel: AndroidWording.backupStopConfirm,
                stopCancelLabel: AndroidWording.backupStopCancel,
                alertTitle: AndroidWording.backupAlertTitle,
                alertMessage: AndroidWording.backupAlertMessage(databaseBytes: dbBytes),
                alertChooseLabel: AndroidWording.backupAlertChoose,
                alertCancelLabel: AndroidWording.backupAlertCancel,
                footer: backupConfig.hasFolder ? AndroidWording.backupFooterOn : AndroidWording.backupFooterOff,
                passwordCreateTitle: AndroidWording.backupPasswordCreateTitle,
                passwordCreateBody: AndroidWording.backupPasswordCreateBody,
                passwordCreateCorruptBody: AndroidWording.backupPasswordCreateCorruptBody,
                passwordLabel: AndroidWording.backupPasswordLabel,
                passwordConfirmLabel: AndroidWording.backupPasswordConfirmLabel,
                passwordSaveButton: AndroidWording.backupPasswordSaveButton,
                passwordTooShort: AndroidWording.backupPasswordTooShort,
                passwordMismatch: AndroidWording.backupPasswordMismatch,
                passwordSaveFailed: AndroidWording.backupPasswordSaveFailed,
                passwordReenterTitle: AndroidWording.backupPasswordReenterTitle,
                passwordReenterBody: AndroidWording.backupPasswordReenterBody,
                passwordReenterButton: AndroidWording.backupPasswordReenterButton,
                passwordReenterWrong: AndroidWording.backupPasswordReenterWrong,
                passwordUseNewButton: AndroidWording.backupPasswordUseNewButton,
                restoreButtonTitle: AndroidWording.restoreButtonTitle,
                restoreWorkingLabel: AndroidWording.restoreWorking,
                restoreConfirmTitle: AndroidWording.restoreConfirmTitle,
                restoreConfirmMessage: AndroidWording.restoreConfirmMessage,
                restoreConfirmChooseLabel: AndroidWording.restoreConfirmChoose,
                restoreConfirmCancelLabel: AndroidWording.restoreConfirmCancel,
                restoreUnlockReason: AndroidWording.restoreUnlockReason,
                restoreNoScreenLockNote: AndroidWording.restoreNoScreenLockNote,
                restoreNotConfirmed: AndroidWording.restoreNotConfirmed,
                restorePromptUnavailable: AndroidWording.restorePromptUnavailable,
                restorePasswordTitle: AndroidWording.restorePasswordTitle,
                restorePasswordBody: AndroidWording.restorePasswordBody,
                restorePasswordButton: AndroidWording.restorePasswordButton,
                restoreCopyFailed: AndroidWording.restoreCopyFailed
            )

            let deleteAll = SettingsDeleteAllSectionPayload(
                title: AndroidWording.deleteAllTitle,
                intro: AndroidWording.deleteAllIntro,
                staysHeader: AndroidWording.deleteAllStaysHeader,
                stays: AndroidWording.deleteAllStays,
                buttonLabel: AndroidWording.deleteAllButton,
                confirmTitle: AndroidWording.deleteAllConfirmTitle,
                confirmMessage: AndroidWording.deleteAllConfirmMessage,
                confirmButtonLabel: AndroidWording.deleteAllConfirmButton,
                cancelLabel: AndroidWording.deleteAllCancel,
                unlockReason: AndroidWording.deleteAllUnlockReason,
                noScreenLockNote: AndroidWording.deleteAllNoScreenLockNote,
                workingLabel: AndroidWording.deleteAllWorking
            )

            let setup = SetupStatePayload(
                isShown: isSetupShown,
                step: setupStep?.rawValue,
                phase: phaseKey(ringPhase),
                title: setupTitle,
                promise: AndroidWording.setupPromise,
                notMedical: Wording.notMedical,
                question: FirstSetup.question,
                supported: FirstSetup.supported,
                yesLabel: FirstSetup.yes,
                noLabel: FirstSetup.no,
                backLabel: FirstSetup.back,
                laterLabel: FirstSetup.later,
                chooseAnotherLabel: FirstSetup.chooseAnother,
                chooseAnotherTitle: FirstSetup.chooseAnotherTitle,
                chooseAnotherNote: AndroidWording.setupChooseAnotherNote,
                keepSavedLabel: FirstSetup.keepSaved,
                pairedFirstNote: AndroidWording.setupPairedFirst,
                steps: AndroidWording.setupSteps,
                beforeTheSearch: FirstSetup.beforeTheSearch,
                changesTitle: FirstSetup.changesTitle,
                changes: AndroidWording.setupChanges(prefs),
                exactChangesLabel: FirstSetup.exactChanges,
                exactChangesLines: AndroidWording.firstSyncChanges(prefs),
                onlyYours: FirstSetup.onlyYours,
                keepClose: AndroidWording.setupKeepClose,
                searchButtonLabel: ringPhase.search,
                allowBluetoothTitle: AndroidWording.setupAllowNearbyDevicesTitle,
                allowBluetoothHow: AndroidWording.setupAllowBluetoothHow,
                openSettingsLabel: AndroidWording.setupOpenSettings,
                bluetoothRefused: btRefusedOnChoice,
                ringSavedLabel: FirstSetup.ringSaved(syncStatus?.ringName),
                firstSyncRunning: firstSync.isRunning,
                firstSyncDone: firstSync.isDone,
                firstSyncOffersSync: firstSync.offersSync,
                firstSyncReadInWhole: firstSync.readInWhole,
                firstSyncUnfinishedLine: FirstSetup.FirstSync.unfinished,
                firstSyncDetailsLabel: FirstSetup.FirstSync.details,
                firstSyncResultLines: firstSync.result,
                firstSyncRunningNote: firstSync.readInWhole ? FirstSetup.laterSyncRunning : FirstSetup.canContinue,
                firstSyncProblemText: firstSyncProblem,
                firstSyncNeedsSettingsButton: btRefusedOnSync,
                nextLines: FirstSetup.nextLines(firstSync).map { SetupNextLinePayload(title: $0.title, detail: $0.detail) },
                goOnLabel: FirstSetup.goOn(tourSeen: settings.tourSeen),
                syncAgainLabel: FirstSetup.syncAgain,
                doneLabel: FirstSetup.done,
                openWithoutRingLabel: FirstSetup.openWithoutRing,
                haveRingLabel: FirstSetup.haveRing
            )

            let example = ExampleMorningPayload(
                title: ExampleMorning.title,
                label: ExampleMorning.label,
                openLabel: ExampleMorning.open,
                readiness: ExampleMorning.readiness,
                readinessBand: Wording.band(ExampleMorning.readiness).rawValue,
                sleep: ExampleMorning.sleep,
                sleepBand: Wording.band(ExampleMorning.sleep).rawValue,
                activity: ExampleMorning.activity,
                activityBand: "In progress",
                comparedWithYou: ExampleMorning.comparedWithYou,
                note: ExampleMorning.note,
                nightTitle: ExampleMorning.nightTitle,
                night: ExampleMorning.night.map {
                    ExampleMorningRowPayload(name: $0.name, value: $0.value, usual: $0.usual)
                },
                usual: ExampleMorning.usual
            )

            let tourPages = AndroidFeatureTour.pages.map { page in
                FeatureTourPagePayload(
                    title: page.title,
                    features: page.features.map {
                        FeatureItemPayload(
                            id: $0.id,
                            title: $0.title,
                            line: $0.line,
                            place: $0.place,
                            symbol: $0.symbol
                        )
                    }
                )
            }
            let unseen = AndroidFeatureTour.unseen(seen: settings.seenFeatures).map {
                FeatureItemPayload(
                    id: $0.id,
                    title: $0.title,
                    line: $0.line,
                    place: $0.place,
                    symbol: $0.symbol
                )
            }
            let currentPage = AndroidFeatureTour.page(stored: settings.tourPage)
            let tour = FeatureTourPayload(
                title: FeatureTour.title,
                staysIn: FeatureTour.staysIn,
                nextLabel: FeatureTour.next,
                skipLabel: FeatureTour.skip,
                newsTitle: FeatureTour.newsTitle,
                seeAllLabel: FeatureTour.seeAll,
                currentPage: currentPage,
                positionLabel: AndroidFeatureTour.position(currentPage),
                pages: tourPages,
                unseenFeatures: unseen
            )

            let privacyCover = fileState.privacyCoverPayload()

            return SettingsSnapshotPayload(
                settingsTitle: SettingsLayout.title,
                settingsProblemCode: fileState.problemCode,
                settingsProblemMessage: fileState.problemMessage,
                canSaveSettings: fileState.canSave,
                privacyMode: settings.privacyMode,
                compactDashboard: settings.compactDashboard,
                foldCards: settings.foldCards,
                sameOrderAllDay: settings.sameOrderAllDay,
                hideStress: settings.hideStress,
                hideCalories: settings.hideCalories,
                effectiveUnits: effectiveUnits.rawValue,
                effectiveLook: settings.resolvedLook.rawValue,
                wakeMinute: settings.wakeMinute,
                ownSleepNeedMinutes: settings.ownSleepNeedMinutes,
                tourSeen: settings.tourSeen,
                mornings: mornings,
                display: display,
                backups: backups,
                deleteAll: deleteAll,
                about: about,
                setup: setup,
                exampleMorning: example,
                tour: tour,
                privacyCover: privacyCover
            )
        }

        return .success(payload)
    }

    public static func applyUpdate(
        storageDir: String,
        patchJSON: String,
        liveController: AndroidSyncController? = nil,
        fallbackDBPath: String? = nil
    ) -> EngineEnvelope<SettingsSnapshotPayload> {
        guard !storageDir.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Storage path contains an embedded NUL byte.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage path is empty.")
        }
        guard let patchData = patchJSON.data(using: .utf8),
              let patch = try? JSONDecoder().decode(SettingsUpdatePatch.self, from: patchData) else {
            return .failure(code: "invalid_patch", message: "Settings update payload is not valid JSON.")
        }

        let matchingController: AndroidSyncController? = {
            guard let liveController,
                  liveController.stateStore.fileURL.deletingLastPathComponent().path == URL(fileURLWithPath: trimmedStorage).path else {
                return nil
            }
            return liveController
        }()

        // Validate explicit action if present.
        let validActions: Set<String> = [
            "start_with_ring", "show_example", "back_to_question", "keep_saved_ring",
            "leave_setup", "finish_setup", "turn_tour", "note_features_seen",
            "reset_settings", "reset_backup_config",
        ]
        if let action = patch.action, !validActions.contains(action) {
            return .failure(code: "invalid_action", message: "Unknown settings/setup action.")
        }

        // Round 1 Point 7: User-confirmed recovery for damaged/unreadable `raavu-backups.json`
        // (explicitly refuses newer-version backup configs, and leaves `raavu-settings.json` untouched).
        if patch.action == "reset_backup_config" {
            let resetRes = AndroidBackupRuntime.resetDamagedConfig(storageDir: trimmedStorage)
            if !resetRes.ok {
                return .failure(
                    code: resetRes.error?.code ?? "backup_config_reset_failed",
                    message: resetRes.error?.message ?? AndroidWording.backupResetConfigFailed
                )
            }
            if resetRes.data?.stopped == false {
                return .failure(
                    code: "busy",
                    message: resetRes.data?.message ?? AndroidWording.backupProblem(.busy)
                )
            }
            return buildSnapshot(
                storageDir: trimmedStorage,
                appVersion: patch.appVersion ?? "0.7.5",
                buildNumber: patch.buildNumber ?? "1",
                use24HourClock: patch.use24HourClock ?? false,
                phoneUseImperial: patch.phoneUseImperial ?? false,
                localeID: patch.localeId ?? "",
                timeZoneID: patch.timeZoneId ?? "",
                liveController: matchingController,
                fallbackDBPath: fallbackDBPath
            )
        }

        // User-confirmed recovery for damaged, unreadable, or newer-version settings files.
        if patch.action == "reset_settings" {
            matchingController?.clearSearchListForSetup()
            let fresh: AndroidAppSettings
            do {
                fresh = try AndroidSettingsStore.resetPreservingOld(
                    storageDir: trimmedStorage,
                    keepSetupCompleted: patch.keepSetupCompleted ?? false
                )
            } catch let err as AndroidSettingsStoreError {
                let code: String
                switch err {
                case .cannotMoveOldFile: code = "settings_cannot_move_old"
                case .invalidPath: code = "invalid_path"
                default: code = "settings_reset_failed"
                }
                return .failure(code: code, message: err.description)
            } catch {
                return .failure(
                    code: "settings_reset_failed",
                    message: "Raavu couldn't start with fresh settings just now. Check that storage isn't full and try again."
                )
            }
            matchingController?.setOwnSleepNeedFromSettings(fresh.ownSleepNeedMinutes)
            // Round 2 Point 4: Settings file is the source of truth; pass the reset wake-up time
            // to sync without hiding failures via `try?`.
            do {
                try syncWakeMinuteToStateStore(
                    fresh.wakeMinute,
                    storageDir: trimmedStorage,
                    matchingController: matchingController
                )
            } catch {
                return .failure(
                    code: "wake_sync_save_failed",
                    message: "Fresh settings were saved and your default wake-up time is in use. Raavu couldn't update its copy in the ring settings file just now and will try again at the next sync."
                )
            }
            return buildSnapshot(
                storageDir: trimmedStorage,
                appVersion: patch.appVersion ?? "0.7.5",
                buildNumber: patch.buildNumber ?? "1",
                use24HourClock: patch.use24HourClock ?? false,
                phoneUseImperial: patch.phoneUseImperial ?? false,
                localeID: patch.localeId ?? "",
                timeZoneID: patch.timeZoneId ?? "",
                liveController: matchingController,
                fallbackDBPath: fallbackDBPath
            )
        }

        // Round 2 Point 6: Refuse setup actions ONLY when nothing can be saved (unreadable, newer
        // version, or unparseable file). Partly damaged files (`canSave == true`) let setup go on
        // and preserve a `.damaged` copy beside the new file, matching Settings and the notice.
        let setupActions: Set<String> = [
            "start_with_ring", "show_example", "back_to_question", "keep_saved_ring",
            "leave_setup", "finish_setup", "turn_tour",
        ]
        if let action = patch.action, setupActions.contains(action) {
            let currentState = AndroidSettingsStore.read(storageDir: trimmedStorage, migrateWakeMinute: true)
            if !currentState.canSave {
                return .failure(
                    code: "settings_problem_reset_required",
                    message: currentState.problemMessage
                        ?? "Your earlier settings file couldn't be used. Start with fresh settings first."
                )
            }
        }

        // Handle setup actions that clear the ring search list on the controller.
        if let action = patch.action {
            switch action {
            case "start_with_ring", "back_to_question", "leave_setup":
                matchingController?.clearSearchListForSetup()
            case "keep_saved_ring":
                matchingController?.keepSavedRingForSetup()
            default:
                break
            }
        }

        // Round 2 Point 4: Save `raavu-settings.json` FIRST (it is the source of truth), then pass
        // wakeMinute to sync so a failed settings save (e.g. 99 backup slots full) never leaves sync
        // changed while settings stayed at the old wake-up time.
        let updated: AndroidAppSettings
        do {
            updated = try AndroidSettingsStore.update(storageDir: trimmedStorage) { s in
                if let wake = patch.wakeMinute {
                    s.wakeMinute = AutoSyncPolicy.forWake(wake).wakeMinute
                }
                if let need = patch.ownSleepNeedMinutes {
                    s.ownSleepNeedMinutes = (need == 0) ? nil : SleepBalance.ownNeed(need)
                }
                if let units = patch.pickedUnits, let parsed = UnitSystem(rawValue: units) {
                    s.pickedUnits = parsed.rawValue
                }
                if let look = patch.look, let parsed = AmbientLook.Look(rawValue: look) {
                    s.look = parsed.rawValue
                }
                if let compact = patch.compactDashboard { s.compactDashboard = compact }
                if let fold = patch.foldCards { s.foldCards = fold }
                if let sameOrder = patch.sameOrderAllDay { s.sameOrderAllDay = sameOrder }
                if let hideStress = patch.hideStress { s.hideStress = hideStress }
                if let hideCal = patch.hideCalories { s.hideCalories = hideCal }
                if let privacy = patch.privacyMode { s.privacyMode = privacy }

                if let action = patch.action {
                    switch action {
                    case "start_with_ring":
                        if s.resolvedSetupStep == .tour {
                            s.seenFeatures = AndroidFeatureTour.noted(seen: s.seenFeatures)
                        }
                        s.setupStep = FirstSetup.Step.ring.rawValue
                        s.tourPage = 0
                    case "show_example":
                        s.setupStep = FirstSetup.Step.example.rawValue
                        s.tourPage = 0
                    case "back_to_question":
                        s.setupStep = nil
                        s.tourPage = 0
                    case "keep_saved_ring":
                        break
                    case "leave_setup":
                        if s.tourSeen {
                            s.startedWithRing = true
                            s.setupStep = nil
                            s.tourPage = 0
                        } else {
                            s.setupStep = FirstSetup.Step.tour.rawValue
                            s.tourPage = 0
                        }
                    case "finish_setup":
                        s.startedWithRing = true
                        if s.resolvedSetupStep == .tour {
                            s.seenFeatures = AndroidFeatureTour.noted(seen: s.seenFeatures)
                        }
                        s.setupStep = nil
                        s.tourPage = 0
                    case "turn_tour":
                        if let page = patch.tourPage {
                            s.tourPage = AndroidFeatureTour.page(stored: page)
                        }
                    case "note_features_seen":
                        s.seenFeatures = AndroidFeatureTour.noted(seen: s.seenFeatures)
                    default:
                        break
                    }
                } else if let page = patch.tourPage {
                    s.tourPage = AndroidFeatureTour.page(stored: page)
                }
            }
        } catch let err as AndroidSettingsStoreError {
            let code: String
            switch err {
            case .unreadableAtLoad: code = "settings_unreadable"
            case .newerVersion: code = "settings_newer_version"
            case .damagedRequiresReset: code = "settings_damaged_reset_required"
            case .noRoomForDamagedCopy: code = "settings_no_room"
            case .cannotMoveOldFile: code = "settings_cannot_move_old"
            case .invalidPath: code = "invalid_path"
            case .ioFailed: code = "settings_save_failed"
            }
            return .failure(code: code, message: err.description)
        } catch {
            return .failure(
                code: "settings_save_failed",
                message: "That settings change couldn't be saved just now. Check that storage isn't full and try again."
            )
        }

        if patch.ownSleepNeedMinutes != nil {
            matchingController?.setOwnSleepNeedFromSettings(updated.ownSleepNeedMinutes)
        }

        if patch.wakeMinute != nil {
            do {
                try syncWakeMinuteToStateStore(
                    updated.wakeMinute,
                    storageDir: trimmedStorage,
                    matchingController: matchingController
                )
            } catch {
                return .failure(
                    code: "wake_sync_save_failed",
                    message: "Your wake-up time was saved and is in use. Raavu couldn't update its copy in the ring settings file just now and will try again at the next sync."
                )
            }
        }

        return buildSnapshot(
            storageDir: trimmedStorage,
            appVersion: patch.appVersion ?? "0.7.5",
            buildNumber: patch.buildNumber ?? "1",
            use24HourClock: patch.use24HourClock ?? false,
            phoneUseImperial: patch.phoneUseImperial ?? false,
            localeID: patch.localeId ?? "",
            timeZoneID: patch.timeZoneId ?? "",
            liveController: matchingController,
            fallbackDBPath: fallbackDBPath
        )
    }

    // MARK: - Sleep times choices & correction

    public static func sleepTimeChoices(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        use24HourClock: Bool,
        liveController: AndroidSyncController? = nil
    ) -> EngineEnvelope<SleepTimeChoicesPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        let trimmedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDay = dayISO.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDB.isEmpty, RingDay(iso: trimmedDay) != nil else {
            return .failure(code: "invalid_day", message: "Day must use YYYY-MM-DD format.")
        }

        let choices: SleepTimeChoices?
        if let liveController, liveController.dbPath == trimmedDB {
            choices = liveController.sleepTimeChoicesSync(dayISO: trimmedDay)
        } else {
            choices = readStandaloneSleepTimeChoices(dbPath: trimmedDB, dayISO: trimmedDay)
        }

        return .success(formatSleepTimeChoices(dayISO: trimmedDay, choices: choices, use24HourClock: use24HourClock))
    }

    public static func correctSleepTimes(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        startISO: String?,
        endISO: String?,
        resetToRing: Bool,
        use24HourClock: Bool,
        liveController: AndroidSyncController? = nil
    ) -> EngineEnvelope<SleepTimeCorrectionResultPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        let trimmedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDay = dayISO.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDB.isEmpty, let day = RingDay(iso: trimmedDay) else {
            return .failure(code: "invalid_day", message: "Day must use YYYY-MM-DD format.")
        }

        let correction: SleepCorrection?
        if resetToRing {
            correction = nil
        } else {
            let trimmedStart = startISO?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmedEnd = endISO?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let startMin = trimmedStart.isEmpty ? nil : WallMinute(iso: trimmedStart)
            let endMin = trimmedEnd.isEmpty ? nil : WallMinute(iso: trimmedEnd)
            if (!trimmedStart.isEmpty && startMin == nil) || (!trimmedEnd.isEmpty && endMin == nil) {
                return .failure(code: "invalid_time", message: "Sleep time must use YYYY-MM-DDTHH:MM format.")
            }
            // Compute exact side-only correction against the recorded night (so unchanged sides keep following the ring).
            let currentChoices: SleepTimeChoices?
            if let liveController, liveController.dbPath == trimmedDB {
                currentChoices = liveController.sleepTimeChoicesSync(dayISO: trimmedDay)
            } else {
                currentChoices = readStandaloneSleepTimeChoices(dbPath: trimmedDB, dayISO: trimmedDay)
            }
            if let currentChoices, let s = startMin, let e = endMin {
                let c = currentChoices.correction(start: s, end: e)
                correction = (c == SleepCorrection()) ? nil : c
            } else {
                let c = SleepCorrection(start: startMin, end: endMin)
                correction = (c == SleepCorrection()) ? nil : c
            }
        }

        let saved: Bool
        if let liveController, liveController.dbPath == trimmedDB {
            saved = liveController.correctSleepSync(dayISO: trimmedDay, to: correction)
        } else {
            saved = saveStandaloneSleepCorrection(dbPath: trimmedDB, day: day, correction: correction)
        }

        if saved {
            return .success(SleepTimeCorrectionResultPayload(
                saved: true,
                errorMessage: nil,
                refreshedChoices: nil
            ))
        }

        // Refused (e.g., sync running, unreadable file, or sync brought another night):
        // return refreshed choices when available so the sheet updates immediately (SleepTimesSheet.swift:109).
        let refreshed: SleepTimeChoices?
        if let liveController, liveController.dbPath == trimmedDB {
            refreshed = liveController.sleepTimeChoicesSync(dayISO: trimmedDay)
        } else {
            refreshed = readStandaloneSleepTimeChoices(dbPath: trimmedDB, dayISO: trimmedDay)
        }
        return .success(SleepTimeCorrectionResultPayload(
            saved: false,
            errorMessage: SleepTimesWording.notSaved,
            refreshedChoices: refreshed.map { formatSleepTimeChoices(dayISO: trimmedDay, choices: $0, use24HourClock: use24HourClock) }
        ))
    }

    private static func readStandaloneSleepTimeChoices(dbPath: String, dayISO: String) -> SleepTimeChoices? {
        guard let day = RingDay(iso: dayISO) else { return nil }
        let url = URL(fileURLWithPath: dbPath)
            .deletingLastPathComponent()
            .appendingPathComponent(SleepTimes.fileName, isDirectory: false)
        return EngineBridge.dbLock.withLock {
            try? AndroidDataGateBarrier.withAccess {
                var st = stat()
                guard lstat(dbPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
                let history = try RingHistory(path: dbPath)
                var problem: SleepTimes.FileError?
                do {
                    history.sleepTimes = try SleepTimes.read(url)
                } catch {
                    problem = error as? SleepTimes.FileError ?? .notReadable
                }
                guard var choices = try history.sleepTimeChoices(for: day) else { return nil }
                choices.earlierLost = (problem != nil)
                return choices
            }
        }
    }

    private static func saveStandaloneSleepCorrection(dbPath: String, day: RingDay, correction: SleepCorrection?) -> Bool {
        let url = URL(fileURLWithPath: dbPath)
            .deletingLastPathComponent()
            .appendingPathComponent(SleepTimes.fileName, isDirectory: false)
        return EngineBridge.dbLock.withLock {
            (try? AndroidDataGateBarrier.withAccess {
                var st = stat()
                guard lstat(dbPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
                let history = try RingHistory(path: dbPath)
                var problem: SleepTimes.FileError?
                do {
                    history.sleepTimes = try SleepTimes.read(url)
                } catch {
                    problem = error as? SleepTimes.FileError ?? .notReadable
                }
                guard problem != .notReadable else { return false }
                if let correction, (try? history.recordedNight(for: day).map(correction.isInside)) != true {
                    return false
                }
                var times = history.sleepTimes
                times[day] = correction
                guard times != history.sleepTimes else { return true }
                var damaged: Data?
                if case .damaged(let bytes) = problem { damaged = bytes }
                try times.write(to: url, keeping: damaged)
                return true
            }) ?? false
        }
    }

    private static func formatSleepTimeChoices(
        dayISO: String,
        choices: SleepTimeChoices?,
        use24HourClock: Bool
    ) -> SleepTimeChoicesPayload {
        TodayPageBuilder.formatLock.withLock {
            let previousStyle = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }
            guard let choices else {
                return SleepTimeChoicesPayload(
                    dayIso: dayISO,
                    available: false,
                    sheetTitle: SleepTimesWording.sheetTitle,
                    fellAsleepLabel: SleepTimesWording.fellAsleep,
                    wokeUpLabel: SleepTimesWording.wokeUp,
                    useRingsLabel: SleepTimesWording.useRings,
                    notNowMessage: SleepTimesWording.notNow,
                    notSavedMessage: SleepTimesWording.notSaved,
                    nothingToChooseMessage: SleepTimesWording.nothingToChoose,
                    tooShortMessage: SleepTimesWording.tooShort,
                    shortNightMessage: AndroidWording.sleepTimesShortNight,
                    defaultFooterMessage: AndroidWording.sleepTimesFooter,
                    earlierLost: false,
                    earlierLostMessage: AndroidWording.sleepTimesEarlierLost,
                    corrected: false,
                    currentStartIso: nil,
                    currentEndIso: nil,
                    starts: [],
                    ends: [],
                    fitsMatrix: [],
                    shortMatrix: []
                )
            }
            let startOptions = choices.starts.map {
                SleepTimeOptionPayload(iso: $0.iso, label: WallClock.shown($0.iso) ?? $0.iso)
            }
            let endOptions = choices.ends.map {
                SleepTimeOptionPayload(iso: $0.iso, label: WallClock.shown($0.iso) ?? $0.iso)
            }
            let fitsMatrix = choices.starts.map { s in
                choices.ends.map { e in choices.fits(start: s, end: e) }
            }
            let shortMatrix = choices.starts.map { s in
                choices.ends.map { e in choices.isShort(start: s, end: e) }
            }
            return SleepTimeChoicesPayload(
                dayIso: dayISO,
                available: true,
                sheetTitle: SleepTimesWording.sheetTitle,
                fellAsleepLabel: SleepTimesWording.fellAsleep,
                wokeUpLabel: SleepTimesWording.wokeUp,
                useRingsLabel: SleepTimesWording.useRings,
                notNowMessage: SleepTimesWording.notNow,
                notSavedMessage: SleepTimesWording.notSaved,
                nothingToChooseMessage: SleepTimesWording.nothingToChoose,
                tooShortMessage: SleepTimesWording.tooShort,
                shortNightMessage: AndroidWording.sleepTimesShortNight,
                defaultFooterMessage: AndroidWording.sleepTimesFooter,
                earlierLost: choices.earlierLost,
                earlierLostMessage: AndroidWording.sleepTimesEarlierLost,
                corrected: choices.corrected,
                currentStartIso: choices.start.iso,
                currentEndIso: choices.end.iso,
                starts: startOptions,
                ends: endOptions,
                fitsMatrix: fitsMatrix,
                shortMatrix: shortMatrix
            )
        }
    }

    private static func phaseKey(_ phase: FirstSetup.RingPhase) -> String {
        switch phase {
        case .ready: return "ready"
        case .looking: return "looking"
        case .nothingFound: return "nothingFound"
        case .found: return "found"
        case .connecting: return "connecting"
        case .saved: return "saved"
        }
    }

    private enum DatabaseProbe {
        case empty
        case hasReadings
        case unreadableOrNewer
    }

    private static func probeDatabasePresence(storageDir: String, fallbackDBPath: String?) -> DatabaseProbe {
        let dbPath = fallbackDBPath
            ?? URL(fileURLWithPath: storageDir, isDirectory: true)
                .appendingPathComponent("ring.db", isDirectory: false).path
        return EngineBridge.dbLock.withLock {
            do {
                return try AndroidDataGateBarrier.withAccess {
                    var st = stat()
                    if lstat(dbPath, &st) != 0 {
                        return (errno == ENOENT || errno == ENOTDIR) ? .empty : .unreadableOrNewer
                    }
                    guard (st.st_mode & S_IFMT) == S_IFREG else {
                        return .unreadableOrNewer
                    }
                    let history = try RingHistory(path: dbPath)
                    return (try history.hasReadings()) ? .hasReadings : .empty
                }
            } catch {
                return .unreadableOrNewer
            }
        }
    }

    private static func syncWakeMinuteToStateStore(
        _ wakeMinute: Int,
        storageDir: String,
        matchingController: AndroidSyncController?
    ) throws {
        let clamped = AutoSyncPolicy.forWake(wakeMinute).wakeMinute
        if let matchingController {
            try matchingController.setWakeMinuteFromSettings(clamped)
        } else {
            let stateStore = try AndroidStateStore(storageDir: storageDir)
            if stateStore.state.wakeMinute != clamped {
                _ = try stateStore.update { $0.wakeMinute = clamped }
            }
        }
    }

    private static func readDiskSyncContext(storageDir: String) -> TodayPageBuilder.SyncContext {
        do {
            let store = try AndroidStateStore(storageDir: storageDir)
            let s = store.state
            return TodayPageBuilder.SyncContext(
                hasRing: s.pinnedRing != nil,
                isSyncing: false,
                syncStageLabel: nil,
                syncProblemCode: nil,
                syncProblemText: nil,
                lastSync: s.lastSync,
                syncLog: s.syncLog,
                loggingIsOn: s.loggingIsOn,
                clockSent: store.clockPolicy().lastSetDay != nil,
                wakeMinute: s.wakeMinute,
                openCards: s.openCards,
                batterySince: s.batterySinceISO.flatMap(WallMinute.init(iso:))
            )
        } catch AndroidStateStoreError.newerVersion {
            return TodayPageBuilder.SyncContext(stateErrorCode: "newer_format")
        } catch {
            return TodayPageBuilder.SyncContext(stateErrorCode: "state_store_error")
        }
    }
}
