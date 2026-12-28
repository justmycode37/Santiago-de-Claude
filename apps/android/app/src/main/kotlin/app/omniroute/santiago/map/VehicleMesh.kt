package app.omniroute.santiago.map

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private const val MAX_VERTICES = 4 * 13

/** Cross-sections from vehicle-3d.ts. Each pair is width from the centre and height as fractions. */
private val tiny = doubleArrayOf(-0.5, 0.0, -0.5, 0.8, 0.0, 1.0, 0.5, 0.8, 0.5, 0.0)
private val coarse =
    doubleArrayOf(
        -0.47,
        0.0,
        -0.5,
        0.45,
        -0.46,
        0.84,
        -0.28,
        0.99,
        0.28,
        0.99,
        0.46,
        0.84,
        0.5,
        0.45,
        0.47,
        0.0,
    )
private val fine =
    doubleArrayOf(
        -0.46,
        0.0,
        -0.5,
        0.12,
        -0.5,
        0.45,
        -0.47,
        0.8,
        -0.41,
        0.91,
        -0.27,
        0.98,
        0.0,
        1.0,
        0.27,
        0.98,
        0.41,
        0.91,
        0.47,
        0.8,
        0.5,
        0.45,
        0.5,
        0.12,
        0.46,
        0.0,
    )

internal class VehicleFace(val indices: IntArray, val edges: IntArray, val glass: Boolean)

/** Topology is shared by all coaches of a given detail and cab arrangement. */
internal class VehicleHull(val detail: Int, val rear: Boolean, val front: Boolean) {
    val rings = 2 + (if (rear) 1 else 0) + (if (front) 1 else 0)
    val section =
        when (detail) {
            0 -> tiny
            1 -> coarse
            else -> fine
        }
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
                edgeIds[i] =
                    address.getOrPut(key) {
                        pairs.add(a)
                        pairs.add(b)
                        pairs.size / 2 - 1
                    }
            }
            faces.add(VehicleFace(indices, edgeIds, glass))
        }
        for (ring in 0 until rings - 1) for (i in 0 until stride - 1) {
            val a = ring * stride + i
            val glass =
                when (detail) {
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
        internal const val SIMPLE_MAX_DP = 4.5
        internal const val COARSE_MAX_DP = 40.0
        private val simple = VehicleHull(0, false, false)
        private val variants = Array(8) { VehicleHull(1 + it / 4, it and 2 != 0, it and 1 != 0) }

        fun at(lengthDp: Double, rear: Boolean, front: Boolean): VehicleHull {
            if (lengthDp < SIMPLE_MAX_DP) return simple
            val key = (if (lengthDp < COARSE_MAX_DP) 0 else 4) + (if (rear) 2 else 0) + (if (front) 1 else 0)
            return variants[key]
        }
    }
}

/**
 * Move a colour towards black (factor <= 1) or white (factor > 1), matching apps/web/src/app/live-vehicles.ts shade().
 */
internal fun shadeVehicle(rgb: Int, factor: Float): Int {
    fun channel(shift: Int): Int {
        val c = (rgb ushr shift) and 255
        val v = if (factor <= 1f) c * factor else c + (255 - c) * (factor - 1f)
        return v.roundToInt().coerceIn(0, 255)
    }
    return (0xff shl 24) or (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
}
