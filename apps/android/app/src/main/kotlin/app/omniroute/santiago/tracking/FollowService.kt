package app.omniroute.santiago.tracking

import android.Manifest
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * The foreground service (type location) that follows your trip while the screen is off: it holds the trip's
 * notification (with "Trip on the lock screen" off the quiet one Android requires: see BackgroundMode; with that and
 * the stop alert off no service runs) and asks for location at the pace the trip needs (Follow.intervalMs). Started
 * only by Follow.start() or Follow.restore() from the app in the foreground, with location permission; after process
 * death the system may restart it (START_STICKY, null intent), and it then restores the trip from storage. It stops,
 * without asking for location, when there is no trip, the trip is over, Android refuses a location service from the
 * background, or a background restart could not receive location anyway (Android 11+ without background location). The
 * stop alarms, booked whether or not a service runs, still give the get-off alert; the app starts the service again
 * when it is opened.
 */
class FollowService : Service() {
    private val updates = FollowLocationUpdates()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        app.omniroute.santiago.i18n.AppLocalization.initialize(this)
        FollowNotifications.channels(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // null: a sticky restart by the system after process death, not a start from the app in the foreground
        val restarted = intent == null
        // restarted after process death: the trip from storage, if it is still on
        Follow.restore(applicationContext, startService = false)
        val mode = Follow.backgroundMode(this)
        // startForeground first, always (a service started with startForegroundService must, even to stop at once:
        // Android ends an app whose service does not, and it needs a notification whatever the settings say; with the
        // trip notice off that is the quiet one: FollowNotifications.ongoing)
        try {
            val n = FollowNotifications.ongoing(this, Follow.state.value)
            if (Build.VERSION.SDK_INT >= 29)
                startForeground(FollowNotifications.ONGOING_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            else startForeground(FollowNotifications.ONGOING_ID, n)
        } catch (e: Exception) {
            // Android 12+ refuses a location service started from the background: the trip stays, timetable-only,
            // and the app starts the service again when it is opened
            Log.w(TAG, "foreground service refused", e)
            Follow.serviceStopped(this)
            stopSelf()
            return START_NOT_STICKY
        }
        // no trip, a finished one, no location permission, the settings ask for no service (BackgroundMode.NONE), or a
        // background restart that Android would give no location: nothing to run (the stop alarms stay booked)
        if (
            Follow.state.value == null ||
                !Follow.followsUnfinishedTrip() ||
                mode == BackgroundMode.NONE ||
                (restarted && !locatesFromBackground(this))
        ) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        Follow.serviceStarted()
        if (running !== this || !request(Follow.intervalMs())) return START_NOT_STICKY
        return START_STICKY
    }

    /** Zero releases the source when the visible activity supplies fixes, or no fixes are needed. */
    internal fun request(ms: Long): Boolean {
        if (updates.request(this, ms)) return true
        // Provider loss or permission downgrade: keep following by timetable and arm stop alarms.
        if (running === this) running = null
        Follow.serviceStopped(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        return false
    }

    override fun onDestroy() {
        updates.stop()
        if (running === this) running = null
        Follow.serviceStopped(this)
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // swiping the app away does not end a trip you follow: the service and its notification stay
        super.onTaskRemoved(rootIntent)
    }

    companion object {
        private const val TAG = "FollowService"

        @Volatile internal var running: FollowService? = null

        /**
         * Whether a service the system restarted on its own receives location: since Android 11 a foreground service
         * started from the background gets while-in-use location only with background location access.
         */
        internal fun locatesFromBackground(context: Context) =
            Build.VERSION.SDK_INT < 30 ||
                context.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) ==
                    PackageManager.PERMISSION_GRANTED

        fun hasLocation(context: Context) =
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED ||
                context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
                    PackageManager.PERMISSION_GRANTED
    }
}
