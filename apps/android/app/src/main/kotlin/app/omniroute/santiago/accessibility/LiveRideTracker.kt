package app.omniroute.santiago.accessibility

import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.minutesFromSchedule
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.journeys.shownLine
import app.omniroute.santiago.kante.LiveWire
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.StopCall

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

    data class StopSkipped(override val ride: RideRef, val station: String) : LiveChange

    data class PlatformChanged(override val ride: RideRef, val noun: PlatformNoun, val platform: String) : LiveChange

    /** [lateMin] > 0 late, < 0 early, 0 on time again; [departureMs] is the expected departure. */
    data class Timing(override val ride: RideRef, val lateMin: Int, val departureMs: Long) : LiveChange
}

/** The platform of a call ('7', '7AB'); [NO_PLATFORM] at a stop without one. As live-vehicles.ts's platformOf. */
internal const val NO_PLATFORM = "–"

internal fun platformOf(stop: StopCall): String = (stop.quay.label + stop.quay.sectors).ifEmpty { NO_PLATFORM }

/** The expected departure in ms, only when the engine gave one (live-say.ts's liveMs; no fallback to the timetable). */
internal fun StopCall.expectedDepartureMs(): Long? = if (hasDep()) Integer.toUnsignedLong(dep) * 1000L else null

internal fun lateMinutes(stop: StopCall): Int = if (stop.live) stop.minutesFromSchedule(boarding = true) ?: 0 else 0

internal fun rideKindOf(line: Line): RideKind = RideKind.valueOf(shownLine(line).mode.name)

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

/** One Rust announcement snapshot for the open or followed journey. */
internal class LiveRideTracker(private val nowMs: () -> Long) {
    private var tracked: Journey? = null
    private var state: List<LiveWire.Memory>? = null

    fun reset() {
        tracked = null
        state = null
    }

    /** Refresh without speaking changes that happened while the app was hidden. */
    fun rebase() {
        state = null
    }

    private fun Part.Ride.snapshot(riding: Set<Int>) =
        LiveWire.Ride(
            late = lateMinutes(from),
            platform = platformOf(from),
            cancelled = cancelled,
            aboard = first.onboard || legs.indices.any { index + it in riding },
            skipFrom = from.skipped,
            skipTo = to.skipped,
            dep = from.expectedDepartureMs()?.toDouble(),
            arr = if (to.hasArr()) Integer.toUnsignedLong(to.arr) * 1000.0 else null,
        )

    /** [riding]: the legs they have been on, where the journey is the one followed. */
    fun update(journey: Journey?, riding: Set<Int> = emptySet()): List<LiveChange> {
        if (journey == null) {
            reset()
            return emptyList()
        }
        val rides = journey.parts().filterIsInstance<Part.Ride>()
        val answer =
            LiveWire.news(
                LiveWire.News(
                    now = nowMs().toDouble(),
                    state = state?.takeIf { journey.sameAs(tracked) },
                    rides = rides.map { it.snapshot(riding) },
                ),
            )
        tracked = journey
        state = answer?.state
        return answer?.news.orEmpty().map { change ->
            val ride = rides[change.ride]
            val kind = rideKindOf(ride.first.line)
            val name = RideRef(kind, lineLabel(ride.first.line))
            when (change.kind) {
                LiveWire.Kind.CANCELLED -> LiveChange.Cancelled(name)
                LiveWire.Kind.FROM -> LiveChange.StopSkipped(name, ride.from.quay.stationName)
                LiveWire.Kind.TO -> LiveChange.StopSkipped(name, ride.to.quay.stationName)
                LiveWire.Kind.PLATFORM ->
                    LiveChange.PlatformChanged(name, platformNounOf(ride.from.quay, kind), platformOf(ride.from))
                LiveWire.Kind.TIMING ->
                    LiveChange.Timing(name, lateMinutes(ride.from), ride.from.expectedDepartureMs()!!)
            }
        }
    }
}
