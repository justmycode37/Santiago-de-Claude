package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The colours of the 3D view (ARGB), one set for light and one for dark. The later fields are the web renderer's
 * palette (apps/web/src/station3d-solid.ts `pal()`): floors from warm stone at street level to a cooler, darker blue at
 * the lowest, low light partitions with dark kerbs, the stairs' treads and risers, and first person's surfaces.
 */
data class StationPalette(
    val background: Int,
    val floor: Int,
    val floorEdge: Int,
    val platform: Int,
    val wall: Int,
    val glass: Int,
    val shop: Int,
    val food: Int,
    val service: Int,
    val lift: Int,
    val escUp: Int,
    val escDown: Int,
    val stairs: Int,
    val track: Int,
    val rail: Int,
    val shell: Int,
    val route: Int,
    val routeDone: Int,
    val routeStep: Int,
    val start: Int,
    val end: Int,
    val walker: Int,
    /** Where you are: the puck. */
    val here: Int = 0xFF1A73E8.toInt(),
    /** A floor's top at street level and at the lowest level (the levels between blend). */
    val floorTop: Int = 0xFFDFD7C8.toInt(),
    val floorDeep: Int = 0xFF8393AA.toInt(),
    /** The fine lines round floors, rooms and landings. */
    val outline: Int = 0xFF606B7A.toInt(),
    /** Walls seen from above (low, so the floor reads), floor edges (kerbs), railings round the wells. */
    val partition: Int = 0xFFDCD6CC.toInt(),
    val kerb: Int = 0xFF646C7A.toInt(),
    val railing: Int = 0x6174AAD9,
    /** Stairs: treads, risers; escalators: truss; handrails; a lift's edges; shops seen from above. */
    val step: Int = 0xFFECE5D8.toInt(),
    val riser: Int = 0xFFAFA698.toInt(),
    val truss: Int = 0xFFA3ACB8.toInt(),
    val handrail: Int = 0xFF434A55.toInt(),
    val glassEdge: Int = 0xFF4F82B8.toInt(),
    val room: Int = 0xFFC8CFE2.toInt(),
    /** An escalator that runs both ways (or whose way is not known). */
    val escBoth: Int = 0xFF8A929C.toInt(),
    /** First person: walls, ceilings, floors, the track bed's concrete, rails. */
    val povWall: Int = 0xFFE4E1DA.toInt(),
    val povCeil: Int = 0xFFE2E2DF.toInt(),
    val povFloor: Int = 0xFFD9D5CD.toInt(),
    val bed: Int = 0xFF4A4843.toInt(),
    val steel: Int = 0xFF9AA1AA.toInt(),
    /** The dark casing round the way and its arrowheads. */
    val routeCase: Int = 0xFF14161A.toInt(),
) {
    companion object {
        val LIGHT =
            StationPalette(
                background = 0xFFF3F1EC.toInt(),
                floor = 0xFFDFD7C8.toInt(),
                floorEdge = 0xFFB0A89B.toInt(),
                platform = 0xFFB8C6D8.toInt(),
                wall = 0x8C9A968E.toInt(),
                glass = 0x4874AAD9,
                shop = 0x8CE39A4B.toInt(),
                food = 0x8CD9738A.toInt(),
                service = 0x806C86B8.toInt(),
                lift = 0x502E4A7A,
                escUp = 0xFF0F9D8A.toInt(),
                escDown = 0xFFE07B00.toInt(),
                stairs = 0xFF9C958A.toInt(),
                track = 0xFF5C626B.toInt(),
                rail = 0xFFB0B7C0.toInt(),
                shell = 0x2B7E776C,
                route = 0xFFD6293D.toInt(),
                routeDone = 0xFF9E8F8F.toInt(),
                routeStep = 0xFFFF4757.toInt(),
                start = 0xFF1E8E5A.toInt(),
                end = 0xFFD6293D.toInt(),
                walker = 0xFF1B1B1F.toInt(),
            )
        val DARK =
            StationPalette(
                background = 0xFF141518.toInt(),
                floor = 0xFF3A3D44.toInt(),
                floorEdge = 0xFF24262B.toInt(),
                platform = 0xFF3F4C5C.toInt(),
                wall = 0x8C8B8F99.toInt(),
                glass = 0x339FC2E6,
                shop = 0x8CC9823F.toInt(),
                food = 0x8CC0647A.toInt(),
                service = 0x807C96C8.toInt(),
                lift = 0x609BB4E0,
                escUp = 0xFF0F9D8A.toInt(),
                escDown = 0xFFE07B00.toInt(),
                stairs = 0xFF8D8A84.toInt(),
                track = 0xFF1A1D22.toInt(),
                rail = 0xFF6B717A.toInt(),
                shell = 0x22C8C4BC,
                route = 0xFFFF5A6A.toInt(),
                routeDone = 0xFF8A7C7E.toInt(),
                routeStep = 0xFFFF8A95.toInt(),
                start = 0xFF4FD195.toInt(),
                end = 0xFFFF5A6A.toInt(),
                walker = 0xFFF5F5F7.toInt(),
                floorTop = 0xFF5A554C.toInt(),
                floorDeep = 0xFF2D3A4D.toInt(),
                outline = 0xFF8A94A3.toInt(),
                partition = 0xFF6D7480.toInt(),
                kerb = 0xFF1B2027.toInt(),
                railing = 0x529FC2E6,
                step = 0xFFB9B2A5.toInt(),
                riser = 0xFF55524C.toInt(),
                truss = 0xFF3D434C.toInt(),
                handrail = 0xFF0D0F12.toInt(),
                glassEdge = 0xFF7F9FC4.toInt(),
                room = 0xFF6B6F86.toInt(),
                povWall = 0xFF4A4F58.toInt(),
                povCeil = 0xFF3A3D42.toInt(),
                povFloor = 0xFF55524D.toInt(),
                bed = 0xFF23221F.toInt(),
                steel = 0xFF8D939B.toInt(),
            )
    }
}

/**
 * Triangles (or line pairs) for the GPU, 14 floats a vertex: position (x, height, −y in metres, not stretched), normal,
 * colour (rgba 0…1), the range of levels the piece belongs to (for the floor filter), its material ([StationMat], with
 * a wall's height in tenths of a metre as the fraction) and its height above the foot of its wall (metres).
 */
class MeshData(val data: FloatArray, val vertexCount: Int) {
    companion object {
        const val STRIDE = 14
        val EMPTY = MeshData(FloatArray(0), 0)
    }
}

/** How the shader dresses a surface. Walls and shop fronts carry their height (see [MeshBuilder.material]). */
object StationMat {
    /** Lit, in its vertex colour. */
    const val PLAIN = 0
    /** First person's stone floor: 60 cm tiles. */
    const val FLOOR = 1
    /** First person's wall: 1.2 m panels, a skirting, shade at the foot and under the ceiling. */
    const val WALL = 2
    /** A ceiling with 60 cm panels and a light strip in each 2.4 m; seen from below only. */
    const val CEIL = 3
    /** A shop front (the vertex colour is its fascia): plinth, glazing lit from inside, mullions, transom, fascia. */
    const val SHOP = 4
    /** A closed room's front: panels under the fascia. */
    const val SHOP_SOLID = 5
    /** Concrete: the track bed, the tunnel's walls. */
    const val CONCRETE = 6
    /** Not lit: markings, rings, lines. */
    const val UNLIT = 7
    /** The way's casing: only its back faces, not lit. */
    const val CASE = 8
    /** Lit and glowing a little (the way). */
    const val GLOW = 9
    /** Auxiliary marker on [PLAIN] glass panes (lifts, balustrades, railings) for Fresnel grazing highlights. */
    const val AUX_GLASS = -1.0f
    /** Minimum distance-attenuated alpha factors encoded in [MeshBuilder.auxConst] for overhead [UNLIT] lines. */
    const val LINE_FADE_SOFT = 0.25f
    const val LINE_FADE_MED = 0.42f
    const val LINE_FADE_STRONG = 0.62f
}

/**
 * A flat polygon with holes, drawn with the stencil buffer (even-odd: the fan from one corner over every ring, then a
 * cover rectangle where the stencil is set), so floors keep their wells and courtyards without triangulating them.
 * [holeCount] triangles from [holeFirst] are cut out of it besides (openings for stairs, in first person); [mode]:
 * drawn in both views, only from above, or only in first person.
 */
class Fill(
    val fanFirst: Int,
    val fanCount: Int,
    val coverFirst: Int,
    val levelLo: Float,
    val levelHi: Float,
    val alpha: Float,
    val pushedBack: Boolean,
    val holeFirst: Int = 0,
    val holeCount: Int = 0,
    val mode: Int = BOTH,
    val y: Float = 0f,
    val mat: Int = StationMat.PLAIN,
    val underside: Boolean = false,
) {
    companion object {
        const val BOTH = 0
        const val OVERHEAD = 1
        const val FIRST_PERSON = 2
    }
}

/** A label in world metres (x east, z height in metres, −y), with its level. */
class SceneLabel(val text: String, val kind: String, val x: Double, val y: Double, val z: Double, val level: Double)

/** Everything the renderer draws of a station, built once off the main thread. */
class StationScene(
    /** Drawn in both views: stairs, escalators, lifts' rings, props. */
    val main: MeshData,
    val shell: MeshData,
    val fillData: FloatArray,
    val fills: List<Fill>,
    val labels: List<SceneLabel>,
    /** minX, minY(height), minZ, maxX, maxY, maxZ in world metres (unstretched). */
    val box: DoubleArray,
    /** Only from above: low walls, kerbs, room blocks, pins, track beds, slab sides. */
    val over: MeshData = MeshData.EMPTY,
    /** Only in first person: walls to the ceiling, ceilings, shop fronts, the track trough, the survey's pillars. */
    val pov: MeshData = MeshData.EMPTY,
    /** Only from above, as lines: outlines, rails, handrails, building footprints. */
    val lines: MeshData = MeshData.EMPTY,
)

internal class MeshBuilder(capacity: Int = 1 shl 14) {
    private var d = FloatArray(capacity * MeshData.STRIDE)
    var count = 0
        private set

    var r = 1f
    var g = 1f
    var b = 1f
    var a = 1f
    var lo = 0f
    var hi = 0f
    /** The material of what follows (see [material]). */
    var mat = 0f
    /**
     * When set: each vertex's height above it goes with it (the foot of a wall, for the shader's skirting and panels).
     */
    var auxBase = Double.NaN
    /** When finite: written directly to `aAux` (used for glass Fresnel tagging and per-line distance fade floors). */
    var auxConst = Float.NaN

    fun color(argb: Int, alpha: Float? = null) {
        a = alpha ?: (((argb ushr 24) and 0xFF) / 255f)
        r = ((argb shr 16) and 0xFF) / 255f
        g = ((argb shr 8) and 0xFF) / 255f
        b = (argb and 0xFF) / 255f
    }

    fun levels(l0: Double, l1: Double = l0) {
        lo = min(l0, l1).toFloat()
        hi = max(l0, l1).toFloat()
    }

    /** The material of what follows; a wall or a shop front also says how high it is (up to 9.5 m). */
    fun material(id: Int, height: Double = 0.0) {
        mat = id + (height.coerceIn(0.0, 9.5) / 10).toFloat()
    }

    fun vertex(x: Double, y: Double, z: Double, nx: Float, ny: Float, nz: Float) {
        if ((count + 1) * MeshData.STRIDE > d.size) d = d.copyOf(d.size * 2)
        var o = count * MeshData.STRIDE
        d[o++] = x.toFloat()
        d[o++] = y.toFloat()
        d[o++] = z.toFloat()
        d[o++] = nx
        d[o++] = ny
        d[o++] = nz
        d[o++] = r
        d[o++] = g
        d[o++] = b
        d[o++] = a
        d[o++] = lo
        d[o++] = hi
        d[o++] = mat
        d[o] =
            when {
                !auxConst.isNaN() -> auxConst
                !auxBase.isNaN() -> (y - auxBase).toFloat()
                else -> 0f
            }
        count++
    }

    /** A line from a to b in model terms (x east, y north, h height), for GL_LINES. */
    fun line(ax: Double, ay: Double, ah: Double, bx: Double, by: Double, bh: Double) {
        vertex(ax, ah, -ay, 0f, 1f, 0f)
        vertex(bx, bh, -by, 0f, 1f, 0f)
    }

    /** A polyline at height h (closed: back to its start). */
    fun polyline(pts: List<XY>, h: Double, closed: Boolean = false) {
        val n = pts.size
        for (i in 0 until if (closed) n else n - 1) {
            val p = pts[i]
            val q = pts[(i + 1) % n]
            line(p.x, p.y, h, q.x, q.y, h)
        }
    }

    /** A triangle in model terms: (x east, y north, h height in metres). */
    fun tri(
        ax: Double,
        ay: Double,
        ah: Double,
        bx: Double,
        by: Double,
        bh: Double,
        cx: Double,
        cy: Double,
        ch: Double,
    ) {
        // world: (x, h, −y)
        val ux = bx - ax
        val uy = bh - ah
        val uz = -(by - ay)
        val vx = cx - ax
        val vy = ch - ah
        val vz = -(cy - ay)
        var nx = uy * vz - uz * vy
        var ny = uz * vx - ux * vz
        var nz = ux * vy - uy * vx
        val l = sqrt(nx * nx + ny * ny + nz * nz)
        if (l < 1e-12 || l.isNaN()) return
        nx /= l
        ny /= l
        nz /= l
        vertex(ax, ah, -ay, nx.toFloat(), ny.toFloat(), nz.toFloat())
        vertex(bx, bh, -by, nx.toFloat(), ny.toFloat(), nz.toFloat())
        vertex(cx, ch, -cy, nx.toFloat(), ny.toFloat(), nz.toFloat())
    }

    fun quad(a: StationSolid.P3, b: StationSolid.P3, c: StationSolid.P3, e: StationSolid.P3) {
        tri(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z)
        tri(a.x, a.y, a.z, c.x, c.y, c.z, e.x, e.y, e.z)
    }

    /** A quad wound so that it faces away from (ox, oy, oz) (outwards from a body's centre). */
    fun quadOut(
        a: StationSolid.P3,
        b: StationSolid.P3,
        c: StationSolid.P3,
        e: StationSolid.P3,
        ox: Double,
        oy: Double,
        oz: Double,
    ) {
        val ux = b.x - a.x
        val uy = b.y - a.y
        val uz = b.z - a.z
        val vx = c.x - a.x
        val vy = c.y - a.y
        val vz = c.z - a.z
        val nx = uy * vz - uz * vy
        val ny = uz * vx - ux * vz
        val nz = ux * vy - uy * vx
        val mx = (a.x + c.x) / 2 - ox
        val my = (a.y + c.y) / 2 - oy
        val mz = (a.z + c.z) / 2 - oz
        if (nx * mx + ny * my + nz * mz >= 0) quad(a, b, c, e) else quad(e, c, b, a)
    }

    /** A vertical band along a polyline from h0 to h1. */
    fun wall(line: List<XY>, h0: Double, h1: Double, closed: Boolean = false) {
        val n = line.size
        val m = if (closed) n else n - 1
        for (i in 0 until m) {
            val p = line[i]
            val q = line[(i + 1) % n]
            if (hypot(q.x - p.x, q.y - p.y) < 1e-4) continue
            quad(
                StationSolid.P3(p.x, p.y, h0),
                StationSolid.P3(q.x, q.y, h0),
                StationSolid.P3(q.x, q.y, h1),
                StationSolid.P3(p.x, p.y, h1),
            )
        }
    }

    /** A flat polygon (no holes) at height h, triangulated. */
    fun flat(ring: List<XY>, h: Double) = flatFacing(ring, h, up = true)

    /** The same, facing down (an underside: a canopy's, a shop's ceiling). */
    fun flatDown(ring: List<XY>, h: Double) = flatFacing(ring, h, up = false)

    private fun flatFacing(ring: List<XY>, h: Double, up: Boolean) {
        val t = StationGeometry.triangulate(ring)
        var i = 0
        while (i + 2 < t.size) {
            val p = ring[t[i]]
            val q = ring[t[i + 1]]
            val s = ring[t[i + 2]]
            val cross = (q.x - p.x) * (s.y - p.y) - (s.x - p.x) * (q.y - p.y)
            if ((cross >= 0) == up) tri(p.x, p.y, h, q.x, q.y, h, s.x, s.y, h)
            else tri(p.x, p.y, h, s.x, s.y, h, q.x, q.y, h)
            i += 3
        }
    }

    fun prism(ring: List<XY>, h0: Double, h1: Double) {
        if (ring.size < 3) return
        wall(ring, h0, h1, closed = true)
        flat(ring, h1)
    }

    fun prism(ring: List<XY>, holes: List<List<XY>>, h0: Double, h1: Double) {
        if (ring.size < 3) return
        if (holes.isEmpty()) {
            prism(ring, h0, h1)
            return
        }
        wall(ring, h0, h1, closed = true)
        for (h in holes) if (h.size >= 3) wall(h, h0, h1, closed = true)
        flat(StationGeometry.bridgeHoles(ring, holes), h1)
    }

    fun box(cx: Double, cy: Double, w: Double, dpt: Double, h0: Double, h1: Double) {
        val r =
            listOf(
                XY(cx - w / 2, cy - dpt / 2),
                XY(cx + w / 2, cy - dpt / 2),
                XY(cx + w / 2, cy + dpt / 2),
                XY(cx - w / 2, cy + dpt / 2),
            )
        prism(r, h0, h1)
        flatDown(r, h0)
    }

    /** A box len long along (ux, uy) (a unit vector) and wid wide, centred at (cx, cy), from h0 to h1. */
    fun orientedBox(cx: Double, cy: Double, ux: Double, uy: Double, len: Double, wid: Double, h0: Double, h1: Double) {
        val ax = ux * len / 2
        val ay = uy * len / 2
        val bx = -uy * wid / 2
        val by = ux * wid / 2
        val r =
            listOf(
                XY(cx - ax - bx, cy - ay - by),
                XY(cx + ax - bx, cy + ay - by),
                XY(cx + ax + bx, cy + ay + by),
                XY(cx - ax + bx, cy - ay + by),
            )
        prism(r, h0, h1)
        flatDown(r, h0)
    }

    /** A flat band of a width along a 3D polyline, lifted a little. */
    fun ribbon(path: List<StationSolid.P3>, width: Double, lift: Double = 0.0) =
        ribbonFacing(path, width, lift, up = true)

    /** The same, facing down (a ceiling over the tracks). */
    fun ribbonDown(path: List<StationSolid.P3>, width: Double, lift: Double = 0.0) =
        ribbonFacing(path, width, lift, up = false)

    private fun ribbonFacing(path: List<StationSolid.P3>, width: Double, lift: Double, up: Boolean) {
        if (path.size < 2) return
        val hw = width / 2
        for (i in 1 until path.size) {
            val p = path[i - 1]
            val q = path[i]
            val dx = q.x - p.x
            val dy = q.y - p.y
            val l = hypot(dx, dy)
            if (l < 1e-4 || !l.isFinite()) continue
            val nx = -dy / l * hw
            val ny = dx / l * hw
            val a = StationSolid.P3(p.x - nx, p.y - ny, p.z + lift)
            val b = StationSolid.P3(q.x - nx, q.y - ny, q.z + lift)
            val c = StationSolid.P3(q.x + nx, q.y + ny, q.z + lift)
            val e = StationSolid.P3(p.x + nx, p.y + ny, p.z + lift)
            if (up) quad(a, b, c, e) else quad(e, c, b, a)
        }
    }

    /** A square tube of half width hw along a segment (handrails; vertical pieces too). */
    fun tube(p: StationSolid.P3, q: StationSolid.P3, hw: Double) = tubeN(p, q, hw * sqrt(2.0), 4, 1.0, Math.PI / 4)

    /**
     * A tube of radius r with [sides] faces along a segment, wound outwards; its vertical extent divided by [squash]
     * (the view stretches heights: a squash of the stretch draws it round).
     */
    fun tubeN(
        p: StationSolid.P3,
        q: StationSolid.P3,
        r: Double,
        sides: Int,
        squash: Double = 1.0,
        phase: Double = 0.0,
    ) {
        val dx = q.x - p.x
        val dy = q.y - p.y
        val dz = q.z - p.z
        val l = sqrt(dx * dx + dy * dy + dz * dz)
        if (l < 1e-4 || !l.isFinite()) return
        // side s ⟂ d in plan (or east for a vertical piece), u = d × s
        var sx = -dy
        var sy = dx
        val sl = hypot(sx, sy)
        if (sl < 1e-6) {
            sx = 1.0
            sy = 0.0
        } else {
            sx /= sl
            sy /= sl
        }
        val ex = dx / l
        val ey = dy / l
        val ez = dz / l
        var ux = -ez * sy
        var uy = ez * sx
        var uz = ex * sy - ey * sx
        val ul = sqrt(ux * ux + uy * uy + uz * uz).takeIf { it > 1e-9 } ?: 1.0
        ux /= ul
        uy /= ul
        uz /= ul
        val ring =
            (0 until sides).map { k ->
                val t = phase + 2 * Math.PI * k / sides
                val c = cos(t) * r
                val s = sin(t) * r
                doubleArrayOf(sx * c + ux * s, sy * c + uy * s, (uz * s) / squash)
            }
        val mx = (p.x + q.x) / 2
        val my = (p.y + q.y) / 2
        val mz = (p.z + q.z) / 2
        for (k in 0 until sides) {
            val o0 = ring[k]
            val o1 = ring[(k + 1) % sides]
            quadOut(
                StationSolid.P3(p.x + o0[0], p.y + o0[1], p.z + o0[2]),
                StationSolid.P3(p.x + o1[0], p.y + o1[1], p.z + o1[2]),
                StationSolid.P3(q.x + o1[0], q.y + o1[1], q.z + o1[2]),
                StationSolid.P3(q.x + o0[0], q.y + o0[1], q.z + o0[2]),
                mx,
                my,
                mz,
            )
        }
    }

    /** A ball of radius r (vertical radius r / squash), wound outwards: 8 round, 4 up. */
    fun ball(x: Double, y: Double, z: Double, r: Double, squash: Double = 1.0) {
        val nLon = 8
        val nLat = 4
        fun pt(i: Int, j: Int): StationSolid.P3 {
            val lat = -Math.PI / 2 + Math.PI * j / nLat
            val lon = 2 * Math.PI * i / nLon
            return StationSolid.P3(x + cos(lat) * cos(lon) * r, y + cos(lat) * sin(lon) * r, z + sin(lat) * r / squash)
        }
        for (j in 0 until nLat) for (i in 0 until nLon) {
            val a = pt(i, j)
            val b = pt(i + 1, j)
            val c = pt(i + 1, j + 1)
            val e = pt(i, j + 1)
            if (j == 0) triOut(a, c, e, x, y, z)
            else if (j == nLat - 1) triOut(a, b, c, x, y, z) else quadOut(a, b, c, e, x, y, z)
        }
    }

    private fun triOut(a: StationSolid.P3, b: StationSolid.P3, c: StationSolid.P3, ox: Double, oy: Double, oz: Double) {
        val ux = b.x - a.x
        val uy = b.y - a.y
        val uz = b.z - a.z
        val vx = c.x - a.x
        val vy = c.y - a.y
        val vz = c.z - a.z
        val nx = uy * vz - uz * vy
        val ny = uz * vx - ux * vz
        val nz = ux * vy - uy * vx
        val mx = (a.x + b.x + c.x) / 3 - ox
        val my = (a.y + b.y + c.y) / 3 - oy
        val mz = (a.z + b.z + c.z) / 3 - oz
        if (nx * mx + ny * my + nz * mz >= 0) tri(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z)
        else tri(a.x, a.y, a.z, c.x, c.y, c.z, b.x, b.y, b.z)
    }

    /** An upright cylinder of radius r from h0 to h1 with its top (16 sides). */
    fun cylinder(x: Double, y: Double, r: Double, h0: Double, h1: Double, sides: Int = 16) {
        val ring =
            (0 until sides).map { k ->
                val t = 2 * Math.PI * k / sides
                XY(x + cos(t) * r, y + sin(t) * r)
            }
        prism(ring, h0, h1)
    }

    /** A flat ring from r0 to r1 round (x, y) at height h. */
    fun annulus(x: Double, y: Double, h: Double, r0: Double, r1: Double, sides: Int = 24) {
        for (k in 0 until sides) {
            val t0 = 2 * Math.PI * k / sides
            val t1 = 2 * Math.PI * (k + 1) / sides
            quad(
                StationSolid.P3(x + cos(t0) * r0, y + sin(t0) * r0, h),
                StationSolid.P3(x + cos(t0) * r1, y + sin(t0) * r1, h),
                StationSolid.P3(x + cos(t1) * r1, y + sin(t1) * r1, h),
                StationSolid.P3(x + cos(t1) * r0, y + sin(t1) * r0, h),
            )
        }
    }

    fun build(): MeshData = MeshData(d.copyOf(count * MeshData.STRIDE), count)
}

/** The stencil fills and their geometry (fan, cover, openings) in one buffer. */
internal class FillBuilder {
    val mb = MeshBuilder(1 shl 14)
    val fills = ArrayList<Fill>()

    fun add(
        rings: List<List<XY>>,
        h: Double,
        level: Double,
        color: Int,
        pushedBack: Boolean,
        mode: Int = Fill.BOTH,
        mat: Int = StationMat.PLAIN,
        holes: List<Capsule> = emptyList(),
        underside: Boolean = false,
    ) {
        val outer = rings.firstOrNull()?.takeIf { it.size >= 3 } ?: return
        mb.color(color)
        mb.levels(level)
        mb.material(mat)
        val first = mb.count
        val o = outer[0]
        var bx0 = Double.POSITIVE_INFINITY
        var by0 = Double.POSITIVE_INFINITY
        var bx1 = Double.NEGATIVE_INFINITY
        var by1 = Double.NEGATIVE_INFINITY
        for (ring in rings) {
            if (ring.size < 3) continue
            for (i in ring.indices) {
                val p = ring[i]
                val q = ring[(i + 1) % ring.size]
                mb.vertex(o.x, h, -o.y, 0f, 1f, 0f)
                mb.vertex(p.x, h, -p.y, 0f, 1f, 0f)
                mb.vertex(q.x, h, -q.y, 0f, 1f, 0f)
                bx0 = min(bx0, p.x)
                bx1 = max(bx1, p.x)
                by0 = min(by0, p.y)
                by1 = max(by1, p.y)
            }
        }
        val fanCount = mb.count - first
        val holeFirst = mb.count
        val ox0 = bx0
        val ox1 = bx1
        val oy0 = by0
        val oy1 = by1
        for (c in holes) {
            // only the openings that reach this polygon
            if (
                max(c.ax, c.bx) + c.r < ox0 ||
                    min(c.ax, c.bx) - c.r > ox1 ||
                    max(c.ay, c.by) + c.r < oy0 ||
                    min(c.ay, c.by) - c.r > oy1
            )
                continue
            val dx = c.bx - c.ax
            val dy = c.by - c.ay
            val l = hypot(dx, dy)
            val ux = if (l > 1e-6) dx / l else 1.0
            val uy = if (l > 1e-6) dy / l else 0.0
            val nx = -uy * c.r
            val ny = ux * c.r
            val ax = c.ax - ux * c.r
            val ay = c.ay - uy * c.r
            val ex = c.bx + ux * c.r
            val ey = c.by + uy * c.r
            for ((px, py) in
                listOf(
                    ax - nx to ay - ny,
                    ex - nx to ey - ny,
                    ex + nx to ey + ny,
                    ax - nx to ay - ny,
                    ex + nx to ey + ny,
                    ax + nx to ay + ny,
                )) {
                mb.vertex(px, h, -py, 0f, 1f, 0f)
                bx0 = min(bx0, px)
                bx1 = max(bx1, px)
                by0 = min(by0, py)
                by1 = max(by1, py)
            }
        }
        val holeCount = mb.count - holeFirst
        val cover = mb.count
        for ((px, py) in listOf(bx0 to by0, bx1 to by0, bx1 to by1, bx0 to by0, bx1 to by1, bx0 to by1)) mb.vertex(
            px,
            h,
            -py,
            0f,
            1f,
            0f,
        )
        fills.add(
            Fill(
                first,
                fanCount,
                cover,
                mb.lo,
                mb.hi,
                mb.a,
                pushedBack,
                holeFirst,
                holeCount,
                mode,
                h.toFloat(),
                mat,
                underside,
            ),
        )
        mb.material(StationMat.PLAIN)
    }
}

object StationGeometry {
    /**
     * The web view's stretch (2.2): what is only seen from above is as high as it is there, so low walls, kerbs, room
     * blocks and pins keep the web's proportions at the default stretch.
     */
    private const val OS = 2.2
    private const val WALL_H = 2.2
    private const val KERB_H = 0.22
    private const val RAIL_H = 1.0
    private const val ROOM_H = 1.6
    private const val SLAB_T = 0.4

    /** Ear clipping of a simple ring (or hole-bridged ring): triangle corner indices into [ring0]. */
    fun triangulate(ring0: List<XY>): IntArray {
        val clean = ArrayList<Int>(ring0.size)
        for (i in ring0.indices) {
            val p = ring0[i]
            if (!p.x.isFinite() || !p.y.isFinite()) continue
            val prev = clean.lastOrNull()?.let { ring0[it] }
            if (prev == null || hypot(p.x - prev.x, p.y - prev.y) >= 1e-6) clean.add(i)
        }
        while (clean.size >= 2) {
            val f = ring0[clean.first()]
            val l = ring0[clean.last()]
            if (hypot(f.x - l.x, f.y - l.y) < 1e-6) clean.removeAt(clean.lastIndex) else break
        }
        val n = clean.size
        if (n < 3) return IntArray(0)
        if (n > 1200) return IntArray((n - 2) * 3) { k -> clean[if (k % 3 == 0) 0 else k / 3 + k % 3] }
        var area = 0.0
        for (i in 0 until n) {
            val p = ring0[clean[i]]
            val q = ring0[clean[(i + 1) % n]]
            area += p.x * q.y - q.x * p.y
        }
        val idx = if (area >= 0) clean.toMutableList() else clean.asReversed().toMutableList()
        val out = ArrayList<Int>((n - 2) * 3)
        fun same(a: XY, b: XY) = hypot(a.x - b.x, a.y - b.y) < 1e-6
        fun cross(a: XY, b: XY, c: XY) = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        fun inside(p: XY, a: XY, b: XY, c: XY) =
            cross(a, b, p) >= -1e-12 && cross(b, c, p) >= -1e-12 && cross(c, a, p) >= -1e-12
        var guard = 0
        var sinceClip = 0
        var i = 0
        while (idx.size > 3 && guard < n * n + 20) {
            guard++
            val m = idx.size
            val prevPos = (i + m - 1) % m
            val curPos = i % m
            val nextPos = (i + 1) % m
            val ia = idx[prevPos]
            val ib = idx[curPos]
            val ic = idx[nextPos]
            val a = ring0[ia]
            val b = ring0[ib]
            val c = ring0[ic]
            if (same(a, b) || same(b, c)) {
                idx.removeAt(curPos)
                sinceClip = 0
                i = max(0, curPos - 1)
                continue
            }
            if (same(a, c)) {
                idx.removeAt(max(curPos, nextPos))
                idx.removeAt(min(curPos, nextPos))
                sinceClip = 0
                i = 0
                continue
            }
            val cr = cross(a, b, c)
            var ear = cr > 1e-12
            if (ear) {
                for (k in idx) {
                    if (k == ia || k == ib || k == ic) continue
                    val p = ring0[k]
                    if (same(p, a) || same(p, b) || same(p, c)) continue
                    if (inside(p, a, b, c)) {
                        ear = false
                        break
                    }
                }
            }
            if (ear) {
                out.add(ia)
                out.add(ib)
                out.add(ic)
                idx.removeAt(curPos)
                sinceClip = 0
                i = max(0, curPos - 1)
            } else {
                sinceClip++
                if (sinceClip >= m) {
                    // Prune any collinear intermediate vertex before giving up on a concave ring.
                    val col =
                        (0 until m).firstOrNull { pos ->
                            val p0 = ring0[idx[(pos + m - 1) % m]]
                            val p1 = ring0[idx[pos]]
                            val p2 = ring0[idx[(pos + 1) % m]]
                            abs(cross(p0, p1, p2)) <= 1e-8 &&
                                (p1.x - p0.x) * (p2.x - p1.x) + (p1.y - p0.y) * (p2.y - p1.y) >= -1e-9
                        }
                    if (col != null) {
                        idx.removeAt(col)
                        sinceClip = 0
                        i = 0
                        continue
                    }
                    break
                }
                i = (curPos + 1) % m
            }
        }
        if (idx.size > 3)
            for (k in 1 until idx.size - 1) {
                out.add(idx[0])
                out.add(idx[k])
                out.add(idx[k + 1])
            }
        else if (idx.size == 3) {
            out.add(idx[0])
            out.add(idx[1])
            out.add(idx[2])
        }
        return out.toIntArray()
    }

    /**
     * Connects inner [holes] into [outer0] via visible horizontal bridges so [triangulate] can ear-clip the polygon.
     */
    internal fun bridgeHoles(outer0: List<XY>, holes: List<List<XY>>): List<XY> {
        fun cleanRing(r: List<XY>, wantCcw: Boolean): MutableList<XY> {
            val out = ArrayList<XY>(r.size)
            for (p in r) {
                if (!p.x.isFinite() || !p.y.isFinite()) continue
                val prev = out.lastOrNull()
                if (prev == null || hypot(p.x - prev.x, p.y - prev.y) >= 1e-6) out.add(p)
            }
            while (out.size >= 2 && hypot(out.first().x - out.last().x, out.first().y - out.last().y) < 1e-6) out
                .removeAt(out.lastIndex)
            if (out.size < 3) return out
            var area = 0.0
            for (i in out.indices) {
                val p = out[i]
                val q = out[(i + 1) % out.size]
                area += p.x * q.y - q.x * p.y
            }
            if ((area > 0.0) != wantCcw) out.reverse()
            return out
        }
        val ring = cleanRing(outer0, wantCcw = true)
        if (ring.size < 3 || holes.isEmpty()) return ring
        val cleanHoles =
            holes
                .map { cleanRing(it, wantCcw = false) }
                .filter { it.size >= 3 }
                .sortedByDescending { h -> h.maxOf { it.x } }
        fun cross(a: XY, b: XY, c: XY) = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        fun inTriCcw(p: XY, a: XY, b: XY, c: XY): Boolean {
            val (t1, t2) = if (cross(a, b, c) >= 0.0) b to c else c to b
            return cross(a, t1, p) >= -1e-12 && cross(t1, t2, p) >= -1e-12 && cross(t2, a, p) >= -1e-12
        }
        for (h in cleanHoles) {
            var mi = 0
            for (i in 1 until h.size) if (h[i].x > h[mi].x || (h[i].x == h[mi].x && h[i].y < h[mi].y)) mi = i
            val m = h[mi]
            var bestIx = Double.POSITIVE_INFINITY
            var bestI = -1
            for (i in ring.indices) {
                val a = ring[i]
                val b = ring[(i + 1) % ring.size]
                if ((a.y <= m.y && b.y > m.y) || (b.y <= m.y && a.y > m.y)) {
                    val ix = a.x + (m.y - a.y) * (b.x - a.x) / (b.y - a.y)
                    if (ix >= m.x - 1e-9 && ix < bestIx) {
                        bestIx = ix
                        bestI = if (a.x >= b.x) i else (i + 1) % ring.size
                    }
                }
            }
            if (bestI < 0) continue
            val v = ring[bestI]
            if (abs(v.y - m.y) > 1e-9) {
                val hit = XY(bestIx, m.y)
                var bestSlope = Double.POSITIVE_INFINITY
                var bestDist = Double.POSITIVE_INFINITY
                for (k in ring.indices) {
                    if (k == bestI) continue
                    val prev = ring[(k + ring.size - 1) % ring.size]
                    val r = ring[k]
                    val next = ring[(k + 1) % ring.size]
                    if (r.x < m.x - 1e-9 || cross(prev, r, next) >= 0.0) continue
                    if (inTriCcw(r, m, hit, v)) {
                        val dx = max(0.0, r.x - m.x)
                        val dy = abs(r.y - m.y)
                        val slope = if (dx < 1e-9) Double.POSITIVE_INFINITY else dy / dx
                        val dist = hypot(dx, dy)
                        if (slope < bestSlope - 1e-9 || (abs(slope - bestSlope) <= 1e-9 && dist < bestDist)) {
                            bestSlope = slope
                            bestDist = dist
                            bestI = k
                        }
                    }
                }
            }
            val bridgeV = ring[bestI]
            val splice = ArrayList<XY>(h.size + 2)
            for (k in h.indices) splice.add(h[(mi + k) % h.size])
            splice.add(h[mi])
            splice.add(bridgeV)
            ring.addAll(bestI + 1, splice)
        }
        return ring
    }

    // MARK: colours (linear-light blending & scaling, matching three.js ColorManagement)

    internal fun srgbToLinear(c: Double): Double {
        val x = c.coerceIn(0.0, 1.0)
        return if (x <= 0.04045) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)
    }

    internal fun linearToSrgb(c: Double): Double {
        val x = c.coerceIn(0.0, 1.0)
        return if (x <= 0.0031308) 12.92 * x else 1.055 * x.pow(1.0 / 2.4) - 0.055
    }

    internal fun mixColor(a: Int, b: Int, t: Double): Int {
        val k = t.coerceIn(0.0, 1.0)
        fun ch(s: Int): Int {
            val la = srgbToLinear(((a shr s) and 0xFF) / 255.0)
            val lb = srgbToLinear(((b shr s) and 0xFF) / 255.0)
            return (linearToSrgb(la * (1.0 - k) + lb * k) * 255.0).roundToInt().coerceIn(0, 255)
        }
        return (a.toLong() and 0xFF000000L).toInt() or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
    }

    internal fun scaleColor(a: Int, f: Double): Int {
        val k = f.coerceAtLeast(0.0)
        fun ch(s: Int): Int {
            val l = srgbToLinear(((a shr s) and 0xFF) / 255.0) * k
            return (linearToSrgb(l) * 255.0).roundToInt().coerceIn(0, 255)
        }
        return (a.toLong() and 0xFF000000L).toInt() or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
    }

    private fun multiplyColor(a: Int, b: Int): Int {
        fun ch(s: Int) = (((a shr s) and 0xFF) * ((b shr s) and 0xFF) / 255.0).roundToInt()
        return (a.toLong() and 0xFF000000L).toInt() or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
    }

    /** The web's pin colours by kind (the same in both schemes). */
    internal fun pinColor(kind: String): Int =
        when (kind) {
            "food" -> 0xFFE0533D.toInt()
            "service" -> 0xFF1F8A4C.toInt()
            "toilets" -> 0xFF7A5CC4.toInt()
            else -> 0xFF5B6CFF.toInt()
        }

    /**
     * Warm stone at street level, cooler and darker going down, and gently lighter on upper decks/bridges above street
     * level.
     */
    internal fun levelColour(levels: List<Station3D.Level>, id: Double, C: StationPalette): Int {
        val i = levels.indexOfFirst { it.id == id }.coerceAtLeast(0)
        val n = max(1, levels.size - 1)
        val top = levels.indexOfFirst { it.id == 0.0 }
        if (top < 0) return mixColor(C.floorTop, C.floorDeep, min(1.0, i.toDouble() / n))
        if (i <= top) {
            val f = (top - i).toDouble() / max(1, top)
            return mixColor(C.floorTop, C.floorDeep, min(1.0, f))
        }
        val aboveSpan = max(1, levels.size - 1 - top)
        val upF = min(1.0, (i - top).toDouble() / aboveSpan) * 0.36
        val darkScheme =
            (((C.background shr 16) and 0xFF) * 0.2126 +
                ((C.background shr 8) and 0xFF) * 0.7152 +
                (C.background and 0xFF) * 0.0722) < 102.0
        val upperTint = if (darkScheme) 0xFF6E6A60.toInt() else 0xFFF0EBE0.toInt()
        return mixColor(C.floorTop, upperTint, upF)
    }

    // MARK: the station

    /**
     * The station, dressed as the web view dresses it (apps/web/src/station3d-solid.ts `build`): floors as slabs in
     * their level's colour with darker sides and outlines, low walls and kerbs, rooms as blocks tinted by their kind,
     * shops mapped as points as pins, every stair as a flight of steps with strings and handrails, escalators with
     * their direction's chevrons, truss and glass, lifts as glass shafts with rings where they stop, track beds and
     * rails, building footprints round it; first person's own dress (StationFirstPersonDress) and the model's measured
     * props.
     */
    @JvmOverloads
    fun build(
        solid: StationSolid,
        model: Station3D.Model,
        C: StationPalette,
        buildings: Boolean,
        route: StationRouter.Route? = null,
    ): StationScene {
        val A = StationArch(solid, model, route)
        val main = MeshBuilder(1 shl 16)
        val over = MeshBuilder(1 shl 15)
        val pov = MeshBuilder(1 shl 16)
        val lines = MeshBuilder(1 shl 14)
        lines.material(StationMat.UNLIT)
        val fb = FillBuilder()
        val levels = A.levels
        var x0 = Double.POSITIVE_INFINITY
        var y0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY
        var y1 = Double.NEGATIVE_INFINITY
        var z0 = Double.POSITIVE_INFINITY
        var z1 = Double.NEGATIVE_INFINITY
        val colour = HashMap<Double, Int>()
        fun top(lv: Double) = colour.getOrPut(lv) { levelColour(levels, lv, C) }

        // floors from above: tops in the level's colour, shaded slab fascias, and a single crisp top perimeter line
        for ((lv, ss) in A.slabs) for (s in ss) {
            val t = top(lv)
            fb.add(s.rings, s.z, lv, t, pushedBack = true, mode = Fill.OVERHEAD)
            val slabBot = s.z - SLAB_T / OS
            over.levels(lv)
            over.color(scaleColor(t, 0.56), 1f)
            over.material(StationMat.PLAIN, SLAB_T / OS)
            over.auxBase = slabBot
            lines.levels(lv)
            lines.color(C.outline, 0.34f)
            lines.auxConst = StationMat.LINE_FADE_MED
            for (r in s.rings) if (r.size >= 3) {
                over.wall(r, slabBot, s.z, closed = true)
                lines.polyline(r, s.z + 0.012, closed = true)
            }
            for (p in s.rings[0]) {
                x0 = min(x0, p.x)
                x1 = max(x1, p.x)
                y0 = min(y0, p.y)
                y1 = max(y1, p.y)
            }
            z0 = min(z0, s.z)
            z1 = max(z1, s.z)
        }
        over.auxBase = Double.NaN
        over.material(StationMat.PLAIN)
        if (!x0.isFinite() || model.layoutNote != null) {
            for (t in solid.tracks) {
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
            for (l in solid.labels) {
                x0 = min(x0, l.x)
                x1 = max(x1, l.x)
                y0 = min(y0, l.y)
                y1 = max(y1, l.y)
                z0 = min(z0, l.z)
                z1 = max(z1, l.z)
            }
        }
        if (!x0.isFinite()) {
            val b = model.graph.nodes
            x0 = b.minOfOrNull { it.x } ?: -100.0
            x1 = b.maxOfOrNull { it.x } ?: 100.0
            y0 = b.minOfOrNull { it.y } ?: -100.0
            y1 = b.maxOfOrNull { it.y } ?: 100.0
            z0 = model.levels.minOfOrNull { it.z } ?: 0.0
            z1 = model.levels.maxOfOrNull { it.z } ?: 0.0
        }
        // platforms, tinted distinctly over the floor (from above)
        for (a in model.areas) if (a.kind == Station3D.AreaKind.PLATFORM && a.ring.size >= 3) {
            val lv = A.snap(a.level)
            fb.add(
                listOf(a.ring) + a.holes,
                model.z(a.level) + 0.012,
                lv,
                mixColor(top(lv), C.platform, 0.56),
                pushedBack = true,
                mode = Fill.OVERHEAD,
            )
        }
        // walls, kerbs, railings from above: low, with base contact occlusion and Fresnel glass balustrades
        for (w in solid.walls) if (w.line.size >= 2) {
            val lv = A.snap(w.level)
            over.levels(lv)
            lines.levels(lv)
            when (w.kind) {
                "edge" -> {
                    over.color(C.kerb, 1f)
                    over.material(StationMat.PLAIN, KERB_H / OS)
                    over.auxBase = w.z
                    over.auxConst = Float.NaN
                    over.wall(w.line, w.z, w.z + KERB_H / OS)
                }
                "rail" -> {
                    over.color(C.railing)
                    over.material(StationMat.PLAIN)
                    over.auxBase = Double.NaN
                    over.auxConst = StationMat.AUX_GLASS
                    over.wall(w.line, w.z, w.z + RAIL_H / OS)
                    lines.color(C.glassEdge, 0.54f)
                    lines.auxConst = StationMat.LINE_FADE_STRONG
                    lines.polyline(w.line, w.z + RAIL_H / OS)
                }
                else -> {
                    over.color(C.partition, 1f)
                    over.material(StationMat.PLAIN, WALL_H / OS)
                    over.auxBase = w.z
                    over.auxConst = Float.NaN
                    over.wall(w.line, w.z, w.z + WALL_H / OS)
                    lines.color(C.outline, 0.20f)
                    lines.auxConst = StationMat.LINE_FADE_SOFT
                    lines.polyline(w.line, w.z + WALL_H / OS)
                }
            }
        }
        over.auxBase = Double.NaN
        over.auxConst = Float.NaN
        over.material(StationMat.PLAIN)
        // rooms as low blocks, tinted by their kind, with darker shaded walls and a crisp top rim
        val labels = ArrayList<SceneLabel>()
        for (r in solid.rooms) if (r.ring.size >= 3) {
            val lv = A.snap(r.level)
            over.levels(lv)
            lines.levels(lv)
            val topCol = mixColor(C.room, if (r.kind == "room") C.room else pinColor(r.kind), 0.30)
            val h0 = r.z + 0.01
            val h1 = r.z + min(r.height, ROOM_H) / OS
            over.color(scaleColor(topCol, 0.78), 1f)
            over.material(StationMat.PLAIN, h1 - h0)
            over.auxBase = h0
            over.wall(r.ring, h0, h1, closed = true)
            over.auxBase = Double.NaN
            over.material(StationMat.PLAIN)
            over.color(topCol, 1f)
            over.flat(r.ring, h1)
            lines.color(C.outline, 0.34f)
            lines.auxConst = StationMat.LINE_FADE_MED
            lines.polyline(r.ring, h1 + 0.008, closed = true)
            if (r.name.isNotEmpty()) {
                val cx = r.ring.sumOf { it.x } / r.ring.size
                val cy = r.ring.sumOf { it.y } / r.ring.size
                labels.add(SceneLabel(r.name, "room", cx, r.z + 2.9, -cy, lv))
            }
        }
        // shops and services mapped as points: a stick and a coloured head, named close up
        for (p in solid.pins) {
            val lv = A.snap(p.level)
            over.levels(lv)
            pin(over, p.x, p.y, p.z, pinColor(p.kind), OS)
            if (p.name.isNotEmpty()) labels.add(SceneLabel(p.name, "room", p.x, p.z + 2.9 / OS, -p.y, lv))
        }
        // stairs, escalators, ramps, lifts
        connectors(A, C, main, over, pov, lines)
        // tracks from above: a dark bed and blended steel rails (a tram's rails in the street)
        for (t in solid.tracks) if (t.line.size >= 2) {
            val lv = A.trackLevel(t)
            val tram = t.kind == "tram"
            over.levels(lv)
            lines.levels(lv)
            if (!tram) {
                over.color(C.track, 1f)
                over.ribbon(t.line.map { StationSolid.P3(it.x, it.y, t.z) }, 3.0)
            }
            lines.color(C.rail, 0.76f)
            lines.auxConst = StationMat.LINE_FADE_STRONG
            val gauge = if (tram || t.kind == "narrow_gauge") 0.5 else 0.72
            for (s in listOf(-gauge, gauge)) lines.polyline(
                offsetLine(t.line, s),
                t.z + (if (tram) 0.04 else 0.15) / OS,
            )
        }
        // labels: platforms, places, entrances (sectors come with the way)
        for (l in solid.labels) if (l.kind != "sector" && l.text.isNotEmpty()) {
            labels.add(
                SceneLabel(l.text, l.kind, l.x, l.z + if (l.kind == "platform") 2.2 else 3.2, -l.y, A.levelOfZ(l.z)),
            )
        }
        // the buildings round it, to find your way outside too: quiet footprints (never compete with the station)
        lines.color(C.outline, 0.22f)
        lines.auxConst = StationMat.LINE_FADE_SOFT
        for (s in solid.shell) if (s.kind != "deck" && s.ring.size >= 3) {
            val h = s.base + 0.08 / OS
            lines.levels(A.levelOfZ(s.base))
            lines.polyline(s.ring, h, closed = true)
            for (hole in s.holes) if (hole.size >= 3) lines.polyline(hole, h, closed = true)
        }
        if (model.layoutNote != null && solid.shell.isNotEmpty()) {
            lines.color(C.outline, 0.28f)
            lines.auxConst = StationMat.LINE_FADE_MED
            for (s in solid.shell) if (s.ring.size >= 3 && s.top > s.base) {
                val lv = A.levelOfZ(s.base)
                over.levels(lv)
                over.color(C.room, 0.34f)
                over.prism(s.ring, s.holes, s.base, s.top)
                lines.levels(lv)
                outline(lines, s.ring, s.base, s.top)
                for (hole in s.holes) if (hole.size >= 3) outline(lines, hole, s.base, s.top)
            }
        }
        lines.auxConst = Float.NaN
        // and, when asked for, as faint volumes (including surveyed 3D swissBUILDINGS3D roofs/canopies/halls in
        // shellMesh)
        val sb = MeshBuilder(1 shl 13)
        if (buildings) {
            sb.color(C.shell)
            sb.levels(-1000.0)
            for (sm in model.shellMesh) {
                val pos = sm.positions
                val idx = sm.indices
                var i = 0
                while (i + 2 < idx.size) {
                    val ia = idx[i] * 3
                    val ib = idx[i + 1] * 3
                    val ic = idx[i + 2] * 3
                    i += 3
                    sb.tri(
                        pos[ia],
                        pos[ia + 1],
                        pos[ia + 2],
                        pos[ib],
                        pos[ib + 1],
                        pos[ib + 2],
                        pos[ic],
                        pos[ic + 1],
                        pos[ic + 2],
                    )
                }
            }
            if (model.layoutNote == null) {
                for (s in solid.shell) if (
                    (s.kind == "building" || s.kind == "roof") && s.ring.size >= 3 && s.top > s.base
                ) {
                    sb.prism(s.ring, s.holes, s.base, s.top)
                }
            }
        }
        // first person: walls to the ceiling, ceilings, stone floors, shop fronts, the track trough, the survey
        StationFirstPersonDress.build(A, C, pov, fb)
        // what the model measured in place: sector signs, clocks, ticket machines (squashed LOD from above, full detail
        // at eye height)
        StationProps.build(A, model.props, C, over, squash = OS)
        StationProps.build(A, model.props, C, pov, squash = 1.0)
        val box = doubleArrayOf(x0, z0, -y1, x1, z1 + 3, -y0)
        return StationScene(
            main.build(),
            sb.build(),
            fb.mb.build().data,
            fb.fills,
            labels,
            box,
            over.build(),
            pov.build(),
            lines.build(),
        )
    }

    /** A prism's lines (the web's edges at 40°): its top and foot, and the uprights where the outline turns sharply. */
    private fun outline(m: MeshBuilder, ring: List<XY>, h0: Double, h1: Double) {
        val n = if (ring.size >= 2 && ring[0] == ring[ring.size - 1]) ring.size - 1 else ring.size
        if (n < 2) return
        for (i in 0 until n) {
            val p = ring[i]
            val q = ring[(i + 1) % n]
            m.line(p.x, p.y, h1, q.x, q.y, h1)
            m.line(p.x, p.y, h0, q.x, q.y, h0)
            val o = ring[(i + n - 1) % n]
            val ax = p.x - o.x
            val ay = p.y - o.y
            val bx = q.x - p.x
            val by = q.y - p.y
            val la = hypot(ax, ay)
            val lb = hypot(bx, by)
            if (la > 1e-6 && lb > 1e-6 && (ax * bx + ay * by) / (la * lb) < 0.766) m.line(p.x, p.y, h0, p.x, p.y, h1)
        }
    }

    /** A pin: a stick and a coloured head; [squash] the view's stretch it is drawn for (heights divided by it). */
    internal fun pin(m: MeshBuilder, x: Double, y: Double, z: Double, color: Int, squash: Double) {
        m.color(scaleColor(color, 0.8), 1f)
        m.box(x, y, 0.14, 0.14, z, z + 1.6 / squash)
        m.color(color, 1f)
        m.ball(x, y, z + 1.8 / squash, 0.45, squash)
    }

    // MARK: stairs, escalators, ramps and lifts

    private fun connectors(
        A: StationArch,
        C: StationPalette,
        main: MeshBuilder,
        over: MeshBuilder,
        pov: MeshBuilder,
        lines: MeshBuilder,
    ) {
        val all = listOf(main, over, pov, lines)
        for (c in A.solid.connectors) {
            if (c.kind == "elevator") {
                val xy = c.xy ?: continue
                if (c.zs.isEmpty()) continue
                val zs = c.zs.distinct().sorted()
                val lo = zs.first()
                val hi = zs.last()
                val sq =
                    listOf(
                        XY(xy.x - 1, xy.y - 1),
                        XY(xy.x + 1, xy.y - 1),
                        XY(xy.x + 1, xy.y + 1),
                        XY(xy.x - 1, xy.y + 1),
                    )
                val posts =
                    listOf(
                        XY(xy.x - 0.97, xy.y - 0.97),
                        XY(xy.x + 0.97, xy.y - 0.97),
                        XY(xy.x + 0.97, xy.y + 0.97),
                        XY(xy.x - 0.97, xy.y + 0.97),
                    )
                // glass shaft segmented per served floor interval so floor cutaway lifts upper shaft storeys cleanly
                for (k in 0 until zs.size - 1) {
                    val zA = zs[k]
                    val zB = zs[k + 1]
                    if (zB - zA < 0.05) continue
                    val lvA = A.levelOfZ(zA)
                    val lvB = A.levelOfZ(zB)
                    over.levels(lvA, lvB)
                    pov.levels(lvA, lvB)
                    lines.levels(lvA, lvB)
                    over.color(C.glass)
                    over.auxConst = StationMat.AUX_GLASS
                    over.wall(sq, zA, zB, closed = true)
                    over.auxConst = Float.NaN
                    pov.color(C.glass)
                    pov.auxConst = StationMat.AUX_GLASS
                    pov.wall(sq, zA, zB, closed = true)
                    pov.auxConst = Float.NaN
                    pov.color(C.glassEdge, 1f)
                    for (pt in posts) pov.box(pt.x, pt.y, 0.055, 0.055, zA, zB)
                    lines.color(C.glassEdge, 0.58f)
                    lines.auxConst = StationMat.LINE_FADE_STRONG
                    if (k == 0) lines.polyline(sq, zA, closed = true)
                    for (p in sq) lines.line(p.x, p.y, zA, p.x, p.y, zB)
                }
                val lvHi = A.levelOfZ(hi)
                over.levels(lvHi)
                pov.levels(lvHi)
                lines.levels(lvHi)
                over.color(C.glass)
                over.auxConst = StationMat.AUX_GLASS
                over.prism(sq, hi, hi + 2.6 / OS)
                if (zs.size == 1) over.flatDown(sq, lo)
                over.auxConst = Float.NaN
                pov.color(C.glass)
                pov.auxConst = StationMat.AUX_GLASS
                pov.prism(sq, hi, hi + 2.6)
                if (zs.size == 1) pov.flatDown(sq, lo)
                pov.auxConst = Float.NaN
                pov.color(C.glassEdge, 1f)
                for (pt in posts) pov.box(pt.x, pt.y, 0.055, 0.055, hi, hi + 2.6)
                lines.color(C.glassEdge, 0.58f)
                lines.auxConst = StationMat.LINE_FADE_STRONG
                if (zs.size == 1) lines.polyline(sq, lo, closed = true)
                lines.polyline(sq, hi + 2.6 / OS, closed = true)
                for (p in sq) lines.line(p.x, p.y, hi, p.x, p.y, hi + 2.6 / OS)
                main.material(StationMat.UNLIT)
                main.color(C.glassEdge, 1f)
                for (z in zs) {
                    main.levels(A.levelOfZ(z))
                    main.annulus(xy.x, xy.y, z + 0.03, 1.25, 1.5)
                }
                main.material(StationMat.PLAIN)
                continue
            }
            if (c.pts.size < 2) continue
            val zs = c.pts.map { it.z }
            all.forEach { it.levels(A.levelOfZ(zs.min()), A.levelOfZ(zs.max())) }
            val totalRise = abs(c.pts.last().z - c.pts.first().z).takeIf { it > 1e-6 } ?: 1.0
            // an end that reaches no floor (a street bridge or a pavement the model has no area for): a landing to step
            // onto
            for ((k, k2) in listOf(0 to 1, c.pts.size - 1 to c.pts.size - 2)) {
                val p = c.pts[k]
                val q = c.pts[k2]
                if (A.onSlab(p.x, p.y, p.z)) continue
                val ox = p.x - q.x
                val oy = p.y - q.y
                val ol = hypot(ox, oy)
                if (ol < 0.01) continue
                val ux = ox / ol
                val uy = oy / ol
                val w = min(c.width, 2.4) + 0.4
                val h0 = p.z - SLAB_T / OS - 0.02
                val h1 = p.z - 0.02
                main.color(C.step, 1f)
                main.orientedBox(p.x + ux, p.y + uy, ux, uy, 2.0, w, h0, h1)
                val bx = -uy * w / 2
                val by = ux * w / 2
                val cx = p.x + ux
                val cy = p.y + uy
                val lr =
                    listOf(
                        XY(cx - ux - bx, cy - uy - by),
                        XY(cx + ux - bx, cy + uy - by),
                        XY(cx + ux + bx, cy + uy + by),
                        XY(cx - ux + bx, cy - uy + by),
                    )
                lines.color(C.outline, 0.30f)
                lines.auxConst = StationMat.LINE_FADE_MED
                lines.polyline(lr, h1 + 0.008, closed = true)
            }
            if (c.kind != "escalator" && c.kind != "stairs") {
                ramp(C, main, pov, lines, c.pts, min(c.width, 3.0))
                continue
            }
            for (si in 0 until c.pts.size - 1) {
                val p0 = c.pts[si]
                val p1 = c.pts[si + 1]
                val d3 =
                    sqrt((p1.x - p0.x) * (p1.x - p0.x) + (p1.y - p0.y) * (p1.y - p0.y) + (p1.z - p0.z) * (p1.z - p0.z))
                if (d3 < 0.05 || !d3.isFinite()) continue
                if (abs(p1.z - p0.z) < 0.05) {
                    main.color(C.step, 1f)
                    main.ribbon(listOf(p0, p1), min(c.width, 2.4), 0.03)
                    continue
                }
                when {
                    c.kind == "escalator" -> escalator(C, main, over, pov, lines, p0, p1, c.dir, c.width)
                    c.kind == "stairs" && !c.steep && c.steps != null ->
                        stairFlight(
                            C,
                            main,
                            pov,
                            lines,
                            p0,
                            p1,
                            c.steps * abs(p1.z - p0.z) / totalRise,
                            min(c.width, 2.4),
                        )
                    else -> slope(C, main, p0, p1, min(c.width, 2.4))
                }
            }
        }
        listOf(main, over, pov).forEach {
            it.material(StationMat.PLAIN)
            it.auxBase = Double.NaN
            it.auxConst = Float.NaN
        }
        lines.material(StationMat.UNLIT)
        lines.auxConst = Float.NaN
    }

    /**
     * An escalator: its steps as a band in the colour of its direction with chevrons pointing the way it runs, the
     * truss under them (a closed body, so it reads as a machine), glass balustrades and a handrail along their top.
     */
    private fun escalator(
        C: StationPalette,
        main: MeshBuilder,
        over: MeshBuilder,
        pov: MeshBuilder,
        lines: MeshBuilder,
        p0: StationSolid.P3,
        p1: StationSolid.P3,
        dir: String?,
        width: Double,
    ) {
        val (lo, hi) = if (p1.z >= p0.z) p0 to p1 else p1 to p0
        val (from, to) = if (dir == "down") hi to lo else lo to hi
        val w = width.coerceIn(1.0, 1.2)
        val col =
            when (dir) {
                "up" -> C.escUp
                "down" -> C.escDown
                else -> C.escBoth
            }
        val dx = to.x - from.x
        val dy = to.y - from.y
        val dz = to.z - from.z
        val L = hypot(dx, dy)
        if (L < 1e-4) return
        val sx = -dy / L
        val sy = dx / L
        main.color(scaleColor(col, 0.86), 1f)
        main.ribbon(listOf(from, to), w, 0.06)
        if (dir == "up" || dir == "down") {
            // a mitered V-chevron every 1.4 m on the step plane, its point towards where it goes
            main.color(mixColor(col, 0xFFFFFFFF.toInt(), 0.52), 1f)
            val len3 = sqrt(L * L + dz * dz)
            fun chevPt(f: Double, lat: Double) =
                StationSolid.P3(from.x + dx * f + sx * lat, from.y + dy * f + sy * lat, from.z + dz * f + 0.072)
            var k = 0
            while ((k + 1) * 1.4 <= len3 + 1e-6) {
                val fTip = (k * 1.4 + 1.0) / len3
                val fNotch = (k * 1.4 + 0.78) / len3
                val fOutF = (k * 1.4 + 0.70) / len3
                val fOutB = (k * 1.4 + 0.48) / len3
                val wing = 0.34 * w
                main.quad(chevPt(fNotch, 0.0), chevPt(fTip, 0.0), chevPt(fOutF, wing), chevPt(fOutB, wing))
                main.quad(chevPt(fTip, 0.0), chevPt(fNotch, 0.0), chevPt(fOutB, -wing), chevPt(fOutF, -wing))
                k++
            }
        }
        val half = w / 2 + 0.12
        val inner = w / 2
        val depth = 0.8
        fun top(p: StationSolid.P3, sgn: Double, up: Double) =
            StationSolid.P3(p.x + sx * half * sgn, p.y + sy * half * sgn, p.z + up)
        fun topIn(p: StationSolid.P3, sgn: Double, up: Double) =
            StationSolid.P3(p.x + sx * inner * sgn, p.y + sy * inner * sgn, p.z + up)
        main.color(C.truss, 1f)
        for (sgn in listOf(1.0, -1.0)) {
            main.quad(top(from, sgn, -depth), top(to, sgn, -depth), top(to, sgn, 0.14), top(from, sgn, 0.14))
            main.quad(topIn(from, sgn, 0.06), topIn(to, sgn, 0.06), topIn(to, sgn, 0.14), topIn(from, sgn, 0.14))
            main.quad(topIn(from, sgn, 0.14), topIn(to, sgn, 0.14), top(to, sgn, 0.14), top(from, sgn, 0.14))
        }
        main.color(scaleColor(C.riser, 0.7), 1f)
        main.quad(top(from, 1.0, -depth), top(from, -1.0, -depth), top(to, -1.0, -depth), top(to, 1.0, -depth))
        main.color(C.truss, 1f)
        for (p in listOf(from, to)) main.quad(
            top(p, 1.0, -depth),
            top(p, -1.0, -depth),
            top(p, -1.0, 0.14),
            top(p, 1.0, 0.14),
        )
        // glass and the handrail: from above as high as the web's (in its stretch), in first person at true height
        for ((m, gh) in listOf(over to 0.95 / OS, pov to 0.95)) {
            m.color(C.glass)
            m.auxConst = StationMat.AUX_GLASS
            for (sgn in listOf(1.0, -1.0)) m.quad(
                top(from, sgn, 0.14),
                top(to, sgn, 0.14),
                top(to, sgn, 0.14 + gh),
                top(from, sgn, 0.14 + gh),
            )
            m.auxConst = Float.NaN
        }
        lines.color(C.handrail, 0.74f)
        lines.auxConst = StationMat.LINE_FADE_STRONG
        pov.color(C.handrail, 1f)
        for (sgn in listOf(1.0, -1.0)) {
            val a = top(from, sgn, 0.14 + 0.95 / OS)
            val b = top(to, sgn, 0.14 + 0.95 / OS)
            lines.line(a.x, a.y, a.z, b.x, b.y, b.z)
            pov.tube(top(from, sgn, 0.14 + 0.97), top(to, sgn, 0.14 + 0.97), 0.045)
        }
    }

    /**
     * A flight of stairs as one closed solid: its steps (risers and treads), the two strings along its sides down to a
     * sloping underside, and the handrails (in first person a balustrade under each). As many steps as it has, but
     * never treads under 28 cm in plan: finer than that they alias into noise from afar.
     */
    private fun stairFlight(
        C: StationPalette,
        main: MeshBuilder,
        pov: MeshBuilder,
        lines: MeshBuilder,
        p0: StationSolid.P3,
        p1: StationSolid.P3,
        steps: Double,
        w: Double,
    ) {
        val (lo, hi) = if (p1.z >= p0.z) p0 to p1 else p1 to p0
        val rx = hi.x - lo.x
        val ry = hi.y - lo.y
        val dz = hi.z - lo.z
        val runLen = hypot(rx, ry)
        if (runLen < 0.2 || dz < 0.05 || !runLen.isFinite()) return
        val n = max(2, min(min(steps.roundToInt(), 24), floor(runLen / 0.28).toInt()))
        val sx = -ry / runLen * w / 2
        val sy = rx / runLen * w / 2
        val t = min(0.45, dz * 0.5) // how deep the strings go under the nosing line
        fun at(f: Double, z: Double, sgn: Double) =
            StationSolid.P3(lo.x + rx * f + sx * sgn, lo.y + ry * f + sy * sgn, z)
        fun under(f: Double) = max(lo.z, lo.z + dz * f - t)
        val tCol = C.step
        val rCol = C.riser
        val sCol = mixColor(C.riser, C.step, 0.35)
        val uCol = scaleColor(C.riser, 0.7)
        for (k in 0 until n) {
            // the top tread a little under the floor it reaches (no flicker where they meet)
            val f0 = k.toDouble() / n
            val f1 = (k + 1).toDouble() / n
            val yb = lo.z + dz * k / n
            val yt = lo.z + dz * (k + 1) / n - if (k == n - 1) 0.02 else 0.0
            main.color(rCol, 1f)
            main.quad(at(f0, yb, 1.0), at(f0, yb, -1.0), at(f0, yt, -1.0), at(f0, yt, 1.0))
            main.color(tCol, 1f)
            main.quad(at(f0, yt, 1.0), at(f0, yt, -1.0), at(f1, yt, -1.0), at(f1, yt, 1.0))
        }
        // the strings: from the floor and the sloping underside up to a straight line 12 cm over the nosings
        val fc = min(1.0, t / max(dz, 1e-3))
        fun topZ(f: Double) = min(hi.z, lo.z + dz * (f + 1.0 / n)) + 0.12
        val sw = (w / 2 + 0.06) / (w / 2)
        fun atS(f: Double, z: Double, sgn: Double) = at(f, z, sgn * sw)
        val inset = 0.12 / (w / 2)
        for (sgn in listOf(1.0, -1.0)) {
            val sIn = sgn - sgn * inset
            main.color(sCol, 1f)
            main.quad(atS(0.0, lo.z, sgn), atS(fc, lo.z, sgn), atS(fc, topZ(fc), sgn), atS(0.0, topZ(0.0), sgn))
            main.quad(atS(fc, lo.z, sgn), atS(1.0, under(1.0), sgn), atS(1.0, topZ(1.0), sgn), atS(fc, topZ(fc), sgn))
            main.quad(at(0.0, lo.z, sIn), at(1.0, hi.z, sIn), at(1.0, topZ(1.0), sIn), at(0.0, topZ(0.0), sIn))
            main.color(tCol, 1f)
            main.quad(
                atS(0.0, topZ(0.0), sgn),
                atS(1.0, topZ(1.0), sgn),
                at(1.0, topZ(1.0), sIn),
                at(0.0, topZ(0.0), sIn),
            )
        }
        main.color(uCol, 1f)
        if (fc < 1)
            main.quad(at(fc, lo.z, 1.0), at(1.0, under(1.0), 1.0), at(1.0, under(1.0), -1.0), at(fc, lo.z, -1.0))
        main.color(sCol, 1f)
        main.quad(at(1.0, under(1.0), 1.0), at(1.0, under(1.0), -1.0), at(1.0, hi.z, -1.0), at(1.0, hi.z, 1.0))
        // handrails: from above as blended lines (as high as the web's in its stretch); in first person on a
        // balustrade, 0.9 m up
        lines.color(C.handrail, 0.74f)
        lines.auxConst = StationMat.LINE_FADE_STRONG
        for (sgn in listOf(1.0, -1.0)) {
            val a = at(0.0, lo.z + 0.9 / OS, sgn * 0.96)
            val b = at(1.0, hi.z + 0.9 / OS, sgn * 0.96)
            lines.line(a.x, a.y, a.z, b.x, b.y, b.z)
            val r0 = atS(0.0, topZ(0.0), sgn)
            val r1 = atS(1.0, topZ(1.0), sgn)
            val h0 = lo.z + dz / n + 0.9
            val h1 = hi.z + 0.9
            pov.color(sCol, 1f)
            pov.quad(r0, r1, StationSolid.P3(r1.x, r1.y, h1 - 0.04), StationSolid.P3(r0.x, r0.y, h0 - 0.04))
            pov.color(C.handrail, 1f)
            pov.tube(StationSolid.P3(r0.x, r0.y, h0), StationSolid.P3(r1.x, r1.y, h1), 0.03)
        }
    }

    /**
     * A ramp as one joined solid across all polyline bends (no V-notch ribbon gaps): deck, raised concrete kerbs,
     * structural fascias and sloping underside in [main]; handrail lines in [lines]; and in first person ([pov]),
     * architectural cast-concrete retaining cheek walls (closing underground-to-landing chutes flush to the upper slab
     * without poking above it) or waist-high balustrades on elevated spans, plus continuous handrails and posts.
     */
    private fun ramp(
        C: StationPalette,
        main: MeshBuilder,
        pov: MeshBuilder,
        lines: MeshBuilder,
        rawPts: List<StationSolid.P3>,
        w: Double,
    ) {
        val pts = ArrayList<StationSolid.P3>(rawPts.size)
        for (p in rawPts) {
            if (!p.x.isFinite() || !p.y.isFinite() || !p.z.isFinite()) continue
            val prev = pts.lastOrNull()
            if (prev == null || hypot(p.x - prev.x, p.y - prev.y) >= 0.05) pts.add(p)
        }
        if (pts.size < 2) return
        val n = pts.size
        val hw = max(0.4, w * 0.5)
        val kerbOut = hw + 0.14
        val wallIn = hw + 0.04
        val wallOut = hw + 0.24
        val railOff = hw + 0.01

        val segLen = DoubleArray(n - 1)
        val nx = DoubleArray(n - 1)
        val ny = DoubleArray(n - 1)
        for (i in 0 until n - 1) {
            val dx = pts[i + 1].x - pts[i].x
            val dy = pts[i + 1].y - pts[i].y
            val l = hypot(dx, dy)
            segLen[i] = l
            nx[i] = -dy / l
            ny[i] = dx / l
        }
        // Per-vertex clamped miter vectors so bends join cleanly without V-notch gaps or inner-corner foldback.
        val mx = DoubleArray(n)
        val my = DoubleArray(n)
        mx[0] = nx[0]
        my[0] = ny[0]
        mx[n - 1] = nx[n - 2]
        my[n - 1] = ny[n - 2]
        for (i in 1 until n - 1) {
            val sx = nx[i - 1] + nx[i]
            val sy = ny[i - 1] + ny[i]
            val sl = hypot(sx, sy)
            if (sl < 1e-4) {
                mx[i] = nx[i]
                my[i] = ny[i]
            } else {
                val bx = sx / sl
                val by = sy / sl
                val dot = (bx * nx[i] + by * ny[i]).coerceIn(0.55, 1.0)
                val sinHalf = sqrt(max(0.0, 1.0 - dot * dot))
                val minL = min(segLen[i - 1], segLen[i])
                var scale = min(1.0 / dot, 1.45)
                if (sinHalf > 1e-4 && wallOut * sinHalf * scale > minL * 0.45) {
                    scale = max(1.0, (minL * 0.45) / (wallOut * sinHalf))
                }
                mx[i] = bx * scale
                my[i] = by * scale
            }
        }

        val zMin = pts.minOf { it.z }
        val zMax = pts.maxOf { it.z }
        val rise = zMax - zMin
        val underChute = zMin < -0.8 && rise >= 1.5
        val deckLift = 0.05
        val kerbTop = 0.18
        val slabT = 0.45

        fun underZ(p: StationSolid.P3) = if (rise > 0.2) max(zMin, p.z - slabT) else p.z - 0.35
        fun pt(i: Int, lat: Double, z: Double) = StationSolid.P3(pts[i].x + mx[i] * lat, pts[i].y + my[i] * lat, z)

        val sCol = mixColor(C.riser, C.step, 0.35)
        val uCol = scaleColor(C.riser, 0.7)
        val wallInCol = scaleColor(C.povWall, 0.96)
        val wallOutCol = scaleColor(C.povWall, 0.88)

        for (i in 0 until n - 1) {
            val p0 = pts[i]
            val p1 = pts[i + 1]
            val d0 = p0.z + deckLift
            val d1 = p1.z + deckLift
            val k0 = p0.z + kerbTop
            val k1 = p1.z + kerbTop
            val u0 = underZ(p0)
            val u1 = underZ(p1)
            main.color(C.step, 1f)
            main.quad(pt(i, -hw, d0), pt(i + 1, -hw, d1), pt(i + 1, hw, d1), pt(i, hw, d0))
            main.color(uCol, 1f)
            main.quad(pt(i, kerbOut, u0), pt(i + 1, kerbOut, u1), pt(i + 1, -kerbOut, u1), pt(i, -kerbOut, u0))
            for (sgn in listOf(1.0, -1.0)) {
                val latIn = hw * sgn
                val latOut = kerbOut * sgn
                main.color(sCol, 1f)
                main.quad(pt(i, latIn, d0), pt(i + 1, latIn, d1), pt(i + 1, latIn, k1), pt(i, latIn, k0))
                main.quad(pt(i, latOut, u0), pt(i + 1, latOut, u1), pt(i + 1, latOut, k1), pt(i, latOut, k0))
                main.color(C.step, 1f)
                main.quad(pt(i, latIn, k0), pt(i + 1, latIn, k1), pt(i + 1, latOut, k1), pt(i, latOut, k0))
            }
        }
        main.color(sCol, 1f)
        for (idx in listOf(0, n - 1)) {
            val p = pts[idx]
            val u = underZ(p)
            val d = p.z + deckLift
            main.quad(pt(idx, -kerbOut, u), pt(idx, kerbOut, u), pt(idx, kerbOut, d), pt(idx, -kerbOut, d))
        }

        val segSloped =
            BooleanArray(n - 1) { i ->
                val dz = abs(pts[i + 1].z - pts[i].z)
                dz >= 0.05 && (segLen[i] < 1e-4 || dz / segLen[i] >= 0.02)
            }
        val wantSide = BooleanArray(n - 1) { i -> segSloped[i] || (!underChute && rise >= 0.4 && segLen[i] < 18.0) }
        val chuteCapZ = zMax - 0.02
        for (i in 0 until n - 1) {
            if (!wantSide[i]) continue
            val p0 = pts[i]
            val p1 = pts[i + 1]
            val isChuteSeg = underChute && segSloped[i] && min(p0.z, p1.z) < zMax - 0.15
            val u0 = underZ(p0)
            val u1 = underZ(p1)
            val top0 = if (isChuteSeg) max(u0 + 0.08, chuteCapZ) else p0.z + 0.92
            val top1 = if (isChuteSeg) max(u1 + 0.08, chuteCapZ) else p1.z + 0.92
            val bot0 = if (isChuteSeg) u0 else p0.z + kerbTop
            val bot1 = if (isChuteSeg) u1 else p1.z + kerbTop
            val wIn = if (isChuteSeg) wallIn else hw + 0.02
            val wOut = if (isChuteSeg) wallOut else kerbOut
            val rLat = if (isChuteSeg) railOff else hw + 0.08

            lines.color(C.handrail, 0.74f)
            lines.auxConst = StationMat.LINE_FADE_STRONG
            for (sgn in listOf(1.0, -1.0)) {
                val la = pt(i, (hw * 0.96) * sgn, p0.z + 0.9 / OS)
                val lb = pt(i + 1, (hw * 0.96) * sgn, p1.z + 0.9 / OS)
                lines.line(la.x, la.y, la.z, lb.x, lb.y, lb.z)

                val inLat = wIn * sgn
                val outLat = wOut * sgn
                pov.material(StationMat.CONCRETE)
                pov.color(wallInCol, 1f)
                pov.quad(pt(i, inLat, bot0), pt(i + 1, inLat, bot1), pt(i + 1, inLat, top1), pt(i, inLat, top0))
                pov.color(wallOutCol, 1f)
                pov.quad(pt(i, outLat, bot0), pt(i + 1, outLat, bot1), pt(i + 1, outLat, top1), pt(i, outLat, top0))
                pov.material(StationMat.PLAIN)
                pov.color(C.step, 1f)
                pov.quad(pt(i, inLat, top0), pt(i + 1, inLat, top1), pt(i + 1, outLat, top1), pt(i, outLat, top0))

                if (i == 0 || !wantSide[i - 1]) {
                    pov.material(StationMat.CONCRETE)
                    pov.color(wallOutCol, 1f)
                    pov.quad(pt(i, inLat, bot0), pt(i, outLat, bot0), pt(i, outLat, top0), pt(i, inLat, top0))
                    pov.material(StationMat.PLAIN)
                }
                if (i + 1 == n - 1 || !wantSide[i + 1]) {
                    pov.material(StationMat.CONCRETE)
                    pov.color(wallOutCol, 1f)
                    pov.quad(
                        pt(i + 1, inLat, bot1),
                        pt(i + 1, outLat, bot1),
                        pt(i + 1, outLat, top1),
                        pt(i + 1, inLat, top1),
                    )
                    pov.material(StationMat.PLAIN)
                }

                val h0 = p0.z + 0.96
                val h1 = p1.z + 0.96
                val r0 = pt(i, rLat * sgn, h0)
                val r1 = pt(i + 1, rLat * sgn, h1)
                pov.color(C.handrail, 1f)
                pov.tube(r0, r1, 0.032)

                if (isChuteSeg && (h0 > top0 + 0.06 || h1 > top1 + 0.06)) {
                    val steps = max(1, (segLen[i] / 2.8).roundToInt())
                    for (s in 0..steps) {
                        val f = s.toDouble() / steps
                        val pz = p0.z + (p1.z - p0.z) * f
                        val hz = pz + 0.96
                        val wz = top0 + (top1 - top0) * f
                        if (hz <= wz + 0.08) continue
                        val postBot = pz + kerbTop
                        val px = r0.x + (r1.x - r0.x) * f
                        val py = r0.y + (r1.y - r0.y) * f
                        pov.tube(StationSolid.P3(px, py, postBot), StationSolid.P3(px, py, hz), 0.022)
                    }
                }
            }
        }
        pov.material(StationMat.PLAIN)
    }

    /** Stairs drawn steeper than 40° (or without a count of steps): a striped slope, not steps. */
    private fun slope(C: StationPalette, m: MeshBuilder, p0: StationSolid.P3, p1: StationSolid.P3, w: Double) {
        m.color(C.step, 1f)
        m.ribbon(listOf(p0, p1), w, 0.05)
        val dx = p1.x - p0.x
        val dy = p1.y - p0.y
        val dz = p1.z - p0.z
        val len3 = sqrt(dx * dx + dy * dy + dz * dz)
        if (len3 < 1e-4 || !len3.isFinite()) return
        m.color(multiplyColor(C.step, 0xFF8A8378.toInt()), 1f)
        var s = 0.0
        while (s + 0.11 <= len3) {
            val fa = s / len3
            val fb = (s + 0.11) / len3
            m.ribbon(
                listOf(
                    StationSolid.P3(p0.x + dx * fa, p0.y + dy * fa, p0.z + dz * fa),
                    StationSolid.P3(p0.x + dx * fb, p0.y + dy * fb, p0.z + dz * fb),
                ),
                w,
                0.06,
            )
            s += 0.6
        }
    }

    /** A polyline moved sideways by `off` metres (left of its direction for a positive value). */
    fun offsetLine(line: List<XY>, off: Double): List<XY> {
        if (line.size < 2) return line
        return line.indices.map { i ->
            val a = line[max(0, i - 1)]
            val b = line[min(line.size - 1, i + 1)]
            val dx = b.x - a.x
            val dy = b.y - a.y
            val l = max(hypot(dx, dy), 1e-6)
            XY(line[i].x - dy / l * off, line[i].y + dx / l * off)
        }
    }

    /** World position (unstretched) of a route point: x, height, −y. */
    fun world(model: Station3D.Model, p: XYL, lift: Double = 0.0) = doubleArrayOf(p.x, model.z(p.level) + lift, -p.y)

    // MARK: the way

    /**
     * The way's tube: its radius on walks and lifts, and on stairs, escalators and ramps (so the steps under it show).
     */
    private const val TUBE_R = 0.5
    private const val THIN_R = 0.24
    private const val ROUTE_LIFT = 0.3

    /**
     * The way as a tube a little above the floor, with a dark casing round it, a ball where two pieces meet and dark
     * arrowheads on top every 9 m along walks: walked steps faded, the step at hand thicker with a white casing. Always
     * drawn on top of the station (and faintly through it), so its level range is everything.
     */
    fun routeMesh(
        model: Station3D.Model,
        route: StationRouter.Route,
        C: StationPalette,
        step: Int?,
        doneUpTo: Double,
        floorLine: Boolean = false,
    ): MeshData = routeMesh(model, route, C, step, doneUpTo, floorLine, null)

    internal fun routeMesh(
        model: Station3D.Model,
        route: StationRouter.Route,
        C: StationPalette,
        step: Int?,
        doneUpTo: Double,
        floorLine: Boolean,
        way: StationFirstPersonWay?,
    ): MeshData {
        val m = MeshBuilder(1 shl 12)
        m.levels(-10000.0, 10000.0)
        val pts = route.points
        if (floorLine) return floorLineMesh(model, route, C, step, m, way)
        fun p3(p: XYL) = StationSolid.P3(p.x, p.y, model.z(p.level) + ROUTE_LIFT)
        fun stepOf(i: Int) =
            route.steps
                .indexOfFirst { it.kind != StationRouter.StepKind.ARRIVE && i >= it.from && i < it.to }
                .let { if (it < 0) route.steps.size - 1 else it }
        fun thin(si: Int) =
            route.steps.getOrNull(si)?.kind.let {
                it != null &&
                    it != StationRouter.StepKind.WALK &&
                    it != StationRouter.StepKind.ELEVATOR &&
                    it != StationRouter.StepKind.ARRIVE
            }
        var nextArrow = 4.5
        for (i in 0 until pts.size - 1) {
            val si = stepOf(i)
            val at = step != null && si == step
            val color =
                when {
                    at -> C.routeStep
                    route.dists.getOrElse(i + 1) { 0.0 } <= doneUpTo + 1e-6 && doneUpTo > 0 -> C.routeDone
                    else -> C.route
                }
            val r = (if (thin(si)) THIN_R else TUBE_R) * (if (at) 1.25 else 1.0)
            val cr = r * (if (at) 1.6 else 1.55)
            val a = p3(pts[i])
            val b = p3(pts[i + 1])
            if (sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y) + (b.z - a.z) * (b.z - a.z)) < 0.01) continue
            m.material(StationMat.CASE)
            m.color(if (at) 0xFFFFFFFF.toInt() else C.routeCase, 1f)
            if (i == 0 || at) m.ball(a.x, a.y, a.z, cr, OS)
            m.tubeN(a, b, cr, 8, OS)
            m.ball(b.x, b.y, b.z, cr, OS)
            m.material(StationMat.GLOW)
            m.color(color, 1f)
            if (i == 0 || at) m.ball(a.x, a.y, a.z, r * 1.02, OS)
            m.tubeN(a, b, r, 8, OS)
            m.ball(b.x, b.y, b.z, r * 1.02, OS)
            // which way it goes: dark arrowheads on the tube along walks (not up and down stairs or lift shafts)
            val flat = hypot(b.x - a.x, b.y - a.y)
            val d0 = route.dists.getOrElse(i) { 0.0 }
            val d1 = route.dists.getOrElse(i + 1) { d0 }
            if (thin(si) || flat < 0.3 || route.steps.getOrNull(si)?.kind == StationRouter.StepKind.ELEVATOR) {
                nextArrow = max(nextArrow, d1 + 3.0)
                continue
            }
            m.material(StationMat.UNLIT)
            m.color(C.routeCase, 1f)
            val ux = (b.x - a.x) / flat
            val uy = (b.y - a.y) / flat
            while (nextArrow <= d1 && d1 > d0) {
                val u = ((nextArrow - d0) / (d1 - d0)).coerceIn(0.0, 1.0)
                val cx = a.x + (b.x - a.x) * u
                val cy = a.y + (b.y - a.y) * u
                val cz = a.z + (b.z - a.z) * u + r * 1.3 / OS
                arrowhead(m, cx, cy, cz, ux, uy, 0.75, -0.45, -0.2, 0.45, (b.z - a.z) / flat)
                nextArrow += 9.0
            }
        }
        m.material(StationMat.PLAIN)
        // the ends: a disc at the start and one at the end
        if (pts.isNotEmpty()) {
            val s = p3(pts.first())
            val e = p3(pts.last())
            m.color(C.start, 1f)
            m.cylinder(s.x, s.y, 1.1, s.z - 0.25 / OS, s.z + 0.25 / OS)
            m.color(C.end, 1f)
            m.cylinder(e.x, e.y, 1.1, e.z - 0.25 / OS, e.z + 0.25 / OS)
            pin(m, pts.last().x, pts.last().y, model.z(pts.last().level), C.end)
        }
        return m.build()
    }

    /** Match the grade of the walk so neither the tip nor the back disappears into a ramp. */
    private fun arrowhead(
        m: MeshBuilder,
        cx: Double,
        cy: Double,
        h: Double,
        ux: Double,
        uy: Double,
        tip: Double,
        back: Double,
        notch: Double,
        half: Double,
        grade: Double,
    ) {
        val tx = cx + ux * tip
        val ty = cy + uy * tip
        val lx = cx + ux * back - uy * half
        val ly = cy + uy * back + ux * half
        val rx = cx + ux * back + uy * half
        val ry = cy + uy * back - ux * half
        val nx = cx + ux * notch
        val ny = cy + uy * notch
        val zTip = h + grade * tip
        val zBack = h + grade * back
        val zNotch = h + grade * notch
        m.tri(tx, ty, zTip, lx, ly, zBack, nx, ny, zNotch)
        m.tri(tx, ty, zTip, nx, ny, zNotch, rx, ry, zBack)
    }

    /**
     * First person: the way as a smooth, corridor-centered line on the floor (dark-edged 46 cm core ribbon, the step at
     * hand in its own colour) with a crisp arrowhead every 3.5 m in the direction you walk; over ramps above the ramp
     * deck, over stairs and escalators on their steps, and in a lift shaft a vertical post.
     */
    private fun floorLineMesh(
        model: Station3D.Model,
        route: StationRouter.Route,
        C: StationPalette,
        step: Int?,
        m: MeshBuilder,
        way: StationFirstPersonWay?,
    ): MeshData {
        val pts = route.points
        if (pts.isEmpty()) return m.build()
        val lift = 0.04
        var nextArrow = 1.8
        var runDist = 0.0
        m.material(StationMat.UNLIT)
        var prevUp = Double.NaN

        data class Piece(val stepIdx: Int, val kind: StationRouter.StepKind?, val points: List<XYL>)
        val pieces =
            if (route.steps.isEmpty()) {
                listOf(Piece(0, StationRouter.StepKind.WALK, pts))
            } else {
                route.steps.mapIndexedNotNull { si, st ->
                    if (st.kind == StationRouter.StepKind.ARRIVE || st.to <= st.from) return@mapIndexedNotNull null
                    val a = st.from.coerceIn(0, pts.size - 1)
                    val b = st.to.coerceIn(a, pts.size - 1)
                    val pList =
                        if (way != null && st.kind == StationRouter.StepKind.WALK) {
                            way.walkPoints(a, b)
                        } else {
                            pts.subList(a, b + 1)
                        }
                    Piece(si, st.kind, pList)
                }
            }

        for (pc in pieces) {
            val at = step != null && pc.stepIdx == step
            val coreColor = if (at) C.routeStep else C.route
            val run = ArrayList<StationSolid.P3>()
            fun flushRun() {
                if (run.size >= 2) {
                    m.color(C.routeCase, 1f)
                    joinedRibbon(m, run, 0.56, -0.004)
                    m.color(coreColor, 1f)
                    joinedRibbon(m, run, 0.46, 0.0)
                    m.color(C.routeCase, 1f)
                    for (k in 0 until run.size - 1) {
                        val a = run[k]
                        val b = run[k + 1]
                        val flat = hypot(b.x - a.x, b.y - a.y)
                        if (flat < 0.05) continue
                        val d0 = runDist
                        val d1 = d0 + flat
                        val ux = (b.x - a.x) / flat
                        val uy = (b.y - a.y) / flat
                        while (nextArrow <= d1) {
                            // A full arrow must fit on its own slope. Extrapolating the grade
                            // past a stair landing makes its tip float above the next floor.
                            if (abs(b.z - a.z) > 0.01) {
                                if (k == 0) nextArrow = max(nextArrow, d0 + 0.20)
                                if (nextArrow > d1 || k == run.size - 2 && nextArrow + 0.36 > d1) {
                                    nextArrow = max(nextArrow, d1 + 1.8)
                                    break
                                }
                            }
                            val u = ((nextArrow - d0) / flat).coerceIn(0.0, 1.0)
                            val cx = a.x + (b.x - a.x) * u
                            val cy = a.y + (b.y - a.y) * u
                            val cz = a.z + (b.z - a.z) * u + 0.008
                            arrowhead(m, cx, cy, cz, ux, uy, 0.36, -0.20, -0.08, 0.20, (b.z - a.z) / flat)
                            nextArrow += 3.5
                        }
                        runDist = d1
                    }
                }
                run.clear()
            }

            val sp = pc.points
            for (i in 0 until sp.size - 1) {
                val p = sp[i]
                val q = sp[i + 1]
                val slopedStair =
                    (pc.kind == StationRouter.StepKind.STAIRS || pc.kind == StationRouter.StepKind.ESCALATOR) &&
                        abs(q.level - p.level) > 1e-4
                val up =
                    when {
                        slopedStair -> 0.22
                        pc.kind == StationRouter.StepKind.RAMP -> 0.034
                        else -> 0.0
                    }
                val a = StationSolid.P3(p.x, p.y, model.z(p.level) + lift + up)
                val b = StationSolid.P3(q.x, q.y, model.z(q.level) + lift + up)
                val flat = hypot(b.x - a.x, b.y - a.y)
                if (!prevUp.isNaN() && abs(up - prevUp) > 1e-4) {
                    flushRun()
                    m.color(coreColor, 1f)
                    m.tube(StationSolid.P3(p.x, p.y, model.z(p.level) + lift + prevUp), a, 0.06)
                }
                prevUp = up
                if (flat < 0.05) {
                    flushRun()
                    m.color(coreColor, 1f)
                    m.tube(a, b, 0.06)
                    nextArrow = max(nextArrow, runDist + 1.8)
                    continue
                }
                if (run.isEmpty()) run.add(a)
                run.add(b)
            }
            flushRun()
        }
        val endPt = way?.pointAt(route.dists.lastOrNull() ?: 0.0) ?: pts.last()
        // The first-person camera stops exactly here. A tall pin would put the eye
        // inside its post, hiding the whole platform on the final step.
        val ground = model.z(endPt.level) + lift
        m.color(C.routeCase, 1f)
        m.cylinder(endPt.x, endPt.y, 0.56, ground, ground + 0.012, 24)
        m.color(C.end, 1f)
        m.cylinder(endPt.x, endPt.y, 0.48, ground + 0.012, ground + 0.018, 24)
        m.material(StationMat.PLAIN)
        return m.build()
    }

    /**
     * Draws an upward ribbon along [path] with rounded bevel fans on outer turns so bends never leave V-notch gaps or
     * fold inward.
     */
    private fun joinedRibbon(m: MeshBuilder, path: List<StationSolid.P3>, width: Double, lift: Double) {
        if (path.size < 2) return
        val hw = width * 0.5
        var prevNx = Double.NaN
        var prevNy = Double.NaN
        var prevUx = 0.0
        var prevUy = 0.0
        for (i in 0 until path.size - 1) {
            val p = path[i]
            val q = path[i + 1]
            val dx = q.x - p.x
            val dy = q.y - p.y
            val l = hypot(dx, dy)
            if (l < 1e-4 || !l.isFinite()) continue
            val ux = dx / l
            val uy = dy / l
            val nx = -uy * hw
            val ny = ux * hw
            val pz = p.z + lift
            val qz = q.z + lift
            m.quad(
                StationSolid.P3(p.x - nx, p.y - ny, pz),
                StationSolid.P3(q.x - nx, q.y - ny, qz),
                StationSolid.P3(q.x + nx, q.y + ny, qz),
                StationSolid.P3(p.x + nx, p.y + ny, pz),
            )
            if (!prevNx.isNaN() && hypot(nx - prevNx, ny - prevNy) > 0.01 * hw) {
                val turn = prevUx * uy - prevUy * ux
                val sx = prevNx + nx
                val sy = prevNy + ny
                val sl = hypot(sx, sy)
                val mx = if (sl > 1e-5) sx / sl * hw else nx
                val my = if (sl > 1e-5) sy / sl * hw else ny
                if (turn > 1e-5) {
                    // Left turn: fill outer right fan (-prevN -> -mid -> -n) with upward winding
                    m.tri(p.x, p.y, pz, p.x - prevNx, p.y - prevNy, pz, p.x - mx, p.y - my, pz)
                    m.tri(p.x, p.y, pz, p.x - mx, p.y - my, pz, p.x - nx, p.y - ny, pz)
                } else if (turn < -1e-5) {
                    // Right turn: fill outer left fan (+n -> +mid -> +prevN) with upward winding
                    m.tri(p.x, p.y, pz, p.x + nx, p.y + ny, pz, p.x + mx, p.y + my, pz)
                    m.tri(p.x, p.y, pz, p.x + mx, p.y + my, pz, p.x + prevNx, p.y + prevNy, pz)
                }
            }
            prevNx = nx
            prevNy = ny
            prevUx = ux
            prevUy = uy
        }
    }

    /** Where you are: a flat puck 1.2 m across, a little above the floor (moved by the renderer). */
    fun hereMesh(C: StationPalette): MeshData {
        val m = MeshBuilder(128)
        m.levels(-10000.0, 10000.0)
        m.color(0xFFFFFFFF.toInt(), 1f)
        val outer =
            (0 until 16).map { k ->
                val a = k * Math.PI / 8
                XY(0.75 * cos(a), 0.75 * sin(a))
            }
        m.prism(outer, 0.05, 0.2)
        m.color(C.here, 1f)
        val inner =
            (0 until 16).map { k ->
                val a = k * Math.PI / 8
                XY(0.55 * cos(a), 0.55 * sin(a))
            }
        m.prism(inner, 0.2, 0.26)
        return m.build()
    }

    private fun pin(m: MeshBuilder, x: Double, y: Double, h: Double, color: Int) {
        m.color(color, 1f)
        m.box(x, y, 0.35, 0.35, h, h + 3.2)
        m.box(x, y, 1.6, 1.6, h + 3.2, h + 4.8)
    }

    /** The walker: a diamond 1.8 m tall standing at the origin (moved by the renderer). */
    fun walkerMesh(C: StationPalette): MeshData {
        val m = MeshBuilder(64)
        m.levels(-10000.0, 10000.0)
        m.color(C.walker, 1f)
        val top = 2.6
        val mid = 1.5
        val bot = 0.4
        val r = 0.75
        val ring = listOf(XY(r, 0.0), XY(0.0, r), XY(-r, 0.0), XY(0.0, -r))
        for (i in 0 until 4) {
            val a = ring[i]
            val b = ring[(i + 1) % 4]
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
