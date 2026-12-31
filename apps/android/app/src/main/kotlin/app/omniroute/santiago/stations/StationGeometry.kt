package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The colours of the 3D view (ARGB), one set for light and one for dark. The later fields are the web renderer's
 * palette (apps/web/src/station3d-solid.ts `pal()`): floors from warm stone at street level to a cooler, darker blue at
 * the lowest, low light partitions with dark kerbs, the stairs' treads and risers, and first person's surfaces.
 */
data class StationPalette(
    val background: Int,
    val platform: Int,
    val glass: Int,
    val shop: Int,
    val food: Int,
    val service: Int,
    val toilets: Int = 0xFF7A5CC4.toInt(),
    val escUp: Int,
    val escDown: Int,
    val track: Int,
    val rail: Int,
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
    /** What the decks above street level go towards. */
    val floorUpper: Int = 0xFFF0EBE0.toInt(),
    /** The fine lines round floors, rooms and landings. */
    val outline: Int = 0xFF606B7A.toInt(),
    /** Walls seen from above (low, so the floor reads) and floor edges (kerbs). */
    val partition: Int = 0xFFDCD6CC.toInt(),
    val kerb: Int = 0xFF646C7A.toInt(),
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
                platform = 0xFFB8C6D8.toInt(),
                glass = 0x4874AAD9,
                shop = 0x8CE39A4B.toInt(),
                food = 0x8CD9738A.toInt(),
                service = 0x806C86B8.toInt(),
                escUp = 0xFF0F9D8A.toInt(),
                escDown = 0xFFE07B00.toInt(),
                track = 0xFF5C626B.toInt(),
                rail = 0xFFB0B7C0.toInt(),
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
                platform = 0xFF3F4C5C.toInt(),
                glass = 0x339FC2E6,
                shop = 0x8CC9823F.toInt(),
                food = 0x8CC0647A.toInt(),
                service = 0x807C96C8.toInt(),
                escUp = 0xFF0F9D8A.toInt(),
                escDown = 0xFFE07B00.toInt(),
                track = 0xFF1A1D22.toInt(),
                rail = 0xFF6B717A.toInt(),
                route = 0xFFFF5A6A.toInt(),
                routeDone = 0xFF8A7C7E.toInt(),
                routeStep = 0xFFFF8A95.toInt(),
                start = 0xFF4FD195.toInt(),
                end = 0xFFFF5A6A.toInt(),
                walker = 0xFFF5F5F7.toInt(),
                floorTop = 0xFF5A554C.toInt(),
                floorDeep = 0xFF2D3A4D.toInt(),
                floorUpper = 0xFF6E6A60.toInt(),
                outline = 0xFF8A94A3.toInt(),
                partition = 0xFF6D7480.toInt(),
                kerb = 0xFF1B2027.toInt(),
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

        fun joined(all: List<MeshData>): MeshData {
            val n = all.sumOf { it.vertexCount }
            val data = FloatArray(n * STRIDE)
            var at = 0
            for (m in all) {
                m.data.copyInto(data, at, 0, m.vertexCount * STRIDE)
                at += m.vertexCount * STRIDE
            }
            return MeshData(data, n)
        }
    }
}

/** How the shader dresses a surface. Walls and shop fronts carry their height in tenths as the fraction. */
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
}

/** Contiguous triangles in the shared floor buffer, drawn at one level and material in one of the two views. */
class Fill(
    val first: Int,
    val count: Int,
    val level: Float,
    val mode: Int,
    val y: Float,
    val mat: Int,
    val underside: Boolean,
) {
    /** The floors from above lie a little behind their outlines, so that these are not lost in them. */
    val pushedBack: Boolean
        get() = mode == OVERHEAD

    companion object {
        const val OVERHEAD = 1
        const val FIRST_PERSON = 2
    }
}

/**
 * A label in world metres (x east, height, −y), with its level and the closed room it is in (-1: none). How much it
 * matters ([priority]), from how near ([near], 0 for everywhere) and whether it is away from the way ([aside]) are as
 * the shared viewer says.
 */
class SceneLabel(
    val text: String,
    val kind: String,
    val x: Double,
    val y: Double,
    val z: Double,
    val level: Double,
    val room: Int = -1,
    val priority: Int = 0,
    val near: Double = 0.0,
    val aside: Boolean = false,
)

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
) {
    companion object {
        /** How much the shader draws the heights out from above. */
        const val STRETCH = 2.2f
    }
}

/** The puck where you are and the one who walks the way. */
internal class MarkerMesh {
    private val data = ArrayList<Float>()
    private var color = 0

    private fun tri(vararg p: DoubleArray) {
        val (a, b, c) = p.map { doubleArrayOf(it[0], it[2], -it[1]) }
        val u = DoubleArray(3) { b[it] - a[it] }
        val v = DoubleArray(3) { c[it] - a[it] }
        val n = DoubleArray(3) { u[(it + 1) % 3] * v[(it + 2) % 3] - u[(it + 2) % 3] * v[(it + 1) % 3] }
        val l = sqrt(n.sumOf { it * it })
        for (q in listOf(a, b, c)) {
            q.forEach { data.add(it.toFloat()) }
            n.forEach { data.add((it / l).toFloat()) }
            for (s in listOf(16, 8, 0)) data.add(((color shr s) and 0xFF) / 255f)
            // opaque, on all levels, plain
            data.addAll(listOf(1f, -10000f, 10000f, 0f, 0f))
        }
    }

    /** A column with [sides] sides and its top. */
    private fun column(r: Double, sides: Int, h0: Double, h1: Double, turn: Double = 0.0) {
        fun at(k: Int, h: Double) = (2 * PI * k / sides + turn).let { doubleArrayOf(r * cos(it), r * sin(it), h) }
        for (k in 0 until sides) {
            tri(at(k, h0), at(k + 1, h0), at(k + 1, h1))
            tri(at(k, h0), at(k + 1, h1), at(k, h1))
            tri(doubleArrayOf(0.0, 0.0, h1), at(k, h1), at(k + 1, h1))
        }
    }

    private fun build() = MeshData(data.toFloatArray(), data.size / MeshData.STRIDE)

    companion object {
        /** Where you are: a flat puck 1.5 m across, a little above the floor (moved by the renderer). */
        fun here(c: StationPalette): MeshData =
            MarkerMesh()
                .apply {
                    color = 0xFFFFFF
                    column(0.75, 16, 0.05, 0.2)
                    color = c.here
                    column(0.55, 16, 0.2, 0.26)
                }
                .build()

        /**
         * The walker: a diamond standing at the origin, with a pointer to the east (the renderer moves and turns it).
         */
        fun walker(c: StationPalette): MeshData =
            MarkerMesh()
                .apply {
                    color = c.walker
                    val ring = (0..4).map { doubleArrayOf(0.75 * cos(it * PI / 2), 0.75 * sin(it * PI / 2), 1.5) }
                    for ((a, b) in ring.zipWithNext()) {
                        tri(a, b, doubleArrayOf(0.0, 0.0, 2.6))
                        tri(b, a, doubleArrayOf(0.0, 0.0, 0.4))
                    }
                    color = c.route
                    column(0.7 * sqrt(2.0), 4, 0.0, 0.12, PI / 4)
                    tri(doubleArrayOf(0.7, -0.45, 0.13), doubleArrayOf(1.5, 0.0, 0.13), doubleArrayOf(0.7, 0.45, 0.13))
                }
                .build()
    }
}
