package app.omniroute.santiago.journeys

import androidx.compose.runtime.Composable
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.ui.tr
import java.time.LocalDate
import kante.v1.Journey
import org.json.JSONArray
import org.json.JSONObject

/** Times cross the shared journey boundary in seconds. Names and localized phrases remain here. */
internal data class DepartureState(val kind: String, val seconds: Int, val gone: Boolean, val walk: Boolean) {
    @Composable
    fun message(): String =
        when (kind) {
            "cancelled" -> tr("Cancelled")
            "aboard" -> tr("On board")
            "left" -> phrase("Left {1} ago", if (seconds < 60) tr("< 1 min") else duration(seconds))
            "now" -> tr(if (walk) "Leave now" else "Leaves now")
            "soon" -> phrase(if (walk) "Leave in {1} min" else "Leaves in {1} min", seconds / 60)
            else -> ""
        }
}

internal fun Journey.departureState(now: Long, blocked: Boolean = false): DepartureState {
    val leg = legsList.firstOrNull()
    val walk = leg?.hasWalk() == true
    val aboard = leg?.hasRide() == true && leg.ride.onboard
    val off = !aboard && cancelled
    val input =
        JSONObject()
            .put("seconds", firstDepartureEpoch() - now)
            .put("aboard", aboard)
            .put("cancelled", off)
            .put("blocked", blocked)
            .put("unavailable", leg == null || (walk && leg.walk.directionsUnavailable))
    val result = Rules.ask(RuleName.JOURNEY, JSONObject().put("departure", input)) as? JSONObject
    if (result != null)
        return DepartureState(result.getString("kind"), result.getInt("seconds"), result.getBoolean("gone"), walk)
    // A build without the library still shows absolute times and cancellations.
    return DepartureState(if (off) "cancelled" else if (aboard) "aboard" else "clock", 0, off, walk)
}

@Composable internal fun departureMessage(journey: Journey, now: Long): String = journey.departureState(now).message()

internal data class RideProgress(val ride: Part.Ride, val ahead: Int) {
    @Composable
    fun message(): String {
        val stop = ride.to.quay.stationName
        val at = swissTime(ride.to.arrival)
        val text =
            if (ahead > 1) tr("Get off at") + " " + stop + " · " + phrase("{1} stops", ahead) + " · " + at
            else phrase("Next stop: {1} · {2}", stop, at)
        return lineLabel(ride.first.line) + " " + text
    }
}

internal fun rideProgress(rides: List<Part.Ride>, now: Long): RideProgress? {
    val times = JSONArray()
    for (ride in rides) {
        val stops = JSONArray()
        for (call in ride.intermediate() + ride.to) {
            val at = if (call.skipped) null else call.arrival ?: call.departure
            stops.put(at ?: JSONObject.NULL)
        }
        times.put(JSONObject().put("dep", ride.from.departure).put("arr", ride.to.arrival).put("stops", stops))
    }
    val input = JSONObject().put("now", now).put("rides", times)
    val result = Rules.ask(RuleName.JOURNEY, JSONObject().put("progress", input)) as? JSONObject ?: return null
    return RideProgress(rides.getOrNull(result.getInt("ride")) ?: return null, result.getInt("ahead"))
}

internal data class JourneySummary(
    val nights: Int,
    val showDay: Boolean,
    val sectors: String,
    val gap: String,
    val warnings: List<String>,
)

/** Use the displayed arrival and individual vehicle times, never the planned walking duration as a connection gap. */
internal fun Journey.summary(
    today: LocalDate,
    rides: List<Part.Ride>,
    changes: List<Transfer>,
    missed: Boolean,
): JourneySummary {
    val start = swissDate(dep)
    val connections = JSONArray()
    for (i in 1 until rides.size) {
        val next = rides[i]
        val change = changes.firstOrNull { it.after.index == next.index }
        connections.put(
            JSONObject()
                .put("arr", rides[i - 1].to.arrival)
                .put("dep", next.from.departure)
                .put("stayS", change?.stayS ?: 0),
        )
    }
    val moved = alertsList.any { it.text == PLATFORM_CHANGED }
    val sectors = rides.firstOrNull()?.from?.quay?.sectors.orEmpty()
    val query =
        JSONObject()
            .put("today", today.toEpochDay())
            .put("startDay", start.toEpochDay())
            .put("endDay", swissDate(shownArr).toEpochDay())
            .put("changes", connections)
            .put("missed", missed)
            .put("sectors", sectors)
            .put("longWalk", longWalk)
            .put("changedWalk", moved)
    val answer =
        Rules.ask(RuleName.JOURNEY, JSONObject().put("summary", query)) as? JSONObject
            ?: return JourneySummary(
                0,
                start != today,
                sectors,
                "",
                listOfNotNull(
                    "Longer than your maximum walk".takeIf { longWalk },
                    PLATFORM_CHANGED.takeIf { moved },
                ),
            )
    val warnings = answer.getJSONArray("warnings")
    val gap =
        if (answer.isNull("gapS")) ""
        else (if (answer.getBoolean("minimum")) "≥ " else "") + exactDuration(answer.getInt("gapS"))
    return JourneySummary(
        answer.getInt("nights"),
        answer.getBoolean("showDay"),
        answer.getString("sectors"),
        gap,
        (0 until warnings.length()).map {
            when (warnings.getString(it)) {
                "platform" -> PLATFORM_CHANGED
                "longWalk" -> "Longer than your maximum walk"
                else -> error("Unknown journey warning")
            }
        },
    )
}
