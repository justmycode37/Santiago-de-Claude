package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.TimelineWire as Wire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.tracking.OnboardJourney
import app.omniroute.santiago.transfers.encodePath
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.PlaceRef
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk

private fun Coord.point() = Wire.Point(latE7 / 1e7, lonE7 / 1e7)

private fun Walk.input() =
    Wire.Foot(
        directions = stepsCount > 0,
        distanceM = distanceM.toDouble(),
        durationS = durationS.toDouble(),
        kind = kindValue,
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

/** The ride on [trip] in place of the vehicle planned for the one at [leg] ([Journey.on]). Null: it is none for it. */
internal fun Journey.rideOn(leg: Int, trip: Trip): RideLeg? {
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
    return OnboardJourney.rideFrom(was, trip, span.first, span.last)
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
}

private fun Leg.input() =
    when {
        hasRide() -> ride.input()
        hasWalk() -> Wire.Leg(walk = walk.input())
        else -> Wire.Leg()
    }

/** Its legs as they are shown: the ones of a ride one sits through together, and no steps along the platform. */
internal fun Journey.assembled(): List<Part> =
    Wire.assemble(Wire.Plan(legs = legsList.map { it.input() }))?.parts.orEmpty().map { part ->
        val i = part.first
        if (part.ride == null) return@map Part.Foot(i, getLegs(i).walk)
        legsList.subList(i, part.last + 1).map { it.ride }.let { Part.Ride(i, it, stops = it.displayCalls(part)) }
    }

private fun PlaceRef.end() = Wire.End(id = id, point = if (hasPos()) pos.point() else null, title = name)

/** Which of [places] to name one after the other: not a station again right after itself, under whatever name. */
internal fun distinct(places: List<PlaceRef>): List<Int> =
    Wire.distinct(Wire.Distinct(places.map { it.end() })) ?: places.indices.toList()
