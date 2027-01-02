package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.formationRule
import app.omniroute.santiago.transfers.directionsUnavailable
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.AlertKind
import kante.v1.ChangeLevel
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal val swissZone: ZoneId = ZoneId.of("Europe/Zurich")
private val clock = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(swissZone)

internal fun swissTime(epoch: Int?): String =
    if (epoch == null) "–:–" else clock.format(Instant.ofEpochSecond(epoch.toLong()))

internal fun swissDate(epoch: Int) = Instant.ofEpochSecond(epoch.toLong()).atZone(swissZone).toLocalDate()

// Keep transfers precise when seconds matter, but don't show 1 min 35 s as 2 min to spare.
internal fun duration(seconds: Int): String {
    if (seconds in 1..59) return "1 min"
    val minutes = (seconds.coerceAtLeast(0) / 60.0).roundToInt()
    val hours = minutes / 60
    val remain = minutes % 60
    return when {
        hours == 0 -> "$minutes min"
        remain == 0 -> "$hours h"
        else -> "$hours h " + remain.toString().padStart(2, '0') + " min"
    }
}

/**
 * From one time to another as their clocks show them, so that a length beside two times adds up: 08:00 – 08:23 is 23
 * min, whatever their seconds.
 */
internal fun shownDuration(from: Int, to: Int): String = duration(shownSeconds(from, to))

/** Signed difference of the displayed minutes, so 08:12 to 08:20:30 is +8. */
internal fun shownMinutes(from: Int, to: Int): Int = shownMinutes(from.toUInt().toLong(), to.toUInt().toLong())

internal fun shownMinutes(from: Long, to: Long): Int = (to / 60 - from / 60).toInt()

internal fun shownSeconds(from: Int, to: Int): Int {
    val minutes = shownMinutes(from, to)
    return if (minutes > 0) minutes * 60 else (to - from).coerceIn(0, 59)
}

internal fun exactDuration(seconds: Int): String =
    when {
        seconds < 60 -> seconds.coerceAtLeast(0).toString() + " s"
        seconds in 61..89 -> "1 min " + (seconds - 60) + " s"
        else -> duration(seconds / 60 * 60)
    }

/** To ten metres: nobody walks 183 m to the metre. */
internal fun distance(metres: Int): String =
    if (metres < 995) "${maxOf(10, (metres / 10.0).roundToInt() * 10)} m"
    else String.format(Locale.getDefault(), "%.1f km", metres / 1000.0)

internal val StopCall.arrival: Int?
    get() =
        when {
            hasArr() -> arr
            hasAimedArr() -> aimedArr
            else -> null
        }

internal val StopCall.departure: Int?
    get() =
        when {
            hasDep() -> dep
            hasAimedDep() -> aimedDep
            else -> null
        }

/**
 * After its last ride there are only some steps: no walk, as the engine says and as long as we measured no other one.
 */
internal val Journey.endsWithSteps: Boolean
    get() =
        legsCount > 1 &&
            getLegs(legsCount - 1).hasWalk() &&
            said.arrive > 0 &&
            !said.hasFreeAt() &&
            plan.legsList.last().walk.durationS == legsList.last().walk.durationS

/**
 * When one is there, as it is shown: where one walks at the end, to the nearest minute, so that ride and walk add up
 * (11:32 and 3 min is 11:35).
 */
internal val Journey.shownArr: Int
    get() =
        when {
            legsCount < 2 || !getLegs(legsCount - 1).hasWalk() -> arr
            endsWithSteps -> said.arrive
            else -> Math.floorDiv(arr + 30, 60) * 60
        }

internal fun RideLeg.calls(): List<StopCall> = listOf(from) + intermediateList + to

/**
 * How late its first ride leaves (below 0: early), where the engine holds it worth a word in a list or at the top, else
 * 0. Null: no live time is known, or nothing is said yet.
 */
internal fun Journey.startDelay(): Int? =
    if (hasSaid()) legsList.firstOrNull { it.hasRide() }?.ride?.from?.delay(true)?.let { said.lateMin } else null

internal fun StopCall.minutesFromSchedule(boarding: Boolean): Int? =
    when {
        boarding && hasDep() && hasAimedDep() -> shownMinutes(aimedDep, dep)
        !boarding && hasArr() && hasAimedArr() -> shownMinutes(aimedArr, arr)
        else -> null
    }

/** Only show a forecast at a stop the vehicle serves. */
internal fun StopCall.delay(boarding: Boolean): Int? = if (live && !skipped) minutesFromSchedule(boarding) else null

/** The train of this trip that does run but leaves out by now where one gets on or off, and that stop. */
internal val Journey.leftOut: Pair<RideLeg, String>?
    get() =
        parts()
            .filterIsInstance<Part.Ride>()
            .filter { !it.cancelled }
            // (not where one stays on board, nor where one got on before)
            .firstNotNullOfOrNull { ride ->
                if (ride.from.skipped && !ride.first.onboard) ride.first to ride.from.quay.stationName
                else if (ride.to.skipped) ride.legs.last() to ride.to.quay.stationName else null
            }

internal val Journey.cancelled: Boolean
    get() =
        legsList.any { it.hasRide() && it.ride.cancelled } ||
            alertsList.any { it.kind == AlertKind.ALERT_KIND_CANCELLED }

/** One of its changes, or the first ride where one walks to a place to stay at before it. */
internal val Journey.missed: Boolean
    get() = said.first.level == ChangeLevel.CHANGE_LEVEL_MISSED || transfers().any { it.missed }
internal val Journey.longWalk: Boolean
    get() = alertsList.any { it.kind == AlertKind.ALERT_KIND_LONG_WALK }
internal val Journey.unknownWalk: Boolean
    get() = legsList.any { it.hasWalk() && it.walk.directionsUnavailable }

/**
 * A place the trip was asked to go through, and how long to stay there. [passing]: the vehicle stops there and one
 * stays on it. [before]: it comes before the ride it is said beside, or where that is boarded.
 */
internal data class Stopover(
    val name: String,
    val stayS: Int,
    val passing: StopCall? = null,
    val before: Boolean = false,
)

/**
 * Groups through trains the same way as engine-journey.ts. Indices always point into the original Journey.legs,
 * including after a through train or a transfer of zero metres.
 */
internal sealed interface Part {
    val index: Int

    data class Foot(override val index: Int, val walk: Walk) : Part

    /**
     * [via]: where this ride goes, or on the way. [turns]: the legs where the vehicle goes on as another line or to
     * another place while you stay on board.
     */
    data class Ride(
        override val index: Int,
        val legs: List<RideLeg>,
        val vias: List<Stopover> = emptyList(),
        val turns: List<Int> = emptyList(),
        /** Between two legs is one stop: as it is left. */
        val stops: List<StopCall> =
            legs.dropLast(1).flatMap { listOf(it.from) + it.intermediateList } + legs.last().calls(),
    ) : Part {
        val first
            get() = legs.first()

        val from: StopCall
            get() = first.from

        val to: StopCall
            get() = legs.last().to

        val cancelled
            get() = legs.any { it.cancelled }

        val via
            get() = vias.firstOrNull()

        fun intermediate(): List<StopCall> = stops.drop(1).dropLast(1)
    }
}

/** A train that is split on the way: the part to be in goes to [destination]. */
internal data class TrainSplit(val next: RideLeg, val at: String, val destination: String)

/**
 * As in apps/web/src/train-split.ts: a headsign names all the places the coupled parts go to, with "|" between them.
 */
internal val Part.Ride.split: TrainSplit?
    get() {
        if (legs.size < 2) return null
        val input = legs.map { leg ->
            JSONObject()
                .put("rail", leg.line.mode == Mode.MODE_RAIL)
                .put("stay", leg.stayOnBoard)
                .put("from", leg.from.quay.stationId)
                .put("to", leg.to.quay.stationId)
                .put("station", leg.from.quay.stationName)
                .put("headsign", leg.headsign)
        }
        val result = formationRule("split", JSONArray(input)) as? JSONObject ?: return null
        return TrainSplit(legs[result.getInt("next")], result.getString("at"), result.getString("destination"))
    }

/** The gap includes the walk, not a stay at a via. Spare time is what remains at the next platform. */
internal data class Transfer(
    val before: Part.Ride,
    val after: Part.Ride,
    val gap: Int,
    val spare: Int,
    val walks: List<Part.Foot>,
    /** How long to stay on the way, at a via. */
    val stayS: Int = 0,
    private val level: SpareLevel = SpareLevel.OK,
) {
    val officialSeconds = walks.firstNotNullOfOrNull { it.walk.officialMinS.takeIf { n -> n > 0 } }
    val missingPath = walks.any { it.walk.directionsUnavailable }
    val missed
        get() = level == SpareLevel.MISSED

    /** [marginS]: how long they want to have at every change. */
    fun level(marginS: Int = 0): SpareLevel =
        if (level == SpareLevel.OK && !missingPath && spare < marginS) SpareLevel.TIGHT else level

    val key
        get() = walks.firstOrNull()?.index ?: after.index
}
