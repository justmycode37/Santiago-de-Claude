package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.StationIdentity
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max

/** A point in a model's local frame, metres (x = east, y = north). */
data class XY(val x: Double, val y: Double) {
    operator fun plus(o: XY) = XY(x + o.x, y + o.y)

    operator fun minus(o: XY) = XY(x - o.x, y - o.y)

    operator fun times(f: Double) = XY(x * f, y * f)

    val length: Double
        get() = hypot(x, y)

    companion object {
        val ZERO = XY(0.0, 0.0)
    }
}

/** A point with its level (the OpenStreetMap level number; fractional on stairs and ramps). */
data class XYL(val x: Double, val y: Double, val level: Double) {
    val xy: XY
        get() = XY(x, y)
}

/**
 * The station 3D models (stations3d/SCHEMA.md in the web app): the walking graph, floors, platforms, stairs, escalators
 * and lifts of a station complex, in a local frame in metres around [origin] (x = east, y = north).
 */
object Station3D {
    /** The rules say what is closed on a day ([StationRules.notices]). */
    data class Closure(val from: String? = null, val until: String? = null, val note: String? = null)

    /** [number]: the floor on the signs and in the timetable. Two floors of the survey can share one. */
    data class Level(
        val id: Double,
        val z: Double,
        val name: String,
        val sh: Double? = null,
        val number: Double = id,
    )

    /** Metres above level 0. Between two of them it goes straight. */
    data class Height(val level: Double, val z: Double)

    /** A platform or stop edge of the complex, tied to the graph. */
    data class Stop(
        val uic: String,
        val ref: String,
        val mode: String = "train",
        val name: String = "",
        val level: Double = 0.0,
        val xy: XY,
        val node: Int,
        val nodes: List<Int> = emptyList(),
        val closed: Closure? = null,
        val note: String? = null,
        val at: XY? = null,
    ) {
        val isTrain: Boolean
            get() = mode in TRAIN_MODES
    }

    data class Entrance(val name: String, val level: Double, val xy: XY, val node: Int, val closed: Closure? = null)

    /** A station complex: `stations3d/<key>.js`. */
    data class Model(
        val key: String,
        val name: String,
        val attribution: List<String> = emptyList(),
        val origin: XY = XY.ZERO,
        val uics: List<String> = emptyList(),
        val levels: List<Level>,
        val stops: List<Stop> = emptyList(),
        val entrances: List<Entrance> = emptyList(),
        /** The points its ways join. */
        val nodes: List<XYL> = emptyList(),
        val layoutNote: String? = null,
        val heights: List<Height> = levels.map { Height(it.id, it.z) },
        /** Its extent in local metres: west, south, east, north. */
        val bbox: List<Double> = emptyList(),
    ) {
        /** The station as the rules know it. A copy is another station, which they do not know. */
        internal var rules = StationRules(this, null)
            private set

        internal fun opened(id: Long?) = apply { rules = StationRules(this, id) }

        private val kx: Double
            get() = 111_320.0 * cos(Math.toRadians(origin.y))

        /** Local metres of a WGS 84 position. */
        fun toLocal(lat: Double, lng: Double): XY = XY((lng - origin.x) * kx, (lat - origin.y) * KY)

        /** [lat, lng] of a local point. */
        fun toLatLng(p: XY): Pair<Double, Double> = Pair(origin.y + p.y / KY, origin.x + p.x / kx)

        /** Metres above level 0 of a level, or between two on the stairs. */
        fun z(level: Double): Double {
            if (heights.size < 2) return heights.firstOrNull()?.z ?: 0.0
            val i = heights.indexOfFirst { it.level >= level }.let { if (it < 0) heights.lastIndex else max(1, it) }
            val (a, low) = heights[i - 1]
            val (b, up) = heights[i]
            return low + (level - a) * (up - low) / (b - a)
        }

        /** The nearest whole level's entry. */
        fun levelInfo(level: Double): Level? {
            val best = levels.minByOrNull { abs(it.id - level) } ?: return null
            return if (abs(best.id - level) < 0.5) best else null
        }

        /** Platform refs ("7", "12") of the train platforms, sorted. */
        val platformRefs: List<String> by lazy {
            StationIdentity.refs(stops.filter { it.isTrain }.map { it.ref })
        }
    }

    internal val TRAIN_MODES = setOf("train", "cable", "cableway", "rack", "funicular")
    private const val KY = 110_540.0

    /** Canonicalizes `-0.0` to `0.0` so boxed `Double` level keys compare and hash identically. */
    internal fun normZero(d: Double): Double = if (d == 0.0) 0.0 else d
}
