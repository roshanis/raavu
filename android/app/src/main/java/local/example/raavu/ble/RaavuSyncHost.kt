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
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineJsonParser
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SyncModeSupport
import local.example.raavu.engine.SyncStatus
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
    private val listeners = CopyOnWriteArraySet<(SyncStatus) -> Unit>()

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
    var latestStatus: SyncStatus? = null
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
                        BluetoothAdapter.STATE_ON -> radio.onBluetoothAdapterStateChanged(true)
                        BluetoothAdapter.STATE_OFF,
                        BluetoothAdapter.STATE_TURNING_OFF -> radio.onBluetoothAdapterStateChanged(false)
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

    fun addListener(listener: (SyncStatus) -> Unit) {
        listeners.add(listener)
        latestStatus?.let(listener)
    }

    fun removeListener(listener: (SyncStatus) -> Unit) {
        listeners.remove(listener)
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

        val host: RadioBridgeHost
        synchronized(initLock) {
            if (initialized && !forceReconfigure && currentDbPath == dbFile.absolutePath) {
                val cached = latestStatus
                if (cached != null) {
                    return EngineResult.Success(cached)
                }
            }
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
                val filter = IntentFilter().apply {
                    addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
                    addAction(BluetoothDevice.ACTION_BOND_STATE_CHANGED)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    ctx.registerReceiver(bluetoothReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    ctx.registerReceiver(bluetoothReceiver, filter)
                }
                receiverRegistered = true
            }
            host = radioHost!!
            currentDbPath = dbFile.absolutePath
        }

        val configured = engineClient.configureSync(
            storageDir = storageDir.absolutePath,
            dbPath = dbFile.absolutePath,
            radioHost = host,
            timeZoneId = TimeZone.getDefault().id
        )
        if (configured is EngineResult.Success) {
            synchronized(initLock) { initialized = true }
            publish(configured.data)
        }
        return configured
    }

    fun syncDatabasePath(context: Context): String =
        currentDbPath ?: SampleDataSupport.syncDatabaseFile(context.applicationContext).absolutePath

    fun refreshStatus(onResult: ((EngineResult<SyncStatus>) -> Unit)? = null) {
        runAction({ engineClient.syncStatus() }, onResult)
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
            latestStatus = null
        }
        return ensureInitialized(
            context = context,
            storageDir = storageDir,
            dbFile = dbFile,
            forceReconfigure = true
        )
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

    private fun publish(status: SyncStatus) {
        latestStatus = status
        for (listener in listeners) {
            try {
                listener(status)
            } catch (_: Exception) {
                // Keep broadcasting to remaining listeners.
            }
        }
    }
}
