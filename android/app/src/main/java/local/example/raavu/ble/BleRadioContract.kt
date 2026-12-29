package local.example.raavu.ble

/**
 * Kotlin radio-only BLE contract for Part 2.
 *
 * Responsibilities:
 * - Kotlin performs ONLY radio work: scan (service FEE7), connect without bonding using the
 *   live `BluetoothDevice` from the scan or system lists (never `getRemoteDevice(String)`),
 *   request MTU once then discover services (inspecting ONLY UART + V2 services and never
 *   touching HID or other services), enable both notifications sequentially, write guarded
 *   bytes inline in the named write kind right after Swift evaluates `onlyIf`, and disconnect.
 * - One GATT operation at a time, each with a time limit never shorter than Swift's; late
 *   callbacks from an earlier connection generation (`connGen`) are ignored.
 * - Every BLE `BluetoothDevice` is mapped to a phone-bound `peripheralID` UUID via a
 *   non-exportable AndroidKeyStore HMAC-SHA256 key (`PhoneRingIdentity`). When reading the
 *   key fails transiently, Raavu refuses to connect without creating a replacement key; only
 *   when the alias is genuinely absent is a new key created.
 */
enum class BleWriteKind {
    WITHOUT_RESPONSE,
    WITH_RESPONSE
}

data class HeldBleDevice(
    val peripheralId: String,
    val name: String?,
    val isConnected: Boolean,
    val isBonded: Boolean
)

data class RadioStateSnapshot(
    val bluetoothSupported: Boolean,
    val bluetoothOn: Boolean,
    val scanPermissionGranted: Boolean,
    val connectPermissionGranted: Boolean,
    val phoneBindingTag: String?,
    val phoneIdentityError: String? = null,
    val heldDevices: List<HeldBleDevice>
)

sealed class PhoneIdentityStatus {
    data class Available(val bindingTag: String) : PhoneIdentityStatus()
    data class Unavailable(val reason: String) : PhoneIdentityStatus()
}

interface PhoneRingIdentity {
    /**
     * Checks this phone's non-exportable AndroidKeyStore key without replacing an unreadable key.
     */
    fun status(): PhoneIdentityStatus

    /**
     * Derives a deterministic RFC 4122 Version 5 UUID for a canonical hardware BLE address on
     * this phone, or null if the address is invalid or the keystore identity is unavailable.
     */
    fun peripheralIdForAddress(hardwareAddress: String): String?
}

interface BleRadioCallback {
    fun onScanResult(
        scanId: Long,
        peripheralId: String,
        name: String?,
        rssi: Int,
        manufacturerDataWithCompanyId: ByteArray?
    )

    fun onScanFailed(scanId: Long, error: String)
    fun onScanThrottled(scanId: Long, retryAfterSeconds: Int)
    fun onConnected(connGen: Long)
    fun onConnectFailed(connGen: Long, error: String)
    fun onDiscovered(connGen: Long)
    fun onDiscoveryFailed(connGen: Long, error: String)
    fun onUnexpectedBonding(connGen: Long)
    fun onWriteCompleted(connGen: Long, opId: Long, error: String?)
    fun onPacket(
        connGen: Long,
        channel: Int,
        bytes: ByteArray,
        receivedAtUnixMs: Long = -1L,
        utcOffsetSeconds: Int = 0
    )
    fun onDisconnected(connGen: Long, reason: String?)
    fun onBluetoothStateChanged(isOn: Boolean)
    fun onPermissionRevoked()
}

interface BleRadio {
    fun setCallback(callback: BleRadioCallback?)
    fun queryState(): RadioStateSnapshot
    fun startScan(scanId: Long): String?
    fun stopScan(scanId: Long)
    fun connect(connGen: Long, peripheralId: String, timeoutMs: Long): String?
    fun discover(connGen: Long, timeoutMs: Long): String?

    /**
     * Must call `BluetoothGatt.writeCharacteristic(...)` inline on the calling thread (no executor
     * hop and no waiting for another op) so Swift's `onlyIf` check holds at the exact moment bytes
     * are handed to Android's Bluetooth stack.
     */
    fun write(
        connGen: Long,
        opId: Long,
        characteristicUuid: String,
        writeKind: BleWriteKind,
        bytes: ByteArray,
        timeoutMs: Long
    ): String?

    fun disconnect(connGen: Long)
}
