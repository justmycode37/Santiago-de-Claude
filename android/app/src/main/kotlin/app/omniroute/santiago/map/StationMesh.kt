package app.omniroute.santiago.map

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.sqrt

internal data class StationPoint(val x: Double, val y: Double, val z: Double)
internal data class FloorPlate(val z: Double, val rings: List<IntArray>)

/**
 * Ready for projection. Faces and lines share welded vertex indices. The low eight bits of a
 * face's shade are its illumination. Bit 8 distinguishes a roof from a wall.
 */
internal class StationMesh(
    val key: String,
    val frame: StationFrame,
    val vertices: FloatArray,
    val triangles: IntArray,
    val shades: IntArray,
    val outlines: IntArray,
    val creases: IntArray,
    val plates: List<FloorPlate>,
    val links: IntArray,
    val walls: IntArray,
    val roofSamples: List<StationPoint>,
    val credits: List<String>,
    val profile: StationProfile?,
)

/** Geometry common to hand-picked station shells and packed swissBUILDINGS3D exteriors. */
internal class StationMeshBuilder(
    private val key: String,
    private val frame: StationFrame,
) {
    private val points = ArrayList<StationPoint>()
    private val byCell = HashMap<Long, Int>()
    private val faces = HashSet<Long>()
    private val triangles = ArrayList<Int>()
    private val shades = ArrayList<Int>()
    private val edges = HashMap<Long, Edge>()
    private val plates = ArrayList<FloorPlate>()
    private val links = ArrayList<Int>()
    private val walls = ArrayList<Int>()
    private val roofSamples = ArrayList<Pair<Double, StationPoint>>()

    private class Edge(val a: Int, val b: Int, val normal: StationPoint) {
        var open = true
        var fold = false
        var eave = false
    }

    // Duplicate faces are common, as are coordinates that differ only by rounding. Weld within
    // the same 5 cm cell, then deduplicate faces regardless of winding. Each axis fits in 21 bits.
    private fun vertex(p: StationPoint): Int {
        require(p.x in -10000.0..10000.0 && p.y in -10000.0..10000.0 && p.z in -500.0..500.0)
        fun cell(value: Double) = (value * 20).roundToInt().toLong() and 0x1fffff
        val id = (cell(p.x) shl 42) or (cell(p.y) shl 21) or cell(p.z)
        return byCell.getOrPut(id) {
            require(points.size < 24_000)
            points.add(p)
            points.lastIndex
        }
    }

    fun plate(z: Double, rings: List<List<StationPoint>>) {
        if (z == 0.0 || (rings.firstOrNull()?.size ?: 0) < 3) return
        val contours = rings.filter { it.size >= 3 }.map { ring ->
            IntArray(ring.size) { vertex(ring[it]) }
        }
        plates.add(FloorPlate(z, contours))
    }

    fun path(line: List<StationPoint>, connector: Boolean) {
        val target = if (connector) links else walls
        for (i in 1 until line.size) {
            val a = vertex(line[i - 1])
            val b = vertex(line[i])
            if (a != b) {
                target.add(a)
                target.add(b)
            }
        }
    }

    fun exterior(positions: List<StationPoint>, indices: IntArray) {
        require(indices.size % 3 == 0 && indices.all { it in positions.indices })
        val ids = IntArray(positions.size) { vertex(positions[it]) }
        var largestRoof = 0.0
        var sample: StationPoint? = null
        for (i in indices.indices step 3) {
            val a = ids[indices[i]]
            val b = ids[indices[i + 1]]
            val c = ids[indices[i + 2]]
            if (a == b || b == c || a == c) continue
            val first = minOf(a, b, c)
            val last = maxOf(a, b, c)
            val middle = a + b + c - first - last
            val faceId = (first.toLong() shl 42) or (middle.toLong() shl 21) or last.toLong()
            if (!faces.add(faceId)) continue

            val p = points[a]
            val q = points[b]
            val r = points[c]
            val ux = q.x - p.x
            val uy = q.y - p.y
            val uz = q.z - p.z
            val vx = r.x - p.x
            val vy = r.y - p.y
            val vz = r.z - p.z
            val nx = uy * vz - uz * vy
            val ny = uz * vx - ux * vz
            val nz = ux * vy - uy * vx
            val len = sqrt(nx * nx + ny * ny + nz * nz)
            if (len < 1e-6) continue
            val normal = StationPoint(nx / len, ny / len, nz / len)
            val light = abs(-0.3 * normal.x + 0.55 * normal.y + 0.78 * normal.z).coerceAtMost(1.0)
            val roof = abs(normal.z) > 0.7
            require(shades.size < 32_000)
            shades.add((light * 255).roundToInt() + if (roof) 256 else 0)
            triangles.add(a)
            triangles.add(b)
            triangles.add(c)
            edge(a, b, normal)
            edge(b, c, normal)
            edge(c, a, normal)
            // A sample inside the roof lets MapLibre suppress the opaque extrusion below this
            // building without suppressing the surrounding block or a courtyard.
            if (roof && abs(nz) > largestRoof && maxOf(p.z, q.z, r.z) > 0.0) {
                largestRoof = abs(nz)
                sample = StationPoint((p.x + q.x + r.x) / 3, (p.y + q.y + r.y) / 3, (p.z + q.z + r.z) / 3)
            }
        }
        if (sample != null) roofSamples.add(largestRoof to sample)
    }

    private fun edge(a: Int, b: Int, normal: StationPoint) {
        val key = (minOf(a, b).toLong() shl 32) or maxOf(a, b).toLong()
        val existing = edges[key]
        if (existing == null) {
            edges[key] = Edge(a, b, normal)
            return
        }
        existing.open = false
        val original = existing.normal
        val dot = original.x * normal.x + original.y * normal.y + original.z * normal.z
        // Internal triangulation and gentle folds on a barrel vault should not form a wire grid.
        if (abs(dot) >= creaseThreshold) return
        existing.fold = true
        if ((abs(normal.z) > 0.3) != (abs(original.z) > 0.3)) existing.eave = true
    }

    /** Surveyed roof slabs have a top and an underside. Keep one stroke per eave, even
     * when the two faces have separate vertices or opposite winding. */
    private class Segment(a: StationPoint, b: StationPoint) {
        val x = (a.x + b.x) / 2
        val y = (a.y + b.y) / 2
        val z = (a.z + b.z) / 2
        val dx = b.x - a.x
        val dy = b.y - a.y
        val dz = b.z - a.z
        val length = sqrt(dx * dx + dy * dy + dz * dz)

        fun same(other: Segment): Boolean {
            if (abs(length - other.length) >= maxOf(0.5, 0.2 * other.length)) return false
            val dot = dx * other.dx + dy * other.dy + dz * other.dz
            if (abs(dot) < 0.98 * length * other.length) return false
            val ux = x - other.x
            val uy = y - other.y
            val uz = z - other.z
            return ux * ux + uy * uy + uz * uz < 0.25
        }
    }

    private fun MutableMap<Int, MutableList<Segment>>.insert(segment: Segment): Boolean {
        val x = floor(segment.x).toInt()
        val y = floor(segment.y).toInt()
        fun cell(a: Int, b: Int) = a * 65536 + b
        for (i in x - 1..x + 1) for (j in y - 1..y + 1) {
            if (get(cell(i, j))?.any { it.same(segment) } == true) return false
        }
        getOrPut(cell(x, y)) { ArrayList() }.add(segment)
        return true
    }

    fun finish(
        credits: List<String>,
        uics: Set<String> = emptySet(),
        levels: Map<Double, Double> = emptyMap(),
    ): StationMesh? {
        if (triangles.isEmpty() && plates.isEmpty() && links.isEmpty()) return null
        val outlines = ArrayList<Int>()
        val creases = ArrayList<Int>()
        val kept = HashMap<Int, MutableList<Segment>>()
        // If a ridge and the outline of a roof coincide, keep the stronger outline.
        for (pass in 0..1) for (edge in edges.values) {
            if (!edge.open && !edge.fold) continue
            val major = edge.eave || (edge.open && abs(edge.normal.z) > 0.3)
            if (major != (pass == 0)) continue
            val a = points[edge.a]
            val b = points[edge.b]
            if (abs(a.z) < 0.6 && abs(b.z) < 0.6) continue
            val segment = Segment(a, b)
            if (segment.length < (if (major) 0.3 else 1.0) || !kept.insert(segment)) continue
            val target = if (major) outlines else creases
            target.add(edge.a)
            target.add(edge.b)
        }
        val xyz = FloatArray(points.size * 3)
        points.forEachIndexed { i, p ->
            xyz[i * 3] = frame.x(p.x).toFloat()
            xyz[i * 3 + 1] = frame.y(p.y).toFloat()
            xyz[i * 3 + 2] = p.z.toFloat()
        }
        val profile = if (plates.isEmpty() || uics.isEmpty() || levels.isEmpty()) null else
            StationProfile(frame, uics, levels, plates.map { plate ->
                FloorBox(plate.z, plate.rings.first().map { points[it] })
            })
        return StationMesh(
            key, frame, xyz, triangles.toIntArray(), shades.toIntArray(),
            outlines.toIntArray(), creases.toIntArray(), plates.sortedBy { it.z },
            links.toIntArray(), walls.toIntArray(), roofSamples.sortedByDescending { it.first }.map { it.second },
            credits, profile,
        )
    }

    private companion object {
        val creaseThreshold = cos(Math.toRadians(20.0))
    }
}
