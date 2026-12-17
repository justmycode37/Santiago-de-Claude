package app.omniroute.santiago.map

import kotlin.math.hypot

/**
 * The map SDK confirms a single tap after it has ruled out a double tap. Our
 * finger-up handler has already hit-tested it. Reuse a miss once, so the
 * render thread isn't queried again and a bus passing by can't steal the tap.
 */
internal class MapTapMiss {
    private var whenMs = -1L
    private var x = 0f
    private var y = 0f

    fun record(x: Float, y: Float, timeMs: Long) {
        this.x = x
        this.y = y
        whenMs = timeMs
    }

    fun clear() { whenMs = -1L }

    fun consume(x: Float, y: Float, nowMs: Long, slop: Int, timeoutMs: Int): Boolean {
        val last = whenMs
        clear()
        return last >= 0 && nowMs - last in 0L..(2L * timeoutMs) &&
            hypot(x - this.x, y - this.y) <= slop + 1f
    }
}

/** Distances in screen pixels. As in platforms.ts, give two separate, equally close
 * objects a chance to separate by zooming. Ignore duplicated dots on tile seams. */
internal class MapTapTarget<out T>(val value: T, val x: Float, val y: Float, atX: Float, atY: Float) {
    val distance = hypot(x - atX, y - atY)

    fun ambiguousWith(other: MapTapTarget<*>, density: Float) =
        kotlin.math.abs(other.distance - distance) < 8f * density &&
            hypot(other.x - x, other.y - y) > 2f * density
}

/** A numeric station_id can arrive as a tile integer, double, or string. */
internal fun mapStationNumber(value: String?): String? {
    val id = value?.toDoubleOrNull() ?: return null
    if (id !in 1.0..Int.MAX_VALUE.toDouble() || id != id.toInt().toDouble()) return null
    return id.toInt().toString()
}
