package local.example.raavu.engine

import java.util.Locale
import java.util.TimeZone

/**
 * Debug-only controllable clock, timezone, and launch overrides for emulator tests and screenshot
 * capture. Completely excluded from Release builds via `src/debug/` (Release uses a no-op stub).
 */
object TodayTestOverrides {
    @Volatile
    var autoSampleEnabled: Boolean = false

    @Volatile
    var installedBuildOverride: String? = null

    @Volatile
    var clockUnixSecondsProvider: (() -> Long)? = null

    @Volatile
    var timeZoneIdOverride: String? = null

    @Volatile
    var localeIdOverride: String? = null

    @Volatile
    var use24HourClockOverride: Boolean? = null

    @Volatile
    var useImperialUnitsOverride: Boolean? = null

    @Volatile
    var alwaysOpenCards: Boolean = false

    @Volatile
    var forceDarkTheme: Boolean? = null

    @Volatile
    var dbPathOverride: String? = null

    @Volatile
    var initialDayOverride: String? = null

    @Volatile
    var loadDelayMs: Long = 0L

    @Volatile
    var settingsWriteDelayMs: Long = 0L

    @Volatile
    var sleepTimesWriteDelayMs: Long = 0L

    @Volatile
    var backupDelayMs: Long = 0L

    @Volatile
    var restoreDelayMs: Long = 0L

    @Volatile
    var failTempDirOnce: Boolean = false

    @Volatile
    var failTodayPageOnce: Boolean = false

    @Volatile
    var onStartupBeforeUiCallback: (() -> Unit)? = null

    @Volatile
    var onBeforeRestoreStateCallback: (() -> Unit)? = null

    @Volatile
    var deviceSecureOverride: Boolean? = null

    @Volatile
    var deviceLockPromptOverride: ((title: String, subtitle: String) -> Boolean)? = null

    @Volatile
    var deviceLockOutcomeOverride: ((title: String, subtitle: String) -> Int)? = null

    @Volatile
    var allowLocalBackupFileUris: Boolean = false

    @Volatile
    var pickedBackupFolderUriOverride: (() -> android.net.Uri?)? = null

    @Volatile
    var pickedRestoreFileUriOverride: (() -> android.net.Uri?)? = null

    @Volatile
    var closeAppOverride: (() -> Unit)? = null

    fun consumeFailTempDirOnce(): Boolean {
        if (!failTempDirOnce) return false
        failTempDirOnce = false
        return true
    }

    fun consumeFailTodayPageOnce(): Boolean {
        if (!failTodayPageOnce) return false
        failTodayPageOnce = false
        return true
    }

    fun overrideUnixSecondsOrNull(): Long? = clockUnixSecondsProvider?.invoke()

    fun currentUnixSeconds(): Long =
        clockUnixSecondsProvider?.invoke() ?: (System.currentTimeMillis() / 1000L)

    fun currentTimeZoneId(): String =
        timeZoneIdOverride ?: TimeZone.getDefault().id

    fun currentLocaleId(): String =
        localeIdOverride?.let(EnglishRegionLocale::tagForLanguageTag)
            ?: EnglishRegionLocale.tagFor(Locale.getDefault())

    fun reset() {
        autoSampleEnabled = false
        installedBuildOverride = null
        clockUnixSecondsProvider = null
        timeZoneIdOverride = null
        localeIdOverride = null
        use24HourClockOverride = null
        useImperialUnitsOverride = null
        alwaysOpenCards = false
        forceDarkTheme = null
        dbPathOverride = null
        initialDayOverride = null
        loadDelayMs = 0L
        settingsWriteDelayMs = 0L
        sleepTimesWriteDelayMs = 0L
        backupDelayMs = 0L
        restoreDelayMs = 0L
        failTempDirOnce = false
        failTodayPageOnce = false
        onStartupBeforeUiCallback = null
        onBeforeRestoreStateCallback = null
        deviceSecureOverride = null
        deviceLockPromptOverride = null
        deviceLockOutcomeOverride = null
        allowLocalBackupFileUris = false
        pickedBackupFolderUriOverride = null
        pickedRestoreFileUriOverride = null
        closeAppOverride = null
    }
}
