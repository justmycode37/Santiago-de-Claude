package app.omniroute.santiago.map

import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

private const val MAX_VERTICES = 4 * 13
private const val MAX_EDGES = 96
private const val MAX_TRIANGLES = 3 * 12 * 2 + 2 * 11

/** Cross-sections from vehicle-3d.ts. Each pair is width from the centre and height as fractions. */
private val tiny = doubleArrayOf(-0.5, 0.0, -0.5, 0.8, 0.0, 1.0, 0.5, 0.8, 0.5, 0.0)
private val coarse = doubleArrayOf(
    -0.47, 0.0, -0.5, 0.45, -0.46, 0.84, -0.28, 0.99,
    0.28, 0.99, 0.46, 0.84, 0.5, 0.45, 0.47, 0.0,
)
private val fine = doubleArrayOf(
    -0.46, 0.0, -0.5, 0.12, -0.5, 0.45, -0.47, 0.8, -0.41, 0.91, -0.27, 0.98,
    0.0, 1.0, 0.27, 0.98, 0.41, 0.91, 0.47, 0.8, 0.5, 0.45, 0.5, 0.12, 0.46, 0.0,
)

internal class VehicleFace(val indices: IntArray, val edges: IntArray, val glass: Boolean)

/** Topology is shared by all coaches of a given detail and cab arrangement. */
internal class VehicleHull(val detail: Int, val rear: Boolean, val front: Boolean) {
    val rings = 2 + (if (rear) 1 else 0) + (if (front) 1 else 0)
    val section = when (detail) { 0 -> tiny; 1 -> coarse; else -> fine }
    val stride = section.size / 2
    val faces = ArrayList<VehicleFace>()
    val edges: IntArray

    init {
        val pairs = ArrayList<Int>()
        val address = HashMap<Int, Int>()
        fun face(indices: IntArray, glass: Boolean) {
            val edgeIds = IntArray(indices.size)
            for (i in indices.indices) {
                val a = indices[i]
                val b = indices[(i + 1) % indices.size]
                val key = min(a, b) * MAX_VERTICES + max(a, b)
                edgeIds[i] = address.getOrPut(key) {
                    pairs.add(a)
                    pairs.add(b)
                    pairs.size / 2 - 1
                }
            }
            faces.add(VehicleFace(indices, edgeIds, glass))
        }
        for (ring in 0 until rings - 1) for (i in 0 until stride - 1) {
            val a = ring * stride + i
            val glass = when (detail) {
                1 -> i == 1 || i == 5
                2 -> i == 2 || i == 9
                else -> false
            }
            face(intArrayOf(a, a + stride, a + stride + 1, a + 1), glass)
        }
        face(IntArray(stride) { it }, false)
        face(IntArray(stride) { rings * stride - 1 - it }, false)
        edges = pairs.toIntArray()
    }

    companion object {
        private val simple = VehicleHull(0, false, false)
        private val variants = Array(8) { VehicleHull(1 + it / 4, it and 2 != 0, it and 1 != 0) }

        fun at(lengthDp: Double, rear: Boolean, front: Boolean): VehicleHull {
            if (lengthDp < 10) return simple
            val key = (if (lengthDp < 40) 0 else 4) + (if (rear) 2 else 0) + (if (front) 1 else 0)
            return variants[key]
        }
    }
}

/**
 * One pooled carriage. The web app's design dimensions describe a vehicle symbol, never a
 * surveyed structure. Keep its wheels on the actual path. Nothing here invents a track depth.
 */
internal class ProjectedCar {
    val xy = FloatArray(MAX_VERTICES * 2)
    val xyz = FloatArray(MAX_VERTICES * 3)
    var hull = VehicleHull.at(0.0, false, false)
        private set
    var depth = 0.0
        private set
    var color: Int = 0
    var opacity = 255
    var underground = false

    fun project(
        view: MapProjection3d, body: Body, car: Int, lengthDp: Double, width: Double, height: Double,
        rearX: Double, rearY: Double, frontX: Double, frontY: Double,
    ): Boolean {
        val design = body.design ?: return false
        val dx = frontX - rearX
        val dy = frontY - rearY
        val length = hypot(dx, dy)
        if (!length.isFinite() || length <= body.gap + 0.01) return false
        val ux = dx / length
        val uy = dy / length
        val first = car == 0
        val last = car == body.cars - 1
        val shape = VehicleHull.at(lengthDp, last && body.twoCabs, first)
        val back = if (last) 0.0 else body.gap / 2
        val front = if (first) length else length - body.gap / 2
        val nose = min(design.nose, (front - back) / 3)
        var mean = 0.0
        var vertex = 0
        for (ring in 0 until shape.rings) {
            val isTip = (shape.rear && ring == 0) || (shape.front && ring == shape.rings - 1)
            val distance = when {
                ring == 0 -> back
                ring == shape.rings - 1 -> front
                shape.rear && ring == 1 -> back + nose
                else -> front - nose
            }
            val cx = rearX + distance * ux
            val cy = rearY + distance * uy
            val breadth = if (isTip) design.tipWidth * width else width
            for (i in 0 until shape.stride) {
                val across = shape.section[2 * i] * breadth
                val h = shape.section[2 * i + 1]
                val up = (if (isTip && h > 0.45) 0.45 + (h - 0.45) * design.tipTop else h) * height
                val x = cx - uy * across
                val y = cy + ux * across
                val d = view.projectMetres(x, y, up, xy, 2 * vertex)
                if (d < 0.0) return false
                mean += d
                xyz[vertex * 3] = (x - rearX).toFloat()
                xyz[vertex * 3 + 1] = (y - rearY).toFloat()
                xyz[vertex * 3 + 2] = up.toFloat()
                vertex++
            }
        }
        depth = mean / vertex
        hull = shape
        return true
    }

    /** Use differences around the first corner to avoid cancellation near a viewport edge. */
    fun facing(face: VehicleFace): Boolean {
        val idx = face.indices
        val x = xy[2 * idx[0]]
        val y = xy[2 * idx[0] + 1]
        var area = 0f
        for (i in 1 until idx.lastIndex) {
            val a = idx[i] * 2
            val b = idx[i + 1] * 2
            area += (xy[a] - x) * (xy[b + 1] - y) - (xy[a + 1] - y) * (xy[b] - x)
        }
        return area < -0.001f
    }

    /** North-west sunlight, in metres (unit vector matching vehicle-3d.ts LIGHT). */
    fun light(face: VehicleFace): Float {
        val a = face.indices[0] * 3
        val b = face.indices[1] * 3
        val c = face.indices.last() * 3
        val ux = xyz[b] - xyz[a]
        val uy = xyz[b + 1] - xyz[a + 1]
        val uz = xyz[b + 2] - xyz[a + 2]
        val vx = xyz[c] - xyz[a]
        val vy = xyz[c + 1] - xyz[a + 1]
        val vz = xyz[c + 2] - xyz[a + 2]
        val nx = uy * vz - uz * vy
        val ny = uz * vx - ux * vz
        val nz = ux * vy - uy * vx
        val scale = sqrt(nx * nx + ny * ny + nz * nz).coerceAtLeast(0.00001f)
        val dot = (-0.4191625f * nx + 0.49900296f * ny + 0.7584845f * nz) / scale
        return 0.42f + 0.62f * max(0f, dot)
    }

    /** Roof centreline back..front into out[offset..offset+3], returning side+roof hit half-width (vehicle-3d.ts roofLine). */
    fun roofSegment(out: FloatArray, offset: Int): Float {
        val stride = hull.stride
        val top = stride / 2
        val last = hull.rings - 1
        val back = top * 2
        val front = (last * stride + top) * 2
        out[offset] = xy[back]
        out[offset + 1] = xy[back + 1]
        out[offset + 2] = xy[front]
        out[offset + 3] = xy[front + 1]
        val r = min(1, last)
        val side = (r * stride) * 2
        val other = (r * stride + stride - 1) * 2
        val roof = (r * stride + top) * 2
        return max(
            hypot(xy[side] - xy[other], xy[side + 1] - xy[other + 1]) / 2f,
            hypot(xy[side] - xy[roof], xy[side + 1] - xy[roof + 1]),
        )
    }
}

/** Move a colour towards black (factor <= 1) or white (factor > 1), matching src/app/live-vehicles.ts shade(). */
internal fun shadeVehicle(rgb: Int, factor: Float): Int {
    fun channel(shift: Int): Int {
        val c = (rgb ushr shift) and 255
        val v = if (factor <= 1f) c * factor else c + (255 - c) * (factor - 1f)
        return v.roundToInt().coerceIn(0, 255)
    }
    return (0xff shl 24) or (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
}

/** Shared draw buffers. Cull rear faces, fill the visible ones, outline only the silhouette. */
internal class VehicleMesh {
    val vertices = FloatArray(MAX_TRIANGLES * 6)
    val colors = IntArray(MAX_TRIANGLES * 3)
    val lines = FloatArray(MAX_EDGES * 4)
    private val adjacency = IntArray(MAX_EDGES)
    var count = 0
        private set
    var lineCount = 0
        private set

    private fun corner(xy: FloatArray, i: Int, color: Int) {
        colors[count / 2] = color
        vertices[count++] = xy[2 * i]
        vertices[count++] = xy[2 * i + 1]
    }

    fun build(car: ProjectedCar, glass: Int) {
        count = 0
        lineCount = 0
        val shape = car.hull
        val simple = shape.detail == 0
        if (!simple) adjacency.fill(0, 0, shape.edges.size / 2)
        for (i in shape.faces.indices) {
            val face = shape.faces[i]
            if (!car.facing(face)) continue
            val shade = when {
                simple -> car.color
                face.glass && !car.underground -> glass
                else -> shadeVehicle(car.color, car.light(face))
            }
            val idx = face.indices
            for (j in 1 until idx.lastIndex) {
                corner(car.xy, idx[0], shade)
                corner(car.xy, idx[j], shade)
                corner(car.xy, idx[j + 1], shade)
            }
            if (!simple) for (edge in face.edges) adjacency[edge]++
        }
        if (simple) return
        for (i in 0 until shape.edges.size / 2) {
            if (adjacency[i] != 1) continue
            val a = shape.edges[2 * i] * 2
            val b = shape.edges[2 * i + 1] * 2
            lines[lineCount++] = car.xy[a]
            lines[lineCount++] = car.xy[a + 1]
            lines[lineCount++] = car.xy[b]
            lines[lineCount++] = car.xy[b + 1]
        }
    }
}
