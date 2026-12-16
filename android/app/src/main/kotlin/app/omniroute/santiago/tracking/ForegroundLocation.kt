package app.omniroute.santiago.tracking

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Looper
import android.util.Log

/**
 * Location while the app is on screen and no foreground service runs: the trip's own location updates, the alternative
 * for BackgroundMode.NONE (both "Trip on the lock screen" and the stop alert off) and for a service Android refused. They
 * stop with the screen (Follow.setAppVisible(false)), so nothing follows you in the background and no notification is
 * needed. Follow starts and stops this itself; the activity need not.
 */
internal object ForegroundLocation {
    private const val TAG = "ForegroundLocation"
    private var manager: LocationManager? = null
    private var requested = 0L
    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) = Follow.onLocation(location)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
    }

    /** Ask for location every `ms` (0: not at all). Changing nothing when it is asked for at that pace already. */
    @SuppressLint("MissingPermission")
    fun request(context: Context, ms: Long) {
        if (ms <= 0) { stop(); return }
        if (ms == requested && manager != null) return
        if (!hasLocation(context)) { stop(); return }
        val m = manager ?: context.getSystemService(LocationManager::class.java) ?: return
        manager = m
        m.removeUpdates(listener)
        requested = ms
        try {
            val fused = Build.VERSION.SDK_INT >= 31 && m.hasProvider(LocationManager.FUSED_PROVIDER) &&
                m.isProviderEnabled(LocationManager.FUSED_PROVIDER)
            if (fused) {
                m.requestLocationUpdates(LocationManager.FUSED_PROVIDER, ms, 0f, listener, Looper.getMainLooper())
            } else {
                if (m.allProviders.contains(LocationManager.GPS_PROVIDER) && fine(context))
                    m.requestLocationUpdates(LocationManager.GPS_PROVIDER, ms, 0f, listener, Looper.getMainLooper())
                if (m.allProviders.contains(LocationManager.NETWORK_PROVIDER))
                    m.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, maxOf(ms, 5000L), 0f, listener, Looper.getMainLooper())
            }
            val last = listOfNotNull(
                runCatching { m.getLastKnownLocation(LocationManager.GPS_PROVIDER) }.getOrNull(),
                runCatching { m.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }.getOrNull(),
            ).maxByOrNull { it.elapsedRealtimeNanos }
            last?.let { Follow.onLocation(it) }
        } catch (e: SecurityException) {
            Log.w(TAG, "location permission withdrawn", e)
            stop()
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "no location provider", e)
        }
    }

    fun stop() {
        manager?.removeUpdates(listener)
        requested = 0
    }

    private fun hasLocation(context: Context) = FollowService.hasLocation(context)

    private fun fine(context: Context) =
        context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
}
