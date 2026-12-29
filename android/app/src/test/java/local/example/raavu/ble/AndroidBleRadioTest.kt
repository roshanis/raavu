package local.example.raavu.ble

import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothProfile
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

/**
 * Tests [AndroidBleRadio] and [RadioBridgeHost] thoroughly on the JVM using a stand-in for
 * Android's Bluetooth classes (`BluetoothManager`, `BluetoothAdapter`, `BluetoothLeScanner`,
 * `BluetoothDevice`, `BluetoothGatt`).
 */
class AndroidBleRadioTest {
    private class InMemoryKeyBackend : PhoneKeyBackend {
        private var key: SecretKey? = null
        override fun containsKey(alias: String): Boolean = key != null
        override fun getKey(alias: String): SecretKey? = key
        override fun generateHmacKey(alias: String): SecretKey {
            val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
            return SecretKeySpec(bytes, "HmacSHA256").also { key = it }
        }
        override fun hmacSha256(key: SecretKey, message: ByteArray): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(key)
            return mac.doFinal(message)
        }
    }

    private open class FakeGattSession(
        val callbacks: BleGattCallbacks,
        var hasUart: Boolean = true,
        var hasV2: Boolean = true,
        var hasHidService: Boolean = true,
        var acceptMtu: Boolean = true,
        var mtuReturnStatus: Int = BluetoothGatt.GATT_SUCCESS,
        var mtuReturnSize: Int = 247,
        var delayMtuForever: Boolean = false
    ) : BleGattSession {
        val operations = CopyOnWriteArrayList<String>()
        val writes = CopyOnWriteArrayList<Triple<UUID, BleWriteKind, ByteArray>>()
        val writeCallerThreads = CopyOnWriteArrayList<Thread>()
        var throwSecurityOnWrite = false
        var disconnected = false
        var closed = false

        override fun requestMtu(mtu: Int): Boolean {
            operations.add("requestMtu:$mtu")
            if (!acceptMtu) return false
            if (!delayMtuForever) {
                callbacks.onMtuChanged(mtuReturnSize, mtuReturnStatus)
            }
            return true
        }

        override fun discoverServices(): Boolean {
            operations.add("discoverServices")
            callbacks.onServicesDiscovered(BluetoothGatt.GATT_SUCCESS)
            return true
        }

        override fun hasService(serviceUuid: UUID): Boolean {
            operations.add("hasService:$serviceUuid")
            return when (serviceUuid) {
                AndroidBleRadio.UART_SERVICE_UUID -> hasUart
                AndroidBleRadio.V2_SERVICE_UUID -> hasV2
                else -> false
            }
        }

        override fun hasCharacteristic(serviceUuid: UUID, characteristicUuid: UUID): Boolean {
            operations.add("hasCharacteristic:$characteristicUuid")
            if (serviceUuid == AndroidBleRadio.UART_SERVICE_UUID && hasUart) {
                return characteristicUuid == AndroidBleRadio.UART_WRITE_UUID ||
                    characteristicUuid == AndroidBleRadio.UART_NOTIFY_UUID
            }
            if (serviceUuid == AndroidBleRadio.V2_SERVICE_UUID && hasV2) {
                return characteristicUuid == AndroidBleRadio.V2_WRITE_UUID ||
                    characteristicUuid == AndroidBleRadio.V2_NOTIFY_UUID
            }
            return false
        }

        override fun enableNotification(serviceUuid: UUID, characteristicUuid: UUID, cccdUuid: UUID): Boolean {
            operations.add("enableNotify:$characteristicUuid")
            callbacks.onDescriptorWrite(characteristicUuid, cccdUuid, BluetoothGatt.GATT_SUCCESS)
            return true
        }

        override fun writeCharacteristic(
            serviceUuid: UUID,
            characteristicUuid: UUID,
            value: ByteArray,
            writeKind: BleWriteKind
        ): Boolean {
            if (throwSecurityOnWrite) throw SecurityException("BLUETOOTH_CONNECT revoked")
            writeCallerThreads.add(Thread.currentThread())
            operations.add("write:$characteristicUuid:$writeKind")
            writes.add(Triple(characteristicUuid, writeKind, value.copyOf()))
            return true
        }

        override fun disconnect() {
            disconnected = true
            operations.add("disconnect")
        }

        override fun close() {
            closed = true
            operations.add("close")
        }
    }

    private class FakeDeviceHandle(
        override val hardwareAddress: String,
        override val name: String?,
        override val isBonded: Boolean = false,
        private val sessionFactory: (BleGattCallbacks) -> FakeGattSession = { FakeGattSession(it) }
    ) : BleDeviceHandle {
        val sessions = CopyOnWriteArrayList<FakeGattSession>()
        override fun connectGatt(callbacks: BleGattCallbacks): BleGattSession {
            val s = sessionFactory(callbacks)
            sessions.add(s)
            return s
        }
    }

    private class FakePlatformAdapter : BlePlatformAdapter {
        var supported = true
        var btOn = true
        var scanPerm = true
        var connectPerm = true
        val connected = mutableListOf<BleDeviceHandle>()
        val bonded = mutableListOf<BleDeviceHandle>()
        var lastScanServiceUuid: UUID? = null
        var activeScanCallbacks: BleScanCallbacks? = null
        var scanStartCount = 0
        var scanStopCount = 0

        override fun isBluetoothSupported(): Boolean = supported
        override fun isBluetoothOn(): Boolean = btOn
        override fun hasScanPermission(): Boolean = scanPerm
        override fun hasConnectPermission(): Boolean = connectPerm
        override fun connectedGattDevices(): List<BleDeviceHandle> = connected.toList()
        override fun bondedDevices(): List<BleDeviceHandle> = bonded.toList()

        override fun startLeScan(serviceUuid: UUID, callbacks: BleScanCallbacks): Boolean {
            scanStartCount += 1
            lastScanServiceUuid = serviceUuid
            activeScanCallbacks = callbacks
            return true
        }

        override fun stopLeScan(callbacks: BleScanCallbacks) {
            scanStopCount += 1
            if (activeScanCallbacks === callbacks) activeScanCallbacks = null
        }
    }

    private class RecordingCallback : BleRadioCallback {
        val events = CopyOnWriteArrayList<String>()
        val scanResults = CopyOnWriteArrayList<Triple<Long, String, ByteArray?>>()
        val packets = CopyOnWriteArrayList<Triple<Long, Int, ByteArray>>()
        val packetTimestamps = CopyOnWriteArrayList<Pair<Long, Int>>()
        var latch: CountDownLatch = CountDownLatch(0)

        fun expectEvents(count: Int): CountDownLatch {
            latch = CountDownLatch(count)
            return latch
        }

        private fun record(tag: String) {
            events.add(tag)
            latch.countDown()
        }

        override fun onScanResult(
            scanId: Long,
            peripheralId: String,
            name: String?,
            rssi: Int,
            manufacturerDataWithCompanyId: ByteArray?
        ) {
            scanResults.add(Triple(scanId, peripheralId, manufacturerDataWithCompanyId))
            record("scanResult:$scanId:$peripheralId")
        }

        override fun onScanFailed(scanId: Long, error: String) = record("scanFailed:$scanId:$error")
        override fun onScanThrottled(scanId: Long, retryAfterSeconds: Int) = record("scanThrottled:$scanId:$retryAfterSeconds")
        override fun onConnected(connGen: Long) = record("connected:$connGen")
        override fun onConnectFailed(connGen: Long, error: String) = record("connectFailed:$connGen:$error")
        override fun onDiscovered(connGen: Long) = record("discovered:$connGen")
        override fun onDiscoveryFailed(connGen: Long, error: String) = record("discoveryFailed:$connGen:$error")
        override fun onUnexpectedBonding(connGen: Long) = record("unexpectedBonding:$connGen")
        override fun onWriteCompleted(connGen: Long, opId: Long, error: String?) = record("writeCompleted:$connGen:$opId:${error ?: "ok"}")
        override fun onPacket(
            connGen: Long,
            channel: Int,
            bytes: ByteArray,
            receivedAtUnixMs: Long,
            utcOffsetSeconds: Int
        ) {
            packets.add(Triple(connGen, channel, bytes))
            packetTimestamps.add(receivedAtUnixMs to utcOffsetSeconds)
            record("packet:$connGen:$channel:${bytes.size}")
        }
        override fun onDisconnected(connGen: Long, reason: String?) = record("disconnected:$connGen:${reason ?: "clean"}")
        override fun onBluetoothStateChanged(isOn: Boolean) = record("bt:$isOn")
        override fun onPermissionRevoked() = record("permissionRevoked")
    }

    @Test
    fun scanPrependsCompanyIdConnectsLiveDeviceRequestsMtuDiscoversUartAndV2OnlyAndWritesInline() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val radio = AndroidBleRadio(platform = platform, identity = identity)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            val device = FakeDeviceHandle(hardwareAddress = "00:FF:00:FF:00:FF", name = "R09 synthetic")
            val scanLatch = cb.expectEvents(1)
            assertNull(radio.startScan(scanId = 1L))
            assertEquals(AndroidBleRadio.ADVERTISED_SERVICE_UUID, platform.lastScanServiceUuid)

            // Android's ScanRecord.getManufacturerSpecificData(0x1234) omits the 2 company-ID bytes.
            val androidPayload = byteArrayOf(0xFE.toByte(), 0xE7.toByte(), 0x11, 0x22, 0x33, 0x44, 0x55, 0x66)
            platform.activeScanCallbacks!!.onScanResult(device, "R09 synthetic", -49, androidPayload)
            assertTrue(scanLatch.await(3, TimeUnit.SECONDS))

            val (scanId, peripheralId, fullMfg) = cb.scanResults[0]
            assertEquals(1L, scanId)
            assertNotNull(fullMfg)
            // Must prepend 0x34, 0x12 little-endian company ID for Swift's RingAdvertisement.address.
            assertArrayEquals(
                byteArrayOf(0x34, 0x12, 0xFE.toByte(), 0xE7.toByte(), 0x11, 0x22, 0x33, 0x44, 0x55, 0x66),
                fullMfg
            )
            radio.stopScan(1L)

            // Connect using the live device captured from scan (never getRemoteDevice).
            val connLatch = cb.expectEvents(1)
            assertNull(radio.connect(connGen = 10L, peripheralId = peripheralId, timeoutMs = 45_000L))
            val session = device.sessions.single()
            session.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(connLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("connected:10"))

            // Discover: MTU request FIRST -> discoverServices -> UART notify -> V2 notify; never touches HID!
            val discLatch = cb.expectEvents(1)
            assertNull(radio.discover(connGen = 10L, timeoutMs = 45_000L))
            assertTrue(discLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("discovered:10"))

            val mtuIdx = session.operations.indexOf("requestMtu:517")
            val discIdx = session.operations.indexOf("discoverServices")
            val uartNotifyIdx = session.operations.indexOf("enableNotify:${AndroidBleRadio.UART_NOTIFY_UUID}")
            val v2NotifyIdx = session.operations.indexOf("enableNotify:${AndroidBleRadio.V2_NOTIFY_UUID}")
            assertTrue("MTU must be requested before discoverServices: ${session.operations}", mtuIdx in 0 until discIdx)
            assertTrue("UART notify must be enabled before V2 notify (one op at a time): ${session.operations}", discIdx < uartNotifyIdx && uartNotifyIdx < v2NotifyIdx)
            assertFalse("HID service 1812 must NEVER be touched", session.operations.any { it.contains("1812", ignoreCase = true) })

            // Write UART withoutResponse INLINE on caller's thread (no executor hop between onlyIf and writeCharacteristic!).
            val callerThread = Thread.currentThread()
            val uartBytes = ByteArray(16) { it.toByte() }
            val write1Latch = cb.expectEvents(1)
            assertNull(
                radio.write(
                    connGen = 10L,
                    opId = 1L,
                    characteristicUuid = AndroidBleRadio.UART_WRITE_UUID.toString(),
                    writeKind = BleWriteKind.WITHOUT_RESPONSE,
                    bytes = uartBytes,
                    timeoutMs = 10_000L
                )
            )
            assertEquals(
                "writeCharacteristic must run inline on caller's thread right after Swift's onlyIf",
                callerThread,
                session.writeCallerThreads[0]
            )
            assertEquals(BleWriteKind.WITHOUT_RESPONSE, session.writes[0].second)
            assertArrayEquals(uartBytes, session.writes[0].third)

            // Attempting a second write while op 1 is still in flight must be rejected (one op at a time).
            assertEquals(
                "operation_in_flight",
                radio.write(
                    connGen = 10L,
                    opId = 2L,
                    characteristicUuid = AndroidBleRadio.V2_WRITE_UUID.toString(),
                    writeKind = BleWriteKind.WITH_RESPONSE,
                    bytes = byteArrayOf(0xBC.toByte(), 0x27),
                    timeoutMs = 10_000L
                )
            )
            session.callbacks.onCharacteristicWrite(AndroidBleRadio.UART_WRITE_UUID, BluetoothGatt.GATT_SUCCESS)
            assertTrue(write1Latch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("writeCompleted:10:1:ok"))

            // Now V2 write WITH_RESPONSE succeeds and notifications preserve arrival order!
            val write2Latch = cb.expectEvents(3) // writeCompleted + 2 packets
            val v2Bytes = byteArrayOf(0xBC.toByte(), 0x27, 0x01, 0x00, 0xFF.toByte(), 0x00, 0xFF.toByte())
            assertNull(
                radio.write(
                    connGen = 10L,
                    opId = 2L,
                    characteristicUuid = AndroidBleRadio.V2_WRITE_UUID.toString(),
                    writeKind = BleWriteKind.WITH_RESPONSE,
                    bytes = v2Bytes,
                    timeoutMs = 10_000L
                )
            )
            assertEquals(BleWriteKind.WITH_RESPONSE, session.writes[1].second)
            session.callbacks.onCharacteristicWrite(AndroidBleRadio.V2_WRITE_UUID, BluetoothGatt.GATT_SUCCESS)
            val chunk1 = ByteArray(20) { 1 }
            val chunk2 = ByteArray(15) { 2 }
            session.callbacks.onCharacteristicChanged(AndroidBleRadio.V2_NOTIFY_UUID, chunk1)
            session.callbacks.onCharacteristicChanged(AndroidBleRadio.V2_NOTIFY_UUID, chunk2)
            assertTrue(write2Latch.await(3, TimeUnit.SECONDS))
            assertEquals(2, cb.packets.size)
            assertEquals(AndroidBleRadio.CHANNEL_V2, cb.packets[0].second)
            assertArrayEquals(chunk1, cb.packets[0].third)
            assertArrayEquals(chunk2, cb.packets[1].third)

            // Disconnect closes GATT and ignores subsequent late callbacks from connGen 10.
            val discOutLatch = cb.expectEvents(1)
            radio.disconnect(10L)
            assertTrue(discOutLatch.await(3, TimeUnit.SECONDS))
            assertTrue(session.disconnected && session.closed)

            val countBeforeLate = cb.packets.size
            session.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, ByteArray(16))
            // Drain executor to confirm late packet was dropped.
            val syncLatch = CountDownLatch(1)
            val drainPool = Executors.newSingleThreadExecutor()
            drainPool.shutdown()
            Thread.sleep(50)
            assertEquals("Late notifications from disconnected gen must be ignored", countBeforeLate, cb.packets.size)
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun mtuRefusedOrTimedOutStillProceedsToServiceDiscovery() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val radio = AndroidBleRadio(platform = platform, identity = identity)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            // Case A: requestMtu returns false -> immediately falls back to discoverServices and succeeds.
            val deviceRefused = FakeDeviceHandle("00:00:00:00:00:FF", "R09 A") {
                FakeGattSession(it, acceptMtu = false)
            }
            platform.bonded.add(deviceRefused)
            val idA = radio.queryState().heldDevices.single().peripheralId
            val c1 = cb.expectEvents(1)
            assertNull(radio.connect(1L, idA, 5_000L))
            deviceRefused.sessions.single().callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c1.await(3, TimeUnit.SECONDS))

            val d1 = cb.expectEvents(1)
            assertNull(radio.discover(1L, 5_000L))
            assertTrue(d1.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("discovered:1"))
            val disc1 = cb.expectEvents(1)
            radio.disconnect(1L)
            assertTrue(disc1.await(3, TimeUnit.SECONDS))

            // Case B: requestMtu never fires onMtuChanged -> MTU sub-timeout advances to discoverServices!
            val deviceSilentMtu = FakeDeviceHandle("00:00:00:00:FF:00", "R09 B") {
                FakeGattSession(it, acceptMtu = true, delayMtuForever = true)
            }
            platform.bonded.clear()
            platform.bonded.add(deviceSilentMtu)
            val idB = radio.queryState().heldDevices.single().peripheralId
            val c2 = cb.expectEvents(1)
            assertNull(radio.connect(2L, idB, 1_000L))
            deviceSilentMtu.sessions.single().callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c2.await(3, TimeUnit.SECONDS))

            val d2 = cb.expectEvents(1)
            assertNull(radio.discover(2L, 1_000L)) // MTU sub-timeout = 250ms, well below 1000ms discovery timeout!
            assertTrue("MTU timeout must fall back to discoverServices cleanly: ${cb.events}", d2.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("discovered:2"))
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun countsFiveScansInThirtySecondsAndHandlesOnScanFailed() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        var fakeClockMs = 10_000L
        val radio = AndroidBleRadio(platform = platform, identity = identity, clockMs = { fakeClockMs })
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            // 5 scan starts within 30s succeed.
            for (i in 1L..5L) {
                assertNull("Scan #$i should succeed", radio.startScan(i))
                radio.stopScan(i)
                fakeClockMs += 1_000L
            }
            // 6th scan start within 30s is immediately rejected with scan_throttled:<seconds>.
            val throttled = radio.startScan(6L)
            assertNotNull(throttled)
            assertTrue("Expected scan_throttled prefix, got $throttled", throttled!!.startsWith("scan_throttled:"))
            assertEquals("Throttled scan must not call platform.startLeScan", 5, platform.scanStartCount)

            // After 30s window elapses, scanning works again and handles onScanFailed cleanly.
            fakeClockMs += 31_000L
            assertNull(radio.startScan(7L))
            val failLatch = cb.expectEvents(1)
            platform.activeScanCallbacks!!.onScanFailed(AndroidBleRadio.SCAN_FAILED_SCANNING_TOO_FREQUENTLY)
            assertTrue(failLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("scanThrottled:7:30"))

            assertNull(radio.startScan(8L))
            val errLatch = cb.expectEvents(1)
            platform.activeScanCallbacks!!.onScanFailed(2)
            assertTrue(errLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("scanFailed:8:application_registration_failed"))
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun unexpectedBondingBluetoothOffAndPermissionRevocationAbortCleanly() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val radio = AndroidBleRadio(platform = platform, identity = identity)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            // 1. Initially unbonded ring starts bonding on its own -> immediately closes GATT & emits onUnexpectedBonding!
            val unbonded = FakeDeviceHandle("00:00:00:FF:00:00", "R09", isBonded = false)
            platform.connected.add(unbonded)
            val idUnbonded = radio.queryState().heldDevices.single().peripheralId
            val c1 = cb.expectEvents(1)
            assertNull(radio.connect(1L, idUnbonded, 10_000L))
            val s1 = unbonded.sessions.single()
            s1.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c1.await(3, TimeUnit.SECONDS))

            val bondLatch = cb.expectEvents(1)
            radio.onBondStateChanged("00:00:00:FF:00:00", BluetoothDevice.BOND_NONE, BluetoothDevice.BOND_BONDING)
            assertTrue(bondLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("unexpectedBonding:1"))
            assertTrue("Unexpected bonding must immediately disconnect & close GATT", s1.disconnected && s1.closed)

            // 2. Initially bonded ring stays connected normally (no false unexpectedBonding).
            val bonded = FakeDeviceHandle("00:00:FF:00:00:00", "R09 bonded", isBonded = true)
            platform.connected.clear()
            platform.connected.add(bonded)
            val idBonded = radio.queryState().heldDevices.single().peripheralId
            val c2 = cb.expectEvents(1)
            assertNull(radio.connect(2L, idBonded, 10_000L))
            val s2 = bonded.sessions.single()
            s2.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c2.await(3, TimeUnit.SECONDS))
            radio.onBondStateChanged("00:00:FF:00:00:00", BluetoothDevice.BOND_BONDED, BluetoothDevice.BOND_BONDED)
            assertFalse("Already-bonded ring must not trigger unexpectedBonding", s2.closed)

            // 3. Bluetooth turned off mid-connection closes GATT & emits bt:false.
            val btOffLatch = cb.expectEvents(1)
            platform.btOn = false
            radio.onBluetoothAdapterStateChanged(false)
            assertTrue(btOffLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("bt:false"))
            assertTrue(s2.disconnected && s2.closed)

            // 4. Permission revoked during write catches SecurityException & emits onPermissionRevoked.
            platform.btOn = true
            val c3 = cb.expectEvents(1)
            assertNull(radio.connect(3L, idBonded, 10_000L))
            val s3 = bonded.sessions.last()
            s3.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c3.await(3, TimeUnit.SECONDS))
            val d3 = cb.expectEvents(1)
            assertNull(radio.discover(3L, 10_000L))
            assertTrue(d3.await(3, TimeUnit.SECONDS))

            s3.throwSecurityOnWrite = true
            val permLatch = cb.expectEvents(1)
            assertEquals(
                "permission_denied",
                radio.write(3L, 1L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )
            assertTrue(permLatch.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("permissionRevoked"))
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun radioBridgeHostSerializesEventsAndForwardsPacketsCleanly() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val radio = AndroidBleRadio(platform = platform, identity = identity)
        val emittedEvents = CopyOnWriteArrayList<String>()
        val emittedPackets = CopyOnWriteArrayList<Triple<Long, Int, ByteArray>>()
        val emittedTimestamps = CopyOnWriteArrayList<Pair<Long, Int>>()
        val lastStateJson = AtomicReference<String>()
        val host = RadioBridgeHost(
            radio = radio,
            onStateJsonChanged = { lastStateJson.set(it) },
            emitEventToNative = { emittedEvents.add(it); true },
            emitPacketToNative = { gen, ch, bytes, tsMs, offsetSec ->
                emittedPackets.add(Triple(gen, ch, bytes))
                emittedTimestamps.add(tsMs to offsetSec)
                true
            }
        )
        try {
            val stateJson = host.queryStateJson()
            assertTrue(stateJson.contains("\"bluetoothSupported\":true"))
            assertTrue(stateJson.contains("\"phoneBindingTag\":"))
            host.onStateChanged("{\"ok\":true}")
            assertEquals("{\"ok\":true}", lastStateJson.get())
            host.onPacket(9L, AndroidBleRadio.CHANNEL_UART, byteArrayOf(1, 2, 3), 1_794_895_199_900L, -21_600)
            assertEquals(1, emittedPackets.size)
            assertEquals(9L, emittedPackets[0].first)
            assertEquals(1_794_895_199_900L to -21_600, emittedTimestamps[0])
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun earlyConnectionCallbacksBeforeConnectGattReturnsArePreservedForSuccessAndFailure() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val exec = Executors.newSingleThreadScheduledExecutor()
        val radio = AndroidBleRadio(platform = platform, identity = identity, radioExecutor = exec)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            // Case 1: STATE_CONNECTED fires and drains on radioExecutor BEFORE connectGatt() returns!
            val earlySuccessDevice = object : BleDeviceHandle {
                override val hardwareAddress = "00:00:00:00:00:FF"
                override val name = "R09 fast"
                override val isBonded = true
                var session: FakeGattSession? = null
                override fun connectGatt(callbacks: BleGattCallbacks): BleGattSession {
                    val s = FakeGattSession(callbacks)
                    session = s
                    callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
                    // Wait for radioExecutor to have already processed the early callback BEFORE returning s!
                    val drain = CountDownLatch(1)
                    exec.execute { drain.countDown() }
                    assertTrue(drain.await(3, TimeUnit.SECONDS))
                    return s
                }
            }
            platform.bonded.add(earlySuccessDevice)
            val id1 = radio.queryState().heldDevices.single().peripheralId
            val c1 = cb.expectEvents(1)
            assertNull(radio.connect(1L, id1, 5_000L))
            assertTrue("Early STATE_CONNECTED must be replayed once session is installed: ${cb.events}", c1.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("connected:1"))

            // Subsequent discovery MUST succeed (not return "not_connected").
            val d1 = cb.expectEvents(1)
            assertNull(radio.discover(1L, 5_000L))
            assertTrue(d1.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("discovered:1"))
            val disc1 = cb.expectEvents(1)
            radio.disconnect(1L)
            assertTrue(disc1.await(3, TimeUnit.SECONDS))

            // Case 2: Immediate failure (status 133) fires and drains BEFORE connectGatt() returns!
            val earlyFailDevice = object : BleDeviceHandle {
                override val hardwareAddress = "00:00:00:00:FF:00"
                override val name = "R09 fast-fail"
                override val isBonded = false
                var session: FakeGattSession? = null
                override fun connectGatt(callbacks: BleGattCallbacks): BleGattSession {
                    val s = FakeGattSession(callbacks)
                    session = s
                    callbacks.onConnectionStateChange(133, BluetoothProfile.STATE_DISCONNECTED)
                    val drain = CountDownLatch(1)
                    exec.execute { drain.countDown() }
                    assertTrue(drain.await(3, TimeUnit.SECONDS))
                    return s
                }
            }
            platform.bonded.clear()
            platform.bonded.add(earlyFailDevice)
            val id2 = radio.queryState().heldDevices.single().peripheralId
            val c2 = cb.expectEvents(1)
            assertNull(radio.connect(2L, id2, 5_000L))
            assertTrue("Early connect failure must be replayed once session is installed: ${cb.events}", c2.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("connectFailed:2:gatt_status_133"))
            assertTrue("Session must be closed after early connect failure", earlyFailDevice.session!!.closed)
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun disconnectDrainsQueuedPacketsInOrderBeforeRetiringGeneration() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val exec = Executors.newSingleThreadScheduledExecutor()
        val radio = AndroidBleRadio(platform = platform, identity = identity, radioExecutor = exec)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            val dev = FakeDeviceHandle("00:FF:00:FF:00:FF", "R09 drain")
            platform.connected.add(dev)
            val id = radio.queryState().heldDevices.single().peripheralId
            val c1 = cb.expectEvents(1)
            assertNull(radio.connect(7L, id, 5_000L))
            val session = dev.sessions.single()
            session.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c1.await(3, TimeUnit.SECONDS))

            // Pause radioExecutor, enqueue a late 0x81 clock rejection packet, call disconnect(7L), then resume.
            val entered = CountDownLatch(1)
            val release = CountDownLatch(1)
            exec.execute {
                entered.countDown()
                release.await(5, TimeUnit.SECONDS)
            }
            assertTrue(entered.await(3, TimeUnit.SECONDS))

            val bothLatch = cb.expectEvents(2) // packet + disconnected
            val reject0x81 = ByteArray(16).apply { this[0] = 0x81.toByte() }
            session.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, reject0x81)
            radio.disconnect(7L)
            release.countDown()

            assertTrue("Queued 0x81 packet and disconnect must both arrive: ${cb.events}", bothLatch.await(3, TimeUnit.SECONDS))
            val pktIdx = cb.events.indexOf("packet:7:0:16")
            val discIdx = cb.events.indexOf("disconnected:7:clean")
            assertTrue("Queued 0x81 packet must arrive strictly BEFORE disconnect: ${cb.events}", pktIdx in 0 until discIdx)
            assertEquals(0x81.toByte(), cb.packets.single().third[0])
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun platformExceptionsReturnFixedErrorCodesWithoutLeakingNamesOrAddresses() {
        val platform = object : BlePlatformAdapter {
            override fun isBluetoothSupported() = true
            override fun isBluetoothOn() = true
            override fun hasScanPermission() = true
            override fun hasConnectPermission() = true
            override fun connectedGattDevices() = listOf(throwingDevice)
            override fun bondedDevices() = emptyList<BleDeviceHandle>()
            override fun startLeScan(serviceUuid: UUID, callbacks: BleScanCallbacks): Boolean {
                throw IllegalStateException("Scan failed for R09-SECRET 00:FF:00:FF:00:FF")
            }
            override fun stopLeScan(callbacks: BleScanCallbacks) {}
            val throwingDevice = object : BleDeviceHandle {
                override val hardwareAddress = "00:FF:00:FF:00:FF"
                override val name = "R09-SECRET"
                override val isBonded = false
                override fun connectGatt(callbacks: BleGattCallbacks): BleGattSession {
                    throw RuntimeException("connectGatt failed on R09-SECRET 00:FF:00:FF:00:FF")
                }
            }
        }
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val radio = AndroidBleRadio(platform = platform, identity = identity)
        try {
            val scanErr = radio.startScan(1L)
            assertEquals("scan_start_failed", scanErr)

            val id = radio.queryState().heldDevices.single().peripheralId
            val connErr = radio.connect(1L, id, 5_000L)
            assertEquals("connect_failed", connErr)
        } finally {
            radio.shutdown()
        }

        // Also test discoverServices() and writeCharacteristic() throwing exceptions with ring details.
        val platform2 = FakePlatformAdapter()
        val radio2 = AndroidBleRadio(platform = platform2, identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend()))
        val cb2 = RecordingCallback()
        radio2.setCallback(cb2)
        try {
            var failDiscover = true
            var failWrite = false
            val dev = FakeDeviceHandle("00:00:FF:00:00:FF", "R09-SECRET") { callbacks ->
                object : FakeGattSession(callbacks, acceptMtu = false) {
                    override fun discoverServices(): Boolean {
                        if (failDiscover) throw RuntimeException("discover boom R09-SECRET 00:00:FF:00:00:FF")
                        return super.discoverServices()
                    }
                    override fun writeCharacteristic(
                        serviceUuid: UUID,
                        characteristicUuid: UUID,
                        value: ByteArray,
                        writeKind: BleWriteKind
                    ): Boolean {
                        if (failWrite) throw RuntimeException("write boom R09-SECRET 00:00:FF:00:00:FF")
                        return super.writeCharacteristic(serviceUuid, characteristicUuid, value, writeKind)
                    }
                }
            }
            platform2.connected.add(dev)
            val id = radio2.queryState().heldDevices.single().peripheralId
            val c1 = cb2.expectEvents(1)
            assertNull(radio2.connect(1L, id, 5_000L))
            dev.sessions.single().callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c1.await(3, TimeUnit.SECONDS))

            assertEquals("discover_failed", radio2.discover(1L, 5_000L))

            failDiscover = false
            val d1 = cb2.expectEvents(1)
            assertNull(radio2.discover(1L, 5_000L))
            assertTrue(d1.await(3, TimeUnit.SECONDS))

            failWrite = true
            assertEquals(
                "write_failed",
                radio2.write(1L, 1L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )
        } finally {
            radio2.shutdown()
        }
    }

    @Test
    fun mismatchedWriteCharacteristicCallbackIsIgnoredAndWriteTimeoutClearsMarkerPromptly() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val radio = AndroidBleRadio(platform = platform, identity = identity)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            val dev = FakeDeviceHandle("00:FF:00:00:FF:00", "R09 write-checks")
            platform.connected.add(dev)
            val id = radio.queryState().heldDevices.single().peripheralId
            val c1 = cb.expectEvents(1)
            assertNull(radio.connect(1L, id, 5_000L))
            val session = dev.sessions.single()
            session.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c1.await(3, TimeUnit.SECONDS))
            val d1 = cb.expectEvents(1)
            assertNull(radio.discover(1L, 5_000L))
            assertTrue(d1.await(3, TimeUnit.SECONDS))

            // Start a V2 write (opId = 1).
            assertNull(
                radio.write(1L, 1L, AndroidBleRadio.V2_WRITE_UUID.toString(), BleWriteKind.WITH_RESPONSE, byteArrayOf(0xBC.toByte(), 0x27), 5_000L)
            )
            // Inject a stale/duplicate UART onCharacteristicWrite -> must NOT finish the pending V2 write!
            session.callbacks.onCharacteristicWrite(AndroidBleRadio.UART_WRITE_UUID, BluetoothGatt.GATT_SUCCESS)
            Thread.sleep(50)
            assertEquals(
                "Pending V2 write must still block another op after mismatched UART callback",
                "operation_in_flight",
                radio.write(1L, 2L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )

            // Now deliver the matching V2 write callback -> completes cleanly!
            val w1 = cb.expectEvents(1)
            session.callbacks.onCharacteristicWrite(AndroidBleRadio.V2_WRITE_UUID, BluetoothGatt.GATT_SUCCESS)
            assertTrue(w1.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("writeCompleted:1:1:ok"))

            // Small #4 + Round 3 Small #2: write timeout uses exact timeoutMs (150ms), delivers any
            // already-queued packets first, then retires and closes the session so a late callback
            // from write 1 can NEVER finish a later write on the same characteristic.
            val timeoutAndDisconnectLatch = cb.expectEvents(3) // packet + writeCompleted + disconnected
            val startMs = System.nanoTime() / 1_000_000L
            assertNull(
                radio.write(1L, 2L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 150L)
            )
            val actFrame = ByteArray(16).apply { this[0] = 0x43.toByte() }
            session.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, actFrame)
            assertTrue("Expected queued packet + write_timed_out + disconnected: ${cb.events}", timeoutAndDisconnectLatch.await(1, TimeUnit.SECONDS))
            val elapsedMs = (System.nanoTime() / 1_000_000L) - startMs
            assertTrue("Expected write timeout near 150ms (not +2s grace), got ${elapsedMs}ms", elapsedMs < 1_000L)
            val pktIdx = cb.events.indexOf("packet:1:0:16")
            val toIdx = cb.events.indexOf("writeCompleted:1:2:write_timed_out")
            val discIdx = cb.events.indexOf("disconnected:1:write_timed_out")
            assertTrue("Queued packet must arrive BEFORE write timeout retires session: ${cb.events}", pktIdx in 0 until toIdx)
            assertTrue("Disconnect must follow write_timed_out: ${cb.events}", discIdx > toIdx)
            assertTrue("Timed-out GATT session must be disconnected and closed", session.disconnected && session.closed)

            // Reusing the retired connection must fail immediately (never sends a second write on it).
            assertEquals(
                "not_connected",
                radio.write(1L, 3L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )

            // A fresh connection (gen 2) starts cleanly and a late callback from gen 1 cannot finish gen 2's write!
            val c2 = cb.expectEvents(1)
            assertNull(radio.connect(2L, id, 5_000L))
            val session2 = dev.sessions.last()
            session2.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c2.await(3, TimeUnit.SECONDS))
            val d2 = cb.expectEvents(1)
            assertNull(radio.discover(2L, 5_000L))
            assertTrue(d2.await(3, TimeUnit.SECONDS))
            assertNull(
                radio.write(2L, 4L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )
            // Late completion from timed-out session 1 MUST NOT complete session 2's write!
            session.callbacks.onCharacteristicWrite(AndroidBleRadio.UART_WRITE_UUID, BluetoothGatt.GATT_SUCCESS)
            Thread.sleep(50)
            assertFalse("Late callback from timed-out gen 1 must never complete gen 2 write", cb.events.contains("writeCompleted:2:4:ok"))
            val w2 = cb.expectEvents(1)
            session2.callbacks.onCharacteristicWrite(AndroidBleRadio.UART_WRITE_UUID, BluetoothGatt.GATT_SUCCESS)
            assertTrue(w2.await(3, TimeUnit.SECONDS))
            assertTrue(cb.events.contains("writeCompleted:2:4:ok"))
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun bluetoothOffAndUnexpectedBondingBlockWritesImmediatelyWhileDrainingQueuedPacketsInOrder() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val exec = Executors.newSingleThreadScheduledExecutor()
        val radio = AndroidBleRadio(platform = platform, identity = identity, radioExecutor = exec)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            // Case 1: Bluetooth off while 4 valid 0x43 frames + 0x81 are already queued on radioExecutor.
            val dev1 = FakeDeviceHandle("FF:00:FF:00:FF:00", "R09 drain-bt", isBonded = true)
            platform.connected.add(dev1)
            val id1 = radio.queryState().heldDevices.single().peripheralId
            val c1 = cb.expectEvents(1)
            assertNull(radio.connect(1L, id1, 5_000L))
            val s1 = dev1.sessions.single()
            s1.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c1.await(3, TimeUnit.SECONDS))
            val d1 = cb.expectEvents(1)
            assertNull(radio.discover(1L, 5_000L))
            assertTrue(d1.await(3, TimeUnit.SECONDS))

            val entered1 = CountDownLatch(1)
            val release1 = CountDownLatch(1)
            exec.execute {
                entered1.countDown()
                release1.await(5, TimeUnit.SECONDS)
            }
            assertTrue(entered1.await(3, TimeUnit.SECONDS))

            val btEvents = cb.expectEvents(6) // 4x 0x43 + 0x81 + bt:false
            for (i in 0 until 4) {
                val frame = ByteArray(16).apply { this[0] = 0x43.toByte(); this[1] = i.toByte() }
                s1.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, frame)
            }
            val rej1 = ByteArray(16).apply { this[0] = 0x81.toByte() }
            s1.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, rej1)

            // Trigger Bluetooth off (still holding platform.btOn=true momentarily to prove writesBlocked blocks even before adapter query flips!).
            radio.onBluetoothAdapterStateChanged(false)
            assertTrue("GATT must be closed immediately on Bluetooth off", s1.disconnected && s1.closed)
            assertEquals(
                "New writes must be blocked immediately on Bluetooth off",
                "not_connected",
                radio.write(1L, 10L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )
            assertTrue("Blocked write must not hit GATT", s1.writes.isEmpty())

            release1.countDown()
            assertTrue("All 5 queued packets + bt:false must arrive: ${cb.events}", btEvents.await(3, TimeUnit.SECONDS))
            val btIdx = cb.events.indexOf("bt:false")
            val btPktIndices = cb.events.indices.filter { cb.events[it] == "packet:1:0:16" }
            assertEquals("All 5 already-queued packets must survive Bluetooth off: ${cb.events}", 5, btPktIndices.size)
            assertTrue("Every queued packet must arrive strictly BEFORE bt:false: ${cb.events}", btPktIndices.all { it < btIdx })
            assertEquals(listOf<Byte>(0x43, 0x43, 0x43, 0x43, 0x81.toByte()), cb.packets.map { it.third[0] })

            // Case 2: Unexpected bonding while 4 valid 0x43 frames + 0x81 are already queued on radioExecutor.
            cb.events.clear()
            cb.packets.clear()
            val dev2 = FakeDeviceHandle("FF:FF:00:00:FF:00", "R09 drain-bond", isBonded = false)
            platform.connected.clear()
            platform.connected.add(dev2)
            val id2 = radio.queryState().heldDevices.single().peripheralId
            val c2 = cb.expectEvents(1)
            assertNull(radio.connect(2L, id2, 5_000L))
            val s2 = dev2.sessions.single()
            s2.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c2.await(3, TimeUnit.SECONDS))
            val d2 = cb.expectEvents(1)
            assertNull(radio.discover(2L, 5_000L))
            assertTrue(d2.await(3, TimeUnit.SECONDS))

            val entered2 = CountDownLatch(1)
            val release2 = CountDownLatch(1)
            exec.execute {
                entered2.countDown()
                release2.await(5, TimeUnit.SECONDS)
            }
            assertTrue(entered2.await(3, TimeUnit.SECONDS))

            val bondEvents = cb.expectEvents(6) // 4x 0x43 + 0x81 + unexpectedBonding:2
            for (i in 0 until 4) {
                val frame = ByteArray(16).apply { this[0] = 0x43.toByte(); this[1] = i.toByte() }
                s2.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, frame)
            }
            val rej2 = ByteArray(16).apply { this[0] = 0x81.toByte() }
            s2.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, rej2)

            radio.onBondStateChanged("FF:FF:00:00:FF:00", BluetoothDevice.BOND_NONE, BluetoothDevice.BOND_BONDING)
            assertTrue("GATT must be closed immediately on unexpected bonding", s2.disconnected && s2.closed)
            assertEquals(
                "New writes must be blocked immediately on unexpected bonding",
                "not_connected",
                radio.write(2L, 20L, AndroidBleRadio.UART_WRITE_UUID.toString(), BleWriteKind.WITHOUT_RESPONSE, ByteArray(16), 5_000L)
            )
            assertTrue("Blocked write must not hit GATT", s2.writes.isEmpty())

            release2.countDown()
            assertTrue("All 5 queued packets + unexpectedBonding must arrive: ${cb.events}", bondEvents.await(3, TimeUnit.SECONDS))
            val bondIdx = cb.events.indexOf("unexpectedBonding:2")
            val bondPktIndices = cb.events.indices.filter { cb.events[it] == "packet:2:0:16" }
            assertEquals("All 5 already-queued packets must survive unexpected bonding: ${cb.events}", 5, bondPktIndices.size)
            assertTrue("Every queued packet must arrive strictly BEFORE unexpectedBonding: ${cb.events}", bondPktIndices.all { it < bondIdx })
            assertEquals(listOf<Byte>(0x43, 0x43, 0x43, 0x43, 0x81.toByte()), cb.packets.map { it.third[0] })
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun earlyUnexpectedBondingBeforeConnectGattReturnsClosesSessionAndNeverReportsConnected() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val exec = Executors.newSingleThreadScheduledExecutor()
        val radio = AndroidBleRadio(platform = platform, identity = identity, radioExecutor = exec)
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            // Codex 8 exact reproduction: unbonded stand-in fires CONNECTED and then BOND_BONDING
            // for its own address BEFORE connectGatt() returns.
            val earlyBondDevice = object : BleDeviceHandle {
                override val hardwareAddress = "00:FF:FF:00:FF:00"
                override val name = "R09 early-bond"
                override val isBonded = false
                var session: FakeGattSession? = null
                override fun connectGatt(callbacks: BleGattCallbacks): BleGattSession {
                    val s = FakeGattSession(callbacks)
                    session = s
                    callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
                    val drain = CountDownLatch(1)
                    exec.execute { drain.countDown() }
                    assertTrue(drain.await(3, TimeUnit.SECONDS))
                    radio.onBondStateChanged(hardwareAddress, BluetoothDevice.BOND_NONE, BluetoothDevice.BOND_BONDING)
                    return s
                }
            }
            platform.connected.add(earlyBondDevice)
            val id = radio.queryState().heldDevices.single().peripheralId
            val bondLatch = cb.expectEvents(1)
            assertNull(radio.connect(1L, id, 5_000L))
            assertTrue("Expected onUnexpectedBonding after connectGatt returns: ${cb.events}", bondLatch.await(3, TimeUnit.SECONDS))

            // Drain executor once more to make sure no deferred onConnected ever arrives.
            val drainEnd = CountDownLatch(1)
            exec.execute { drainEnd.countDown() }
            assertTrue(drainEnd.await(3, TimeUnit.SECONDS))

            assertTrue("Returned GATT session must be disconnected and closed", earlyBondDevice.session!!.disconnected && earlyBondDevice.session!!.closed)
            assertTrue("Expected unexpectedBonding:1 in ${cb.events}", cb.events.contains("unexpectedBonding:1"))
            assertFalse("Deferred CONNECTED must NEVER be reported when early bonding occurred: ${cb.events}", cb.events.contains("connected:1"))
            assertEquals("Discovery must not start after early bonding abort", "not_connected", radio.discover(1L, 5_000L))
        } finally {
            radio.shutdown()
        }
    }

    @Test
    fun packetReceiptTimestampIsCapturedBeforeRadioExecutorAcrossMidnight() {
        val platform = FakePlatformAdapter()
        val identity = AndroidKeyStoreIdentity(backend = InMemoryKeyBackend())
        val exec = Executors.newSingleThreadScheduledExecutor()
        // Controlled clock starts at 2026-11-16 23:59:59.900 UTC-06, then jumps past midnight before executor drains.
        val beforeMidnightMs = 1_794_895_199_900L
        val afterMidnightMs = 1_794_895_202_000L
        val clockRef = AtomicLong(beforeMidnightMs)
        val radio = AndroidBleRadio(
            platform = platform,
            identity = identity,
            wallClockProvider = { clockRef.get() to -21_600 },
            radioExecutor = exec
        )
        val cb = RecordingCallback()
        radio.setCallback(cb)
        try {
            val dev = FakeDeviceHandle("00:FF:00:FF:FF:00", "R09 midnight", isBonded = true)
            platform.connected.add(dev)
            val id = radio.queryState().heldDevices.single().peripheralId
            val c = cb.expectEvents(1)
            assertNull(radio.connect(1L, id, 5_000L))
            val session = dev.sessions.single()
            session.callbacks.onConnectionStateChange(BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
            assertTrue(c.await(3, TimeUnit.SECONDS))

            // Hold radioExecutor busy while the packet arrives at 23:59:59.900.
            val entered = CountDownLatch(1)
            val release = CountDownLatch(1)
            exec.execute {
                entered.countDown()
                release.await(5, TimeUnit.SECONDS)
            }
            assertTrue(entered.await(3, TimeUnit.SECONDS))

            val pktLatch = cb.expectEvents(1)
            val frame = ByteArray(16).apply { this[0] = 0x43.toByte() }
            session.callbacks.onCharacteristicChanged(AndroidBleRadio.UART_NOTIFY_UUID, frame)
            // Advance clock past midnight BEFORE releasing the executor queue!
            clockRef.set(afterMidnightMs)
            release.countDown()

            assertTrue("Expected packet delivery after releasing executor", pktLatch.await(3, TimeUnit.SECONDS))
            assertEquals(listOf(beforeMidnightMs to -21_600), cb.packetTimestamps)
        } finally {
            radio.shutdown()
        }
    }
}
