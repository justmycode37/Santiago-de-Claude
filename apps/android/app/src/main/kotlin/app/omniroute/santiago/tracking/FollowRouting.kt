package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.asked
import app.omniroute.santiago.journeys.course
import app.omniroute.santiago.journeys.viasAhead
import app.omniroute.santiago.journeys.withoutLabels
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.TimelineWire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.util.Base64
import kante.v1.Choose
import kante.v1.Journey
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.VehiclesRequest
import kante.v1.Via
import kante.v1.Walk
import kante.v1.WalkRequest

/**
 * One immutable routing snapshot for manual replans, detected rides and automatic walk reroutes. A change replaces the
 * snapshot even after A → B → A. Requests retained by the old snapshot can therefore be dropped by identity, including
 * stale failures that would put planning into backoff.
 */
internal class FollowRouting(val options: PlanOptions) {
    fun updated(next: PlanOptions) = if (next == options) this else FollowRouting(next)

    suspend fun nearby(client: KanteClient, here: LL, half: Double, heading: Double?, limit: Int): NearbyTrips.Picked {
        val box = NearbyTrips.boxAround(here, half)
        val vehicles = client.vehicles(VehiclesRequest.newBuilder().setBbox(box).build())
        return NearbyTrips.picks(here, heading, vehicles.vehiclesList, limit)
    }

    suspend fun alternative(
        client: KanteClient,
        journey: Journey,
        trip: Trip,
        nextSeq: Int?,
        lastSeq: Int,
        now: Long,
        state: FollowState?,
        been: Int? = null,
    ): PlanResponse? {
        val vias = state?.viasAhead(now, been) ?: journey.viaList
        val request = fromVehicle(journey, trip, nextSeq, now, lastSeq, vias) ?: return null
        return client.plan(request.withoutLabels()).asked(vias)
    }

    // Store the message itself. Optional false/zero and repeated fields are meaningful to Kante.
    fun encode(): String = Base64.getEncoder().encodeToString(options.toByteArray())

    private fun plan(journey: Journey, now: Long, vias: List<Via>): PlanRequest.Builder? {
        val last = journey.legsList.lastOrNull() ?: return null
        val destination = PlaceRef.newBuilder()
        when {
            // A destination can be locally named "Home" or "Work". The engine only needs
            // coordinates and station ids. The planner keeps displaying the session's name.
            last.hasWalk() && last.walk.to.hasPos() -> destination.setPos(last.walk.to.pos)
            last.hasRide() -> {
                val q = last.ride.to.quay
                if (!q.hasPos() && q.stationId.isEmpty()) return null
                if (q.hasPos()) destination.setPos(q.pos)
                if (q.stationId.isNotEmpty()) destination.setId(q.stationId)
            }
            else -> return null
        }
        return PlanRequest.newBuilder()
            .setTo(destination)
            .addAllVia(vias)
            .setTime((now / 1000).toInt())
            .setOptions(options)
    }

    /** From [start], else from where the timetable places them. [been]: see [FollowState.asks]. */
    fun replan(state: FollowState, start: PlanStart?, now: Long, been: Int? = null): PlanRequest? {
        val b = plan(state.journey, now, state.viasAhead(now, been)) ?: return null
        when (start) {
            is PlanStart.Aboard -> b.setOnboard(start.vehicle)
            is PlanStart.At -> b.setFrom(start.place)
            null -> b.setFrom(PlaceRef.newBuilder().setPos(state.position ?: return null))
        }
        return b.build()
    }

    /** [lastSeq]: the call passed last. What gets off by then is no way on. */
    fun fromVehicle(
        journey: Journey,
        trip: Trip,
        nextSeq: Int?,
        now: Long,
        lastSeq: Int,
        vias: List<Via> = journey.viaList,
    ): PlanRequest? =
        plan(journey, now, vias)
            ?.setOnboard(onboardRef(trip.tripId, trip.serviceDate, trip.callsList, nextSeq, now))
            ?.setChoose(Choose.newBuilder().setAfterSeq(lastSeq))
            ?.build()

    /** From where they are ([heading]: the way they go) to where [walk] leads. */
    fun walk(a: FollowWire.WalkAsk, walk: Walk, heading: Float?): WalkRequest {
        val to = walk.to
        return WalkRequest.newBuilder()
            .setFrom(PlaceRef.newBuilder().setPos(a.from.ll().coord()).apply { heading?.let(::setHeading) })
            .setTo(
                PlaceRef.newBuilder().apply {
                    pos = if (to.hasPos()) to.pos else decodeLL(walk.geometry).last().coord()
                    if (to.hasQuay() && to.quay.id.isNotEmpty()) quay = to.quay.id
                },
            )
            .setTime(a.time.toInt())
            .setOptions(options)
            .apply { a.limitS?.let { setLimitS(it.toFloat()) } }
            .build()
    }

    companion object {
        fun decode(value: String?): PlanOptions? = value?.let {
            runCatching { PlanOptions.parseFrom(Base64.getDecoder().decode(it)) }.getOrNull()
        }
    }
}

/** The places still to go through from where they are, after the first [been]. */
private fun FollowState.viasAhead(now: Long, been: Int?): List<Via> =
    if (journey.viaCount == 0) emptyList() else journey.viasAhead(whereabouts(), now, been)

/**
 * Whether to ask if they have been at the next place to go through, before a new plan leaves it out. They have been at
 * the first [been] of them. Without a position nobody can tell.
 */
internal fun FollowState.asks(been: Int, asking: TimelineWire.Asking, now: Long): Boolean =
    gps &&
        been < journey.viaCount &&
        journey.course(setOut = true, now = now, place = whereabouts(), asking = asking)?.vias?.getOrNull(been)?.ask ==
            true

private fun FollowState.whereabouts(): TimelineWire.Whereabouts {
    val ride =
        journey.legsList
            .getOrNull(legIndex)
            ?.takeIf { it.hasRide() }
            ?.let { rideStep(legIndex, it.ride, null, ::decodeLL) }
    return TimelineWire.Whereabouts(
        here = position?.takeIf { gps }?.let { TimelineWire.Point(it.lat, it.lon) },
        kmIn = legProgress * (ride?.lengthKm ?: 0.0),
        leg = legIndex,
        movedOff = onBoard,
        stopKm = ride?.stopKm?.asList().orEmpty(),
    )
}
