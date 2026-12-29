package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.transfers.encodePath
import kante.v1.Journey
import kante.v1.PlanResponse
import kante.v1.RideLeg
import kante.v1.Trip

/** A plan from a detected vehicle, as in apps/web/src/engine-journey.ts onboard() and fromStop(). */
internal object OnboardJourney {
    /** The way on that the engine chose ([FollowRouting.fromVehicle]), from the call passed last. */
    fun pick(response: PlanResponse, trip: Trip, lastSeq: Int): Journey? =
        response.journeysList.firstOrNull()?.let { fromStop(it, trip, lastSeq) }

    /**
     * Kante can return a first leg beginning at the next stop. Include the part you are already on so GPS can snap to
     * it, with the same precision-7 geometry and indices as the live trip.
     */
    private fun fromStop(journey: Journey, trip: Trip, lastSeq: Int): Journey {
        val leg = journey.getLegs(0)
        val ride = leg.ride
        if (lastSeq >= ride.from.seq) return journey
        val from = trip.callsList.indexOfFirst { it.seq == lastSeq }
        val to = trip.callsList.indexOfFirst { it.seq == ride.to.seq }
        if (from < 0 || to <= from) return journey
        val rebased = rideFrom(ride, trip, from, to).setOnboard(true)
        val oldDep = secs(journey.dep)
        val dep = minOf(oldDep, rebased.from.depMs() ?: rebased.from.arrMs() ?: oldDep)
        return journey
            .toBuilder()
            .setDep((dep / 1000).toInt())
            .setDurationS(((secs(journey.arr) - dep) / 1000).coerceIn(0L, Int.MAX_VALUE.toLong()).toInt())
            .setLegs(0, leg.toBuilder().setRide(rebased))
            .build()
    }

    /** Use exactly the track between the two call indices for guidance and the map, even when boarding earlier. */
    fun rideFrom(ride: RideLeg, trip: Trip, from: Int, to: Int): RideLeg.Builder {
        val calls = trip.callsList.subList(from, to + 1)
        val line = calls.mapNotNull { it.quay.takeIf { q -> q.hasPos() }?.pos }
        val rebased =
            ride
                .toBuilder()
                .clearBearing()
                .setFrom(calls.first())
                .setTo(calls.last())
                .clearIntermediate()
                .addAllIntermediate(calls.subList(1, calls.lastIndex))
                .setGeometry(encodePath(line))
                .clearPath()
                .clearPathAt()
                .clearStraightHops()
        if (line.size >= 2) rebased.setBearing(Geo.bearingDeg(line[0].ll(), line[1].ll()).toFloat())
        if (trip.path.isNotEmpty() && trip.pathAtCount == trip.callsCount) {
            val path = runCatching { decodePath(trip.path) }.getOrNull().orEmpty()
            val at = trip.pathAtList.subList(from, to + 1)
            val first = at.first()
            val last = at.last()
            if (
                first in path.indices &&
                    last in path.indices &&
                    last > first &&
                    at.zipWithNext().all { (a, b) -> a <= b }
            ) {
                rebased
                    .setPath(encodePath(path.subList(first, last + 1)))
                    .addAllPathAt(at.map { it - first })
                    .addAllStraightHops(trip.straightHopsList.filter { it in from until to }.map { it - from })
            }
        }
        return rebased
    }
}
