package local.example.raavu.ble

/**
 * Kotlin radio-only BLE contract for Part 2.
 *
 * Responsibilities:
 * - Kotlin performs ONLY radio work: scan (service FEE7), connect without bonding, discover
 *   UART + V2 services only, enable both notifications, write guarded bytes in the named write
 *   kind, and disconnect.
 * - One GATT operation at a time, each with a time limit; late callbacks from an earlier
 *   connection generation (`connGen`) are ignored.
 * - Every BLE `BluetoothDevice` is mapped to a phone-bound `peripheralID` UUID via an
 *   AndroidKeyStore HMAC-SHA256 key (`PhoneRingIdentity`), so raw hardware MACs never leave
 *   the radio layer and copied app files on another phone refuse to connect (promise R3).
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
    val heldDevices: List<HeldBleDevice>
)

interface PhoneRingIdentity {
    /**
     * Stable fingerprint of this phone's non-exportable AndroidKeyStore key, or null if
     * the keystore identity is unavailable (causing sync to refuse connecting).
     */
    fun phoneBindingTag(): String?

    /**
     * Derives a deterministic RFC 4122 UUID for a canonical hardware BLE address on this phone,
     * or null if the address is invalid or the keystore identity is unavailable.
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
    fun onConnected(connGen: Long)
    fun onConnectFailed(connGen: Long, error: String)
    fun onDiscovered(connGen: Long)
    fun onDiscoveryFailed(connGen: Long, error: String)
    fun onWriteCompleted(connGen: Long, opId: Long, error: String?)
    fun onPacket(connGen: Long, channel: Int, bytes: ByteArray)
    fun onDisconnected(connGen: Long, reason: String?)
    fun onBluetoothStateChanged(isOn: Boolean)
    fun onPermissionRevoked()
}

interface BleRadio {
    fun setCallback(callback: BleRadioCallback?)
    fun queryState(): RadioStateSnapshot
    fun startScan(scanId: Long): String?
    fun stopScan(scanId: Long)
    fun connect(connGen: Long, peripheralId: String): String?
    fun discover(connGen: Long): String?
    fun write(
        connGen: Long,
        opId: Long,
        characteristicUuid: String,
        writeKind: BleWriteKind,
        bytes: ByteArray
    ): String?

    fun disconnect(connGen: Long)
}
