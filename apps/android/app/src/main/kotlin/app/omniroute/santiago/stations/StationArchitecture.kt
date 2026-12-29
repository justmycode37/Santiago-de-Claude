package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** An opening cut out of a floor or a ceiling: the segment a→b (a point for a lift) widened by r. */
internal class Capsule(val ax: Double, val ay: Double, val bx: Double, val by: Double, val r: Double)

/**
 * Segments in a grid of square cells (as the web's `SegmentGrid` in geom2d.ts): each segment is visited once per query,
 * with its tag. Not re-entrant (a visit that queries the same grid again spoils the outer query's once-each).
 */
internal class SegGrid(private val cell: Double) {
    private var s = DoubleArray(64)
    private var tg = IntArray(16)
    private var seen = IntArray(16)
    private var stamp = 0
    var size = 0
        private set

    private class Cell {
        var a = IntArray(4)
        var n = 0
    }

    private val cells = HashMap<Long, Cell>()

    // spread so that nearby cells do not share a hash (a Long's own hash is gx xor gy)
    private fun key(gx: Int, gy: Int) = gx.toLong() * 1_000_003L + gy

    fun add(ax: Double, ay: Double, bx: Double, by: Double, tag: Int = -1): Int {
        val i = size
        if (4 * (i + 1) > s.size) s = s.copyOf(s.size * 2)
        if (i + 1 > tg.size) {
            tg = tg.copyOf(tg.size * 2)
            seen = seen.copyOf(seen.size * 2)
        }
        s[4 * i] = ax
        s[4 * i + 1] = ay
        s[4 * i + 2] = bx
        s[4 * i + 3] = by
        tg[i] = tag
        size++
        val gx0 = floor(min(ax, bx) / cell).toInt()
        val gx1 = floor(max(ax, bx) / cell).toInt()
        val gy0 = floor(min(ay, by) / cell).toInt()
        val gy1 = floor(max(ay, by) / cell).toInt()
        if ((gx1 - gx0 + 1).toLong() * (gy1 - gy0 + 1) > 40_000) return i // a broken coordinate: not indexed
        for (gx in gx0..gx1) for (gy in gy0..gy1) {
            val c = cells.getOrPut(key(gx, gy)) { Cell() }
            if (c.n == c.a.size) c.a = c.a.copyOf(c.n * 2)
            c.a[c.n++] = i
        }
        return i
    }

    fun addLine(line: List<XY>, tag: Int = -1) {
        for (k in 1 until line.size) add(line[k - 1].x, line[k - 1].y, line[k].x, line[k].y, tag)
    }

    /** Visits each segment in a cell of the box once; a visit returning true stops it (and this returns true). */
    fun inBox(x0: Double, y0: Double, x1: Double, y1: Double, visit: (Int) -> Boolean): Boolean {
        if (size == 0) return false
        val st = ++stamp
        val gx0 = floor(x0 / cell).toInt()
        val gx1 = floor(x1 / cell).toInt()
        val gy0 = floor(y0 / cell).toInt()
        val gy1 = floor(y1 / cell).toInt()
        for (gx in gx0..gx1) for (gy in gy0..gy1) {
            val c = cells[key(gx, gy)] ?: continue
            val arr = c.a
            for (j in 0 until c.n) {
                val i = arr[j]
                if (seen[i] == st) continue
                seen[i] = st
                if (visit(i)) return true
            }
        }
        return false
    }

    fun near(x: Double, y: Double, r: Double, visit: (Int) -> Boolean): Boolean =
        inBox(x - r, y - r, x + r, y + r, visit)

    fun tag(i: Int) = tg[i]

    fun ax(i: Int) = s[4 * i]

    fun ay(i: Int) = s[4 * i + 1]

    fun bx(i: Int) = s[4 * i + 2]

    fun by(i: Int) = s[4 * i + 3]

    fun dist(i: Int, x: Double, y: Double) = segDist(x, y, s[4 * i], s[4 * i + 1], s[4 * i + 2], s[4 * i + 3])

    /** Is a segment within r of (x, y)? */
    fun within(x: Double, y: Double, r: Double): Boolean = near(x, y, r) { dist(it, x, y) < r }
}

internal fun segT(x: Double, y: Double, ax: Double, ay: Double, bx: Double, by: Double): Double {
    val dx = bx - ax
    val dy = by - ay
    val l2 = dx * dx + dy * dy
    return if (l2 < 1e-12) 0.0 else (((x - ax) * dx + (y - ay) * dy) / l2).coerceIn(0.0, 1.0)
}

internal fun segDist(x: Double, y: Double, ax: Double, ay: Double, bx: Double, by: Double): Double {
    val t = segT(x, y, ax, ay, bx, by)
    return hypot(x - ax - (bx - ax) * t, y - ay - (by - ay) * t)
}

internal fun segmentsCross(
    ax: Double,
    ay: Double,
    bx: Double,
    by: Double,
    cx: Double,
    cy: Double,
    dx: Double,
    dy: Double,
): Boolean {
    fun o(px: Double, py: Double, qx: Double, qy: Double, rx: Double, ry: Double) =
        (qx - px) * (ry - py) - (qy - py) * (rx - px)
    val d1 = o(cx, cy, dx, dy, ax, ay)
    val d2 = o(cx, cy, dx, dy, bx, by)
    val d3 = o(ax, ay, bx, by, cx, cy)
    val d4 = o(ax, ay, bx, by, dx, dy)
    return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0))
}

/** Even-odd: is (x, y) inside the ring? */
internal fun inRing(x: Double, y: Double, ring: List<XY>): Boolean {
    var inside = false
    var j = ring.size - 1
    for (i in ring.indices) {
        val xi = ring[i].x
        val yi = ring[i].y
        val xj = ring[j].x
        val yj = ring[j].y
        if ((yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) inside = !inside
        j = i
    }
    return inside
}

/** A ring with its box, for quick point tests. */
internal class BoxedRing(val ring: List<XY>) {
    val x0 = ring.minOf { it.x }
    val y0 = ring.minOf { it.y }
    val x1 = ring.maxOf { it.x }
    val y1 = ring.maxOf { it.y }

    fun contains(x: Double, y: Double) = x >= x0 && x <= x1 && y >= y0 && y <= y1 && inRing(x, y, ring)
}

/**
 * What the station's companion file says about its architecture, worked out once for the 3D view, the way the web's
 * renderer (apps/web/src/station3d-solid.ts) does: which level lies over which, how high a room is, where the tracks
 * and the floors' edges are, where a wall has to open for a path, a stair or an escalator, and what passes through a
 * floor. Every height is in true metres (first person draws at 1×).
 */
internal class StationArch(
    val solid: StationSolid,
    val model: Station3D.Model,
    val route: StationRouter.Route? = null,
) {
    val levels: List<Station3D.Level> = solid.levels.ifEmpty { model.levels }.sortedBy { it.id }

    fun snap(l: Double): Double =
        Station3D.normZero(levels.minByOrNull { abs(it.id - l) }?.id ?: Math.round(l).toDouble())

    fun levelOfZ(z: Double): Double = Station3D.normZero(levels.minByOrNull { abs(it.z - z) }?.id ?: 0.0)

    fun levelZ(id: Double): Double = levels.firstOrNull { abs(it.id - id) < 1e-6 }?.z ?: model.z(id)

    /** Floors by level, their outlines boxed. */
    val slabs: Map<Double, List<StationSolid.Slab>> =
        solid.slabs.filter { it.rings.isNotEmpty() && it.rings[0].size >= 3 }.groupBy { snap(it.level) }
    private val outlines: Map<Double, List<BoxedRing>> = slabs.mapValues { (_, l) -> l.map { BoxedRing(it.rings[0]) } }

    /** Track bed below the platforms, by level (normally 1.1 m; Zürich's SZU island 0.7). */
    fun bedDepth(level: Double) = solid.trackBedDepths[Station3D.normZero(level)] ?: 1.1

    private val bedLevels: Map<Long, Double> = levels.associate { Math.round((it.z - bedDepth(it.id)) * 100) to it.id }

    fun railLevel(z: Double): Double = bedLevels[Math.round(z * 100)] ?: levelOfZ(z + 1.1)

    /** The level of a track's platforms (a tram runs on the floor). */
    fun trackLevel(t: StationSolid.Track): Double = if (t.kind == "tram") levelOfZ(t.z) else railLevel(t.z)

    val trackLevels: Set<Double> = solid.tracks.filter { it.kind != "tram" }.map { trackLevel(it) }.toSet()

    private val idx = HashMap<String, SegGrid>()

    /** The tracks of a level (by their platforms), in a grid. */
    fun tracksOn(level: Double): SegGrid =
        idx.getOrPut("t${Station3D.normZero(level)}") {
            val lv = Station3D.normZero(level)
            SegGrid(6.0).also { g -> for (t in solid.tracks) if (trackLevel(t) == lv) g.addLine(t.line) }
        }

    /** The floors' outlines of a level, in a grid. */
    fun edgesOn(level: Double): SegGrid =
        idx.getOrPut("e${Station3D.normZero(level)}") {
            val lv = Station3D.normZero(level)
            SegGrid(6.0).also { g -> for (s in slabs[lv].orEmpty()) g.addLine(s.rings[0] + s.rings[0][0]) }
        }

    /** Is (x, y) inside a floor of that level (its outline; wells count as floor)? */
    fun onFloor(level: Double, x: Double, y: Double): Boolean =
        outlines[Station3D.normZero(level)]?.any { it.contains(x, y) } == true

    private class WalkableSlab(val outer: BoxedRing, val holes: List<BoxedRing>)

    private data class LevelWalkSpace(
        val floors: List<WalkableSlab>,
        val rooms: List<Pair<Int, BoxedRing>>,
        val pillars: List<BoxedRing>,
    )

    private val walkSpaceCache = HashMap<Double, LevelWalkSpace>()

    private fun walkSpace(level: Double): LevelWalkSpace =
        walkSpaceCache.getOrPut(Station3D.normZero(level)) {
            val lv = Station3D.normZero(level)
            val floors = ArrayList<WalkableSlab>()
            for (sl in slabs[lv].orEmpty()) {
                floors.add(
                    WalkableSlab(BoxedRing(sl.rings[0]), sl.rings.drop(1).filter { it.size >= 3 }.map(::BoxedRing)),
                )
            }
            for (f in solid.av?.fills.orEmpty()) {
                if (snap(f.level) == lv && f.ring.size >= 3) floors.add(WalkableSlab(BoxedRing(f.ring), emptyList()))
            }
            val rooms = ArrayList<Pair<Int, BoxedRing>>()
            for ((ri, r) in solid.rooms.withIndex()) {
                if (snap(r.level) == lv && r.ring.size >= 3 && !routeThrough(r)) rooms.add(ri to BoxedRing(r.ring))
            }
            val pillars =
                solid.av
                    ?.pillars
                    .orEmpty()
                    .filter { snap(it.level) == lv && it.ring.size >= 3 }
                    .map { BoxedRing(it.ring) }
            LevelWalkSpace(floors, rooms, pillars)
        }

    /**
     * True when `(x, y)` lies on a walkable slab or surveyed AV fill on [level] (not in a well, closed room, or
     * pillar).
     */
    fun walkable(level: Double, x: Double, y: Double): Boolean {
        val ws = walkSpace(snap(level))
        if (ws.floors.isNotEmpty()) {
            val onSlab = ws.floors.any { fl -> fl.outer.contains(x, y) && fl.holes.none { it.contains(x, y) } }
            if (!onSlab) return false
        }
        return ws.rooms.none { it.second.contains(x, y) } && ws.pillars.none { it.contains(x, y) }
    }

    /** Index into [StationSolid.rooms] of a closed room containing `(x, y)` on [level], or `-1` when in the open. */
    fun roomAt(x: Double, y: Double, level: Double): Int =
        walkSpace(snap(level)).rooms.firstOrNull { it.second.contains(x, y) }?.first ?: -1

    /** Lifts ridden by [route]: their `(x, y)` plan coordinate. */
    private val routeLiftXYs: List<XY> by lazy {
        val rt = route ?: return@lazy emptyList()
        rt.steps
            .filter { it.kind == StationRouter.StepKind.ELEVATOR }
            .mapNotNull { st ->
                rt.points.getOrNull(min(st.from, rt.points.size - 1))?.xy
            }
    }

    private val openWallsCache = HashMap<Double, List<List<XY>>>()

    /** First-person schematic & measured walls on [level], with doorways cut where paths and connectors cross them. */
    fun openWallsOn(level: Double): List<List<XY>> =
        openWallsCache.getOrPut(Station3D.normZero(level)) {
            val lv = Station3D.normZero(level)
            val av = solid.av
            val lines = ArrayList<List<XY>>()
            for (w in solid.walls) if (w.kind == "wall" && snap(w.level) == lv && w.line.size >= 2) lines.add(w.line)
            if (lv < 0) {
                val measured = av?.walls.orEmpty().filter { snap(it.level) == lv && it.line.size >= 2 }.map { it.line }
                lines.addAll(measured)
                val mIdx = SegGrid(6.0).also { g -> measured.forEach { g.addLine(it) } }
                val tr = tracksOn(lv)
                for (s in slabs[lv].orEmpty()) {
                    val pts = split2m(s.rings[0])
                    var run = ArrayList<XY>()
                    for (k in 0..pts.size) {
                        val p = pts[k % pts.size]
                        val q = pts[(k + 1) % pts.size]
                        val mx = (p.x + q.x) / 2
                        val my = (p.y + q.y) / 2
                        if (k < pts.size && !(mIdx.within(mx, my, AV_BAND) || tr.within(mx, my, 4.5))) {
                            if (run.isEmpty()) run.add(p)
                            run.add(q)
                        } else if (run.isNotEmpty()) {
                            lines.add(run)
                            run = ArrayList()
                        }
                    }
                }
            } else {
                for (w in solid.walls) if (w.kind == "edge" && snap(w.level) == lv && w.line.size >= 2)
                    lines.add(w.line)
            }
            withDoors(lines, crossings(lv))
        }

    private val povObstaclesCache = HashMap<Double, SegGrid>()

    /**
     * First-person obstacles on [level] (matching `wallIndex` in `apps/web/src/station3d-solid.ts`):
     * - [WALL_TAG] (`-1`): open walls (eligible for point-shop fronts);
     * - [PILLAR_TAG] (`-3`): surveyed pillars;
     * - [KEEP_OFF_TAG] (`-2`): waist-high railings and non-ridden glass lift shafts (walk keeps off, sightlines pass
     *   through);
     * - `>= 0`: closed room index into [StationSolid.rooms].
     */
    fun povObstaclesOn(level: Double): SegGrid =
        povObstaclesCache.getOrPut(Station3D.normZero(level)) {
            val lv = Station3D.normZero(level)
            val lvZ = levelZ(lv)
            val grid = SegGrid(6.0)
            for (line in openWallsOn(lv)) grid.addLine(line, tag = WALL_TAG)
            for (p in solid.av?.pillars.orEmpty()) {
                if (snap(p.level) == lv && p.ring.size >= 3) grid.addLine(p.ring + p.ring[0], tag = PILLAR_TAG)
            }
            for (w in solid.walls) {
                if (w.kind == "rail" && snap(w.level) == lv && w.line.size >= 2)
                    grid.addLine(w.line, tag = KEEP_OFF_TAG)
            }
            for (c in solid.connectors) {
                val xy = c.xy ?: continue
                if (c.kind != "elevator" || c.zs.none { abs(it - lvZ) < 0.6 }) continue
                if (routeLiftXYs.any { hypot(it.x - xy.x, it.y - xy.y) < 1.5 }) continue
                val r = 0.95
                grid.addLine(
                    listOf(
                        XY(xy.x - r, xy.y - r),
                        XY(xy.x + r, xy.y - r),
                        XY(xy.x + r, xy.y + r),
                        XY(xy.x - r, xy.y + r),
                        XY(xy.x - r, xy.y - r),
                    ),
                    tag = KEEP_OFF_TAG,
                )
            }
            for ((ri, br) in walkSpace(lv).rooms) {
                grid.addLine(br.ring + br.ring[0], tag = ri)
            }
            grid
        }

    private val openBoundsCache = HashMap<Double, SegGrid>()

    /**
     * What bounds the walkable floor on [level] for corridor centering (matching `openIdx` in
     * `apps/web/src/station3d-solid.ts`): slab perimeters/wells (omitting internal slab-to-slab seams), closed rooms,
     * walls, railings, AV walls/pillars, and lift shafts.
     */
    fun openBoundsOn(level: Double): SegGrid =
        openBoundsCache.getOrPut(Station3D.normZero(level)) {
            val lv = Station3D.normZero(level)
            val lvZ = levelZ(lv)
            val raw = SegGrid(6.0)
            for (sl in slabs[lv].orEmpty()) for (r in sl.rings) if (r.size >= 3) raw.addLine(r + r[0])
            for ((_, br) in walkSpace(lv).rooms) raw.addLine(br.ring + br.ring[0])
            for (w in solid.walls) {
                if (snap(w.level) == lv && (w.kind == "wall" || w.kind == "rail") && w.line.size >= 2)
                    raw.addLine(w.line)
            }
            solid.av?.let { av ->
                for (w in av.walls) if (snap(w.level) == lv && w.line.size >= 2) raw.addLine(w.line)
                for (p in av.pillars) if (snap(p.level) == lv && p.ring.size >= 3) raw.addLine(p.ring + p.ring[0])
            }
            for (c in solid.connectors) {
                val xy = c.xy ?: continue
                if (c.kind != "elevator" || c.zs.none { abs(it - lvZ) < 0.6 }) continue
                if (routeLiftXYs.any { hypot(it.x - xy.x, it.y - xy.y) < 1.5 }) continue
                val r = 1.0
                raw.addLine(
                    listOf(
                        XY(xy.x - r, xy.y - r),
                        XY(xy.x + r, xy.y - r),
                        XY(xy.x + r, xy.y + r),
                        XY(xy.x - r, xy.y + r),
                        XY(xy.x - r, xy.y - r),
                    ),
                )
            }
            val ws = walkSpace(lv)
            fun onAnyFloor(px: Double, py: Double) =
                ws.floors.any { fl -> fl.outer.contains(px, py) && fl.holes.none { it.contains(px, py) } }
            val out = SegGrid(6.0)
            for (i in 0 until raw.size) {
                val ax = raw.ax(i)
                val ay = raw.ay(i)
                val bx = raw.bx(i)
                val by = raw.by(i)
                val mx = (ax + bx) * 0.5
                val my = (ay + by) * 0.5
                val l = hypot(bx - ax, by - ay).takeIf { it > 1e-6 } ?: 1.0
                val ox = -(by - ay) / l * 0.3
                val oy = (bx - ax) / l * 0.3
                if (!(ws.floors.isNotEmpty() && onAnyFloor(mx + ox, my + oy) && onAnyFloor(mx - ox, my - oy))) {
                    out.add(ax, ay, bx, by)
                }
            }
            out
        }

    /**
     * True when an opaque wall, pillar, or closed room on [level] crosses `(ax, ay) -> (bx, by)` (matching
     * `wallBetween` in `apps/web/src/station3d-solid.ts`). When [includeKeepOff] is false, waist-high railings and
     * glass lift shafts do not occlude sightlines.
     */
    fun wallBetween(
        ax: Double,
        ay: Double,
        bx: Double,
        by: Double,
        level: Double,
        room: Int = -1,
        whole: Boolean = true,
        includeKeepOff: Boolean = false,
    ): Boolean {
        val lv = snap(level)
        val W = povObstaclesOn(lv)
        val dx = bx - ax
        val dy = by - ay
        val l = hypot(dx, dy)
        if (l < if (whole) 0.01 else 1.0) return false
        val k = if (whole) 1.0 else max(0.0, (l - 0.8) / l)
        val qx = ax + dx * k
        val qy = ay + dy * k
        return W.inBox(min(ax, qx), min(ay, qy), max(ax, qx), max(ay, qy)) { i ->
            val tag = W.tag(i)
            val skip = (room >= 0 && tag == room) || (!includeKeepOff && tag == KEEP_OFF_TAG)
            !skip && segmentsCross(ax, ay, qx, qy, W.ax(i), W.ay(i), W.bx(i), W.by(i))
        }
    }

    /**
     * True when an opaque wall, pillar, or room corner lies forward along `(ax, ay) -> (bx, by)` within [margin] metres
     * of the sightline.
     */
    fun wallNearSightline(ax: Double, ay: Double, bx: Double, by: Double, level: Double, margin: Double): Boolean {
        val lv = snap(level)
        val W = povObstaclesOn(lv)
        val dx = bx - ax
        val dy = by - ay
        val l2 = dx * dx + dy * dy
        if (l2 < 1.0) return false
        fun encroaches(px: Double, py: Double): Boolean {
            val t = ((px - ax) * dx + (py - ay) * dy) / l2
            if (t !in 0.04..0.88) return false
            return hypot(px - (ax + dx * t), py - (ay + dy * t)) < margin
        }
        return W.inBox(min(ax, bx) - margin, min(ay, by) - margin, max(ax, bx) + margin, max(ay, by) + margin) { i ->
            W.tag(i) != KEEP_OFF_TAG && (encroaches(W.ax(i), W.ay(i)) || encroaches(W.bx(i), W.by(i)))
        }
    }

    // MARK: levels over levels

    private val overCache = HashMap<Double, Station3D.Level?>()

    /**
     * The level whose floors are over this one's: the first higher level that covers a sixth of its floors. Not merely
     * the next in the table: Zürich's −4 (Museumstrasse) is 1.8 m above −5 (Löwenstrasse), elsewhere.
     */
    fun levelOver(level: Double): Station3D.Level? {
        val lv = Station3D.normZero(level)
        if (overCache.containsKey(lv)) return overCache[lv]
        val i = levels.indexOfFirst { abs(it.id - lv) < 1e-6 }
        val pts = ArrayList<XY>()
        for (b in outlines[lv].orEmpty()) {
            val step = max(4.0, sqrt((b.x1 - b.x0) * (b.y1 - b.y0) / 60))
            var x = b.x0 + step / 2
            while (x < b.x1) {
                var y = b.y0 + step / 2
                while (y < b.y1) {
                    if (inRing(x, y, b.ring)) pts.add(XY(x, y))
                    y += step
                }
                x += step
            }
        }
        var found: Station3D.Level? = null
        if (i >= 0 && pts.isNotEmpty())
            for (k in i + 1 until levels.size) {
                val up = outlines[levels[k].id].orEmpty()
                val n = pts.count { p -> up.any { it.contains(p.x, p.y) } }
                if (n >= max(1, pts.size / 6)) {
                    found = levels[k]
                    break
                }
            }
        overCache[lv] = found
        return found
    }

    /**
     * How thick a floor is in first person: one with tracks reaches below their bed (no gap under a platform's edge).
     */
    fun slabT(level: Double) = if (Station3D.normZero(level) in trackLevels) TRACK_SLAB else SLAB_T

    /** How high a room on this level is (first person): to the underside of the floor above, at most 3.4 m. */
    fun roomHeight(level: Double): Double {
        val lv =
            levels.firstOrNull { abs(it.id - level) < 1e-6 }
                ?: levels.firstOrNull { it.id == Math.round(level).toDouble() }
                ?: levels.minByOrNull { abs(it.id - level) }
                ?: return ROOM_MAX
        val up = levelOver(lv.id)
        val room = if (up != null) up.z - lv.z - slabT(up.id) - 0.05 else ROOM_MAX
        return min(ROOM_MAX, if (room > 0.5) room else 2.4)
    }

    // MARK: openings in walls

    private val crossCache = HashMap<Double, List<DoubleArray>>()

    /**
     * What may pass through a wall on this level (pieces ax, ay, bx, by, gap): the walking graph's measured paths
     * (never synthetic builder links, which are no evidence of a doorway), the active route when given, and the stairs,
     * escalators and ramps, where they are within the wall's height.
     */
    fun crossings(level: Double): List<DoubleArray> =
        crossCache.getOrPut(Station3D.normZero(level)) {
            val lvId = Station3D.normZero(level)
            val out = ArrayList<DoubleArray>()
            val lvZ = levels.firstOrNull { abs(it.id - lvId) < 1e-6 }?.z ?: return@getOrPut out
            val h = roomHeight(lvId)
            val z0 = lvZ - 0.5
            val z1 = lvZ + h
            fun clip(ax: Double, ay: Double, za: Double, bx: Double, by: Double, zb: Double, gap: Double) {
                var t0 = 0.0
                var t1 = 1.0
                if (abs(zb - za) > 1e-6) {
                    val ta = (z0 - za) / (zb - za)
                    val tb = (z1 - za) / (zb - za)
                    t0 = max(0.0, min(ta, tb))
                    t1 = min(1.0, max(ta, tb))
                } else if (za < z0 || za > z1) return
                if (t1 <= t0) return
                out.add(
                    doubleArrayOf(
                        ax + (bx - ax) * t0,
                        ay + (by - ay) * t0,
                        ax + (bx - ax) * t1,
                        ay + (by - ay) * t1,
                        gap,
                    ),
                )
            }
            val n = model.graph.nodes
            for (e in model.graph.edges) {
                if (e.inferred) continue // a link the builder made up is no evidence of a doorway
                val a = n.getOrNull(e.a) ?: continue
                val c = n.getOrNull(e.b) ?: continue
                if (abs(a.level - lvId) > 1.2 && abs(c.level - lvId) > 1.2 && (a.level - lvId) * (c.level - lvId) > 0)
                    continue
                clip(a.x, a.y, model.z(a.level), c.x, c.y, model.z(c.level), DOOR_M)
            }
            if (route != null) {
                val pts = route.points
                for (k in 0 until pts.size - 1) {
                    val a = pts[k]
                    val b = pts[k + 1]
                    clip(a.x, a.y, model.z(a.level), b.x, b.y, model.z(b.level), 2.2)
                }
            }
            for (c in solid.connectors) {
                if (c.kind == "elevator") continue
                val gap = max(DOOR_M, c.width + 0.8)
                for (k in 0 until c.pts.size - 1) clip(
                    c.pts[k].x,
                    c.pts[k].y,
                    c.pts[k].z,
                    c.pts[k + 1].x,
                    c.pts[k + 1].y,
                    c.pts[k + 1].z,
                    gap,
                )
            }
            out
        }

    /** Does [route] run through this room (a point inside it, or a segment crossing its outline on that level)? */
    fun routeThrough(r: StationSolid.Room): Boolean {
        val rt = route ?: return false
        val ring = r.ring
        if (ring.size < 3) return false
        val lv = snap(r.level)
        val pts = rt.points
        for (i in pts.indices) {
            if (snap(pts[i].level) != lv) continue
            if (inRing(pts[i].x, pts[i].y, ring)) return true
            val q = pts.getOrNull(i + 1)
            if (q != null && snap(q.level) == lv) {
                for (k in ring.indices) {
                    val a = ring[k]
                    val b = ring[(k + 1) % ring.size]
                    if (segmentsCross(pts[i].x, pts[i].y, q.x, q.y, a.x, a.y, b.x, b.y)) return true
                }
            }
        }
        return false
    }

    /** The wall lines with openings cut where something crosses them (as the web's withDoors): two-point pieces. */
    fun withDoors(lines: List<List<XY>>, cross: List<DoubleArray>): List<List<XY>> {
        val grid = SegGrid(8.0)
        for ((i, c) in cross.withIndex()) grid.add(c[0], c[1], c[2], c[3], i)
        val out = ArrayList<List<XY>>()
        for (line in lines) for (s in 0 until line.size - 1) {
            val ax = line[s].x
            val ay = line[s].y
            val bx = line[s + 1].x
            val by = line[s + 1].y
            val dx = bx - ax
            val dy = by - ay
            val L = hypot(dx, dy)
            if (L < 0.05 || !L.isFinite()) continue
            val cut = ArrayList<DoubleArray>()
            grid.inBox(min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)) { i ->
                val c = cross[i]
                val ex = c[2] - c[0]
                val ey = c[3] - c[1]
                val den = dx * ey - dy * ex
                val el = hypot(ex, ey)
                if (el < 1e-6) return@inBox false
                if (abs(den) / (L * el) < 0.17) {
                    // (nearly) along the wall: where it runs within 0.4 m of it, the wall is open (the floor's edge is
                    // wrong there)
                    val off0 = abs((c[0] - ax) * dy - (c[1] - ay) * dx) / L
                    val off1 = abs((c[2] - ax) * dy - (c[3] - ay) * dx) / L
                    if (min(off0, off1) > 0.4) return@inBox false
                    val s0 = ((c[0] - ax) * dx + (c[1] - ay) * dy) / (L * L)
                    val s1 = ((c[2] - ax) * dx + (c[3] - ay) * dy) / (L * L)
                    if (max(s0, s1) < -0.02 || min(s0, s1) > 1.02) return@inBox false
                    cut.add(doubleArrayOf(min(s0, s1) - 0.5 / L, max(s0, s1) + 0.5 / L))
                    return@inBox false
                }
                val t = ((c[0] - ax) * ey - (c[1] - ay) * ex) / den
                val u = ((c[0] - ax) * dy - (c[1] - ay) * dx) / den
                if (t < -0.5 / L || t > 1 + 0.5 / L || u < -0.05 || u > 1.05) return@inBox false
                // the opening is as wide as the gap across the path, wider where the path crosses at a slant
                val sin = abs(den) / (L * el)
                val half = min(c[4] / 2 / max(sin, 0.35), 4.0) / L
                cut.add(doubleArrayOf(t - half, t + half))
                false
            }
            cut.sortBy { it[0] }
            // openings less than 1.2 m apart are one; what stands between two openings and is under 1 m long goes (a
            // blade)
            val open = ArrayList<DoubleArray>()
            for (c in cut) {
                val last = open.lastOrNull()
                if (last != null && c[0] - last[1] < 1.2 / L) last[1] = max(last[1], c[1])
                else open.add(doubleArrayOf(c[0], c[1]))
            }
            val lineEnd1 = s + 2 == line.size
            var t0 = 0.0
            var cutBefore = s == 0
            fun piece(u0: Double, u1: Double, cutAfter: Boolean) {
                if (u1 - u0 <= 0.02 / L) return
                if ((u1 - u0) * L < 1.0 && cutBefore && cutAfter && open.isNotEmpty()) return
                out.add(listOf(XY(ax + dx * u0, ay + dy * u0), XY(ax + dx * u1, ay + dy * u1)))
            }
            for (o in open) {
                if (t0 >= 1) break
                if (o[0] > t0) piece(t0, min(o[0], 1.0), true)
                t0 = max(t0, o[1])
                cutBefore = true
            }
            if (t0 < 1) piece(t0, 1.0, lineEnd1)
        }
        return out.filter { hypot(it[1].x - it[0].x, it[1].y - it[0].y) > 0.05 }
    }

    /** The pieces (at most 2 m) of a level's floor outlines where [near] holds at their middle, joined into runs. */
    fun edgeRuns(level: Double, near: (Double, Double) -> Boolean): List<List<XY>> {
        val out = ArrayList<List<XY>>()
        for (s in slabs[level].orEmpty()) {
            val pts = split2m(s.rings[0])
            var run = ArrayList<XY>()
            for (k in 0..pts.size) {
                val p = pts[k % pts.size]
                val q = pts[(k + 1) % pts.size]
                if (k < pts.size && near((p.x + q.x) / 2, (p.y + q.y) / 2)) {
                    if (run.isEmpty()) run.add(p)
                    run.add(q)
                } else if (run.isNotEmpty()) {
                    out.add(run)
                    run = ArrayList()
                }
            }
        }
        return out
    }

    /** A ring's outline in pieces of at most 2 m (a long edge may run along the tracks for part of its length only). */
    fun split2m(r: List<XY>): List<XY> {
        val pts = ArrayList<XY>()
        for (k in r.indices) {
            val p = r[k]
            val q = r[(k + 1) % r.size]
            val len = hypot(q.x - p.x, q.y - p.y)
            val n = if (len.isFinite()) max(1, min(5000, ceil(len / 2).toInt())) else 1
            for (j in 0 until n) pts.add(XY(p.x + (q.x - p.x) * j / n, p.y + (q.y - p.y) * j / n))
        }
        return pts
    }

    // MARK: openings in floors and ceilings

    /**
     * Openings for what passes through a floor or a ceiling in the band of heights z0 → z1: every stair, escalator and
     * ramp (and lift, for a ceiling) that crosses it. trimTop: the opening ends before the upper end of the piece, so
     * it stops at the step you get off on (a floor you walk on).
     */
    fun connectorHoles(z0: Double, z1: Double, lifts: Boolean, trimTop: Boolean): List<Capsule> {
        val out = ArrayList<Capsule>()
        for (c in solid.connectors) {
            if (c.kind == "elevator") {
                val xy = c.xy ?: continue
                if (lifts && c.zs.isNotEmpty() && c.zs.min() < z1 && c.zs.max() > z0)
                    out.add(Capsule(xy.x, xy.y, xy.x, xy.y, 1.6))
                continue
            }
            val r = c.width / 2 + if (trimTop) (if (c.kind == "ramp") 0.12 else 0.35) else 0.6
            for (k in 0 until c.pts.size - 1) {
                var p = c.pts[k]
                var q = c.pts[k + 1]
                if (max(p.z, q.z) < z0 || min(p.z, q.z) > z1 || abs(q.z - p.z) < 0.05) continue
                if (p.z > q.z) {
                    val t = p
                    p = q
                    q = t
                } // from low to high
                val t0 = max(0.0, (z0 - p.z) / (q.z - p.z))
                val t1 = min(1.0, (z1 - p.z) / (q.z - p.z))
                val ax = p.x + (q.x - p.x) * t0
                val ay = p.y + (q.y - p.y) * t0
                var bx = p.x + (q.x - p.x) * t1
                var by = p.y + (q.y - p.y) * t1
                if (trimTop && q.z <= z1 + 0.3) {
                    val l = hypot(bx - ax, by - ay)
                    if (l <= r) continue
                    bx -= (bx - ax) / l * r
                    by -= (by - ay) / l * r
                }
                out.add(Capsule(ax, ay, bx, by, r))
            }
        }
        return out
    }

    /**
     * Cuts intervals inside any [Capsule] out of a ring or polyline (so vertical slab fascias open for descending
     * stairs).
     */
    fun withoutCapsules(line: List<XY>, holes: List<Capsule>, closed: Boolean = true): List<List<XY>> {
        if (line.size < 2) return emptyList()
        if (holes.isEmpty()) return if (closed && line.size >= 3) listOf(line + line[0]) else listOf(line)
        val out = ArrayList<List<XY>>()
        val segCount = if (closed) line.size else line.size - 1
        for (s in 0 until segCount) {
            val p = line[s]
            val q = line[(s + 1) % line.size]
            val dx = q.x - p.x
            val dy = q.y - p.y
            val l2 = dx * dx + dy * dy
            val L = sqrt(l2)
            if (L < 0.03 || !L.isFinite()) continue
            val sx0 = min(p.x, q.x)
            val sx1 = max(p.x, q.x)
            val sy0 = min(p.y, q.y)
            val sy1 = max(p.y, q.y)
            val cuts = ArrayList<DoubleArray>()
            for (c in holes) {
                if (
                    max(c.ax, c.bx) + c.r < sx0 ||
                        min(c.ax, c.bx) - c.r > sx1 ||
                        max(c.ay, c.by) + c.r < sy0 ||
                        min(c.ay, c.by) - c.r > sy1
                )
                    continue
                fun distAt(u: Double) = segDist(p.x + dx * u, p.y + dy * u, c.ax, c.ay, c.bx, c.by)
                val uA = (((c.ax - p.x) * dx + (c.ay - p.y) * dy) / l2).coerceIn(0.0, 1.0)
                val uB = (((c.bx - p.x) * dx + (c.by - p.y) * dy) / l2).coerceIn(0.0, 1.0)
                val ex = c.bx - c.ax
                val ey = c.by - c.ay
                val den = dx * ey - dy * ex
                val uX = if (abs(den) > 1e-9) (((c.ax - p.x) * ey - (c.ay - p.y) * ex) / den).coerceIn(0.0, 1.0) else uA
                var uMin = 0.0
                var dMin = distAt(0.0)
                for (cand in doubleArrayOf(1.0, uA, uB, uX)) {
                    val dc = distAt(cand)
                    if (dc < dMin) {
                        dMin = dc
                        uMin = cand
                    }
                }
                if (dMin >= c.r - 1e-4) continue
                var u0 = 0.0
                if (distAt(0.0) > c.r) {
                    var lo = 0.0
                    var hi = uMin
                    repeat(14) {
                        val mid = (lo + hi) * 0.5
                        if (distAt(mid) > c.r) lo = mid else hi = mid
                    }
                    u0 = hi
                }
                var u1 = 1.0
                if (distAt(1.0) > c.r) {
                    var lo = uMin
                    var hi = 1.0
                    repeat(14) {
                        val mid = (lo + hi) * 0.5
                        if (distAt(mid) > c.r) hi = mid else lo = mid
                    }
                    u1 = lo
                }
                if (u1 > u0 + 1e-4) cuts.add(doubleArrayOf(u0, u1))
            }
            if (cuts.isEmpty()) {
                out.add(listOf(p, q))
                continue
            }
            cuts.sortBy { it[0] }
            var t = 0.0
            for (c in cuts) {
                if (c[0] > t + 0.03 / L)
                    out.add(listOf(XY(p.x + dx * t, p.y + dy * t), XY(p.x + dx * c[0], p.y + dy * c[0])))
                t = max(t, c[1])
            }
            if (1.0 > t + 0.03 / L) out.add(listOf(XY(p.x + dx * t, p.y + dy * t), q))
        }
        return out
    }

    /** Is (x, y) on a floor at height z (metres), give or take a metre? Between floors: yes (not an end to land). */
    fun onSlab(x: Double, y: Double, z: Double): Boolean {
        val lv = levels.firstOrNull { abs(it.z - z) < 0.3 } ?: return true
        fun nearRing(r: List<XY>) =
            r.indices.any { i ->
                val p = r[i]
                val q = r[(i + 1) % r.size]
                segDist(x, y, p.x, p.y, q.x, q.y) < 1.0
            }
        val ss = slabs[lv.id].orEmpty()
        return ss.any { sl ->
            nearRing(sl.rings[0]) ||
                (inRing(x, y, sl.rings[0]) && sl.rings.drop(1).none { h -> inRing(x, y, h) && !nearRing(h) })
        } || ss.any { sl -> sl.rings.drop(1).any { nearRing(it) } }
    }

    // MARK: measured roof / deck heights over pillars and canopies

    private class ShellBox(
        val sm: Station3D.ShellMesh,
        val x0: Double,
        val y0: Double,
        val x1: Double,
        val y1: Double,
        val z1: Double,
    )

    private val shellBoxes: List<ShellBox> by lazy {
        model.shellMesh.mapNotNull { sm ->
            val pos = sm.positions
            if (pos.size < 9 || sm.indices.size < 3) return@mapNotNull null
            var x0 = Double.POSITIVE_INFINITY
            var y0 = Double.POSITIVE_INFINITY
            var x1 = Double.NEGATIVE_INFINITY
            var y1 = Double.NEGATIVE_INFINITY
            var z1 = Double.NEGATIVE_INFINITY
            var i = 0
            while (i + 2 < pos.size) {
                val x = pos[i]
                val y = pos[i + 1]
                val z = pos[i + 2]
                x0 = min(x0, x)
                x1 = max(x1, x)
                y0 = min(y0, y)
                y1 = max(y1, y)
                z1 = max(z1, z)
                i += 3
            }
            ShellBox(sm, x0, y0, x1, y1, z1)
        }
    }

    /** Lowest triangle height in [model.shellMesh] strictly above [minZ] at `(x, y)`, or null when none covers it. */
    fun shellHeightAbove(x: Double, y: Double, minZ: Double, roofsOnly: Boolean = false): Double? {
        var best: Double? = null
        for (sb in shellBoxes) {
            if (roofsOnly && sb.sm.kind != "roof" && sb.sm.kind != "canopy") continue
            if (x < sb.x0 || x > sb.x1 || y < sb.y0 || y > sb.y1 || sb.z1 <= minZ) continue
            val pos = sb.sm.positions
            val idx = sb.sm.indices
            var i = 0
            while (i + 2 < idx.size) {
                val ia = idx[i] * 3
                val ib = idx[i + 1] * 3
                val ic = idx[i + 2] * 3
                i += 3
                val za = pos[ia + 2]
                val zb = pos[ib + 2]
                val zc = pos[ic + 2]
                if (max(za, max(zb, zc)) <= minZ) continue
                val ax = pos[ia]
                val ay = pos[ia + 1]
                val bx = pos[ib]
                val by = pos[ib + 1]
                val cx = pos[ic]
                val cy = pos[ic + 1]
                if (
                    x < min(ax, min(bx, cx)) - 1e-4 ||
                        x > max(ax, max(bx, cx)) + 1e-4 ||
                        y < min(ay, min(by, cy)) - 1e-4 ||
                        y > max(ay, max(by, cy)) + 1e-4
                )
                    continue
                val det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
                if (abs(det) < 1e-9) continue
                val u = ((x - ax) * (cy - ay) - (cx - ax) * (y - ay)) / det
                val v = ((bx - ax) * (y - ay) - (x - ax) * (by - ay)) / det
                if (u >= -1e-4 && v >= -1e-4 && u + v <= 1.0001) {
                    val zAt = za + u * (zb - za) + v * (zc - za)
                    if (zAt > minZ && (best == null || zAt < best)) best = zAt
                }
            }
        }
        return best
    }

    fun hasShellRoofAt(x: Double, y: Double, minZ: Double): Boolean =
        shellHeightAbove(x, y, minZ, roofsOnly = true) != null

    /**
     * Measured top height (metres above level 0) of a cadastral pillar at [level] (floor [z]): below ground to the
     * room's ceiling; above ground to [explicitTop], else the lowest measured upper slab, `shellMesh` roof/building or
     * `solid.shell` covering its footprint. Returns null when nothing measured lies over it (never guessing a fallback
     * height).
     */
    fun pillarTop(level: Double, z: Double, ring: List<XY>, explicitTop: Double?): Double? {
        if (level < 0) return (z + roomHeight(level)).takeIf { it > z + 0.2 }
        if (explicitTop != null && explicitTop.isFinite() && explicitTop > z + 0.2) return explicitTop
        if (ring.isEmpty()) return null
        val cx = ring.sumOf { it.x } / ring.size
        val cy = ring.sumOf { it.y } / ring.size
        val minOver = z + 1.5
        var best: Double? = null
        for (sl in solid.slabs) {
            if (sl.z <= minOver || sl.rings.isEmpty() || sl.rings[0].size < 3) continue
            if (!inRing(cx, cy, sl.rings[0]) || sl.rings.drop(1).any { it.size >= 3 && inRing(cx, cy, it) }) continue
            val under = max(z + 0.5, sl.z - slabT(snap(sl.level)))
            if (best == null || under < best) best = under
        }
        shellHeightAbove(cx, cy, minOver, roofsOnly = false)?.let { shZ ->
            if (best == null || shZ < best) best = shZ
        }
        for (sh in solid.shell) {
            if ((sh.top <= minOver && sh.base <= minOver) || sh.ring.size < 3) continue
            if (!inRing(cx, cy, sh.ring) || sh.holes.any { it.size >= 3 && inRing(cx, cy, it) }) continue
            val cand = if (sh.base > minOver) sh.base else sh.top
            if (cand > minOver && (best == null || cand < best)) best = cand
        }
        return best
    }

    companion object {
        const val ROOM_MAX = 3.4
        const val DOOR_M = 1.8
        const val SLAB_T = 0.4
        const val TRACK_SLAB = 1.2
        /** A schematic edge this near a measured wall gives way to it. */
        const val AV_BAND = 1.8
        /** Below ground, the ceiling over the tracks: a double-deck coach fits. */
        const val TRACK_CEIL = 4.1
        const val WALL_TAG = -1
        const val KEEP_OFF_TAG = -2
        const val PILLAR_TAG = -3
    }
}

/**
 * First person, as the web dresses it (apps/web/src/station3d-solid.ts `enclose`, `shopFronts`, `povTracks`,
 * `surveyed`, `ceiling`): walls as high as the room that open where a path crosses them, ceilings with light strips
 * below ground, stone floors open where a stair passes under them, shop fronts, the track trough with its safety line,
 * and the cadastral survey's pillars, floors and canopies. Built once with the rest of the scene; drawn only at eye
 * height.
 */
internal object StationFirstPersonDress {
    fun build(A: StationArch, C: StationPalette, m: MeshBuilder, fb: FillBuilder) {
        val solid = A.solid
        val av = solid.av
        val wallIdx = HashMap<Double, SegGrid>()
        // walls, and their index (for the shop fronts of shops mapped as points)
        m.material(StationMat.PLAIN)
        for (lv in A.levels) {
            val h = A.roomHeight(lv.id)
            val open = A.openWallsOn(lv.id)
            wallIdx[lv.id] = A.povObstaclesOn(lv.id)
            m.levels(lv.id)
            m.color(C.povWall, 1f)
            m.material(StationMat.WALL, h)
            m.auxBase = lv.z
            for (line in open) m.wall(line, lv.z, lv.z + h)
            m.auxBase = Double.NaN
            m.material(StationMat.PLAIN)
            if (lv.id < 0) ceiling(A, C, m, fb, lv, h)
        }
        // the floors underfoot: stone, open where a stair or an escalator passes under them within head height;
        // floors above the lowest level also close their soffit at s.z - t so ramps and stairs never see hollow tile
        // bottoms.
        val minLv = A.levels.minOfOrNull { it.id } ?: 0.0
        for ((lv, ss) in A.slabs) for (s in ss) {
            val t = A.slabT(lv)
            val holes = A.connectorHoles(s.z - t - 2.3, s.z - 0.05, lifts = false, trimTop = true)
            fb.add(
                s.rings,
                s.z,
                lv,
                C.povFloor,
                pushedBack = true,
                mode = Fill.FIRST_PERSON,
                mat = StationMat.FLOOR,
                holes = holes,
            )
            if (lv > minLv) {
                fb.add(
                    s.rings,
                    s.z - t,
                    lv,
                    scale(C.povFloor, 0.72),
                    pushedBack = true,
                    mode = Fill.FIRST_PERSON,
                    mat = StationMat.CONCRETE,
                    holes = holes,
                    underside = true,
                )
            }
            m.levels(lv)
            m.color(scale(C.povFloor, 0.78), 1f)
            m.material(StationMat.PLAIN, t)
            m.auxBase = s.z - t
            for (r in s.rings) if (r.size >= 3) {
                for (piece in A.withoutCapsules(r, holes, closed = true)) m.wall(piece, s.z - t, s.z)
            }
            m.auxBase = Double.NaN
            m.material(StationMat.PLAIN)
        }
        // railings round the wells: glass balustrade at true height with a steel top handrail
        for (w in solid.walls) if (w.kind == "rail" && w.line.size >= 2) {
            m.levels(A.snap(w.level))
            m.color(C.railing)
            m.auxConst = StationMat.AUX_GLASS
            m.wall(w.line, w.z, w.z + 1.0)
            m.auxConst = Float.NaN
            m.color(C.handrail, 1f)
            for (i in 0 until w.line.size - 1) {
                val p = w.line[i]
                val q = w.line[i + 1]
                if (hypot(q.x - p.x, q.y - p.y) >= 0.05) {
                    m.tube(StationSolid.P3(p.x, p.y, w.z + 1.02), StationSolid.P3(q.x, q.y, w.z + 1.02), 0.028)
                }
            }
        }
        val (fronted, drawnRooms) = shopFronts(A, C, m, wallIdx)
        // shops and services mapped as points without a front: a stick and a coloured head (only where a real floor
        // stands under them)
        val hasSlabs = A.slabs.isNotEmpty()
        for ((i, p) in solid.pins.withIndex()) {
            if (i in fronted) continue
            val lv = A.snap(p.level)
            if (
                hasSlabs &&
                    !A.onFloor(lv, p.x, p.y) &&
                    av?.fills.orEmpty().none { A.snap(it.level) == lv && inRing(p.x, p.y, it.ring) }
            )
                continue
            if (
                drawnRooms.any { ri ->
                    val r = solid.rooms[ri]
                    A.snap(r.level) == lv && inRing(p.x, p.y, r.ring)
                }
            )
                continue
            m.levels(lv)
            StationGeometry.pin(m, p.x, p.y, p.z, StationGeometry.pinColor(p.kind), 1.0)
        }
        tracks(A, C, m)
        if (av != null) surveyed(A, C, m, fb, av)
        overheadRoofs(A, C, m)
        m.material(StationMat.PLAIN)
        m.auxBase = Double.NaN
    }

    /**
     * Below ground: a ceiling at the room's height, open over the wells of the floor above and over every stair,
     * escalator, ramp and lift that passes through it; seen from below only (the shader).
     */
    private fun ceiling(
        A: StationArch,
        C: StationPalette,
        m: MeshBuilder,
        fb: FillBuilder,
        lv: Station3D.Level,
        h: Double,
    ) {
        val above = A.levelOver(lv.id)
        val wells =
            if (above != null) A.slabs[above.id].orEmpty().flatMap { it.rings.drop(1) }.filter { it.size >= 3 }
            else emptyList()
        val zc = lv.z + h
        val holes = A.connectorHoles(zc - 2.4, zc + 0.6, lifts = true, trimTop = false)
        val rings = ArrayList<List<XY>>()
        A.slabs[lv.id].orEmpty().forEach { rings.add(it.rings[0]) }
        A.solid.av
            ?.fills
            .orEmpty()
            .filter { A.snap(it.level) == lv.id && it.ring.size >= 3 }
            .forEach { rings.add(it.ring) }
        for (r in rings) {
            val b = BoxedRing(r)
            val inner = wells.filter { w -> w.all { inRing(it.x, it.y, r) } }
            val mine = holes.filter { c ->
                max(c.ax, c.bx) + c.r >= b.x0 &&
                    min(c.ax, c.bx) - c.r <= b.x1 &&
                    max(c.ay, c.by) + c.r >= b.y0 &&
                    min(c.ay, c.by) - c.r <= b.y1
            }
            if (inner.isEmpty() && mine.isEmpty() && r.size <= 400) {
                m.levels(lv.id)
                m.color(C.povCeil, 1f)
                m.material(StationMat.CEIL)
                m.flatDown(r, zc)
                m.material(StationMat.PLAIN)
            } else {
                fb.add(
                    listOf(r) + inner,
                    zc,
                    lv.id,
                    C.povCeil,
                    pushedBack = false,
                    mode = Fill.FIRST_PERSON,
                    mat = StationMat.CEIL,
                    holes = mine,
                )
            }
        }
    }

    /**
     * Shops as fronts to the ceiling in the colours of their kind: a room all round its outline (open where a path
     * enters it), a shop mapped only as a point (all of Zürich's ShopVille) as a front 4 m wide on the wall nearest it,
     * if one is within 5 m. → (pins that got a front, room indices drawn).
     */
    private fun shopFronts(
        A: StationArch,
        C: StationPalette,
        m: MeshBuilder,
        walls: Map<Double, SegGrid>,
    ): Pair<Set<Int>, List<Int>> {
        val solid = A.solid
        val drawnRooms = ArrayList<Int>()
        for ((ri, r) in solid.rooms.withIndex()) {
            if (r.ring.size < 3 || A.routeThrough(r)) continue
            drawnRooms.add(ri)
            val lv = A.snap(r.level)
            val h = A.roomHeight(lv)
            val topH = max(0.4, h - 0.02)
            val ring = r.ring + r.ring[0]
            val pieces = A.withDoors(listOf(ring), A.crossings(lv))
            m.levels(lv)
            m.color(fascia(r.kind), 1f)
            m.material(if (r.kind == "room") StationMat.SHOP_SOLID else StationMat.SHOP, topH)
            m.auxBase = r.z
            for (p in pieces) m.wall(p, r.z, r.z + topH)
            m.auxBase = Double.NaN
            m.material(StationMat.PLAIN)
            m.color(C.povCeil, 1f)
            m.flatDown(r.ring, r.z + topH)
        }
        val fronted = HashSet<Int>()
        val taken = HashMap<Pair<Double, Int>, MutableList<DoubleArray>>()
        for ((pi, p) in solid.pins.withIndex()) {
            val lv = A.snap(p.level)
            if (
                drawnRooms.any { ri ->
                    val r = solid.rooms[ri]
                    A.snap(r.level) == lv && inRing(p.x, p.y, r.ring)
                }
            )
                continue
            val W = walls[lv] ?: continue
            val lvZ = A.levelZ(lv)
            var best = 5.0
            var bi = -1
            W.near(p.x, p.y, best) { i ->
                if (W.tag(i) == StationArch.WALL_TAG) {
                    val d = W.dist(i, p.x, p.y)
                    if (d < best) {
                        best = d
                        bi = i
                    }
                }
                false
            }
            if (bi < 0) continue
            val ax = W.ax(bi)
            val ay = W.ay(bi)
            val dx = W.bx(bi) - ax
            val dy = W.by(bi) - ay
            val L = hypot(dx, dy)
            if (L < 1.5) continue
            val t = (((p.x - ax) * dx + (p.y - ay) * dy) / L).coerceIn(0.0, L)
            val t0 = max(0.0, t - 2)
            val t1 = min(L, t + 2)
            if (t1 - t0 < 1.5) continue
            val occ = taken.getOrPut(lv to bi) { ArrayList() }
            if (occ.any { min(it[1], t1) - max(it[0], t0) > 0.5 }) continue
            occ.add(doubleArrayOf(t0, t1))
            // on the pin's side of the wall, 4 cm off it
            val side = Math.signum(dx * (p.y - ay) - dy * (p.x - ax)).let { if (it == 0.0) 1.0 else it }
            val nx = -dy / L * side * 0.04
            val ny = dx / L * side * 0.04
            val h = max(0.4, A.roomHeight(lv) - 0.02)
            m.levels(lv)
            m.color(fascia(p.kind), 1f)
            m.material(StationMat.SHOP, h)
            m.auxBase = lvZ
            m.wall(
                listOf(
                    XY(ax + dx * t0 / L + nx, ay + dy * t0 / L + ny),
                    XY(ax + dx * t1 / L + nx, ay + dy * t1 / L + ny),
                ),
                lvZ,
                lvZ + h,
            )
            m.auxBase = Double.NaN
            m.material(StationMat.PLAIN)
            fronted.add(pi)
        }
        return fronted to drawnRooms
    }

    private fun fascia(kind: String): Int =
        when (kind) {
            "food" -> 0xFFB8432F.toInt()
            "service" -> 0xFF1F7A46.toInt()
            "toilets" -> 0xFF6A4FB0.toInt()
            "room" -> 0xFF8C8A85.toInt()
            else -> 0xFF3F4FB8.toInt()
        }

    /**
     * Tracks in a trough: the concrete bed under every track (9 m wide below ground), the rails, below ground a ceiling
     * over the tracks (a train fits under it), the drop to it along the platform edge and a wall along the outer side
     * of the outer tracks; the white safety line 1.2 m in from every platform edge.
     */
    private fun tracks(A: StationArch, C: StationPalette, m: MeshBuilder) {
        val solid = A.solid
        for (t in solid.tracks) {
            if (t.line.size < 2) continue
            val tram = t.kind == "tram"
            val lv = A.trackLevel(t)
            val under = lv < 0 && !tram
            val railH = if (tram) 0.03 else if (solid.trackBedDepths[lv] != null) 0.15 else 0.17
            val ceil = A.levelZ(lv) + max(StationArch.TRACK_CEIL, A.roomHeight(lv) + 0.3)
            m.levels(lv)
            val line3 = t.line.map { StationSolid.P3(it.x, it.y, t.z) }
            if (!tram) {
                m.color(C.bed, 1f)
                m.material(StationMat.CONCRETE)
                m.ribbon(line3, if (under) 9.0 else 3.2, 0.0)
            }
            m.material(StationMat.PLAIN)
            m.color(C.steel, 1f)
            val g = if (tram) 0.5 else if (t.kind == "narrow_gauge") 0.5 else 0.72
            for (s in listOf(-g, g)) {
                val rl = StationGeometry.offsetLine(t.line, s)
                m.ribbon(rl.map { StationSolid.P3(it.x, it.y, t.z + railH) }, 0.07)
                m.color(scale(C.steel, 0.7), 1f)
                for (sgn in listOf(-0.035, 0.035)) m.wall(StationGeometry.offsetLine(rl, sgn), t.z, t.z + railH)
                m.color(C.steel, 1f)
            }
            if (!under) continue
            m.color(C.povCeil, 1f)
            m.material(StationMat.CEIL)
            m.ribbonDown(t.line.map { StationSolid.P3(it.x, it.y, ceil) }, 9.0)
            m.material(StationMat.PLAIN)
            // the outer wall: where 4.6 m to the side there is neither a platform nor another track
            fun open(x: Double, y: Double) =
                A.onFloor(lv, x, y) || A.edgesOn(lv).within(x, y, 1.2) || A.tracksOn(lv).within(x, y, 1.8)
            m.color(scale(C.povWall, 0.92), 1f)
            m.material(StationMat.CONCRETE)
            for (sgn in listOf(1.0, -1.0)) {
                var run = ArrayList<XY>()
                fun flush() {
                    if (run.size > 1) m.wall(run, t.z, ceil)
                    run = ArrayList()
                }
                for (i in 0 until t.line.size - 1) {
                    val a = t.line[i]
                    val b = t.line[i + 1]
                    val L = hypot(b.x - a.x, b.y - a.y)
                    if (L < 0.05 || !L.isFinite()) continue
                    val nx = -(b.y - a.y) / L * sgn
                    val ny = (b.x - a.x) / L * sgn
                    val n = max(1, min(2000, ceil(L / 2).toInt()))
                    for (j in 0 until n) {
                        val f0 = j.toDouble() / n
                        val f1 = (j + 1).toDouble() / n
                        val mx = a.x + (b.x - a.x) * (f0 + f1) / 2
                        val my = a.y + (b.y - a.y) * (f0 + f1) / 2
                        if (open(mx + nx * 4.6, my + ny * 4.6)) {
                            flush()
                            continue
                        }
                        if (run.isEmpty())
                            run.add(XY(a.x + (b.x - a.x) * f0 + nx * 4.5, a.y + (b.y - a.y) * f0 + ny * 4.5))
                        run.add(XY(a.x + (b.x - a.x) * f1 + nx * 4.5, a.y + (b.y - a.y) * f1 + ny * 4.5))
                    }
                }
                flush()
            }
            m.material(StationMat.PLAIN)
        }
        for (lv in A.levels) {
            val railTracks = solid.tracks.filter { it.kind != "tram" && A.railLevel(it.z) == lv.id }
            if (railTracks.isEmpty()) continue
            val tr = A.tracksOn(lv.id)
            m.levels(lv.id)
            // the drop from the platforms' ceiling to the tracks' along each platform edge below ground
            if (lv.id < 0) {
                val h = A.roomHeight(lv.id)
                val top = max(StationArch.TRACK_CEIL, h + 0.3)
                m.color(C.povWall, 1f)
                for (run in A.edgeRuns(lv.id) { x, y -> tr.within(x, y, 4.5) }) m.wall(run, lv.z + h, lv.z + top)
            }
            // the white safety line along every platform edge, 1.2 m in from it
            m.color(0xFFF4F4F0.toInt(), 1f)
            m.material(StationMat.UNLIT)
            for (run in A.edgeRuns(lv.id) { x, y -> tr.within(x, y, 3.2) }) for (k in 0 until run.size - 1) {
                val a = run[k]
                val b = run[k + 1]
                val L = hypot(b.x - a.x, b.y - a.y)
                if (L < 0.3) continue
                var nx = -(b.y - a.y) / L
                var ny = (b.x - a.x) / L
                val mx = (a.x + b.x) / 2
                val my = (a.y + b.y) / 2
                if (!A.onFloor(lv.id, mx + nx * 1.2, my + ny * 1.2)) {
                    nx = -nx
                    ny = -ny
                }
                if (!A.onFloor(lv.id, mx + nx * 1.2, my + ny * 1.2)) continue
                m.ribbon(
                    listOf(
                        StationSolid.P3(a.x + nx * 1.2, a.y + ny * 1.2, lv.z),
                        StationSolid.P3(b.x + nx * 1.2, b.y + ny * 1.2, lv.z),
                    ),
                    0.1,
                    0.012,
                )
            }
            m.material(StationMat.PLAIN)
        }
    }

    /**
     * The cadastral survey's pieces: the floor up to a measured wall, pillars (to the ceiling below ground, else up to
     * the measured deck, roof or canopy over them), and platform canopies at their measured height.
     */
    private fun surveyed(A: StationArch, C: StationPalette, m: MeshBuilder, fb: FillBuilder, av: StationSolid.Av) {
        val minLv = A.levels.minOfOrNull { it.id } ?: 0.0
        for (f in av.fills) {
            if (f.ring.size < 3) continue
            val lv = A.snap(f.level)
            val z = A.levelZ(lv)
            val holes = A.connectorHoles(z - StationArch.SLAB_T - 2.3, z - 0.05, lifts = false, trimTop = true)
            fb.add(
                listOf(f.ring),
                z,
                lv,
                C.povFloor,
                pushedBack = true,
                mode = Fill.FIRST_PERSON,
                mat = StationMat.FLOOR,
                holes = holes,
            )
            if (lv > minLv) {
                fb.add(
                    listOf(f.ring),
                    z - StationArch.SLAB_T,
                    lv,
                    scale(C.povFloor, 0.72),
                    pushedBack = true,
                    mode = Fill.FIRST_PERSON,
                    mat = StationMat.CONCRETE,
                    holes = holes,
                    underside = true,
                )
            }
            m.levels(lv)
            m.color(scale(C.povFloor, 0.78), 1f)
            m.material(StationMat.PLAIN, StationArch.SLAB_T)
            m.auxBase = z - StationArch.SLAB_T
            for (piece in A.withoutCapsules(f.ring, holes, closed = true)) m.wall(piece, z - StationArch.SLAB_T, z)
            m.auxBase = Double.NaN
            m.material(StationMat.PLAIN)
        }
        for (p in av.pillars) {
            if (p.ring.size < 3) continue
            val lv = A.snap(p.level)
            val z = A.levelZ(lv)
            val top = A.pillarTop(lv, z, p.ring, p.top) ?: continue
            val h = top - z
            if (h <= 0.2) continue
            m.levels(lv)
            m.color(C.povWall, 1f)
            m.material(StationMat.WALL, h)
            m.auxBase = z
            m.wall(p.ring, z, top, closed = true)
            m.auxBase = Double.NaN
            m.material(StationMat.PLAIN)
            if (lv >= 0) m.flat(p.ring, top)
        }
        m.color(C.povCeil, 1f)
        for (k in av.canopies) {
            if (k.ring.size < 3) continue
            val roof = k.top ?: continue
            val lv = A.snap(k.level)
            val z = A.levelZ(lv)
            val cx = k.ring.sumOf { it.x } / k.ring.size
            val cy = k.ring.sumOf { it.y } / k.ring.size
            // Do not draw a flat fallback slab underneath a curated 3D swissBUILDINGS3D canopy (e.g. Bern's
            // Welle/Baldachin).
            if (A.hasShellRoofAt(cx, cy, z + 2.2)) continue
            m.levels(lv)
            m.prism(k.ring, roof, roof + 0.3)
            m.flatDown(k.ring, roof)
        }
    }

    /**
     * Surveyed 3D station roofs and canopies (`model.shellMesh`) seen overhead in first person on outdoor platforms.
     */
    private fun overheadRoofs(A: StationArch, C: StationPalette, m: MeshBuilder) {
        if (A.model.shellMesh.isEmpty()) return
        val baseZ = A.levels.filter { it.id >= 0.0 }.minOfOrNull { it.z } ?: 0.0
        val minRoofZ = baseZ + 2.2
        m.color(C.povCeil, 1f)
        for (sm in A.model.shellMesh) {
            if (sm.kind != "roof" && sm.kind != "canopy") continue
            val pos = sm.positions
            val idx = sm.indices
            var meshLo = Double.POSITIVE_INFINITY
            var meshHi = Double.NEGATIVE_INFINITY
            var k = 0
            while (k + 2 < pos.size) {
                val z = pos[k + 2]
                if (z >= minRoofZ) {
                    meshLo = min(meshLo, z)
                    meshHi = max(meshHi, z)
                }
                k += 3
            }
            if (!meshLo.isFinite()) continue
            val span = (meshHi - meshLo).coerceIn(0.6, 5.5)
            m.material(StationMat.PLAIN, span)
            m.auxBase = meshLo
            var i = 0
            while (i + 2 < idx.size) {
                val ia = idx[i] * 3
                val ib = idx[i + 1] * 3
                val ic = idx[i + 2] * 3
                i += 3
                val za = pos[ia + 2]
                val zb = pos[ib + 2]
                val zc = pos[ic + 2]
                val loZ = min(za, min(zb, zc))
                if (loZ < minRoofZ) continue
                m.levels(A.levelOfZ(baseZ))
                m.tri(pos[ia], pos[ia + 1], za, pos[ib], pos[ib + 1], zb, pos[ic], pos[ic + 1], zc)
            }
        }
        m.auxBase = Double.NaN
        m.material(StationMat.PLAIN)
    }

    private fun scale(c: Int, f: Double) = StationGeometry.scaleColor(c, f)
}

/**
 * The props the model has measured: sector signs (hanging or standing, turned to their bearing, with their letters),
 * station clocks, ticket machines and the meeting point. In first person at true size; from above with their heights
 * divided by the view's stretch (so they keep their proportions there) and without the letters and hands no one sees.
 */
internal object StationProps {
    fun build(A: StationArch, props: List<Station3D.Prop>, C: StationPalette, m: MeshBuilder, squash: Double = 1.0) {
        if (props.isEmpty()) return
        val sq = squash.coerceAtLeast(0.1)
        val detail = sq <= 1.05
        val emitter = Emitter(A, m, sq, detail)
        val trackGrid = SegGrid(10.0).also { g -> for (t in A.solid.tracks) g.addLine(t.line) }
        for (p in props) {
            val lv = A.snap(p.level)
            val z = A.model.z(p.level)
            val ceilDz = if (lv < 0) A.roomHeight(lv) else null
            m.levels(lv)
            m.material(StationMat.PLAIN)
            // facing: the measured bearing, else along the nearest track (a clock or a machine on a platform)
            val bearing = p.heading?.let { Math.toRadians(it) } ?: alongTrack(trackGrid, p.xy.x, p.xy.y)
            val fx = sin(bearing)
            val fy = cos(bearing) // the way the face looks (x east, y north)
            val sx = fy
            val sy = -fx // across the face, to its right
            when (p.kind) {
                "sector-sign" -> emitter.sign(p, z, ceilDz, fx, fy, sx, sy)
                "clock" -> emitter.clock(p.xy.x, p.xy.y, z, ceilDz, fx, fy, sx, sy)
                "ticket-machine" -> emitter.machine(p.xy.x, p.xy.y, z, fx, fy, sx, sy)
                "meeting-point" -> emitter.meeting(p.xy.x, p.xy.y, z, ceilDz)
            }
        }
        m.material(StationMat.PLAIN)
    }

    private fun alongTrack(g: SegGrid, x: Double, y: Double): Double {
        var best = 25.0
        var bi = -1
        g.near(x, y, best) { i ->
            val d = g.dist(i, x, y)
            if (d < best) {
                best = d
                bi = i
            }
            false
        }
        if (bi < 0) return 0.0
        return atan2(g.bx(bi) - g.ax(bi), g.by(bi) - g.ay(bi))
    }

    private class Emitter(
        private val A: StationArch,
        private val m: MeshBuilder,
        private val sq: Double,
        private val detail: Boolean,
    ) {
        private fun up(z: Double, dz: Double) = z + dz / sq

        /** A box centred at (x, y) on the face frame: w across, d along the face's normal, from h0 to h1. */
        private fun obox(
            x: Double,
            y: Double,
            fx: Double,
            fy: Double,
            sx: Double,
            sy: Double,
            w: Double,
            d: Double,
            h0: Double,
            h1: Double,
        ) {
            val r =
                listOf(
                    XY(x - sx * w / 2 - fx * d / 2, y - sy * w / 2 - fy * d / 2),
                    XY(x + sx * w / 2 - fx * d / 2, y + sy * w / 2 - fy * d / 2),
                    XY(x + sx * w / 2 + fx * d / 2, y + sy * w / 2 + fy * d / 2),
                    XY(x - sx * w / 2 + fx * d / 2, y - sy * w / 2 + fy * d / 2),
                )
            m.prism(r, h0, h1)
            m.flatDown(r, h0)
        }

        private fun sectorCenter(ref: String?, secName: String): XY? {
            val key = ref?.let { StationRouter.platformKey(it) }
            fun matchesRef(r: String) = ref == null || r == ref || (key != null && StationRouter.platformKey(r) == key)
            A.model.sectorSpans
                .firstOrNull { matchesRef(it.ref) && it.name.equals(secName, ignoreCase = true) }
                ?.let { sp ->
                    return XY((sp.a.x + sp.b.x) * 0.5, (sp.a.y + sp.b.y) * 0.5)
                }
            A.model.sectors
                .firstOrNull { matchesRef(it.ref) && it.name.equals(secName, ignoreCase = true) }
                ?.let { sc ->
                    return sc.xy ?: sc.node?.let { n -> A.model.graph.nodes.getOrNull(n)?.xy }
                }
            return null
        }

        /**
         * Resolves `(frontText, backText)` for faces `+f` and `-f`. On an `"A|B"` boundary sign where the model's
         * measured sector coordinates lie on opposite sides of the sign along `f`, each face displays the sector it
         * faces into; when sector positions are absent or ambiguous, keeps `"A|B"` without guessing.
         */
        private fun signFaces(p: Station3D.Prop, raw: String, fx: Double, fy: Double): Pair<String, String> {
            if ('|' !in raw) {
                val t = raw.take(5)
                return t to t
            }
            val parts = raw.split('|').filter { it.isNotEmpty() }
            if (parts.size == 2) {
                val a = parts[0].take(3)
                val b = parts[1].take(3)
                val posA = sectorCenter(p.ref, a)
                val posB = sectorCenter(p.ref, b)
                if (posA != null && posB != null) {
                    val da = (posA.x - p.xy.x) * fx + (posA.y - p.xy.y) * fy
                    val db = (posB.x - p.xy.x) * fx + (posB.y - p.xy.y) * fy
                    if (da * db < 0.0 && abs(da - db) > 1.0) {
                        return if (da > 0.0) a to b else b to a
                    }
                }
            }
            val fallback = raw.take(5)
            return fallback to fallback
        }

        fun sign(p: Station3D.Prop, z: Double, ceilDz: Double?, fx: Double, fy: Double, sx: Double, sy: Double) {
            val x = p.xy.x
            val y = p.xy.y
            val clean = (p.name ?: "").uppercase().filter { it in 'A'..'Z' || it == '|' || it in '0'..'9' }
            val (frontText, backText) = signFaces(p, clean, fx, fy)
            val chars = max(1, max(frontText.length, backText.length))
            val ph = 0.62
            val w = max(ph, 0.18 + chars * 0.30)
            val stand = p.mount == "stand"
            val (botDz, topDz, rodTopDz) =
                if (stand) {
                    val top = if (ceilDz != null) min(1.95 + ph, ceilDz - 0.08) else 1.95 + ph
                    val bot = max(1.45, top - ph)
                    Triple(bot, top, top)
                } else if (ceilDz != null) {
                    val top = min(2.75 + ph, ceilDz - 0.12)
                    val bot = max(1.95, top - ph)
                    Triple(bot, top, max(top + 0.06, ceilDz))
                } else {
                    Triple(2.75, 2.75 + ph, 2.75 + ph + 0.55)
                }
            val h0 = up(z, botDz)
            val h1 = up(z, topDz)
            m.color(0xFF5B6068.toInt(), 1f)
            if (stand) obox(x, y, fx, fy, sx, sy, 0.08, 0.08, z, h0)
            else
                for (s in listOf(-1.0, 1.0)) {
                    obox(
                        x + sx * s * (w / 2 - 0.08),
                        y + sy * s * (w / 2 - 0.08),
                        fx,
                        fy,
                        sx,
                        sy,
                        0.03,
                        0.03,
                        h1,
                        up(z, rodTopDz),
                    )
                }
            m.color(0xFF1C2B6B.toInt(), 1f)
            obox(x, y, fx, fy, sx, sy, w, 0.07, h0, h1)
            if (!detail) return
            // the letters, white, on each face
            m.color(0xFFF7F7F4.toInt(), 1f)
            m.material(StationMat.UNLIT)
            for ((face, txt) in listOf(1.0 to frontText, -1.0 to backText)) {
                val ox = x + fx * face * 0.037
                val oy = y + fy * face * 0.037
                // seen from in front of a face, its right is −s (s is the face's left), and +s from behind
                val rx = -sx * face
                val ry = -sy * face
                letters(txt, ox, oy, rx, ry, (h0 + h1) * 0.5, 0.36)
            }
            m.material(StationMat.PLAIN)
        }

        /** A line of text in a 5×7 dot font centred at (x, y, h) with right = (rx, ry). */
        private fun letters(text: String, x: Double, y: Double, rx: Double, ry: Double, h: Double, size: Double) {
            if (text.isEmpty()) return
            val px = size / 7
            val pz = px / sq
            val adv = px * 6
            val total = adv * text.length - px
            var u0 = -total / 2
            for (ch in text) {
                val g = FONT[ch]
                if (g != null)
                    for (row in 0 until 7) {
                        var col = 0
                        while (col < 5) {
                            if ((g[row] shr (4 - col)) and 1 == 0) {
                                col++
                                continue
                            }
                            var end = col
                            while (end + 1 < 5 && (g[row] shr (4 - end - 1)) and 1 == 1) end++
                            val u = u0 + col * px
                            val u1 = u0 + (end + 1) * px
                            val v = h + (size / 2 - (row + 1) * px) / sq
                            val ax = x + rx * u
                            val ay = y + ry * u
                            val bx = x + rx * u1
                            val by = y + ry * u1
                            m.quad(
                                StationSolid.P3(ax, ay, v),
                                StationSolid.P3(bx, by, v),
                                StationSolid.P3(bx, by, v + pz),
                                StationSolid.P3(ax, ay, v + pz),
                            )
                            col = end + 1
                        }
                    }
                u0 += adv
            }
        }

        /** A Swiss station clock: white face, dark rim, black hour/minute hands and SBB red seconds paddle. */
        fun clock(x: Double, y: Double, z: Double, ceilDz: Double?, fx: Double, fy: Double, sx: Double, sy: Double) {
            val r = if (ceilDz != null && ceilDz < 2.8) 0.32 else if (ceilDz != null) 0.38 else 0.4
            val cDz = if (ceilDz != null) min(3.0, max(2.15, ceilDz - r - 0.16)) else 3.0
            val rodTopDz = if (ceilDz != null) max(cDz + r + 0.06, ceilDz) else cDz + r + 0.6
            val c = up(z, cDz)
            m.color(0xFF5B6068.toInt(), 1f)
            obox(x, y, fx, fy, sx, sy, 0.05, 0.05, up(z, cDz + r), up(z, rodTopDz))
            val n = if (detail) 16 else 8
            fun rim(rr: Double, off: Double): List<StationSolid.P3> =
                (0 until n).map { k ->
                    val a = 2 * Math.PI * k / n
                    StationSolid.P3(
                        x + sx * cos(a) * rr + fx * off,
                        y + sy * cos(a) * rr + fy * off,
                        c + sin(a) * rr / sq,
                    )
                }
            m.color(0xFF2A2D33.toInt(), 1f)
            val back = rim(r + 0.04, -0.06)
            val front = rim(r + 0.04, 0.06)
            for (k in 0 until n) m.quad(back[k], back[(k + 1) % n], front[(k + 1) % n], front[k])
            for (face in listOf(1.0, -1.0)) {
                val off = 0.06 * face
                val outer = rim(r + 0.04, off)
                val inner = rim(r, off + 0.002 * face)
                m.color(0xFF2A2D33.toInt(), 1f)
                for (k in 0 until n) m.quad(outer[k], outer[(k + 1) % n], inner[(k + 1) % n], inner[k])
                m.color(0xFFF8F8F6.toInt(), 1f)
                val ctr = StationSolid.P3(x + fx * (off + 0.002 * face), y + fy * (off + 0.002 * face), c)
                for (k in 0 until n) m.tri(
                    ctr.x,
                    ctr.y,
                    ctr.z,
                    inner[k].x,
                    inner[k].y,
                    inner[k].z,
                    inner[(k + 1) % n].x,
                    inner[(k + 1) % n].y,
                    inner[(k + 1) % n].z,
                )
                if (!detail) continue
                val hx = x + fx * (off + 0.006 * face)
                val hy = y + fy * (off + 0.006 * face)
                val rx = -sx * face
                val ry = -sy * face
                m.color(0xFF16181C.toInt(), 1f)
                for ((ang, len, wd) in
                    listOf(
                        Triple(Math.toRadians(150.0), r * 0.62, 0.036),
                        Triple(Math.toRadians(30.0), r * 0.88, 0.026),
                    )) {
                    hand(hx, hy, c, rx, ry, ang, -0.06 * r, len, wd)
                }
                // iconic Swiss railway red seconds hand and round paddle disc
                val sx2 = x + fx * (off + 0.009 * face)
                val sy2 = y + fy * (off + 0.009 * face)
                val sAng = Math.toRadians(-32.0)
                m.color(0xFFD6151B.toInt(), 1f)
                hand(sx2, sy2, c, rx, ry, sAng, -0.22 * r, r * 0.68, 0.015)
                val px = sx2 + rx * cos(sAng) * (r * 0.66)
                val py = sy2 + ry * cos(sAng) * (r * 0.66)
                val pz = c + sin(sAng) * (r * 0.66) / sq
                val pr = r * 0.095
                for (k in 0 until 8) {
                    val a0 = 2 * Math.PI * k / 8
                    val a1 = 2 * Math.PI * (k + 1) / 8
                    m.tri(
                        px,
                        py,
                        pz,
                        px + rx * cos(a0) * pr,
                        py + ry * cos(a0) * pr,
                        pz + sin(a0) * pr / sq,
                        px + rx * cos(a1) * pr,
                        py + ry * cos(a1) * pr,
                        pz + sin(a1) * pr / sq,
                    )
                }
            }
        }

        private fun hand(
            hx: Double,
            hy: Double,
            c: Double,
            rx: Double,
            ry: Double,
            ang: Double,
            tail: Double,
            len: Double,
            wd: Double,
        ) {
            val ux = cos(ang)
            val uz = sin(ang)
            val wx = -uz * wd / 2
            val wz = ux * wd / 2
            m.quad(
                StationSolid.P3(hx + rx * (ux * tail + wx), hy + ry * (ux * tail + wx), c + (uz * tail + wz) / sq),
                StationSolid.P3(hx + rx * (ux * len + wx), hy + ry * (ux * len + wx), c + (uz * len + wz) / sq),
                StationSolid.P3(hx + rx * (ux * len - wx), hy + ry * (ux * len - wx), c + (uz * len - wz) / sq),
                StationSolid.P3(hx + rx * (ux * tail - wx), hy + ry * (ux * tail - wx), c + (uz * tail - wz) / sq),
            )
        }

        /** A ticket machine: a red SBB cabinet with touchscreen and payment bezel. */
        fun machine(x: Double, y: Double, z: Double, fx: Double, fy: Double, sx: Double, sy: Double) {
            m.color(0xFFD6151B.toInt(), 1f)
            obox(x, y, fx, fy, sx, sy, 0.72, 0.42, z, up(z, 1.75))
            if (!detail) return
            m.color(0xFF1B2230.toInt(), 1f)
            for (face in listOf(1.0, -1.0)) {
                obox(
                    x + fx * face * 0.215,
                    y + fy * face * 0.215,
                    fx,
                    fy,
                    sx,
                    sy,
                    0.44,
                    0.012,
                    up(z, 1.05),
                    up(z, 1.45),
                )
            }
            m.color(0xFFE8E8E4.toInt(), 1f)
            for (face in listOf(1.0, -1.0)) {
                obox(
                    x + fx * face * 0.215,
                    y + fy * face * 0.215,
                    fx,
                    fy,
                    sx,
                    sy,
                    0.30,
                    0.012,
                    up(z, 0.78),
                    up(z, 0.90),
                )
            }
        }

        /** The meeting point: a white cube with a red band on a post. */
        fun meeting(x: Double, y: Double, z: Double, ceilDz: Double?) {
            val topDz = if (ceilDz != null) min(3.1, max(2.3, ceilDz - 0.1)) else 3.1
            val postDz = topDz - 0.8
            m.color(0xFF5B6068.toInt(), 1f)
            m.box(x, y, 0.1, 0.1, z, up(z, postDz))
            m.color(0xFFF5F5F2.toInt(), 1f)
            m.box(x, y, 0.8, 0.8, up(z, postDz), up(z, postDz + 0.3))
            m.box(x, y, 0.8, 0.8, up(z, postDz + 0.55), up(z, topDz))
            m.color(0xFFD6151B.toInt(), 1f)
            m.box(x, y, 0.81, 0.81, up(z, postDz + 0.3), up(z, postDz + 0.55))
        }
    }

    /** 5×7 dots, one row a number (bit 4 the left column). */
    private val FONT: Map<Char, IntArray> =
        mapOf(
            'A' to intArrayOf(0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11),
            'B' to intArrayOf(0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E),
            'C' to intArrayOf(0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E),
            'D' to intArrayOf(0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E),
            'E' to intArrayOf(0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F),
            'F' to intArrayOf(0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10),
            'G' to intArrayOf(0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F),
            'H' to intArrayOf(0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11),
            'I' to intArrayOf(0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E),
            'J' to intArrayOf(0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C),
            'K' to intArrayOf(0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11),
            'L' to intArrayOf(0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F),
            'M' to intArrayOf(0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11),
            'N' to intArrayOf(0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11),
            'O' to intArrayOf(0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E),
            'P' to intArrayOf(0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10),
            'Q' to intArrayOf(0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D),
            'R' to intArrayOf(0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11),
            'S' to intArrayOf(0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E),
            'T' to intArrayOf(0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04),
            'U' to intArrayOf(0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E),
            'V' to intArrayOf(0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04),
            'W' to intArrayOf(0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0A),
            'X' to intArrayOf(0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11),
            'Y' to intArrayOf(0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04),
            'Z' to intArrayOf(0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F),
            '0' to intArrayOf(0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E),
            '1' to intArrayOf(0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E),
            '2' to intArrayOf(0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F),
            '3' to intArrayOf(0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E),
            '4' to intArrayOf(0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02),
            '5' to intArrayOf(0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E),
            '6' to intArrayOf(0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E),
            '7' to intArrayOf(0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08),
            '8' to intArrayOf(0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E),
            '9' to intArrayOf(0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C),
            '|' to intArrayOf(0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04),
        )
}
