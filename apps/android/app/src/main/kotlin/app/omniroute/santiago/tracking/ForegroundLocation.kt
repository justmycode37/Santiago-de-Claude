package app.omniroute.santiago.tracking

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.SystemClock
import app.omniroute.santiago.kante.withinSwissMap
import app.omniroute.santiago.system.subscribePosition

/** Activity fallback only when both the regular UI position source and location service are absent. */
internal object ForegroundLocation {
    private val updates = FollowLocationUpdates()

    fun request(context: Context, ms: Long) {
        updates.request(context, ms)
    }

    fun stop() = updates.stop()
}

internal fun Location.validFix(now: Long, elapsedNanos: Long): Fix? {
    // Leave Follow on timetable progress if GPS is beyond the map. This also applies
    // when the activity is asleep and the foreground service owns the subscription.
    if (!withinSwissMap(latitude, longitude)) return null
    val at = FixPolicy.timestamp(now, elapsedNanos, elapsedRealtimeNanos, time) ?: return null
    return FixPolicy.sample(
        LL(latitude, longitude),
        at,
        if (hasAccuracy()) accuracy else null,
        if (hasSpeed()) speed else null,
        if (hasBearing()) bearing else null,
        if (hasSpeedAccuracy()) speedAccuracyMetersPerSecond else null,
        if (hasBearingAccuracy()) bearingAccuracyDegrees else null,
    )
}

/** Same provider selection, cache and cancellation rules for service and activity-only navigation. */
internal class FollowLocationUpdates {
    private var manager: LocationManager? = null
    private var listener: LocationListener? = null
    private var requested = 0L
    private var precise = false

    @SuppressLint("MissingPermission")
    fun request(context: Context, ms: Long): Boolean {
        if (ms <= 0) {
            stop()
            return true
        }
        if (!FollowService.hasLocation(context)) {
            stop()
            return false
        }
        val fine =
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (ms == requested && fine == precise && listener != null) return true
        val m = context.getSystemService(LocationManager::class.java) ?: return false
        val first = listener == null
        stop()
        val next =
            object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    // A callback queued on the main looper before removing an old listener may arrive late.
                    if (listener === this) Follow.onLocation(location)
                }

                override fun onProviderEnabled(provider: String) = Unit

                override fun onProviderDisabled(provider: String) = Unit

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) = Unit
            }
        val sources = m.subscribePosition(context, next, ms, fine) ?: return false
        manager = m
        listener = next
        requested = ms
        precise = fine

        // Seed only on subscription, never on a change of pace. The freshest network sample can be
        // far worse than a GPS fix a second earlier, so use the same acceptance rule as for live fixes.
        if (first) {
            val now = System.currentTimeMillis()
            val elapsed = SystemClock.elapsedRealtimeNanos()
            val cached =
                sources.cached
                    .mapNotNull { provider ->
                        val loc = runCatching { m.getLastKnownLocation(provider) }.getOrNull() ?: return@mapNotNull null
                        loc.validFix(now, elapsed)?.let { loc to it }
                    }
                    .sortedBy { it.second.t }
            var best: Pair<Location, Fix>? = null
            for (entry in cached) if (FixPolicy.accept(best?.second, entry.second, now)) best = entry
            best?.first?.let(next::onLocationChanged)
        }
        return true
    }

    fun stop() {
        val previous = listener ?: return
        listener = null
        requested = 0L
        runCatching { manager?.removeUpdates(previous) }
        manager = null
    }
}
