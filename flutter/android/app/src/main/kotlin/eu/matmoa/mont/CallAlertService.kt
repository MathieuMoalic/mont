package eu.matmoa.mont

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.ContactsContract
import android.telephony.TelephonyManager
import android.util.Log
import eu.matmoa.mont.watch.WatchLink

/**
 * Keeps the watch connected and makes it vibrate while the phone rings.
 *
 * The watch serves one Bluetooth client at a time, so a sync has to [pause]
 * this first and [resume] it afterwards.
 */
class CallAlertService : Service() {
    private data class Call(val name: String, val number: String?)

    private val handler = Handler(Looper.getMainLooper())
    private var link: WatchLink? = null
    private var ringing: Call? = null
    private var alerted = false
    private var failures = 0

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                TelephonyManager.ACTION_PHONE_STATE_CHANGED -> onPhoneState(intent)
                BluetoothAdapter.ACTION_STATE_CHANGED ->
                    when (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, 0)) {
                        BluetoothAdapter.STATE_ON -> if (!paused) reconnect()
                        BluetoothAdapter.STATE_TURNING_OFF -> link?.close("Bluetooth is off")
                    }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val filter = IntentFilter().apply {
            addAction(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, RECEIVER_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        instance = this
        showNotification()
        failures = 0
        if (paused) pauseLink() else reconnect()
        return START_STICKY
    }

    override fun onDestroy() {
        instance = null
        unregisterReceiver(receiver)
        handler.removeCallbacksAndMessages(null)
        disconnect("stopped")
        state = "off"
        super.onDestroy()
    }

    private fun reconnect() {
        handler.removeCallbacks(reconnectTask)
        disconnect("reconnecting")
        val settings = settings(this)
        val mac = settings.getString(KEY_MAC, null)?.takeIf(::validMac)?.uppercase()
        val key = settings.getString(KEY_AUTH, null)?.let(::parseKey)
        if (mac == null || key == null) {
            stopSelf()
            return
        }
        setState("connecting")
        val next = WatchLink(this, mac, key, ::onReady, ::onClosed)
        link = next
        next.open(waitForWatch = failures > 0)
    }

    private val reconnectTask = Runnable { reconnect() }

    private fun disconnect(reason: String) {
        val old = link
        link = null
        old?.close(reason)
    }

    private fun onReady() {
        failures = 0
        setState("connected")
        alert()
    }

    private fun onClosed(reason: String, wrongKey: Boolean) {
        if (link == null || paused) return
        link = null
        alerted = false
        if (wrongKey) {
            setState("wrong_key")
            return
        }
        failures += 1
        setState(if (reason == "Bluetooth is off") "bluetooth_off" else "connecting")
        handler.postDelayed(reconnectTask, minOf(failures, 12) * RETRY_STEP_MS)
    }

    @Suppress("DEPRECATION")
    private fun onPhoneState(intent: Intent) {
        val number = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)
        if (intent.getStringExtra(TelephonyManager.EXTRA_STATE) != TelephonyManager.EXTRA_STATE_RINGING) {
            handler.removeCallbacks(unknownCaller)
            endAlert()
            return
        }
        // Android announces a call twice, and only one of the two carries the
        // number (in either order), so wait briefly before giving up on it.
        if (ringing === TEST_CALL) endAlert()
        if (number.isNullOrEmpty()) {
            if (ringing == null) handler.postDelayed(unknownCaller, NUMBER_WAIT_MS)
        } else {
            handler.removeCallbacks(unknownCaller)
            if (ringing == null) startAlert(Call(contactName(number) ?: number, number))
        }
    }

    private val unknownCaller = Runnable { startAlert(Call("Incoming call", null)) }

    private val endTest = Runnable { endAlert() }

    private fun startAlert(call: Call) {
        ringing = call
        alert()
    }

    private fun alert() {
        val call = ringing ?: return
        if (alerted || link?.ready != true) return
        alerted = true
        Log.i(TAG, "alerting the watch")
        link?.startCall(call.name, call.number)
    }

    private fun endAlert() {
        handler.removeCallbacks(endTest)
        ringing = null
        if (!alerted) return
        alerted = false
        Log.i(TAG, "ending the alert")
        link?.endCall()
    }

    private fun contactName(number: String): String? {
        if (!granted(this, Manifest.permission.READ_CONTACTS)) return null
        val uri = Uri.withAppendedPath(
            ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
            Uri.encode(number),
        )
        return try {
            contentResolver.query(
                uri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (e: RuntimeException) {
            Log.w(TAG, "contact lookup failed", e)
            null
        }
    }

    private fun setState(value: String) {
        state = value
        showNotification()
    }

    private fun showNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Watch connection", NotificationManager.IMPORTANCE_MIN),
            )
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle("Call alerts on the watch")
            .setContentText(
                when (state) {
                    "connected" -> "Watch connected"
                    "paused" -> "Paused while the watch syncs"
                    "wrong_key" -> "The watch rejected the auth key"
                    "bluetooth_off" -> "Bluetooth is off"
                    else -> "Waiting for the watch"
                },
            )
            .setOngoing(true)
            .setContentIntent(
                PendingIntent.getActivity(
                    this,
                    0,
                    Intent(this, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(1, notification)
        }
    }

    private val resumeTask = Runnable { resumeLink() }

    private fun pauseLink() {
        alerted = false
        handler.removeCallbacks(reconnectTask)
        handler.removeCallbacks(resumeTask)
        handler.postDelayed(resumeTask, PAUSE_LIMIT_MS)
        disconnect("paused")
        setState("paused")
    }

    private fun resumeLink() {
        handler.removeCallbacks(resumeTask)
        paused = false
        failures = 0
        setState("connecting")
        // Reconnecting at once would reuse the sync's link, already logged in.
        handler.postDelayed(reconnectTask, RESUME_DELAY_MS)
    }

    companion object {
        private const val TAG = "MontCallAlerts"
        private const val CHANNEL = "watch_connection"
        private const val KEY_MAC = "mac"
        private const val KEY_AUTH = "auth_key"
        private const val RETRY_STEP_MS = 5_000L
        private const val RESUME_DELAY_MS = 3_000L
        private const val NUMBER_WAIT_MS = 700L
        private const val TEST_ALERT_MS = 5_000L
        private val TEST_CALL = Call("Mont test", null)

        /** Longer than any sync, for a sync that dies without resuming. */
        private const val PAUSE_LIMIT_MS = 25 * 60_000L

        @SuppressLint("StaticFieldLeak") // cleared in onDestroy
        private var instance: CallAlertService? = null

        /** Kept here because a sync can start before the service does. */
        private var paused = false

        /** `off`, `connecting`, `connected`, `paused`, `wrong_key` or `bluetooth_off`. */
        var state = "off"
            private set

        private fun settings(context: Context) =
            context.getSharedPreferences("call_alerts", Context.MODE_PRIVATE)

        private fun parseKey(hex: String): ByteArray? =
            hex.takeIf { it.length == 32 }?.chunked(2)
                ?.map { it.toIntOrNull(16)?.toByte() ?: return null }
                ?.toByteArray()

        fun granted(context: Context, permission: String) =
            context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

        fun permitted(context: Context) =
            granted(context, Manifest.permission.READ_PHONE_STATE) &&
                (
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                        granted(context, Manifest.permission.BLUETOOTH_CONNECT)
                    )

        fun enabled(context: Context) = settings(context).contains(KEY_AUTH)

        /** Android itself only accepts upper-case addresses. */
        fun validMac(mac: String) = BluetoothAdapter.checkBluetoothAddress(mac.uppercase())

        fun enable(context: Context, mac: String, authKey: String) {
            settings(context).edit().putString(KEY_MAC, mac).putString(KEY_AUTH, authKey).apply()
            startIfEnabled(context)
        }

        fun disable(context: Context) {
            settings(context).edit().clear().apply()
            context.stopService(Intent(context, CallAlertService::class.java))
        }

        fun startIfEnabled(context: Context) {
            if (!enabled(context) || !permitted(context)) return
            val intent = Intent(context, CallAlertService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** Disconnects; returns whether the watch was connected. */
        fun pause(): Boolean {
            val wasConnected = instance?.link?.ready == true
            paused = true
            instance?.pauseLink()
            return wasConnected
        }

        fun resume() {
            if (!paused) return
            paused = false
            instance?.resumeLink()
        }

        /** Vibrates the watch for a few seconds; false when it is not connected. */
        fun test(): Boolean {
            val service = instance?.takeIf { it.link?.ready == true && it.ringing == null }
                ?: return false
            service.startAlert(TEST_CALL)
            service.handler.postDelayed(service.endTest, TEST_ALERT_MS)
            return true
        }
    }
}
