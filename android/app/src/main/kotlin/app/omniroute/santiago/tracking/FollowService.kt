package app.omniroute.santiago.tracking

import android.Manifest
import android.annotation.SuppressLint
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.IBinder
import android.os.Looper
import android.util.Log

/**
 * The foreground service (type location) that follows your trip while the screen is off: it holds the trip's
 * notification (with "Trip on the lock screen" off the quiet one Android requires: see BackgroundMode; with that and the
 * stop alert off no service runs) and asks for location at the pace the trip needs (Follow.intervalMs). Started only by Follow.start() or
 * Follow.restore() from the app in the foreground, with location permission; after process death the system may restart
 * it, and it then restores the trip from storage, or stops when there is none or Android refuses a location service
 * from the background.
 */
class FollowService : Service() {
    private var lm: LocationManager? = null
    private var requested = 0L
    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) = Follow.onLocation(location)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        app.omniroute.santiago.i18n.AppLocalization.initialize(this)
        FollowNotifications.channels(this)
        lm = getSystemService(LocationManager::class.java)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            Follow.stop(applicationContext)
            stopSelf()
            return START_NOT_STICKY
        }
        // restarted after process death: the trip from storage, if it is still on
        Follow.restore(applicationContext, startService = false)
        val mode = Follow.backgroundMode(this)
        // startForeground first, always (a service started with startForegroundService must, even to stop at once:
        // Android ends an app whose service does not, and it needs a notification whatever the settings say; with the
        // trip notice off that is the quiet one: FollowNotifications.ongoing)
        try {
            val n = FollowNotifications.ongoing(this, Follow.state.value)
            if (Build.VERSION.SDK_INT >= 29) startForeground(FollowNotifications.ONGOING_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            else startForeground(FollowNotifications.ONGOING_ID, n)
        } catch (e: Exception) {
            // Android 12+ refuses a location service started from the background: the trip stays, timetable-only,
            // and the app starts the service again when it is opened
            Log.w(TAG, "foreground service refused", e)
            Follow.serviceStopped(this)
            stopSelf()
            return START_NOT_STICKY
        }
        // no trip, no location permission, or the settings ask for no service (BackgroundMode.NONE): nothing to run
        if (Follow.state.value == null || mode == BackgroundMode.NONE) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        Follow.serviceStarted()
        request(Follow.intervalMs())
        return START_STICKY
    }

    /** Ask for location every `ms` (0: not at all). */
    @SuppressLint("MissingPermission")
    internal fun request(ms: Long) {
        val m = lm ?: return
        if (ms == requested) return
        m.removeUpdates(listener)
        requested = ms
        if (ms <= 0 || !hasLocation(this)) return
        try {
            val fused = Build.VERSION.SDK_INT >= 31 && m.hasProvider(LocationManager.FUSED_PROVIDER) &&
                m.isProviderEnabled(LocationManager.FUSED_PROVIDER)
            if (fused) {
                m.requestLocationUpdates(LocationManager.FUSED_PROVIDER, ms, 0f, listener, Looper.getMainLooper())
            } else {
                if (m.allProviders.contains(LocationManager.GPS_PROVIDER) && fine(this))
                    m.requestLocationUpdates(LocationManager.GPS_PROVIDER, ms, 0f, listener, Looper.getMainLooper())
                if (m.allProviders.contains(LocationManager.NETWORK_PROVIDER))
                    m.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, maxOf(ms, 5000L), 0f, listener, Looper.getMainLooper())
            }
            // a fix to start with, if the phone has a recent one
            val last = listOfNotNull(
                runCatching { m.getLastKnownLocation(LocationManager.GPS_PROVIDER) }.getOrNull(),
                runCatching { m.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }.getOrNull(),
            ).maxByOrNull { it.elapsedRealtimeNanos }
            last?.let { Follow.onLocation(it) }
        } catch (e: SecurityException) {
            Log.w(TAG, "location permission withdrawn", e)
            Follow.serviceStopped(this)
            stopSelf()
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "no location provider", e)
        }
    }

    override fun onDestroy() {
        lm?.removeUpdates(listener)
        requested = 0
        if (running === this) running = null
        Follow.serviceStopped(this)
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // swiping the app away does not end a trip you follow: the service and its notification stay
        super.onTaskRemoved(rootIntent)
    }

    companion object {
        const val ACTION_STOP = "app.omniroute.santiago.tracking.STOP"
        private const val TAG = "FollowService"

        @Volatile
        internal var running: FollowService? = null

        fun hasLocation(context: Context) =
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
                context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

        private fun fine(context: Context) =
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
    }
}
