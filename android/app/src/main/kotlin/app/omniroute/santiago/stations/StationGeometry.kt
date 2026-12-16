package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** The colours of the 3D view (ARGB), one set for light and one for dark. */
data class StationPalette(
    val background: Int, val floor: Int, val floorEdge: Int, val platform: Int, val wall: Int, val glass: Int,
    val shop: Int, val food: Int, val service: Int, val lift: Int, val escUp: Int, val escDown: Int, val stairs: Int,
    val track: Int, val rail: Int, val shell: Int, val route: Int, val routeDone: Int, val routeStep: Int,
    val start: Int, val end: Int, val walker: Int,
    /** Where you are: the puck. */
    val here: Int = 0xFF1A73E8.toInt(),
) {
    companion object {
        val LIGHT = StationPalette(
            background = 0xFFF3F1EC.toInt(), floor = 0xFFE4E0D8.toInt(), floorEdge = 0xFFB9B3A8.toInt(), platform = 0xFFD3DCE6.toInt(),
            wall = 0x8C9A968E.toInt(), glass = 0x2E2E4A7A, shop = 0x8CE39A4B.toInt(), food = 0x8CD9738A.toInt(), service = 0x806C86B8.toInt(),
            lift = 0x502E4A7A, escUp = 0xFF2E4A7A.toInt(), escDown = 0xFFD9822B.toInt(), stairs = 0xFF9C958A.toInt(),
            track = 0xFF8A847A.toInt(), rail = 0xFF5B5750.toInt(), shell = 0x22807A70, route = 0xFFD6293D.toInt(),
            routeDone = 0xFF9E8F8F.toInt(), routeStep = 0xFFFF4757.toInt(), start = 0xFF1E8E5A.toInt(), end = 0xFFD6293D.toInt(), walker = 0xFF1B1B1F.toInt(),
        )
        val DARK = StationPalette(
            background = 0xFF141518.toInt(), floor = 0xFF3A3D44.toInt(), floorEdge = 0xFF24262B.toInt(), platform = 0xFF3F4C5C.toInt(),
            wall = 0x8C8B8F99.toInt(), glass = 0x3A9BB4E0, shop = 0x8CC9823F.toInt(), food = 0x8CC0647A.toInt(), service = 0x807C96C8.toInt(),
            lift = 0x609BB4E0, escUp = 0xFF7EA2E0.toInt(), escDown = 0xFFF0A04B.toInt(), stairs = 0xFF8D8A84.toInt(),
            track = 0xFF55524D.toInt(), rail = 0xFF8E8A82.toInt(), shell = 0x22C8C4BC, route = 0xFFFF5A6A.toInt(),
            routeDone = 0xFF8A7C7E.toInt(), routeStep = 0xFFFF8A95.toInt(), start = 0xFF4FD195.toInt(), end = 0xFFFF5A6A.toInt(), walker = 0xFFF5F5F7.toInt(),
        )
    }
}

/**
 * Triangles for the GPU, 12 floats a vertex: position (x, height, −y in metres, not stretched), normal, colour (rgba
 * 0…1), and the range of levels the piece belongs to (for the floor filter).
 */
class MeshData(val data: FloatArray, val vertexCount: Int) {
    companion object {
        const val STRIDE = 12
        val EMPTY = MeshData(FloatArray(0), 0)
    }
}

/**
 * A flat polygon with holes, drawn with the stencil buffer (even-odd: the fan from one corner over every ring, then a
 * cover rectangle where the stencil is set), so floors keep their wells and courtyards without triangulating them.
 */
class Fill(val fanFirst: Int, val fanCount: Int, val coverFirst: Int, val levelLo: Float, val levelHi: Float, val alpha: Float, val pushedBack: Boolean)

/** A label in world metres (x east, z height in metres, −y), with its level. */
class SceneLabel(val text: String, val kind: String, val x: Double, val y: Double, val z: Double, val level: Double)

/** Everything the renderer draws of a station, built once off the main thread. */
class StationScene(
    val main: MeshData,
    val shell: MeshData,
    val fillData: FloatArray,
    val fills: List<Fill>,
    val labels: List<SceneLabel>,
    /** minX, minY(height), minZ, maxX, maxY, maxZ in world metres (unstretched). */
    val box: DoubleArray,
)

internal class MeshBuilder(capacity: Int = 1 shl 14) {
    private var d = FloatArray(capacity * MeshData.STRIDE)
    var count = 0; private set
    var r = 1f; var g = 1f; var b = 1f; var a = 1f
    var lo = 0f; var hi = 0f

    fun color(argb: Int, alpha: Float? = null) {
        a = alpha ?: (((argb ushr 24) and 0xFF) / 255f)
        r = ((argb shr 16) and 0xFF) / 255f; g = ((argb shr 8) and 0xFF) / 255f; b = (argb and 0xFF) / 255f
    }

    fun levels(l0: Double, l1: Double = l0) { lo = min(l0, l1).toFloat(); hi = max(l0, l1).toFloat() }

    fun vertex(x: Double, y: Double, z: Double, nx: Float, ny: Float, nz: Float) {
        if ((count + 1) * MeshData.STRIDE > d.size) d = d.copyOf(d.size * 2)
        var o = count * MeshData.STRIDE
        d[o++] = x.toFloat(); d[o++] = y.toFloat(); d[o++] = z.toFloat()
        d[o++] = nx; d[o++] = ny; d[o++] = nz
        d[o++] = r; d[o++] = g; d[o++] = b; d[o++] = a
        d[o++] = lo; d[o] = hi
        count++
    }

    /** A triangle in model terms: (x east, y north, h height in metres). */
    fun tri(ax: Double, ay: Double, ah: Double, bx: Double, by: Double, bh: Double, cx: Double, cy: Double, ch: Double) {
        // world: (x, h, −y)
        val ux = bx - ax; val uy = bh - ah; val uz = -(by - ay)
        val vx = cx - ax; val vy = ch - ah; val vz = -(cy - ay)
        var nx = uy * vz - uz * vy; var ny = uz * vx - ux * vz; var nz = ux * vy - uy * vx
        val l = sqrt(nx * nx + ny * ny + nz * nz)
        if (l < 1e-12) return
        nx /= l; ny /= l; nz /= l
        vertex(ax, ah, -ay, nx.toFloat(), ny.toFloat(), nz.toFloat())
        vertex(bx, bh, -by, nx.toFloat(), ny.toFloat(), nz.toFloat())
        vertex(cx, ch, -cy, nx.toFloat(), ny.toFloat(), nz.toFloat())
    }

    fun quad(a: StationSolid.P3, b: StationSolid.P3, c: StationSolid.P3, e: StationSolid.P3) {
        tri(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z)
        tri(a.x, a.y, a.z, c.x, c.y, c.z, e.x, e.y, e.z)
    }

    /** A vertical band along a polyline from h0 to h1. */
    fun wall(line: List<XY>, h0: Double, h1: Double, closed: Boolean = false) {
        val n = line.size
        val m = if (closed) n else n - 1
        for (i in 0 until m) {
            val p = line[i]; val q = line[(i + 1) % n]
            if (hypot(q.x - p.x, q.y - p.y) < 1e-4) continue
            quad(StationSolid.P3(p.x, p.y, h0), StationSolid.P3(q.x, q.y, h0), StationSolid.P3(q.x, q.y, h1), StationSolid.P3(p.x, p.y, h1))
        }
    }

    /** A flat polygon (no holes) at height h, triangulated. */
    fun flat(ring: List<XY>, h: Double) {
        val t = StationGeometry.triangulate(ring)
        var i = 0
        while (i + 2 < t.size) {
            val p = ring[t[i]]; val q = ring[t[i + 1]]; val s = ring[t[i + 2]]
            // facing up whatever the ring's turn
            val cross = (q.x - p.x) * (s.y - p.y) - (s.x - p.x) * (q.y - p.y)
            if (cross >= 0) tri(p.x, p.y, h, q.x, q.y, h, s.x, s.y, h) else tri(p.x, p.y, h, s.x, s.y, h, q.x, q.y, h)
            i += 3
        }
    }

    fun prism(ring: List<XY>, h0: Double, h1: Double) {
        if (ring.size < 3) return
        wall(ring, h0, h1, closed = true)
        flat(ring, h1)
    }

    fun box(cx: Double, cy: Double, w: Double, dpt: Double, h0: Double, h1: Double) {
        val r = listOf(XY(cx - w / 2, cy - dpt / 2), XY(cx + w / 2, cy - dpt / 2), XY(cx + w / 2, cy + dpt / 2), XY(cx - w / 2, cy + dpt / 2))
        prism(r, h0, h1)
        flat(r, h0)
    }

    /** A flat band of a width along a 3D polyline, lifted a little. */
    fun ribbon(path: List<StationSolid.P3>, width: Double, lift: Double = 0.0) {
        if (path.size < 2) return
        val hw = width / 2
        for (i in 1 until path.size) {
            val p = path[i - 1]; val q = path[i]
            val dx = q.x - p.x; val dy = q.y - p.y
            val l = hypot(dx, dy)
            if (l < 1e-4) continue
            val nx = -dy / l * hw; val ny = dx / l * hw
            quad(StationSolid.P3(p.x - nx, p.y - ny, p.z + lift), StationSolid.P3(q.x - nx, q.y - ny, q.z + lift),
                StationSolid.P3(q.x + nx, q.y + ny, q.z + lift), StationSolid.P3(p.x + nx, p.y + ny, p.z + lift))
        }
    }

    /** A square tube of half width hw along a segment (used for the route; vertical pieces too). */
    fun tube(p: StationSolid.P3, q: StationSolid.P3, hw: Double) {
        val dx = q.x - p.x; val dy = q.y - p.y; val dz = q.z - p.z
        val l = sqrt(dx * dx + dy * dy + dz * dz)
        if (l < 1e-4) return
        // side s ⟂ d in plan (or east for a vertical piece), u = d × s
        var sx = -dy; var sy = dx; var sz = 0.0
        val sl = hypot(sx, sy)
        if (sl < 1e-6) { sx = 1.0; sy = 0.0 } else { sx /= sl; sy /= sl }
        val ex = dx / l; val ey = dy / l; val ez = dz / l
        var ux = ey * sz - ez * sy; var uy = ez * sx - ex * sz; var uz = ex * sy - ey * sx
        val ul = sqrt(ux * ux + uy * uy + uz * uz).takeIf { it > 1e-9 } ?: 1.0
        ux /= ul; uy /= ul; uz /= ul
        fun c(o: StationSolid.P3, a: Double, b: Double) = StationSolid.P3(o.x + (sx * a + ux * b) * hw, o.y + (sy * a + uy * b) * hw, o.z + (sz * a + uz * b) * hw)
        val corners = listOf(1.0 to 1.0, -1.0 to 1.0, -1.0 to -1.0, 1.0 to -1.0)
        for (k in 0 until 4) {
            val (a0, b0) = corners[k]; val (a1, b1) = corners[(k + 1) % 4]
            quad(c(p, a0, b0), c(q, a0, b0), c(q, a1, b1), c(p, a1, b1))
        }
    }

    fun build(): MeshData = MeshData(d.copyOf(count * MeshData.STRIDE), count)
}

object StationGeometry {
    /** Ear clipping of a simple ring (no holes): triangle corner indices into the ring. Falls back to a fan when stuck. */
    fun triangulate(ring0: List<XY>): IntArray {
        var n = ring0.size
        if (n >= 2 && ring0[0] == ring0[n - 1]) n--
        if (n < 3) return IntArray(0)
        val ring = ring0
        if (n > 400) return IntArray((n - 2) * 3) { k -> if (k % 3 == 0) 0 else k / 3 + k % 3 }
        var area = 0.0
        for (i in 0 until n) { val p = ring[i]; val q = ring[(i + 1) % n]; area += p.x * q.y - q.x * p.y }
        val idx = if (area >= 0) MutableList(n) { it } else MutableList(n) { n - 1 - it }
        val out = ArrayList<Int>((n - 2) * 3)
        fun cross(a: XY, b: XY, c: XY) = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        fun inside(p: XY, a: XY, b: XY, c: XY) = cross(a, b, p) >= -1e-12 && cross(b, c, p) >= -1e-12 && cross(c, a, p) >= -1e-12
        var guard = 0
        var i = 0
        while (idx.size > 3 && guard < n * n + 10) {
            guard++
            val m = idx.size
            val ia = idx[(i + m - 1) % m]; val ib = idx[i % m]; val ic = idx[(i + 1) % m]
            val a = ring[ia]; val b = ring[ib]; val c = ring[ic]
            var ear = cross(a, b, c) > 1e-12
            if (ear) {
                for (k in idx) {
                    if (k == ia || k == ib || k == ic) continue
                    val p = ring[k]
                    if (p == a || p == b || p == c) continue
                    if (inside(p, a, b, c)) { ear = false; break }
                }
            }
            if (ear) {
                out.add(ia); out.add(ib); out.add(ic)
                idx.removeAt(i % m)
                i = max(0, i - 1)
            } else {
                i = (i + 1) % idx.size
                if (guard > n * n) break
            }
        }
        if (idx.size > 3) for (k in 1 until idx.size - 1) { out.add(idx[0]); out.add(idx[k]); out.add(idx[k + 1]) }
        else if (idx.size == 3) { out.add(idx[0]); out.add(idx[1]); out.add(idx[2]) }
        return out.toIntArray()
    }

    /** The station: floors (as stencil fills) with their kerbs, walls, rooms, stairs, escalators, lifts, tracks, labels. */
    fun build(solid: StationSolid, model: Station3D.Model, C: StationPalette, buildings: Boolean): StationScene {
        val mb = MeshBuilder(1 shl 16)
        val fb = MeshBuilder(1 shl 14)
        val fills = ArrayList<Fill>()
        val levels = solid.levels.ifEmpty { model.levels }
        fun nearest(z: Double) = levels.minByOrNull { abs(it.z - z) }?.id ?: 0.0
        fun snapLevel(l: Double) = levels.minByOrNull { abs(it.id - l) }?.id ?: Math.round(l).toDouble()
        var x0 = Double.POSITIVE_INFINITY; var y0 = Double.POSITIVE_INFINITY; var x1 = Double.NEGATIVE_INFINITY; var y1 = Double.NEGATIVE_INFINITY
        var z0 = Double.POSITIVE_INFINITY; var z1 = Double.NEGATIVE_INFINITY

        fun addFill(rings: List<List<XY>>, h: Double, level: Double, color: Int, pushedBack: Boolean) {
            val outer = rings.firstOrNull()?.takeIf { it.size >= 3 } ?: return
            fb.color(color); fb.levels(level)
            val first = fb.count
            val o = outer[0]
            var bx0 = Double.POSITIVE_INFINITY; var by0 = Double.POSITIVE_INFINITY; var bx1 = Double.NEGATIVE_INFINITY; var by1 = Double.NEGATIVE_INFINITY
            for (ring in rings) {
                if (ring.size < 3) continue
                for (i in ring.indices) {
                    val p = ring[i]; val q = ring[(i + 1) % ring.size]
                    fb.vertex(o.x, h, -o.y, 0f, 1f, 0f); fb.vertex(p.x, h, -p.y, 0f, 1f, 0f); fb.vertex(q.x, h, -q.y, 0f, 1f, 0f)
                    bx0 = min(bx0, p.x); bx1 = max(bx1, p.x); by0 = min(by0, p.y); by1 = max(by1, p.y)
                }
            }
            val fanCount = fb.count - first
            val cover = fb.count
            for ((px, py) in listOf(bx0 to by0, bx1 to by0, bx1 to by1, bx0 to by0, bx1 to by1, bx0 to by1)) fb.vertex(px, h, -py, 0f, 1f, 0f)
            fills.add(Fill(first, fanCount, cover, fb.lo, fb.hi, fb.a, pushedBack))
        }

        // floors and their edges
        for (s in solid.slabs) {
            val outer = s.rings.firstOrNull() ?: continue
            if (outer.size < 3) continue
            val lv = snapLevel(s.level)
            addFill(s.rings, s.z, lv, C.floor, pushedBack = true)
            mb.color(C.floorEdge); mb.levels(lv)
            for (r in s.rings) if (r.size >= 3) mb.wall(r, s.z - 0.35, s.z, closed = true)
            for (p in outer) { x0 = min(x0, p.x); x1 = max(x1, p.x); y0 = min(y0, p.y); y1 = max(y1, p.y) }
            z0 = min(z0, s.z); z1 = max(z1, s.z)
        }
        if (!x0.isFinite()) {
            val b = model.graph.nodes
            x0 = b.minOfOrNull { it.x } ?: -100.0; x1 = b.maxOfOrNull { it.x } ?: 100.0
            y0 = b.minOfOrNull { it.y } ?: -100.0; y1 = b.maxOfOrNull { it.y } ?: 100.0
            z0 = model.levels.minOfOrNull { it.z } ?: 0.0; z1 = model.levels.maxOfOrNull { it.z } ?: 0.0
        }
        // platforms, tinted over the floor
        for (a in model.areas) if (a.kind == Station3D.AreaKind.PLATFORM && a.ring.size >= 3) {
            addFill(listOf(a.ring) + a.holes, model.z(a.level) + 0.02, snapLevel(a.level), C.platform, pushedBack = false)
        }
        // walls, kerbs, railings
        for (w in solid.walls) if (w.line.size >= 2) {
            mb.levels(snapLevel(w.level))
            when (w.kind) {
                "edge" -> { mb.color(C.floorEdge); mb.wall(w.line, w.z, w.z + 0.25) }
                "rail" -> { mb.color(C.glass); mb.wall(w.line, w.z, w.z + 1.0) }
                else -> { mb.color(C.wall); mb.wall(w.line, w.z, w.z + 2.6) }
            }
        }
        // rooms and pins
        val labels = ArrayList<SceneLabel>()
        for (r in solid.rooms) if (r.ring.size >= 3) {
            mb.levels(snapLevel(r.level))
            mb.color(when (r.kind) { "food" -> C.food; "service", "toilets" -> C.service; else -> C.shop })
            mb.prism(r.ring, r.z, r.z + min(r.height, 2.6))
            if (r.name.isNotEmpty()) {
                val cx = r.ring.sumOf { it.x } / r.ring.size; val cy = r.ring.sumOf { it.y } / r.ring.size
                labels.add(SceneLabel(r.name, "room", cx, r.z + 2.9, -cy, snapLevel(r.level)))
            }
        }
        for (p in solid.pins) {
            mb.levels(snapLevel(p.level))
            mb.color(when (p.kind) { "food" -> C.food; "service", "toilets" -> C.service; else -> C.shop }, 1f)
            mb.box(p.x, p.y, 0.7, 0.7, p.z + 1.6, p.z + 2.3)
        }
        // stairs, escalators, ramps, lifts
        for (c in solid.connectors) {
            if (c.kind == "elevator") {
                val xy = c.xy ?: continue
                val lo = c.zs.minOrNull() ?: continue
                val hi = c.zs.maxOrNull() ?: continue
                mb.levels(nearest(lo), nearest(hi))
                mb.color(C.lift)
                mb.box(xy.x, xy.y, 1.8, 1.8, lo, hi + 2.4)
                mb.color(C.lift, 0.9f)
                for (z in c.zs) mb.box(xy.x, xy.y, 2.0, 2.0, z, z + 0.08)
                continue
            }
            if (c.pts.size < 2) continue
            val zs = c.pts.map { it.z }
            mb.levels(nearest(zs.min()), nearest(zs.max()))
            val w = max(1.0, c.width)
            when {
                c.kind == "escalator" -> {
                    mb.color(if (c.dir == "up") C.escUp else if (c.dir == "down") C.escDown else C.stairs)
                    mb.ribbon(c.pts, w, 0.05)
                    mb.color(C.glass)
                    for (i in 1 until c.pts.size) {
                        val a = c.pts[i - 1]; val b = c.pts[i]
                        val dx = b.x - a.x; val dy = b.y - a.y; val l = max(hypot(dx, dy), 1e-6)
                        for (s in listOf(-1.0, 1.0)) {
                            val ox = -dy / l * w / 2 * s; val oy = dx / l * w / 2 * s
                            mb.quad(StationSolid.P3(a.x + ox, a.y + oy, a.z), StationSolid.P3(b.x + ox, b.y + oy, b.z),
                                StationSolid.P3(b.x + ox, b.y + oy, b.z + 0.95), StationSolid.P3(a.x + ox, a.y + oy, a.z + 0.95))
                        }
                    }
                }
                c.kind == "stairs" && !c.steep -> { mb.color(C.stairs); stairs(mb, c, w) }
                else -> { mb.color(C.stairs); mb.ribbon(c.pts, w, 0.03) }
            }
        }
        // tracks: bed and rails
        for (t in solid.tracks) if (t.line.size >= 2) {
            mb.levels(nearest(t.z + 1.1))
            mb.color(C.track)
            mb.ribbon(t.line.map { StationSolid.P3(it.x, it.y, t.z) }, if (t.kind == "tram") 2.2 else 2.8)
            if (t.kind != "tram") {
                mb.color(C.rail)
                val gauge = if (t.kind == "narrow_gauge") 0.5 else 0.72
                for (s in listOf(-gauge, gauge)) mb.ribbon(offsetLine(t.line, s).map { StationSolid.P3(it.x, it.y, t.z + 0.18) }, 0.12)
            }
        }
        // labels: platforms, places, entrances (sectors come with the way)
        for (l in solid.labels) if (l.kind != "sector" && l.text.isNotEmpty()) {
            labels.add(SceneLabel(l.text, l.kind, l.x, l.z + if (l.kind == "platform") 2.2 else 3.2, -l.y, nearest(l.z)))
        }
        // the buildings round it, faint
        val sb = MeshBuilder(1 shl 12)
        if (buildings) {
            sb.color(C.shell); sb.levels(-1000.0)
            for (s in solid.shell) if (s.kind == "building" && s.ring.size >= 3) sb.prism(s.ring, s.base, s.top)
        }
        val box = doubleArrayOf(x0, z0, -y1, x1, z1 + 3, -y0)
        return StationScene(mb.build(), sb.build(), fb.build().data, fills, labels, box)
    }

    /** Stairs as a solid flight: each step a tread and a riser, strings along both sides. */
    private fun stairs(m: MeshBuilder, c: StationSolid.Connector, w: Double) {
        val rise = abs(c.pts.last().z - c.pts.first().z)
        val total = max(1, min(c.steps ?: ((if (rise.isFinite()) min(rise, 500.0) else 0.0) / 0.17).roundToInt(), 5000))
        val lens = (1 until c.pts.size).map { hypot(c.pts[it].x - c.pts[it - 1].x, c.pts[it].y - c.pts[it - 1].y) }
        val sum = max(lens.sum(), 0.01)
        if (!sum.isFinite() || sum >= 1e5) return
        for (i in 1 until c.pts.size) {
            val a = c.pts[i - 1]; val b = c.pts[i]
            val dz = b.z - a.z
            if (abs(dz) < 0.05) { m.ribbon(listOf(a, b), w); continue }
            val n = max(1, min((total * lens[i - 1] / sum).roundToInt(), (lens[i - 1] / 0.28).toInt()))
            val dx = (b.x - a.x) / n; val dy = (b.y - a.y) / n; val sz = dz / n
            val len = hypot(dx, dy)
            if (len < 1e-4) continue
            val nx = -dy / len * w / 2; val ny = dx / len * w / 2
            for (k in 0 until n) {
                val xa = a.x + dx * k; val ya = a.y + dy * k
                val xb = xa + dx; val yb = ya + dy
                val zt = if (dz > 0) a.z + sz * (k + 1) else a.z + sz * k
                val zr0 = a.z + sz * k; val zr1 = a.z + sz * (k + 1)
                m.quad(StationSolid.P3(xa - nx, ya - ny, zt), StationSolid.P3(xb - nx, yb - ny, zt), StationSolid.P3(xb + nx, yb + ny, zt), StationSolid.P3(xa + nx, ya + ny, zt))
                val rx = if (dz > 0) xa else xb; val ry = if (dz > 0) ya else yb
                m.quad(StationSolid.P3(rx + nx, ry + ny, zr0), StationSolid.P3(rx - nx, ry - ny, zr0), StationSolid.P3(rx - nx, ry - ny, zr1), StationSolid.P3(rx + nx, ry + ny, zr1))
            }
            val l = max(lens[i - 1], 1e-4)
            for (s in listOf(-1.0, 1.0)) {
                val ox = -(b.y - a.y) / l * w / 2 * s; val oy = (b.x - a.x) / l * w / 2 * s
                val lo = min(a.z, b.z)
                m.quad(StationSolid.P3(a.x + ox, a.y + oy, a.z + 0.25), StationSolid.P3(b.x + ox, b.y + oy, b.z + 0.25),
                    StationSolid.P3(b.x + ox, b.y + oy, max(lo, b.z - 0.35)), StationSolid.P3(a.x + ox, a.y + oy, max(lo, a.z - 0.35)))
            }
        }
    }

    /** A polyline moved sideways by `off` metres (left of its direction for a positive value). */
    fun offsetLine(line: List<XY>, off: Double): List<XY> {
        if (line.size < 2) return line
        return line.indices.map { i ->
            val a = line[max(0, i - 1)]; val b = line[min(line.size - 1, i + 1)]
            val dx = b.x - a.x; val dy = b.y - a.y; val l = max(hypot(dx, dy), 1e-6)
            XY(line[i].x - dy / l * off, line[i].y + dx / l * off)
        }
    }

    /** World position (unstretched) of a route point: x, height, −y. */
    fun world(model: Station3D.Model, p: XYL, lift: Double = 0.0) = doubleArrayOf(p.x, model.z(p.level) + lift, -p.y)

    /**
     * The way as a tube a little above the floor: walked steps faded, the step at hand bright. Always drawn on top of the
     * station (and faintly through it), so its level range is everything.
     */
    fun routeMesh(model: Station3D.Model, route: StationRouter.Route, C: StationPalette, step: Int?, doneUpTo: Double, floorLine: Boolean = false): MeshData {
        val m = MeshBuilder(1 shl 10)
        m.levels(-10000.0, 10000.0)
        val pts = route.points
        if (floorLine) return floorLineMesh(model, route, C, step, m)
        val lift = 0.45
        fun p3(p: XYL) = StationSolid.P3(p.x, p.y, model.z(p.level) + lift)
        for (i in 0 until pts.size - 1) {
            val si = route.steps.indexOfFirst { it.kind != StationRouter.StepKind.ARRIVE && i >= it.from && i < it.to }.let { if (it < 0) route.steps.size - 1 else it }
            val color = when {
                step != null && si == step -> C.routeStep
                route.dists.getOrElse(i + 1) { 0.0 } <= doneUpTo + 1e-6 && doneUpTo > 0 -> C.routeDone
                else -> C.route
            }
            m.color(color, 1f)
            val a = p3(pts[i]); val b = p3(pts[i + 1])
            m.tube(a, b, if (step != null && si == step) 0.55 else 0.42)
            // a joint so bends do not gap
            m.box(b.x, b.y, 0.9, 0.9, b.z - 0.42, b.z + 0.42)
        }
        // the ends: a pin at the start and one at the end
        if (pts.isNotEmpty()) {
            val s = pts.first(); val e = pts.last()
            m.color(C.start, 1f); pin(m, s.x, s.y, model.z(s.level))
            m.color(C.end, 1f); pin(m, e.x, e.y, model.z(e.level))
        }
        return m.build()
    }

    /**
     * First person: the way as a line on the floor (35 cm wide, the step at hand 50 cm) with an arrowhead every 9 m in
     * the direction you walk; up stairs and escalators it follows their slope, in a lift shaft it is a thin post.
     */
    private fun floorLineMesh(model: Station3D.Model, route: StationRouter.Route, C: StationPalette, step: Int?, m: MeshBuilder): MeshData {
        val pts = route.points
        val lift = 0.04
        var nextArrow = 4.5
        for (i in 0 until pts.size - 1) {
            val si = route.steps.indexOfFirst { it.kind != StationRouter.StepKind.ARRIVE && i >= it.from && i < it.to }
            val at = step != null && si == step
            m.color(if (at) C.routeStep else C.route, 1f)
            val p = pts[i]; val q = pts[i + 1]
            val a = StationSolid.P3(p.x, p.y, model.z(p.level) + lift); val b = StationSolid.P3(q.x, q.y, model.z(q.level) + lift)
            val flat = hypot(b.x - a.x, b.y - a.y)
            if (flat < 0.05) { m.tube(a, b, 0.06); continue }
            m.ribbon(listOf(a, b), if (at) 0.5 else 0.35)
            // arrowheads along the piece
            val d0 = route.dists[i]; val d1 = route.dists[i + 1]
            while (nextArrow <= d1 && d1 > d0) {
                val u = ((nextArrow - d0) / (d1 - d0)).coerceIn(0.0, 1.0)
                val cx = a.x + (b.x - a.x) * u; val cy = a.y + (b.y - a.y) * u; val cz = a.z + (b.z - a.z) * u + 0.01
                val ux = (b.x - a.x) / flat; val uy = (b.y - a.y) / flat
                val tipX = cx + ux * 0.55; val tipY = cy + uy * 0.55
                val lx = cx - ux * 0.25 - uy * 0.45; val ly = cy - uy * 0.25 + ux * 0.45
                val rx = cx - ux * 0.25 + uy * 0.45; val ry = cy - uy * 0.25 - ux * 0.45
                m.tri(lx, ly, cz, rx, ry, cz, tipX, tipY, cz)
                nextArrow += 9.0
            }
        }
        if (pts.isNotEmpty()) {
            val e = pts.last()
            m.color(C.end, 1f); pin(m, e.x, e.y, model.z(e.level))
        }
        return m.build()
    }

    /** Where you are: a flat puck 1.2 m across, a little above the floor (moved by the renderer). */
    fun hereMesh(C: StationPalette): MeshData {
        val m = MeshBuilder(128)
        m.levels(-10000.0, 10000.0)
        m.color(0xFFFFFFFF.toInt(), 1f)
        val outer = (0 until 16).map { k -> val a = k * Math.PI / 8; XY(0.75 * kotlin.math.cos(a), 0.75 * kotlin.math.sin(a)) }
        m.prism(outer, 0.05, 0.2)
        m.color(C.here, 1f)
        val inner = (0 until 16).map { k -> val a = k * Math.PI / 8; XY(0.55 * kotlin.math.cos(a), 0.55 * kotlin.math.sin(a)) }
        m.prism(inner, 0.2, 0.26)
        return m.build()
    }

    private fun pin(m: MeshBuilder, x: Double, y: Double, h: Double) {
        m.box(x, y, 0.35, 0.35, h, h + 3.2)
        m.box(x, y, 1.6, 1.6, h + 3.2, h + 4.8)
    }

    /** The walker: a diamond 1.8 m tall standing at the origin (moved by the renderer). */
    fun walkerMesh(C: StationPalette): MeshData {
        val m = MeshBuilder(64)
        m.levels(-10000.0, 10000.0)
        m.color(C.walker, 1f)
        val top = 2.6; val mid = 1.5; val bot = 0.4; val r = 0.75
        val ring = listOf(XY(r, 0.0), XY(0.0, r), XY(-r, 0.0), XY(0.0, -r))
        for (i in 0 until 4) {
            val a = ring[i]; val b = ring[(i + 1) % 4]
            m.tri(a.x, a.y, mid, b.x, b.y, mid, 0.0, 0.0, top)
            m.tri(b.x, b.y, mid, a.x, a.y, mid, 0.0, 0.0, bot)
        }
        m.color(C.route, 1f)
        m.box(0.0, 0.0, 1.4, 1.4, 0.0, 0.12)
        // which way it walks: a pointer towards +x (east), turned by the renderer to the walker's heading
        m.tri(0.7, -0.45, 0.13, 1.5, 0.0, 0.13, 0.7, 0.45, 0.13)
        return m.build()
    }
}
