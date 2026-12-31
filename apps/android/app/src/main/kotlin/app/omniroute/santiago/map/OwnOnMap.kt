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
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Motion
import org.json.JSONObject

/**
 * The vehicle somebody sits in, on the map: drawn where their phone has it, with the dot where they sit in it
 * (docs/own-vehicle.md). The ways come from the answers the map draws anyway, else from the followed ride. Where none
 * is known it stays where its times have it.
 */
internal class OwnOnMap(
    private val vehicle: OwnVehicle,
    private val fleet: Fleet,
    private val dotNow: () -> Coord?,
) : OwnVehicle.OnMap {
    private var waysOf = ""
    private val ways = HashMap<Int, WayTo>()
    private var lastMotion: VehicleMotion? = null
    private var now: OwnShown? = null

    /** Where they are in the vehicle while the map draws that by their phone; else the dot is where the fixes are. */
    val dot: Coord?
        get() = if (fleet.hasOwn) now?.dot?.takeIf { !vehicle.isElsewhere(it) }?.coord() else null

    fun start() {
        if (!OwnSwitch.isOn) return
        fleet.own = ::placed
        vehicle.onMap = this
    }

    fun stop() {
        fleet.own = null
        if (vehicle.onMap === this) vehicle.onMap = null
    }

    override fun shown(): Map<String, Pair<Int, Double>> = fleet.shownHops()

    override fun dot(): LL? = dotNow()?.ll()

    private fun placed(id: String, motion: VehicleMotion): OwnPlaced? {
        if (id != vehicle.key) return null
        keep(id, motion)
        val on = vehicle.show()?.takeIf { it.id == id } ?: return null
        now = on
        val record = recordTo(on.seq, id, motion) ?: return null
        // (a part of a long way may end before the vehicle)
        val track = ways.getValue(on.seq).track
        if (on.share < track.spanStart - 0.01 || on.share > track.spanEnd + 0.01) return null
        return OwnPlaced(record, on, on.share.coerceIn(0.0, 1.0))
    }

    private fun keep(id: String, motion: VehicleMotion) {
        if (waysOf != id) {
            waysOf = id
            ways.clear()
            lastMotion = null
        }
        if (motion === lastMotion) return
        lastMotion = motion
        for (way in motion.ways()) ways[way.seq] = way
    }

    /** The way to the stop [seq] with those before and after it, as the shared fleet is told of a vehicle. */
    private fun recordTo(seq: Int, id: String, motion: VehicleMotion): JSONObject? {
        for (hop in vehicle.plan?.takeIf { it.id == waysOf }?.hops.orEmpty()) {
            if (hop.seq !in ways) ways[hop.seq] = wayOf(hop) ?: continue
        }
        val here = ways[seq] ?: return null
        val before = ways.keys.filter { it < seq }.maxOrNull()?.let(ways::getValue)?.takeIf { it.track.endsAtStop }
        val after = ways.keys.filter { it > seq }.minOrNull()?.let(ways::getValue)?.takeIf { it.track.startsAtStop }
        val told = motion.record(id)
        // (no mark of a cab: where the phone has it is where it is)
        return JSONObject()
            .put("id", id)
            .put("mode", motion.vehicle.line.modeValue)
            .put("raw", true)
            .put("from", here.from.mapPoint())
            .put("to", here.to.mapPoint())
            .put("seq", here.seq)
            .put("dep", here.dep)
            .put("arr", here.arr)
            .put("motion", here.motion.wire())
            .put("way", here.track.reference())
            .put("behind", before?.track?.reference())
            .put("onward", after?.onward())
            .put("goesOn", after != null)
            .put("make", told.get("make"))
            .put("look", told.get("look"))
    }

    private fun wayOf(h: OwnHop): WayTo? {
        if (h.path.size < 2) return null
        val way = HopWay.newBuilder().setPath(encodeLL(h.path, HOP_PRECISION)).build()
        val track = Track(h.path.map { it.coord() }, way).takeIf { it.valid } ?: return null
        val still = Motion.getDefaultInstance()
        return WayTo(h.seq, h.from.coord(), h.to.coord(), h.dep.toDouble(), h.arr.toDouble(), track, still)
    }
}
