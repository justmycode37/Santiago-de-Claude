package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.along
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.part
import app.omniroute.santiago.kante.TimelineWire as Wire
import kante.v1.Journey
import kante.v1.PlanResponse
import kante.v1.RideLeg
import kante.v1.Trip

/** A plan from a detected vehicle. */
internal object OnboardJourney {
    /** The way on that the engine chose ([FollowRouting.fromVehicle]), from the call passed last. */
    fun pick(response: PlanResponse, trip: Trip, lastSeq: Int): Journey? =
        response.journeysList.firstOrNull()?.let { fromStop(it, trip, lastSeq) }

    /**
     * Kante can return a first leg beginning at the next stop. Include the part you are already on so GPS can snap to
     * it, with the same precision-7 geometry and indices as the live trip.
     */
    private fun fromStop(journey: Journey, trip: Trip, lastSeq: Int): Journey {
        val leg = journey.legsList.firstOrNull()?.takeIf { it.hasRide() } ?: return journey
        val under =
            Wire.aboard(
                Wire.Aboard(
                    arr = journey.arr.toUInt().toDouble(),
                    board = leg.ride.from.seq.toUInt().toLong(),
                    dep = journey.dep.toUInt().toDouble(),
                    times =
                        trip.callsList.map {
                            Wire.Passing(it.arrival?.toUInt()?.toDouble(), it.departure?.toUInt()?.toDouble())
                        },
                    trip = trip.part(lastSeq, leg.ride.to.seq),
                ),
            ) ?: return journey
        val dep = under.dep.toLong().toInt()
        return journey
            .toBuilder()
            .setDep(dep)
            .setDurationS(under.durationS.toInt())
            .setLegs(0, leg.toBuilder().setRide(leg.ride.along(trip, under.ride).setOnboard(true)))
            .apply { if (hasSaid()) setSaid(said.toBuilder().setLeave(dep)) }
            .build()
    }

    /** Use exactly the track between the two call indices for guidance and the map, even when boarding earlier. */
    fun rideFrom(ride: RideLeg, trip: Trip, from: Int, to: Int): RideLeg.Builder {
        val part = Wire.cut(trip.part(trip.getCalls(from).seq, trip.getCalls(to).seq))
        return ride.along(trip, part ?: Wire.Piece(first = from, last = to))
    }
}
