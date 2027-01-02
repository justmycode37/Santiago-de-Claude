package app.omniroute.santiago.tracking

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.OwnWire.Op
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.map.PlatformDetails
import app.omniroute.santiago.map.RailWays
import java.util.Base64
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.VehiclesResponse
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

internal typealias OwnPlan = OwnWire.Plan

internal fun LL.place() = listOf(lat, lon)

internal fun List<Double>.ll() = LL(this[0], this[1])

internal fun u32(v: Int): Long = Integer.toUnsignedLong(v)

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
    /** What a map that is seen says: how far along the way to which stop each vehicle is drawn, and where the dot is. */
    interface OnMap {
        fun shown(): List<OwnWire.Shown>?

        fun dot(): LL?
    }

    var onMap: OnMap? = null
    /** Also read where a map draws. */
    @Volatile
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
    /** The last fix that was told. */
    private var at: LL? = null
    private var offset = offsetMs()
    private fun ask(op: Op, fill: (OwnWire.Track) -> OwnWire.Track = { it }): OwnWire.Reply? {
        if (!OwnSwitch.works) return null
        val s = track(op, fill) ?: return null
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

    private fun track(op: Op, fill: (OwnWire.Track) -> OwnWire.Track = { it }) =
        runCatching {
            OwnWire.track(fill(OwnWire.Track(tracker = tracker, op = op, device = deviceS(), engine = engineS())))
        }
            .getOrNull()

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
                    shown = onMap?.shown(),
                    dot = onMap?.dot()?.place(),
                )
            } != null
        )
            at = f.ll
    }

    /** An answer with the vehicles round them, while no map that is seen asks for any. */
    fun know(answer: VehiclesResponse) {
        if (!OwnSwitch.works || at == null) return
        val sent = Base64.getEncoder().encodeToString(answer.toByteArray())
        val near = runCatching { OwnWire.around(OwnWire.Around(sent, tracker = tracker)) }.getOrNull() ?: return
        toldAtMs = EngineClock.elapsedMs()
        knowing?.cancel()
        knowing =
            onTracks(near.map { OwnWire.Trip(it.hop, it.id) }) { hops ->
                ask(Op.KNOW) { it.copy(near = near.zip(hops) { v, hop -> v.copy(hop = hop) }) }
            }
    }

    /** Round where the map is to tell of its vehicles (`vehicles.near`); NaN: only of the one they are in; null: of none. */
    val looksRound: LL?
        get() = if (status.isLooking) at else LL(Double.NaN, Double.NaN).takeIf { key != null && at != null }

    /** What it told, each on its tracks already. */
    fun know(near: String) {
        if (at == null) return
        toldAtMs = EngineClock.elapsedMs()
        knowing?.cancel()
        ask(Op.KNOW) { it.copy(known = near) }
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
        fun mark(at: List<Double>?) = at?.let { details.tramMark(line, it.ll().coord()) }?.ll()?.place()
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

    /**
     * For the map's `live` channel, before a frame: where their phone has the vehicle they are in. [anew]: the map did not
     * take the last one. On any thread, and nothing else is said of it.
     */
    fun drawn(anew: Boolean): String? =
        if (OwnSwitch.works) track(Op.DRAW) { it.copy(anew = anew) }?.drawn else null

    fun reset() {
        at = null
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
