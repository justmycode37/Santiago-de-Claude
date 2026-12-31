package app.omniroute.santiago.map.levels

/**
 * A grid over a station that says of each place how far inside an outline it lies. The shared rules make it; here it is
 * only read: for each vehicle, and as a picture by the shaders. Local metres of the station's model.
 */
internal class LevelField(
    /** The outer corner of the first cell. */
    val x0: Double,
    val y0: Double,
    val cell: Double,
    val nx: Int,
    val ny: Int,
    /** One a cell, 128 at the edge: [REACH_M] metres to either side. */
    val bytes: ByteArray,
) {
    val widthM: Double
        get() = nx * cell

    val heightM: Double
        get() = ny * cell

    /** On the grid and inside the outline, or less than [padM] metres outside of it (less than [REACH_M]). */
    fun contains(x: Double, y: Double, padM: Double = 0.0): Boolean {
        val i = ((x - x0) / cell)
        val j = ((y - y0) / cell)
        if (!(i >= 0 && j >= 0 && i < nx && j < ny)) return false
        return at(i - 0.5, j - 0.5) > -padM
    }

    /** Metres between the middles of the cells, as the graphics chip reads it. */
    private fun at(i: Double, j: Double): Double {
        val x = i.coerceIn(0.0, nx - 1.0)
        val y = j.coerceIn(0.0, ny - 1.0)
        val k = x.toInt().coerceAtMost(nx - 2)
        val l = y.toInt().coerceAtMost(ny - 2)
        val f = x - k
        val g = y - l
        val from = l * nx + k
        return (metres(from) * (1 - f) + metres(from + 1) * f) * (1 - g) +
            (metres(from + nx) * (1 - f) + metres(from + nx + 1) * f) * g
    }

    private fun metres(k: Int): Double = ((bytes[k].toInt() and 0xff) - 128) / 127.0 * REACH_M

    companion object {
        const val REACH_M = 6.0
    }
}
