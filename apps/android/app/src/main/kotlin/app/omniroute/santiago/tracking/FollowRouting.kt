package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.asked
import app.omniroute.santiago.journeys.withoutLabels
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.KanteClient
import java.util.Base64
import kante.v1.Choose
import kante.v1.Journey
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.Via
import kante.v1.WalkRequest

/**
 * One immutable routing snapshot for manual replans, detected rides and automatic walk reroutes. A change replaces the
 * snapshot even after A → B → A. Requests retained by the old snapshot can therefore be dropped by identity, including
 * stale failures that would put planning into backoff.
 */
internal class FollowRouting(val options: PlanOptions) {
    fun updated(next: PlanOptions) = if (next == options) this else FollowRouting(next)

    suspend fun alternative(
        client: KanteClient,
        journey: Journey,
        trip: Trip,
        p: FollowWire.Plan,
        now: Long,
    ): PlanResponse? {
        val vias = journey.by(p.vias)
        val request = fromVehicle(journey, trip, p.nextSeq, now, p.lastSeq, vias) ?: return null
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

    /** From [start], else from where the timetable places them, by these of its vias. */
    fun replan(state: FollowState, start: PlanStart?, now: Long, vias: List<FollowWire.Stay>): PlanRequest? {
        val b = plan(state.journey, now, state.journey.by(vias)) ?: return null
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

    /** From where they are to where that step leads. */
    fun walk(a: FollowWire.WalkAsk, trip: TripModel): WalkRequest {
        val step = trip.steps[a.step] as FootStep
        val to = step.walk.to
        val quay = step.nextRide?.let { (trip.steps[it] as RideStep).from.quay } ?: to.quay
        return WalkRequest.newBuilder()
            .setFrom(
                PlaceRef.newBuilder().setPos(a.from.ll().coord()).apply { a.heading?.let { heading = it.toFloat() } },
            )
            .setTo(
                PlaceRef.newBuilder().apply {
                    pos = if (to.hasPos()) to.pos else step.stage.goal?.ll()?.coord() ?: step.line.last().coord()
                    if (quay.id.isNotEmpty()) this.quay = quay.id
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

/** The places on the way that the rules leave, each with what is left of its stay. */
private fun Journey.by(left: List<FollowWire.Stay>): List<Via> = left.map {
    getVia(it.n).toBuilder().setStayS(it.stayS.toInt()).build()
}
