package app.twinkle.service

import androidx.core.graphics.drawable.toBitmap
import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.PowerManager
import app.twinkle.ui.withLatinDigits
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleService
import androidx.lifecycle.lifecycleScope
import app.twinkle.TwinkleApp
import app.twinkle.R
import app.twinkle.TransferController
import app.twinkle.TransferState
import app.twinkle.ui.MainActivity
import app.twinkle.ui.formatBytes
import app.twinkle.ui.formatSpeed
import app.twinkle.web.PcSession
import app.twinkle.web.PcState
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/**
 * Keeps the process alive and the CPU awake while a transfer runs, and mirrors
 * progress into the notification. The engine itself lives in [TransferController].
 */
class TransferService : LifecycleService() {
    // Notification text uses the same Western digits as the app's screens.
    override fun attachBaseContext(newBase: android.content.Context) = super.attachBaseContext(newBase.withLatinDigits())
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var wifiPerfLock: WifiManager.WifiLock? = null

    /** The real artwork for the expanded notification; the status bar keeps the monochrome silhouette. */
    // The mipmap is an adaptive-icon XML on API 26+, so BitmapFactory would return null; render the drawable instead.
    private val largeIcon by lazy {
        val px = (64 * resources.displayMetrics.density).toInt()
        androidx.core.content.ContextCompat.getDrawable(this, R.mipmap.ic_launcher_round)?.toBitmap(px, px)
    }

    override fun onCreate() {
        super.onCreate()
        startInForeground()
        acquireLocks()

        // The service lives as long as EITHER a phone-to-phone transfer is in progress OR PC mode is on, so
        // leaving the app or turning the screen off keeps both alive (foreground service + CPU and Wi-Fi locks).
        lifecycleScope.launch {
            combine(TransferController.state, PcSession.state) { t, p -> t to p }.collectLatest { (t, p) ->
                val pcOn = p is PcState.Starting || p is PcState.Ready
                when {
                    t is TransferState.Running -> notify(
                        "${formatSpeed(t.snapshot.speedBps)}  ·  ${formatBytes(t.snapshot.bytesDone)} / ${formatBytes(t.snapshot.bytesTotal)}",
                        t.snapshot.fraction,
                    )
                    t is TransferState.Preparing || t is TransferState.Listening || t is TransferState.AwaitingAccept || t is TransferState.Broadcasting ->
                        notify(getString(R.string.notif_running), null)
                    pcOn -> notify(getString(R.string.notif_pc), null)
                    t is TransferState.Idle -> {
                        // The screen starts this service just before it moves the controller out of Idle; give it a
                        // moment (a new emission cancels this wait) instead of stopping on the very first Idle.
                        delay(IDLE_GRACE_MS)
                        releaseLocks(); stopSelf()
                    }
                    else -> { releaseLocks(); stopSelf() } // Finished or Failed with PC mode off
                }
            }
        }
        // The CPU lock is taken for an hour at a time and renewed while the service runs, so a transfer of many
        // hours never loses it (and a forgotten service never holds it forever).
        lifecycleScope.launch {
            while (true) {
                delay(WAKE_RENEW_MS)
                runCatching { wakeLock?.acquire(WAKE_HOLD_MS) }
            }
        }
    }

    /**
     * Android 15+ caps dataSync foreground services at 6 hours per 24 and then calls this; the service must
     * stop within seconds or the system raises an exception (and Play counts it as a crash). Stopping here
     * ends the notification and the wake locks; the transfer state is kept by the controller and the receiver
     * already resumes from the chunks it has.
     */
    override fun onTimeout(startId: Int, fgsType: Int) {
        android.util.Log.w("Twinkle", "foreground service type $fgsType timed out, stopping")
        releaseLocks()
        stopSelf()
    }

    override fun onDestroy() {
        releaseLocks()
        super.onDestroy()
    }

    /**
     * dataSync keeps the process alive; connectedDevice adds the nearby-phone nature of the work. Android 14+
     * only grants connectedDevice while a matching runtime permission is held (nearby devices, Bluetooth), so
     * if the system refuses the pair we fall back to dataSync alone rather than crash a transfer.
     */
    private fun startInForeground() {
        val n = build(getString(R.string.notif_running), null)
        val both = ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        try {
            startForeground(NOTIF_ID, n, both)
        } catch (e: SecurityException) {
            android.util.Log.w("Twinkle", "connectedDevice service type refused, using dataSync only", e)
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        }
    }

    /** Held for the whole transfer: no CPU sleep, and the Wi-Fi radio stays awake at full speed with the screen off. */
    private fun acquireLocks() {
        wakeLock = runCatching {
            (getSystemService(POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "twinkle:transfer").apply { setReferenceCounted(false); acquire(WAKE_HOLD_MS) }
        }.getOrNull()
        wifiLock = runCatching {
            (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "twinkle:transfer").apply { setReferenceCounted(false); acquire() }
        }.getOrNull()
        // The low-latency lock only applies while the app is in front with the screen on. Leaving the app (another
        // app, a call) let Wi-Fi power-saving back in, and a computer on PC mode saw multi-second stalls. The
        // high-perf lock is not tied to the foreground; newer Android versions may ignore it, older ones honour it.
        @Suppress("DEPRECATION")
        wifiPerfLock = runCatching {
            (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "twinkle:transfer-bg").apply { setReferenceCounted(false); acquire() }
        }.getOrNull()
    }

    /** Safe to call more than once; each lock is released only if it is still held. */
    private fun releaseLocks() {
        runCatching { wakeLock?.let { if (it.isHeld) it.release() } }
        runCatching { wifiLock?.let { if (it.isHeld) it.release() } }
        runCatching { wifiPerfLock?.let { if (it.isHeld) it.release() } }
        wakeLock = null; wifiLock = null; wifiPerfLock = null
    }

    /** What the notification shows now; reposting the same thing is skipped. */
    private var shown: Pair<String, Int?>? = null

    /**
     * PC mode re-publishes its state on every stats tick (several times a second while a computer is connected),
     * and each one reached here: the same notification was reposted about once a second for as long as PC mode
     * ran, waking the notification system every time. Repost only when the text or the whole percent changes.
     */
    private fun notify(text: String, fraction: Float?) {
        val key = text to fraction?.let { (it * 100).toInt() }
        if (key == shown) return
        shown = key
        getSystemService(NOTIFICATION_SERVICE).let { nm ->
            (nm as android.app.NotificationManager).notify(NOTIF_ID, build(text, fraction))
        }
    }

    private fun build(text: String, fraction: Float?): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, TwinkleApp.CHANNEL_TRANSFERS)
            .setSmallIcon(R.drawable.ic_notification)
            .setLargeIcon(largeIcon)
            .setColor(0xFF1E1B4B.toInt()) // Twinkle indigo
            .setContentTitle(getString(R.string.app_name))
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .apply { if (fraction != null) setProgress(1000, (fraction * 1000).toInt(), false) }
            .build()
    }

    companion object {
        private const val NOTIF_ID = 1
        private const val IDLE_GRACE_MS = 5_000L
        private const val WAKE_HOLD_MS = 60 * 60 * 1000L
        private const val WAKE_RENEW_MS = 30 * 60 * 1000L

        fun start(context: Context) {
            ContextCompat.startForegroundService(context, Intent(context, TransferService::class.java))
        }
    }
}
