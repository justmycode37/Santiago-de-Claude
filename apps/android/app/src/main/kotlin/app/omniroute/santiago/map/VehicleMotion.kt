package app.omniroute.santiago.map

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
import app.omniroute.santiago.storage.metres
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Mode
import kante.v1.Motion
import kante.v1.Onward
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.max
import org.json.JSONArray
import org.json.JSONObject

private fun Motion.profile() =
    if (lenM > 0f && lenM.isFinite() && accel.isFinite() && brake.isFinite() && cruise.isFinite())
        JSONArray().put(accel.toDouble()).put(brake.toDouble()).put(cruise.toDouble()).put(lenM.toDouble())
    else JSONObject.NULL

private fun sampleSchedule(time: JSONArray) =
    Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("sample", time)) as? JSONArray

internal fun wayShare(m: Motion, duration: Double, fraction: Double): Double {
    val f = if (fraction.isFinite()) fraction.coerceIn(0.0, 1.0) else 0.0
    val time =
        JSONArray().put(0).put(0).put(duration).put(JSONArray().put(0).put(f)).put(m.profile()).put(JSONObject.NULL)
    return sampleSchedule(time)?.getDouble(1) ?: f
}

internal const val METRES_PER_DEG = 111195.0

private fun Coord.mapPoint() = JSONArray().put(lat).put(lon)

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
    val length
        get() = checkNotNull(measured)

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

    val endPoint
        get() = points.last()

    fun reference(): JSONObject {
        if (id < oldest) register()
        return JSONObject().put("id", id).put("start", spanStart).put("end", spanEnd)
    }
}

internal class FleetHop(
    val owner: VehicleMotion,
    val hasHop: Boolean,
    val standing: Boolean,
    val from: Coord,
    val to: Coord,
    val nextSeq: Int,
    val dep: Double,
    val arr: Double,
    val hasFrac: Boolean,
    val frac: Double,
    val t: Double?,
    val track: Track?,
    val motionModel: Motion,
    val behind: Track?,
    val ahead: Track?,
    val fromMark: Coord?,
    val toMark: Coord?,
    val point: Coord,
    val hasPoint: Boolean,
    val goesOn: Boolean,
    val onwardPhase: Boolean,
) {
    val wayPath: String
        get() = track?.way?.path.orEmpty()

    val wayLenM: Double = run {
        val mLen = motionModel.lenM.toDouble()
        when {
            mLen > 0.0 && mLen.isFinite() -> mLen
            track != null -> track.length / max(1e-6, track.spanEnd - track.spanStart)
            hasHop && from != to -> max(1.0, metres(from, to))
            else -> 0.0
        }
    }

    private var cachedKeptSource: Track? = null
    private var cachedKeptHop: FleetHop? = null

    // Compact sequence forms of Hop and Schedule in vehicle_map.rs.
    // Track references are resolved by the local geometry cache.
    val descriptor: JSONArray by
        lazy(LazyThreadSafetyMode.NONE) {
            JSONArray()
                .put(JSONArray().put(from.lat).put(from.lon))
                .put(JSONArray().put(to.lat).put(to.lon))
                .put(nextSeq)
                .put(wayLenM)
                .put(arr - dep)
        }
    private val anchor =
        if (hasFrac && t != null && t.isFinite() && frac.isFinite()) JSONArray().put(t).put(frac) else JSONObject.NULL
    private val profile = motionModel.profile()

    fun schedule(now: Double): JSONArray =
        JSONArray().put(now).put(dep).put(arr).put(anchor).put(profile).put(JSONObject.NULL)

    /**
     * Keep an earlier answer's way geometry while adopting this answer's times, motion and onward hop
     * (apps/web/src/live.ts keepWay).
     */
    fun withKeptTrack(kept: Track): FleetHop {
        if (kept === track) return this
        if (cachedKeptSource === kept) return requireNotNull(cachedKeptHop)
        return FleetHop(
                owner = owner,
                hasHop = hasHop,
                standing = standing,
                from = from,
                to = to,
                nextSeq = nextSeq,
                dep = dep,
                arr = arr,
                hasFrac = hasFrac,
                frac = frac,
                t = t,
                track = kept,
                motionModel = motionModel,
                behind = behind,
                ahead = ahead,
                fromMark = fromMark,
                toMark = toMark,
                point = point,
                hasPoint = hasPoint,
                goesOn = goesOn,
                onwardPhase = onwardPhase,
            )
            .also {
                cachedKeptSource = kept
                cachedKeptHop = it
            }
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

internal fun JSONObject.writeBody(out: DoubleArray, start: Int) {
    fun write(pair: JSONArray, i: Int) {
        out[i] = pair.getDouble(0)
        out[i + 1] = pair.getDouble(1)
    }
    write(getJSONArray("middle"), start)
    val joints = getJSONArray("joints")
    for (i in 0 until joints.length()) write(joints.getJSONArray(i), start + 2 + i * 2)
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

/** Precompute the three neighbouring hops once per stream update. Frame samples allocate no coordinates. */
internal class VehicleMotion(
    val vehicle: Vehicle,
    private val engineTime: Int?,
    val selected: Boolean = false,
    internal val sourceTrip: Trip? = null,
    val receivedAt: Long? = null,
    details: PlatformDetails? = null,
) {
    val body = VehicleBodies.forLine(vehicle.line)
    val len = 2 * (body.cars + 2)
    val label = lineLabel(vehicle.line)
    val colors = lineColors(vehicle.line, vehicle.headsign)
    val estimate = sourceTrip != null
    private val previous: Track?
    private val current: Track?
    private val next: Track?
    private val atStop = vehicle.from == vehicle.to
    private val hasEndpoints = vehicle.from.usable() && vehicle.to.usable()
    internal val road = vehicle.line.mode == Mode.MODE_BUS || vehicle.line.mode == Mode.MODE_ON_DEMAND
    internal val rail = vehicle.line.mode.onRails()
    private val originBar = details?.cabMark(vehicle.line, vehicle.from)
    private val targetBar = details?.cabMark(vehicle.line, vehicle.to)
    private val onwardBar = details?.cabMark(vehicle.line, vehicle.onward.to)

    init {
        val trip = sourceTrip?.takeIf { it.path.isNotBlank() }?.let { TripTracks(it, vehicle) }
        previous = track(vehicle.behind, full = trip?.behind)?.takeIf { it.endsAtStop }
        current = track(vehicle.way, vehicle.from, vehicle.to, trip?.current)
        next = if (vehicle.hasOnward()) track(vehicle.onward.way, vehicle.to, vehicle.onward.to, trip?.onward) else null
    }

    private val hasPoint = vehicle.hasPoint() && vehicle.point.usable()
    private val initial = if (hasPoint) vehicle.point else vehicle.from
    private val fallbackBearing = Math.toRadians(vehicle.heading.toDouble().takeIf { it.isFinite() } ?: 0.0)
    private val departure = vehicle.dep.toUInt().toDouble()
    private val arrival = vehicle.arr.toUInt().toDouble()
    private val span = arrival - departure
    private val answer =
        engineTime?.takeIf { it != 0 }?.toUInt()?.toDouble()
            ?: (departure + max(span, 0.0) * (vehicle.frac.takeIf { it.isFinite() } ?: 0f))
    internal val answerTime: Double
        get() = answer

    private val here = approach(vehicle.to, details)
    private val there = if (next == null) null else approach(vehicle.onward.to, details)
    // With neither a direction nor a way the line badge can still be shown at the reported point.
    val hasDirection =
        current != null || previous != null || next != null || (vehicle.hasHeading() && vehicle.heading.isFinite())

    private val initialHop: FleetHop
    private val dwellHop: FleetHop?
    private val onwardHop: FleetHop?

    init {
        val leaving = next?.takeIf { it.startsAtStop }
        initialHop =
            FleetHop(
                owner = this,
                hasHop = hasEndpoints,
                standing = !hasEndpoints || atStop,
                from = vehicle.from,
                to = vehicle.to,
                nextSeq = vehicle.nextSeq,
                dep = departure,
                arr = arrival,
                hasFrac = true,
                frac = vehicle.frac.toDouble(),
                t = answer,
                track = if (!atStop) current else null,
                motionModel = if (!atStop && current != null) current.way.motion else Motion.getDefaultInstance(),
                behind = if (atStop || current?.startsAtStop == true) previous else null,
                ahead = if (atStop || current?.endsAtStop == true) leaving else null,
                fromMark = originBar,
                toMark = targetBar,
                point = initial,
                hasPoint = hasPoint,
                goesOn = false,
                onwardPhase = false,
            )
        if (hasEndpoints && vehicle.hasOnward() && next != null) {
            val stop = if (atStop) vehicle.from else vehicle.to
            val onwardDep = vehicle.onward.dep.toUInt().toDouble()
            val onwardArr = vehicle.onward.arr.toUInt().toDouble()
            val onwardSeq =
                when {
                    vehicle.onward.nextSeq > vehicle.nextSeq -> vehicle.onward.nextSeq
                    vehicle.onward.nextSeq != 0 -> vehicle.onward.nextSeq
                    else -> vehicle.nextSeq + 1
                }
            dwellHop =
                if (atStop) {
                    FleetHop(
                        owner = this,
                        hasHop = true,
                        standing = true,
                        from = stop,
                        to = stop,
                        nextSeq = vehicle.nextSeq,
                        dep = onwardDep,
                        arr = arrival,
                        hasFrac = false,
                        frac = 0.0,
                        t = null,
                        track = null,
                        motionModel = Motion.getDefaultInstance(),
                        behind = previous,
                        ahead = leaving,
                        fromMark = targetBar,
                        toMark = targetBar,
                        point = initial,
                        hasPoint = hasPoint,
                        goesOn = false,
                        onwardPhase = false,
                    )
                } else {
                    val arrivedEnd = current?.takeIf { it.endsAtStop }
                    FleetHop(
                        owner = this,
                        hasHop = true,
                        standing = true,
                        from = stop,
                        to = stop,
                        nextSeq = vehicle.nextSeq,
                        dep = onwardDep,
                        arr = arrival,
                        hasFrac = false,
                        frac = 0.0,
                        t = null,
                        track = null,
                        motionModel = Motion.getDefaultInstance(),
                        behind = arrivedEnd ?: previous,
                        ahead = leaving,
                        fromMark = targetBar,
                        toMark = targetBar,
                        point = arrivedEnd?.endPoint ?: stop,
                        hasPoint = false,
                        goesOn = false,
                        onwardPhase = false,
                    )
                }
            val onwardTo = vehicle.onward.to
            onwardHop =
                FleetHop(
                    owner = this,
                    hasHop = stop.usable() && onwardTo.usable(),
                    standing = stop == onwardTo,
                    from = stop,
                    to = onwardTo,
                    nextSeq = onwardSeq,
                    dep = onwardDep,
                    arr = onwardArr,
                    hasFrac = false,
                    frac = 0.0,
                    t = null,
                    track = if (stop == onwardTo) null else next,
                    motionModel = next.way.motion,
                    behind =
                        if (next.startsAtStop)
                            (if (atStop) previous else (current?.takeIf { it.endsAtStop } ?: previous))
                        else null,
                    ahead = null,
                    fromMark = targetBar,
                    toMark = onwardBar,
                    point = stop,
                    hasPoint = false,
                    goesOn = true,
                    onwardPhase = true,
                )
        } else {
            dwellHop = null
            onwardHop = null
        }
    }

    /** The ways this answer knows, as far as they lead to a stop. */
    internal fun ways(): List<FleetHop> = listOfNotNull(initialHop, onwardHop).filter { it.hasHop && it.track != null }

    private fun approach(point: Coord, details: PlatformDetails?): PlatformApproach? {
        if (!selected || vehicle.line.mode != Mode.MODE_RAIL || !point.usable()) return null
        return details?.signsAt(point)?.let { PlatformApproach(point, it) }
    }

    fun approachAt(seconds: Double): PlatformApproach? = approachFor(hopAt(answer + seconds))

    internal fun approachFor(hop: FleetHop): PlatformApproach? = if (hop.onwardPhase) there else here

    fun phase(tNow: Double): JSONObject =
        JSONObject().put("standing", atStop).put("now", tNow).put("arr", arrival).put("onward", onwardHop?.dep)

    fun resolve(phase: Int): FleetHop =
        when (phase) {
            2 -> checkNotNull(onwardHop)
            1 -> checkNotNull(dwellHop)
            else -> initialHop
        }

    internal fun hopAt(tNow: Double): FleetHop {
        val query = JSONObject().put("phase", JSONArray().put(phase(tNow)))
        return resolve((Rules.ask(RuleName.VEHICLE_MAP, query) as JSONArray).getInt(0))
    }

    internal fun plan(hop: FleetHop, share: Double, prevTrack: Track?, make: Body = body): JSONObject =
        JSONObject()
            .put("mode", vehicle.line.modeValue)
            .put("from", hop.from.mapPoint())
            .put("to", hop.to.mapPoint())
            .put("point", hop.point.mapPoint())
            .put("reported", hop.hasPoint)
            .put("raw", true)
            .put("bearing", fallbackBearing)
            .put("way", hop.track?.reference())
            .put("behind", (prevTrack?.takeIf { it.endsAtStop } ?: hop.behind)?.reference())
            .put("ahead", hop.ahead?.reference())
            .put("goesOn", hop.goesOn)
            .put("startMark", hop.fromMark?.mapPoint())
            .put("endMark", hop.toMark?.mapPoint())
            .put("f", share)
            .put("len", make.length)
            .put("wayLen", hop.wayLenM)
            .put("parts", make.parts)
            .put("gap", make.gap)

    internal fun sampleBody(
        hop: FleetHop,
        share: Double,
        prevTrack: Track?,
        backM: Double,
        out: DoubleArray,
        start: Int,
        aside: Double = 0.0,
    ) {
        val row = JSONObject().put("plan", plan(hop, share, prevTrack)).put("back", backM).put("aside", aside)
        val query = JSONObject().put("bodies", JSONArray().put(row))
        val answer = Rules.ask(RuleName.VEHICLE_MAP, query) as JSONArray
        answer.getJSONObject(0).writeBody(out, start)
    }

    /**
     * A board trip and the live fleet have independent answer times. Account for time in transit on the engine's clock,
     * falling back to time since receipt when an answer is unstamped.
     */
    fun elapsedAt(engineNow: Double, ageMs: Long): Double =
        if (engineTime != null && engineTime != 0 && engineNow.isFinite()) (engineNow - answer).coerceAtLeast(0.0)
        else ageMs.coerceAtLeast(0L) / 1000.0

    /** Single preview, using the same active hop and body as the fleet. */
    fun sample(seconds: Double, out: DoubleArray, start: Int): Boolean {
        val now = answer + seconds
        val hop = hopAt(now)
        val sample = if (hop.standing) null else sampleSchedule(hop.schedule(now))
        sampleBody(hop, sample?.getDouble(1) ?: hop.frac, null, 0.0, out, start)
        return sample != null && hop.arr > hop.dep && sample.getDouble(0) < 1.0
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
