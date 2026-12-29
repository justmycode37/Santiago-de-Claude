package app.omniroute.santiago.map

import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.OwnHop
import app.omniroute.santiago.tracking.OwnShown
import app.omniroute.santiago.tracking.OwnSwitch
import app.omniroute.santiago.tracking.OwnVehicle
import app.omniroute.santiago.tracking.coord
import app.omniroute.santiago.tracking.encodeLL
import app.omniroute.santiago.tracking.ll
import app.omniroute.santiago.tracking.tripKey
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Motion

/** A vehicle where a phone has it: [share] of the way of [hop], at [speed] m/s. */
internal class OwnPlaced(val hop: FleetHop, val share: Double, val speed: Double)

/**
 * The vehicle somebody sits in, on the map: drawn where their phone has it, with the dot where they sit in it
 * (docs/own-vehicle.md). The ways come from the answers the map draws anyway, else from the followed ride. Where none
 * is known it stays where its times have it.
 */
internal class OwnOnMap(
    private val vehicle: OwnVehicle,
    private val layout: FleetLayout,
    private val dotNow: () -> Coord?,
) : OwnVehicle.OnMap {
    private var waysOf = ""
    private val ways = HashMap<Int, FleetHop>()
    private var lastMotion: VehicleMotion? = null
    private var lastHop: FleetHop? = null
    private var lastSeq = 0
    private var lastWays = 0
    private var waysAt = 0
    private var now: OwnShown? = null

    /** Where they are in the vehicle while the map draws that by their phone; else the dot is where the fixes are. */
    val dot: Coord?
        get() = if (layout.hasOwn) now?.dot?.takeIf { !vehicle.isElsewhere(it) }?.coord() else null

    fun start() {
        if (!OwnSwitch.isOn) return
        layout.own = ::placed
        vehicle.onMap = this
    }

    fun stop() {
        layout.own = null
        if (vehicle.onMap === this) vehicle.onMap = null
    }

    override fun shown(): Map<String, Pair<Int, Double>> = layout.shownHops()

    override fun dot(): LL? = dotNow()?.ll()

    private fun placed(key: VehicleKey, motion: VehicleMotion): OwnPlaced? {
        val id = vehicle.key ?: return null
        if (id != tripKey(key.tripId, key.serviceDate)) return null
        keep(id, motion)
        val on = vehicle.show()?.takeIf { it.id == id } ?: return null
        now = on
        val hop = hopTo(on.seq, motion) ?: return null
        // (a part of a long way may end before the vehicle)
        val track = hop.track ?: return null
        if (on.share < track.spanStart - 0.01 || on.share > track.spanEnd + 0.01) return null
        return OwnPlaced(hop, on.share.coerceIn(0.0, 1.0), on.speed)
    }

    private fun keep(id: String, motion: VehicleMotion) {
        if (waysOf != id) {
            waysOf = id
            ways.clear()
            lastMotion = null
        }
        if (motion === lastMotion) return
        lastMotion = motion
        for (hop in motion.ways()) ways[hop.nextSeq] = hop
        waysAt++
    }

    private fun known(seq: Int?): FleetHop? = ways[seq ?: return null]

    /** The way to the stop [seq] with those before and after it, as the layout draws a hop. Made once for each. */
    private fun hopTo(seq: Int, motion: VehicleMotion): FleetHop? {
        val plan = vehicle.plan?.takeIf { it.id == waysOf }
        plan?.hops?.forEach { h ->
            if (h.seq in ways) return@forEach
            ways[h.seq] = hopOf(h, motion) ?: return@forEach
            waysAt++
        }
        if (lastSeq == seq && lastWays == waysAt) lastHop?.let { if (it.owner === motion) return it }
        val here = known(seq) ?: return null
        val before = known(ways.keys.filter { it < seq }.maxOrNull())?.track?.takeIf { it.endsAtStop }
        val after = known(ways.keys.filter { it > seq }.minOrNull())?.track?.takeIf { it.startsAtStop }
        lastSeq = seq
        lastWays = waysAt
        // (no mark of a cab: where the phone has it is where it is)
        return hop(motion, here, here.track, before ?: here.behind, after ?: here.ahead).also { lastHop = it }
    }

    private fun hopOf(h: OwnHop, motion: VehicleMotion): FleetHop? {
        if (h.path.size < 2) return null
        val way = HopWay.newBuilder().setPath(encodeLL(h.path, HOP_PRECISION)).build()
        val track = Track(h.path.map { it.coord() }, way).takeIf { it.valid } ?: return null
        return FleetHop(
            owner = motion,
            hasHop = true,
            standing = false,
            from = h.from.coord(),
            to = h.to.coord(),
            nextSeq = h.seq,
            dep = h.dep.toDouble(),
            arr = h.arr.toDouble(),
            hasFrac = false,
            frac = 0.0,
            t = null,
            track = track,
            motionModel = Motion.getDefaultInstance(),
            behind = null,
            ahead = null,
            fromMark = null,
            toMark = null,
            point = h.from.coord(),
            hasPoint = false,
            goesOn = false,
            onwardPhase = false,
        )
    }

    private fun hop(motion: VehicleMotion, h: FleetHop, track: Track?, behind: Track?, ahead: Track?) =
        FleetHop(
            owner = motion,
            hasHop = true,
            standing = false,
            from = h.from,
            to = h.to,
            nextSeq = h.nextSeq,
            dep = h.dep,
            arr = h.arr,
            hasFrac = false,
            frac = 0.0,
            t = null,
            track = track,
            motionModel = h.motionModel,
            behind = behind,
            ahead = ahead,
            fromMark = null,
            toMark = null,
            point = h.from,
            hasPoint = false,
            goesOn = ahead != null,
            onwardPhase = false,
        )
}
