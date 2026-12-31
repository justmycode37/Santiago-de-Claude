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
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Motion
import kante.v1.Span
import kante.v1.Vehicle
import org.json.JSONArray
import org.json.JSONObject

/** A vehicle where a phone has it by [shown]: at [share] of the way of [record]. */
internal class OwnPlaced(val record: JSONObject, val shown: OwnShown, val share: Double)

/**
 * Where the phone has the vehicle somebody sits in, on the way that the rules have of it. Where none is known it stays
 * where its times have it. Used on the main thread.
 */
internal class OwnPlace(private val vehicle: OwnVehicle) {
    /** The way it is on with those before and after it: decoded once. */
    private class Piece(val hop: OwnWire.Hop, val here: Track, val behind: Track?, val onward: WayTo?)

    private var piece: Piece? = null
    private var revision = -1L

    /** What the last [of] went by. */
    var now: OwnShown? = null
        private set

    /** null: it is not the one they sit in, or goes by its times. */
    fun of(id: String, motion: VehicleMotion): OwnPlaced? {
        if (id != vehicle.key) return null
        val on = vehicle.show()?.takeIf { it.id == id } ?: return null
        now = on
        val p = pieceTo(on) ?: return null
        // (a part of a long way may end before the vehicle)
        if (on.share < p.here.spanStart - 0.01 || on.share > p.here.spanEnd + 0.01) return null
        return OwnPlaced(record(id, motion, p), on, on.share.coerceIn(0.0, 1.0))
    }

    private fun track(w: OwnWire.HopWay): Track? {
        val path = w.path ?: return null
        val span = Span.newBuilder().setStart(w.start.toFloat()).setEnd(w.end.toFloat())
        val way = HopWay.newBuilder().setPath(path).setSpan(span).build()
        return Track(decodePath(path, HOP_PRECISION), way).takeIf { it.valid }
    }

    /** Rust owns the current segment and neighbours. Only the decoded paths are cached. */
    private fun pieceTo(on: OwnShown): Piece? {
        piece
            ?.takeIf { revision == vehicle.revision && it.hop.seq == on.seq.toLong() }
            ?.let {
                return it
            }
        val h = vehicle.piece(on.middle) ?: return null
        val here = track(h.way) ?: return null
        val to = LL(h.to[0], h.to[1]).coord()
        val onward =
            h.onward?.let { o ->
                val track = track(o.way)?.takeIf { it.startsAtStop } ?: return@let null
                val end = LL(o.to[0], o.to[1]).coord()
                WayTo(o.seq.toInt(), to, end, o.dep, o.arr, track, Motion.getDefaultInstance())
            }
        return Piece(h, here, h.behind?.let(::track)?.takeIf { it.endsAtStop }, onward).also {
            piece = it
            revision = vehicle.revision
        }
    }

    /** As the shared fleet is told of a vehicle. */
    private fun record(id: String, motion: VehicleMotion, p: Piece): JSONObject {
        val told = motion.record(id)
        // (no mark of a cab: where the phone has it is where it is)
        return JSONObject()
            .put("id", id)
            .put("mode", motion.vehicle.line.modeValue)
            .put("raw", true)
            .put("from", JSONArray(p.hop.from))
            .put("to", JSONArray(p.hop.to))
            .put("seq", p.hop.seq)
            .put("dep", p.hop.dep)
            .put("arr", p.hop.arr)
            .put("motion", Motion.getDefaultInstance().wire())
            .put("way", p.here.reference())
            .put("behind", p.behind?.reference())
            .put("onward", p.onward?.onward())
            .put("goesOn", p.onward != null)
            .put("make", told.get("make"))
            .put("look", told.get("look"))
    }
}

/**
 * The vehicle somebody sits in, on the map: drawn where their phone has it, with the dot where they sit in it
 * (docs/own-vehicle.md).
 */
internal class OwnOnMap(
    private val vehicle: OwnVehicle,
    private val fleet: Fleet,
    private val dotNow: () -> Coord?,
) : OwnVehicle.OnMap {
    private val place = OwnPlace(vehicle)

    /** Where they are in the vehicle while the map draws that by their phone; else the dot is where the fixes are. */
    val dot: Coord?
        get() = if (fleet.hasOwn) place.now?.inVehicle else null

    fun start() {
        if (!OwnSwitch.isOn) return
        fleet.own = place::of
        vehicle.onMap = this
    }

    fun stop() {
        fleet.own = null
        if (vehicle.onMap === this) vehicle.onMap = null
    }

    override fun shown(): Map<String, Pair<Int, Double>> = fleet.shownHops()

    override fun dot(): LL? = dotNow()?.ll()
}

/** Where they sit in it; null: a fresh fix has them somewhere else. */
private val OwnShown.inVehicle: Coord?
    get() = takeUnless { it.elsewhere }?.dot?.coord()

/**
 * The same for the 3D terrain. That draws on a thread of its own, and only the vehicles' bodies: what it needs of this
 * one is worked out on the main thread, frame by frame.
 */
internal class OwnInTerrain(private val vehicle: OwnVehicle) {
    /** [body]: as `VehicleMotion.sample` writes it. */
    class Frame(val key: VehicleKey, val body: DoubleArray, val moving: Boolean, val dot: Coord?)

    private val place = OwnPlace(vehicle)
    private var motion: VehicleMotion? = null

    /** null: none of [vehicles] is theirs, or it goes by its times. */
    fun frame(vehicles: List<Vehicle>, engineTime: Int?): Frame? {
        val id = vehicle.key ?: return null
        val mine =
            motion?.vehicle?.takeIf { v -> vehicles.any { it === v } && v.key.id == id }
                ?: vehicles.firstOrNull { it.key.id == id }
                ?: return null
        val m = motion?.takeIf { it.vehicle === mine } ?: VehicleMotion(mine, engineTime).also { motion = it }
        val at = place.of(id, m) ?: return null
        val body = DoubleArray(m.len)
        m.sampleAt(at, body, 0)
        return Frame(mine.key, body, at.shown.speed > 0.05, place.now?.inVehicle)
    }
}
