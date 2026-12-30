package app.omniroute.santiago.bridges

import app.omniroute.santiago.kante.Scene
import app.omniroute.santiago.kante.Scene.doubles
import app.omniroute.santiago.kante.Scene.floats
import app.omniroute.santiago.kante.Scene.write
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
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
    /** Sample local DEM data at the survey's spacing and retain Rust's continuous height profile. */
    fun profile(b: RealBridge, ground: BridgeGround): DeckProfile {
        val n = min(400, max(1, ceil(b.length / 5.0).toInt()))
        val data =
            Scene.batch(16, 8 + 16 * b.size + 8 * (n + 1)) {
                putInt(b.size)
                putInt(n + 1)
                write(b.along)
                write(b.deck)
                for (i in 0..n) {
                    val (lon, lat) = pointAt(b, b.length * i / n)
                    putDouble(ground.metres(lon, lat) ?: Double.NaN)
                }
            } ?: return DeckProfile(false, false, true, b::deckAt)
        val flags = data.int
        val count = data.int
        val along = data.doubles(count)
        val heights = data.doubles(count)
        return DeckProfile(flags and 1 != 0, flags and 2 != 0, flags and 4 != 0) { interp(along, heights, it) }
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
        val x = b.lon[0]
        val y = b.lat[0]
        val kx = cos(y * PI / 180) * M_PER_DEG
        val flags = (if (b.rail) 1 else 0) + (if (deck.solidA) 2 else 0) + (if (deck.solidB) 4 else 0)
        fun ByteBuffer.line() {
            putInt((b.structure ?: BridgeStructure.BEAM).ordinal)
            putInt(flags)
            putInt(b.size)
            putDouble(deckWidth(b.cls))
            putDouble(frame.x(x))
            putDouble(frame.y(y))
            putDouble(frame.stretch(y))
            for (i in b.along.indices) {
                putDouble(b.along[i])
                putDouble((b.lon[i] - x) * kx)
                putDouble((b.lat[i] - y) * M_PER_DEG)
            }
        }
        val bytes = 44 + 24 * b.size
        val samples = Scene.batch(8, bytes) { line() } ?: return null
        var partial = deck.partial
        fun sample(needed: Boolean = true): Double {
            val lon = x + samples.double / kx
            val lat = y + samples.double / M_PER_DEG
            if (!needed) return Double.NaN
            return ground.metres(lon, lat)?.takeIf { it.isFinite() } ?: Double.NaN.also { partial = true }
        }
        val count = (samples.remaining() - 32) / 24
        val heights = DoubleArray(2 * count + 2)
        for (i in 0 until count) {
            heights[2 * i] = deck.at(samples.double)
            heights[2 * i + 1] = sample()
        }
        heights[2 * count] = sample(deck.solidA)
        heights[2 * count + 1] = sample(deck.solidB)
        val mesh =
            Scene.batch(9, bytes + 8 * heights.size) {
                line()
                write(heights)
            } ?: return null
        val surface = mesh.int
        val lines = mesh.int
        return BridgeMesh(b.id, mesh.floats(surface), mesh.floats(lines), partial, deck)
    }
}
