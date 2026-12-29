package local.example.raavu.engine

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.attribute.BasicFileAttributes

/**
 * Immutable Kotlin models and JSON parser for Settings, Setup, Example Morning, Android Feature
 * Tour, Privacy Cover, and Sleep Times Correction payloads returned by the Swift engine
 * (`AndroidSetupAndSettings.swift`). Kotlin formats nothing that Swift already formats.
 */
data class SettingsOption(
    val value: String,
    val label: String
)

data class SettingsMorningsSection(
    val title: String,
    val wakeTitle: String,
    val wakeMinute: Int,
    val wakeValueLabel: String,
    val wakeNote: String,
    val wakeChoices: List<SettingsOption>,
    val sleepNeedTitle: String,
    val sleepNeedMinutes: Int?,
    val sleepNeedValueLabel: String,
    val sleepNeedFooter: String,
    val sleepNeedChoices: List<SettingsOption>
)

data class SettingsDisplaySection(
    val title: String,
    val unitsTitle: String,
    val effectiveUnits: String,
    val unitsChoices: List<SettingsOption>,
    val lookTitle: String,
    val effectiveLook: String,
    val lookNote: String,
    val lookChoices: List<SettingsOption>,
    val compactTitle: String,
    val compactDashboard: Boolean,
    val foldCardsTitle: String,
    val foldCards: Boolean,
    val sameOrderTitle: String,
    val sameOrderNote: String,
    val sameOrderAllDay: Boolean,
    val hideStressTitle: String,
    val hideStress: Boolean,
    val hideCaloriesTitle: String,
    val hideCalories: Boolean,
    val privacyModeTitle: String,
    val privacyModeNote: String,
    val privacyMode: Boolean,
    val footer: String
)

data class SettingsBackupsSection(
    val title: String,
    val hasFolder: Boolean,
    val folderUri: String?,
    val folderName: String?,
    val folderLabel: String,
    val lastBackupLabel: String,
    val lastBackupText: String,
    val databaseBytes: Long,
    val canBackUp: Boolean,
    val hasRingData: Boolean,
    val configProblemCode: String? = null,
    val configProblemMessage: String? = null,
    val canResetConfig: Boolean = false,
    val resetConfigButtonLabel: String = "Start backup settings again",
    val resetConfigConfirmTitle: String = "Start backup settings again?",
    val resetConfigConfirmMessage: String =
        "Raavu will keep the unreadable backup settings file aside and let you choose a new backup folder. Copies already in any folder stay untouched.",
    val resetConfigConfirmButton: String = "Start again",
    val chooseFolderLabel: String,
    val chooseAnotherLabel: String,
    val backUpNowLabel: String,
    val savingLabel: String,
    val stopLabel: String,
    val stopTitle: String,
    val stopMessage: String,
    val stopConfirmLabel: String,
    val stopCancelLabel: String,
    val alertTitle: String,
    val alertMessage: String,
    val alertChooseLabel: String,
    val alertCancelLabel: String,
    val footer: String,
    val passwordCreateTitle: String,
    val passwordCreateBody: String,
    val passwordCreateCorruptBody: String =
        "Raavu couldn't read its saved backup key on this phone, so choose a new backup password. Nobody can recover it, and without it your new backups can't be opened on this phone or a new one. Older copies already in your backups folder stay as they are and keep their old password.",
    val passwordLabel: String,
    val passwordConfirmLabel: String,
    val passwordSaveButton: String,
    val passwordTooShort: String,
    val passwordMismatch: String,
    val passwordSaveFailed: String,
    val passwordReenterTitle: String,
    val passwordReenterBody: String,
    val passwordReenterButton: String,
    val passwordReenterWrong: String,
    val passwordUseNewButton: String,
    val restoreButtonTitle: String,
    val restoreWorkingLabel: String,
    val restoreConfirmTitle: String,
    val restoreConfirmMessage: String,
    val restoreConfirmChooseLabel: String,
    val restoreConfirmCancelLabel: String,
    val restoreUnlockReason: String,
    val restoreNoScreenLockNote: String,
    val restoreNotConfirmed: String,
    val restorePromptUnavailable: String =
        "Android couldn't show the screen-lock prompt just now, so nothing was changed. Try again.",
    val restorePasswordTitle: String,
    val restorePasswordBody: String,
    val restorePasswordButton: String,
    val restoreCopyFailed: String
)

data class SettingsDeleteAllSection(
    val title: String,
    val intro: String,
    val staysHeader: String,
    val stays: List<String>,
    val buttonLabel: String,
    val confirmTitle: String,
    val confirmMessage: String,
    val confirmButtonLabel: String,
    val cancelLabel: String,
    val unlockReason: String,
    val noScreenLockNote: String,
    val workingLabel: String
)

data class BackupFolderCheckResult(
    val accepted: Boolean,
    val folderName: String?,
    val problemCode: String?,
    val problemMessage: String?,
    val readyForBackup: Boolean,
    val hasRingData: Boolean
)

data class BackupStopResult(
    val stopped: Boolean,
    val message: String?
)

data class BackupRunResult(
    val saved: Boolean,
    val skippedUnchanged: Boolean,
    val replacedOwnCopy: Boolean,
    val setAsideName: String?,
    val statusMessage: String? = null,
    val lastBackupText: String,
    val problemCode: String?,
    val problemMessage: String?
)

data class BackupInspectionResult(
    val status: String,
    val saltBase64: String?,
    val rounds: Int?,
    val keyIdHex: String?,
    val message: String?
)

data class RestoreResult(
    val restored: Boolean,
    val alreadyImported: Boolean,
    val wrongPassword: Boolean,
    val rowsAdded: Int,
    val title: String,
    val lines: List<String>,
    val errorCode: String?
)

data class DeleteAllStatusInfo(
    val state: String,
    val blocksWork: Boolean,
    val hidesApp: Boolean,
    val title: String,
    val body: String,
    val message: String?,
    val tryAgainLabel: String,
    val closeLabel: String = "Close Raavu",
    val leftParts: List<String>
)

data class SettingsAboutSection(
    val title: String,
    val versionLabel: String,
    val versionText: String,
    val whatRaavuCanDoLabel: String,
    val paragraphs: List<String>
)

data class SetupNextLine(
    val title: String,
    val detail: String
)

data class SetupStateInfo(
    val isShown: Boolean,
    val step: String?,
    val phase: String,
    val title: String,
    val promise: String,
    val notMedical: String,
    val question: String,
    val supported: String,
    val yesLabel: String,
    val noLabel: String,
    val backLabel: String,
    val laterLabel: String,
    val chooseAnotherLabel: String,
    val chooseAnotherTitle: String,
    val chooseAnotherNote: String,
    val keepSavedLabel: String,
    val pairedFirstNote: String,
    val steps: List<String>,
    val beforeTheSearch: String,
    val changesTitle: String,
    val changes: List<String>,
    val exactChangesLabel: String,
    val exactChangesLines: List<String>,
    val onlyYours: String,
    val keepClose: String,
    val searchButtonLabel: String?,
    val allowBluetoothTitle: String,
    val allowBluetoothHow: String,
    val openSettingsLabel: String,
    val bluetoothRefused: Boolean,
    val ringSavedLabel: String,
    val firstSyncRunning: Boolean,
    val firstSyncDone: Boolean,
    val firstSyncOffersSync: Boolean,
    val firstSyncReadInWhole: Boolean,
    val firstSyncUnfinishedLine: String,
    val firstSyncDetailsLabel: String,
    val firstSyncResultLines: List<String>,
    val firstSyncRunningNote: String,
    val firstSyncProblemText: String?,
    val firstSyncNeedsSettingsButton: Boolean,
    val nextLines: List<SetupNextLine>,
    val goOnLabel: String,
    val syncAgainLabel: String,
    val doneLabel: String,
    val openWithoutRingLabel: String,
    val haveRingLabel: String
)

data class ExampleMorningRow(
    val name: String,
    val value: String,
    val usual: String
)

data class ExampleMorningInfo(
    val title: String,
    val label: String,
    val openLabel: String,
    val readiness: Int,
    val readinessBand: String,
    val sleep: Int,
    val sleepBand: String,
    val activity: Int,
    val activityBand: String,
    val comparedWithYou: String,
    val note: String,
    val nightTitle: String,
    val night: List<ExampleMorningRow>,
    val usual: String
)

data class FeatureItem(
    val id: String,
    val title: String,
    val line: String,
    val place: String,
    val symbol: String
)

data class FeatureTourPage(
    val title: String,
    val features: List<FeatureItem>
)

data class FeatureTourInfo(
    val title: String,
    val staysIn: String,
    val nextLabel: String,
    val skipLabel: String,
    val newsTitle: String,
    val seeAllLabel: String,
    val currentPage: Int,
    val positionLabel: String,
    val pages: List<FeatureTourPage>,
    val unseenFeatures: List<FeatureItem>
)

data class PrivacyCoverInfo(
    val title: String = "Readings hidden",
    val detail: String = "Privacy mode is on. Turn it off in Ring tab > Settings > Display to see your readings.",
    val symbol: String = "eye.slash"
)

data class SettingsSnapshot(
    val settingsTitle: String,
    val settingsProblemCode: String?,
    val settingsProblemMessage: String?,
    val canSaveSettings: Boolean,
    val privacyMode: Boolean,
    val compactDashboard: Boolean,
    val foldCards: Boolean,
    val sameOrderAllDay: Boolean,
    val hideStress: Boolean,
    val hideCalories: Boolean,
    val effectiveUnits: String,
    val effectiveLook: String,
    val wakeMinute: Int,
    val ownSleepNeedMinutes: Int?,
    val tourSeen: Boolean,
    val mornings: SettingsMorningsSection,
    val display: SettingsDisplaySection,
    val backups: SettingsBackupsSection,
    val deleteAll: SettingsDeleteAllSection,
    val about: SettingsAboutSection,
    val setup: SetupStateInfo,
    val exampleMorning: ExampleMorningInfo,
    val tour: FeatureTourInfo,
    val privacyCover: PrivacyCoverInfo
)

data class SleepTimeOption(
    val iso: String,
    val label: String
)

data class SleepTimeChoicesInfo(
    val dayIso: String,
    val available: Boolean,
    val sheetTitle: String,
    val fellAsleepLabel: String,
    val wokeUpLabel: String,
    val useRingsLabel: String,
    val notNowMessage: String,
    val notSavedMessage: String,
    val nothingToChooseMessage: String,
    val tooShortMessage: String,
    val shortNightMessage: String,
    val defaultFooterMessage: String,
    val earlierLost: Boolean,
    val earlierLostMessage: String,
    val corrected: Boolean,
    val currentStartIso: String?,
    val currentEndIso: String?,
    val starts: List<SleepTimeOption>,
    val ends: List<SleepTimeOption>,
    val fitsMatrix: List<List<Boolean>>,
    val shortMatrix: List<List<Boolean>>
) {
    fun fits(startIdx: Int, endIdx: Int): Boolean =
        fitsMatrix.getOrNull(startIdx)?.getOrNull(endIdx) ?: false

    fun isShort(startIdx: Int, endIdx: Int): Boolean =
        shortMatrix.getOrNull(startIdx)?.getOrNull(endIdx) ?: false

    fun footerFor(startIdx: Int, endIdx: Int): String {
        if (starts.size == 1 && ends.size == 1) return nothingToChooseMessage
        if (!fits(startIdx, endIdx)) return tooShortMessage
        return if (isShort(startIdx, endIdx)) shortNightMessage else defaultFooterMessage
    }
}

data class SleepTimeCorrectionResult(
    val saved: Boolean,
    val errorMessage: String?,
    val refreshedChoices: SleepTimeChoicesInfo?
)

/**
 * Reason why readings are currently hidden under Privacy mode (Promise P2), determined directly
 * from `SettingsPersistence` and `EarlyPrivacyModeReader` rather than inferred from a cached or
 * not-yet-loaded `SettingsSnapshot`.
 */
enum class PrivacyCoverReason {
    /** Readings are uncovered (explicit `"privacyMode": false`, or true first start). */
    NONE,
    /** Settings file explicitly says `"privacyMode": true`. */
    ENABLED,
    /** A Privacy-ON change is currently being saved to disk. */
    SAVING,
    /** Turning Privacy mode ON failed; readings stay covered until retry or Leave it off. */
    SAVE_FAILED,
    /** Settings file is unreadable, damaged, or missing while `raavu-privacy-on` is present. */
    FILE_UNREADABLE;

    val isCovered: Boolean get() = this != NONE
}

/**
 * Synchronous Frame-1 reader for `privacyMode` from `<filesDir>/raavu-settings.json` plus its
 * companion marker `<filesDir>/raavu-privacy-on`, used in `MainActivity.onCreate` BEFORE
 * `setContent` so `FLAG_SECURE` and `setRecentsScreenshotEnabled` are armed before the first frame
 * ever draws (Promise P2). Never writes to disk.
 *
 * Exact shared truth table with Swift `AndroidSettingsStore.read` (Round 2 Point 1):
 * - When `raavu-settings.json` exists and contains a readable JSON boolean `"privacyMode"`, that
 *   exact boolean wins (whether the marker exists or not).
 * - When `raavu-settings.json` exists WITHOUT a readable JSON boolean `"privacyMode"` (missing
 *   key, misspelled key, non-boolean value, non-regular entry, unreadable file, invalid UTF-8, or
 *   malformed/trailing JSON), return `true` (covered) even without the marker: Raavu always writes
 *   the flag, so a missing one is damage.
 * - When `raavu-settings.json` is absent (`NoSuchFileException`), the marker `raavu-privacy-on`
 *   decides: present (or unreadable) -> `true` (covered); absent -> `false` (first start).
 */
object EarlyPrivacyModeReader {
    const val SETTINGS_FILE_NAME = "raavu-settings.json"
    const val PRIVACY_MARKER_FILE_NAME = "raavu-privacy-on"

    fun isPrivacyMarkerActive(storageDir: File): Boolean {
        val markerPath = File(storageDir, PRIVACY_MARKER_FILE_NAME).toPath()
        return try {
            Files.readAttributes(markerPath, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            true
        } catch (_: NoSuchFileException) {
            false
        } catch (_: Exception) {
            true
        }
    }

    /**
     * Returns `true` if any `raavu-settings.json` entry currently exists on disk (even unreadable or
     * non-regular), and `false` only when the file is absent (`NoSuchFileException`). Used so
     * `ResetSettingsConfirmDialog` promises to keep a copy of the earlier file only when one exists.
     */
    fun hasSettingsEntry(storageDir: File): Boolean {
        val path = File(storageDir, SETTINGS_FILE_NAME).toPath()
        return try {
            Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            true
        } catch (_: NoSuchFileException) {
            false
        } catch (_: Exception) {
            true
        }
    }

    /**
     * Returns the explicit boolean `"privacyMode"` from `raavu-settings.json` when the file is a
     * regular, readable, strict RFC 8259 JSON object with a single `"privacyMode"` boolean key;
     * otherwise returns `null` (missing, unreadable, non-regular, damaged, or missing/duplicate flag).
     */
    fun readExplicitPrivacyBooleanOrNull(storageDir: File): Boolean? {
        val path = File(storageDir, SETTINGS_FILE_NAME).toPath()
        return try {
            val attrs = Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            if (!attrs.isRegularFile) {
                null
            } else {
                parseExplicitPrivacyBoolean(Files.readAllBytes(path))
            }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Removes `raavu-privacy-on` ONLY when the user explicitly chose "Leave it off" after turning
     * Privacy mode on failed AND `raavu-settings.json` either explicitly says `"privacyMode": false`
     * or is absent. Never removes the marker if `raavu-settings.json` is damaged, unreadable, or
     * says `"privacyMode": true`.
     */
    fun clearPrivacyMarkerIfSettingsAllowUncovered(storageDir: File) {
        val path = File(storageDir, SETTINGS_FILE_NAME).toPath()
        val settingsAllowOff = try {
            val attrs = Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            if (!attrs.isRegularFile) {
                false
            } else {
                parseExplicitPrivacyBoolean(Files.readAllBytes(path)) == false
            }
        } catch (_: NoSuchFileException) {
            true
        } catch (_: Exception) {
            false
        }
        if (settingsAllowOff) {
            try {
                File(storageDir, PRIVACY_MARKER_FILE_NAME).delete()
            } catch (_: Exception) {
            }
        }
    }

    fun readPrivacyCoverReasonSync(storageDir: File): PrivacyCoverReason {
        val path = File(storageDir, SETTINGS_FILE_NAME).toPath()
        val attrs = try {
            Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        } catch (_: NoSuchFileException) {
            return if (isPrivacyMarkerActive(storageDir)) {
                PrivacyCoverReason.FILE_UNREADABLE
            } else {
                PrivacyCoverReason.NONE
            }
        } catch (_: Exception) {
            return PrivacyCoverReason.FILE_UNREADABLE
        }
        if (!attrs.isRegularFile) return PrivacyCoverReason.FILE_UNREADABLE

        return try {
            when (parseExplicitPrivacyBoolean(Files.readAllBytes(path))) {
                true -> PrivacyCoverReason.ENABLED
                false -> PrivacyCoverReason.NONE
                null -> PrivacyCoverReason.FILE_UNREADABLE
            }
        } catch (_: Exception) {
            PrivacyCoverReason.FILE_UNREADABLE
        }
    }

    fun readPrivacyModeSync(storageDir: File): Boolean =
        readPrivacyCoverReasonSync(storageDir).isCovered

    private fun parseExplicitPrivacyBoolean(bytes: ByteArray): Boolean? {
        val raw = try {
            val decoder = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            decoder.decode(ByteBuffer.wrap(bytes)).toString()
        } catch (_: Exception) {
            return null
        }
        // Round 2 Addition D: Strict RFC 8259 JSON parser matching Swift JSONDecoder so non-standard
        // forms accepted by org.json.JSONTokener (such as trailing commas, single quotes, unquoted
        // keys, or comments) are treated as damaged -> fail-closed (covered) on Frame 1 too.
        return StrictJsonPrivacyParser(raw).parseTopLevelPrivacyBoolean()
    }

    private sealed class JsonToken {
        data class Bool(val value: Boolean) : JsonToken()
        data object Other : JsonToken()
    }

    private class StrictJsonPrivacyParser(private val s: String) {
        private var i: Int = 0

        fun parseTopLevelPrivacyBoolean(): Boolean? {
            skipWs()
            if (i >= s.length || s[i] != '{') return null
            i += 1
            skipWs()
            if (i < s.length && s[i] == '}') {
                i += 1
                skipWs()
                return null
            }
            var foundPrivacy = false
            var privacyValue: Boolean? = null
            while (true) {
                val key = readString() ?: return null
                skipWs()
                if (i >= s.length || s[i] != ':') return null
                i += 1
                skipWs()
                val value = readValue(depth = 1) ?: return null
                if (key == "privacyMode") {
                    // Round 3 Point 6: Duplicate "privacyMode" key counts as unreadable/damaged
                    // (covered) in both Kotlin and Swift readers.
                    if (foundPrivacy) return null
                    foundPrivacy = true
                    privacyValue = (value as? JsonToken.Bool)?.value
                }
                skipWs()
                if (i >= s.length) return null
                when (s[i]) {
                    ',' -> {
                        i += 1
                        skipWs()
                    }
                    '}' -> {
                        i += 1
                        break
                    }
                    else -> return null
                }
            }
            skipWs()
            if (i != s.length) return null
            return if (foundPrivacy) privacyValue else null
        }

        private fun skipWs() {
            while (i < s.length) {
                when (s[i]) {
                    ' ', '\t', '\n', '\r' -> i += 1
                    else -> return
                }
            }
        }

        private fun readValue(depth: Int): JsonToken? {
            if (depth > 64 || i >= s.length) return null
            return when (s[i]) {
                '{' -> readObject(depth + 1)
                '[' -> readArray(depth + 1)
                '"' -> if (readString() != null) JsonToken.Other else null
                't' -> if (consumeLiteral("true")) JsonToken.Bool(true) else null
                'f' -> if (consumeLiteral("false")) JsonToken.Bool(false) else null
                'n' -> if (consumeLiteral("null")) JsonToken.Other else null
                '-', in '0'..'9' -> if (readNumber()) JsonToken.Other else null
                else -> null
            }
        }

        private fun readObject(depth: Int): JsonToken? {
            if (depth > 64 || i >= s.length || s[i] != '{') return null
            i += 1
            skipWs()
            if (i < s.length && s[i] == '}') {
                i += 1
                return JsonToken.Other
            }
            while (true) {
                if (readString() == null) return null
                skipWs()
                if (i >= s.length || s[i] != ':') return null
                i += 1
                skipWs()
                if (readValue(depth + 1) == null) return null
                skipWs()
                if (i >= s.length) return null
                when (s[i]) {
                    ',' -> {
                        i += 1
                        skipWs()
                    }
                    '}' -> {
                        i += 1
                        return JsonToken.Other
                    }
                    else -> return null
                }
            }
        }

        private fun readArray(depth: Int): JsonToken? {
            if (depth > 64 || i >= s.length || s[i] != '[') return null
            i += 1
            skipWs()
            if (i < s.length && s[i] == ']') {
                i += 1
                return JsonToken.Other
            }
            while (true) {
                if (readValue(depth + 1) == null) return null
                skipWs()
                if (i >= s.length) return null
                when (s[i]) {
                    ',' -> {
                        i += 1
                        skipWs()
                    }
                    ']' -> {
                        i += 1
                        return JsonToken.Other
                    }
                    else -> return null
                }
            }
        }

        private fun readString(): String? {
            if (i >= s.length || s[i] != '"') return null
            i += 1
            val sb = StringBuilder()
            while (i < s.length) {
                val c = s[i]
                i += 1
                when {
                    c == '"' -> return sb.toString()
                    c < ' ' -> return null
                    c == '\\' -> {
                        if (i >= s.length) return null
                        val esc = s[i]
                        i += 1
                        when (esc) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                val code = readHex4() ?: return null
                                val ch = code.toChar()
                                if (Character.isHighSurrogate(ch)) {
                                    if (i + 6 > s.length || s[i] != '\\' || s[i + 1] != 'u') return null
                                    i += 2
                                    val low = readHex4() ?: return null
                                    val lowCh = low.toChar()
                                    if (!Character.isLowSurrogate(lowCh)) return null
                                    sb.append(ch).append(lowCh)
                                } else if (Character.isLowSurrogate(ch)) {
                                    return null
                                } else {
                                    sb.append(ch)
                                }
                            }
                            else -> return null
                        }
                    }
                    else -> sb.append(c)
                }
            }
            return null
        }

        private fun readHex4(): Int? {
            if (i + 4 > s.length) return null
            var value = 0
            for (k in 0 until 4) {
                val d = when (val c = s[i + k]) {
                    in '0'..'9' -> c - '0'
                    in 'a'..'f' -> c - 'a' + 10
                    in 'A'..'F' -> c - 'A' + 10
                    else -> return null
                }
                value = (value shl 4) or d
            }
            i += 4
            return value
        }

        private fun readNumber(): Boolean {
            if (i < s.length && s[i] == '-') i += 1
            if (i >= s.length) return false
            if (s[i] == '0') {
                i += 1
                if (i < s.length && s[i] in '0'..'9') return false
            } else if (s[i] in '1'..'9') {
                while (i < s.length && s[i] in '0'..'9') i += 1
            } else {
                return false
            }
            if (i < s.length && s[i] == '.') {
                i += 1
                if (i >= s.length || s[i] !in '0'..'9') return false
                while (i < s.length && s[i] in '0'..'9') i += 1
            }
            if (i < s.length && (s[i] == 'e' || s[i] == 'E')) {
                i += 1
                if (i < s.length && (s[i] == '+' || s[i] == '-')) i += 1
                if (i >= s.length || s[i] !in '0'..'9') return false
                while (i < s.length && s[i] in '0'..'9') i += 1
            }
            return true
        }

        private fun consumeLiteral(lit: String): Boolean {
            if (!s.startsWith(lit, i)) return false
            i += lit.length
            return true
        }
    }
}

object SettingsJsonParser {
    fun parseSettingsSnapshot(rawJson: String): EngineResult<SettingsSnapshot> = parseEnvelope(rawJson) { d ->
        val mObj = d.getJSONObject("mornings")
        val mornings = SettingsMorningsSection(
            title = mObj.getString("title"),
            wakeTitle = mObj.getString("wakeTitle"),
            wakeMinute = mObj.getInt("wakeMinute"),
            wakeValueLabel = mObj.getString("wakeValueLabel"),
            wakeNote = mObj.getString("wakeNote"),
            wakeChoices = parseOptions(mObj.optJSONArray("wakeChoices")),
            sleepNeedTitle = mObj.getString("sleepNeedTitle"),
            sleepNeedMinutes = optInt(mObj, "sleepNeedMinutes"),
            sleepNeedValueLabel = mObj.getString("sleepNeedValueLabel"),
            sleepNeedFooter = mObj.getString("sleepNeedFooter"),
            sleepNeedChoices = parseOptions(mObj.optJSONArray("sleepNeedChoices"))
        )

        val dObj = d.getJSONObject("display")
        val display = SettingsDisplaySection(
            title = dObj.getString("title"),
            unitsTitle = dObj.getString("unitsTitle"),
            effectiveUnits = dObj.getString("effectiveUnits"),
            unitsChoices = parseOptions(dObj.optJSONArray("unitsChoices")),
            lookTitle = dObj.getString("lookTitle"),
            effectiveLook = dObj.getString("effectiveLook"),
            lookNote = dObj.getString("lookNote"),
            lookChoices = parseOptions(dObj.optJSONArray("lookChoices")),
            compactTitle = dObj.getString("compactTitle"),
            compactDashboard = dObj.getBoolean("compactDashboard"),
            foldCardsTitle = dObj.getString("foldCardsTitle"),
            foldCards = dObj.getBoolean("foldCards"),
            sameOrderTitle = dObj.getString("sameOrderTitle"),
            sameOrderNote = dObj.getString("sameOrderNote"),
            sameOrderAllDay = dObj.getBoolean("sameOrderAllDay"),
            hideStressTitle = dObj.getString("hideStressTitle"),
            hideStress = dObj.getBoolean("hideStress"),
            hideCaloriesTitle = dObj.getString("hideCaloriesTitle"),
            hideCalories = dObj.getBoolean("hideCalories"),
            privacyModeTitle = dObj.getString("privacyModeTitle"),
            privacyModeNote = dObj.getString("privacyModeNote"),
            privacyMode = dObj.getBoolean("privacyMode"),
            footer = dObj.getString("footer")
        )

        val aObj = d.getJSONObject("about")
        val about = SettingsAboutSection(
            title = aObj.getString("title"),
            versionLabel = aObj.getString("versionLabel"),
            versionText = aObj.getString("versionText"),
            whatRaavuCanDoLabel = aObj.getString("whatRaavuCanDoLabel"),
            paragraphs = stringList(aObj.optJSONArray("paragraphs"))
        )

        val bObj = d.getJSONObject("backups")
        val backups = SettingsBackupsSection(
            title = bObj.getString("title"),
            hasFolder = bObj.getBoolean("hasFolder"),
            folderUri = optStr(bObj, "folderUri"),
            folderName = optStr(bObj, "folderName"),
            folderLabel = bObj.getString("folderLabel"),
            lastBackupLabel = bObj.getString("lastBackupLabel"),
            lastBackupText = bObj.getString("lastBackupText"),
            databaseBytes = bObj.getLong("databaseBytes"),
            canBackUp = bObj.getBoolean("canBackUp"),
            hasRingData = bObj.getBoolean("hasRingData"),
            configProblemCode = optStr(bObj, "configProblemCode"),
            configProblemMessage = optStr(bObj, "configProblemMessage"),
            canResetConfig = bObj.optBoolean("canResetConfig", false),
            resetConfigButtonLabel = optStr(bObj, "resetConfigButtonLabel") ?: "Start backup settings again",
            resetConfigConfirmTitle = optStr(bObj, "resetConfigConfirmTitle") ?: "Start backup settings again?",
            resetConfigConfirmMessage = optStr(bObj, "resetConfigConfirmMessage")
                ?: "Raavu will keep the unreadable backup settings file aside and let you choose a new backup folder. Copies already in any folder stay untouched.",
            resetConfigConfirmButton = optStr(bObj, "resetConfigConfirmButton") ?: "Start again",
            chooseFolderLabel = bObj.getString("chooseFolderLabel"),
            chooseAnotherLabel = bObj.getString("chooseAnotherLabel"),
            backUpNowLabel = bObj.getString("backUpNowLabel"),
            savingLabel = bObj.getString("savingLabel"),
            stopLabel = bObj.getString("stopLabel"),
            stopTitle = bObj.getString("stopTitle"),
            stopMessage = bObj.getString("stopMessage"),
            stopConfirmLabel = bObj.getString("stopConfirmLabel"),
            stopCancelLabel = bObj.getString("stopCancelLabel"),
            alertTitle = bObj.getString("alertTitle"),
            alertMessage = bObj.getString("alertMessage"),
            alertChooseLabel = bObj.getString("alertChooseLabel"),
            alertCancelLabel = bObj.getString("alertCancelLabel"),
            footer = bObj.getString("footer"),
            passwordCreateTitle = bObj.getString("passwordCreateTitle"),
            passwordCreateBody = bObj.getString("passwordCreateBody"),
            passwordCreateCorruptBody = optStr(bObj, "passwordCreateCorruptBody")
                ?: "Raavu couldn't read its saved backup key on this phone, so choose a new backup password. Nobody can recover it, and without it your new backups can't be opened on this phone or a new one. Older copies already in your backups folder stay as they are and keep their old password.",
            passwordLabel = bObj.getString("passwordLabel"),
            passwordConfirmLabel = bObj.getString("passwordConfirmLabel"),
            passwordSaveButton = bObj.getString("passwordSaveButton"),
            passwordTooShort = bObj.getString("passwordTooShort"),
            passwordMismatch = bObj.getString("passwordMismatch"),
            passwordSaveFailed = bObj.getString("passwordSaveFailed"),
            passwordReenterTitle = bObj.getString("passwordReenterTitle"),
            passwordReenterBody = bObj.getString("passwordReenterBody"),
            passwordReenterButton = bObj.getString("passwordReenterButton"),
            passwordReenterWrong = bObj.getString("passwordReenterWrong"),
            passwordUseNewButton = bObj.getString("passwordUseNewButton"),
            restoreButtonTitle = bObj.getString("restoreButtonTitle"),
            restoreWorkingLabel = bObj.getString("restoreWorkingLabel"),
            restoreConfirmTitle = bObj.getString("restoreConfirmTitle"),
            restoreConfirmMessage = bObj.getString("restoreConfirmMessage"),
            restoreConfirmChooseLabel = bObj.getString("restoreConfirmChooseLabel"),
            restoreConfirmCancelLabel = bObj.getString("restoreConfirmCancelLabel"),
            restoreUnlockReason = bObj.getString("restoreUnlockReason"),
            restoreNoScreenLockNote = bObj.getString("restoreNoScreenLockNote"),
            restoreNotConfirmed = bObj.getString("restoreNotConfirmed"),
            restorePromptUnavailable = optStr(bObj, "restorePromptUnavailable")
                ?: "Android couldn't show the screen-lock prompt just now, so nothing was changed. Try again.",
            restorePasswordTitle = bObj.getString("restorePasswordTitle"),
            restorePasswordBody = bObj.getString("restorePasswordBody"),
            restorePasswordButton = bObj.getString("restorePasswordButton"),
            restoreCopyFailed = bObj.getString("restoreCopyFailed")
        )

        val delObj = d.getJSONObject("deleteAll")
        val deleteAll = SettingsDeleteAllSection(
            title = delObj.getString("title"),
            intro = delObj.getString("intro"),
            staysHeader = delObj.getString("staysHeader"),
            stays = stringList(delObj.optJSONArray("stays")),
            buttonLabel = delObj.getString("buttonLabel"),
            confirmTitle = delObj.getString("confirmTitle"),
            confirmMessage = delObj.getString("confirmMessage"),
            confirmButtonLabel = delObj.getString("confirmButtonLabel"),
            cancelLabel = delObj.getString("cancelLabel"),
            unlockReason = delObj.getString("unlockReason"),
            noScreenLockNote = delObj.getString("noScreenLockNote"),
            workingLabel = delObj.getString("workingLabel")
        )

        val sObj = d.getJSONObject("setup")
        val setup = SetupStateInfo(
            isShown = sObj.getBoolean("isShown"),
            step = optStr(sObj, "step"),
            phase = sObj.getString("phase"),
            title = sObj.getString("title"),
            promise = sObj.getString("promise"),
            notMedical = sObj.getString("notMedical"),
            question = sObj.getString("question"),
            supported = sObj.getString("supported"),
            yesLabel = sObj.getString("yesLabel"),
            noLabel = sObj.getString("noLabel"),
            backLabel = sObj.getString("backLabel"),
            laterLabel = sObj.getString("laterLabel"),
            chooseAnotherLabel = sObj.getString("chooseAnotherLabel"),
            chooseAnotherTitle = sObj.getString("chooseAnotherTitle"),
            chooseAnotherNote = sObj.getString("chooseAnotherNote"),
            keepSavedLabel = sObj.getString("keepSavedLabel"),
            pairedFirstNote = sObj.getString("pairedFirstNote"),
            steps = stringList(sObj.optJSONArray("steps")),
            beforeTheSearch = sObj.getString("beforeTheSearch"),
            changesTitle = sObj.getString("changesTitle"),
            changes = stringList(sObj.optJSONArray("changes")),
            exactChangesLabel = sObj.getString("exactChangesLabel"),
            exactChangesLines = stringList(sObj.optJSONArray("exactChangesLines")),
            onlyYours = sObj.getString("onlyYours"),
            keepClose = sObj.getString("keepClose"),
            searchButtonLabel = optStr(sObj, "searchButtonLabel"),
            allowBluetoothTitle = sObj.getString("allowBluetoothTitle"),
            allowBluetoothHow = sObj.getString("allowBluetoothHow"),
            openSettingsLabel = sObj.getString("openSettingsLabel"),
            bluetoothRefused = sObj.getBoolean("bluetoothRefused"),
            ringSavedLabel = sObj.getString("ringSavedLabel"),
            firstSyncRunning = sObj.getBoolean("firstSyncRunning"),
            firstSyncDone = sObj.getBoolean("firstSyncDone"),
            firstSyncOffersSync = sObj.getBoolean("firstSyncOffersSync"),
            firstSyncReadInWhole = sObj.getBoolean("firstSyncReadInWhole"),
            firstSyncUnfinishedLine = sObj.getString("firstSyncUnfinishedLine"),
            firstSyncDetailsLabel = sObj.getString("firstSyncDetailsLabel"),
            firstSyncResultLines = stringList(sObj.optJSONArray("firstSyncResultLines")),
            firstSyncRunningNote = sObj.getString("firstSyncRunningNote"),
            firstSyncProblemText = optStr(sObj, "firstSyncProblemText"),
            firstSyncNeedsSettingsButton = sObj.getBoolean("firstSyncNeedsSettingsButton"),
            nextLines = mapObjects(sObj.optJSONArray("nextLines")) {
                SetupNextLine(title = it.getString("title"), detail = it.getString("detail"))
            },
            goOnLabel = sObj.getString("goOnLabel"),
            syncAgainLabel = sObj.getString("syncAgainLabel"),
            doneLabel = sObj.getString("doneLabel"),
            openWithoutRingLabel = sObj.getString("openWithoutRingLabel"),
            haveRingLabel = sObj.getString("haveRingLabel")
        )

        val eObj = d.getJSONObject("exampleMorning")
        val example = ExampleMorningInfo(
            title = eObj.getString("title"),
            label = eObj.getString("label"),
            openLabel = eObj.getString("openLabel"),
            readiness = eObj.getInt("readiness"),
            readinessBand = eObj.getString("readinessBand"),
            sleep = eObj.getInt("sleep"),
            sleepBand = eObj.getString("sleepBand"),
            activity = eObj.getInt("activity"),
            activityBand = eObj.getString("activityBand"),
            comparedWithYou = eObj.getString("comparedWithYou"),
            note = eObj.getString("note"),
            nightTitle = eObj.getString("nightTitle"),
            night = mapObjects(eObj.optJSONArray("night")) {
                ExampleMorningRow(
                    name = it.getString("name"),
                    value = it.getString("value"),
                    usual = it.getString("usual")
                )
            },
            usual = eObj.getString("usual")
        )

        val tObj = d.getJSONObject("tour")
        val tour = FeatureTourInfo(
            title = tObj.getString("title"),
            staysIn = tObj.getString("staysIn"),
            nextLabel = tObj.getString("nextLabel"),
            skipLabel = tObj.getString("skipLabel"),
            newsTitle = tObj.getString("newsTitle"),
            seeAllLabel = tObj.getString("seeAllLabel"),
            currentPage = tObj.getInt("currentPage"),
            positionLabel = tObj.getString("positionLabel"),
            pages = mapObjects(tObj.optJSONArray("pages")) { p ->
                FeatureTourPage(
                    title = p.getString("title"),
                    features = parseFeatures(p.optJSONArray("features"))
                )
            },
            unseenFeatures = parseFeatures(tObj.optJSONArray("unseenFeatures"))
        )

        val cObj = d.getJSONObject("privacyCover")
        val cover = parsePrivacyCover(cObj)

        SettingsSnapshot(
            settingsTitle = d.getString("settingsTitle"),
            settingsProblemCode = optStr(d, "settingsProblemCode"),
            settingsProblemMessage = optStr(d, "settingsProblemMessage"),
            canSaveSettings = d.getBoolean("canSaveSettings"),
            privacyMode = d.getBoolean("privacyMode"),
            compactDashboard = d.getBoolean("compactDashboard"),
            foldCards = d.getBoolean("foldCards"),
            sameOrderAllDay = d.getBoolean("sameOrderAllDay"),
            hideStress = d.getBoolean("hideStress"),
            hideCalories = d.getBoolean("hideCalories"),
            effectiveUnits = d.getString("effectiveUnits"),
            effectiveLook = d.getString("effectiveLook"),
            wakeMinute = d.getInt("wakeMinute"),
            ownSleepNeedMinutes = optInt(d, "ownSleepNeedMinutes"),
            tourSeen = d.getBoolean("tourSeen"),
            mornings = mornings,
            display = display,
            backups = backups,
            deleteAll = deleteAll,
            about = about,
            setup = setup,
            exampleMorning = example,
            tour = tour,
            privacyCover = cover
        )
    }

    fun parseSleepTimeChoices(rawJson: String): EngineResult<SleepTimeChoicesInfo> =
        parseEnvelope(rawJson, ::parseSleepTimeChoicesObject)

    fun parseSleepTimeCorrectionResult(rawJson: String): EngineResult<SleepTimeCorrectionResult> =
        parseEnvelope(rawJson) { d ->
            SleepTimeCorrectionResult(
                saved = d.getBoolean("saved"),
                errorMessage = optStr(d, "errorMessage"),
                refreshedChoices = optObj(d, "refreshedChoices")?.let(::parseSleepTimeChoicesObject)
            )
        }

    fun parseBackupFolderCheck(rawJson: String): EngineResult<BackupFolderCheckResult> =
        parseEnvelope(rawJson) { d ->
            BackupFolderCheckResult(
                accepted = d.getBoolean("accepted"),
                folderName = optStr(d, "folderName"),
                problemCode = optStr(d, "problemCode"),
                problemMessage = optStr(d, "problemMessage"),
                readyForBackup = d.getBoolean("readyForBackup"),
                hasRingData = d.getBoolean("hasRingData")
            )
        }

    fun parseBackupStop(rawJson: String): EngineResult<BackupStopResult> =
        parseEnvelope(rawJson) { d ->
            BackupStopResult(
                stopped = d.getBoolean("stopped"),
                message = optStr(d, "message")
            )
        }

    fun parseBackupRun(rawJson: String): EngineResult<BackupRunResult> =
        parseEnvelope(rawJson) { d ->
            BackupRunResult(
                saved = d.getBoolean("saved"),
                skippedUnchanged = d.getBoolean("skippedUnchanged"),
                replacedOwnCopy = d.getBoolean("replacedOwnCopy"),
                setAsideName = optStr(d, "setAsideName"),
                statusMessage = optStr(d, "statusMessage"),
                lastBackupText = d.getString("lastBackupText"),
                problemCode = optStr(d, "problemCode"),
                problemMessage = optStr(d, "problemMessage")
            )
        }

    fun parseBackupInspection(rawJson: String): EngineResult<BackupInspectionResult> =
        parseEnvelope(rawJson) { d ->
            BackupInspectionResult(
                status = d.getString("status"),
                saltBase64 = optStr(d, "saltBase64"),
                rounds = optInt(d, "rounds"),
                keyIdHex = optStr(d, "keyIdHex"),
                message = optStr(d, "message")
            )
        }

    fun parseRestoreResult(rawJson: String): EngineResult<RestoreResult> =
        parseEnvelope(rawJson) { d ->
            RestoreResult(
                restored = d.getBoolean("restored"),
                alreadyImported = d.getBoolean("alreadyImported"),
                wrongPassword = d.getBoolean("wrongPassword"),
                rowsAdded = d.getInt("rowsAdded"),
                title = d.getString("title"),
                lines = stringList(d.optJSONArray("lines")),
                errorCode = optStr(d, "errorCode")
            )
        }

    fun parseDeleteAllStatus(rawJson: String): EngineResult<DeleteAllStatusInfo> =
        parseEnvelope(rawJson) { d ->
            DeleteAllStatusInfo(
                state = d.getString("state"),
                blocksWork = d.getBoolean("blocksWork"),
                hidesApp = d.getBoolean("hidesApp"),
                title = d.getString("title"),
                body = d.getString("body"),
                message = optStr(d, "message"),
                tryAgainLabel = d.getString("tryAgainLabel"),
                closeLabel = optStr(d, "closeLabel") ?: "Close Raavu",
                leftParts = stringList(d.optJSONArray("leftParts"))
            )
        }

    internal fun parsePrivacyCover(o: JSONObject) = PrivacyCoverInfo(
        title = o.getString("title"),
        detail = o.getString("detail"),
        symbol = o.getString("symbol")
    )

    private fun parseSleepTimeChoicesObject(d: JSONObject) = SleepTimeChoicesInfo(
        dayIso = d.getString("dayIso"),
        available = d.getBoolean("available"),
        sheetTitle = d.getString("sheetTitle"),
        fellAsleepLabel = d.getString("fellAsleepLabel"),
        wokeUpLabel = d.getString("wokeUpLabel"),
        useRingsLabel = d.getString("useRingsLabel"),
        notNowMessage = d.getString("notNowMessage"),
        notSavedMessage = d.getString("notSavedMessage"),
        nothingToChooseMessage = d.getString("nothingToChooseMessage"),
        tooShortMessage = d.getString("tooShortMessage"),
        shortNightMessage = d.getString("shortNightMessage"),
        defaultFooterMessage = d.getString("defaultFooterMessage"),
        earlierLost = d.getBoolean("earlierLost"),
        earlierLostMessage = d.getString("earlierLostMessage"),
        corrected = d.getBoolean("corrected"),
        currentStartIso = optStr(d, "currentStartIso"),
        currentEndIso = optStr(d, "currentEndIso"),
        starts = mapObjects(d.optJSONArray("starts")) {
            SleepTimeOption(iso = it.getString("iso"), label = it.getString("label"))
        },
        ends = mapObjects(d.optJSONArray("ends")) {
            SleepTimeOption(iso = it.getString("iso"), label = it.getString("label"))
        },
        fitsMatrix = parseBoolMatrix(d.optJSONArray("fitsMatrix")),
        shortMatrix = parseBoolMatrix(d.optJSONArray("shortMatrix"))
    )

    private fun parseOptions(arr: JSONArray?): List<SettingsOption> = mapObjects(arr) {
        SettingsOption(value = it.getString("value"), label = it.getString("label"))
    }

    private fun parseFeatures(arr: JSONArray?): List<FeatureItem> = mapObjects(arr) {
        FeatureItem(
            id = it.getString("id"),
            title = it.getString("title"),
            line = it.getString("line"),
            place = it.getString("place"),
            symbol = it.getString("symbol")
        )
    }

    private fun parseBoolMatrix(arr: JSONArray?): List<List<Boolean>> {
        if (arr == null) return emptyList()
        val rows = ArrayList<List<Boolean>>(arr.length())
        for (i in 0 until arr.length()) {
            val rowArr = arr.getJSONArray(i)
            val row = ArrayList<Boolean>(rowArr.length())
            for (j in 0 until rowArr.length()) {
                row.add(rowArr.getBoolean(j))
            }
            rows.add(row)
        }
        return rows
    }

    private fun optObj(o: JSONObject, key: String): JSONObject? =
        if (!o.has(key) || o.isNull(key)) null else o.optJSONObject(key)

    private fun optStr(o: JSONObject, key: String): String? =
        if (!o.has(key) || o.isNull(key)) null else o.getString(key)

    private fun optInt(o: JSONObject, key: String): Int? =
        if (!o.has(key) || o.isNull(key)) null else o.getInt(key)

    private fun stringList(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val out = ArrayList<String>(arr.length())
        for (i in 0 until arr.length()) out.add(arr.getString(i))
        return out
    }

    private inline fun <T> mapObjects(arr: JSONArray?, mapper: (JSONObject) -> T): List<T> {
        if (arr == null) return emptyList()
        val out = ArrayList<T>(arr.length())
        for (i in 0 until arr.length()) out.add(mapper(arr.getJSONObject(i)))
        return out
    }

    private inline fun <T> parseEnvelope(
        rawJson: String,
        parseData: (JSONObject) -> T
    ): EngineResult<T> {
        if (rawJson.isBlank()) {
            return EngineResult.Failure(EngineError("empty_response", "Engine returned an empty response."))
        }
        return try {
            val root = JSONObject(rawJson)
            if (root.optBoolean("ok", false)) {
                val data = root.optJSONObject("data")
                    ?: return EngineResult.Failure(
                        EngineError("missing_data", "Engine response succeeded without a data object.")
                    )
                EngineResult.Success(parseData(data))
            } else {
                val err = root.optJSONObject("error")
                val code = err?.optString("code", "engine_error")?.ifBlank { "engine_error" } ?: "engine_error"
                val message = err?.optString("message", "Engine returned an error.")
                    ?.ifBlank { "Engine returned an error." }
                    ?: "Engine returned an error."
                EngineResult.Failure(EngineError(code, message))
            }
        } catch (e: JSONException) {
            EngineResult.Failure(EngineError("invalid_json", e.message ?: "Could not parse engine JSON."))
        }
    }
}
