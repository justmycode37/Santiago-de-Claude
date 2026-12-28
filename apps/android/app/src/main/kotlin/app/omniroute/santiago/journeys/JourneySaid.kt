package app.omniroute.santiago.journeys

import app.omniroute.santiago.tracking.key
import kante.v1.HeldJourney
import kante.v1.HeldLeg
import kante.v1.HeldRide
import kante.v1.HeldWalk
import kante.v1.Journey
import kante.v1.JourneySaid
import kante.v1.PlanResponse
import kante.v1.SaidChange

/**
 * What the engine says of a journey by the times shown ([Journey.getSaid]; "The engine says it" in docs/journeys.md).
 * It is taken away with every new time that comes without it: then nothing is said.
 */
internal fun Journey.saidChanges(): List<SaidChange> = if (hasSaid()) said.changesList else emptyList()

/**
 * That it can be made as it was planned: with too little time by our own walk it is tight then, not missed. Nor is it
 * while nothing is said yet.
 */
internal val SaidChange?.stands: Boolean
    get() = this == null || hasSpareS() && !hasMissedOverS()

/**
 * How late its first ride leaves (below 0: early), where it is worth a word in a list or at the top: less than two
 * minutes are not, and are 0. Null: no live time is known.
 */
internal fun Journey.startDelay(): Int? {
    val late = legsList.firstOrNull { it.hasRide() }?.ride?.from?.delay(true) ?: return null
    return (if (hasSaid()) said.lateMin else late).takeIf { it !in 0..1 } ?: 0
}

/** [said] of it now. */
internal fun Journey.saying(said: JourneySaid): Journey =
    if (hasSaid() && this.said == said) this else toBuilder().setSaid(said).build()

/** Every journey with what the engine is asked with while it is open, as it came. */
internal fun PlanResponse.held(): PlanResponse =
    if (journeysList.all { it.hasHeld() }) this
    else toBuilder().clearJourneys().addAllJourneys(journeysList.map { it.withHeld() }).build()

private fun Journey.withHeld(): Journey = if (hasHeld()) this else toBuilder().setHeld(toHeld()).build()

private fun Journey.toHeld(): HeldJourney {
    val held = HeldJourney.newBuilder()
    for (leg in legsList) {
        val out = HeldLeg.newBuilder()
        if (leg.hasRide()) {
            val ride = leg.ride
            val about = HeldRide.newBuilder().setStayOnBoard(ride.stayOnBoard).setOnboard(ride.onboard)
            if (ride.from.hasDep()) about.setDep(ride.from.dep)
            if (ride.to.hasArr()) about.setArr(ride.to.arr)
            out.setRide(about)
        } else if (leg.hasWalk()) {
            val walk = leg.walk
            out.setWalk(
                HeldWalk.newBuilder()
                    .setKind(walk.kind)
                    .setDep(walk.dep)
                    .setDurationS(walk.durationS)
                    .setDistanceM(walk.distanceM)
                    .setDoor(walk.hasDoor()),
            )
        }
        held.addLegs(out)
    }
    if (hasSaid()) held.setSaid(said)
    return held.build()
}

/**
 * As the engine is asked for it again: the legs as they came, with the trips one is on and what is known of them last.
 * No place goes with it and nothing measured here. One the app has put together itself is asked as it is. [seen]: when
 * each trip ([key]) was heard of last, in seconds.
 */
internal fun Journey.asHeld(seen: Map<String, Long>): HeldJourney {
    val start = if (hasHeld()) held else toHeld()
    val rides = legsList.filter { it.hasRide() }.map { it.ride }.iterator()
    val out = start.toBuilder().clearLegs()
    for (leg in start.legsList) {
        if (!leg.hasRide()) {
            out.addLegs(leg)
            continue
        }
        val now = rides.next()
        val ride =
            leg.ride
                .toBuilder()
                .setTripId(now.tripId)
                .setServiceDate(now.serviceDate)
                .setFromSeq(now.from.seq)
                .setToSeq(now.to.seq)
                .setCancelled(now.cancelled)
        seen[now.key]?.let { at ->
            ride.setLastAt(at.toInt())
            now.from.departure?.let(ride::setLastDep)
            now.to.arrival?.let(ride::setLastArr)
        }
        out.addLegs(HeldLeg.newBuilder().setRide(ride))
    }
    if (hasSaid()) out.setSaid(said)
    return out.build()
}
