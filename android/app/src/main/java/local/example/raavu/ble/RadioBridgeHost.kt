package local.example.raavu.ble

import local.example.raavu.engine.NativeEngine
import org.json.JSONArray
import org.json.JSONObject
import java.util.Base64

/**
 * Plain JNI callback host kept alive via a GlobalRef in `libRaavuEngineJNI.so` (`JNIRadioTransport`).
 *
 * Methods here are invoked directly from Swift via `CallObjectMethodA` / `CallVoidMethodA` and
 * preserved verbatim in `proguard-rules.pro`. Never logs ring names or addresses.
 */
class RadioBridgeHost(
    private val radio: BleRadio,
    private val onStateJsonChanged: (String) -> Unit,
    private val emitEventToNative: (String) -> Boolean = { NativeEngine.nativeOnRadioEvent(it) },
    private val emitPacketToNative: (Long, Int, ByteArray, Long, Int) -> Boolean = { gen, ch, bytes, receivedMs, offsetSec ->
        NativeEngine.nativeOnRadioPacket(gen, ch, bytes, receivedMs, offsetSec)
    }
) : BleRadioCallback {
    init {
        radio.setCallback(this)
    }

    // MARK: - Swift -> Kotlin JNI upcalls (signatures match EngineJNI.swift)

    fun queryStateJson(): String {
        val snap = radio.queryState()
        val heldArr = JSONArray()
        for (device in snap.heldDevices) {
            heldArr.put(
                JSONObject().apply {
                    put("peripheralId", device.peripheralId)
                    put("name", device.name ?: JSONObject.NULL)
                    put("isConnected", device.isConnected)
                    put("isBonded", device.isBonded)
                }
            )
        }
        return JSONObject().apply {
            put("bluetoothSupported", snap.bluetoothSupported)
            put("bluetoothOn", snap.bluetoothOn)
            put("scanPermissionGranted", snap.scanPermissionGranted)
            put("connectPermissionGranted", snap.connectPermissionGranted)
            put("phoneBindingTag", snap.phoneBindingTag ?: JSONObject.NULL)
            put("phoneIdentityError", snap.phoneIdentityError ?: JSONObject.NULL)
            put("heldDevices", heldArr)
        }.toString()
    }

    fun startScan(scanId: Long): String? = radio.startScan(scanId)

    fun stopScan(scanId: Long) = radio.stopScan(scanId)

    fun connect(connGen: Long, peripheralId: String, timeoutMs: Long): String? =
        radio.connect(connGen, peripheralId, timeoutMs)

    fun discover(connGen: Long, timeoutMs: Long): String? =
        radio.discover(connGen, timeoutMs)

    fun write(
        connGen: Long,
        opId: Long,
        characteristicUuid: String,
        writeKind: String,
        bytes: ByteArray,
        timeoutMs: Long
    ): String? {
        val kind = if (writeKind == "withoutResponse") {
            BleWriteKind.WITHOUT_RESPONSE
        } else {
            BleWriteKind.WITH_RESPONSE
        }
        return radio.write(connGen, opId, characteristicUuid, kind, bytes, timeoutMs)
    }

    fun disconnect(connGen: Long) = radio.disconnect(connGen)

    fun onStateChanged(statusJson: String) {
        onStateJsonChanged(statusJson)
    }

    // MARK: - Kotlin BleRadioCallback -> Swift native downcalls

    override fun onScanResult(
        scanId: Long,
        peripheralId: String,
        name: String?,
        rssi: Int,
        manufacturerDataWithCompanyId: ByteArray?
    ) {
        val b64 = manufacturerDataWithCompanyId?.let { Base64.getEncoder().encodeToString(it) }
        val json = JSONObject().apply {
            put("type", "scanResult")
            put("scanId", scanId)
            put("peripheralId", peripheralId)
            put("name", name ?: JSONObject.NULL)
            put("rssi", rssi)
            put("manufacturerDataBase64", b64 ?: JSONObject.NULL)
        }.toString()
        emitEventToNative(json)
    }

    override fun onScanFailed(scanId: Long, error: String) {
        val json = JSONObject().apply {
            put("type", "scanFailed")
            put("scanId", scanId)
            put("error", error)
        }.toString()
        emitEventToNative(json)
    }

    override fun onScanThrottled(scanId: Long, retryAfterSeconds: Int) {
        val json = JSONObject().apply {
            put("type", "scanThrottled")
            put("scanId", scanId)
            put("retryAfterSeconds", retryAfterSeconds)
        }.toString()
        emitEventToNative(json)
    }

    override fun onConnected(connGen: Long) {
        emitEventToNative(JSONObject().apply {
            put("type", "connected")
            put("connGen", connGen)
        }.toString())
    }

    override fun onConnectFailed(connGen: Long, error: String) {
        emitEventToNative(JSONObject().apply {
            put("type", "connectFailed")
            put("connGen", connGen)
            put("error", error)
        }.toString())
    }

    override fun onDiscovered(connGen: Long) {
        emitEventToNative(JSONObject().apply {
            put("type", "discovered")
            put("connGen", connGen)
        }.toString())
    }

    override fun onDiscoveryFailed(connGen: Long, error: String) {
        emitEventToNative(JSONObject().apply {
            put("type", "discoveryFailed")
            put("connGen", connGen)
            put("error", error)
        }.toString())
    }

    override fun onUnexpectedBonding(connGen: Long) {
        emitEventToNative(JSONObject().apply {
            put("type", "unexpectedBonding")
            put("connGen", connGen)
        }.toString())
    }

    override fun onWriteCompleted(connGen: Long, opId: Long, error: String?) {
        emitEventToNative(JSONObject().apply {
            put("type", "writeCompleted")
            put("connGen", connGen)
            put("opId", opId)
            put("error", error ?: JSONObject.NULL)
        }.toString())
    }

    override fun onPacket(
        connGen: Long,
        channel: Int,
        bytes: ByteArray,
        receivedAtUnixMs: Long,
        utcOffsetSeconds: Int
    ) {
        emitPacketToNative(connGen, channel, bytes, receivedAtUnixMs, utcOffsetSeconds)
    }

    override fun onDisconnected(connGen: Long, reason: String?) {
        emitEventToNative(JSONObject().apply {
            put("type", "disconnected")
            put("connGen", connGen)
            put("reason", reason ?: JSONObject.NULL)
        }.toString())
    }

    override fun onBluetoothStateChanged(isOn: Boolean) {
        emitEventToNative(JSONObject().apply {
            put("type", "bluetoothStateChanged")
            put("isOn", isOn)
        }.toString())
    }

    override fun onPermissionRevoked() {
        emitEventToNative(JSONObject().apply {
            put("type", "permissionRevoked")
        }.toString())
    }
}
