package app.omniroute.santiago.bridges

import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The few shapes a bridge's structure is drawn with, as src/bridge-shapes.ts: where its supports, panels, hangers and
 * towers lie along it, an arch's curve, a main cable's sag. Lengths in metres along the bridge, heights in metres. The
 * look of the type, not the bridge's own (its arches' number, its towers' places), as on the web.
 */
internal object BridgeShapes {
    /** How low (m over the deck) a suspension bridge's main cable hangs in the middle of its main span. */
    const val CABLE_LOW = 1.5

    /**
     * The points between and at [fixed] ones (sorted), each stretch cut in equal parts about [every] m long (at least
     * [minParts]).
     */
    fun nodesOf(fixed: DoubleArray, every: Double, minParts: Int = 1): DoubleArray {
        if (fixed.isEmpty()) return DoubleArray(0)
        val out = ArrayList<Double>()
        out += fixed[0]
        for (i in 1 until fixed.size) {
            val a = fixed[i - 1]
            val b = fixed[i]
            val n = max(minParts, ((b - a) / every).roundToInt())
            for (j in 1..n) out += if (j == n) b else a + (b - a) * j / n
        }
        return out.toDoubleArray()
    }

    /**
     * An arch's rise over a clear span [c] with [room] m from its crown to the ground; null where under 2 m or flatter
     * than a fifth of its span.
     */
    fun archRise(c: Double, room: Double): Double? {
        val r = min(c / 2, room)
        return if (c > 0 && r >= 2 && r >= c / 5) r else null
    }

    /** A circular arch over [c] rising [r]: k + 1 points (m along, m over its springing). */
    fun archCurve(c: Double, r: Double, k: Int): List<DoubleArray> {
        val big = (c * c / 4 + r * r) / (2 * r)
        val a = atan2(c / 2, big - r)
        return (0..k).map { i ->
            val f = -a + 2 * a * i / k
            when (i) {
                0 -> doubleArrayOf(0.0, 0.0)
                k -> doubleArrayOf(c, 0.0)
                else -> doubleArrayOf(c / 2 + big * sin(f), r - big + big * cos(f))
            }
        }
    }

    /**
     * A suspension bridge's two towers at a fifth and four fifths; a cable-stayed one's one in the middle, or from 150
     * m two at a quarter and three quarters.
     */
    fun towersOf(st: BridgeStructure, len: Double): DoubleArray =
        when {
            st == BridgeStructure.SUSPENSION -> doubleArrayOf(len / 5, 4 * len / 5)
            len < 150 -> doubleArrayOf(len / 2)
            else -> doubleArrayOf(len / 4, 3 * len / 4)
        }

    /**
     * The towers' height over the deck: a main cable sagging an eighth of the main span, or stays reaching 2.5 times
     * it.
     */
    fun towerHeight(st: BridgeStructure, len: Double, towers: DoubleArray): Double {
        if (st == BridgeStructure.SUSPENSION) return (towers.last() - towers.first()) / 8 + CABLE_LOW
        var reach = max(towers.first(), len - towers.last())
        for (i in 1 until towers.size) reach = max(reach, (towers[i] - towers[i - 1]) / 2)
        return max(6.0, reach * 0.4)
    }

    /**
     * A suspension bridge's main cable height over the deck at [s]: a parabola between the towers, down to the deck at
     * its ends.
     */
    fun cableZ(s: Double, len: Double, towers: DoubleArray, top: Double): Double {
        val a = towers[0]
        val b = towers[1]
        if (s <= a) return if (a > 0) top * sq(max(0.0, s) / a) else top
        if (s >= b) return if (len > b) top * sq(max(0.0, len - s) / (len - b)) else top
        val u = 2 * (s - a) / (b - a) - 1
        return CABLE_LOW + (top - CABLE_LOW) * u * u
    }

    private fun sq(x: Double) = x * x
}
