package app.omniroute.santiago.tracking

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Looper
import android.os.SystemClock

/** Activity fallback only when both the regular UI position source and location service are absent. */
internal object ForegroundLocation {
    private val updates = FollowLocationUpdates()
    fun request(context: Context, ms: Long) { updates.request(context, ms) }
    fun stop() = updates.stop()
}

internal fun Location.validFix(now: Long, elapsedNanos: Long): Fix? {
    val at = FixPolicy.timestamp(now, elapsedNanos, elapsedRealtimeNanos, time) ?: return null
    return FixPolicy.sample(
        LL(latitude, longitude), at,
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
        if (ms <= 0) { stop(); return true }
        if (!FollowService.hasLocation(context)) { stop(); return false }
        val fine = context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (ms == requested && fine == precise && listener != null) return true
        val m = context.getSystemService(LocationManager::class.java) ?: return false
        val first = listener == null
        stop()
        val next = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                // A callback queued on the main looper before removing an old listener may arrive late.
                if (listener === this) Follow.onLocation(location)
            }
            override fun onProviderEnabled(provider: String) = Unit
            override fun onProviderDisabled(provider: String) = Unit
            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) = Unit
        }
        val providers = runCatching { m.allProviders }.getOrNull() ?: return false
        fun register(provider: String, interval: Long): Boolean {
            if (provider !in providers) return false
            return try {
                if (Build.VERSION.SDK_INT >= 31) {
                    val quality = if (fine && interval <= 5_000L) LocationRequest.QUALITY_HIGH_ACCURACY
                        else LocationRequest.QUALITY_BALANCED_POWER_ACCURACY
                    val request = LocationRequest.Builder(interval)
                        .setQuality(quality).setMinUpdateIntervalMillis(interval).build()
                    m.requestLocationUpdates(provider, request, context.mainExecutor, next)
                } else {
                    m.requestLocationUpdates(provider, interval, 0f, next, Looper.getMainLooper())
                }
                true
            } catch (_: SecurityException) {
                false // Downgraded to approximate, or access revoked.
            } catch (_: IllegalArgumentException) {
                false // Provider removed after allProviders.
            }
        }

        // A fused provider already combines GPS and network. Avoid also waking each hardware provider.
        val fused = Build.VERSION.SDK_INT >= 31 &&
            runCatching { m.isProviderEnabled(LocationManager.FUSED_PROVIDER) }.getOrDefault(false) &&
            register(LocationManager.FUSED_PROVIDER, ms)
        if (!fused) {
            val gps = fine && register(LocationManager.GPS_PROVIDER, ms)
            val network = register(LocationManager.NETWORK_PROVIDER, maxOf(ms, 5_000L))
            if (!gps && !network) return false
        }
        manager = m
        listener = next
        requested = ms
        precise = fine

        // Seed only on subscription, never on a change of pace. The freshest network sample can be
        // far worse than a GPS fix a second earlier, so use the same acceptance rule as for live fixes.
        if (first) {
            val now = System.currentTimeMillis()
            val elapsed = SystemClock.elapsedRealtimeNanos()
            val cached = buildList {
                if (fused && Build.VERSION.SDK_INT >= 31) add(LocationManager.FUSED_PROVIDER)
                if (fine) add(LocationManager.GPS_PROVIDER)
                add(LocationManager.NETWORK_PROVIDER)
            }.filter { it in providers }.mapNotNull { provider ->
                val loc = runCatching { m.getLastKnownLocation(provider) }.getOrNull() ?: return@mapNotNull null
                loc.validFix(now, elapsed)?.let { loc to it }
            }.sortedBy { it.second.t }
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
