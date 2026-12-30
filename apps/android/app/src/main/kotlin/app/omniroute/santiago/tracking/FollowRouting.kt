package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.asked
import app.omniroute.santiago.journeys.viasAhead
import app.omniroute.santiago.journeys.withoutLabels
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.TimelineWire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.util.Base64
import kante.v1.Choose
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.OnboardRef
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.VehiclesRequest
import kante.v1.Via
import kante.v1.WalkRequest

/**
 * One immutable routing snapshot for manual replans, detected rides and automatic walk reroutes. A change replaces the
 * snapshot even after A → B → A. Requests retained by the old snapshot can therefore be dropped by identity, including
 * stale failures that would put planning into backoff.
 */
internal class FollowRouting(val options: PlanOptions) {
    fun updated(next: PlanOptions) = if (next == options) this else FollowRouting(next)

    // Automatic requests carry a fix, a search area derived from it or the person's destination.
    // A cache miss must propagate to the caller's existing retry policy without a server attempt.
    suspend fun nearby(client: KanteClient, here: LL, half: Double, heading: Double?, limit: Int): NearbyTrips.Picked {
        val box = NearbyTrips.boxAround(here, half)
        val vehicles = client.cachedVehicles(VehiclesRequest.newBuilder().setBbox(box).build())
        return NearbyTrips.picks(here, heading, vehicles.vehiclesList, limit)
    }

    suspend fun alternative(
        client: KanteClient,
        journey: Journey,
        trip: Trip,
        match: RideDetect.Match,
        now: Long,
        state: FollowState?,
    ): PlanResponse? {
        val vias = state?.viasAhead(now) ?: journey.viaList
        val request = fromVehicle(journey, trip, match.nextSeq, now, match.lastSeq, vias) ?: return null
        return client.cachedPlan(request.withoutLabels()).asked(vias)
    }

    suspend fun detour(client: KanteClient, ask: WalkRerouter.Ask, now: Long) = client.cachedWalk(walk(ask, now))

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

    fun replan(state: FollowState, lastFix: Coord?, now: Long): PlanRequest? {
        val b = plan(state.journey, now, state.viasAhead(now)) ?: return null
        val leg = state.journey.legsList.getOrNull(state.legIndex)
        if (
            leg != null &&
                leg.hasRide() &&
                !leg.ride.cancelled &&
                state.onBoard &&
                !state.offRoute &&
                state.missedLeg == null
        ) {
            b.setOnboard(OnboardRef.newBuilder().setTripId(leg.ride.tripId).setServiceDate(leg.ride.serviceDate))
        } else {
            val pos = state.position ?: lastFix ?: return null
            b.setFrom(PlaceRef.newBuilder().setPos(pos))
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
            ?.setOnboard(
                OnboardRef.newBuilder().setTripId(trip.tripId).setServiceDate(trip.serviceDate).apply {
                    // A delayed response can name a stop already passed. Omit the hint and let Kante
                    // choose the next one whenever its call is missing, skipped or no longer ahead.
                    val call = trip.callsList.firstOrNull { it.seq == nextSeq && !it.skipped }
                    if (call != null && (call.arrMs() ?: call.depMs() ?: 0L) >= now - 60_000L) setNextSeq(call.seq)
                },
            )
            ?.setChoose(Choose.newBuilder().setAfterSeq(lastSeq))
            ?.build()

    fun walk(a: WalkRerouter.Ask, now: Long): WalkRequest =
        WalkRequest.newBuilder()
            .setFrom(PlaceRef.newBuilder().setPos(a.from.coord()).apply { a.heading?.let { setHeading(it.toFloat()) } })
            .setTo(
                PlaceRef.newBuilder().apply {
                    a.to?.let { setPos(it.coord()) }
                    a.toQuay?.let { setQuay(it) }
                },
            )
            .setTime((now / 1000).toInt())
            .setOptions(options)
            .apply { a.limitS?.let { setLimitS(it.toFloat()) } }
            .build()

    companion object {
        fun decode(value: String?): PlanOptions? = value?.let {
            runCatching { PlanOptions.parseFrom(Base64.getDecoder().decode(it)) }.getOrNull()
        }
    }
}

/** The places still to go through from where they are. */
private fun FollowState.viasAhead(now: Long): List<Via> {
    if (journey.viaCount == 0) return emptyList()
    val ride =
        journey.legsList
            .getOrNull(legIndex)
            ?.takeIf { it.hasRide() }
            ?.let { rideStep(legIndex, it.ride, null, ::decodeLL) }
    val place =
        TimelineWire.Whereabouts(
            here = position?.takeIf { gps }?.let { TimelineWire.Point(it.lat, it.lon) },
            kmIn = legProgress * (ride?.lengthKm ?: 0.0),
            leg = legIndex,
            movedOff = onBoard,
            stopKm = ride?.stopKm?.asList().orEmpty(),
        )
    return journey.viasAhead(place, now)
}
