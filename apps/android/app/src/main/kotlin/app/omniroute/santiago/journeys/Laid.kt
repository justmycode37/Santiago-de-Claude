package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.FollowWire.Kind
import app.omniroute.santiago.kante.FollowWire.Row
import app.omniroute.santiago.kante.FollowWire.Stage
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.key
import app.omniroute.santiago.tracking.tripKey
import app.omniroute.santiago.transfers.changed
import app.omniroute.santiago.transfers.isObsolete
import app.omniroute.santiago.transfers.notices
import com.google.protobuf.MessageLite
import java.util.Base64
import java.util.WeakHashMap
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.JourneySaid
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import org.json.JSONArray

// A journey as the shared rules lay it out (docs/shared-logic.md#following-live). It carries how it was planned and
// what was heard of it since (`known`). Its legs are what comes of that: they are built here, from the steps of the
// rules, and nowhere else.

internal val asPlanned = PlanOptions.getDefaultInstance()

internal fun MessageLite.words(): String = Base64.getEncoder().encodeToString(toByteArray())

internal val Journey.plan: Journey
    get() = if (hasKnown()) known.plan else toBuilder().clearVia().clearHeld().clearSaid().clearOutside().build()

/** The ways asked for since, as the rules number them. What only is to be said of one is not among them. */
private val Journey.ways: List<Journey.Way>
    get() = known.waysList.filter { it.hasWalk() || !it.station }

/** The live times it goes by, by trip. */
internal val Journey.heard: Map<String, LiveTrip>
    get() = known.heardList.associate { tripKey(it.trip.tripId, it.trip.serviceDate) to LiveTrip(it.trip, it.ms) }

private val Journey.Heard.ms
    get() = (at * 1000).toLong()

internal val PlanOptions.paceMps: Double
    get() = walkSpeed.takeIf { it > 0 }?.toDouble() ?: 1.3

/** It as the rules are told of it. */
internal fun Journey.told(options: PlanOptions): FollowWire.Told =
    FollowWire.Told(
        journey = plan.words(),
        said = if (hasSaid()) said.words() else null,
        heard = known.heardList.map { FollowWire.TripHeard(it.at, it.trip.words()) },
        ways =
            ways.map {
                FollowWire.WayTold(
                    ends = it.ends,
                    station = it.station,
                    step = it.step,
                    walk = if (it.hasWalk()) it.walk.words() else null,
                    walked = it.behind,
                )
            },
        vias = viaList.map { FollowWire.Wish(it.end(), it.stayS.toDouble()) },
        marginS = options.transferMarginS.toDouble(),
        pace = options.paceMps,
    )

private fun Via.end() =
    FollowWire.End(
        id = place.id,
        point = if (place.hasPos()) FollowWire.Point(place.pos.lat, place.pos.lon) else null,
        title = place.name,
    )

/** What of a walk from where they were is behind them. Null: it is not one. */
private val Journey.Way.behind: List<FollowWire.WalkedPiece>?
    get() =
        walked
            .takeIf { it.isNotEmpty() }
            ?.let { JSONArray(it) }
            ?.let { all -> List(all.length()) { FollowWire.WalkedPiece.read(all.getJSONObject(it)) } }

/** The way on that they took from where they were. */
internal fun FollowWire.Take.way(walk: Walk): Journey.Way =
    Journey.Way.newBuilder()
        .setStep(step)
        .setEnds(ends)
        .setWalk(walk)
        .setWalked(JSONArray(walked.map { it.write() }).toString())
        .build()

/** It by its times, whoever is where. Null: there are no rules here. */
internal fun Journey.laid(options: PlanOptions = asPlanned, lines: Boolean = false): FollowWire.Laid? =
    FollowWire.lay(FollowWire.Lay(bare = !lines, now = 0.0, trip = told(options)))

// ---------------------------------------------------------------- what was heard

/** [change] of what is known of it. Its legs are as before: [relaid] follows. */
private fun Journey.knowing(change: Journey.Known.Builder.() -> Unit): Journey {
    // (what the engine is asked with is kept first: our own walks are not to be in it)
    val known = if (hasKnown()) known.toBuilder() else Journey.Known.newBuilder().setPlan(plan)
    return held().toBuilder().setKnown(known.apply(change)).build()
}

/**
 * It by the live times of its [trips], and what the engine says of it by them. Times that come without that ([said]:
 * null) end what it said before.
 */
internal fun Journey.hearing(trips: Map<String, LiveTrip>, said: JourneySaid?, options: PlanOptions): Journey {
    val news = legsList.filter { it.hasRide() }.mapNotNull { trips[it.ride.key] }.distinct()
    if (news.isEmpty() && (said == null || hasSaid() && said == this.said)) return this
    val told = knowing {
        val before = heardList.associateBy { tripKey(it.trip.tripId, it.trip.serviceDate) }
        val now = LinkedHashMap(before)
        for (live in news) {
            val key = tripKey(live.trip.tripId, live.trip.serviceDate)
            val old = before[key]
            now[key] =
                Journey.Heard.newBuilder()
                    // (the engine has nothing more of one that is over)
                    .setTrip(if (live.trip.callsCount == 0 && old != null) old.trip else live.trip)
                    .setAt(if (live.at > 0) live.at / 1000.0 else old?.at ?: 0.0)
                    .build()
        }
        clearHeard().addAllHeard(now.values)
    }
    val now = told.toBuilder().apply { if (said != null) setSaid(said) else clearSaid() }.build()
    return now.relaid(options)
}

/** Its clock is another one by [ms]. */
internal fun Journey.shifted(ms: Long): Journey =
    if (!hasKnown()) this
    else
        knowing {
            for (i in 0 until heardCount) if (getHeard(i).at > 0)
                setHeard(i, getHeard(i).toBuilder().setAt(getHeard(i).at + ms / 1000.0))
        }

/**
 * They are on [trip] in place of the vehicle planned for the ride at [leg] (as in [Journey.getLegsList]): another one
 * of its line, with the same stops from where they board to where they get off. It has that one's calls, times and way,
 * and every leg keeps its number. Nothing is said of that ride until the engine is asked again. Null: it is none (or
 * the same one, or they stay seated while it goes on as another trip).
 */
internal fun Journey.on(leg: Int, trip: LiveTrip, options: PlanOptions): Journey? {
    val new = rideOn(leg, trip.trip) ?: return null
    val was = getLegs(leg).ride
    val on = held()
    val k = on.plan.legsList.indexOfFirst { it.hasRide() && it.ride.key == was.key && it.ride.from.seq == was.from.seq }
    if (k < 0) return null
    val said = on.said.toBuilder()
    said.ridesList.indexOfFirst { it.firstLeg == k }.takeIf { it >= 0 }?.let(said::removeRides)
    val plan = on.plan.toBuilder().setLegs(k, Leg.newBuilder().setRide(new)).build()
    val swapped = on.knowing { setPlan(plan) }.toBuilder().apply { if (hasSaid()) setSaid(said) }
    // (until it is laid out again, which a build without the rules never does)
    swapped.setLegs(leg, Leg.newBuilder().setRide(new))
    return swapped.build().hearing(mapOf(new.key to trip), if (on.hasSaid()) said.build() else null, options)
}

/** It by these [found] ways of its walks, each in place of the one its step was given before. */
internal fun Journey.going(found: List<Journey.Way>, options: PlanOptions): Journey =
    if (found.isEmpty()) this
    else
        knowing {
                val before = waysList.filter { old -> found.none { it.step == old.step } }
                clearWays().addAllWays(before).addAllWays(found)
            }
            .relaid(options)

/** The way that step was given last. */
internal fun Journey.wayOf(step: Int): Journey.Way? = known.waysList.lastOrNull { it.step == step }

// ---------------------------------------------------------------- its legs

/** It by now: the rides by their live times, the walks by the ways known for them, and when each of them is. */
internal fun Journey.relaid(options: PlanOptions): Journey = laid(options)?.let { by(it, options).journey } ?: this

/**
 * A journey by what the rules said of it. [legs]: the first of each step in it. A step without one is where the next
 * is.
 */
internal class Arranged(val journey: Journey, val laid: FollowWire.Laid, val legs: List<Int>)

/** [last]: how it was before. */
internal fun Journey.by(laid: FollowWire.Laid, options: PlanOptions, last: Journey = this): Arranged {
    val (plan, heard, ways) = Triple(plan, heard, ways)
    val legs = ArrayList<Leg>()
    val at = IntArray(laid.steps.size)
    /** Where the legs of the plan are in it. */
    val index = IntArray(plan.legsCount)
    val alerts = ArrayList<JourneyAlert>()
    val rides = laid.steps.filter { it.ride != null }.map { st -> st.legs.map { plan.getLegs(it).ride.by(heard) } }
    var next = 0
    /** Some steps along the platform are no step of the journey: they begin as the ride before them ends. */
    fun besides(until: Int) {
        while (next < until) {
            val leg = plan.getLegs(next)
            val before = legs.lastOrNull()?.takeIf { it.hasRide() }?.ride?.to?.arrival
            index[next++] = legs.size
            legs += if (leg.hasWalk() && before != null) leg.toBuilder().setWalk(leg.walk.from(before)).build() else leg
        }
    }
    laid.steps.forEachIndexed { i, st ->
        besides(st.legs.firstOrNull() ?: next)
        at[i] = legs.size
        if (st.kind == Kind.ARRIVE) return@forEachIndexed
        st.legs.forEach { index[it] = legs.size + (if (st.ride != null) it - st.legs.first() else 0) }
        next += st.legs.size
        if (st.ride != null) {
            rides[st.ride].forEach { legs += Leg.newBuilder().setRide(it).build() }
            return@forEachIndexed
        }
        val way = st.way?.let { ways[it] }
        val walks =
            st.walks(plan, way, st.prevRide?.let { rides[it].last().to }, st.nextRide?.let { rides[it].first().from })
        walks.forEachIndexed { k, w ->
            st.legs.getOrNull(k)?.let { index[it] = legs.size }
            legs += Leg.newBuilder().setWalk(w).build()
        }
        val said =
            way ?: known.waysList.lastOrNull { it.step == i && it.station && !it.hasWalk() && it.ends == st.ends }
        if (walks.isNotEmpty()) alerts += walks.first().notices(st, said, at[i], options)
    }
    besides(plan.legsCount)
    val out = toBuilder().clearLegs().addAllLegs(legs).clearAlerts()
    for (alert in plan.alertsList) {
        val step = if (alert.hasLeg()) laid.steps.find { alert.leg in it.legs } else null
        if (alert.isObsolete(plan, heard, step)) continue
        out.addAlerts(
            if (alert.hasLeg() && alert.leg in index.indices) alert.toBuilder().setLeg(index[alert.leg]).build()
            else alert,
        )
    }
    out.addAllAlerts(alerts)
    val begin = legs.firstOrNull()?.begins ?: dep
    val end = legs.lastOrNull()?.ends ?: arr
    // (a bad observation may put the arrival before the departure: the times stay as they were then)
    if (end >= begin) out.setDep(begin).setArr(end).setDurationS(end - begin)
    out.setWalkM(legs.sumOf { it.walk.distanceM }).setWalkS(legs.sumOf { it.walk.durationS })
    val journey = out.build().let { if (it == last) last else it }
    synchronized(projected) { projected[journey] = Shown(laid) }
    return Arranged(journey, laid, at.toList())
}

/** The ride as it goes by what was [heard] of its trip. */
private fun RideLeg.by(heard: Map<String, LiveTrip>): RideLeg =
    heard[key]?.trip?.takeIf { it.callsCount > 0 }?.let(::updated) ?: this

/** The calls that step [st] on foot leads from and to now. */
internal fun Journey.ends(laid: FollowWire.Laid, st: Stage): Pair<StopCall?, StopCall?> {
    val (plan, heard) = plan to heard
    fun legs(ride: Int?) = laid.steps.find { ride != null && it.ride == ride }?.legs?.map { plan.getLegs(it).ride }
    return legs(st.prevRide)?.last()?.by(heard)?.to to legs(st.nextRide)?.first()?.by(heard)?.from
}

/** The engine's walk of step [st]. A change it has none for is one of no length. */
internal fun Journey.walkOf(st: Stage): Walk =
    st.legs.firstOrNull()?.let { plan.getLegs(it).walk }
        ?: Walk.newBuilder().setKind(WalkKind.WALK_KIND_TRANSFER).build()

private val Leg.begins
    get() = if (hasRide()) ride.from.departure else walk.dep

private val Leg.ends
    get() = if (hasRide()) ride.to.arrival else walk.arr

private fun Walk.from(start: Int): Walk = toBuilder().setDep(start).setArr(start + durationS).build()

/** The walks of a step between the rides that stop there now ([before], [after]). */
private fun Stage.walks(plan: Journey, way: Journey.Way?, before: StopCall?, after: StopCall?): List<Walk> {
    val planned = legs.map { plan.getLegs(it).walk }
    val took = walkS?.toInt() ?: 0
    val walks =
        when {
            way != null || lost || planned.isNotEmpty() && took == 0 && planned.any { it.durationS > 0 } -> {
                val original = plan.walkOf(this)
                // A straight line between new end points is only a hint. Nobody is sent the old way, over its stairs or
                // to its platform.
                val measured =
                    way?.walk ?: Walk.newBuilder().setApproximate(lost || way != null).setDurationS(took).build()
                val last = planned.lastOrNull() ?: original
                listOf(
                    measured.inPlaceOf(
                        original.toBuilder().setTo(last.to).build(),
                        before.takeIf { way?.walked.isNullOrEmpty() },
                        after,
                    ),
                )
            }
            else ->
                planned.mapIndexed { k, w ->
                    w.toBuilder()
                        .setFrom(if (k == 0) w.from.at(before) else w.from)
                        .setTo(if (k == planned.lastIndex) w.to.at(after) else w.to)
                        .build()
                }
        }
    var t = t0?.toLong()?.toInt() ?: return walks
    return walks.mapIndexed { k, w ->
        val end = eta?.toLong()?.toInt()?.takeIf { k == walks.lastIndex && it >= t } ?: (t + w.durationS)
        w.toBuilder().setDep(t).setArr(end).build().also { t = end }
    }
}

private fun WalkPoint.at(call: StopCall?): WalkPoint {
    val quay: Quay = call?.quay ?: return this
    return toBuilder()
        .setQuay(quay)
        .setName(quay.stationName.ifBlank { name })
        .apply { if (quay.hasPos()) setPos(quay.pos) else if (changed(call)) clearPos() }
        .build()
}

/** It in place of the walk planned between the same two ends. */
private fun Walk.inPlaceOf(original: Walk, before: StopCall?, after: StopCall?): Walk {
    val result =
        toBuilder()
            .setKind(original.kind)
            .setFrom(if (before == null && hasFrom() && original.from.hasQuay()) from else original.from.at(before))
            .setTo(original.to.at(after))
    if (approximate) return result.build()
    // The published minimum belongs to the old pair of boarding points.
    if (original.hasOfficialMinS() && !original.from.changed(before) && !original.to.changed(after))
        result.setOfficialMinS(original.officialMinS)
    if (before == null && original.hasStartDoor() && !hasStartDoor()) result.setStartDoor(original.startDoor)
    if (after == null && !hasDoor()) {
        if (original.hasDoor()) result.setDoor(original.door)
        result.setNoStepFreeDoor(original.noStepFreeDoor)
    }
    return result.build()
}

// ---------------------------------------------------------------- what a list and its details show

/** What a journey says as long as neither it nor the clock moves. */
private class Shown(val laid: FollowWire.Laid?) {
    var parts: List<Part>? = null
    var transfers: List<Transfer>? = null
}

// Protobuf journeys are immutable. Don't project the same row on every Compose read.
private val projected = WeakHashMap<Journey, Shown>()

private fun Journey.shown(): Shown {
    synchronized(projected) {
        projected[this]?.let {
            return it
        }
    }
    val result = Shown(laid())
    synchronized(projected) { projected[this] = result }
    return result
}

internal fun Journey.parts(): List<Part> {
    val shown = shown()
    return shown.parts ?: assembled().through(viaList, shown.laid).also { shown.parts = it }
}

/** From each ride to the next, as they can be made by the times it has. */
internal fun Journey.transfers(): List<Transfer> {
    val shown = shown()
    return shown.transfers ?: changes(parts(), shown.laid?.steps.orEmpty()).also { shown.transfers = it }
}

private fun changes(parts: List<Part>, steps: List<Stage>): List<Transfer> {
    val rides = parts.filterIsInstance<Part.Ride>()
    return (1 until rides.size).mapNotNull { n ->
        val (before, after) = rides[n - 1] to rides[n]
        val from = steps.indexOfFirst { it.ride == n - 1 }
        val left =
            steps.drop(from + 1).takeWhile { it.ride != n }.mapNotNull { it.spare }.lastOrNull()
                ?: return@mapNotNull null
        Transfer(
            before,
            after,
            (after.from.departure ?: return@mapNotNull null) -
                (before.to.arrival ?: return@mapNotNull null) -
                left.stayS.toInt(),
            left.spare?.toInt() ?: return@mapNotNull null,
            parts.subList(parts.indexOf(before) + 1, parts.indexOf(after)).filterIsInstance<Part.Foot>(),
            left.stayS.toInt(),
            SpareLevel.valueOf(left.level.uppercase()),
        )
    }
}

/** With each place on the way at the ride it is said beside. */
private fun List<Part>.through(vias: List<Via>, laid: FollowWire.Laid?): List<Part> {
    val steps = laid?.steps ?: return this
    val at =
        laid.vias.mapIndexedNotNull { j, spot ->
            spot ?: return@mapIndexedNotNull null
            val host = spot.host?.takeIf { it.row == Row.BOARD || it.row == Row.ALIGHT }
            val row = host?.step ?: ((spot.i downTo 0) + (spot.i..steps.lastIndex)).find { steps[it].ride != null }
            row?.let { steps[it].ride }
                ?.let { ride ->
                    Triple(
                        ride,
                        vias[j],
                        spot to (host?.let { it.row == Row.BOARD } ?: (spot.i < row || spot.stop == 0)),
                    )
                }
        }
    if (at.isEmpty()) return this
    val rides = filterIsInstance<Part.Ride>()
    return map { part ->
        val here =
            at.filter { rides[it.first] === part }
                .ifEmpty {
                    return@map part
                }
        (part as Part.Ride).copy(
            vias =
                here.map { (_, via, seen) ->
                    val (spot, before) = seen
                    val passing = spot.stop?.takeIf { spot.seated }?.let { part.stops[it] }
                    val host =
                        passing
                            ?: when (spot.host?.row) {
                                Row.BOARD -> part.from
                                Row.ALIGHT -> part.to
                                else -> null
                            }
                    Stopover(host?.quay?.stationName ?: via.place.name, via.stayS, passing, before)
                },
        )
    }
}
