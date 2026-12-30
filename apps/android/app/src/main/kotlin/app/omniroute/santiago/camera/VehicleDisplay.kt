package app.omniroute.santiago.camera

import kante.v1.Due
import kante.v1.DueResponse
import kante.v1.RideLeg
import org.json.JSONArray
import org.json.JSONObject

internal const val BOARD_TTL = 40_000L

/** A departure as the timetable names it. */
internal data class Display(val line: String, val destination: String) {
    val title
        get() = "$line → $destination"
}

private fun Due.display() = Display(line.name, headsign)

private fun Due.isRun(ride: RideLeg) =
    tripId.isNotBlank() &&
        tripId == ride.tripId &&
        serviceDate.isNotBlank() &&
        serviceDate == ride.serviceDate &&
        seq == ride.from.seq

/** Bind a departure to the right visit on a loop, even when the trip and day match twice. */
internal class DepartureBoard(
    val response: DueResponse,
    val receivedAt: Long,
    val ride: RideLeg?,
    val stationId: String? = ride?.from?.quay?.stationId,
    val through: Boolean = false,
) {
    val planned = ride?.let { r -> response.dueList.firstOrNull { it.isRun(r) } }

    /** Include departed runs. The vehicle visible outside may still be there when the timetable says it has left. */
    val runs: List<Due> = response.dueList.filterNot { it.cancelled }
    val complete
        get() = response.complete && !response.truncated

    fun fresh(now: Long) = now - receivedAt in 0 until BOARD_TTL

    fun listed(display: Display) = runs.any { it.display() == display }
}

/** For each departure a name of what its display shows: the same name, the same display. */
private fun Sight.displays(
    names: List<Pair<Display, List<String>>>,
    wanted: Int?,
    before: List<String>,
    at: Double? = null,
    boarding: JSONObject? = null,
): JSONObject? {
    val departures = JSONArray()
    for ((name, vias) in names) {
        departures.put(
            JSONObject().put("line", name.line).put("destination", name.destination).put("vias", JSONArray(vias)),
        )
    }
    val board = JSONObject().put("departures", departures).put("wanted", wanted).put("before", JSONArray(before))
    return ask("departures", board.put("at", at).put("boarding", boarding))
}

/** The wanted ride occupies slot zero. The same board order is used for all other displays and their service flags. */
private fun DepartureBoard.boarding(ride: RideLeg): JSONObject {
    val entries = JSONArray()
    for (run in runs) {
        entries.put(
            JSONObject()
                .put("planned", run.isRun(ride))
                .put("pickup", run.pickup)
                .put("departs", run.hasDep())
                .put("servesTo", if (run.hasServesTo()) run.servesTo else null),
        )
    }
    val unavailable = ride.cancelled || ride.from.skipped || (!through && ride.to.skipped) || planned?.cancelled == true
    return JSONObject()
        .put("at", receivedAt / 1000.0)
        .put("complete", complete)
        .put("through", through)
        .put("unavailable", unavailable)
        .put("runs", entries)
}

/** Whether two departures have one and the same display. */
internal fun Display.looksLike(other: Display): Boolean {
    val both =
        Sight()
            .use { it.displays(listOf(this to emptyList(), other to emptyList()), null, emptyList()) }
            ?.getJSONArray("displays") ?: return false
    return both.length() == 2 && !both.isNull(0) && both.get(0) == both.get(1)
}

/** A board as its vehicles show it, ready to be compared with what is read on them. */
internal class Displays(val board: DepartureBoard?, sight: Sight, at: Double? = null) {
    private val ride = board?.ride
    private val runs = board?.runs.orEmpty()
    private val before = ride?.intermediateList.orEmpty().map { it.quay.stationName }

    /** The ride one waits for comes first, however the board lists it, and also where it does not. */
    private val names: List<Pair<Display, List<String>>> = buildList {
        if (ride != null) {
            val run = board?.planned?.takeIf { it.line.name.isNotBlank() && it.headsign.isNotBlank() }
            add(
                if (run != null) run.display() to run.viasList
                else Display(ride.line.name, ride.headsign) to emptyList(),
            )
        }
        for (run in runs) add(run.display() to run.viasList)
    }
    private val result =
        sight.displays(names, if (ride == null) null else 0, before, at, ride?.let { board?.boarding(it) })
    private val shown = result?.getJSONArray("displays")

    val canBoard = result?.optBoolean("canBoard") == true

    /** Indices in the shared answer refer to the board prepared above. Use its published names for taps. */
    fun label(box: ViewBox, track: JSONObject): VehicleLabel? {
        val kind = track.getString("kind")
        if (shown == null || shown.length() != names.size || kind == "none") return null
        val said = track.optJSONObject("answer")
        if (said == null) {
            val raw = track.optString("raw")
            return if (raw.isBlank()) null else VehicleLabel(box, emptyList(), Verdict.DISPLAY, raw)
        }
        val frames = track.getInt("frames")
        val shows = said.getString("shows")
        val kinds = said.getJSONArray("departures").each { kind -> getJSONArray(kind).each { getInt(it) } }
        val end = if (said.isNull("endsBefore")) null else before[said.getInt("endsBefore")]
        val verdict =
            when {
                kind == "green" -> Verdict.YOURS
                kind != "red" || ride == null || shown.isNull(0) -> Verdict.DISPLAY
                shows == "outOfService" -> Verdict.CLOSED
                end != null -> Verdict.SHORT_TURN
                else -> Verdict.OTHER
            }
        if (verdict == Verdict.DISPLAY && kinds.isEmpty()) return null
        val titles =
            if (kinds.isEmpty()) listOfNotNull(end).map { Display(names[0].first.line, it) }
            else
                kinds.map { kind ->
                    kind.map { names[it].first }.let { all -> all.firstOrNull { board?.listed(it) == true } ?: all[0] }
                }
        return VehicleLabel(
            box,
            titles,
            verdict,
            observations = frames.coerceAtMost(2),
            confidence = said.getDouble("sure").toFloat(),
        )
    }
}

internal enum class Verdict {
    DISPLAY,
    YOURS,
    OTHER,
    SHORT_TURN,
    CLOSED,
}
