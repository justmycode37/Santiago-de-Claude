package app.omniroute.santiago.tracking

import kante.v1.OnboardRef
import kante.v1.PlaceRef
import kante.v1.Quay
import kante.v1.StopCall
import org.json.JSONObject

/** Where another way to the destination begins. */
internal sealed interface PlanStart {
    /** On the vehicle they are on, from its next stop. */
    data class Aboard(val vehicle: OnboardRef) : PlanStart

    data class At(val place: PlaceRef) : PlanStart
}

/**
 * By what the shared rule knows of the trip (`onward` of its [view]): on from the vehicle they are on, else from
 * [here], a position good enough to go by. Without one it is the last stop they can have been at, else where a good
 * position last had them. null: nothing is known of them.
 */
internal fun TripModel.startOnward(view: JSONObject, here: LL?): PlanStart? {
    val onward = view.getJSONObject("onward")
    onward
        .optJSONObject("aboard")
        ?.takeIf { it.getBoolean("runs") }
        ?.let { on ->
            val ride = (steps[on.getInt("step")] as RideStep).leg
            return PlanStart.Aboard(
                OnboardRef.newBuilder()
                    .setTripId(ride.tripId)
                    .setServiceDate(ride.serviceDate)
                    .setNextSeq(on.getInt("nextSeq"))
                    .build(),
            )
        }
    if (here != null) return at(here)
    onward.optJSONArray("last")?.let { last ->
        val ride = steps[last.getInt(0)] as RideStep
        val stop: StopCall = if (last.isNull(1)) ride.leg.to else ride.stops[last.getInt(1)]
        stop.quay.start()?.let {
            return it
        }
    }
    val ll = onward.optJSONObject("restart")?.getJSONArray("ll") ?: return null
    return at(LL(ll.getDouble(0), ll.getDouble(1)))
}

private fun at(p: LL) = PlanStart.At(PlaceRef.newBuilder().setPos(p.coord()).build())

private fun Quay.start(): PlanStart? {
    if (!hasPos() && stationId.isEmpty()) return null
    val place = PlaceRef.newBuilder().setName(stationName).setId(stationId)
    if (hasPos()) place.setPos(pos)
    return PlanStart.At(place.build())
}
