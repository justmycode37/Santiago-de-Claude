package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.TimelineWire as Wire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.tracking.OnboardJourney
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.encodePath
import java.util.WeakHashMap
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.PlaceRef
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.SaidChange
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Via
import kante.v1.Walk

private fun Int.seconds() = toUInt().toDouble()

private fun Coord.point() = Wire.Point(latE7 / 1e7, lonE7 / 1e7)

private fun Walk.input() =
    Wire.Foot(
        arr = arr.seconds(),
        dep = dep.seconds(),
        durationS = durationS.toDouble(),
        distanceM = distanceM.toDouble(),
        directions = stepsCount > 0,
        door = hasDoor(),
        kind = kindValue,
        unavailable = directionsUnavailable,
        from = if (from.hasPos()) from.pos.point() else null,
        to = if (to.hasPos()) to.pos.point() else null,
        station = to.quay.stationId,
    )

private fun StopCall.input() =
    Wire.Call(
        seq = seq.toUInt().toLong(),
        skipped = skipped,
        dep = if (hasDep()) dep.toUInt().toLong() else null,
        arr = if (hasArr()) arr.toUInt().toLong() else null,
        aimedDep = if (hasAimedDep()) aimedDep.toUInt().toLong() else null,
        aimedArr = if (hasAimedArr()) aimedArr.toUInt().toLong() else null,
    )

private fun StopCall.timed(row: Wire.Stop): StopCall {
    if (input() == Wire.Call(row.aimedArr, row.aimedDep, row.arr, row.dep, seq.toUInt().toLong(), skipped)) return this
    return toBuilder()
        .clearArr()
        .clearDep()
        .clearAimedArr()
        .clearAimedDep()
        .apply {
            row.arr?.let { setArr(it.toInt()) }
            row.dep?.let { setDep(it.toInt()) }
            row.aimedArr?.let { setAimedArr(it.toInt()) }
            row.aimedDep?.let { setAimedDep(it.toInt()) }
        }
        .build()
}

private fun RideLeg.calls() = listOf(from) + intermediateList + to

private fun RideLeg.input(through: Boolean = stayOnBoard) = Wire.Leg(calls().map { it.input() }, cancelled, through)

internal fun RideLeg.updated(trip: Trip): RideLeg {
    val stops = calls()
    val result =
        Wire.update(
            Wire.Update(
                calls = trip.callsList.map { it.input() },
                count = 1,
                first = from.seq.toUInt().toLong(),
                last = to.seq.toUInt().toLong(),
                indices = stops.mapIndexed { i, c -> Wire.Index(0, c.seq.toUInt().toLong(), i) },
                stops = stops.map { it.input() },
            ),
        ) ?: return this
    val calls = result.stops.map { row -> (row.old?.let { stops[it] } ?: trip.getCalls(row.call)).timed(row) }
    // (a stop it makes after all is only on the live trip's path)
    val part = if (result.inserted.isNotEmpty()) Wire.cut(trip.part(from.seq, to.seq)) else null
    return toBuilder()
        .apply { part?.track?.let { setTrack(trip, it) } }
        .setFrom(calls.first())
        .setTo(calls.last())
        .clearIntermediate()
        .addAllIntermediate(calls.drop(1).dropLast(1))
        .setCancelled(trip.cancelled)
        .setLive(trip.live)
        .build()
}

internal fun List<RideLeg>.displayCalls(part: Wire.Part? = null): List<StopCall> {
    val group =
        part
            ?: Wire.assemble(Wire.Plan(legs = mapIndexed { i, leg -> leg.input(i > 0) }))?.parts?.firstOrNull()
            ?: return listOf(first().from, last().to)
    val calls = map { it.calls() }
    return group.stops.map { row -> calls[row.leg][row.call].timed(row) }
}

/** The legs where the vehicle goes on as another line or to another place while you stay on board. */
internal fun Part.Ride.turns(): List<Int> =
    Wire.turns(Wire.Turns(legs.map { Wire.Shown(headsign = it.headsign, label = lineLabel(it.line)) })).orEmpty()

/** The part of the trip to ask the shared rules for, between two of its calls. */
internal fun Trip.part(from: Int, to: Int) =
    Wire.Cut(
        calls = callsList.map { it.seq.toUInt().toLong() },
        from = from.toUInt().toLong(),
        pathAt = pathAtList.map { it.toUInt().toLong() },
        places = callsList.map { c -> if (c.quay.hasPos()) c.quay.pos.point() else null },
        points = way().size,
        straightHops = straightHopsList.map { it.toUInt().toLong() },
        to = to.toUInt().toLong(),
    )

private fun Trip.way() = runCatching { decodePath(path) }.getOrDefault(emptyList())

/** The ride along that part of [trip], with its track where it has a usable one. */
internal fun RideLeg.along(trip: Trip, part: Wire.Piece): RideLeg.Builder {
    val calls = trip.callsList.subList(part.first, part.last + 1)
    return toBuilder()
        .clearBearing()
        .setFrom(calls.first())
        .setTo(calls.last())
        .clearIntermediate()
        .addAllIntermediate(calls.subList(1, calls.lastIndex))
        .setGeometry(encodePath(calls.mapNotNull { c -> c.quay.pos.takeIf { c.quay.hasPos() } }))
        .clearPath()
        .clearPathAt()
        .clearStraightHops()
        .apply {
            part.bearing?.let { setBearing(it.toFloat()) }
            part.track?.let { setTrack(trip, it) }
        }
}

private fun RideLeg.Builder.setTrack(trip: Trip, track: Wire.Track): RideLeg.Builder =
    setPath(encodePath(trip.way().subList(track.first, track.last + 1)))
        .clearPathAt()
        .addAllPathAt(track.pathAt)
        .clearStraightHops()
        .addAllStraightHops(track.straightHops)

private fun StopCall.station() = Wire.Station(quay.stationId, skipped)

private fun vehicle(trip: String, date: String, line: Line) =
    Wire.Vehicle(category = line.category, date = date, mode = line.modeValue, name = line.name, trip = trip)

/**
 * The journey with [trip] in place of the vehicle planned for the ride at [leg] (as in [Journey.getLegsList]): another
 * one of its line, with the same stops from where they board to where they get off. It has that one's calls, times and
 * way, and every leg keeps its number. Nothing is said of it until the engine is asked again. Null: it is none (or the
 * same one, or they stay seated while it goes on as another trip).
 */
internal fun Journey.on(leg: Int, trip: Trip): Journey? {
    val ride =
        parts().filterIsInstance<Part.Ride>().find { leg in it.index..it.index + it.legs.lastIndex } ?: return null
    val was = ride.first
    val span =
        Wire.swap(
            Wire.Swap(
                calls = trip.callsList.map { it.station() },
                cancelled = trip.cancelled,
                legs = ride.legs.size,
                stops = ride.stops.map { it.station() },
                trip = vehicle(trip.tripId, trip.serviceDate, trip.line),
                was = vehicle(was.tripId, was.serviceDate, was.line),
            ),
        ) ?: return null
    val new =
        OnboardJourney.rideFrom(was, trip, span.first, span.last)
            .setTripId(trip.tripId)
            .setServiceDate(trip.serviceDate)
            .setLine(trip.line)
            .setHeadsign(trip.headsign)
            .setLive(trip.live)
            .setCancelled(false)
            // (they are of the vehicle they are not on)
            .clearNumber()
            .clearTowards()
            .clearOtherWays()
            .clearChangeStops()
            .apply { if (trip.hasNumber()) setNumber(trip.number) }
            .build()
    // (the engine is asked with the times it was planned with)
    val out = held().toBuilder().clearSaid().setLegs(leg, getLegs(leg).toBuilder().setRide(new))
    if (leg == 0) new.from.departure?.let(out::setDep)
    if (leg == legsCount - 1) new.to.arrival?.let(out::setArr)
    return out.build()
}

/** What a journey says as long as neither it nor the clock moves: its parts, and the changes between its rides. */
private class Shown(val parts: List<Part>, val transfers: List<Transfer>)

// Protobuf journeys are immutable. Don't project the same row on every Compose read.
private val projected = WeakHashMap<Journey, Shown>()

private fun Journey.shown(): Shown {
    synchronized(projected) {
        projected[this]?.let {
            return it
        }
    }
    val result = project()
    synchronized(projected) { projected[this] = result }
    return result
}

internal fun Journey.parts(): List<Part> = shown().parts

/** From each ride to the next, as they can be made by the times it has. */
internal fun Journey.transfers(): List<Transfer> = shown().transfers

private fun Leg.input() =
    when {
        hasRide() -> ride.input()
        hasWalk() -> Wire.Leg(walk = walk.input())
        else -> Wire.Leg()
    }

private fun Journey.project(): Shown {
    val assembly =
        Wire.assemble(Wire.Plan(arr.seconds(), legsList.map { it.input() })) ?: return Shown(emptyList(), emptyList())
    val course = course()
    val vias = course?.vias.orEmpty().withIndex().filter { it.value?.ride != null }.groupBy { it.value?.ride }
    val parts =
        assembly.parts.mapIndexed { n, part ->
            val i = part.first
            if (part.ride == null) return@mapIndexed Part.Foot(i, getLegs(i).walk)
            val ride =
                legsList
                    .subList(i, part.last + 1)
                    .map { it.ride }
                    .let { Part.Ride(i, it, stops = it.displayCalls(part)) }
            val at = vias[n] ?: return@mapIndexed ride
            ride.copy(vias = at.map { (j, seen) -> ride.stopover(getVia(j), requireNotNull(seen)) })
        }
    val transfers =
        course?.changes.orEmpty().map { c ->
            Transfer(
                parts[c.before] as Part.Ride,
                parts[c.after] as Part.Ride,
                c.gap.toInt(),
                c.spare.toInt(),
                parts.subList(c.before + 1, c.after).filterIsInstance<Part.Foot>(),
                c.stayS.toInt(),
                SpareLevel.valueOf(c.level.uppercase()),
            )
        }
    return Shown(parts, transfers)
}

private fun Part.Ride.stopover(via: Via, seen: Wire.Visited): Stopover {
    val passing = seen.stop?.let { stops[it] }
    val host =
        passing
            ?: when (seen.row) {
                Wire.Row.BOARD -> from
                Wire.Row.ALIGHT -> to
                else -> null
            }
    return Stopover(host?.quay?.stationName ?: via.place.name, via.stayS, passing, seen.before)
}

private fun Quay.end() = Wire.End(id = stationId, point = if (hasPos()) pos.point() else null, title = stationName)

private fun PlaceRef.end() = Wire.End(id = id, point = if (hasPos()) pos.point() else null, title = name)

/** Which of [places] to name one after the other: not a station again right after itself, under whatever name. */
internal fun distinct(places: List<PlaceRef>): List<Int> =
    Wire.distinct(Wire.Distinct(places.map { it.end() })) ?: places.indices.toList()

private fun SaidChange.input() =
    Wire.Assessment(
        level = levelValue,
        missedOverS = if (hasMissedOverS()) missedOverS.toDouble() else null,
        spareS = if (hasSpareS()) spareS.toDouble() else null,
        stationSpare = if (hasStationWalk()) stationWalk.spareS.toDouble() else null,
        stationWalk = if (hasStationWalk()) stationWalk.durationS.toDouble() else null,
        stayS = stayS.toUInt().toDouble(),
        tightOverS = if (hasTightOverS()) tightOverS.toDouble() else null,
    )

/** Each leg as it came with the plan. A walk put in since, to another platform, took no time then. */
private fun Journey.stretches(etas: Map<Int, Long>): List<Wire.Stretch> {
    val was = ArrayDeque(held.legsList)
    return legsList.mapIndexed { i, leg ->
        val added = leg.hasWalk() && was.firstOrNull()?.hasRide() == true
        val old = if (added) null else was.removeFirstOrNull()
        if (leg.hasRide())
            Wire.Stretch(
                alight = leg.ride.to.quay.end(),
                board = leg.ride.from.quay.end(),
                leg = leg.input(),
                offered = old?.ride?.takeIf { it.hasArr() }?.let { Wire.Offered(it.arr.seconds(), it.dep.seconds()) },
                stations = leg.ride.calls().map { it.quay.stationId },
            )
        else {
            val dep = (old?.walk?.dep ?: leg.walk.dep).seconds()
            val took = if (added) 0 else old?.walk?.durationS ?: leg.walk.durationS
            Wire.Stretch(
                eta = etas[i]?.div(1000.0),
                leg = leg.input(),
                offered = Wire.Offered(dep + took, dep),
            )
        }
    }
}

/**
 * When each walk begins and ends, what is left at each change and where each via is, by the times the journey has.
 * [setOut]: the first walk stays where it is. [etas]: where a walk was routed again under way, when it ends (ms).
 * [margin]: seconds to keep free at a change, in the slack only.
 */
internal fun Journey.course(
    margin: Int = 0,
    setOut: Boolean = false,
    etas: Map<Int, Long> = emptyMap(),
    now: Long? = null,
    place: Wire.Whereabouts? = null,
    asking: Wire.Asking = Wire.Asking(),
): Wire.Course? =
    Wire.itinerary(
        Wire.Itinerary(
            asking = asking,
            beThere = if (said.hasBeThere()) said.beThere.seconds() else null,
            changes = saidChanges().map { it.input() },
            freeAt = if (said.hasFreeAt()) said.freeAt.seconds() else null,
            leave = said.leave.seconds(),
            legs = stretches(etas),
            margin = margin.toDouble(),
            now = now?.div(1000.0),
            place = place,
            setOut = setOut,
            vias = viaList.map { Wire.Wish(it.place.end(), it.stayS.toDouble()) },
        ),
    )

/**
 * The places still to go through, as a new plan from here should ask for them: with what is left of a stay begun. One
 * the journey does not go through any more is still to come. [been]: at how many of them they say they have been. One
 * that looks done with but is not keeps all of its stay. Null: as it looks.
 */
internal fun Journey.viasAhead(place: Wire.Whereabouts?, now: Long, been: Int? = null): List<Via> {
    if (viaCount == 0) return emptyList()
    val seen = course(setOut = true, now = now, place = place)?.vias ?: return viaList.drop(been ?: 0)
    val first = been ?: seen.indexOfFirst { it?.behind != true }
    val next = viaList.getOrNull(first) ?: return emptyList()
    val left = seen.getOrNull(first)?.takeIf { !it.behind }?.remaining?.toInt() ?: next.stayS
    return listOf(next.toBuilder().setStayS(left).build()) + viaList.drop(first + 1)
}
