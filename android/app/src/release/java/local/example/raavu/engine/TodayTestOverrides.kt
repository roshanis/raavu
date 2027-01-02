package local.example.raavu.engine

import java.util.Locale
import java.util.TimeZone

/**
 * Release no-op stub: Release builds always use the live device clock, live time zone, real
 * `ring.db`, and zero sample data or test overrides.
 */
object TodayTestOverrides {
    const val autoSampleEnabled: Boolean = false
    val installedBuildOverride: String? = null
    val use24HourClockOverride: Boolean? = null
    val useImperialUnitsOverride: Boolean? = null
    const val alwaysOpenCards: Boolean = false
    val forceDarkTheme: Boolean? = null
    val dbPathOverride: String? = null
    val initialDayOverride: String? = null
    const val loadDelayMs: Long = 0L
    const val settingsWriteDelayMs: Long = 0L
    const val sleepTimesWriteDelayMs: Long = 0L
    const val backupDelayMs: Long = 0L
    const val restoreDelayMs: Long = 0L
    val onStartupBeforeUiCallback: (() -> Unit)? = null
    val onBeforeRestoreStateCallback: (() -> Unit)? = null
    val deviceSecureOverride: Boolean? = null
    val deviceLockPromptOverride: ((title: String, subtitle: String) -> Boolean)? = null
    val deviceLockOutcomeOverride: ((title: String, subtitle: String) -> Int)? = null
    const val allowLocalBackupFileUris: Boolean = false
    val pickedBackupFolderUriOverride: (() -> android.net.Uri?)? = null
    val pickedRestoreFileUriOverride: (() -> android.net.Uri?)? = null
    val closeAppOverride: (() -> Unit)? = null

    fun consumeFailTempDirOnce(): Boolean = false

    fun consumeFailTodayPageOnce(): Boolean = false

    fun overrideUnixSecondsOrNull(): Long? = null

    fun currentUnixSeconds(): Long = System.currentTimeMillis() / 1000L

    fun currentTimeZoneId(): String = TimeZone.getDefault().id

    fun currentLocaleId(): String = EnglishRegionLocale.tagFor(Locale.getDefault())
}
