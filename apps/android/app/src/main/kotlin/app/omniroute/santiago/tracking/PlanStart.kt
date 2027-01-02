package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.PlanWire
import kante.v1.OnboardRef
import kante.v1.PlaceRef
import kante.v1.Quay
import kante.v1.StopCall

/** Where another way to the destination begins. */
internal sealed interface PlanStart {
    /** On the vehicle they are on, from its next stop. */
    data class Aboard(val vehicle: OnboardRef) : PlanStart

    data class At(val place: PlaceRef) : PlanStart
}

/**
 * Where the shared rule has another way begin (`onward.start` of its [view]): the vehicle they are on, [here], the last
 * stop they can have been at, or where a good position last had them. null: nothing is known of them.
 */
internal fun TripModel.startOnward(view: FollowWire.Show, here: LL?, now: Long): PlanStart? {
    val onward = view.onward
    return when (onward.start) {
        FollowWire.Start.VEHICLE -> {
            val on = onward.aboard!!
            val leg = (steps[on.step] as RideStep).legs.first { it.key == on.key }
            val calls = listOf(leg.from) + leg.intermediateList + leg.to
            PlanStart.Aboard(onboardRef(leg.tripId, leg.serviceDate, calls, on.nextSeq, now))
        }
        FollowWire.Start.POSITION -> here?.let(::at)
        FollowWire.Start.STOP -> {
            val last = onward.last!!
            val ride = steps[last.step] as RideStep
            (last.call?.let { ride.stops[it] } ?: ride.to).quay.start()
        }
        FollowWire.Start.RESTART -> at(onward.restart!!.ll.ll())
        null -> null
    }
}

/**
 * On board a trip, with its next stop among [calls] as a hint. The shared rule leaves the hint out where that stop may
 * have been passed by [now]: the engine then finds the next one itself.
 */
internal fun onboardRef(tripId: String, date: String, calls: List<StopCall>, nextSeq: Int?, now: Long): OnboardRef {
    val next = calls.firstOrNull { it.seq == nextSeq && !it.skipped }
    val hint =
        PlanWire.prepare(
                PlanWire.Trip(
                    onboard = true,
                    to = PlanWire.Point(positioned = true),
                    nextSeq = next?.seq?.toLong(),
                    nextAt = (next?.arrMs() ?: next?.depMs())?.div(1000.0),
                    now = now / 1000.0,
                ),
            )
            ?.nextSeq
    return OnboardRef.newBuilder()
        .setTripId(tripId)
        .setServiceDate(date)
        .apply { hint?.let { setNextSeq(it.toInt()) } }
        .build()
}

private fun at(p: LL) = PlanStart.At(PlaceRef.newBuilder().setPos(p.coord()).build())

private fun Quay.start(): PlanStart? {
    if (!hasPos() && stationId.isEmpty()) return null
    val place = PlaceRef.newBuilder().setName(stationName).setId(stationId)
    if (hasPos()) place.setPos(pos)
    return PlanStart.At(place.build())
}
