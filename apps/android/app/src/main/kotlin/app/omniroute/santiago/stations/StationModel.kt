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

    data class Notice(val text: String, val from: String? = null, val until: String? = null)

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

    enum class AreaKind {
        PLATFORM,
        FLOOR,
        ROOM,
        PLAZA,
        OTHER,
    }

    data class Area(
        val level: Double,
        val kind: AreaKind,
        val ring: List<XY>,
        val holes: List<List<XY>> = emptyList(),
        val refs: List<String> = emptyList(),
        val name: String = "",
        val closed: Closure? = null,
    )

    data class Track(val level: Double, val line: List<XY>, val ref: String? = null, val kind: String? = null)

    /** Stairs, an escalator or a ramp ([line]), or a lift ([xy] and [levels]). */
    data class Connector(
        val kind: String,
        val line: List<XYL> = emptyList(),
        val width: Double = 2.0,
        val oneway: String? = null,
        val xy: XY? = null,
        val levels: List<Double> = emptyList(),
        val name: String = "",
        val closed: Closure? = null,
    )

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

    data class Sector(val ref: String, val name: String, val xy: XY?, val node: Int? = null)

    data class SectorSpan(val ref: String, val name: String, val a: XY, val b: XY, val line: List<XY>? = null)

    data class Entrance(val name: String, val level: Double, val xy: XY, val node: Int, val closed: Closure? = null)

    data class Poi(val kind: String, val name: String, val level: Double, val xy: XY)

    /**
     * Something the model has measured in place: a sector sign (`mount` hang or stand, `name` its letters, "A|B"), a
     * station clock, a ticket machine, the meeting point. `heading`: compass bearing of its face (0 = north,
     * clockwise).
     */
    data class Prop(
        val kind: String,
        val xy: XY,
        val level: Double,
        val ref: String? = null,
        val name: String? = null,
        val mount: String? = null,
        val heading: Double? = null,
    )

    /** An edge of the walking graph. `len`: horizontal metres; undirected unless [oneway] (then only a → b). */
    data class Edge(
        val a: Int,
        val b: Int,
        val kind: String = "walk",
        val len: Double? = null,
        val oneway: Boolean = false,
        val name: String = "",
        val outdoor: Boolean = false,
        val wheelchair: Boolean? = null,
        val incline: Double? = null,
        val closed: Closure? = null,
        /** The builder made this link up (OpenStreetMap has no path there). */
        val inferred: Boolean = false,
    )

    data class Graph(val nodes: List<XYL>, val edges: List<Edge>)

    /**
     * Surveyed 3D roof, canopy or building triangle mesh (`positions`: x, y, z triples in local metres; `indices`:
     * triangle corners).
     */
    data class ShellMesh(
        val kind: String,
        val positions: DoubleArray,
        val indices: IntArray,
        val name: String = "",
    ) {
        override fun equals(other: Any?): Boolean =
            other is ShellMesh &&
                kind == other.kind &&
                name == other.name &&
                positions.contentEquals(other.positions) &&
                indices.contentEquals(other.indices)

        override fun hashCode(): Int {
            var h = kind.hashCode()
            h = 31 * h + name.hashCode()
            h = 31 * h + positions.contentHashCode()
            h = 31 * h + indices.contentHashCode()
            return h
        }
    }

    /** A station complex: `stations3d/<key>.js`. */
    data class Model(
        val key: String,
        val name: String,
        val built: String = "",
        val attribution: List<String> = emptyList(),
        val notices: List<Notice> = emptyList(),
        val origin: XY = XY.ZERO,
        val uics: List<String> = emptyList(),
        val levels: List<Level>,
        val areas: List<Area> = emptyList(),
        val tracks: List<Track> = emptyList(),
        val connectors: List<Connector> = emptyList(),
        val stops: List<Stop> = emptyList(),
        val sectors: List<Sector> = emptyList(),
        val sectorSpans: List<SectorSpan> = emptyList(),
        val entrances: List<Entrance> = emptyList(),
        val pois: List<Poi> = emptyList(),
        val graph: Graph,
        val props: List<Prop> = emptyList(),
        val shellMesh: List<ShellMesh> = emptyList(),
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
