package app.omniroute.santiago.indoor

import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.list
import app.omniroute.santiago.stations.loose
import app.omniroute.santiago.stations.num
import app.omniroute.santiago.stations.obj
import app.omniroute.santiago.stations.str
import app.omniroute.santiago.stations.xy
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * The station model as the indoor filter needs it (port of `INDOORLOC.Model`, apps/web/src/indoorloc.ts): the walking
 * graph with each node's floor and height, stairs / escalators / lifts / ramps between floors, a spatial index of the
 * edges, and the landmarks a sign can name. Closed edges are left out for [day].
 *
 * Heights come only from the model's `levels[].z` (piecewise linear, as `Station3D.height`); nothing here guesses a
 * height or depth the model does not give. The web model's per-level height uncertainty (`sh`) is not in the Android
 * model, so every level gets the web default of ±0.5 m.
 */
class IndoorModel private constructor(val raw: Station3D.Model, day: String, props: List<Prop>) {
    /** A floor: OSM level id, metres above level 0 (from the model), ± metres, name. */
    data class Level(val id: Double, val h: Double, val sh: Double, val name: String)

    enum class LandmarkKind {
        PLATFORM,
        SECTOR,
        EXIT,
        PASSAGE,
        SHOP,
        AMENITY,
        PROP,
    }

    /** platform: the stop's ref; sector: "7:BC" (platform:letters); else the name. */
    data class Landmark(
        val li: Int,
        val x: Double,
        val y: Double,
        val kind: LandmarkKind,
        val text: String,
        val extra: String = "",
        val node: Int? = null,
        val group: String? = null,
    )

    /** A `props` entry of the model script (sector signs, clocks, ticket machines, meeting points). */
    data class Prop(
        val kind: String,
        val xy: XY,
        val level: Double,
        val ref: String = "",
        val name: String = "",
        val mount: String = "",
    )

    /** A place on an edge [e], [s] metres from its a end, [d] metres from the point it was found near. */
    data class Hit(val e: Int, val s: Double, val d: Double)

    /** A point on an edge. t: 0..1 from a to b; li: the floor of the nearer end. */
    data class EdgePoint(val x: Double, val y: Double, val z: Double, val level: Double, val li: Int, val t: Double)

    val key: String = raw.key
    val levels: List<Level> =
        raw.levels
            .sortedBy { it.id }
            .map { Level(it.id, it.z, 0.5, it.name) }
            .ifEmpty { listOf(Level(0.0, 0.0, 0.5, "")) }

    val n: Int = raw.graph.nodes.size
    val x = DoubleArray(n)
    val y = DoubleArray(n)
    val lv = DoubleArray(n)
    val li = IntArray(n)
    val z = DoubleArray(n)

    val ne: Int
    val ea: IntArray
    val eb: IntArray
    val ek: IntArray
    val ef: IntArray
    val elen: DoubleArray
    val ebear: DoubleArray
    /** Per node, the edges you can leave it by: (edge, +1 a → b | −1 b → a). */
    val out: Array<MutableList<IntArray>>
    val cell = 10.0
    private val grid = HashMap<Long, MutableList<Int>>()
    val landmarks: List<Landmark>
    /** The graph's bounding box (minX, minY, maxX, maxY). */
    val bbox: DoubleArray

    init {
        for (i in 0 until n) {
            val p = raw.graph.nodes[i]
            x[i] = p.x
            y[i] = p.y
            lv[i] = p.level
            z[i] = zOf(p.level)
            li[i] = floorOf(p.level)
        }
        val edges =
            raw.graph.edges.filter { e ->
                e.a in 0 until n && e.b in 0 until n && e.closed?.active(day) != true
            }
        ne = edges.size
        ea = IntArray(ne)
        eb = IntArray(ne)
        ek = IntArray(ne)
        ef = IntArray(ne)
        elen = DoubleArray(ne)
        ebear = DoubleArray(ne)
        out = Array(n) { mutableListOf<IntArray>() }
        edges.forEachIndexed { e, E ->
            val a = E.a
            val c = E.b
            val k = KIND_ID[E.kind] ?: WALK
            ea[e] = a
            eb[e] = c
            ek[e] = k
            var f = if (E.outdoor) F_OUTDOOR else F_INDOOR
            if (E.oneway) f = f or F_ONEWAY
            if (k == STAIRS || k == ESCALATOR || E.wheelchair == false) f = f or F_NOT_STEPFREE
            ef[e] = f
            val dx = x[c] - x[a]
            val dy = y[c] - y[a]
            val horiz = E.len ?: hypot(dx, dy)
            val vert = if (k == STAIRS || k == RAMP) z[c] - z[a] else 0.0
            elen[e] = max(0.05, if (k == ELEVATOR) 0.05 else hypot(horiz, vert))
            ebear[e] = (Math.toDegrees(atan2(dx, dy)) + 360.0) % 360.0
            out[a].add(intArrayOf(e, 1))
            if (f and F_ONEWAY == 0) out[c].add(intArrayOf(e, -1))
        }
        for (e in 0 until ne) {
            val a = ea[e]
            val c = eb[e]
            val lis = if (li[a] == li[c]) intArrayOf(li[a]) else intArrayOf(li[a], li[c])
            val x0 = min(x[a], x[c])
            val x1 = max(x[a], x[c])
            val y0 = min(y[a], y[c])
            val y1 = max(y[a], y[c])
            for (l in lis) for (gx in cellOf(x0)..cellOf(x1)) for (gy in cellOf(y0)..cellOf(y1)) {
                grid.getOrPut(gridKey(l, gx, gy)) { mutableListOf() }.add(e)
            }
        }
        bbox = if (n == 0) doubleArrayOf(0.0, 0.0, 0.0, 0.0) else doubleArrayOf(x.min(), y.min(), x.max(), y.max())
        landmarks = landmarksOf(day, props)
    }

    private fun cellOf(v: Double) = floor(v / cell).toInt()

    private fun gridKey(l: Int, gx: Int, gy: Int): Long =
        (l.toLong() and 0xFF shl 48) or ((gx.toLong() and 0xFFFFFF) shl 24) or (gy.toLong() and 0xFFFFFF)

    /**
     * Height (m above level 0) of a level number, through the model's own level heights (as the renderer:
     * `Station3D.height`).
     */
    fun zOf(level: Double): Double = Station3D.height(level, raw.levels)

    /** The floor (index into [levels]) a level number belongs to: the nearest whole level. */
    fun floorOf(level: Double): Int {
        var best = 0
        for (i in 1 until levels.size) if (abs(levels[i].id - level) < abs(levels[best].id - level)) best = i
        return best
    }

    fun levelIndex(id: Double): Int? = levels.indexOfFirst { it.id == id }.takeIf { it >= 0 }

    fun fromLatLng(lat: Double, lng: Double): XY = raw.toLocal(lat, lng)

    fun toLatLng(px: Double, py: Double): Pair<Double, Double> = raw.toLatLng(XY(px, py))

    /** Metres a local point lies outside the graph's bounding box (0 inside). */
    fun outside(px: Double, py: Double): Double =
        hypot(max(max(bbox[0] - px, 0.0), px - bbox[2]), max(max(bbox[1] - py, 0.0), py - bbox[3]))

    fun at(e: Int, s: Double): EdgePoint {
        val a = ea[e]
        val c = eb[e]
        val t = min(1.0, max(0.0, s / elen[e]))
        return EdgePoint(
            x[a] + (x[c] - x[a]) * t,
            y[a] + (y[c] - y[a]) * t,
            z[a] + (z[c] - z[a]) * t,
            lv[a] + (lv[c] - lv[a]) * t,
            if (t < 0.5) li[a] else li[c],
            t,
        )
    }

    /** The closest point on edge e to (px, py): distance and metres from its a end. */
    fun project(e: Int, px: Double, py: Double): Pair<Double, Double> {
        val a = ea[e]
        val c = eb[e]
        val ax = x[a]
        val ay = y[a]
        val dx = x[c] - ax
        val dy = y[c] - ay
        val l2 = dx * dx + dy * dy
        val t = if (l2 > 0) min(1.0, max(0.0, ((px - ax) * dx + (py - ay) * dy) / l2)) else 0.0
        return Pair(hypot(ax + dx * t - px, ay + dy * t - py), t * elen[e])
    }

    /** Edges within r metres of (px, py) on floor [floor] (null: every floor), nearest first. */
    fun nearEdges(px: Double, py: Double, floor: Int?, r: Double): List<Hit> {
        val res = ArrayList<Hit>()
        val seen = HashSet<Int>()
        val lis = if (floor == null) levels.indices.toList() else listOf(floor)
        for (l in lis) for (gx in cellOf(px - r)..cellOf(px + r)) for (gy in cellOf(py - r)..cellOf(py + r)) {
            val list = grid[gridKey(l, gx, gy)] ?: continue
            for (e in list) {
                if (!seen.add(e)) continue
                val (d, s) = project(e, px, py)
                if (d <= r) res.add(Hit(e, s, d))
            }
        }
        res.sortBy { it.d }
        return res
    }

    fun nearestOnLevel(px: Double, py: Double, floor: Int?, r: Double = 60.0): Hit? {
        for (rr in doubleArrayOf(5.0, 15.0, r)) {
            val l =
                nearEdges(px, py, floor, rr).filter { floor == null || li[ea[it.e]] == floor || li[eb[it.e]] == floor }
            if (l.isNotEmpty()) return l[0]
        }
        return null
    }

    // What a sign can name, each on its floor (as landmarksOf in indoorloc.ts)
    private fun landmarksOf(day: String, props: List<Prop>): List<Landmark> {
        val res = ArrayList<Landmark>()
        val m = raw
        val stopLevel = HashMap<String, Double>()
        for (s in m.stops) {
            if (s.closed?.active(day) == true || s.ref.isEmpty()) continue
            res.add(Landmark(floorOf(s.level), s.xy.x, s.xy.y, LandmarkKind.PLATFORM, s.ref, s.mode, s.node))
            stopLevel[s.ref] = s.level
        }
        val signs = props.filter { it.kind == "sector-sign" }
        for (p in signs) res.add(
            Landmark(
                floorOf(p.level),
                p.xy.x,
                p.xy.y,
                LandmarkKind.SECTOR,
                "${p.ref}:${p.name.filter { it.isLetter() && it.code < 128 }}",
                p.mount,
            ),
        )
        if (signs.isEmpty())
            for (s in m.sectors) {
                val xy = s.xy ?: continue
                res.add(
                    Landmark(
                        floorOf(stopLevel[s.ref] ?: 0.0),
                        xy.x,
                        xy.y,
                        LandmarkKind.SECTOR,
                        "${s.ref}:${s.name}",
                        "centre",
                    ),
                )
            }
        for (e in m.entrances) if (e.name.isNotEmpty() && e.closed?.active(day) != true)
            res.add(Landmark(floorOf(e.level), e.xy.x, e.xy.y, LandmarkKind.EXIT, e.name))
        m.areas.forEachIndexed { ai, a ->
            if (
                a.name.isEmpty() ||
                    a.kind == Station3D.AreaKind.PLATFORM ||
                    a.closed?.active(day) == true ||
                    a.ring.isEmpty()
            )
                return@forEachIndexed
            val c = centre(a.ring)
            val kind = if (a.kind == Station3D.AreaKind.ROOM) LandmarkKind.SHOP else LandmarkKind.PASSAGE
            val group = "area:$ai"
            val l = floorOf(a.level)
            res.add(Landmark(l, c.x, c.y, kind, a.name, a.kind.name.lowercase(), group = group))
            if (kind != LandmarkKind.PASSAGE) return@forEachIndexed
            // a long underpass or a big hall: its name can be read anywhere along it (corners a third of the way in, ≥
            // 25 m apart)
            val pts = mutableListOf(c)
            for (v in a.ring) {
                val q = XY(v.x + (c.x - v.x) / 3, v.y + (c.y - v.y) / 3)
                if (pts.all { hypot(it.x - q.x, it.y - q.y) >= 25 }) pts.add(q)
                if (pts.size >= 12) break
            }
            for (q in pts.drop(1)) res.add(Landmark(l, q.x, q.y, kind, a.name, a.kind.name.lowercase(), group = group))
        }
        for (p in m.pois) if (p.name.isNotEmpty())
            res.add(Landmark(floorOf(p.level), p.xy.x, p.xy.y, LandmarkKind.AMENITY, p.name, p.kind))
        for (p in props) if (p.kind == "clock" || p.kind == "ticket-machine" || p.kind == "meeting-point")
            res.add(Landmark(floorOf(p.level), p.xy.x, p.xy.y, LandmarkKind.PROP, p.name, p.kind))
        return res
    }

    companion object {
        const val WALK = 0
        const val STAIRS = 1
        const val ESCALATOR = 2
        const val ELEVATOR = 3
        const val RAMP = 4
        private val KIND_ID =
            mapOf("walk" to WALK, "stairs" to STAIRS, "escalator" to ESCALATOR, "elevator" to ELEVATOR, "ramp" to RAMP)
        const val F_INDOOR = 1
        const val F_ONEWAY = 2
        const val F_NOT_STEPFREE = 4
        const val F_OUTDOOR = 8

        /**
         * The model for the filter; [props] from [propsOf] (sector signs: their mounted positions, else sector centres
         * are used).
         */
        fun of(model: Station3D.Model, day: String, props: List<Prop> = emptyList()): IndoorModel =
            IndoorModel(model, day, props)

        /** The `props` of a parsed model script (`StationScript.parse`), which `Station3D.Model` does not keep. */
        fun propsOf(v: Any?): List<Prop> =
            v.obj()
                ?.get("props")
                .list()
                .mapNotNull { it.obj() }
                .mapNotNull { p ->
                    val xy = p["xy"].xy() ?: return@mapNotNull null
                    Prop(
                        p.str("kind") ?: "",
                        xy,
                        p.num("level") ?: 0.0,
                        p.loose("ref") ?: "",
                        p.loose("name") ?: "",
                        p.str("mount") ?: "",
                    )
                }

        internal fun centre(ring: List<XY>): XY {
            var a = 0.0
            var cx = 0.0
            var cy = 0.0
            var j = ring.size - 1
            for (i in ring.indices) {
                val f = ring[j].x * ring[i].y - ring[i].x * ring[j].y
                a += f
                cx += (ring[j].x + ring[i].x) * f
                cy += (ring[j].y + ring[i].y) * f
                j = i
            }
            return if (a != 0.0) XY(cx / (3 * a), cy / (3 * a)) else ring[0]
        }
    }
}
