package local.example.raavu.ble

import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothProfile
import java.util.ArrayDeque
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Pure Kotlin radio-only BLE state machine implementing [BleRadio].
 *
 * Enforces every Android radio invariant from the Part 2 plan:
 * - Scan strictly with `ScanFilter(FEE7)` and prepend the 2 little-endian company-ID bytes
 *   (`0x34, 0x12`) to manufacturer data before handing bytes to Swift's `RingAdvertisement`.
 * - Tracks Android's 5-scan-starts-in-30s throttle and handles `onScanFailed`.
 * - Connects ONLY using live [BleDeviceHandle] objects seen in a scan or in Android's
 *   connected/bonded lists (never `getRemoteDevice(String)`), never calls `createBond()`.
 * - Detects unintended Android bonding (`ACTION_BOND_STATE_CHANGED` -> `BOND_BONDING` on an
 *   initially unbonded device), never confirms it, immediately closes GATT, and reports
 *   `onUnexpectedBonding`.
 * - During `discover()`, requests MTU 517 once with a bounded sub-timeout (falling back cleanly to
 *   the existing MTU, including 23-byte ATT / 20-byte V2 chunks, if refused or timed out), discovers
 *   services, inspects ONLY UART & V2 services (never touching HID or other services), and enables
 *   UART notify then V2 notify CCCDs sequentially (one GATT operation at a time).
 * - `write()` acquires ONLY the brief leaf `gattLock` and invokes `writeCharacteristic` inline on
 *   the calling thread (no executor hop, no waiting on another op) right after Swift's `onlyIf`.
 * - Every callback checks `connGen == activeConnGen` so late callbacks from an earlier connection
 *   are ignored; `gattLock` is always released BEFORE invoking [BleRadioCallback].
 */
class AndroidBleRadio(
    private val platform: BlePlatformAdapter,
    private val identity: PhoneRingIdentity,
    /**
     * Monotonic millisecond clock used for the 5-scans-in-30s throttle. Production Android callers
     * pass `SystemClock::elapsedRealtime` (`CLOCK_BOOTTIME`); default uses `System.nanoTime()` so
     * JVM tests run cleanly without Android framework mocks.
     */
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000L },
    /**
     * Wall clock + UTC offset (seconds) captured synchronously inside `onCharacteristicChanged`
     * ahead of `radioExecutor` so packets arriving at 23:59:59 keep their real arrival date even
     * if the executor queue lags across midnight (#269 point 2).
     */
    private val wallClockProvider: () -> Pair<Long, Int> = {
        val nowMs = System.currentTimeMillis()
        nowMs to (TimeZone.getDefault().getOffset(nowMs) / 1000)
    },
    private val radioExecutor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "raavu-ble-radio").apply { isDaemon = true }
    }
) : BleRadio {
    private enum class DiscoveryStage {
        NONE,
        REQUESTING_MTU,
        DISCOVERING_SERVICES,
        ENABLING_UART_NOTIFY,
        ENABLING_V2_NOTIFY,
        READY
    }

    private val gattLock = Any()

    @Volatile
    private var callback: BleRadioCallback? = null

    // Guarded by `gattLock`.
    private val knownDevices = HashMap<String, BleDeviceHandle>()
    private val scanStartTimestampsMs = ArrayDeque<Long>()

    private var activeScanId: Long? = null
    private var activeScanCallback: BleScanCallbacks? = null

    private var activeConnGen: Long = 0L
    private var connectingInProgressGen: Long = 0L
    private var deferredConnectionEvent: Pair<Int, Int>? = null
    private var deferredUnexpectedBondingGen: Long = 0L
    private var writesBlocked: Boolean = false
    private var activeSession: BleGattSession? = null
    private var activeHardwareAddress: String? = null
    private var activeInitiallyBonded: Boolean = false
    private var isConnected: Boolean = false
    private var discoveryStage: DiscoveryStage = DiscoveryStage.NONE
    private var activeWriteOpId: Long? = null
    private var activeWriteCharUuid: UUID? = null
    private var activeWatchdog: ScheduledFuture<*>? = null
    private var mtuWatchdog: ScheduledFuture<*>? = null

    override fun setCallback(callback: BleRadioCallback?) {
        this.callback = callback
    }

    override fun queryState(): RadioStateSnapshot {
        val supported = platform.isBluetoothSupported()
        val btOn = supported && platform.isBluetoothOn()
        val scanPerm = platform.hasScanPermission()
        val connectPerm = platform.hasConnectPermission()
        val idStatus = identity.status()
        val bindingTag = (idStatus as? PhoneIdentityStatus.Available)?.bindingTag
        val identityError = (idStatus as? PhoneIdentityStatus.Unavailable)?.reason

        val held = ArrayList<HeldBleDevice>()
        if (supported && btOn && connectPerm && bindingTag != null) {
            val connectedByAddr = LinkedHashMap<String, BleDeviceHandle>()
            val bondedByAddr = LinkedHashMap<String, BleDeviceHandle>()
            try {
                for (d in platform.connectedGattDevices()) {
                    val norm = AndroidKeyStoreIdentity.normalizeMacAddress(d.hardwareAddress) ?: continue
                    connectedByAddr[norm] = d
                }
                for (d in platform.bondedDevices()) {
                    val norm = AndroidKeyStoreIdentity.normalizeMacAddress(d.hardwareAddress) ?: continue
                    bondedByAddr[norm] = d
                }
            } catch (_: SecurityException) {
                // Permission revoked mid-query: return partial/empty held list cleanly.
            }

            val allAddrs = LinkedHashSet<String>().apply {
                addAll(connectedByAddr.keys)
                addAll(bondedByAddr.keys)
            }
            for (addr in allAddrs) {
                val handle = connectedByAddr[addr] ?: bondedByAddr[addr] ?: continue
                val peripheralId = identity.peripheralIdForAddress(addr) ?: continue
                synchronized(gattLock) {
                    knownDevices[peripheralId] = handle
                }
                held.add(
                    HeldBleDevice(
                        peripheralId = peripheralId,
                        name = handle.name,
                        isConnected = connectedByAddr.containsKey(addr),
                        isBonded = bondedByAddr.containsKey(addr)
                    )
                )
            }
        }

        return RadioStateSnapshot(
            bluetoothSupported = supported,
            bluetoothOn = btOn,
            scanPermissionGranted = scanPerm,
            connectPermissionGranted = connectPerm,
            phoneBindingTag = bindingTag,
            phoneIdentityError = identityError,
            heldDevices = held
        )
    }

    override fun startScan(scanId: Long): String? {
        if (!platform.isBluetoothSupported()) return "bluetooth_unsupported"
        if (!platform.hasScanPermission() || !platform.hasConnectPermission()) return "permission_denied"
        if (!platform.isBluetoothOn()) return "bluetooth_off"

        val idStatus = identity.status()
        if (idStatus is PhoneIdentityStatus.Unavailable) {
            return "phone_identity_unavailable:${idStatus.reason}"
        }

        val scanCallbacks: BleScanCallbacks
        synchronized(gattLock) {
            // Check Android's ~5 scan starts in 30 seconds throttle BEFORE calling startScan.
            val now = clockMs()
            while (scanStartTimestampsMs.isNotEmpty() && now - scanStartTimestampsMs.first() >= SCAN_THROTTLE_WINDOW_MS) {
                scanStartTimestampsMs.removeFirst()
            }
            if (scanStartTimestampsMs.size >= MAX_SCANS_PER_WINDOW) {
                val oldest = scanStartTimestampsMs.first()
                val remainingMs = max(1_000L, SCAN_THROTTLE_WINDOW_MS - (now - oldest))
                val retrySeconds = ceil(remainingMs / 1000.0).toInt().coerceAtLeast(1)
                return "scan_throttled:$retrySeconds"
            }

            stopActiveScanLocked()
            activeScanId = scanId
            scanCallbacks = object : BleScanCallbacks {
                override fun onScanResult(
                    device: BleDeviceHandle,
                    advertisedName: String?,
                    rssi: Int,
                    manufacturerPayloadFor0x1234: ByteArray?
                ) {
                    val mfgCopy = manufacturerPayloadFor0x1234?.copyOf()
                    radioExecutor.execute {
                        handleScanResultOnExecutor(scanId, device, advertisedName, rssi, mfgCopy)
                    }
                }

                override fun onScanFailed(errorCode: Int) {
                    radioExecutor.execute {
                        handleScanFailedOnExecutor(scanId, errorCode)
                    }
                }
            }
            activeScanCallback = scanCallbacks
            scanStartTimestampsMs.addLast(now)
        }

        return try {
            val started = platform.startLeScan(ADVERTISED_SERVICE_UUID, scanCallbacks)
            if (!started) {
                synchronized(gattLock) {
                    if (activeScanId == scanId) {
                        activeScanId = null
                        activeScanCallback = null
                    }
                }
                "bluetooth_off"
            } else {
                null
            }
        } catch (_: SecurityException) {
            synchronized(gattLock) {
                if (activeScanId == scanId) {
                    activeScanId = null
                    activeScanCallback = null
                }
            }
            "permission_denied"
        } catch (_: Exception) {
            synchronized(gattLock) {
                if (activeScanId == scanId) {
                    activeScanId = null
                    activeScanCallback = null
                }
            }
            "scan_start_failed"
        }
    }

    override fun stopScan(scanId: Long) {
        synchronized(gattLock) {
            if (activeScanId == scanId) {
                stopActiveScanLocked()
            }
        }
    }

    override fun connect(connGen: Long, peripheralId: String, timeoutMs: Long): String? {
        if (!platform.isBluetoothSupported()) return "bluetooth_unsupported"
        if (!platform.hasConnectPermission()) return "permission_denied"
        if (!platform.isBluetoothOn()) return "bluetooth_off"

        val normalizedId = peripheralId.trim().uppercase(Locale.ROOT)
        val device: BleDeviceHandle
        val oldSession: BleGattSession?

        synchronized(gattLock) {
            val found = knownDevices[normalizedId]
                ?: knownDevices.entries.firstOrNull { it.key.equals(normalizedId, ignoreCase = true) }?.value
                ?: return "device_not_found"
            device = found
            oldSession = resetConnectionLocked()
            activeConnGen = connGen
            connectingInProgressGen = connGen
            deferredConnectionEvent = null
            deferredUnexpectedBondingGen = 0L
            writesBlocked = false
            activeHardwareAddress = AndroidKeyStoreIdentity.normalizeMacAddress(device.hardwareAddress)
            activeInitiallyBonded = device.isBonded
            isConnected = false
            discoveryStage = DiscoveryStage.NONE
            activeWriteOpId = null
            activeWriteCharUuid = null
        }
        closeSessionQuietly(oldSession)

        val gattCallbacks = object : BleGattCallbacks {
            override fun onConnectionStateChange(status: Int, newState: Int) {
                radioExecutor.execute {
                    handleConnectionStateOnExecutor(connGen, status, newState)
                }
            }

            override fun onMtuChanged(mtu: Int, status: Int) {
                radioExecutor.execute {
                    handleMtuChangedOnExecutor(connGen, mtu, status)
                }
            }

            override fun onServicesDiscovered(status: Int) {
                radioExecutor.execute {
                    handleServicesDiscoveredOnExecutor(connGen, status)
                }
            }

            override fun onDescriptorWrite(characteristicUuid: UUID, descriptorUuid: UUID, status: Int) {
                radioExecutor.execute {
                    handleDescriptorWriteOnExecutor(connGen, characteristicUuid, descriptorUuid, status)
                }
            }

            override fun onCharacteristicWrite(characteristicUuid: UUID, status: Int) {
                radioExecutor.execute {
                    handleCharacteristicWriteOnExecutor(connGen, characteristicUuid, status)
                }
            }

            override fun onCharacteristicChanged(characteristicUuid: UUID, value: ByteArray) {
                val (receivedAtUnixMs, utcOffsetSeconds) = wallClockProvider()
                val accept = synchronized(gattLock) {
                    activeConnGen == connGen && !writesBlocked
                }
                if (!accept) return
                val copy = value.copyOf()
                radioExecutor.execute {
                    handleCharacteristicChangedOnExecutor(
                        connGen,
                        characteristicUuid,
                        copy,
                        receivedAtUnixMs,
                        utcOffsetSeconds
                    )
                }
            }
        }

        val session = try {
            device.connectGatt(gattCallbacks)
        } catch (_: SecurityException) {
            synchronized(gattLock) {
                if (activeConnGen == connGen) resetConnectionLocked()
            }
            return "permission_denied"
        } catch (_: Exception) {
            synchronized(gattLock) {
                if (activeConnGen == connGen) resetConnectionLocked()
            }
            return "connect_failed"
        }

        if (session == null) {
            synchronized(gattLock) {
                if (activeConnGen == connGen) resetConnectionLocked()
            }
            return "connect_failed"
        }

        var earlyEvent: Pair<Int, Int>? = null
        var earlyUnexpectedBonding = false
        var closeReturnedSession = false
        synchronized(gattLock) {
            if (connectingInProgressGen == connGen) {
                connectingInProgressGen = 0L
            }
            if (deferredUnexpectedBondingGen == connGen) {
                // Point 6: bonding started before connectGatt() returned; close this session and
                // report unexpected bonding without ever replaying an early CONNECTED callback.
                deferredUnexpectedBondingGen = 0L
                deferredConnectionEvent = null
                earlyUnexpectedBonding = true
                closeReturnedSession = true
                if (activeConnGen == connGen) {
                    resetConnectionLocked()
                }
            } else if (activeConnGen != connGen || writesBlocked) {
                deferredConnectionEvent = null
                closeReturnedSession = true
            } else {
                activeSession = session
                earlyEvent = deferredConnectionEvent
                deferredConnectionEvent = null
                // Watchdog is strictly >= Swift's timeoutMs so Kotlin never cuts a 40s first connect short.
                val watchdogMs = max(timeoutMs, 1L) + WATCHDOG_GRACE_MS
                activeWatchdog = radioExecutor.schedule({
                    handleConnectWatchdogOnExecutor(connGen)
                }, watchdogMs, TimeUnit.MILLISECONDS)
            }
        }
        if (closeReturnedSession) {
            closeSessionQuietly(session)
            if (earlyUnexpectedBonding) {
                radioExecutor.execute {
                    callback?.onUnexpectedBonding(connGen)
                }
            }
            return null
        }
        if (earlyEvent != null) {
            radioExecutor.execute {
                handleConnectionStateOnExecutor(connGen, earlyEvent.first, earlyEvent.second)
            }
        }
        return null
    }

    override fun discover(connGen: Long, timeoutMs: Long): String? {
        if (!platform.hasConnectPermission()) return "permission_denied"
        if (!platform.isBluetoothOn()) return "bluetooth_off"

        val session: BleGattSession
        val overallWatchdogMs = max(timeoutMs, 1L) + WATCHDOG_GRACE_MS
        val mtuTimeoutMs = min(MTU_REQUEST_MAX_TIMEOUT_MS, max(MTU_REQUEST_MIN_TIMEOUT_MS, timeoutMs / 4L))

        synchronized(gattLock) {
            if (writesBlocked || activeConnGen != connGen || !isConnected || activeSession == null) {
                return "not_connected"
            }
            if (discoveryStage != DiscoveryStage.NONE && discoveryStage != DiscoveryStage.READY) {
                return "operation_in_flight"
            }
            session = activeSession!!
            cancelWatchdogsLocked()
            discoveryStage = DiscoveryStage.REQUESTING_MTU
            activeWatchdog = radioExecutor.schedule({
                handleDiscoveryWatchdogOnExecutor(connGen)
            }, overallWatchdogMs, TimeUnit.MILLISECONDS)
            mtuWatchdog = radioExecutor.schedule({
                handleMtuTimeoutOnExecutor(connGen)
            }, mtuTimeoutMs, TimeUnit.MILLISECONDS)
        }

        // Ask once for a larger MTU before service discovery; if refused, continue with existing MTU.
        val mtuStarted = try {
            session.requestMtu(REQUESTED_MTU)
        } catch (_: SecurityException) {
            failDiscoveryAndClear(connGen, permissionRevoked = true, reason = "permission_denied")
            return "permission_denied"
        } catch (_: Exception) {
            false
        }

        if (!mtuStarted) {
            return beginServiceDiscovery(connGen)
        }
        return null
    }

    /**
     * Executes `writeCharacteristic` inline on the calling thread under the brief leaf [gattLock]
     * (no executor hop, no waiting on another op) right after Swift's `onlyIf` check returned true.
     */
    override fun write(
        connGen: Long,
        opId: Long,
        characteristicUuid: String,
        writeKind: BleWriteKind,
        bytes: ByteArray,
        timeoutMs: Long
    ): String? {
        if (!platform.hasConnectPermission()) return "permission_denied"
        if (!platform.isBluetoothOn()) return "bluetooth_off"

        val targetUuid = try {
            UUID.fromString(characteristicUuid)
        } catch (_: Exception) {
            return "missing_characteristic:$characteristicUuid"
        }
        val serviceUuid = when (targetUuid) {
            UART_WRITE_UUID -> UART_SERVICE_UUID
            V2_WRITE_UUID -> V2_SERVICE_UUID
            else -> return "missing_characteristic:$characteristicUuid"
        }

        synchronized(gattLock) {
            if (writesBlocked || activeConnGen != connGen || !isConnected || activeSession == null) {
                return "not_connected"
            }
            if (discoveryStage != DiscoveryStage.READY) {
                return "not_discovered"
            }
            if (activeWriteOpId != null) {
                return "operation_in_flight"
            }
            val session = activeSession!!
            if (!session.hasCharacteristic(serviceUuid, targetUuid)) {
                return "missing_characteristic:$characteristicUuid"
            }
            activeWriteOpId = opId
            activeWriteCharUuid = targetUuid
            val started = try {
                session.writeCharacteristic(serviceUuid, targetUuid, bytes.copyOf(), writeKind)
            } catch (_: SecurityException) {
                activeWriteOpId = null
                activeWriteCharUuid = null
                radioExecutor.execute { callback?.onPermissionRevoked() }
                return "permission_denied"
            } catch (_: Exception) {
                activeWriteOpId = null
                activeWriteCharUuid = null
                return "write_failed"
            }
            if (!started) {
                activeWriteOpId = null
                activeWriteCharUuid = null
                return "write_rejected_by_stack"
            }
            cancelWatchdogsLocked()
            // Exact Swift write timeout so Kotlin clears activeWriteOpId on time without wedging retries.
            val watchdogMs = max(timeoutMs, 1L)
            activeWatchdog = radioExecutor.schedule({
                handleWriteWatchdogOnExecutor(connGen, opId)
            }, watchdogMs, TimeUnit.MILLISECONDS)
            return null
        }
    }

    /**
     * Retires `connGen` on the FIFO [radioExecutor] so any `onCharacteristicChanged` packets
     * already queued ahead of `disconnect` (such as a late `0x81` clock rejection) are delivered
     * to Swift in order before `activeConnGen` is cleared, GATT closed, and `onDisconnected` sent.
     */
    override fun disconnect(connGen: Long) {
        radioExecutor.execute {
            handleDisconnectRequestOnExecutor(connGen)
        }
    }

    private fun handleDisconnectRequestOnExecutor(connGen: Long) {
        val sessionToClose: BleGattSession?
        val wasCurrent: Boolean
        synchronized(gattLock) {
            wasCurrent = (connGen == activeConnGen)
            sessionToClose = if (wasCurrent) {
                resetConnectionLocked()
            } else {
                null
            }
        }
        closeSessionQuietly(sessionToClose)
        if (wasCurrent) {
            callback?.onDisconnected(connGen, null)
        }
    }

    /**
     * Called by Android's `ACTION_STATE_CHANGED` BroadcastReceiver when Bluetooth turns on or off.
     * On Bluetooth off, immediately blocks new writes and closes GATT, while deferring retirement
     * of `activeConnGen` onto the FIFO [radioExecutor] so already-queued packets arrive first.
     */
    fun onBluetoothAdapterStateChanged(isOn: Boolean) {
        var sessionToClose: BleGattSession? = null
        var abortedGen = 0L
        if (!isOn) {
            synchronized(gattLock) {
                stopActiveScanLocked()
                writesBlocked = true
                deferredConnectionEvent = null
                cancelWatchdogsLocked()
                discoveryStage = DiscoveryStage.NONE
                activeWriteOpId = null
                activeWriteCharUuid = null
                abortedGen = activeConnGen
                sessionToClose = activeSession
                activeSession = null
            }
            closeSessionQuietly(sessionToClose)
        }
        radioExecutor.execute {
            if (!isOn && abortedGen != 0L) {
                synchronized(gattLock) {
                    if (activeConnGen == abortedGen) {
                        resetConnectionLocked()
                    }
                }
            }
            callback?.onBluetoothStateChanged(isOn)
        }
    }

    /**
     * Called by Android's `ACTION_BOND_STATE_CHANGED` BroadcastReceiver.
     * If Android starts bonding an initially unbonded ring on its own during our connection
     * (including before `connectGatt()` returns), Raavu never confirms it, immediately blocks new
     * writes and closes GATT, drains already-queued packets in FIFO order on [radioExecutor], and
     * reports [BleRadioCallback.onUnexpectedBonding].
     */
    fun onBondStateChanged(hardwareAddress: String?, prevBondState: Int, newBondState: Int) {
        val normalized = hardwareAddress?.let { AndroidKeyStoreIdentity.normalizeMacAddress(it) } ?: return
        val unexpectedState = (newBondState == BluetoothDevice.BOND_BONDING ||
            (prevBondState == BluetoothDevice.BOND_NONE && newBondState == BluetoothDevice.BOND_BONDED))
        if (!unexpectedState) return

        var abortedGen: Long? = null
        var sessionToClose: BleGattSession? = null
        synchronized(gattLock) {
            val matchesActive = (activeConnGen != 0L && activeHardwareAddress == normalized && !activeInitiallyBonded)
            if (!matchesActive) return

            if (activeSession == null && connectingInProgressGen == activeConnGen) {
                deferredUnexpectedBondingGen = activeConnGen
                deferredConnectionEvent = null
                writesBlocked = true
                return
            }
            if (activeSession != null) {
                writesBlocked = true
                cancelWatchdogsLocked()
                discoveryStage = DiscoveryStage.NONE
                activeWriteOpId = null
                activeWriteCharUuid = null
                abortedGen = activeConnGen
                sessionToClose = activeSession
                activeSession = null
            }
        }
        closeSessionQuietly(sessionToClose)
        val gen = abortedGen ?: return
        radioExecutor.execute {
            synchronized(gattLock) {
                if (activeConnGen == gen) {
                    resetConnectionLocked()
                }
            }
            callback?.onUnexpectedBonding(gen)
        }
    }

    fun shutdown() {
        val sessionToClose: BleGattSession?
        synchronized(gattLock) {
            stopActiveScanLocked()
            sessionToClose = resetConnectionLocked()
        }
        closeSessionQuietly(sessionToClose)
        radioExecutor.shutdownNow()
    }

    // MARK: - Single-threaded radioExecutor callback handlers

    private fun handleScanResultOnExecutor(
        scanId: Long,
        device: BleDeviceHandle,
        advertisedName: String?,
        rssi: Int,
        manufacturerPayloadFor0x1234: ByteArray?
    ) {
        val stillActive = synchronized(gattLock) { activeScanId == scanId }
        if (!stillActive) return

        val peripheralId = identity.peripheralIdForAddress(device.hardwareAddress) ?: return
        synchronized(gattLock) {
            if (activeScanId != scanId) return
            knownDevices[peripheralId] = device
        }
        val fullMfg = prependCompanyId(MANUFACTURER_COMPANY_ID, manufacturerPayloadFor0x1234)
        callback?.onScanResult(
            scanId = scanId,
            peripheralId = peripheralId,
            name = advertisedName,
            rssi = rssi,
            manufacturerDataWithCompanyId = fullMfg
        )
    }

    private fun handleScanFailedOnExecutor(scanId: Long, errorCode: Int) {
        val stillActive = synchronized(gattLock) {
            if (activeScanId != scanId) return@synchronized false
            activeScanId = null
            activeScanCallback = null
            true
        }
        if (!stillActive) return

        if (errorCode == SCAN_FAILED_SCANNING_TOO_FREQUENTLY) {
            callback?.onScanThrottled(scanId, 30)
        } else {
            callback?.onScanFailed(scanId, describeScanFailure(errorCode))
        }
    }

    private fun handleConnectionStateOnExecutor(connGen: Long, status: Int, newState: Int) {
        // Point 7 & Round 3 Point 6: if connectGatt() has not yet returned and installed
        // activeSession, preserve this early callback unless bonding/BT-off already aborted it.
        val deferred = synchronized(gattLock) {
            if (activeConnGen == connGen && activeSession == null && connectingInProgressGen == connGen) {
                if (deferredUnexpectedBondingGen != connGen && !writesBlocked) {
                    deferredConnectionEvent = Pair(status, newState)
                }
                true
            } else {
                false
            }
        }
        if (deferred) return

        if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
            val accepted = synchronized(gattLock) {
                if (activeConnGen != connGen || activeSession == null) return@synchronized false
                cancelWatchdogsLocked()
                isConnected = true
                true
            }
            if (accepted) {
                callback?.onConnected(connGen)
            }
            return
        }

        val sessionToClose: BleGattSession?
        val wasConnected: Boolean
        val matched: Boolean
        synchronized(gattLock) {
            matched = (activeConnGen == connGen && activeSession != null)
            wasConnected = isConnected
            sessionToClose = if (matched) resetConnectionLocked() else null
        }
        closeSessionQuietly(sessionToClose)
        if (!matched) return

        if (wasConnected) {
            val reason = if (status == BluetoothGatt.GATT_SUCCESS) null else "gatt_status_$status"
            callback?.onDisconnected(connGen, reason)
        } else {
            callback?.onConnectFailed(connGen, "gatt_status_$status")
        }
    }

    private fun handleMtuChangedOnExecutor(connGen: Long, @Suppress("UNUSED_PARAMETER") mtu: Int, @Suppress("UNUSED_PARAMETER") status: Int) {
        val shouldAdvance = synchronized(gattLock) {
            if (activeConnGen != connGen || discoveryStage != DiscoveryStage.REQUESTING_MTU) {
                return@synchronized false
            }
            mtuWatchdog?.cancel(false)
            mtuWatchdog = null
            true
        }
        if (!shouldAdvance) return
        // Whether MTU negotiation succeeded or was refused, proceed directly to discoverServices().
        val err = beginServiceDiscovery(connGen)
        if (err != null) {
            callback?.onDiscoveryFailed(connGen, err)
        }
    }

    private fun handleMtuTimeoutOnExecutor(connGen: Long) {
        val shouldAdvance = synchronized(gattLock) {
            if (activeConnGen != connGen || discoveryStage != DiscoveryStage.REQUESTING_MTU) {
                return@synchronized false
            }
            mtuWatchdog = null
            true
        }
        if (!shouldAdvance) return
        val err = beginServiceDiscovery(connGen)
        if (err != null) {
            callback?.onDiscoveryFailed(connGen, err)
        }
    }

    private fun beginServiceDiscovery(connGen: Long): String? {
        val session: BleGattSession
        synchronized(gattLock) {
            if (writesBlocked || activeConnGen != connGen || !isConnected || activeSession == null) {
                return "not_connected"
            }
            if (discoveryStage != DiscoveryStage.REQUESTING_MTU) {
                return null
            }
            mtuWatchdog?.cancel(false)
            mtuWatchdog = null
            discoveryStage = DiscoveryStage.DISCOVERING_SERVICES
            session = activeSession!!
        }
        val started = try {
            session.discoverServices()
        } catch (_: SecurityException) {
            failDiscoveryAndClear(connGen, permissionRevoked = true, reason = "permission_denied")
            return "permission_denied"
        } catch (_: Exception) {
            failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "discover_failed")
            return "discover_failed"
        }
        if (!started) {
            failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "discover_services_returned_false")
            return "discover_services_returned_false"
        }
        return null
    }

    private fun handleServicesDiscoveredOnExecutor(connGen: Long, status: Int) {
        val session: BleGattSession
        synchronized(gattLock) {
            if (activeConnGen != connGen || !isConnected || discoveryStage != DiscoveryStage.DISCOVERING_SERVICES) {
                return
            }
            session = activeSession ?: return
        }
        if (status != BluetoothGatt.GATT_SUCCESS) {
            failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "services_status_$status")
            callback?.onDiscoveryFailed(connGen, "services_status_$status")
            return
        }

        // Inspect ONLY UART and V2 services and their 4 characteristics; never touch HID or other services.
        if (!session.hasService(UART_SERVICE_UUID) || !session.hasService(V2_SERVICE_UUID)) {
            failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "missing_uart_or_v2_service")
            callback?.onDiscoveryFailed(connGen, "the UART or V2 service is missing")
            return
        }
        val required = listOf(
            Triple(UART_SERVICE_UUID, UART_WRITE_UUID, "uartWrite"),
            Triple(UART_SERVICE_UUID, UART_NOTIFY_UUID, "uartNotify"),
            Triple(V2_SERVICE_UUID, V2_WRITE_UUID, "v2Write"),
            Triple(V2_SERVICE_UUID, V2_NOTIFY_UUID, "v2Notify")
        )
        for ((svc, ch, label) in required) {
            if (!session.hasCharacteristic(svc, ch)) {
                failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "missing_characteristic:$label")
                callback?.onDiscoveryFailed(connGen, "missing_characteristic:$label")
                return
            }
        }

        // Enable UART notify CCCD first (one GATT descriptor write at a time).
        synchronized(gattLock) {
            if (activeConnGen != connGen) return
            discoveryStage = DiscoveryStage.ENABLING_UART_NOTIFY
        }
        val uartOk = try {
            session.enableNotification(UART_SERVICE_UUID, UART_NOTIFY_UUID, CCCD_UUID)
        } catch (_: SecurityException) {
            failDiscoveryAndClear(connGen, permissionRevoked = true, reason = "permission_denied")
            return
        } catch (_: Exception) {
            false
        }
        if (!uartOk) {
            failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "uart_notify_enable_failed")
            callback?.onDiscoveryFailed(connGen, "uart_notify_enable_failed")
        }
    }

    private fun handleDescriptorWriteOnExecutor(
        connGen: Long,
        characteristicUuid: UUID,
        descriptorUuid: UUID,
        status: Int
    ) {
        if (descriptorUuid != CCCD_UUID) return

        val stage: DiscoveryStage
        val session: BleGattSession
        synchronized(gattLock) {
            if (activeConnGen != connGen || !isConnected || activeSession == null) return
            stage = discoveryStage
            session = activeSession!!
        }

        if (status != BluetoothGatt.GATT_SUCCESS) {
            if (stage == DiscoveryStage.ENABLING_UART_NOTIFY || stage == DiscoveryStage.ENABLING_V2_NOTIFY) {
                failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "cccd_write_status_$status")
                callback?.onDiscoveryFailed(connGen, "cccd_write_status_$status")
            }
            return
        }

        if (stage == DiscoveryStage.ENABLING_UART_NOTIFY && characteristicUuid == UART_NOTIFY_UUID) {
            synchronized(gattLock) {
                if (activeConnGen != connGen) return
                discoveryStage = DiscoveryStage.ENABLING_V2_NOTIFY
            }
            val v2Ok = try {
                session.enableNotification(V2_SERVICE_UUID, V2_NOTIFY_UUID, CCCD_UUID)
            } catch (_: SecurityException) {
                failDiscoveryAndClear(connGen, permissionRevoked = true, reason = "permission_denied")
                return
            } catch (_: Exception) {
                false
            }
            if (!v2Ok) {
                failDiscoveryAndClear(connGen, permissionRevoked = false, reason = "v2_notify_enable_failed")
                callback?.onDiscoveryFailed(connGen, "v2_notify_enable_failed")
            }
        } else if (stage == DiscoveryStage.ENABLING_V2_NOTIFY && characteristicUuid == V2_NOTIFY_UUID) {
            val done = synchronized(gattLock) {
                if (activeConnGen != connGen) return@synchronized false
                cancelWatchdogsLocked()
                discoveryStage = DiscoveryStage.READY
                true
            }
            if (done) {
                callback?.onDiscovered(connGen)
            }
        }
    }

    private fun handleCharacteristicWriteOnExecutor(connGen: Long, characteristicUuid: UUID, status: Int) {
        val completedOpId: Long = synchronized(gattLock) {
            if (activeConnGen != connGen || activeWriteOpId == null || activeWriteCharUuid != characteristicUuid) return
            val op = activeWriteOpId!!
            activeWriteOpId = null
            activeWriteCharUuid = null
            cancelWatchdogsLocked()
            op
        }
        val err = if (status == BluetoothGatt.GATT_SUCCESS) null else "write_status_$status"
        callback?.onWriteCompleted(connGen, completedOpId, err)
    }

    private fun handleCharacteristicChangedOnExecutor(
        connGen: Long,
        characteristicUuid: UUID,
        value: ByteArray,
        receivedAtUnixMs: Long,
        utcOffsetSeconds: Int
    ) {
        val active = synchronized(gattLock) {
            activeConnGen == connGen && isConnected
        }
        if (!active) return
        val channel = when (characteristicUuid) {
            UART_NOTIFY_UUID -> CHANNEL_UART
            V2_NOTIFY_UUID -> CHANNEL_V2
            else -> return
        }
        callback?.onPacket(connGen, channel, value, receivedAtUnixMs, utcOffsetSeconds)
    }

    private fun handleConnectWatchdogOnExecutor(connGen: Long) {
        val sessionToClose: BleGattSession?
        val timedOut: Boolean
        synchronized(gattLock) {
            timedOut = (activeConnGen == connGen && !isConnected && activeSession != null)
            sessionToClose = if (timedOut) resetConnectionLocked() else null
        }
        closeSessionQuietly(sessionToClose)
        if (timedOut) {
            callback?.onConnectFailed(connGen, "connect_timed_out")
        }
    }

    private fun handleDiscoveryWatchdogOnExecutor(connGen: Long) {
        val timedOut = synchronized(gattLock) {
            if (activeConnGen != connGen || discoveryStage == DiscoveryStage.NONE || discoveryStage == DiscoveryStage.READY) {
                return@synchronized false
            }
            cancelWatchdogsLocked()
            discoveryStage = DiscoveryStage.NONE
            true
        }
        if (timedOut) {
            callback?.onDiscoveryFailed(connGen, "discovery_timed_out")
        }
    }

    private fun handleWriteWatchdogOnExecutor(connGen: Long, opId: Long) {
        // Runs on the FIFO radioExecutor so any already-queued packets were delivered first.
        // Retires and closes the timed-out session so a late onCharacteristicWrite from this
        // write can never complete a later write on the same characteristic.
        val sessionToClose: BleGattSession?
        synchronized(gattLock) {
            if (activeConnGen != connGen || activeWriteOpId != opId) return
            sessionToClose = resetConnectionLocked()
        }
        closeSessionQuietly(sessionToClose)
        callback?.onWriteCompleted(connGen, opId, "write_timed_out")
        callback?.onDisconnected(connGen, "write_timed_out")
    }

    // MARK: - Internal cleanup helpers

    private fun failDiscoveryAndClear(connGen: Long, permissionRevoked: Boolean, @Suppress("UNUSED_PARAMETER") reason: String) {
        synchronized(gattLock) {
            if (activeConnGen == connGen) {
                cancelWatchdogsLocked()
                discoveryStage = DiscoveryStage.NONE
            }
        }
        if (permissionRevoked) {
            radioExecutor.execute { callback?.onPermissionRevoked() }
        }
    }

    private fun stopActiveScanLocked() {
        val cb = activeScanCallback
        activeScanId = null
        activeScanCallback = null
        if (cb != null) {
            platform.stopLeScan(cb)
        }
    }

    private fun resetConnectionLocked(): BleGattSession? {
        cancelWatchdogsLocked()
        val old = activeSession
        activeSession = null
        activeConnGen = 0L
        connectingInProgressGen = 0L
        deferredConnectionEvent = null
        deferredUnexpectedBondingGen = 0L
        writesBlocked = false
        activeHardwareAddress = null
        activeInitiallyBonded = false
        isConnected = false
        discoveryStage = DiscoveryStage.NONE
        activeWriteOpId = null
        activeWriteCharUuid = null
        return old
    }

    private fun cancelWatchdogsLocked() {
        activeWatchdog?.cancel(false)
        activeWatchdog = null
        mtuWatchdog?.cancel(false)
        mtuWatchdog = null
    }

    private fun closeSessionQuietly(session: BleGattSession?) {
        if (session == null) return
        try {
            session.disconnect()
        } catch (_: Exception) {
        }
        try {
            session.close()
        } catch (_: Exception) {
        }
    }

    companion object {
        val ADVERTISED_SERVICE_UUID: UUID = UUID.fromString("0000FEE7-0000-1000-8000-00805F9B34FB")
        val UART_SERVICE_UUID: UUID = UUID.fromString("6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E")
        val UART_WRITE_UUID: UUID = UUID.fromString("6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
        val UART_NOTIFY_UUID: UUID = UUID.fromString("6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
        val V2_SERVICE_UUID: UUID = UUID.fromString("DE5BF728-D711-4E47-AF26-65E3012A5DC7")
        val V2_WRITE_UUID: UUID = UUID.fromString("DE5BF72A-D711-4E47-AF26-65E3012A5DC7")
        val V2_NOTIFY_UUID: UUID = UUID.fromString("DE5BF729-D711-4E47-AF26-65E3012A5DC7")
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805F9B34FB")

        const val MANUFACTURER_COMPANY_ID = 0x1234
        const val REQUESTED_MTU = 517
        const val CHANNEL_UART = 0
        const val CHANNEL_V2 = 1

        const val SCAN_THROTTLE_WINDOW_MS = 30_000L
        const val MAX_SCANS_PER_WINDOW = 5
        const val WATCHDOG_GRACE_MS = 2_000L
        const val MTU_REQUEST_MAX_TIMEOUT_MS = 5_000L
        const val MTU_REQUEST_MIN_TIMEOUT_MS = 200L

        // ScanCallback.SCAN_FAILED_SCANNING_TOO_FREQUENTLY (API 33+)
        const val SCAN_FAILED_SCANNING_TOO_FREQUENTLY = 6

        /**
         * Prepends the 2 little-endian company-ID bytes (`0x34, 0x12` for `0x1234`) that Android's
         * `ScanRecord.getManufacturerSpecificData(0x1234)` strips, matching the format expected by
         * Swift's `RingAdvertisement.address(fromManufacturerData:)`.
         */
        fun prependCompanyId(companyId: Int, payload: ByteArray?): ByteArray? {
            if (payload == null) return null
            val out = ByteArray(2 + payload.size)
            out[0] = (companyId and 0xFF).toByte()
            out[1] = ((companyId ushr 8) and 0xFF).toByte()
            System.arraycopy(payload, 0, out, 2, payload.size)
            return out
        }

        fun describeScanFailure(errorCode: Int): String = when (errorCode) {
            1 -> "already_started"
            2 -> "application_registration_failed"
            3 -> "internal_error"
            4 -> "feature_unsupported"
            5 -> "out_of_hardware_resources"
            SCAN_FAILED_SCANNING_TOO_FREQUENTLY -> "scanning_too_frequently"
            else -> "scan_error_$errorCode"
        }
    }
}
