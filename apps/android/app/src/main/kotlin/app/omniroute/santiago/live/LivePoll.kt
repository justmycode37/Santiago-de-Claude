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

internal fun Context.lowPower() = getSystemService(PowerManager::class.java)?.isPowerSaveMode == true

/** Ride indices exclude walks. A through train has several legs but one final alighting time. */
internal fun Journey.livePoll(
    nowMs: Long,
    seen: Map<String, Long> = emptyMap(),
    liveAtMs: Long? = null,
    startMs: Long = dep * 1000L,
    endMs: Long = arr * 1000L,
): LiveWire.Poll {
    val legs =
        parts().filterIsInstance<Part.Ride>().flatMap { group ->
            val rideEnd = (group.to.arrival ?: arr).toDouble()
            group.legs.map { ride ->
                val end = (ride.to.arrival ?: arr).toDouble()
                val at = seen[ride.key]?.toDouble() ?: liveAtMs?.div(1000.0)
                val observed = ride.live == LiveState.LIVE_STATE_OBSERVED || ride.live == LiveState.LIVE_STATE_PREDICTED
                val forecast = ride.hasLiveForecast()
                LiveWire.Leg(
                    end = end,
                    rideEnd = rideEnd,
                    at = at,
                    live = observed || forecast,
                    plannedLive = forecast,
                )
            }
        }
    return LiveWire.Poll(
        now = nowMs / 1000.0,
        start = startMs / 1000.0,
        end = endMs / 1000.0,
        legs = legs,
    )
}

internal fun LiveWire.Schedule.delayMs() = (delayS * 1000).toLong()
