package app.omniroute.santiago.bridges

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * A measured bridge made into triangles and lines, as the web's bridge-3d.ts meshOf() draws one: a slab 1.5 m thick at
 * the deck's height, run on into the land at an end on solid ground, piers where it is over 4 m above the ground, and
 * by its structure arches, a truss, or towers with cables. Pure: the ground and the world frame are given.
 */

/** Real ground height (m over the sea, not exaggerated) at a point, or null where its terrain has not come in. */
fun interface BridgeGround {
    fun metres(lon: Double, lat: Double): Double?
}

/** The viewer's world: x east and y north (world units) of a point, and world units per real metre at a latitude. */
interface BridgeFrame {
    fun x(lon: Double): Double

    fun y(lat: Double): Double

    fun stretch(lat: Double): Double
}

/**
 * A bridge's drawable shape in world units around the frame's origin. [triangles]: x, y, z, nx, ny, nz per vertex,
 * three vertices a triangle; [lines]: x, y, z per vertex, two a line (a truss's members, cables). [partial]: some
 * ground under it had not come in; build it again when more terrain arrives.
 */
class BridgeMesh(
    val bridgeId: Int,
    val triangles: FloatArray,
    val lines: FloatArray,
    val partial: Boolean,
    /**
     * The deck (m over the sea, real metres) this mesh was cut from; null for a mesh not made by [BridgeMeshes.build].
     */
    val deck: DeckProfile? = null,
) {
    val triangleVertices
        get() = triangles.size / 6

    val lineVertices
        get() = lines.size / 3

    val bytes
        get() = (triangles.size + lines.size) * 4L
}

/** The deck height (m) along a bridge after it is set on the ground, and which of its ends lie on it. */
class DeckProfile(val solidA: Boolean, val solidB: Boolean, val partial: Boolean, private val f: (Double) -> Double) {
    fun at(s: Double) = f(s)
}

object BridgeMeshes {
    /**
     * Deck thickness; piers where the deck is this high over the ground, about every PIER_EVERY m (none under
     * PIER_MIN_LEN), PIER_M long.
     */
    private const val DECK_M = 1.5
    private const val PIER_MIN_H = 4.0
    private const val PIER_EVERY = 20.0
    private const val PIER_MIN_LEN = 12.0
    private const val PIER_M = 2.5
    private const val ARCH_PIER_M = 4.0
    private const val CROWN_M = 1.5
    private const val ARCH_K = 8
    private const val TRUSS_SPAN_M = 40.0
    private const val HANGER_M = 10.0
    private const val LEG_M = 1.5
    /**
     * At a solid end the deck runs END_M into the land, its top to END_TOP under the ground, its underside and the
     * piers' feet to SINK.
     */
    private const val END_M = 8.0
    private const val END_TOP = 3.0
    private const val SINK = 6.0
    /** The deck never under the ground: CLEAR_M over it at least, looked at every FLOOR_EVERY m. */
    private const val CLEAR_M = 0.5
    private const val FLOOR_EVERY = 5.0

    /**
     * An end is on solid ground when the ground there is within this of the measured deck (m). Android-only: the web
     * knows its ends from the base map (tunnels, data edges); here, only the measured line and the elevation model are
     * there, so an end high over the ground, or under it at a tunnel's mouth, keeps its measured height.
     */
    const val END_GROUND_M = 3.0

    /** Caps per bridge, so one odd bridge cannot take the memory of all. */
    const val MAX_FLOATS_PER_BRIDGE = 300_000

    /**
     * The deck heights (m) along [b]: its measured heights, shifted at an end on solid ground onto the ground there
     * (going to no shift toward an end that is not), and never under [CLEAR_M] over the ground.
     */
    fun profile(b: RealBridge, ground: BridgeGround): DeckProfile {
        val last = b.size - 1
        val gA = ground.metres(b.lon[0], b.lat[0])
        val gB = ground.metres(b.lon[last], b.lat[last])
        val solidA = gA != null && abs(gA - b.deck[0]) <= END_GROUND_M
        val solidB = gB != null && abs(gB - b.deck[last]) <= END_GROUND_M
        val shiftA = if (solidA) gA - b.deck[0] else 0.0
        val shiftB = if (solidB) gB - b.deck[last] else 0.0
        val len = b.length
        val n = min(400, max(1, ceil(len / FLOOR_EVERY).toInt()))
        val xs = ArrayList<Double>(n + 1)
        val ys = ArrayList<Double>(n + 1)
        var partial = gA == null || gB == null
        for (i in 0..n) {
            val s = len * i / n
            val (lon, lat) = pointAt(b, s)
            val g = ground.metres(lon, lat)
            if (g == null || !g.isFinite()) {
                partial = true
                continue
            }
            xs += s
            ys += g + CLEAR_M
        }
        val fx = xs.toDoubleArray()
        val fy = ys.toDoubleArray()
        val floor: (Double) -> Double =
            if (fx.isEmpty()) { _ -> Double.NEGATIVE_INFINITY } else { s -> interp(fx, fy, s) }
        return DeckProfile(solidA, solidB, partial) { s ->
            val t = if (len > 0) (s / len).coerceIn(0.0, 1.0) else 0.0
            max(b.deckAt(s) + shiftA + (shiftB - shiftA) * t, floor(s))
        }
    }

    private fun pointAt(b: RealBridge, s: Double): Pair<Double, Double> {
        val (q, t) = pieceAt(b.along, s)
        return Pair(b.lon[q] + (b.lon[q + 1] - b.lon[q]) * t, b.lat[q] + (b.lat[q + 1] - b.lat[q]) * t)
    }

    /** The piece s m along lies on, and how far along it (0–1). */
    private fun pieceAt(along: DoubleArray, s: Double): Pair<Int, Double> {
        val last = along.size - 1
        var q = 0
        while (q + 1 < last && along[q + 1] < s) q++
        val d = along[q + 1] - along[q]
        return Pair(q, if (d > 0) ((s - along[q]) / d).coerceIn(0.0, 1.0) else 0.0)
    }

    /** [b]'s mesh in [frame]'s world units; null when it is too odd to draw (no length, a mesh over the cap). */
    fun build(b: RealBridge, ground: BridgeGround, frame: BridgeFrame): BridgeMesh? {
        if (b.size < 2 || !(b.length > 0.5)) return null
        val deck = profile(b, ground)
        var partial = deck.partial
        val st = b.structure ?: BridgeStructure.BEAM
        val lon0 = b.lon[0]
        val lat0 = b.lat[0]
        val kx = cos(lat0 * PI / 180) * M_PER_DEG
        val k = frame.stretch(lat0)
        val wx0 = frame.x(lon0)
        val wy0 = frame.y(lat0)
        val last = b.size - 1
        val along = b.along
        val len = along[last]
        val half = deckWidth(b.cls) / 2
        val X = DoubleArray(b.size) { (b.lon[it] - lon0) * kx }
        val Y = DoubleArray(b.size) { (b.lat[it] - lat0) * M_PER_DEG }
        val groundXY = { x: Double, y: Double ->
            ground.metres(lon0 + x / kx, lat0 + y / M_PER_DEG).also { if (it == null) partial = true }
        }
        fun dir(j: Int): DoubleArray {
            val dx = X[j + 1] - X[j]
            val dy = Y[j + 1] - Y[j]
            val l = hypot(dx, dy).takeIf { it > 0 } ?: 1.0
            return doubleArrayOf(dx / l, dy / l)
        }
        fun xyAt(s: Double): DoubleArray {
            val (q, t) = pieceAt(along, s)
            return doubleArrayOf(X[q] + (X[q + 1] - X[q]) * t, Y[q] + (Y[q + 1] - Y[q]) * t)
        }
        fun groundAtS(s: Double): Double? {
            val p = xyAt(s)
            return groundXY(p[0], p[1])
        }
        fun groundOr(s: Double, z: Double) = groundAtS(s) ?: z
        fun under(s: Double) = deck.at(s) - DECK_M
        val cable = st == BridgeStructure.SUSPENSION || st == BridgeStructure.CABLE_STAYED
        val towers = if (cable) BridgeShapes.towersOf(st, len) else DoubleArray(0)
        val trussH = if (b.rail) 5.0 else 4.0
        val supports =
            when {
                cable -> doubleArrayOf(0.0, len)
                st == BridgeStructure.ARCH -> BridgeShapes.nodesOf(doubleArrayOf(0.0, len), PIER_EVERY)
                st == BridgeStructure.TRUSS -> BridgeShapes.nodesOf(doubleArrayOf(0.0, len), TRUSS_SPAN_M)
                len >= PIER_MIN_LEN -> BridgeShapes.nodesOf(doubleArrayOf(0.0, len), PIER_EVERY, 2)
                else -> DoubleArray(0)
            }
        val nodes =
            when {
                cable -> BridgeShapes.nodesOf(doubleArrayOf(0.0, *towers, len), HANGER_M)
                st == BridgeStructure.TRUSS -> BridgeShapes.nodesOf(supports, trussH)
                else -> supports
            }
        val out = Builder(wx0, wy0, k)

        // the deck: a cross-section at its own points and between its supports, mitred at a bend (at most twice as
        // wide)
        val marks = along.toMutableList()
        for (i in 1 until nodes.size) {
            val s = (nodes[i - 1] + nodes[i]) / 2
            if (along.all { abs(it - s) >= 0.5 }) marks += s
        }
        marks.sort()
        class Mark(val x: Double, val y: Double, val ox: Double, val oy: Double, val top: Double, val bot: Double)
        val rings = ArrayList<Mark>(marks.size + 2)
        for (s in marks) {
            val (j, t) = pieceAt(along, s)
            val u = dir(j)
            var lx = -u[1]
            var ly = u[0]
            val v = if (t == 0.0) j else if (t == 1.0) j + 1 else -1
            if (v in 1 until last) {
                val a = dir(v - 1)
                val c = dir(v)
                val mx = -a[1] - c[1]
                val my = a[0] + c[0]
                val ml = hypot(mx, my)
                if (ml > 1e-9) {
                    val cc = max(0.5, (mx * -a[1] + my * a[0]) / ml)
                    lx = mx / ml / cc
                    ly = my / ml / cc
                }
            }
            val p = xyAt(s)
            val top = deck.at(s)
            rings += Mark(p[0], p[1], lx * half, ly * half, top, top - DECK_M)
        }
        // at an end on solid ground, on into the land: its top and underside down under the ground END_M further
        fun into(end: Mark, ux: Double, uy: Double): Mark? {
            val x = end.x + ux * END_M
            val y = end.y + uy * END_M
            val g = groundXY(x, y) ?: return null
            return Mark(x, y, end.ox, end.oy, min(end.top, g) - END_TOP, min(end.bot, g) - SINK)
        }
        val d0 = dir(0)
        val dl = dir(last - 1)
        if (deck.solidA) into(rings.first(), -d0[0], -d0[1])?.let { rings.add(0, it) }
        if (deck.solidB) into(rings.last(), dl[0], dl[1])?.let { rings += it }
        fun L(r: Mark, z: Double) = doubleArrayOf(r.x + r.ox, r.y + r.oy, z)
        fun R(r: Mark, z: Double) = doubleArrayOf(r.x - r.ox, r.y - r.oy, z)
        for (i in 1 until rings.size) {
            val a = rings[i - 1]
            val c = rings[i]
            out.quad(L(a, a.top), R(a, a.top), R(c, c.top), L(c, c.top))
            out.quad(R(a, a.bot), L(a, a.bot), L(c, c.bot), R(c, c.bot))
            out.quad(L(a, a.bot), L(a, a.top), L(c, c.top), L(c, c.bot))
            out.quad(R(a, a.top), R(a, a.bot), R(c, c.bot), R(c, c.top))
        }
        rings.first().let { r -> out.quad(R(r, r.bot), R(r, r.top), L(r, r.top), L(r, r.bot)) }
        rings.last().let { r -> out.quad(L(r, r.bot), L(r, r.top), R(r, r.top), R(r, r.bot)) }

        /** A box standing at x, y, half [a] along (ux, uy) and half [c] across, from [foot] to [top]. */
        fun box(x: Double, y: Double, ux: Double, uy: Double, a: Double, c: Double, top: Double, foot: Double) {
            fun P(i: Int, j: Int, z: Double) =
                doubleArrayOf(x + ux * a * i - uy * c * j, y + uy * a * i + ux * c * j, z)
            for (e in
                arrayOf(
                    intArrayOf(-1, -1, 1, -1),
                    intArrayOf(1, -1, 1, 1),
                    intArrayOf(1, 1, -1, 1),
                    intArrayOf(-1, 1, -1, -1),
                )) out.quad(P(e[0], e[1], foot), P(e[2], e[3], foot), P(e[2], e[3], top), P(e[0], e[1], top))
            out.quad(P(-1, -1, top), P(1, -1, top), P(1, 1, top), P(-1, 1, top))
        }

        // an arch bridge: each span's arch by its springing (null: on beams there), where the deck is high enough
        val foot = supports.map { groundAtS(it) }
        val spring = ArrayList<Double?>()
        fun pierHalf(p: Int) = if (p > 0 && p < supports.size - 1) ARCH_PIER_M / 2 else 0.0
        if (st == BridgeStructure.ARCH)
            for (j in 0 until supports.size - 1) {
                val s0 = supports[j]
                val s1 = supports[j + 1]
                val ha = pierHalf(j)
                val hb = pierHalf(j + 1)
                val crown = min(under(s0), under(s1)) - CROWN_M
                val mid = groundAtS((s0 + s1) / 2)
                val f0 = foot[j]
                val f1 = foot[j + 1]
                val r =
                    if (mid != null && f0 != null && f1 != null)
                        BridgeShapes.archRise(
                            s1 - s0 - ha - hb,
                            crown - maxOf(mid, if (ha > 0) f0 else mid, if (hb > 0) f1 else mid),
                        )
                    else null
                spring +=
                    if (r != null && (ha > 0 || f0!! >= crown - r - 1) && (hb > 0 || f1!! >= crown - r - 1)) crown - r
                    else null
            }
        fun topAt(p: Int): Double {
            val a = spring.getOrNull(p - 1)
            val c = spring.getOrNull(p)
            return if (a != null && c != null) max(a, c) else under(supports[p])
        }
        // the piers: by an arch a wall as wide as the deck; else where the deck is high over the ground
        for (p in 1 until supports.size - 1) {
            val s = supports[p]
            val f = foot[p] ?: continue
            val wall = spring.getOrNull(p - 1) != null || spring.getOrNull(p) != null
            if (!wall && deck.at(s) - f <= PIER_MIN_H) continue
            val xy = xyAt(s)
            val u = dir(pieceAt(along, s).first)
            box(
                xy[0],
                xy[1],
                u[0],
                u[1],
                (if (wall) ARCH_PIER_M else PIER_M) / 2,
                if (wall) half else max(0.5, half - 0.5),
                topAt(p),
                f - SINK,
            )
        }
        for (j in spring.indices) {
            val z0 = spring[j] ?: continue
            val s0 = supports[j]
            val s1 = supports[j + 1]
            val ls = s1 - s0
            val ha = pierHalf(j)
            val hb = pierHalf(j + 1)
            val A = xyAt(s0)
            val B = xyAt(s1)
            val l = hypot(B[0] - A[0], B[1] - A[1]).takeIf { it > 0 } ?: 1.0
            val ux = (B[0] - A[0]) / l
            val uy = (B[1] - A[1]) / l
            val curve =
                BridgeShapes.archCurve(ls - ha - hb, min(under(s0), under(s1)) - CROWN_M - z0, ARCH_K).map {
                    doubleArrayOf(ha + it[0], z0 + it[1])
                }
            val low =
                listOf(doubleArrayOf(0.0, topAt(j)), doubleArrayOf(ha, topAt(j))) +
                    curve +
                    listOf(doubleArrayOf(ls - hb, topAt(j + 1)), doubleArrayOf(ls, topAt(j + 1)))
            fun at(u: Double, z: Double, side: Int) =
                doubleArrayOf(
                    A[0] + (B[0] - A[0]) * (u / ls) - uy * half * side,
                    A[1] + (B[1] - A[1]) * (u / ls) + ux * half * side,
                    z,
                )
            for (side in intArrayOf(1, -1)) for (i in 1 until low.size) {
                val u0 = low[i - 1][0]
                val zb0 = low[i - 1][1]
                val u1 = low[i][0]
                val zb1 = low[i][1]
                if (side == 1)
                    out.quad(
                        at(u0, under(s0 + u0), side),
                        at(u0, zb0, side),
                        at(u1, zb1, side),
                        at(u1, under(s0 + u1), side),
                    )
                else
                    out.quad(
                        at(u0, under(s0 + u0), side),
                        at(u1, under(s0 + u1), side),
                        at(u1, zb1, side),
                        at(u0, zb0, side),
                    )
            }
            for (i in 1 until curve.size) {
                val u0 = curve[i - 1][0]
                val zc0 = curve[i - 1][1]
                val u1 = curve[i][0]
                val zc1 = curve[i][1]
                out.quad(at(u0, zc0, 1), at(u1, zc1, 1), at(u1, zc1, -1), at(u0, zc0, -1))
            }
        }

        /** A point s m along on the deck's left (1) or right (−1) edge, h m over the deck. */
        fun edge(s: Double, side: Int, h: Double): DoubleArray {
            val xy = xyAt(s)
            val u = dir(pieceAt(along, s).first)
            return doubleArrayOf(xy[0] - u[1] * half * side, xy[1] + u[0] * half * side, deck.at(s) + h)
        }
        if (cable) {
            val top = BridgeShapes.towerHeight(st, len, towers)
            for (t in towers) {
                val c = xyAt(t)
                val u = dir(pieceAt(along, t).first)
                val g = groundAtS(t)
                val a = LEG_M / 2
                for (side in intArrayOf(1, -1)) {
                    val o = (half + LEG_M / 2) * side
                    val feet = if (g != null && g < under(t)) g - SINK else under(t)
                    box(c[0] - u[1] * o, c[1] + u[0] * o, u[0], u[1], a, a, deck.at(t) + top + 0.5, feet)
                }
            }
            for (side in intArrayOf(1, -1)) for (i in nodes.indices) {
                val at = nodes[i]
                if (st == BridgeStructure.SUSPENSION) {
                    if (i + 1 == nodes.size) break
                    val h = BridgeShapes.cableZ(at, len, towers, top)
                    out.line(
                        edge(at, side, h),
                        edge(nodes[i + 1], side, BridgeShapes.cableZ(nodes[i + 1], len, towers, top)),
                    )
                    if (h > 0.5 && towers.none { it == at }) out.line(edge(at, side, 0.0), edge(at, side, h))
                } else if (towers.none { it == at }) {
                    val t = towers.minBy { abs(it - at) }
                    out.line(edge(t, side, top), edge(at, side, 0.0))
                }
            }
        }
        if (st == BridgeStructure.TRUSS)
            for (side in intArrayOf(1, -1)) for (j in 0 until supports.size - 1) {
                val s0 = supports[j]
                val s1 = supports[j + 1]
                val ns = nodes.filter { it in s0..s1 }
                for (i in 0 until ns.size - 1) {
                    val a = ns[i]
                    val c = ns[i + 1]
                    val down = a + c < s0 + s1
                    out.line(edge(a, side, 0.0), edge(a, side, trussH))
                    out.line(edge(a, side, trussH), edge(c, side, trussH))
                    out.line(edge(a, side, if (down) trussH else 0.0), edge(c, side, if (down) 0.0 else trussH))
                    if (i + 2 == ns.size) out.line(edge(c, side, 0.0), edge(c, side, trussH))
                }
            }
        if (out.floats > MAX_FLOATS_PER_BRIDGE) return null
        return BridgeMesh(b.id, out.tris.toArray(), out.lin.toArray(), partial, deck)
    }

    /**
     * Collects vertices in metres (east, north, up from the sea) and writes them in world units round the frame's
     * origin.
     */
    private class Builder(val wx0: Double, val wy0: Double, val k: Double) {
        val tris = Floats()
        val lin = Floats()
        val floats
            get() = tris.size + lin.size

        fun quad(a: DoubleArray, b: DoubleArray, c: DoubleArray, d: DoubleArray) {
            if (floats > MAX_FLOATS_PER_BRIDGE) return
            // the quad's normal (counter-clockwise seen from outside), from its diagonals
            val ex = c[0] - a[0]
            val ey = c[1] - a[1]
            val ez = c[2] - a[2]
            val fx = d[0] - b[0]
            val fy = d[1] - b[1]
            val fz = d[2] - b[2]
            var nx = ey * fz - ez * fy
            var ny = ez * fx - ex * fz
            var nz = ex * fy - ey * fx
            val nl = kotlin.math.sqrt(nx * nx + ny * ny + nz * nz)
            if (nl > 1e-12) {
                nx /= nl
                ny /= nl
                nz /= nl
            } else {
                nx = 0.0
                ny = 0.0
                nz = 1.0
            }
            for (v in arrayOf(a, b, c, a, c, d)) {
                if (!v[2].isFinite()) return
            }
            for (v in arrayOf(a, b, c, a, c, d)) {
                tris.add(wx0 + v[0] * k)
                tris.add(wy0 + v[1] * k)
                tris.add(v[2] * k)
                tris.add(nx)
                tris.add(ny)
                tris.add(nz)
            }
        }

        fun line(a: DoubleArray, b: DoubleArray) {
            if (floats > MAX_FLOATS_PER_BRIDGE || !a[2].isFinite() || !b[2].isFinite()) return
            for (v in arrayOf(a, b)) {
                lin.add(wx0 + v[0] * k)
                lin.add(wy0 + v[1] * k)
                lin.add(v[2] * k)
            }
        }
    }

    private class Floats {
        private var a = FloatArray(256)
        var size = 0
            private set

        fun add(v: Double) {
            if (size == a.size) a = a.copyOf(a.size * 2)
            a[size++] = v.toFloat()
        }

        fun toArray() = a.copyOf(size)
    }
}
