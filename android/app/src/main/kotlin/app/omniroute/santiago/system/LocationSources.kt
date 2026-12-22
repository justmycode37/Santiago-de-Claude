package app.omniroute.santiago.system

import android.annotation.SuppressLint
import android.content.Context
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Looper

/**
 * A successful subscription and the cached fixes we may read for it. The fused cache can
 * be empty even though a recent GPS sample exists. Don't start two extra live providers
 * just to seed the map.
 */
internal data class LocationSources(val active: List<String>, val cached: List<String>)

@SuppressLint("MissingPermission")
internal fun LocationManager.subscribePosition(
    context: Context,
    listener: LocationListener,
    interval: Long,
    fine: Boolean,
    minDistanceM: Float = 0f,
): LocationSources? {
    val providers = runCatching { allProviders }.getOrNull() ?: return null
    val distance = minDistanceM.coerceAtLeast(0f)
    fun register(provider: String, ms: Long): Boolean {
        if (provider !in providers) return false
        return try {
            if (Build.VERSION.SDK_INT >= 31) {
                // The legacy fused overload defaults to BALANCED and can leave GPS off indefinitely.
                val quality = if (fine && ms <= 5_000L) LocationRequest.QUALITY_HIGH_ACCURACY
                    else LocationRequest.QUALITY_BALANCED_POWER_ACCURACY
                val builder = LocationRequest.Builder(ms)
                    .setQuality(quality)
                    .setMinUpdateIntervalMillis(ms)
                if (distance > 0f) builder.setMinUpdateDistanceMeters(distance)
                requestLocationUpdates(provider, builder.build(), context.mainExecutor, listener)
            } else {
                requestLocationUpdates(provider, ms, distance, listener, Looper.getMainLooper())
            }
            true
        } catch (_: SecurityException) {
            false // Permission changed during registration.
        } catch (_: IllegalArgumentException) {
            false // Provider was removed after allProviders.
        }
    }
    val active = mutableListOf<String>()
    if (Build.VERSION.SDK_INT >= 31 &&
        runCatching { isProviderEnabled(LocationManager.FUSED_PROVIDER) }.getOrDefault(false) &&
        register(LocationManager.FUSED_PROVIDER, interval)) {
        active.add(LocationManager.FUSED_PROVIDER)
    } else {
        if (fine && register(LocationManager.GPS_PROVIDER, interval)) active.add(LocationManager.GPS_PROVIDER)
        if (register(LocationManager.NETWORK_PROVIDER, maxOf(interval, 5_000L)))
            active.add(LocationManager.NETWORK_PROVIDER)
    }
    if (active.isEmpty()) return null
    val cached = buildList {
        if (Build.VERSION.SDK_INT >= 31 && LocationManager.FUSED_PROVIDER in active)
            add(LocationManager.FUSED_PROVIDER)
        if (fine && LocationManager.GPS_PROVIDER in providers) add(LocationManager.GPS_PROVIDER)
        if (LocationManager.NETWORK_PROVIDER in providers) add(LocationManager.NETWORK_PROVIDER)
    }
    return LocationSources(active, cached)
}
