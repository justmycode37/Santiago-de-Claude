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
import org.json.JSONArray
import org.json.JSONObject

/** A vehicle where a phone has it by [shown]: at [share] of the way of [record]. */
internal class OwnPlaced(val record: JSONObject, val shown: OwnShown, val share: Double)

/**
 * Where the phone has the vehicle somebody sits in, on the way that the rules have of it. Where none is known it stays
 * where its times have it. Used on the main thread.
 */
internal class OwnPlace(private val vehicle: OwnVehicle) {
    /**
     * The way it is on with those before and after it, as the shared fleet is told of them. [span]: the part of it that
     * is known. [oldest]: of its handles.
     */
    private class Piece(val seq: Long, val record: JSONObject, val span: ClosedRange<Double>, val oldest: Int)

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
        if (on.share < p.span.start - 0.01 || on.share > p.span.endInclusive + 0.01) return null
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
            ?.takeIf { revision == vehicle.revision && it.seq == on.seq.toLong() && it.oldest >= Track.oldest }
            ?.let {
                return it
            }
        val h = vehicle.piece(on.middle) ?: return null
        return (surveyed(h) ?: sent(h))?.also {
            piece = it
            revision = vehicle.revision
        }
    }

    /** On the tracks that its rules were told of. */
    private fun surveyed(h: OwnWire.Hop): Piece? {
        val record = RailWays.ridden(h) ?: return null
        val ways =
            listOfNotNull(record, record.optJSONObject("onward")).flatMap { r ->
                listOfNotNull(r.optJSONObject("way"), r.optJSONObject("behind"))
            }
        val handles = ways.flatMap { w -> listOf("id", "tail", "lead").filterNot(w::isNull).map(w::getInt) }
        return Piece(h.seq, record.put("raw", false), h.way.start..h.way.end, handles.min())
    }

    /** As the engine sent its ways. */
    private fun sent(h: OwnWire.Hop): Piece? {
        val here = track(h.way) ?: return null
        val behind = h.behind?.let(::track)?.takeIf { it.endsAtStop }
        val to = LL(h.to[0], h.to[1]).coord()
        val onward =
            h.onward?.let { o ->
                val track = track(o.way)?.takeIf { it.startsAtStop } ?: return@let null
                val end = LL(o.to[0], o.to[1]).coord()
                WayTo(o.seq.toInt(), to, end, o.dep, o.arr, track, Motion.getDefaultInstance())
            }
        val marks = listOf(h.marks.from, h.marks.to, h.marks.onward)
        val record =
            JSONObject()
                .put("raw", true)
                .put("from", JSONArray(h.from))
                .put("to", JSONArray(h.to))
                .put("seq", h.seq)
                .put("dep", h.dep)
                .put("arr", h.arr)
                .put("way", here.reference())
                .put("behind", behind?.reference())
                .put("onward", onward?.onward())
                .put("goesOn", onward != null)
                .put("marks", JSONArray(marks.map { it?.let(::JSONArray) ?: JSONObject.NULL }))
        val handles = listOfNotNull(here, behind, onward?.track).map { it.reference().getInt("id") }
        return Piece(h.seq, record, here.spanStart..here.spanEnd, handles.min())
    }

    /** As the shared fleet is told of a vehicle. */
    private fun record(id: String, motion: VehicleMotion, p: Piece): JSONObject {
        val told = motion.record(id)
        return p.record
            .put("id", id)
            .put("mode", motion.vehicle.line.modeValue)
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
