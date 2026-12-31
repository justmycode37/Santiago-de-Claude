package app.omniroute.santiago.tracking

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.VehicleBodies
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

/**
 * One switch over all of it: which vehicle it is, the times its place makes, the dot in it, "Get off now" and the
 * closer fixes. Off, but for a build with `-PsantiagoOwnVehicle=true` (docs/own-vehicle.md).
 */
internal object OwnSwitch {
    @Volatile var isOn = BuildConfig.OWN_VEHICLE

    /** On, and the rules are there to be asked. */
    val works: Boolean
        get() = isOn && Rules.isThere
}

/** Where the traveller got off, and from what. [t]: seconds on the engine's clock. */
internal data class GotOff(val id: String, val seq: Int, val t: Double, val at: LL?)

/** What the rules know of the vehicle the traveller sits in (docs/own-vehicle.md). */
internal data class OwnStatus(
    /** `tripId|serviceDate`; null until it is clear. */
    val id: String? = null,
    /** They go in some vehicle. */
    val isGoing: Boolean = false,
    /** They are in it, until it stands where they get off, and it goes. */
    val isAboard: Boolean = false,
    val isUnderWay: Boolean = false,
    /** Vehicles around are worth telling of. */
    val isLooking: Boolean = true,
    /** Near the stop where they want to get off: steps say something now. */
    val isNearExit: Boolean = false,
    /** The stop at which it stands as far as can be told: not one before which a signal may hold it. */
    val standsAt: Int? = null,
    val gotOff: GotOff? = null,
    /** They have left it on foot at a stop before theirs. */
    val gotOffEarly: Early? = null,
) {
    data class Early(val id: String, val t: Double)
}

/** Where it is now: how far along the way to the stop [seq], and where in it they sit. */
internal data class OwnShown(
    val id: String,
    val seq: Int,
    val share: Double,
    val speed: Double,
    val dot: LL?,
)

/** When it is at a stop (s, the engine's clock). */
internal data class OwnTime(val seq: Int, val arr: Double, val dep: Double?)

internal data class OwnTimes(val id: String, val isSeen: Boolean, val times: List<OwnTime>)

/** One way between two stops of the followed ride. */
internal data class OwnHop(
    val from: LL,
    val to: LL,
    val dep: Long,
    val arr: Long,
    val seq: Int,
    val path: List<LL>,
    val onRequest: Boolean = false,
)

/** The ride of the followed journey that they are in, or get into next. */
internal data class OwnPlan(
    val id: String,
    val hops: List<OwnHop>,
    val mode: Mode,
    val length: Double,
    val isLive: Boolean,
    /** The train that goes on as this one with them on board. */
    val follows: String?,
    /** It was seen at one of its stops of late. */
    val isSure: Boolean,
    val from: Int,
    val to: Int,
)

private fun modeWord(mode: Mode): String =
    when (mode) {
        Mode.MODE_RAIL -> "rail"
        Mode.MODE_TRAM -> "tram"
        Mode.MODE_BUS -> "bus"
        Mode.MODE_METRO -> "metro"
        Mode.MODE_BOAT -> "boat"
        Mode.MODE_FUNICULAR -> "funicular"
        Mode.MODE_CABLEWAY -> "cableway"
        Mode.MODE_RACK -> "rack"
        Mode.MODE_LIFT -> "lift"
        Mode.MODE_ON_DEMAND -> "ondemand"
        else -> "other"
    }

/** Google's polyline, latitude first: the other way round than [app.omniroute.santiago.kante.decodePath]. */
internal fun encodeLL(points: List<LL>, precision: Int): String {
    var scale = 1.0
    repeat(precision) { scale *= 10 }
    val out = StringBuilder(points.size * 6)
    fun put(delta: Long) {
        var v = (delta shl 1) xor (delta shr 63)
        while (v >= 0x20) {
            out.append((((v and 0x1f) or 0x20) + 63).toInt().toChar())
            v = v ushr 5
        }
        out.append((v + 63).toInt().toChar())
    }
    var lat = 0L
    var lon = 0L
    for (p in points) {
        val a = (p.lat * scale).roundToLong()
        val b = (p.lon * scale).roundToLong()
        put(a - lat)
        put(b - lon)
        lat = a
        lon = b
    }
    return out.toString()
}

private fun place(p: LL) = JSONArray().put(p.lat).put(p.lon)

private fun place(c: Coord) = JSONArray().put(c.lat).put(c.lon)

private fun u32(v: Int): Long = Integer.toUnsignedLong(v)

private fun wayOf(w: HopWay): JSONObject =
    JSONObject().apply {
        if (w.path.isNotEmpty()) put("path", w.path)
        if (w.hasSpan()) put("start", w.span.start.toDouble()).put("end", w.span.end.toDouble())
        if (w.hasMotion())
            put(
                "motion",
                JSONObject()
                    .put("accel", w.motion.accel.toDouble())
                    .put("brake", w.motion.brake.toDouble())
                    .put("cruise", w.motion.cruise.toDouble())
                    .put("lenM", w.motion.lenM.toDouble()),
            )
    }

internal fun lengthOf(line: Line): Double = VehicleBodies.forLine(line).length

/** Its times are measured or expected ones, not the timetable's. */
internal fun isLive(info: LiveInfo?, state: LiveState): Boolean =
    when (info?.state?.takeIf { it != LiveState.LIVE_STATE_UNSPECIFIED } ?: state) {
        LiveState.LIVE_STATE_OBSERVED,
        LiveState.LIVE_STATE_PREDICTED -> true
        else -> false
    }

private fun nearOf(v: Vehicle): JSONObject {
    val hop =
        JSONObject()
            .put("from", place(v.from))
            .put("to", place(v.to))
            .put("dep", u32(v.dep))
            .put("arr", u32(v.arr))
            .put("seq", v.nextSeq)
            .put("mode", modeWord(v.line.mode))
    if (v.hasWay()) hop.put("way", wayOf(v.way))
    if (v.hasBehind()) hop.put("behind", wayOf(v.behind))
    if (v.hasOnward() && v.onward.hasTo()) {
        val o = v.onward
        val onward =
            JSONObject().put("seq", o.nextSeq).put("to", place(o.to)).put("dep", u32(o.dep)).put("arr", u32(o.arr))
        if (o.hasWay()) onward.put("way", wayOf(o.way))
        hop.put("onward", onward)
    }
    return JSONObject()
        .put("id", tripKey(v.tripId, v.serviceDate))
        .put("hop", hop)
        .put("length", lengthOf(v.line))
        .put("isLive", isLive(if (v.hasLiveInfo()) v.liveInfo else null, v.live))
}

private fun planJson(p: OwnPlan): JSONObject {
    val hops = JSONArray()
    for (h in p.hops) {
        val hop =
            JSONObject()
                .put("from", place(h.from))
                .put("to", place(h.to))
                .put("dep", h.dep)
                .put("arr", h.arr)
                .put("seq", h.seq)
                .put("mode", modeWord(p.mode))
                .put("onRequest", h.onRequest)
        if (h.path.size > 1) hop.put("way", JSONObject().put("path", encodeLL(h.path, HOP_PRECISION)))
        hops.put(hop)
    }
    return JSONObject()
        .put("id", p.id)
        .put("hops", hops)
        .put("length", p.length)
        .put("isLive", p.isLive)
        .put("isSure", p.isSure)
        .put("from", p.from)
        .put("to", p.to)
        .apply { p.follows?.let { put("follows", it) } }
}

private fun JSONObject.ll(name: String): LL? = optJSONArray(name)?.let { LL(it.getDouble(0), it.getDouble(1)) }

private fun JSONObject.text(name: String): String? = if (isNull(name)) null else getString(name)

/**
 * One traveller's vehicle, by the rules written once for all apps (engine/rust/crates/rules/src/own.rs): fed with the
 * fixes and with the vehicles the app has anyway. Where the engine's library is missing it knows nothing, and
 * everything is as it is without it. What it is asked says where somebody is, so nothing of it is logged. Used on the
 * main thread.
 */
internal class OwnVehicle(
    private val engineS: () -> Double = { EngineClock.nowMs() / 1000.0 },
    private val deviceS: () -> Double = { System.currentTimeMillis() / 1000.0 },
    private val offsetMs: () -> Long = { EngineClock.offsetMs.value },
) {
    /** How the map draws the vehicles: how far along the way to which stop each one is, and where it has the dot. */
    interface OnMap {
        fun shown(): Map<String, Pair<Int, Double>>

        fun dot(): LL?
    }

    var onMap: OnMap? = null
    var status = OwnStatus()
        private set

    val key: String?
        get() = status.id

    var plan: OwnPlan? = null
        private set

    /** When vehicles were last told of (elapsed ms). */
    var toldAtMs = 0L
        private set

    private val tracker = TRACKERS.incrementAndGet()
    private var here: Fix? = null
    private var offset = offsetMs()

    private fun ask(what: String, more: JSONObject = JSONObject()): Any? =
        if (!OwnSwitch.works) null
        else
            runCatching {
                more.put("engine", engineS()).put("device", deviceS())
                Rules.ask(RuleName.OWN, JSONObject().put("tracker", tracker).put("ask", what).put("with", more))
            }
                .getOrNull()

    private fun take(answer: Any?) {
        val s = answer as? JSONObject ?: return
        val off = s.optJSONObject("gotOff")
        status =
            OwnStatus(
                id = s.text("id"),
                isGoing = s.optBoolean("isGoing"),
                isAboard = s.optBoolean("isAboard"),
                isUnderWay = s.optBoolean("isUnderWay"),
                isLooking = s.optBoolean("isLooking", true),
                isNearExit = s.optBoolean("isNearExit"),
                standsAt = s.optJSONObject("stands")?.getInt("seq"),
                gotOff = off?.let { GotOff(it.getString("id"), it.getInt("seq"), it.getDouble("t"), it.ll("at")) },
                gotOffEarly =
                    s.optJSONObject("gotOffEarly")?.let { OwnStatus.Early(it.getString("id"), it.getDouble("t")) },
            )
    }

    /** A fix as the phone gave it, on the phone's clock. */
    fun fix(f: Fix) {
        if (!OwnSwitch.isOn) return
        if (offsetMs() != offset) {
            offset = offsetMs()
            reset()
        }
        here = f
        val fix = JSONObject().put("at", place(f.ll)).put("accuracy", f.acc).put("t", f.t / 1000.0)
        f.speed?.let { fix.put("speed", it.toDouble()) }
        f.bearing?.let { fix.put("course", it.toDouble()) }
        val shown = JSONObject()
        onMap?.shown()?.forEach { (key, at) ->
            if (at.second.isFinite()) shown.put(key, JSONArray().put(at.first).put(at.second))
        }
        val more = JSONObject().put("fix", fix).put("shown", shown)
        onMap?.dot()?.let { more.put("dot", place(it)) }
        take(ask("fix", more))
    }

    /** The vehicles of an answer: only those near are told of, and only their own once it is clear which that is. */
    fun know(all: List<Vehicle>) {
        if (!OwnSwitch.isOn) return
        val at = here ?: return
        val looks = status.isLooking
        val near = JSONArray()
        for (v in all) {
            if (v.tripId.isEmpty() || !v.hasFrom() || !v.hasTo()) continue
            if (tripKey(v.tripId, v.serviceDate) != key) {
                if (!looks) continue
                val a = v.from.ll()
                val b = v.to.ll()
                val reach = NEAR_KM + at.acc / 1000 + Geo.distKm(a, b)
                if (min(Geo.distKm(at.ll, a), Geo.distKm(at.ll, b)) >= reach) continue
            }
            near.put(nearOf(v))
        }
        toldAtMs = EngineClock.elapsedMs()
        if (near.length() > 0 || looks) take(ask("know", JSONObject().put("near", near)))
    }

    /** Told again only where it is another one, or has other times. */
    fun follow(next: OwnPlan?) {
        if (next == plan || !OwnSwitch.works) return
        plan = next
        take(ask("plan", JSONObject().put("plan", next?.let(::planJson) ?: JSONObject.NULL)))
    }

    /** Steps counted so far, and how many metres up from where the counting began. */
    fun step(n: Int, up: Double?, atS: Double) {
        val more = JSONObject().put("n", n).put("t", atS)
        up?.takeIf { it.isFinite() }?.let { more.put("up", it) }
        take(ask("step", more))
    }

    fun look() = take(ask("status"))

    /** A fresh fix has them clearly elsewhere than [p]: where they are goes before where the vehicle has them. */
    fun isElsewhere(p: LL): Boolean {
        val f = here?.takeIf { deviceS() - it.t / 1000.0 < FRESH_S } ?: return false
        return Geo.distKm(f.ll, p) * 1000 > max(ELSEWHERE_M, 3 * f.acc)
    }

    /** Null: they are in none. */
    fun show(): OwnShown? {
        if (key == null) return null
        val s = ask("show") as? JSONObject ?: return null
        return OwnShown(s.getString("id"), s.getInt("seq"), s.getDouble("share"), s.getDouble("speed"), s.ll("dot"))
    }

    fun times(): OwnTimes? {
        if (key == null) return null
        val s = ask("times") as? JSONObject ?: return null
        val all = s.getJSONArray("times")
        return OwnTimes(
            s.getString("id"),
            s.getBoolean("isSeen"),
            List(all.length()) { k ->
                val x = all.getJSONObject(k)
                OwnTime(x.getInt("seq"), x.getDouble("arr"), if (x.isNull("dep")) null else x.getDouble("dep"))
            },
        )
    }

    /** The clock was set to another time: only the plan stays. */
    fun reset() {
        here = null
        status = OwnStatus()
        take(ask("reset"))
    }

    companion object {
        private val TRACKERS = AtomicInteger()

        /** So far from the last fix a vehicle is told of (km): near is who drives past, too. */
        private const val NEAR_KM = 6.0
        private const val FRESH_S = 15.0
        private const val ELSEWHERE_M = 150.0
    }
}

/** Whether any of them is other than the trip has it, by more than what is worth working out all anew for (s). */
internal fun isNews(trip: kante.v1.Trip, times: List<OwnTime>, leastS: Double = 15.0): Boolean {
    val by = trip.callsList.associateBy { it.seq }
    return times.any { x ->
        val c = by[x.seq]
        c != null && !c.skipped && c.hasArr() && abs(u32(c.arr) - x.arr) >= leastS
    }
}

/**
 * The trip with the times that the place of the vehicle makes. What the engine expected stays where these say nothing
 * of a stop. Where the engine had it on the way goes: it went by the times before.
 */
internal fun corrected(trip: kante.v1.Trip, own: OwnTimes): kante.v1.Trip {
    if (own.times.isEmpty()) return trip
    val by = own.times.associateBy { it.seq }
    val b = trip.toBuilder().clearPosition()
    trip.callsList.forEachIndexed { k, c ->
        val x = by[c.seq] ?: return@forEachIndexed
        if (c.skipped) return@forEachIndexed
        val call = c.toBuilder().setLive(true)
        if (c.hasArr()) {
            if (!c.hasAimedArr()) call.setAimedArr(c.arr)
            call.setArr(x.arr.toLong().toInt())
        }
        if (c.hasDep() && x.dep != null) {
            if (!c.hasAimedDep()) call.setAimedDep(c.dep)
            call.setDep(x.dep.toLong().toInt())
        }
        b.setCalls(k, call)
    }
    if (trip.hasLiveInfo()) {
        val had = trip.liveInfo
        val state =
            when {
                own.isSeen -> LiveState.LIVE_STATE_OBSERVED
                isLive(had, LiveState.LIVE_STATE_UNSPECIFIED) -> had.state
                else -> LiveState.LIVE_STATE_PREDICTED
            }
        b.setLiveInfo(had.toBuilder().setState(state))
    }
    return b.build()
}
