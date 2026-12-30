package app.omniroute.santiago.bridges

import app.omniroute.santiago.kante.Scene
import app.omniroute.santiago.kante.Scene.doubles
import app.omniroute.santiago.kante.Scene.write

/** Individual shape queries for the renderer parity tests. */
internal object BridgeShapes {
    const val CABLE_LOW = 1.5

    private fun shape(op: Int, vararg values: Double): DoubleArray {
        val answer =
            Scene.batch(11, 4 + values.size * 8) {
                putInt(op)
                write(values)
            } ?: return DoubleArray(0)
        return answer.doubles(answer.remaining() / 8)
    }

    fun nodesOf(fixed: DoubleArray, every: Double, minParts: Int = 1) = shape(0, every, minParts.toDouble(), *fixed)

    fun archRise(c: Double, room: Double) = shape(1, c, room).firstOrNull()?.takeIf { it.isFinite() }

    fun archCurve(c: Double, r: Double, k: Int): List<DoubleArray> {
        val points = shape(2, c, r, k.toDouble())
        return List(points.size / 2) { doubleArrayOf(points[it * 2], points[it * 2 + 1]) }
    }

    fun towersOf(st: BridgeStructure, len: Double) = shape(3, st.ordinal.toDouble(), len)

    fun towerHeight(st: BridgeStructure, len: Double, towers: DoubleArray) =
        shape(4, st.ordinal.toDouble(), len, *towers).single()

    fun cableZ(s: Double, len: Double, towers: DoubleArray, top: Double) = shape(5, s, len, *towers, top).single()
}
