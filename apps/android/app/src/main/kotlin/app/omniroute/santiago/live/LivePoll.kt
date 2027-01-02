package app.omniroute.santiago.live

import android.content.Context
import android.os.PowerManager
import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.kante.LiveWire
import app.omniroute.santiago.map.hasLiveForecast
import app.omniroute.santiago.tracking.key
import kante.v1.Journey
import kante.v1.LiveState
import kante.v1.RideLeg

internal fun Context.lowPower() = getSystemService(PowerManager::class.java)?.isPowerSaveMode == true

internal fun RideLeg.isObserved() = live == LiveState.LIVE_STATE_OBSERVED || live == LiveState.LIVE_STATE_PREDICTED

/** Ride indices exclude walks. A through train has several legs but one final alighting time. */
internal fun Journey.livePoll(
    nowMs: Long,
    seen: Map<String, Long> = emptyMap(),
    liveAtMs: Long? = null,
): LiveWire.Poll {
    val legs =
        parts().filterIsInstance<Part.Ride>().flatMap { group ->
            val rideEnd = (group.to.arrival ?: arr).toDouble()
            group.legs.map { ride ->
                val end = (ride.to.arrival ?: arr).toDouble()
                val at = seen[ride.key]?.toDouble() ?: liveAtMs?.div(1000.0)
                val forecast = ride.hasLiveForecast()
                LiveWire.Leg(
                    end = end,
                    rideEnd = rideEnd,
                    at = at,
                    live = ride.isObserved() || forecast,
                    plannedLive = forecast,
                )
            }
        }
    return LiveWire.Poll(
        now = nowMs / 1000.0,
        start = dep.toDouble(),
        end = arr.toDouble(),
        legs = legs,
    )
}

internal fun LiveWire.Schedule.delayMs() = (delayS * 1000).toLong()
