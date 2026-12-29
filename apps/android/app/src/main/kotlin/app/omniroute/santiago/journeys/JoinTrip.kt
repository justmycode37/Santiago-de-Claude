package app.omniroute.santiago.journeys

import app.omniroute.santiago.transfers.encodePath
import kante.v1.Journey
import kante.v1.JourneySaid
import kante.v1.Leg
import kante.v1.RideLeg
import kante.v1.SaidChange
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkKind

internal data class JoinMeeting(val stop: String, val at: Int, val until: Int, val togetherS: Int, val extraS: Int)

internal data class JoinOption(
    val journey: Journey,
    val meeting: JoinMeeting? = null,
    val checked: Boolean,
    val offered: Boolean = true,
)

internal fun Walk.joinLeg(kind: WalkKind, start: Int): Leg =
    Leg.newBuilder().setWalk(toBuilder().setKind(kind).setDep(start).setArr(start + durationS)).build()

/** The feeder ends on the boarding platform. Drop any original walk out of the station. */
internal fun Journey.feeder(lastRide: Int, transfer: Leg?): Journey =
    toBuilder()
        .clearLegs()
        .addAllLegs(legsList.take(lastRide + 1))
        .apply { if (transfer != null) addLegs(transfer) }
        .clearAlerts()
        .addAllAlerts(alertsList.filter { !it.hasLeg() || it.leg <= lastRide })
        .build()

/** Rebase the two sets of ride indices. The new change is unknown until Refresh answers it. */
private fun joinedSaid(feeder: Journey, friend: Journey, atLeg: Int, boarding: RideLeg): JourneySaid? {
    val theirs = friend.said
    val start = theirs.ridesList.indexOfFirst { atLeg in it.firstLeg..it.lastLeg }
    if (start < 0) return null
    val own = feeder.said.ridesList.filter { it.lastLeg < feeder.legsCount }
    if (own.isEmpty() && feeder.legsList.any { it.hasRide() }) return null
    return theirs
        .toBuilder()
        .setLeave(feeder.dep)
        .clearBeThere()
        .clearFirst()
        .clearLateMin()
        .clearRides()
        .clearChanges()
        .apply {
            if (feeder.said.hasFirst()) setFirst(feeder.said.first)
            if (feeder.said.hasLateMin()) setLateMin(feeder.said.lateMin)
            addAllRides(own)
            if (own.isNotEmpty()) {
                addAllChanges(feeder.said.changesList.take(own.size - 1))
                addChanges(SaidChange.getDefaultInstance())
            }
            for (r in theirs.ridesList.drop(start)) {
                val next =
                    r.toBuilder()
                        .setFirstLeg(feeder.legsCount + maxOf(0, r.firstLeg - atLeg))
                        .setLastLeg(feeder.legsCount + (r.lastLeg - atLeg))
                if (r.firstLeg <= atLeg) next.clearBoard().setCancelled(r.cancelled || boarding.cancelled)
                addRides(next)
            }
            addAllChanges(theirs.changesList.drop(start))
        }
        .build()
}

/** Board before or after the friend's start, keeping only calls through their alighting stop. */
internal fun joinedJourney(friend: Journey, atLeg: Int, trip: Trip, call: Int, feeder: Journey): Journey? {
    val ride = friend.getLegs(atLeg).ride
    val end = trip.callsList.indexOfFirst { it.seq == ride.to.seq }
    if (call !in 0 until end) return null
    val calls = trip.callsList.subList(call, end + 1)
    val boarding =
        ride
            .toBuilder()
            .setFrom(calls.first())
            .setTo(calls.last())
            .clearIntermediate()
            .addAllIntermediate(calls.subList(1, calls.lastIndex))
            .setGeometry(encodePath(calls.mapNotNull { it.quay.takeIf { q -> q.hasPos() }?.pos }))
            .clearPath()
            .clearPathAt()
            .clearStraightHops()
            .clearBearing()
            .clearOtherWays()
            .clearChangeStops()
            .setStayOnBoard(false)
            .setOnboard(false)
            .setCancelled(ride.cancelled || trip.cancelled)
            .build()
    val legs = feeder.legsList + Leg.newBuilder().setRide(boarding).build() + friend.legsList.drop(atLeg + 1)
    // A fresh message also drops the original held journey, via points and exposure.
    return Journey.newBuilder()
        .setId("join:${ride.tripId}:${boarding.from.seq}")
        .setDep(feeder.dep)
        .setArr(friend.arr)
        .setDurationS(friend.arr - feeder.dep)
        .addAllLegs(legs)
        .setTransfers(legs.count { it.hasRide() && !it.ride.stayOnBoard } - 1)
        .setWalkM(legs.sumOf { it.walk.distanceM })
        .setWalkS(legs.sumOf { it.walk.durationS })
        .addAllAlerts(feeder.alertsList)
        .apply {
            for (alert in friend.alertsList) {
                if (alert.hasLeg() && alert.leg >= atLeg)
                    addAlerts(alert.toBuilder().setLeg(alert.leg - atLeg + feeder.legsCount))
            }
            joinedSaid(feeder, friend, atLeg, boarding)?.let { setSaid(it) }
        }
        .build()
        .held()
}

internal val JoinOption.runs: Boolean
    get() =
        !journey.cancelled &&
            !journey.missed &&
            journey.leftOut == null &&
            journey.said.ridesList.none { it.cancelled || it.board.leftOut || it.alight.leftOut }

internal fun Journey.lastRideTime(): Int {
    val last = legsList.last { it.hasRide() }.ride.to
    return last.arrival ?: last.departure ?: arr
}
