package local.example.raavu.engine

import android.os.Handler
import android.os.Looper
import android.system.ErrnoException
import android.system.Os
import local.example.raavu.backup.BackupFolderCallbacks
import local.example.raavu.backup.BackupSealerCallbacks
import local.example.raavu.backup.DeleteAllCallbacks
import local.example.raavu.ble.RadioBridgeHost
import java.io.File
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Normalizes a device or test locale to English with the phone's region only (`en-US`, `en-GB`,
 * `en-DE`, `en-EG`, or plain `en` without a region), dropping non-English languages, scripts, and
 * Unicode extensions (such as `-u-nu-arab`) so this English-only app never mixes foreign
 * weekday/month names or non-ASCII digits into English sentences.
 */
object EnglishRegionLocale {
    fun tagFor(locale: Locale): String = tagFromRegion(locale.country)

    fun tagForLanguageTag(rawTag: String): String {
        val trimmed = rawTag.trim()
        if (trimmed.isEmpty()) return "en"
        val beforeAt = trimmed.substringBefore('@')
        val locale = Locale.forLanguageTag(beforeAt.replace('_', '-'))
        return tagFromRegion(locale.country)
    }

    private fun tagFromRegion(region: String?): String {
        val clean = region?.trim()?.uppercase(Locale.US) ?: ""
        val isAlpha2 = clean.length == 2 && clean.all { it in 'A'..'Z' }
        val isUnM49 = clean.length == 3 && clean.all { it in '0'..'9' }
        return if (isAlpha2 || isUnM49) "en-$clean" else "en"
    }
}

/**
 * Low-level JNI declarations bound to `libRaavuEngineJNI.so` (`android/engine/Sources/RaavuEngineJNI`).
 * Package name (`local.example.raavu.engine`) is tied to `namespace` in `build.gradle.kts` so
 * overriding `applicationId` locally never breaks JNI symbol lookup.
 */
object NativeEngine {
    @Volatile
    private var loaded: Boolean = false

    @Volatile
    private var loadError: String? = null

    /**
     * Loads `libRaavuEngineJNI.so` on Android's main UI thread (`Looper.getMainLooper()`) when
     * available. Swift 6.4's `libdispatch` records `_dispatch_main_q`'s owner thread inside its
     * shared-library constructor (`libdispatch_init`), so loading on the main thread guarantees
     * `MainActor` / `_dispatch_main_q` is always owned by Android's main `ALooper` thread even
     * when the first native call originates from a background worker or instrumentation thread.
     */
    private fun loadNativeLibraryOnMainThread() {
        val mainLooper = try {
            Looper.getMainLooper()
        } catch (_: Throwable) {
            null
        }
        if (mainLooper == null || Looper.myLooper() == mainLooper) {
            System.loadLibrary("RaavuEngineJNI")
            return
        }
        val latch = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>(null)
        val posted = Handler(mainLooper).post {
            try {
                System.loadLibrary("RaavuEngineJNI")
            } catch (t: Throwable) {
                failure.set(t)
            } finally {
                latch.countDown()
            }
        }
        if (!posted) {
            System.loadLibrary("RaavuEngineJNI")
            return
        }
        try {
            if (!latch.await(15, TimeUnit.SECONDS)) {
                throw UnsatisfiedLinkError("Timed out loading libRaavuEngineJNI.so on Android main thread.")
            }
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            throw UnsatisfiedLinkError("Interrupted while loading libRaavuEngineJNI.so.")
        }
        failure.get()?.let { throw it }
    }

    @Synchronized
    fun ensureLoaded(): EngineError? {
        if (loaded) return null
        loadError?.let { return EngineError("native_load_failed", it) }
        return try {
            loadNativeLibraryOnMainThread()
            loaded = true
            null
        } catch (t: UnsatisfiedLinkError) {
            val msg = t.message ?: "Failed to load libRaavuEngineJNI.so."
            loadError = msg
            EngineError("native_load_failed", msg)
        }
    }

    /**
     * Points `TMPDIR` at the app's own cache directory so Foundation's
     * `FileManager.default.temporaryDirectory` resolves to a writable path on Android.
     * Returns `null` on success or an [EngineError] if the directory is invalid or `setenv` fails.
     */
    @Synchronized
    fun configureTempDirectory(cacheDir: File, overwrite: Boolean = false): EngineError? {
        val path = cacheDir.absolutePath
        if (path.isBlank() || path.indexOf('\u0000') >= 0) {
            return EngineError("temp_dir_failed", "Cache directory path is invalid.")
        }
        if (!cacheDir.isDirectory) {
            return EngineError("temp_dir_failed", "Cache directory does not exist.")
        }
        if (!overwrite && Os.getenv("TMPDIR") == path) {
            return null
        }
        return try {
            Os.setenv("TMPDIR", path, overwrite)
            val actual = Os.getenv("TMPDIR")
            if (actual != path) {
                EngineError(
                    "temp_dir_failed",
                    "TMPDIR remained set to a different path instead of the cache directory."
                )
            } else {
                null
            }
        } catch (e: ErrnoException) {
            EngineError("temp_dir_failed", e.message ?: "Failed to set TMPDIR.")
        }
    }

    const val HELD_NEED_UNHELD = -1
    const val HELD_NEED_NONE = -2
    const val LOGGING_PREF_UNCHANGED = -1

    // Exact 30 Release JNI exports matching ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.
    external fun nativeEngineInfo(): String?
    external fun nativeDayScores(dbPath: String, dayIso: String, timeZoneId: String): String?
    external fun nativeTodayPage(
        storageDir: String,
        dbPath: String,
        dayIso: String,
        timeZoneId: String,
        nowUnixSeconds: Long,
        momentNowUnixSeconds: Long,
        heldNeedMinutes: Int,
        use24HourClock: Boolean,
        useImperialUnits: Boolean,
        alwaysOpen: Boolean,
        localeId: String,
        isSampleData: Boolean,
        installedBuild: String
    ): String?
    external fun nativeToggleCardFold(storageDir: String, cardKey: String): String?
    external fun nativeTrendsPage(
        storageDir: String,
        dbPath: String,
        rangeDays: Int,
        timeZoneId: String,
        nowUnixSeconds: Long,
        use24HourClock: Boolean,
        useImperialUnits: Boolean,
        localeId: String,
        isSampleData: Boolean
    ): String?
    external fun nativeMarkWeekSeen(storageDir: String, weekEnd: String): String?
    external fun nativeRingBattery(
        storageDir: String,
        dbPath: String,
        timeZoneId: String,
        nowUnixSeconds: Long,
        use24HourClock: Boolean,
        localeId: String
    ): String?
    external fun nativeSettingsSnapshot(
        storageDir: String,
        appVersion: String,
        buildNumber: String,
        use24HourClock: Boolean,
        phoneUseImperial: Boolean,
        localeId: String,
        timeZoneId: String
    ): String?
    external fun nativeUpdateSettings(storageDir: String, patchJson: String): String?
    external fun nativeSleepTimeChoices(
        storageDir: String,
        dbPath: String,
        dayIso: String,
        use24HourClock: Boolean
    ): String?
    external fun nativeCorrectSleepTimes(
        storageDir: String,
        dbPath: String,
        dayIso: String,
        startIso: String,
        endIso: String,
        resetToRing: Boolean,
        use24HourClock: Boolean
    ): String?
    external fun nativeSetLoggingPreferences(
        hrIntervalMinutes: Int,
        spo2State: Int,
        stressState: Int
    ): String?
    external fun nativeTurnOnLogging(timeZoneId: String): String?
    external fun nativeConfigureSync(
        storageDir: String,
        dbPath: String,
        timeZoneId: String,
        use24HourClock: Boolean,
        localeId: String,
        radioHost: RadioBridgeHost
    ): String?
    external fun nativeSyncStatus(
        timeZoneId: String,
        use24HourClock: Boolean,
        localeId: String
    ): String?
    external fun nativeStartSearch(timeZoneId: String): String?
    external fun nativeChooseRing(peripheralId: String, confirmed: Boolean, timeZoneId: String): String?
    external fun nativeCancelChoosing(): String?
    external fun nativeStartSync(timeZoneId: String): String?
    external fun nativeCancelSync(): String?
    external fun nativeForgetRing(timeZoneId: String): String?
    external fun nativeOnRadioEvent(eventJson: String): Boolean
    external fun nativeOnRadioPacket(
        connGen: Long,
        channel: Int,
        bytes: ByteArray,
        receivedAtUnixMs: Long,
        utcOffsetSeconds: Int
    ): Boolean
    external fun nativeCheckBackupFolder(
        storageDir: String,
        dbPath: String,
        folderUri: String,
        folderName: String,
        timeZoneId: String,
        folderHost: BackupFolderCallbacks
    ): String?
    external fun nativeStopBackups(storageDir: String): String?
    external fun nativeRunBackup(
        storageDir: String,
        dbPath: String,
        folderUri: String,
        timeZoneId: String,
        use24HourClock: Boolean,
        localeId: String,
        keyBytes: ByteArray,
        saltBytes: ByteArray,
        rounds: Int,
        folderHost: BackupFolderCallbacks,
        sealerHost: BackupSealerCallbacks
    ): String?
    external fun nativeInspectBackupFile(path: String): String?
    external fun nativeRestoreBackup(
        storageDir: String,
        dbPath: String,
        sourcePath: String,
        timeZoneId: String,
        keyBytes: ByteArray?,
        sealerHost: BackupSealerCallbacks?
    ): String?
    external fun nativeDeleteAllStatus(storageDir: String, dbPath: String, cacheDir: String): String?
    external fun nativeDeleteAllAction(
        storageDir: String,
        dbPath: String,
        cacheDir: String,
        action: String,
        callbacksHost: DeleteAllCallbacks
    ): String?
}

/**
 * Safe typed client around [NativeEngine]. Errors return as [EngineResult.Failure] values
 * rather than throwing across the JNI boundary.
 */
class NativeEngineClient {
    fun engineInfo(): EngineResult<EngineInfo> = callNative(
        invoke = { NativeEngine.nativeEngineInfo() },
        parse = EngineJsonParser::parseEngineInfo
    )

    fun dayScores(
        dbPath: String,
        dayIso: String,
        timeZoneId: String = TimeZone.getDefault().id
    ): EngineResult<DayScores> = callNative(
        invoke = { NativeEngine.nativeDayScores(dbPath, dayIso, timeZoneId) },
        parse = EngineJsonParser::parseDayScores
    )

    fun todayPage(
        storageDir: String,
        dbPath: String,
        dayIso: String,
        timeZoneId: String = TimeZone.getDefault().id,
        nowUnixSeconds: Long = System.currentTimeMillis() / 1000L,
        momentNowUnixSeconds: Long = nowUnixSeconds,
        heldNeedMinutes: Int? = null,
        holdEmptyNeed: Boolean = false,
        use24HourClock: Boolean = true,
        useImperialUnits: Boolean = false,
        alwaysOpen: Boolean = false,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault()),
        isSampleData: Boolean = false,
        installedBuild: String = ""
    ): EngineResult<TodayPageSnapshot> = callNative(
        invoke = {
            val encodedNeed = heldNeedMinutes
                ?: if (holdEmptyNeed) NativeEngine.HELD_NEED_NONE else NativeEngine.HELD_NEED_UNHELD
            NativeEngine.nativeTodayPage(
                storageDir,
                dbPath,
                dayIso,
                timeZoneId,
                nowUnixSeconds,
                momentNowUnixSeconds,
                encodedNeed,
                use24HourClock,
                useImperialUnits,
                alwaysOpen,
                localeId,
                isSampleData,
                installedBuild
            )
        },
        parse = TodayJsonParser::parseTodayPage
    )

    fun toggleCardFold(
        storageDir: String,
        cardKey: String
    ): EngineResult<CardFoldResult> = callNative(
        invoke = { NativeEngine.nativeToggleCardFold(storageDir, cardKey) },
        parse = TodayJsonParser::parseCardFold
    )

    fun trendsPage(
        storageDir: String,
        dbPath: String,
        rangeDays: Int,
        timeZoneId: String = TimeZone.getDefault().id,
        nowUnixSeconds: Long = System.currentTimeMillis() / 1000L,
        use24HourClock: Boolean = true,
        useImperialUnits: Boolean = false,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault()),
        isSampleData: Boolean = false
    ): EngineResult<TrendsPageSnapshot> = callNative(
        invoke = {
            NativeEngine.nativeTrendsPage(
                storageDir,
                dbPath,
                rangeDays,
                timeZoneId,
                nowUnixSeconds,
                use24HourClock,
                useImperialUnits,
                localeId,
                isSampleData
            )
        },
        parse = TrendsJsonParser::parseTrendsPage
    )

    fun markWeekSeen(
        storageDir: String,
        weekEnd: String
    ): EngineResult<MarkWeekSeenResult> = callNative(
        invoke = { NativeEngine.nativeMarkWeekSeen(storageDir, weekEnd) },
        parse = TrendsJsonParser::parseMarkWeekSeen
    )

    fun ringBattery(
        storageDir: String,
        dbPath: String,
        timeZoneId: String = TimeZone.getDefault().id,
        nowUnixSeconds: Long = System.currentTimeMillis() / 1000L,
        use24HourClock: Boolean = true,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault())
    ): EngineResult<RingBatteryInfo> = callNative(
        invoke = {
            NativeEngine.nativeRingBattery(
                storageDir,
                dbPath,
                timeZoneId,
                nowUnixSeconds,
                use24HourClock,
                localeId
            )
        },
        parse = EngineJsonParser::parseRingBatteryEnvelope
    )

    fun settingsSnapshot(
        storageDir: String,
        appVersion: String,
        buildNumber: String,
        use24HourClock: Boolean = true,
        phoneUseImperial: Boolean = false,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault()),
        timeZoneId: String = TimeZone.getDefault().id
    ): EngineResult<SettingsSnapshot> = callNative(
        invoke = {
            NativeEngine.nativeSettingsSnapshot(
                storageDir,
                appVersion,
                buildNumber,
                use24HourClock,
                phoneUseImperial,
                localeId,
                timeZoneId
            )
        },
        parse = SettingsJsonParser::parseSettingsSnapshot
    )

    fun checkBackupFolder(
        storageDir: String,
        dbPath: String,
        folderUri: String,
        folderName: String,
        timeZoneId: String = TimeZone.getDefault().id,
        folderHost: BackupFolderCallbacks
    ): EngineResult<BackupFolderCheckResult> = callNative(
        invoke = {
            NativeEngine.nativeCheckBackupFolder(
                storageDir, dbPath, folderUri, folderName, timeZoneId, folderHost
            )
        },
        parse = SettingsJsonParser::parseBackupFolderCheck
    )

    fun stopBackups(storageDir: String): EngineResult<BackupStopResult> = callNative(
        invoke = { NativeEngine.nativeStopBackups(storageDir) },
        parse = SettingsJsonParser::parseBackupStop
    )

    fun runBackup(
        storageDir: String,
        dbPath: String,
        folderUri: String,
        timeZoneId: String = TimeZone.getDefault().id,
        use24HourClock: Boolean = true,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault()),
        keyBytes: ByteArray,
        saltBytes: ByteArray,
        rounds: Int,
        folderHost: BackupFolderCallbacks,
        sealerHost: BackupSealerCallbacks
    ): EngineResult<BackupRunResult> = callNative(
        invoke = {
            NativeEngine.nativeRunBackup(
                storageDir, dbPath, folderUri, timeZoneId, use24HourClock, localeId,
                keyBytes, saltBytes, rounds, folderHost, sealerHost
            )
        },
        parse = SettingsJsonParser::parseBackupRun
    )

    fun inspectBackupFile(path: String): EngineResult<BackupInspectionResult> = callNative(
        invoke = { NativeEngine.nativeInspectBackupFile(path) },
        parse = SettingsJsonParser::parseBackupInspection
    )

    fun restoreBackup(
        storageDir: String,
        dbPath: String,
        sourcePath: String,
        timeZoneId: String = TimeZone.getDefault().id,
        keyBytes: ByteArray?,
        sealerHost: BackupSealerCallbacks?
    ): EngineResult<RestoreResult> = callNative(
        invoke = {
            NativeEngine.nativeRestoreBackup(
                storageDir, dbPath, sourcePath, timeZoneId, keyBytes, sealerHost
            )
        },
        parse = SettingsJsonParser::parseRestoreResult
    )

    fun deleteAllStatus(
        storageDir: String,
        dbPath: String,
        cacheDir: String = ""
    ): EngineResult<DeleteAllStatusInfo> = callNative(
        invoke = { NativeEngine.nativeDeleteAllStatus(storageDir, dbPath, cacheDir) },
        parse = SettingsJsonParser::parseDeleteAllStatus
    )

    fun deleteAllAction(
        storageDir: String,
        dbPath: String,
        cacheDir: String,
        action: String,
        callbacks: DeleteAllCallbacks
    ): EngineResult<DeleteAllStatusInfo> = callNative(
        invoke = {
            NativeEngine.nativeDeleteAllAction(storageDir, dbPath, cacheDir, action, callbacks)
        },
        parse = SettingsJsonParser::parseDeleteAllStatus
    )

    fun updateSettings(
        storageDir: String,
        patchJson: String
    ): EngineResult<SettingsSnapshot> = callNative(
        invoke = { NativeEngine.nativeUpdateSettings(storageDir, patchJson) },
        parse = SettingsJsonParser::parseSettingsSnapshot
    )

    fun sleepTimeChoices(
        storageDir: String,
        dbPath: String,
        dayIso: String,
        use24HourClock: Boolean = true
    ): EngineResult<SleepTimeChoicesInfo> = callNative(
        invoke = { NativeEngine.nativeSleepTimeChoices(storageDir, dbPath, dayIso, use24HourClock) },
        parse = SettingsJsonParser::parseSleepTimeChoices
    )

    fun correctSleepTimes(
        storageDir: String,
        dbPath: String,
        dayIso: String,
        startIso: String?,
        endIso: String?,
        resetToRing: Boolean,
        use24HourClock: Boolean = true
    ): EngineResult<SleepTimeCorrectionResult> = callNative(
        invoke = {
            NativeEngine.nativeCorrectSleepTimes(
                storageDir,
                dbPath,
                dayIso,
                startIso ?: "",
                endIso ?: "",
                resetToRing,
                use24HourClock
            )
        },
        parse = SettingsJsonParser::parseSleepTimeCorrectionResult
    )

    fun setLoggingPreferences(
        hrIntervalMinutes: Int? = null,
        spo2Enabled: Boolean? = null,
        stressEnabled: Boolean? = null
    ): EngineResult<SyncStatus> = callNative(
        invoke = {
            val hrArg = hrIntervalMinutes ?: NativeEngine.LOGGING_PREF_UNCHANGED
            val spo2Arg = when (spo2Enabled) {
                null -> NativeEngine.LOGGING_PREF_UNCHANGED
                false -> 0
                true -> 1
            }
            val stressArg = when (stressEnabled) {
                null -> NativeEngine.LOGGING_PREF_UNCHANGED
                false -> 0
                true -> 1
            }
            NativeEngine.nativeSetLoggingPreferences(hrArg, spo2Arg, stressArg)
        },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun turnOnLogging(timeZoneId: String = TimeZone.getDefault().id): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeTurnOnLogging(timeZoneId) },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun configureSync(
        storageDir: String,
        dbPath: String,
        radioHost: RadioBridgeHost,
        timeZoneId: String = TimeZone.getDefault().id,
        use24HourClock: Boolean = false,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault())
    ): EngineResult<SyncStatus> = callNative(
        invoke = {
            NativeEngine.nativeConfigureSync(
                storageDir,
                dbPath,
                timeZoneId,
                use24HourClock,
                localeId,
                radioHost
            )
        },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun syncStatus(
        timeZoneId: String = TimeZone.getDefault().id,
        use24HourClock: Boolean = false,
        localeId: String = EnglishRegionLocale.tagFor(Locale.getDefault())
    ): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeSyncStatus(timeZoneId, use24HourClock, localeId) },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun startSearch(timeZoneId: String = TimeZone.getDefault().id): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeStartSearch(timeZoneId) },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun chooseRing(
        peripheralId: String,
        confirmed: Boolean,
        timeZoneId: String = TimeZone.getDefault().id
    ): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeChooseRing(peripheralId, confirmed, timeZoneId) },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun cancelChoosing(): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeCancelChoosing() },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun startSync(timeZoneId: String = TimeZone.getDefault().id): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeStartSync(timeZoneId) },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun cancelSync(): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeCancelSync() },
        parse = EngineJsonParser::parseSyncStatus
    )

    fun forgetRing(timeZoneId: String = TimeZone.getDefault().id): EngineResult<SyncStatus> = callNative(
        invoke = { NativeEngine.nativeForgetRing(timeZoneId) },
        parse = EngineJsonParser::parseSyncStatus
    )

    internal inline fun <T> callNative(
        invoke: () -> String?,
        parse: (String) -> EngineResult<T>
    ): EngineResult<T> {
        NativeEngine.ensureLoaded()?.let { return EngineResult.Failure(it) }
        val raw = try {
            invoke()
        } catch (t: Throwable) {
            return EngineResult.Failure(
                EngineError("jni_call_failed", t.message ?: "Native bridge call failed.")
            )
        }
        if (raw == null) {
            return EngineResult.Failure(
                EngineError("null_response", "Native bridge returned null.")
            )
        }
        return parse(raw)
    }
}
