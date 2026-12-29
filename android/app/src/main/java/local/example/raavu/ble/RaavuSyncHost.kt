package local.example.raavu.ble

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.text.format.DateFormat
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineJsonParser
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SyncModeSupport
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayTestOverrides
import java.io.File
import java.util.TimeZone
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Process-level owner of Android BLE radio, Bluetooth system broadcast receivers, and Swift sync
 * controller wiring.
 *
 * Lives beyond any single [android.app.Activity] instance so an active sync continues while
 * Android allows the app process to run when the user leaves the screen (no foreground service in
 * Part 2). Activities attach listeners in `onStart()` and detach in `onStop()` without cancelling
 * an in-flight sync.
 *
 * Never logs ring names, ring addresses, or health readings.
 */
object RaavuSyncHost {
    private val initLock = Any()
    private val statusLock = Any()
    private val listeners = CopyOnWriteArraySet<(SyncStatus) -> Unit>()
    private val bluetoothBroadcastListeners = CopyOnWriteArraySet<(Boolean) -> Unit>()

    @Volatile
    private var initialized = false

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var platformAdapter: AndroidBlePlatformAdapter? = null

    @Volatile
    private var phoneIdentity: AndroidKeyStoreIdentity? = null

    @Volatile
    private var bleRadio: AndroidBleRadio? = null

    @Volatile
    private var radioHost: RadioBridgeHost? = null

    @Volatile
    private var receiverRegistered = false

    @Volatile
    private var currentDbPath: String? = null

    @Volatile
    private var lastConfiguredFormatKey: String = ""

    @Volatile
    var latestStatus: SyncStatus? = null
        private set

    private var highWaterRevision: Long = -1L
    private var activeConfigGeneration: Long = 0L

    @Volatile
    var lastBluetoothBroadcastIsOn: Boolean? = null
        private set

    val engineClient = NativeEngineClient()

    private val workExecutor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-sync-host").apply { isDaemon = true }
    }

    private val bluetoothReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            val radio = bleRadio ?: return
            when (action) {
                BluetoothAdapter.ACTION_STATE_CHANGED -> {
                    val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
                    when (state) {
                        BluetoothAdapter.STATE_ON -> {
                            lastBluetoothBroadcastIsOn = true
                            for (l in bluetoothBroadcastListeners) l(true)
                            radio.onBluetoothAdapterStateChanged(true)
                        }
                        BluetoothAdapter.STATE_OFF,
                        BluetoothAdapter.STATE_TURNING_OFF -> {
                            lastBluetoothBroadcastIsOn = false
                            for (l in bluetoothBroadcastListeners) l(false)
                            radio.onBluetoothAdapterStateChanged(false)
                        }
                    }
                }
                BluetoothDevice.ACTION_BOND_STATE_CHANGED -> {
                    val device: BluetoothDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
                    }
                    val prev = intent.getIntExtra(BluetoothDevice.EXTRA_PREVIOUS_BOND_STATE, BluetoothDevice.BOND_NONE)
                    val next = intent.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.BOND_NONE)
                    radio.onBondStateChanged(device?.address, prev, next)
                }
            }
        }
    }

    fun hasBluetoothPermissions(context: Context): Boolean {
        val scan = context.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
        val connect = context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
        return scan && connect
    }

    internal fun currentFormatKey(context: Context? = appContext): String? {
        val use24h = TodayTestOverrides.use24HourClockOverride
            ?: context?.let { DateFormat.is24HourFormat(it) }
            ?: return null
        val localeId = TodayTestOverrides.currentLocaleId()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        return "$use24h|$localeId|$tzId"
    }

    /**
     * Registers [listener] for status updates. Replays the cached [latestStatus] immediately ONLY
     * when the phone's 12h/24h clock, locale, and timezone still match `lastConfiguredFormatKey`
     * (Round 2 Point 8), so a restored Ring tab never briefly flashes an old 24h or 12h timestamp
     * before the format refresh completes.
     */
    fun addListener(
        listener: (SyncStatus) -> Unit,
        expectedFormatKey: String? = currentFormatKey()
    ) {
        listeners.add(listener)
        val cachedToReplay = synchronized(initLock) {
            synchronized(statusLock) {
                val cached = latestStatus
                if (cached != null && (expectedFormatKey == null || lastConfiguredFormatKey == expectedFormatKey)) {
                    cached
                } else {
                    null
                }
            }
        }
        cachedToReplay?.let(listener)
    }

    fun removeListener(listener: (SyncStatus) -> Unit) {
        listeners.remove(listener)
    }

    internal fun addBluetoothBroadcastListener(listener: (Boolean) -> Unit) {
        bluetoothBroadcastListeners.add(listener)
    }

    internal fun removeBluetoothBroadcastListener(listener: (Boolean) -> Unit) {
        bluetoothBroadcastListeners.remove(listener)
    }

    /**
     * Registers [receiver] for `ACTION_STATE_CHANGED` and `ACTION_BOND_STATE_CHANGED`.
     *
     * On Android 13+ (API 33+), Bluetooth broadcasts originate from the Bluetooth system app under
     * its own UID rather than `system_server`, so `RECEIVER_NOT_EXPORTED` drops them. Android's
     * broadcast guidance requires `RECEIVER_EXPORTED` here; the receiver explicitly checks
     * `intent?.action` for only these two protected Bluetooth actions.
     */
    internal fun registerBluetoothReceiver(
        context: Context?,
        receiver: BroadcastReceiver,
        sdkInt: Int = Build.VERSION.SDK_INT,
        registrar: ((BroadcastReceiver, List<String>, Int?) -> Unit)? = null
    ) {
        val actions = listOf(
            BluetoothAdapter.ACTION_STATE_CHANGED,
            BluetoothDevice.ACTION_BOND_STATE_CHANGED
        )
        val flags = if (sdkInt >= Build.VERSION_CODES.TIRAMISU) {
            Context.RECEIVER_EXPORTED
        } else {
            null
        }
        if (registrar != null) {
            registrar(receiver, actions, flags)
            return
        }
        val ctx = requireNotNull(context)
        val filter = IntentFilter().apply {
            for (action in actions) addAction(action)
        }
        if (flags != null) {
            ctx.registerReceiver(receiver, filter, flags)
        } else {
            ctx.registerReceiver(receiver, filter)
        }
    }

    /**
     * Ensures `TMPDIR`, the process-level [AndroidBleRadio], broadcast receivers, and the native
     * Swift sync runtime are configured against the app's private files directory.
     */
    fun ensureInitialized(
        context: Context,
        storageDir: File = context.applicationContext.filesDir,
        dbFile: File = SampleDataSupport.syncDatabaseFile(context.applicationContext),
        forceReconfigure: Boolean = false
    ): EngineResult<SyncStatus> {
        val ctx = context.applicationContext
        val tempErr = NativeEngine.configureTempDirectory(ctx.cacheDir, overwrite = true)
        if (tempErr != null) {
            return EngineResult.Failure(tempErr)
        }

        val use24h = TodayTestOverrides.use24HourClockOverride ?: DateFormat.is24HourFormat(ctx)
        val localeId = TodayTestOverrides.currentLocaleId()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val formatKey = "$use24h|$localeId|$tzId"

        if (!forceReconfigure) {
            val fastPath = resolveCachedOrRefresh(
                dbPath = dbFile.absolutePath,
                formatKey = formatKey,
                refresh = {
                    engineClient.syncStatus(
                        timeZoneId = tzId,
                        use24HourClock = use24h,
                        localeId = localeId
                    )
                }
            )
            if (fastPath != null) {
                return fastPath
            }
        }

        val host: RadioBridgeHost
        val myConfigGen: Long
        synchronized(initLock) {
            activeConfigGeneration += 1L
            myConfigGen = activeConfigGeneration
            appContext = ctx
            if (bleRadio == null || radioHost == null) {
                val adapter = AndroidBlePlatformAdapter(ctx)
                val identity = AndroidKeyStoreIdentity()
                val radio = AndroidBleRadio(
                    platform = adapter,
                    identity = identity,
                    clockMs = { SystemClock.elapsedRealtime() }
                )
                val bridgeHost = RadioBridgeHost(
                    radio = radio,
                    onStateJsonChanged = { statusJson ->
                        when (val parsed = EngineJsonParser.parseSyncStatus(statusJson)) {
                            is EngineResult.Success -> publish(parsed.data)
                            is EngineResult.Failure -> Unit
                        }
                    }
                )
                platformAdapter = adapter
                phoneIdentity = identity
                bleRadio = radio
                radioHost = bridgeHost
            }
            if (!receiverRegistered) {
                registerBluetoothReceiver(ctx, bluetoothReceiver)
                receiverRegistered = true
            }
            host = radioHost!!
            currentDbPath = dbFile.absolutePath
        }

        val configured = engineClient.configureSync(
            storageDir = storageDir.absolutePath,
            dbPath = dbFile.absolutePath,
            radioHost = host,
            timeZoneId = tzId,
            use24HourClock = use24h,
            localeId = localeId
        )
        return applyConfigureResult(myConfigGen, configured, formatKey)
    }

    /**
     * Fast path for already-initialized hosts: returns the cached status only when the active
     * 12h/24h clock, locale, and time zone still match `lastConfiguredFormatKey` (Point 11).
     * When the phone's time format changed while the app was closed, refreshes from Swift first so
     * a recreated Activity never displays a stale 24-hour or 12-hour timestamp.
     */
    internal fun resolveCachedOrRefresh(
        dbPath: String,
        formatKey: String,
        refresh: () -> EngineResult<SyncStatus>
    ): EngineResult<SyncStatus>? {
        val myGen: Long
        synchronized(initLock) {
            if (!initialized || currentDbPath != dbPath) {
                return null
            }
            val cached = latestStatus
            if (cached != null && lastConfiguredFormatKey == formatKey) {
                return EngineResult.Success(cached)
            }
            myGen = activeConfigGeneration
        }
        val refreshed = try {
            refresh()
        } catch (t: Throwable) {
            EngineResult.Failure(EngineError("sync_status_error", t.message ?: "Could not refresh sync status."))
        }
        if (refreshed is EngineResult.Success) {
            return applyConfigureResult(myGen, refreshed, formatKey)
        }
        val fallback = synchronized(initLock) { synchronized(statusLock) { latestStatus } }
        return if (fallback != null) EngineResult.Success(fallback) else refreshed
    }

    /**
     * Commits a `configureSync` (or format-refresh) response atomically under BOTH `initLock` and
     * `statusLock` (Point 10 / Leftover #1), so a stale configuration A can never interleave with
     * or clear/replace a newer configuration B between checking its generation and updating status.
     */
    internal fun applyConfigureResult(
        configGen: Long,
        configured: EngineResult<SyncStatus>,
        formatKey: String? = null
    ): EngineResult<SyncStatus> {
        var toNotify: SyncStatus? = null
        val outcome: EngineResult<SyncStatus> = synchronized(initLock) {
            synchronized(statusLock) {
                if (configGen != activeConfigGeneration) {
                    val current = latestStatus
                    if (current != null) {
                        EngineResult.Success(current)
                    } else {
                        EngineResult.Failure(EngineError("superseded", "Configuration was superseded by a newer request."))
                    }
                } else {
                    if (configured is EngineResult.Success) {
                        initialized = true
                        if (formatKey != null) {
                            lastConfiguredFormatKey = formatKey
                        }
                        if (publishLocked(configured.data)) {
                            toNotify = configured.data
                        }
                    } else {
                        latestStatus = null
                    }
                    configured
                }
            }
        }
        toNotify?.let(::notifyListeners)
        return outcome
    }

    internal fun nextConfigGenerationForTest(dbPath: String? = null): Long = synchronized(initLock) {
        activeConfigGeneration += 1L
        if (dbPath != null) {
            currentDbPath = dbPath
        }
        activeConfigGeneration
    }

    internal fun resetHostForTest() {
        synchronized(initLock) {
            synchronized(statusLock) {
                initialized = false
                currentDbPath = null
                lastConfiguredFormatKey = ""
                latestStatus = null
                highWaterRevision = -1L
            }
        }
    }

    fun syncDatabasePath(context: Context): String =
        currentDbPath ?: SampleDataSupport.syncDatabaseFile(context.applicationContext).absolutePath

    fun refreshStatus(
        use24HourClock: Boolean? = null,
        localeId: String? = null,
        timeZoneId: String? = null,
        onResult: ((EngineResult<SyncStatus>) -> Unit)? = null
    ) {
        val ctx = appContext
        val resolved24h = use24HourClock
            ?: TodayTestOverrides.use24HourClockOverride
            ?: (ctx?.let { DateFormat.is24HourFormat(it) } ?: false)
        val resolvedLocale = localeId ?: TodayTestOverrides.currentLocaleId()
        val resolvedTz = timeZoneId ?: TodayTestOverrides.currentTimeZoneId()
        val formatKey = "$resolved24h|$resolvedLocale|$resolvedTz"
        runAction(
            {
                val res = engineClient.syncStatus(
                    timeZoneId = resolvedTz,
                    use24HourClock = resolved24h,
                    localeId = resolvedLocale
                )
                if (res is EngineResult.Success) {
                    lastConfiguredFormatKey = formatKey
                }
                res
            },
            onResult
        )
    }

    fun startSearch(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        runAction({ engineClient.startSearch(TimeZone.getDefault().id) }, onResult)
    }

    fun chooseRing(
        peripheralId: String,
        confirmed: Boolean,
        onResult: ((EngineResult<SyncStatus>) -> Unit)? = null
    ) {
        runAction({ engineClient.chooseRing(peripheralId, confirmed, TimeZone.getDefault().id) }, onResult)
    }

    fun cancelChoosing(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        runAction({ engineClient.cancelChoosing() }, onResult)
    }

    fun startSync(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        // Double-tap guard in Kotlin in addition to Swift's own active-task guard.
        val current = latestStatus
        if (current != null && (current.isSyncing || current.isFinding)) {
            onResult?.invoke(EngineResult.Success(current))
            return
        }
        runAction({ engineClient.startSync(TimeZone.getDefault().id) }, onResult)
    }

    fun cancelSync(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        runAction({ engineClient.cancelSync() }, onResult)
    }

    fun forgetRing(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        runAction({ engineClient.forgetRing(TimeZone.getDefault().id) }, onResult)
    }

    fun setLoggingPreferences(
        hrIntervalMinutes: Int? = null,
        spo2Enabled: Boolean? = null,
        stressEnabled: Boolean? = null,
        onResult: ((EngineResult<SyncStatus>) -> Unit)? = null
    ) {
        runAction({ engineClient.setLoggingPreferences(hrIntervalMinutes, spo2Enabled, stressEnabled) }, onResult)
    }

    fun turnOnLogging(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        val current = latestStatus
        if (current != null && (current.isSyncing || current.isFinding)) {
            onResult?.invoke(EngineResult.Success(current))
            return
        }
        runAction({ engineClient.turnOnLogging(TimeZone.getDefault().id) }, onResult)
    }

    fun setTestMode(
        enabled: Boolean,
        fastPace: Boolean = false,
        onResult: ((EngineResult<SyncStatus>) -> Unit)? = null
    ) {
        runAction({ SyncModeSupport.setTestMode(engineClient, enabled, fastPace) }, onResult)
    }

    fun resetTestMode(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        runAction({ SyncModeSupport.resetTestMode(engineClient) }, onResult)
    }

    /**
     * Resets host state and reconfigures against clean storage/DB files (used by instrumentation
     * tests so test cases stay order-independent).
     */
    fun resetAndReconfigure(
        context: Context,
        storageDir: File = context.applicationContext.filesDir,
        dbFile: File = SampleDataSupport.syncDatabaseFile(context.applicationContext)
    ): EngineResult<SyncStatus> {
        synchronized(initLock) {
            initialized = false
            lastConfiguredFormatKey = ""
        }
        return ensureInitialized(
            context = context,
            storageDir = storageDir,
            dbFile = dbFile,
            forceReconfigure = true
        )
    }

    fun clearCachedStatusForErase() {
        synchronized(statusLock) {
            latestStatus = null
            highWaterRevision = -1L
            initialized = false
            currentDbPath = null
        }
    }

    internal fun clearCachedStatusForTest() {
        synchronized(statusLock) {
            latestStatus = null
            highWaterRevision = -1L
        }
    }

    private fun runAction(
        block: () -> EngineResult<SyncStatus>,
        onResult: ((EngineResult<SyncStatus>) -> Unit)?
    ) {
        workExecutor.execute {
            val result = try {
                block()
            } catch (t: Throwable) {
                EngineResult.Failure(EngineError("sync_host_error", t.message ?: "Sync action failed."))
            }
            if (result is EngineResult.Success) {
                publish(result.data)
            }
            onResult?.invoke(result)
        }
    }

    /**
     * Publishes [status] only if its monotonic Swift `revision` is strictly newer than the last
     * published snapshot (Point 9), so an older busy snapshot can never overwrite a newer result.
     */
    internal fun publish(status: SyncStatus): Boolean {
        val published = synchronized(statusLock) { publishLocked(status) }
        if (published) {
            notifyListeners(status)
        }
        return published
    }

    private fun publishLocked(status: SyncStatus): Boolean {
        if (status.revision <= highWaterRevision) {
            return false
        }
        highWaterRevision = status.revision
        latestStatus = status
        return true
    }

    private fun notifyListeners(status: SyncStatus) {
        for (listener in listeners) {
            try {
                listener(status)
            } catch (_: Exception) {
                // Keep broadcasting to remaining listeners.
            }
        }
    }
}
