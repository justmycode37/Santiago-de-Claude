package app.omniroute.santiago.map

import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.RailWire
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Motion
import kante.v1.Onward
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.max
import org.json.JSONArray
import org.json.JSONObject

internal fun Motion.wire(): JSONObject? =
    if (lenM > 0f && lenM.isFinite() && accel.isFinite() && brake.isFinite() && cruise.isFinite())
        JSONObject()
            .put("accel", accel.toDouble())
            .put("brake", brake.toDouble())
            .put("cruise", cruise.toDouble())
            .put("lenM", lenM.toDouble())
    else null

/** How the engine found a train's times: by that the shared rules say when it most likely runs. */
internal fun Vehicle.forecast(): OwnWire.Forecast? {
    if (line.mode != Mode.MODE_RAIL) return null
    return OwnWire.Forecast(
        category = line.category,
        basis = basisValue,
        observedSeq = liveInfo.takeIf { it.hasObservedSeq() }?.observedSeq?.toLong(),
        observedKind = liveInfo.observedKindValue,
        dep = if (hasForecastDep()) forecastDep.toUInt().toDouble() else null,
        onward = onward.takeIf { it.hasForecastDep() }?.forecastDep?.toUInt()?.toDouble(),
    )
}

internal fun Mode.onRails() =
    when (this) {
        Mode.MODE_RAIL,
        Mode.MODE_RACK,
        Mode.MODE_METRO,
        Mode.MODE_TRAM,
        Mode.MODE_FUNICULAR -> true
        else -> false
    }

internal const val METRES_PER_DEG = 111195.0

internal fun Coord.mapPoint() = JSONArray().put(lat).put(lon)

/** A measured local way. Rust keeps a bounded, process-local cache of geometry. */
internal class Track(
    val points: List<Coord>,
    val way: HopWay,
    /** [points] are of a trip, not of [way]'s path. */
    private val isOfTrip: Boolean = false,
    /** Nothing is known of it, and it goes straight. */
    private val isGuess: Boolean = false,
) {
    companion object {
        /** Handles before this one hold no more. */
        @Volatile
        var oldest = 1
            private set

        @Synchronized
        fun letGo(before: Int) {
            if (before > oldest) oldest = before
        }
    }

    private var id = 0

    private fun register(): Double? {
        val coords = JSONArray()
        for (point in points) coords.put(point.mapPoint())
        val query = JSONObject().put("register", JSONObject().put("points", coords).put("raw", true))
        val result = Rules.ask(RuleName.VEHICLE_MAP, query) as? JSONArray ?: return null
        id = result.getInt(0)
        letGo(before = result.getInt(1))
        return result.getDouble(2)
    }

    private val measured = register()
    val valid
        get() = measured != null

    val spanStart
        get() = if (way.hasSpan()) way.span.start.toDouble() else 0.0

    val spanEnd
        get() = if (way.hasSpan()) way.span.end.toDouble() else 1.0

    val startsAtStop
        get() = spanStart <= 0

    val endsAtStop
        get() = spanEnd >= 1

    /** The handle is one the shared cache has let go of. */
    val isGone
        get() = id < oldest

    fun reference(): JSONObject {
        if (isGone) register()
        // (the same path is the same way, whichever answer it came with)
        val key =
            if (isOfTrip) (points.hashCode().toLong() and 0xffffffffL) * 65_536 + 65_535
            else if (way.path.isEmpty()) null
            else (way.path.hashCode().toLong() and 0xffffffffL) * 65_536 + way.path.length
        return JSONObject().put("id", id).put("start", spanStart).put("end", spanEnd).put("key", key)
    }

    /** What [RailWays] lays on surveyed tracks. */
    fun sent(): RailWire.Path? {
        if (isGuess) return null
        if (way.path.isNotEmpty()) return RailWire.Path(end = spanEnd, path = way.path, start = spanStart)
        return RailWire.Path(end = spanEnd, points = points.map { listOf(it.lat, it.lon) }, start = spanStart)
    }
}

private fun track(
    way: HopWay,
    from: Coord? = null,
    to: Coord? = null,
    full: List<Coord>? = null,
): Track? {
    fun joined(line: List<Coord>, shape: HopWay, isGuess: Boolean = false) =
        Track(line, shape, isGuess = isGuess).takeIf { it.valid }
    val decoded = decodePath(way.path, HOP_PRECISION)
    if (decoded.size >= 2 && decoded.all { it.usable() }) {
        joined(decoded, way)?.let {
            return it
        }
    }
    if (full != null && full.size >= 2 && full.all { it.usable() }) {
        Track(full, way.toBuilder().clearSpan().clearPath().build(), isOfTrip = true)
            .takeIf { it.valid }
            ?.let {
                return it
            }
    }
    if (from != null && to != null && from.usable() && to.usable() && from != to) {
        return joined(listOf(from, to), HopWay.getDefaultInstance(), isGuess = true)
    }
    return null
}

/** For a trip outside the live viewport the path is precision 7 and indexed by calls, not stop IDs. */
private class TripTracks(trip: Trip, vehicle: Vehicle) {
    private val path = decodePath(trip.path)
    private val calls = trip.callsList
    private val offsets = trip.pathAtList
    private val here = calls.indexOfFirst { it.seq == trip.position.seq }
    private val to = if (vehicle.from == vehicle.to) here else calls.indexOfFirst { it.seq == vehicle.nextSeq }

    private fun segment(first: Int, last: Int): List<Coord>? {
        if (first < 0 || last <= first) return null
        val start = offsets.getOrNull(first) ?: return null
        val end = offsets.getOrNull(last) ?: return null
        if (start < 0 || end <= start || end >= path.size) return null
        return path.subList(start, end + 1)
    }

    val behind = segment((here - 1 downTo 0).firstOrNull { !calls[it].skipped } ?: -1, here)
    val current = segment(here, to)
    val onward = if (vehicle.hasOnward()) segment(to, calls.indexOfFirst { it.seq == vehicle.onward.nextSeq }) else null
}

/** One way a vehicle drives, between two of its stops. */
internal class WayTo(
    val seq: Int,
    val from: Coord,
    val to: Coord,
    val dep: Double,
    val arr: Double,
    val track: Track,
    val motion: Motion,
) {
    /** As the hop after another one. [placed]: its way on surveyed tracks. */
    fun onward(placed: JSONObject? = null): JSONObject =
        JSONObject()
            .put("to", to.mapPoint())
            .put("seq", seq)
            .put("dep", dep)
            .put("arr", arr)
            .put("motion", motion.wire())
            .put("way", placed ?: track.reference())
}

/** A vehicle as an answer tells of it, its paths decoded and measured once: a record for the shared fleet. */
internal class VehicleMotion(
    val vehicle: Vehicle,
    val engineTime: Int?,
    internal val sourceTrip: Trip? = null,
    val receivedAt: Long = 0L,
    val details: PlatformDetails? = null,
    val body: Body = VehicleBodies.forLine(vehicle.line),
    /** Drawn at the times it most likely has; else as they were told. */
    val isLikely: Boolean = false,
) {
    val label = lineLabel(vehicle.line)
    val colors = lineColors(vehicle.line, vehicle.headsign)
    val estimate = sourceTrip != null
    val rail = vehicle.line.mode.onRails()
    val live: Boolean = run {
        val state =
            if (vehicle.hasLiveInfo() && vehicle.liveInfo.state != LiveState.LIVE_STATE_UNSPECIFIED) {
                vehicle.liveInfo.state
            } else {
                vehicle.live
            }
        state != LiveState.LIVE_STATE_STALE && state != LiveState.LIVE_STATE_TIMETABLE
    }
    private val previous: Track?
    private val current: Track?
    private val next: Track?
    private val hasEndpoints = vehicle.from.usable() && vehicle.to.usable()

    init {
        val trip = sourceTrip?.takeIf { it.path.isNotBlank() }?.let { TripTracks(it, vehicle) }
        previous = track(vehicle.behind, full = trip?.behind)?.takeIf { it.endsAtStop }
        current = track(vehicle.way, vehicle.from, vehicle.to, trip?.current)
        next = if (vehicle.hasOnward()) track(vehicle.onward.way, vehicle.to, vehicle.onward.to, trip?.onward) else null
    }

    private val hasHeading = vehicle.hasHeading() && vehicle.heading.isFinite()
    private val departure = vehicle.dep.toUInt().toDouble()
    private val arrival = vehicle.arr.toUInt().toDouble()
    private val frac = vehicle.frac.toDouble().takeIf { it.isFinite() } ?: 0.0
    private val answer =
        engineTime?.takeIf { it != 0 }?.toUInt()?.toDouble() ?: (departure + max(arrival - departure, 0.0) * frac)

    private val onward =
        if (next != null && hasEndpoints)
            WayTo(
                seq = vehicle.onward.nextSeq,
                from = vehicle.to,
                to = vehicle.onward.to,
                dep = vehicle.onward.dep.toUInt().toDouble(),
                arr = vehicle.onward.arr.toUInt().toDouble(),
                track = next,
                motion = next.way.motion,
            )
        else null

    /** The ways this answer knows. */
    internal fun ways(): List<WayTo> =
        listOfNotNull(
            current
                ?.takeIf { hasEndpoints && vehicle.from != vehicle.to }
                ?.let { WayTo(vehicle.nextSeq, vehicle.from, vehicle.to, departure, arrival, it, it.way.motion) },
            onward,
        )

    private var record: JSONObject? = null

    /** What [RailWays] is told of it, as [id]; null: it does not run on rails, or has no way. */
    fun sent(id: String): RailWire.Row? {
        if (!rail || !hasEndpoints) return null
        return RailWire.Row(
            arr = arrival,
            behind = previous?.sent(),
            dep = departure,
            from = listOf(vehicle.from.lat, vehicle.from.lon),
            id = id,
            mode = vehicle.line.modeValue,
            onward = onward?.let { RailWire.Next(dep = it.dep, way = it.track.sent()) },
            point = vehicle.point.takeIf { vehicle.hasPoint() && it.usable() }?.let { listOf(it.lat, it.lon) },
            t = answer,
            to = listOf(vehicle.to.lat, vehicle.to.lon),
            way = current?.sent(),
        )
    }

    /**
     * Its ways on surveyed tracks, by [RailWays]; null: it goes as it was sent. Known before the fleet is told of it.
     */
    @get:Synchronized
    @set:Synchronized
    var placed: JSONObject? = null
        set(value) {
            field = value
            record = null
        }

    /** What the shared fleet is told of it (engine/rust/crates/rules, vehicle_map/fleet.rs `Record`), as [id]. */
    @Synchronized
    fun record(id: String): JSONObject {
        val stale = listOfNotNull(previous, current, next).any { it.isGone }
        record
            ?.takeIf { !stale && it.getString("id") == id }
            ?.let {
                return it
            }
        val colors = listOf(colors.bg, colors.fg, colors.line, colors.dline).map { it.drop(1).toInt(16) }
        val look =
            JSONObject()
                .put("label", label)
                .put("headsign", vehicle.headsign)
                .put("colors", JSONArray(colors))
                .put("live", live && !estimate)
                .put("extra", vehicle.extra)
                .put("make", body.appearance)
        val placed = placed
        fun mark(at: Coord) = details?.cabMark(vehicle.line, at)?.mapPoint() ?: JSONObject.NULL
        return JSONObject()
            .put("id", id)
            .put("mode", vehicle.line.modeValue)
            .put("raw", rail && placed == null)
            .put("bearing", if (hasHeading) Math.toRadians(vehicle.heading.toDouble()) else null)
            .put("from", if (hasEndpoints) vehicle.from.mapPoint() else null)
            .put("to", if (hasEndpoints) vehicle.to.mapPoint() else null)
            .put(
                "point",
                placed?.optJSONArray("point") ?: vehicle.point.takeIf { vehicle.hasPoint() && it.usable() }?.mapPoint(),
            )
            .put("seq", vehicle.nextSeq)
            .put("dep", departure)
            .put("arr", arrival)
            .put("anchor", JSONArray().put(answer).put(frac))
            .put("motion", current?.way?.motion?.wire())
            .put("likely", if (isLikely) vehicle.forecast()?.write() else null)
            .put("way", placed?.optJSONObject("way") ?: current?.reference())
            .put("behind", placed?.optJSONObject("behind") ?: previous?.reference())
            .put("onward", onward?.onward(placed?.optJSONObject("onward")))
            .put("marks", JSONArray().put(mark(vehicle.from)).put(mark(vehicle.to)).put(mark(vehicle.onward.to)))
            .put("make", body.appearance)
            .put("look", look)
            .also { record = it }
    }

    /** The signs of the platform at [stop], for a train that comes to it. */
    fun approachAt(stop: Coord): PlatformApproach? =
        if (vehicle.line.mode != Mode.MODE_RAIL || !stop.usable()) null
        else details?.signsAt(stop)?.let { PlatformApproach(stop, it) }
}

/** The vehicle selected from a departures board stays visible outside the live layer's normal zoom range. */
internal fun Trip.mapVehicle(): Vehicle? {
    val p = position
    val standing = p.state == PositionState.POSITION_STATE_AT
    if (cancelled || !hasPosition() || (!standing && p.state != PositionState.POSITION_STATE_BETWEEN)) return null
    val here = callsList.firstOrNull { it.seq == p.seq }
    val next = callsList.firstOrNull {
        !it.skipped && if (!standing && p.hasNextSeq()) it.seq == p.nextSeq else it.seq > p.seq
    }
    val from = p.from.takeIf { it.usable() } ?: here?.quay?.pos?.takeIf { it.usable() } ?: p.point
    val to = if (standing) from else p.to.takeIf { it.usable() } ?: next?.quay?.pos ?: p.to
    if (!p.point.usable() && (!from.usable() || !to.usable())) return null
    val leaves = if (p.hasDep()) p.dep else here?.departure
    val arrives = if (p.hasArr()) p.arr else if (standing) here?.arrival else next?.arrival
    val v =
        Vehicle.newBuilder()
            .setLine(line)
            .setHeadsign(headsign)
            .setTripId(tripId)
            .setServiceDate(serviceDate)
            .setLive(live)
            .setFrom(from)
            .setTo(to)
            .setArr(arrives ?: 0)
            .setDep(leaves ?: 0)
            .setFrac(p.frac)
            .setBasis(p.basis)
            .setNextSeq(next?.seq ?: p.nextSeq)
            .setNextStop(next?.quay?.stationName.orEmpty())
    if (hasLiveInfo()) v.liveInfo = liveInfo
    if (!standing && p.hasWay()) v.way = p.way
    if (p.point.usable()) v.point = p.point
    if (p.hasHeading()) v.heading = p.heading
    val onward = if (standing) next else next?.let { end -> callsList.firstOrNull { !it.skipped && it.seq > end.seq } }
    val onwardDep = if (standing) leaves else next?.departure
    val onwardArr = onward?.arrival
    if (
        onward != null &&
            onward.quay.pos.usable() &&
            onwardDep != null &&
            onwardArr != null &&
            onwardArr.toUInt() > onwardDep.toUInt()
    ) {
        v.onward =
            Onward.newBuilder()
                .setNextSeq(onward.seq)
                .setDep(onwardDep)
                .setArr(onwardArr)
                .setTo(onward.quay.pos)
                .build()
    }
    return v.build()
}
