package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.PlanWire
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
 * Where the shared rule has another way begin (`onward.start` of its [view]): the vehicle they are on, [here], the last
 * stop they can have been at, or where a good position last had them. null: nothing is known of them.
 */
internal fun TripModel.startOnward(view: JSONObject, here: LL?, now: Long): PlanStart? {
    val onward = view.getJSONObject("onward")
    return when (onward.optString("start")) {
        "vehicle" -> {
            val on = onward.getJSONObject("aboard")
            val ride = steps[on.getInt("step")] as RideStep
            PlanStart.Aboard(onboardRef(ride.leg.tripId, ride.leg.serviceDate, ride.stops, on.getInt("nextSeq"), now))
        }
        "position" -> here?.let(::at)
        "stop" -> {
            val last = onward.getJSONArray("last")
            val ride = steps[last.getInt(0)] as RideStep
            (if (last.isNull(1)) ride.leg.to else ride.stops[last.getInt(1)]).quay.start()
        }
        "restart" -> onward.getJSONObject("restart").getJSONArray("ll").let { at(LL(it.getDouble(0), it.getDouble(1))) }
        else -> null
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
