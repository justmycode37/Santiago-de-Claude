package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.TimelineWire as Wire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.tracking.OnboardJourney
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.encodePath
import java.util.WeakHashMap
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Line
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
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
    return toBuilder()
        .setFrom(calls.first())
        .setTo(calls.last())
        .clearIntermediate()
        .addAllIntermediate(calls.drop(1).dropLast(1))
        .setCancelled(trip.cancelled)
        .setLive(trip.live)
        // (a stop it makes after all is only on the live trip's path)
        .apply { if (result.inserted.isNotEmpty()) along(trip, from, to) }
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

/** Takes the part of the trip's path between two of its calls, where it has a usable one. */
internal fun RideLeg.Builder.along(trip: Trip, from: StopCall, to: StopCall): RideLeg.Builder {
    if (trip.path.isEmpty()) return this
    val path = runCatching { decodePath(trip.path) }.getOrNull() ?: return this
    val cut =
        Wire.cut(
            Wire.Cut(
                calls = trip.callsList.map { it.seq.toUInt().toLong() },
                from = from.seq.toUInt().toLong(),
                pathAt = trip.pathAtList.map { it.toUInt().toLong() },
                points = path.size,
                straightHops = trip.straightHopsList.map { it.toUInt().toLong() },
                to = to.seq.toUInt().toLong(),
            ),
        )
    val track = cut?.track ?: return this
    return setPath(encodePath(path.subList(track.first, track.last + 1)))
        .clearPathAt()
        .addAllPathAt(track.pathAt)
        .clearStraightHops()
        .addAllStraightHops(track.straightHops)
}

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

// Protobuf journeys are immutable. Don't project the same row on every Compose read.
private val projected = WeakHashMap<Journey, List<Part>>()

internal fun Journey.parts(): List<Part> {
    synchronized(projected) {
        projected[this]?.let {
            return it
        }
    }
    val assembly =
        Wire.assemble(
            Wire.Plan(
                arr.seconds(),
                legsList.map {
                    when {
                        it.hasRide() -> it.ride.input()
                        it.hasWalk() -> Wire.Leg(walk = it.walk.input())
                        else -> Wire.Leg()
                    }
                },
            ),
        ) ?: return emptyList()
    val parts =
        assembly.parts.map { part ->
            val i = part.first
            if (part.ride == null) {
                val w = getLegs(i).walk
                Part.Foot(i, w, hasHeld() && held.legsList.getOrNull(i)?.walk?.durationS != w.durationS)
            } else {
                val legs = legsList.subList(i, part.last + 1).map { it.ride }
                Part.Ride(i, legs, change = saidChanges().getOrNull(part.ride - 1), stops = legs.displayCalls(part))
            }
        }
    val result = if (viaCount == 0) parts else annotate(parts)
    synchronized(projected) { projected[this] = result }
    return result
}

private fun Journey.annotate(parts: List<Part>): List<Part> {
    val layout =
        Wire.layout(
            Wire.Layout(
                parts.map { p ->
                    when (p) {
                        is Part.Foot -> Wire.Section(walk = p.walk.input())
                        is Part.Ride -> Wire.Section(stops = p.stops.map { it.station() })
                    }
                },
                viaList.map {
                    Wire.Via(if (it.place.hasPos()) it.place.pos.point() else null, it.place.id, it.stayS.toDouble())
                },
            ),
        ) ?: return parts
    val rides = parts.filterIsInstance<Part.Ride>()
    val labels = layout.flatMap { it.labels }.groupBy { rides[it.ride].index }
    return parts.map { p ->
        if (p !is Part.Ride) return@map p
        val at = labels[p.index] ?: return@map p
        p.copy(
            transferStay = at.sumOf { it.transferStay },
            vias =
                at.map { label ->
                    val via = getVia(viaCount - label.n)
                    val call = label.nameRide?.let { rides[it].stops[requireNotNull(label.nameStop)] }
                    Stopover(call?.quay?.stationName ?: via.place.name, via.stayS, label.stop?.let { p.stops[it] })
                },
        )
    }
}

internal fun transfers(parts: List<Part>): List<Transfer> {
    val pieces = parts.map { p ->
        when (p) {
            is Part.Foot -> Wire.Element(durationS = p.walk.durationS.toDouble(), measured = p.measuredHere)
            is Part.Ride ->
                Wire.Element(
                    arr = p.to.arrival?.seconds(),
                    dep = p.from.departure?.seconds(),
                    stationWalk = p.change?.takeIf { it.hasStationWalk() }?.stationWalk?.durationS?.toDouble(),
                    stayS = p.change?.stayS?.toDouble() ?: 0.0,
                    viaS = p.transferStay,
                )
        }
    }
    return Wire.transfers(Wire.Transfers(pieces)).orEmpty().map { t ->
        Transfer(
            parts[t.before] as Part.Ride,
            parts[t.after] as Part.Ride,
            t.gap.toInt(),
            t.spare.toInt(),
            parts.subList(t.before + 1, t.after).filterIsInstance<Part.Foot>(),
            t.stayS.toInt(),
        )
    }
}

/** When each walk begins and ends. [eta]: under way, where a walk routed again ends. */
internal fun Journey.schedule(margin: Int = 0, eta: ((Int) -> Long?)? = null): List<Wire.Window> =
    Wire.schedule(
            Wire.Schedule(
                tracking = eta != null,
                leave = said.leave.seconds(),
                beThere = if (said.hasBeThere()) said.beThere.seconds() else null,
                freeAt = if (said.hasFreeAt()) said.freeAt.seconds() else null,
                margin = margin.toDouble(),
                legs =
                    legsList.mapIndexed { i, l ->
                        if (l.hasRide())
                            Wire.Segment(dep = l.ride.from.departure?.seconds(), arr = l.ride.to.arrival?.seconds())
                        else
                            Wire.Segment(
                                walk = l.walk.input(),
                                eta = eta?.invoke(i)?.div(1000.0),
                                originalS = held.legsList.getOrNull(i)?.walk?.durationS?.toDouble(),
                            )
                    },
            ),
        )
        .orEmpty()
