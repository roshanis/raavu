package local.example.raavu.ble

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import java.util.UUID

/**
 * Thin platform abstraction over Android's `BluetoothManager`, `BluetoothAdapter`,
 * `BluetoothLeScanner`, `BluetoothDevice`, and `BluetoothGatt` so `AndroidBleRadio` can be
 * thoroughly tested on the JVM using a realistic stand-in for Android's Bluetooth classes.
 */
interface BleDeviceHandle {
    val hardwareAddress: String
    val name: String?
    val isBonded: Boolean
    fun connectGatt(callbacks: BleGattCallbacks): BleGattSession?
}

interface BleGattSession {
    fun requestMtu(mtu: Int): Boolean
    fun discoverServices(): Boolean
    fun hasService(serviceUuid: UUID): Boolean
    fun hasCharacteristic(serviceUuid: UUID, characteristicUuid: UUID): Boolean
    fun enableNotification(serviceUuid: UUID, characteristicUuid: UUID, cccdUuid: UUID): Boolean
    fun writeCharacteristic(
        serviceUuid: UUID,
        characteristicUuid: UUID,
        value: ByteArray,
        writeKind: BleWriteKind
    ): Boolean

    fun disconnect()
    fun close()
}

interface BleGattCallbacks {
    fun onConnectionStateChange(status: Int, newState: Int)
    fun onMtuChanged(mtu: Int, status: Int)
    fun onServicesDiscovered(status: Int)
    fun onDescriptorWrite(characteristicUuid: UUID, descriptorUuid: UUID, status: Int)
    fun onCharacteristicWrite(characteristicUuid: UUID, status: Int)
    fun onCharacteristicChanged(characteristicUuid: UUID, value: ByteArray)
}

interface BleScanCallbacks {
    fun onScanResult(
        device: BleDeviceHandle,
        advertisedName: String?,
        rssi: Int,
        manufacturerPayloadFor0x1234: ByteArray?
    )

    fun onScanFailed(errorCode: Int)
}

interface BlePlatformAdapter {
    fun isBluetoothSupported(): Boolean
    fun isBluetoothOn(): Boolean
    fun hasScanPermission(): Boolean
    fun hasConnectPermission(): Boolean
    fun connectedGattDevices(): List<BleDeviceHandle>
    fun bondedDevices(): List<BleDeviceHandle>
    fun startLeScan(serviceUuid: UUID, callbacks: BleScanCallbacks): Boolean
    fun stopLeScan(callbacks: BleScanCallbacks)
}

/**
 * Production Android 12+ (minSdk 31) adapter wrapping real `android.bluetooth.*` framework classes.
 * Never calls `createBond()`, never calls `BluetoothAdapter.getRemoteDevice(String)`, and never
 * touches any GATT service or characteristic outside UART and V2.
 */
class AndroidBlePlatformAdapter(private val context: Context) : BlePlatformAdapter {
    private val appContext = context.applicationContext
    private val activeScanCallbacks = mutableMapOf<BleScanCallbacks, ScanCallback>()

    private fun manager(): BluetoothManager? =
        appContext.getSystemService(BluetoothManager::class.java)

    private fun adapter(): BluetoothAdapter? = manager()?.adapter

    override fun isBluetoothSupported(): Boolean =
        appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE) && adapter() != null

    override fun isBluetoothOn(): Boolean = adapter()?.isEnabled == true

    override fun hasScanPermission(): Boolean =
        appContext.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED

    override fun hasConnectPermission(): Boolean =
        appContext.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED

    @Suppress("MissingPermission")
    override fun connectedGattDevices(): List<BleDeviceHandle> {
        if (!hasConnectPermission()) return emptyList()
        val mgr = manager() ?: return emptyList()
        return mgr.getConnectedDevices(BluetoothProfile.GATT)
            .map { AndroidBleDeviceHandle(appContext, it) }
    }

    @Suppress("MissingPermission")
    override fun bondedDevices(): List<BleDeviceHandle> {
        if (!hasConnectPermission()) return emptyList()
        val bonded = adapter()?.bondedDevices ?: return emptyList()
        return bonded.map { AndroidBleDeviceHandle(appContext, it) }
    }

    @Suppress("MissingPermission")
    override fun startLeScan(serviceUuid: UUID, callbacks: BleScanCallbacks): Boolean {
        val scanner = adapter()?.bluetoothLeScanner ?: return false
        val filter = ScanFilter.Builder()
            .setServiceUuid(ParcelUuid(serviceUuid))
            .build()
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        val androidCallback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val device = result.device ?: return
                val record = result.scanRecord
                val payload = record?.getManufacturerSpecificData(AndroidBleRadio.MANUFACTURER_COMPANY_ID)
                callbacks.onScanResult(
                    device = AndroidBleDeviceHandle(appContext, device),
                    advertisedName = record?.deviceName ?: safeDeviceName(device),
                    rssi = result.rssi,
                    manufacturerPayloadFor0x1234 = payload?.copyOf()
                )
            }

            override fun onBatchScanResults(results: MutableList<ScanResult>) {
                for (result in results) {
                    onScanResult(ScanSettings.CALLBACK_TYPE_ALL_MATCHES, result)
                }
            }

            override fun onScanFailed(errorCode: Int) {
                callbacks.onScanFailed(errorCode)
            }
        }
        synchronized(activeScanCallbacks) {
            activeScanCallbacks[callbacks] = androidCallback
        }
        scanner.startScan(listOf(filter), settings, androidCallback)
        return true
    }

    @Suppress("MissingPermission")
    override fun stopLeScan(callbacks: BleScanCallbacks) {
        val androidCallback = synchronized(activeScanCallbacks) {
            activeScanCallbacks.remove(callbacks)
        } ?: return
        try {
            adapter()?.bluetoothLeScanner?.stopScan(androidCallback)
        } catch (_: Exception) {
            // Bluetooth may already be off or permission revoked while stopping.
        }
    }

    @Suppress("MissingPermission")
    private fun safeDeviceName(device: BluetoothDevice): String? =
        if (hasConnectPermission()) {
            try {
                device.name
            } catch (_: SecurityException) {
                null
            }
        } else {
            null
        }
}

private class AndroidBleDeviceHandle(
    private val appContext: Context,
    private val device: BluetoothDevice
) : BleDeviceHandle {
    override val hardwareAddress: String
        get() = device.address

    @Suppress("MissingPermission")
    override val name: String?
        get() = try {
            device.name
        } catch (_: SecurityException) {
            null
        }

    @Suppress("MissingPermission")
    override val isBonded: Boolean
        get() = try {
            device.bondState == BluetoothDevice.BOND_BONDED
        } catch (_: SecurityException) {
            false
        }

    @Suppress("MissingPermission")
    override fun connectGatt(callbacks: BleGattCallbacks): BleGattSession? {
        val androidGattCallback = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
                callbacks.onConnectionStateChange(status, newState)
            }

            override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
                callbacks.onMtuChanged(mtu, status)
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
                callbacks.onServicesDiscovered(status)
            }

            override fun onDescriptorWrite(
                gatt: BluetoothGatt,
                descriptor: BluetoothGattDescriptor,
                status: Int
            ) {
                val chUuid = descriptor.characteristic?.uuid ?: return
                callbacks.onDescriptorWrite(chUuid, descriptor.uuid, status)
            }

            override fun onCharacteristicWrite(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                status: Int
            ) {
                callbacks.onCharacteristicWrite(characteristic.uuid, status)
            }

            override fun onCharacteristicChanged(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                value: ByteArray
            ) {
                callbacks.onCharacteristicChanged(characteristic.uuid, value.copyOf())
            }

            @Deprecated("API 31-32 fallback")
            @Suppress("DEPRECATION")
            override fun onCharacteristicChanged(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic
            ) {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                    val bytes = characteristic.value ?: return
                    callbacks.onCharacteristicChanged(characteristic.uuid, bytes.copyOf())
                }
            }
        }
        // autoConnect = false, TRANSPORT_LE; NEVER call createBond().
        val gatt = device.connectGatt(
            appContext,
            false,
            androidGattCallback,
            BluetoothDevice.TRANSPORT_LE
        ) ?: return null
        return AndroidBleGattSession(gatt)
    }
}

private class AndroidBleGattSession(private val gatt: BluetoothGatt) : BleGattSession {
    @Suppress("MissingPermission")
    override fun requestMtu(mtu: Int): Boolean = gatt.requestMtu(mtu)

    @Suppress("MissingPermission")
    override fun discoverServices(): Boolean = gatt.discoverServices()

    override fun hasService(serviceUuid: UUID): Boolean =
        gatt.getService(serviceUuid) != null

    override fun hasCharacteristic(serviceUuid: UUID, characteristicUuid: UUID): Boolean =
        gatt.getService(serviceUuid)?.getCharacteristic(characteristicUuid) != null

    @Suppress("MissingPermission", "DEPRECATION")
    override fun enableNotification(
        serviceUuid: UUID,
        characteristicUuid: UUID,
        cccdUuid: UUID
    ): Boolean {
        val ch = gatt.getService(serviceUuid)?.getCharacteristic(characteristicUuid) ?: return false
        if (!gatt.setCharacteristicNotification(ch, true)) return false
        val cccd = ch.getDescriptor(cccdUuid) ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            gatt.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) ==
                BluetoothStatusCodes.SUCCESS
        } else {
            cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            gatt.writeDescriptor(cccd)
        }
    }

    @Suppress("MissingPermission", "DEPRECATION")
    override fun writeCharacteristic(
        serviceUuid: UUID,
        characteristicUuid: UUID,
        value: ByteArray,
        writeKind: BleWriteKind
    ): Boolean {
        val ch = gatt.getService(serviceUuid)?.getCharacteristic(characteristicUuid) ?: return false
        val writeType = when (writeKind) {
            BleWriteKind.WITHOUT_RESPONSE -> BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
            BleWriteKind.WITH_RESPONSE -> BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            gatt.writeCharacteristic(ch, value, writeType) == BluetoothStatusCodes.SUCCESS
        } else {
            ch.writeType = writeType
            ch.value = value
            gatt.writeCharacteristic(ch)
        }
    }

    @Suppress("MissingPermission")
    override fun disconnect() {
        try {
            gatt.disconnect()
        } catch (_: Exception) {
        }
    }

    @Suppress("MissingPermission")
    override fun close() {
        try {
            gatt.close()
        } catch (_: Exception) {
        }
    }
}
