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
): List<String?> {
    val departures = JSONArray()
    for ((name, vias) in names) {
        departures.put(
            JSONObject().put("line", name.line).put("destination", name.destination).put("vias", JSONArray(vias)),
        )
    }
    val board = JSONObject().put("departures", departures).put("wanted", wanted).put("before", JSONArray(before))
    return ask("departures", board)
        ?.getJSONArray("displays")
        ?.each { if (isNull(it)) null else getString(it) }
        .orEmpty()
}

/** Whether two departures have one and the same display. */
internal fun Display.looksLike(other: Display): Boolean {
    val both = Sight().use { it.displays(listOf(this to emptyList(), other to emptyList()), null, emptyList()) }
    return both.size == 2 && both[0] != null && both[0] == both[1]
}

/** A board as its vehicles show it, ready to be compared with what is read on them. */
internal class Displays(val board: DepartureBoard?, private val sight: Sight) {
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
    private val shown = sight.displays(names, if (ride == null) null else 0, before)

    /** What the ride one waits for shows, where that is known. */
    private val own = if (ride == null) null else shown.firstOrNull()
    val knowsOwn
        get() = own != null

    /** Nothing here shows anything else, so nothing could prove a misreading wrong. */
    val isAlone = shown.all { it == null || it == own }

    /** Every departure that shows the same as the ride one waits for stops here, and where one gets off. */
    val canBoard: Boolean = run {
        if (board == null || ride == null || own == null || !board.complete) return@run false
        if (ride.cancelled || ride.from.skipped || (!board.through && ride.to.skipped)) return@run false
        if (board.planned?.cancelled == true) return@run false
        val same = runs.filterIndexed { i, _ -> shown[i + 1] == own }
        same.isNotEmpty() &&
            same.all { run ->
                // Due serves_to only covers this trip id. A lookalike terminating at the service
                // boundary cannot stand in for the vehicle that continues with you still aboard.
                run.pickup &&
                    run.hasDep() &&
                    (!board.through || run.isRun(ride)) &&
                    (if (run.hasServesTo()) run.servesTo else run.isRun(ride))
            }
    }

    /** What one picture of a vehicle says, as the answer to "display" gave it; null where that is nothing for sure. */
    fun compare(at: Long, seen: JSONObject): Observation? {
        val said = sight.ask("compare", seen) ?: return null
        val sure = said.getDouble("sure").toFloat()
        return when (val shows = said.getString("shows")) {
            "outOfService" -> Observation(at, emptyList(), emptySet(), sure, closed = true)
            "unlisted" -> if (board == null) null else Observation(at, emptyList(), emptySet(), sure, unlisted = true)
            "wanted",
            "other" -> {
                val kinds = said.getJSONArray("departures").each { kind -> getJSONArray(kind).each { getInt(it) } }
                val end = if (said.isNull("endsBefore")) null else before[said.getInt("endsBefore")]
                Observation(
                    at,
                    // (by the name the board has for it, as only that can be opened)
                    if (kinds.isEmpty()) listOfNotNull(end).map { Display(names[0].first.line, it) }
                    else
                        kinds.map { kind ->
                            kind.map { names[it].first }.let { all -> all.firstOrNull(::isListed) ?: all[0] }
                        },
                    kinds.mapNotNull { shown[it[0]] }.toSet(),
                    sure,
                    yours = shows == "wanted",
                    endsBefore = end,
                )
            }
            else -> null
        }
    }

    private fun isListed(name: Display) = board?.listed(name) == true
}

internal enum class Verdict {
    DISPLAY,
    YOURS,
    OTHER,
    SHORT_TURN,
    CLOSED,
}

/** One independent display observation. Its confidence never includes the departure time. */
internal data class Observation(
    val at: Long,
    /** The departures it can be, as the timetable names them, and what their displays are called ([Displays]). */
    val names: List<Display>,
    private val shown: Set<String>,
    val confidence: Float,
    val closed: Boolean = false,
    /** Nothing that leaves here. It names no vehicle, and only speaks against what was read before. */
    val unlisted: Boolean = false,
    private val yours: Boolean = false,
    /** The line one waits for, but it ends at this stop on the way. */
    private val endsBefore: String? = null,
) {
    /** It ends too early by its display alone: the board has no such departure. */
    val endsUnlisted
        get() = endsBefore != null && shown.isEmpty()

    fun agrees(other: Observation) =
        closed == other.closed &&
            unlisted == other.unlisted &&
            endsBefore == other.endsBefore && (endsBefore != null || shown == other.shown)

    /** [pictures] in a row said so, over [lasted] ms. */
    fun verdict(displays: Displays?, now: Long, pictures: Int, lasted: Long): Verdict {
        val repeated = pictures >= 2
        return when {
            displays?.board?.fresh(now) != true || !displays.knowsOwn -> Verdict.DISPLAY
            closed -> if (repeated) Verdict.CLOSED else Verdict.DISPLAY
            yours -> {
                val enough =
                    if (displays.isAlone) pictures >= 3 && lasted >= 800 else repeated || confidence >= .6f
                if (enough && displays.canBoard) Verdict.YOURS else Verdict.DISPLAY
            }
            !repeated -> Verdict.DISPLAY
            endsBefore != null -> Verdict.SHORT_TURN
            else -> Verdict.OTHER
        }
    }
}
