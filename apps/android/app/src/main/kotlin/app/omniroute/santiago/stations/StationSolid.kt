package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * The companion for the 3D view (`stations3d/<key>.solid.js`): the station as one building at true heights — floor
 * slabs with the wells cut out, walls, rooms, shop pins, stairs, escalators and lifts. Every `z` is metres above level
 * 0 (not a level number).
 */
data class StationSolid(
    val key: String,
    val name: String,
    val levels: List<Station3D.Level>,
    val slabs: List<Slab>,
    val walls: List<Wall>,
    val rooms: List<Room>,
    val pins: List<Pin>,
    val connectors: List<Connector>,
    val tracks: List<Track>,
    val labels: List<Label>,
    val shell: List<Shell>,
    val attribution: List<String>,
    /** Platform-to-track-bed distance in metres, by level (where it is not the usual 1.1 m). */
    val trackBedDepths: Map<Double, Double> = emptyMap(),
    /** The cadastral survey's layer, where the canton publishes it (first person). */
    val av: Av? = null,
) {
    /** rings[0] is the outline, the others are holes (wells, pillars). */
    data class Slab(val level: Double, val z: Double, val rings: List<List<XY>>)

    /** "wall": an indoor wall; "edge": the kerb at the edge of a floor; "rail": the railing round a well. */
    data class Wall(val level: Double, val z: Double, val line: List<XY>, val kind: String)

    data class Room(
        val level: Double,
        val z: Double,
        val ring: List<XY>,
        val name: String,
        val kind: String,
        val height: Double,
    )

    data class Pin(val level: Double, val z: Double, val x: Double, val y: Double, val name: String, val kind: String)

    /** A point with its height in metres. */
    data class P3(val x: Double, val y: Double, val z: Double)

    /** Stairs, escalators and ramps (`pts`), lifts (`xy`, `zs`: the floors' heights). */
    data class Connector(
        val kind: String,
        val pts: List<P3>,
        val width: Double,
        val dir: String?,
        val levels: List<Double>,
        val steep: Boolean,
        val steps: Int?,
        val xy: XY?,
        val zs: List<Double>,
    )

    /** `z`: the height of the track bed. */
    data class Track(val z: Double, val line: List<XY>, val kind: String?)

    /** "platform", "place", "sector", "entrance", "room". */
    data class Label(val kind: String, val text: String, val x: Double, val y: Double, val z: Double, val ref: String?)

    data class Shell(
        val kind: String,
        val ring: List<XY>,
        val base: Double,
        val top: Double,
        val name: String,
        val holes: List<List<XY>> = emptyList(),
    )

    /**
     * The cadastral survey (Amtliche Vermessung, tools/station3d_av.py): walls it measured below ground, the floor
     * between such a wall and a floor's edge, pillars (`top`: metres over level 0, up to the canopy over it) and the
     * canopies over the platforms (`top`: metres over level 0).
     */
    data class Av(
        val walls: List<AvLine>,
        val fills: List<AvRing>,
        val pillars: List<AvRing>,
        val canopies: List<AvRing>,
    )

    data class AvLine(val level: Double, val line: List<XY>)

    data class AvRing(val level: Double, val ring: List<XY>, val top: Double? = null)

    /** The extent of the floors (or tracks/labels when a layout has no slabs): minX, minY, maxX, maxY, minZ, maxZ. */
    val bounds: DoubleArray by lazy {
        var x0 = Double.POSITIVE_INFINITY
        var y0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY
        var y1 = Double.NEGATIVE_INFINITY
        var z0 = Double.POSITIVE_INFINITY
        var z1 = Double.NEGATIVE_INFINITY
        for (s in slabs) {
            for (p in s.rings.firstOrNull().orEmpty()) {
                x0 = min(x0, p.x)
                x1 = max(x1, p.x)
                y0 = min(y0, p.y)
                y1 = max(y1, p.y)
            }
            z0 = min(z0, s.z)
            z1 = max(z1, s.z)
        }
        if (!x0.isFinite()) {
            for (t in tracks) {
                for (p in t.line) {
                    x0 = min(x0, p.x)
                    x1 = max(x1, p.x)
                    y0 = min(y0, p.y)
                    y1 = max(y1, p.y)
                }
                if (t.line.isNotEmpty()) {
                    z0 = min(z0, t.z)
                    z1 = max(z1, t.z)
                }
            }
            for (l in labels) {
                x0 = min(x0, l.x)
                x1 = max(x1, l.x)
                y0 = min(y0, l.y)
                y1 = max(y1, l.y)
                z0 = min(z0, l.z)
                z1 = max(z1, l.z)
            }
        }
        if (!x0.isFinite()) doubleArrayOf(-100.0, -100.0, 100.0, 100.0, 0.0, 0.0)
        else doubleArrayOf(x0, y0, x1, y1, z0, z1)
    }

    fun nearestLevel(z: Double): Double = Station3D.normZero(levels.minByOrNull { abs(it.z - z) }?.id ?: 0.0)

    companion object {
        fun parse(v: Any?): StationSolid {
            val m = v.obj() ?: throw StationScript.Failure("not an object")
            val key = m.str("key") ?: throw StationScript.Failure("no key")
            fun objs(k: String) = m[k].list().mapNotNull { it.obj() }
            fun nz(d: Double) = Station3D.normZero(d)
            return StationSolid(
                key = key,
                name = m.str("name") ?: key,
                levels = Station3D.parseLevels(m["levels"]),
                slabs =
                    objs("slabs").map {
                        Slab(nz(it.num("level") ?: 0.0), it.num("z") ?: 0.0, it["rings"].list().map { r -> r.xys() })
                    },
                walls =
                    objs("walls").map {
                        Wall(nz(it.num("level") ?: 0.0), it.num("z") ?: 0.0, it["line"].xys(), it.str("kind") ?: "wall")
                    },
                rooms =
                    objs("rooms").map {
                        Room(
                            nz(it.num("level") ?: 0.0),
                            it.num("z") ?: 0.0,
                            it["ring"].xys(),
                            it.str("name") ?: "",
                            it.str("kind") ?: "room",
                            it.num("height") ?: 2.6,
                        )
                    },
                pins =
                    objs("pins").map {
                        Pin(
                            nz(it.num("level") ?: 0.0),
                            it.num("z") ?: 0.0,
                            it.num("x") ?: 0.0,
                            it.num("y") ?: 0.0,
                            it.str("name") ?: "",
                            it.str("kind") ?: "shop",
                        )
                    },
                connectors =
                    objs("connectors").map { c ->
                        Connector(
                            kind = c.str("kind") ?: "",
                            pts =
                                c["pts"].list().mapNotNull { p ->
                                    p.doubles().takeIf { it.size >= 3 }?.let { P3(it[0], it[1], it[2]) }
                                },
                            width = c.num("width") ?: 1.5,
                            dir = c.str("dir"),
                            levels = c["levels"].doubles().map(::nz),
                            steep = c.bool("steep") ?: false,
                            steps = c.int("steps"),
                            xy = c["xy"].xy(),
                            zs = c["zs"].doubles(),
                        )
                    },
                tracks = objs("tracks").map { Track(it.num("z") ?: 0.0, it["line"].xys(), it.str("kind")) },
                labels =
                    objs("labels").map {
                        Label(
                            it.str("kind") ?: "place",
                            it.loose("text") ?: "",
                            it.num("x") ?: 0.0,
                            it.num("y") ?: 0.0,
                            it.num("z") ?: 0.0,
                            it.loose("ref"),
                        )
                    },
                shell =
                    objs("shell").map {
                        Shell(
                            it.str("kind") ?: "building",
                            it["ring"].xys(),
                            it.num("base") ?: 0.0,
                            it.num("top") ?: 10.0,
                            it.str("name") ?: "",
                            it["holes"].list().map { h -> h.xys() }.filter { h -> h.size >= 3 },
                        )
                    },
                attribution = m["attribution"].list().mapNotNull { it as? String },
                trackBedDepths =
                    m["trackBedDepths"]
                        .obj()
                        .orEmpty()
                        .mapNotNull { (k, v) ->
                            val l = k.toDoubleOrNull()
                            val d = (v as? Double)?.takeIf { it.isFinite() }
                            if (l != null && d != null) nz(l) to d else null
                        }
                        .toMap(),
                av =
                    m["av"].obj()?.let { a ->
                        fun rings(k: String) =
                            a[k]
                                .list()
                                .mapNotNull { it.obj() }
                                .map { AvRing(nz(it.num("level") ?: 0.0), it["ring"].xys(), it.num("top")) }
                        Av(
                            walls =
                                a["walls"]
                                    .list()
                                    .mapNotNull { it.obj() }
                                    .map { AvLine(nz(it.num("level") ?: 0.0), it["line"].xys()) },
                            fills = rings("fills"),
                            pillars = rings("pillars"),
                            canopies = rings("canopies"),
                        )
                    },
            )
        }
    }
}

/**
 * The play-through of a route: a walker goes the way with a clock made of the router's seconds per step (so a lift
 * ride, which has no metres, takes its time too).
 */
class StationTimeline(val route: StationRouter.Route) {
    /** Seconds (real walking time) at which each step starts; the last entry is the total. */
    val starts: List<Double>

    init {
        var acc = 0.0
        val s = ArrayList<Double>()
        for (st in route.steps) {
            s.add(acc)
            if (st.kind != StationRouter.StepKind.ARRIVE)
                acc += max(st.seconds, if (st.kind == StationRouter.StepKind.ELEVATOR) 20 else 1).toDouble()
        }
        s.add(acc)
        starts = s
    }

    val total: Double
        get() = starts.last()

    /** The step under way at time t. */
    fun stepAt(t: Double): Int {
        for (i in route.steps.indices.reversed()) if (
            route.steps[i].kind != StationRouter.StepKind.ARRIVE && t >= starts[i]
        )
            return i
        return 0
    }

    fun timeOfStep(i: Int): Double = starts[i.coerceIn(0, starts.size - 1)]

    /** Where the walker is at time t (clamped to the route). */
    fun positionAt(t: Double): XYL {
        if (route.points.isEmpty()) return XYL(0.0, 0.0, 0.0)
        if (t >= total) return route.points.last()
        val i = stepAt(max(0.0, t))
        val st = route.steps[i]
        val dur = starts[i + 1] - starts[i]
        val f = if (dur > 0) ((t - starts[i]) / dur).coerceIn(0.0, 1.0) else 1.0
        return pointInStep(st, f)
    }

    /**
     * A point a fraction of the way through a step: by metres where it has some, else by the change of level (a lift).
     */
    fun pointInStep(st: StationRouter.Step, f: Double): XYL {
        val pts = route.points
        val D = route.dists
        val a = min(st.from, pts.size - 1)
        val b = min(st.to, pts.size - 1)
        if (b <= a) return pts[a]
        val d0 = D[a]
        val d1 = D[b]
        if (d1 - d0 > 0.05) return route.pointAt(d0 + f * (d1 - d0))
        val w = ArrayList<Double>().apply { add(0.0) }
        for (k in (a + 1)..b) w.add(
            w.last() + abs(pts[k].level - pts[k - 1].level) + hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y),
        )
        val total = w.last()
        if (total <= 0) return pts[b]
        val target = f * total
        var k = 1
        while (k < w.size - 1 && w[k] < target) k++
        val p = pts[a + k - 1]
        val q = pts[a + k]
        val seg = w[k] - w[k - 1]
        val u = if (seg > 0) (target - w[k - 1]) / seg else 1.0
        return XYL(p.x + u * (q.x - p.x), p.y + u * (q.y - p.y), p.level + u * (q.level - p.level))
    }
}
