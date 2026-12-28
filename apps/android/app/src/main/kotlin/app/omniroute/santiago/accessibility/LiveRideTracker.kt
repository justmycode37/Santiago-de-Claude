package app.omniroute.santiago.accessibility

import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.sameAs
import java.util.Locale
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.StopCall
import kotlin.math.abs
import kotlin.math.floor

/*
 * Native counterpart of src/app/live-say.ts: which live changes of the open or followed journey are worth telling a
 * screen reader. Not every update: a ride that is now 2 min or more later or earlier than last said, a platform that
 * has changed, a ride cancelled; each said once. No Android, no Compose: the tests drive it with plain protobufs.
 */

/** The kind of vehicle as it is said ("Tram 7"); a train is said by its label alone ("S44", "IC 5"). */
internal enum class RideKind(val word: String?) {
    TRAIN(null),
    TRAM("Tram"),
    BUS("Bus"),
    BOAT("Boat"),
    CABLE("Cable car"),
}

internal enum class PlatformNoun {
    PLATFORM,
    STAND,
    PIER,
}

/** How a ride is named in a sentence. */
internal data class RideRef(val kind: RideKind, val label: String)

/** What changed for one ride still to board; [ride] is how it is named. */
internal sealed interface LiveChange {
    val ride: RideRef

    data class Cancelled(override val ride: RideRef) : LiveChange

    data class PlatformChanged(override val ride: RideRef, val noun: PlatformNoun, val platform: String) : LiveChange

    /** [lateMin] > 0 late, < 0 early, 0 on time again; [departureMs] is the expected departure. */
    data class Timing(override val ride: RideRef, val lateMin: Int, val departureMs: Long) : LiveChange
}

/** The platform of a call ('7', '7AB'); [NO_PLATFORM] at a stop without one. As live-vehicles.ts's platformOf. */
internal const val NO_PLATFORM = "–"

internal fun platformOf(stop: StopCall): String = (stop.quay.label + stop.quay.sectors).ifEmpty { NO_PLATFORM }

/** The expected departure in ms, only when the engine gave one (live-say.ts's liveMs; no fallback to the timetable). */
internal fun StopCall.expectedDepartureMs(): Long? = if (hasDep()) Integer.toUnsignedLong(dep) * 1000L else null

/**
 * Whole minutes later than timetabled, 0 without a live forecast to compare (journey-steps.ts's lateMin, with
 * JavaScript's rounding: -1.5 → -1, 1.5 → 2).
 */
internal fun lateMinutes(stop: StopCall): Int {
    if (!hasForecast(stop)) return 0
    val seconds = Integer.toUnsignedLong(stop.dep) - Integer.toUnsignedLong(stop.aimedDep)
    return floor(seconds / 60.0 + 0.5).toInt()
}

private fun hasForecast(stop: StopCall) = stop.hasDep() && stop.live && stop.hasAimedDep()

private val RAIL =
    setOf(
        "IC",
        "ICE",
        "ICN",
        "EC",
        "IR",
        "RJ",
        "RJX",
        "TGV",
        "NJ",
        "EN",
        "PE",
        "GEX",
        "BEX",
        "VAE",
        "EXT",
        "RE",
        "IRE",
        "RB",
        "TER",
        "S",
        "SN",
        "R",
    )
private val TRAM = setOf("T", "TRAM", "M")
private val BOAT = setOf("BAT", "FAE", "BAV")
private val CABLE = setOf("FUN", "PB", "GB", "SL", "LB", "ASC")

internal fun rideKindOf(line: Line): RideKind =
    when (line.mode) {
        Mode.MODE_RAIL,
        Mode.MODE_RACK -> RideKind.TRAIN
        Mode.MODE_TRAM,
        Mode.MODE_METRO -> RideKind.TRAM
        Mode.MODE_BOAT -> RideKind.BOAT
        Mode.MODE_CABLEWAY,
        Mode.MODE_FUNICULAR,
        Mode.MODE_LIFT -> RideKind.CABLE
        Mode.MODE_BUS,
        Mode.MODE_ON_DEMAND -> RideKind.BUS
        // A line the engine gave no usable mode: its category says what it is (as the web's modeOf does); a bus
        // otherwise.
        else ->
            line.category.uppercase(Locale.ROOT).let {
                when (it) {
                    in RAIL -> RideKind.TRAIN
                    in TRAM -> RideKind.TRAM
                    in BOAT -> RideKind.BOAT
                    in CABLE -> RideKind.CABLE
                    else -> RideKind.BUS
                }
            }
    }

/** "Platform" for a track, "Pier" for a pier, else the stand; a quay with no noun by the kind of vehicle. */
internal fun platformNounOf(quay: Quay, kind: RideKind): PlatformNoun =
    when (quay.noun) {
        QuayNoun.QUAY_NOUN_TRACK -> PlatformNoun.PLATFORM
        QuayNoun.QUAY_NOUN_PIER -> PlatformNoun.PIER
        QuayNoun.QUAY_NOUN_EDGE,
        QuayNoun.QUAY_NOUN_STOP,
        QuayNoun.QUAY_NOUN_BAY -> PlatformNoun.STAND
        else ->
            when (kind) {
                RideKind.TRAIN,
                RideKind.CABLE -> PlatformNoun.PLATFORM
                RideKind.BOAT -> PlatformNoun.PIER
                else -> PlatformNoun.STAND
            }
    }

internal class LiveRideTracker(private val nowMs: () -> Long) {
    private class Said(var late: Int, var platform: String, var cancelled: Boolean)

    private var tracked: Journey? = null
    private val said = ArrayList<Said>()
    private var silentNext = false

    /** Forget everything (no journey is open or followed): the next one is taken as it is. */
    fun reset() {
        tracked = null
        said.clear()
        silentNext = false
    }

    /**
     * The next journey given is taken as it is, nothing said of what happened meanwhile (the app was out of sight: the
     * sheet shows it as you come back; the web says nothing in a hidden tab either).
     */
    fun rebase() {
        silentNext = true
    }

    /**
     * The journey as it is now. The first time (and for another journey) it only becomes what changes are measured
     * from: the rides as planned, or as the sheet already shows them. Later the changes since the last time are
     * returned, once each; a change not worth saying (under 2 min, a platform that comes back unnamed) is not.
     */
    fun update(journey: Journey?): List<LiveChange> {
        if (journey == null) {
            reset()
            return emptyList()
        }
        val rides = journey.parts().filterIsInstance<Part.Ride>()
        val known = tracked
        if (silentNext || known == null || !journey.sameAs(known) || said.size != rides.size) {
            tracked = journey
            silentNext = false
            said.clear()
            rides.mapTo(said) { Said(lateMinutes(it.from), platformOf(it.from), it.cancelled) }
            return emptyList()
        }
        tracked = journey
        val now = nowMs()
        val news = ArrayList<LiveChange>()
        rides.forEachIndexed { i, ride ->
            val last = said[i]
            val late = lateMinutes(ride.from)
            val platform = platformOf(ride.from)
            val off = ride.cancelled
            val dep = ride.from.expectedDepartureMs()
            if (dep == null || dep < now - BOARDED_MS) { // boarded or gone: the state as it is, nothing to say
                last.late = late
                last.platform = platform
                last.cancelled = off
                return@forEachIndexed
            }
            val kind = rideKindOf(ride.first.line)
            val name = RideRef(kind, lineLabel(ride.first.line).ifEmpty { ride.first.line.category })
            if (off && !last.cancelled) news += LiveChange.Cancelled(name)
            else if (!off) {
                if (platform != last.platform && platform != NO_PLATFORM && last.platform != NO_PLATFORM) {
                    news += LiveChange.PlatformChanged(name, platformNounOf(ride.from.quay, kind), platform)
                }
                if (abs(late - last.late) >= MIN_SHIFT_MIN) {
                    news += LiveChange.Timing(name, late, dep)
                    last.late = late
                }
            }
            if (platform != NO_PLATFORM) last.platform = platform
            last.cancelled = off
        }
        return news
    }

    companion object {
        /** A ride is said to be late or early again only when it moved by this many minutes since last said. */
        const val MIN_SHIFT_MIN = 2

        /** A departure this long past is a ride boarded or gone: nothing is said of it. */
        const val BOARDED_MS = 60_000L
    }
}
