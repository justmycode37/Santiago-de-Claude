package app.omniroute.santiago.map

import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.OwnShown
import app.omniroute.santiago.tracking.OwnSwitch
import app.omniroute.santiago.tracking.OwnVehicle
import app.omniroute.santiago.tracking.coord
import app.omniroute.santiago.tracking.ll
import app.omniroute.santiago.tracking.tripKey
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Motion
import kante.v1.Span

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
    private var lastHop: FleetHop? = null
    private var revision = -1L
    private var now: OwnShown? = null

    /** Where they are in the vehicle while the map draws that by their phone; else the dot is where the fixes are. */
    val dot: Coord?
        get() = if (layout.hasOwn) now?.takeUnless { it.elsewhere }?.dot?.coord() else null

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
        val on = vehicle.show()?.takeIf { it.id == id } ?: return null
        now = on
        val hop = hopTo(on, motion) ?: return null
        // (a part of a long way may end before the vehicle)
        val track = hop.track ?: return null
        if (on.share < track.spanStart - 0.01 || on.share > track.spanEnd + 0.01) return null
        return OwnPlaced(hop, on.share.coerceIn(0.0, 1.0), on.speed)
    }

    private fun track(w: OwnWire.HopWay): Track? {
        val path = w.path ?: return null
        val way =
            HopWay.newBuilder()
                .setPath(path)
                .setSpan(Span.newBuilder().setStart(w.start.toFloat()).setEnd(w.end.toFloat()))
                .build()
        return Track(decodePath(path, HOP_PRECISION), way).takeIf { it.valid }
    }

    /** Rust owns the current segment and neighbours. Only the decoded drawing is cached. */
    private fun hopTo(on: OwnShown, motion: VehicleMotion): FleetHop? {
        lastHop
            ?.takeIf { revision == vehicle.revision && it.owner === motion && it.nextSeq == on.seq }
            ?.let {
                return it
            }
        val h = vehicle.piece(on.middle) ?: return null
        val here = track(h.way) ?: return null
        val ahead = h.onward?.way?.let(::track)?.takeIf { it.startsAtStop }
        val behind = h.behind?.let(::track)?.takeIf { it.endsAtStop }
        val from = LL(h.from[0], h.from[1]).coord()
        return FleetHop(
                owner = motion,
                hasHop = true,
                standing = false,
                from = from,
                to = LL(h.to[0], h.to[1]).coord(),
                nextSeq = h.seq.toInt(),
                dep = h.dep,
                arr = h.arr,
                hasFrac = false,
                frac = 0.0,
                t = null,
                track = here,
                motionModel = Motion.getDefaultInstance(),
                behind = behind,
                ahead = ahead,
                fromMark = null,
                toMark = null,
                point = from,
                hasPoint = false,
                goesOn = ahead != null,
                onwardPhase = false,
            )
            .also {
                lastHop = it
                revision = vehicle.revision
            }
    }
}
