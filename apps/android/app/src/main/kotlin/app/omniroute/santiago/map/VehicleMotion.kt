package app.omniroute.santiago.map

import android.graphics.Color
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.HOP_PRECISION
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

internal const val METRES_PER_DEG = 111195.0

internal fun Coord.mapPoint() = JSONArray().put(lat).put(lon)

/** A measured local way. Rust keeps a bounded, process-local cache of geometry. */
internal class Track(val points: List<Coord>, val way: HopWay) {
    private companion object {
        @Volatile var oldest = 1
    }

    private var id = 0

    private fun register(): Double? {
        val coords = JSONArray()
        for (point in points) coords.put(point.mapPoint())
        val query = JSONObject().put("register", JSONObject().put("points", coords).put("raw", true))
        val result = Rules.ask(RuleName.VEHICLE_MAP, query) as? JSONArray ?: return null
        id = result.getInt(0)
        oldest = result.getInt(1)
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
            if (way.path.isEmpty()) null else (way.path.hashCode().toLong() and 0xffffffffL) * 65_536 + way.path.length
        return JSONObject().put("id", id).put("start", spanStart).put("end", spanEnd).put("key", key)
    }
}

private fun track(
    way: HopWay,
    from: Coord? = null,
    to: Coord? = null,
    full: List<Coord>? = null,
): Track? {
    fun joined(line: List<Coord>, shape: HopWay) = Track(line, shape).takeIf { it.valid }
    val decoded = decodePath(way.path, HOP_PRECISION)
    if (decoded.size >= 2 && decoded.all { it.usable() }) {
        joined(decoded, way)?.let {
            return it
        }
    }
    if (full != null && full.size >= 2 && full.all { it.usable() }) {
        joined(full, way.toBuilder().clearSpan().build())?.let {
            return it
        }
    }
    if (from != null && to != null && from.usable() && to.usable() && from != to) {
        return joined(listOf(from, to), HopWay.getDefaultInstance())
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
    /** As the hop after another one. */
    fun onward(): JSONObject =
        JSONObject()
            .put("to", to.mapPoint())
            .put("seq", seq)
            .put("dep", dep)
            .put("arr", arr)
            .put("motion", motion.wire())
            .put("way", track.reference())
}

/** A vehicle as an answer tells of it, its paths decoded and measured once: a record for the shared fleet. */
internal class VehicleMotion(
    val vehicle: Vehicle,
    val engineTime: Int?,
    internal val sourceTrip: Trip? = null,
    val receivedAt: Long = 0L,
    val details: PlatformDetails? = null,
    val body: Body = VehicleBodies.forLine(vehicle.line),
) {
    val len = 2 * (body.cars + 2)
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

    // With neither a direction nor a way the line badge can still be shown at the reported point.
    val hasDirection = current != null || previous != null || next != null || hasHeading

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

    /** What the shared fleet is told of it (engine/rust/crates/rules, vehicle_map/fleet.rs `Record`), as [id]. */
    @Synchronized
    fun record(id: String): JSONObject {
        val stale = listOfNotNull(previous, current, next).any { it.isGone }
        record
            ?.takeIf { !stale && it.getString("id") == id }
            ?.let {
                return it
            }
        val colors = listOf(colors.bg, colors.fg, colors.line, colors.dline).map { Color.parseColor(it) and 0xffffff }
        val look =
            JSONObject()
                .put("label", label)
                .put("headsign", vehicle.headsign)
                .put("colors", JSONArray(colors))
                .put("live", live && !estimate)
                .put("extra", vehicle.extra)
                .put("make", body.appearance)
        fun mark(at: Coord) = details?.cabMark(vehicle.line, at)?.mapPoint() ?: JSONObject.NULL
        return JSONObject()
            .put("id", id)
            .put("mode", vehicle.line.modeValue)
            .put("raw", true)
            .put("bearing", if (hasHeading) Math.toRadians(vehicle.heading.toDouble()) else null)
            .put("from", if (hasEndpoints) vehicle.from.mapPoint() else null)
            .put("to", if (hasEndpoints) vehicle.to.mapPoint() else null)
            .put("point", vehicle.point.takeIf { vehicle.hasPoint() && it.usable() }?.mapPoint())
            .put("seq", vehicle.nextSeq)
            .put("dep", departure)
            .put("arr", arrival)
            .put("anchor", JSONArray().put(answer).put(frac))
            .put("motion", current?.way?.motion?.wire())
            .put("way", current?.reference())
            .put("behind", previous?.reference())
            .put("onward", onward?.onward())
            .put("marks", JSONArray().put(mark(vehicle.from)).put(mark(vehicle.to)).put(mark(vehicle.onward.to)))
            .put("make", body.appearance)
            .put("look", look)
            .also { record = it }
    }

    /** The signs of the platform at [stop], for a train that comes to it. */
    fun approachAt(stop: Coord): PlatformApproach? =
        if (vehicle.line.mode != Mode.MODE_RAIL || !stop.usable()) null
        else details?.signsAt(stop)?.let { PlatformApproach(stop, it) }

    /**
     * A board trip and the live fleet have independent answer times. Account for time in transit on the engine's clock,
     * falling back to time since receipt when an answer is unstamped.
     */
    fun elapsedAt(engineNow: Double, ageMs: Long): Double =
        if (engineTime != null && engineTime != 0 && engineNow.isFinite()) (engineNow - answer).coerceAtLeast(0.0)
        else ageMs.coerceAtLeast(0L) / 1000.0

    /** By its own times alone, as on the terrain: its middle and then its joints, front first. Whether it moves. */
    fun sample(seconds: Double, out: DoubleArray, start: Int): Boolean =
        once(JSONObject().put("row", record("")).put("now", answer + seconds), out, start)

    /** The same where a phone has it. */
    fun sampleAt(placed: OwnPlaced, out: DoubleArray, start: Int): Boolean =
        once(JSONObject().put("row", placed.record).put("f", placed.share), out, start)

    private fun once(what: JSONObject, out: DoubleArray, start: Int): Boolean {
        val found = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("once", what)) as? JSONObject ?: return false
        fun write(pair: JSONArray, i: Int) {
            out[start + i] = pair.getDouble(0)
            out[start + i + 1] = pair.getDouble(1)
        }
        val body = found.optJSONObject("body")
        if (body == null) {
            for (i in 0 until len step 2) write(found.getJSONObject("mark").getJSONArray("at"), i)
        } else {
            write(body.getJSONArray("middle"), 0)
            val joints = body.getJSONArray("joints")
            for (i in 0 until joints.length()) write(joints.getJSONArray(i), 2 + i * 2)
        }
        return found.getBoolean("moving")
    }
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
