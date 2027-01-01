package app.omniroute.santiago.tracking

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.OwnWire.Op
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.PlatformDetails
import app.omniroute.santiago.map.RailWays
import app.omniroute.santiago.map.VehicleBodies
import app.omniroute.santiago.map.forecast
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * One switch over all of it: which vehicle it is, the times its place makes, the dot in it, "Get off now" and the
 * closer fixes. A build with `-PsantiagoOwnVehicle=false` leaves it out, to look for a fault (docs/own-vehicle.md).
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
    /** Vehicles around are worth telling of. */
    val isLooking: Boolean = true,
    /** Near the stop where they want to get off: steps say something now. */
    val isNearExit: Boolean = false,
    /** The stop at which it stands as far as can be told: not one before which a signal may hold it. */
    val standsAt: Int? = null,
    /** They are in it, and it does not stand where they get off: where they are on their journey is where it is. */
    val isAboard: Boolean = false,
    /** It goes: it leads, and not the ways of a station. */
    val isUnderWay: Boolean = false,
    /** Which vehicle it is, and where, shows only in good fixes: closer ones are worth it. */
    val wantsGps: Boolean = false,
    val gotOff: GotOff? = null,
    /** They got off on foot at a stop before theirs: from which vehicle, and when (s, the engine's clock). */
    val gotOffEarly: Pair<String, Double>? = null,
)

/** Where it is now: how far along the way to the stop [seq], and where in it they sit. */
internal data class OwnShown(
    val id: String,
    val seq: Int,
    val share: Double,
    val speed: Double,
    val dot: LL?,
    val middle: Double,
    val elsewhere: Boolean,
    /** It is suddenly somewhere else than it was. */
    val jumped: Boolean,
    /** They have only just been found in it. */
    val isEntering: Boolean,
)

/** When it is at a stop (s, the engine's clock). */
internal data class OwnTime(val seq: Int, val arr: Double, val dep: Double?)

internal data class OwnTimes(val id: String, val isSeen: Boolean, val times: List<OwnTime>)

internal typealias OwnPlan = OwnWire.Plan

internal fun ownMode(mode: Mode): OwnWire.Mode =
    OwnWire.Mode.entries.firstOrNull { it.wire == mode.name.removePrefix("MODE_").replace("_", "").lowercase() }
        ?: OwnWire.Mode.OTHER

internal fun LL.place() = listOf(lat, lon)

private fun Coord.place() = listOf(lat, lon)

internal fun List<Double>.ll() = LL(this[0], this[1])

internal fun u32(v: Int): Long = Integer.toUnsignedLong(v)

private fun wayOf(w: HopWay) =
    OwnWire.HopWay(
        path = w.path.ifEmpty { null },
        start = if (w.hasSpan()) w.span.start.toDouble() else 0.0,
        end = if (w.hasSpan()) w.span.end.toDouble() else 1.0,
        motion =
            w.motion
                .takeIf { w.hasMotion() }
                ?.let {
                    OwnWire.HopMotion(
                        it.accel.toDouble(),
                        it.brake.toDouble(),
                        it.cruise.toDouble(),
                        it.lenM.toDouble(),
                    )
                },
    )

/** Its times are measured or expected ones, not the timetable's. */
internal fun isLive(info: LiveInfo?, state: LiveState): Boolean =
    when (info?.state?.takeIf { it != LiveState.LIVE_STATE_UNSPECIFIED } ?: state) {
        LiveState.LIVE_STATE_OBSERVED,
        LiveState.LIVE_STATE_PREDICTED -> true
        else -> false
    }

private fun nearOf(v: Vehicle): OwnWire.Near {
    val hop =
        OwnWire.Hop(
            from = v.from.place(),
            to = v.to.place(),
            dep = u32(v.dep).toDouble(),
            arr = u32(v.arr).toDouble(),
            seq = v.nextSeq.toLong(),
            mode = ownMode(v.line.mode),
            name = v.line.name,
            way = wayOf(v.way),
            behind = v.behind.takeIf { v.hasBehind() }?.let(::wayOf),
            onward =
                v.onward
                    .takeIf { v.hasOnward() && it.hasTo() }
                    ?.let {
                        OwnWire.Onward(
                            u32(it.arr).toDouble(),
                            u32(it.dep).toDouble(),
                            it.nextSeq.toLong(),
                            it.to.place(),
                            wayOf(it.way),
                        )
                    },
        )
    return OwnWire.Near(
        hop,
        tripKey(v.tripId, v.serviceDate),
        isLive(if (v.hasLiveInfo()) v.liveInfo else null, v.live),
        VehicleBodies.of(v).length,
        likely = v.forecast(),
    )
}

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
    private val rails: RailWays = RailWays.app,
    private val main: () -> CoroutineScope = ::MainScope,
    private val work: CoroutineContext = Dispatchers.Default,
    /** Where the cabs of trams halt. */
    private val details: (suspend () -> PlatformDetails?)? = null,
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

    /** The number the rules know it by. */
    val tracker = TRACKERS.incrementAndGet().toLong()
    private var fixed = false
    private var offset = offsetMs()
    /** The way of the vehicle as the rules have it now: a drawn [piece] holds until this is another one. */
    var revision = 0L
        private set

    private fun ask(op: Op, fill: (OwnWire.Track) -> OwnWire.Track = { it }): OwnWire.Reply? {
        if (!OwnSwitch.works) return null
        val s =
            runCatching {
                OwnWire.track(
                    fill(OwnWire.Track(tracker = tracker, op = op, device = deviceS(), engine = engineS())),
                )
            }
                .getOrNull() ?: return null
        revision = s.revision
        status =
            OwnStatus(
                id = s.id,
                isGoing = s.isGoing,
                isLooking = s.isLooking,
                isNearExit = s.isNearExit,
                standsAt = s.stands?.toInt(),
                isAboard = s.isAboard,
                isUnderWay = s.isUnderWay,
                wantsGps = s.wantsGps,
                gotOffEarly = s.gotOffEarly?.let { it.id to it.t },
                gotOff = s.gotOff?.let { GotOff(it.id, it.seq.toInt(), it.t, it.at?.ll()) },
            )
        return s
    }

    fun fix(f: Fix) {
        if (!OwnSwitch.works) return
        if (offsetMs() != offset) {
            offset = offsetMs()
            reset()
        }
        if (
            ask(Op.FIX) { event ->
                event.copy(
                    fix =
                        OwnWire.Seen(
                            f.acc,
                            f.ll.place(),
                            f.bearing?.toDouble(),
                            f.speed?.toDouble(),
                            f.speedAccuracy?.toDouble(),
                            f.t / 1000.0,
                        ),
                    shown =
                        onMap?.shown()?.mapNotNull { (id, p) ->
                            if (p.second.isFinite()) OwnWire.Shown(id, p.first.toLong(), p.second) else null
                        },
                    dot = onMap?.dot()?.place(),
                )
            } != null
        )
            fixed = true
    }

    fun know(all: List<Vehicle>) {
        if (!OwnSwitch.works || !fixed) return
        val vehicles = all.filter { it.tripId.isNotEmpty() && it.hasFrom() && it.hasTo() }
        val bounds = vehicles.map { OwnWire.Bounds(it.from.place(), tripKey(it.tripId, it.serviceDate), it.to.place()) }
        val indices = OwnWire.nearby(OwnWire.Nearby(tracker = tracker, vehicles = bounds)) ?: return
        toldAtMs = EngineClock.elapsedMs()
        val near = indices.map { i -> nearOf(vehicles[i]) }
        knowing?.cancel()
        knowing =
            onTracks(near.map { OwnWire.Trip(it.hop, it.id) }) { hops ->
                ask(Op.KNOW) { it.copy(near = near.zip(hops) { v, hop -> v.copy(hop = hop) }) }
            }
    }

    fun follow(next: OwnPlan?) {
        if (next == plan || !OwnSwitch.works) return
        planning?.cancel()
        planning = null
        if (next == null) {
            if (ask(Op.PLAN) { it.copy(plan = null) } != null) plan = null
            return
        }
        plan = next
        planning =
            onTracks(next.hops.map { OwnWire.Trip(it, next.id) }, linked = true) { hops ->
                // (not taken: it is asked again)
                if (ask(Op.PLAN) { it.copy(plan = next.copy(hops = hops)) } == null && plan === next) plan = null
            }
    }

    private val scope by lazy(main)
    private var knowing: Job? = null
    private var planning: Job? = null

    /**
     * The rules measure along the tracks that the map draws the vehicle on, and have a tram halt at its mark there.
     * Those are looked for off the main thread; without them the rules are told at once of the ways as they were sent.
     * [rides]: hops with the vehicle of each.
     */
    private fun onTracks(
        rides: List<OwnWire.Trip>,
        linked: Boolean = false,
        tell: (List<OwnWire.Hop>) -> Unit,
    ): Job? {
        val sent = rides.map { it.hop }
        val marks = details?.takeIf { sent.any { it.mode == OwnWire.Mode.TRAM } }
        if (marks == null && (!rails.isThere || sent.none { it.mode in RAILS })) {
            tell(sent)
            return null
        }
        return scope.launch {
            val hops =
                withContext(work) {
                    val marked = marks?.invoke()?.let { d -> sent.map { it.marked(d) } } ?: sent
                    rails.own(rides.zip(marked) { ride, hop -> ride.copy(hop = hop) }, linked) ?: marked
                }
            tell(hops)
        }
    }

    private fun OwnWire.Hop.marked(details: PlatformDetails): OwnWire.Hop {
        val line = name?.takeIf { mode == OwnWire.Mode.TRAM } ?: return this
        fun mark(at: List<Double>?) = at?.let { details.tramMark(line, it.ll().coord()) }?.place()
        return copy(marks = OwnWire.Marks(from = mark(from), to = mark(to), onward = mark(onward?.to)))
    }

    /**
     * What the phone feels near their stop, and how high it is above where that began (m): the rules count the steps.
     */
    fun motion(felt: List<OwnWire.Felt>, up: Double?) {
        ask(Op.MOTION) { it.copy(felt = felt, up = up?.takeIf(Double::isFinite)) }
    }

    fun look() {
        ask(Op.STATUS)
    }

    fun show(): OwnShown? {
        if (key == null) return null
        val s = ask(Op.SHOW) ?: return null
        return OwnShown(
            s.id ?: return null,
            s.seq?.toInt() ?: return null,
            s.share,
            s.speed,
            s.dot?.ll(),
            s.middle,
            s.elsewhere,
            s.jumped,
            s.isEntering,
        )
    }

    fun piece(at: Double) =
        if (OwnSwitch.works) OwnWire.geometry(OwnWire.Geometry(tracker = tracker, metres = at, piece = true))?.hop
        else null

    fun times(): OwnTimes? {
        if (key == null) return null
        val s = ask(Op.TIMES) ?: return null
        return OwnTimes(s.id ?: return null, s.isSeen, s.times.map { OwnTime(it.seq.toInt(), it.arr, it.dep) })
    }

    fun reset() {
        fixed = false
        knowing?.cancel()
        status = OwnStatus()
        ask(Op.RESET)
    }

    companion object {
        private val TRACKERS = AtomicInteger()
        private val RAILS =
            setOf(
                OwnWire.Mode.RAIL,
                OwnWire.Mode.TRAM,
                OwnWire.Mode.METRO,
                OwnWire.Mode.RACK,
                OwnWire.Mode.FUNICULAR,
            )
    }
}

private fun correction(trip: Trip, times: List<OwnTime>, seen: Boolean): OwnWire.Correction? {
    if (!OwnSwitch.works || times.isEmpty()) return null
    return OwnWire.correct(
        OwnWire.Correct(
            trip.callsList.map(::ownCall),
            seen,
            state = trip.liveInfo.stateValue,
            times = times.map { OwnWire.Time(it.arr, it.dep, it.seq.toLong()) },
        ),
    )
}

/** Whether these times are worth drawing the journey anew for. */
internal fun isNews(trip: Trip, times: List<OwnTime>) = correction(trip, times, false)?.news == true

/** The trip with the times that the place of its vehicle makes. */
internal fun corrected(trip: Trip, own: OwnTimes): Trip {
    val result = correction(trip, own.times, own.isSeen) ?: return trip
    val b = trip.toBuilder().clearPosition()
    for (p in result.patches) {
        val call = trip.getCalls(p.index).toBuilder().setLive(true)
        p.arr?.let { call.setArr(it.toInt()) }
        p.dep?.let { call.setDep(it.toInt()) }
        p.aimedArr?.let { call.setAimedArr(it.toInt()) }
        p.aimedDep?.let { call.setAimedDep(it.toInt()) }
        b.setCalls(p.index, call)
    }
    if (trip.hasLiveInfo()) b.setLiveInfo(trip.liveInfo.toBuilder().setStateValue(result.state))
    return b.build()
}
