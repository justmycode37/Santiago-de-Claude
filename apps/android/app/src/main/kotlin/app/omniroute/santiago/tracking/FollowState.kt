package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.FollowWire
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Trip
import kante.v1.Via

/** Something about the trip that needs you: shown in the sheet (and once as an alert). */
enum class FollowNotice {
    /** GPS has been off the trip's way for a while. */
    OFF_ROUTE,
    /** The ride you were going to take has left without you (`FollowState.missedLeg`). */
    MISSED,
    /** A ride still to come is cancelled. */
    CANCELLED,
    /** The live timetable skips a stop where this journey expects you to board or get off. */
    STOP_SKIPPED,
    /** The live times leave no time for a change. */
    CHANGE_TOO_TIGHT,
    /** Moving like a vehicle, but on none of the planned rides. */
    OTHER_VEHICLE,
}

/**
 * A journey being followed. `journey` carries the live times (each ride's stop calls as Kante last answered for its
 * trip, a rerouted walk as the engine walked it again). `legIndex` is the leg you are on: by GPS when it follows you,
 * else by the live timetable. `position` is where you are, on the walking route or the ride's line where GPS puts you
 * near it (else as GPS says; without GPS, where the timetable places you); `bearing` the direction you go (GPS course
 * while moving, else the trip's line there).
 */
data class FollowState(
    val journey: Journey,
    val legIndex: Int,
    val position: Coord?,
    val bearing: Float?,
    val from: String = "",
    val to: String = "",
    /** GPS follows you (else the live timetable places you). */
    val gps: Boolean = false,
    val accuracyM: Float? = null,
    /** 0…1 along the current leg, and along the whole trip (by distance). */
    val legProgress: Float = 0f,
    val tripProgress: Float = 0f,
    /** The trip has not started yet (more than a minute before its first leg). */
    val upcoming: Boolean = false,
    val arrived: Boolean = false,
    val offRoute: Boolean = false,
    /** A walk from where you are is being asked for. */
    val rerouting: Boolean = false,
    val missedLeg: Int? = null,
    /** On board the current ride, by GPS (well along it after it left) or by the timetable without GPS. */
    val onBoard: Boolean = false,
    /** The current ride's vehicle, by the live data. */
    val vehicle: Coord? = null,
    /** The current ride's next stop (on board), or where it is boarded (before). */
    val nextStop: String? = null,
    val nextStopAtMs: Long? = null,
    /** Stops still to go before getting off (on board). */
    val stopsToGo: Int? = null,
    /** The next stop is where you get off. */
    val getOffNext: Boolean = false,
    /** The vehicle comes into the stop where you get off, or stands there. */
    val getOffNow: Boolean = false,
    /** When the current leg ends (a walk: when you get there; a ride: its live arrival), ms. */
    val legEndMs: Long? = null,
    /** When the next ride leaves (a walk or a change leading to one), ms. */
    val nextDepMs: Long? = null,
    /** Expected arrival at the destination, ms. */
    val arrivalMs: Long? = null,
    /** The walk direction to follow, on a walk. */
    val walk: WalkGuidance? = null,
    /** When the newest live answer came (ms), and whether that is over 75 s ago; offline: no network. */
    val liveAtMs: Long? = null,
    val liveStale: Boolean = false,
    val offline: Boolean = false,
    val notices: Set<FollowNotice> = emptySet(),
    val startedAtMs: Long = 0,
    /**
     * A confirmed different vehicle than the planned one, with the journey from on board it to the destination, waiting
     * for "Update route" (Follow.acceptRideOffer) or "No" (Follow.dismissRideOffer). null: none.
     */
    val rideOffer: RideOffer? = null,
    /** Whether they have been at this place on the way, which only they know (Follow.answerVia). */
    val viaQuestion: ViaQuestion? = null,
    /** [journey] with the engine's times alone: what is asked about, kept or shared. */
    val engineJourney: Journey = journey,
    /** The rides they have been on, by their legs. */
    val riding: Set<Int> = emptySet(),
)

/** "Have you been to …?", until they answer or put it away. */
data class ViaQuestion(internal val id: Long, val via: Via)

/**
 * "Looks like you are on the 10 to Ostring: update route?" The fixes fitted that trip twice in a row, and the engine
 * planned a sensible way to the destination from on board it ([journey]). [says]: what the rules say of it. Accepting
 * starts following that journey; dismissing leaves that vehicle alone for the rest of the trip.
 */
@ConsistentCopyVisibility
data class RideOffer internal constructor(val trip: Trip, val journey: Journey, internal val says: FollowWire.Offer) {
    /** `tripId|serviceDate` */
    val key: String
        get() = says.key

    /** The line as the badges read it, and where the vehicle goes. */
    val line: String
        get() = lineLabel(trip.line).ifEmpty { trip.line.category }

    val headsign: String
        get() = trip.headsign

    /** The stop it calls at next, as the fixes place you (null: not known). */
    val nextStop: String?
        get() = says.nextSeq?.let { seq -> trip.callsList.firstOrNull { it.seq == seq } }?.let(::stopName)
}
