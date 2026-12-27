package eu.matmoa.mont.watch

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import eu.matmoa.mont.watch.WatchSession.Channel
import java.util.UUID

/** One GATT connection to the watch, from connecting to closed. Main thread only. */
@SuppressLint("MissingPermission")
@Suppress("DEPRECATION")
class WatchLink(
    private val context: Context,
    private val mac: String,
    private val authKey: ByteArray,
    private val onReady: () -> Unit,
    private val onClosed: (reason: String, wrongKey: Boolean) -> Unit,
) {
    private val handler = Handler(Looper.getMainLooper())
    private var gatt: BluetoothGatt? = null
    private var session: WatchSession? = null
    private var mtu = WatchCodec.MIN_MTU
    private val characteristics = mutableMapOf<Channel, BluetoothGattCharacteristic>()
    private val operations = ArrayDeque<(BluetoothGatt) -> Boolean>()
    private var operationRunning = false
    private var closed = false

    val ready get() = session?.ready == true

    /**
     * With [waitForWatch] Android connects whenever the watch comes in range,
     * at no battery cost; otherwise the attempt fails after about 30 s.
     */
    fun open(waitForWatch: Boolean) {
        val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter == null || !adapter.isEnabled) {
            close("Bluetooth is off")
            return
        }
        gatt = adapter.getRemoteDevice(mac)
            .connectGatt(context, waitForWatch, callback, BluetoothDevice.TRANSPORT_LE)
        if (gatt == null) close("could not start connecting")
    }

    fun startCall(name: String, number: String?) = session?.startCall(name, number)

    fun endCall() = session?.endCall()

    fun close(reason: String, wrongKey: Boolean = false) {
        if (closed) return
        closed = true
        handler.removeCallbacksAndMessages(null)
        gatt?.disconnect()
        gatt?.close()
        gatt = null
        session = null
        Log.i(TAG, "closed: $reason")
        onClosed(reason, wrongKey)
    }

    private fun enqueue(operation: (BluetoothGatt) -> Boolean) {
        operations.addLast(operation)
        if (!operationRunning) next()
    }

    private fun next() {
        val gatt = gatt ?: return
        val operation = operations.removeFirstOrNull()
        operationRunning = operation != null
        if (operation != null && !operation(gatt)) close("a Bluetooth operation was refused")
    }

    private fun finish(status: Int) {
        if (status == BluetoothGatt.GATT_SUCCESS) next() else close("a write failed (status $status)")
    }

    private fun onServices(gatt: BluetoothGatt) {
        for (channel in Channel.entries) {
            characteristics[channel] = gatt.services
                .firstNotNullOfOrNull { it.getCharacteristic(UUIDS.getValue(channel)) }
                ?: return close("the watch has no ${channel.name} characteristic")
        }
        for (channel in listOf(Channel.READ, Channel.AUTH)) subscribe(characteristics.getValue(channel))
        enqueue { startSession(); next(); true }
    }

    private fun subscribe(characteristic: BluetoothGattCharacteristic) = enqueue { gatt ->
        val descriptor = characteristic.getDescriptor(CLIENT_CONFIG)
        gatt.setCharacteristicNotification(characteristic, true)
        if (descriptor == null) {
            next()
            true
        } else {
            val notify = characteristic.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0
            descriptor.value = if (notify) {
                BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            } else {
                BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
            }
            gatt.writeDescriptor(descriptor)
        }
    }

    private fun startSession() {
        session = WatchSession(
            authKey = authKey,
            mtu = mtu,
            write = ::write,
            onReady = {
                handler.removeCallbacksAndMessages(SETUP)
                Log.i(TAG, "ready")
                onReady()
            },
            onFailure = ::close,
        ).also { it.start() }
    }

    private fun write(channel: Channel, data: ByteArray) = enqueue { gatt ->
        val characteristic = characteristics.getValue(channel)
        characteristic.writeType = if (channel == Channel.AUTH) {
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        } else {
            BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        }
        characteristic.value = data
        gatt.writeCharacteristic(characteristic)
    }

    private val callback = object : BluetoothGattCallback() {
        private fun onMain(block: () -> Unit) {
            handler.post { if (!closed) block() }
        }

        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, state: Int) = onMain {
            if (state == BluetoothProfile.STATE_CONNECTED) {
                Log.i(TAG, "connected")
                handler.postAtTime(
                    { close("the watch did not finish logging in") },
                    SETUP,
                    android.os.SystemClock.uptimeMillis() + SETUP_TIMEOUT_MS,
                )
                enqueue { it.requestMtu(MTU_TARGET) }
            } else if (state == BluetoothProfile.STATE_DISCONNECTED) {
                close("disconnected (status $status)")
            }
        }

        override fun onMtuChanged(gatt: BluetoothGatt, value: Int, status: Int) = onMain {
            val firstExchange = characteristics.isEmpty()
            if (status == BluetoothGatt.GATT_SUCCESS) mtu = value
            if (firstExchange) {
                enqueue { it.discoverServices() }
                next()
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) = onMain {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                onServices(gatt)
                next()
            } else {
                close("service discovery failed (status $status)")
            }
        }

        override fun onDescriptorWrite(
            gatt: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) = onMain { finish(status) }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) = onMain { finish(status) }

        @Deprecated("Deprecated in API 33, still called on every version")
        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
            val channel = UUIDS.entries.find { it.value == characteristic.uuid }?.key ?: return
            val data = characteristic.value.copyOf()
            onMain { session?.onNotification(channel, data) }
        }
    }

    private companion object {
        const val TAG = "MontWatchLink"
        const val MTU_TARGET = 247
        const val SETUP_TIMEOUT_MS = 40_000L
        val SETUP = Any()
        val CLIENT_CONFIG: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        val UUIDS = mapOf(
            Channel.AUTH to UUID.fromString("00000001-0000-3512-2118-0009af100700"),
            Channel.WRITE to UUID.fromString("00000016-0000-3512-2118-0009af100700"),
            Channel.READ to UUID.fromString("00000017-0000-3512-2118-0009af100700"),
        )
    }
}
