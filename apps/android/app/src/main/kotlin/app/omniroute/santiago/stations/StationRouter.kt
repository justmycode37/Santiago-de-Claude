package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.StationIdentity
import java.time.LocalDate
import java.time.ZoneId

/** The questions and answers of kante-ways, which finds the ways through a station. */
object StationRouter {
    // MARK: Inputs and outputs

    /** A platform or stop edge: a stop id and / or a platform name ("7", "7A-D", "Kante H"). */
    data class StopRef(
        val uic: String? = null,
        /** Compared by [platformKey]; sectors in it ("7A-D", "7 B") are aimed at. */
        val ref: String,
        /** "B" or "A-D": aim at these sectors of the platform instead of the whole platform. */
        val sector: String? = null,
        /** A point on this platform to aim at (a coach door): the nearest point of its walkway within 9 m. */
        val at: XY? = null,
    )

    /** Where a route starts or ends. */
    sealed interface Endpoint {
        /**
         * [fallback]: where it is, for a platform the model does not have, on a [level] of the model or the floor with
         * that [number] on its signs.
         */
        data class Stop(
            val ref: StopRef,
            val fallback: XY? = null,
            val level: Double? = null,
            val number: Double? = null,
        ) : Endpoint

        data class Node(val index: Int) : Endpoint

        data class Entrance(val name: String) : Endpoint

        /**
         * A free position, on a [level] of the model or on the floor with that [number] on its signs, when one of them
         * is known (else outdoor street level is preferred).
         */
        data class Position(
            val xy: XY,
            val level: Double? = null,
            val number: Double? = null,
            /** Of a bay without a number: its stop, and how far (m) from there it may lie. */
            val uic: String? = null,
            val tolerance: Double? = null,
            /** A timed walk may join its way so far (m) from here, on this floor. */
            val within: Double? = null,
        ) : Endpoint
    }

    /** The journey settings the router reads; the stricter ones imply the others (wheelchair → stepFree → the rest). */
    data class Prefs(
        val stepFree: Boolean = false,
        val fewerStairs: Boolean = false,
        val noEscalators: Boolean = false,
        val wheelchair: Boolean = false,
        val walkKmh: Double = Time.WALK_KMH,
        /** The day closures are evaluated for, "YYYY-MM-DD"; null = today in Switzerland. */
        val day: String? = null,
        /** The walk of a journey: only between places the model surely has. */
        val timed: Boolean = false,
    )

    enum class StepKind(val id: String) {
        WALK("walk"),
        STAIRS("stairs"),
        ESCALATOR("escalator"),
        RAMP("ramp"),
        ELEVATOR("elevator"),
        ARRIVE("arrive");

        companion object {
            fun of(s: String) = entries.first { it.id == s }
        }
    }

    enum class Turn(val id: String) {
        LEFT("left"),
        RIGHT("right"),
        BEAR_LEFT("bear-left"),
        BEAR_RIGHT("bear-right"),
        STRAIGHT("straight"),
        AROUND("around"),
    }

    enum class Relaxed {
        WHEELCHAIR,
        STEP_FREE,
        NO_ESCALATORS,
    }

    data class Step(
        val kind: StepKind,
        /** Indices into the route's points: the step covers points[from] … points[to]. */
        val from: Int,
        val to: Int,
        val level: Double,
        val toLevel: Double,
        /** "up" / "down" for a change of level. */
        val dir: String?,
        /** Metres, rounded. */
        val len: Int,
        val seconds: Int,
        val text: String,
        val turn: Turn? = null,
        /** What a walk goes through or along, or where a level change arrives ("platform 7", "the underpass"). */
        val place: String? = null,
        /** This step breaks a preference (see [Route.relaxed]). */
        val warn: Boolean = false,
        /** On the arrive step: the sectors aimed at, "B" or "A–D". */
        val sector: String? = null,
    )

    /** A closure that matters for a route. */
    data class ClosureInfo(
        val what: String,
        val kind: String? = null,
        val name: String? = null,
        val ref: String? = null,
        val mode: String? = null,
        val note: String? = null,
        val from: String? = null,
        val until: String? = null,
    )

    /** Where on a whole platform the route was taken to start or end: "from the stairs at sector B". */
    data class Assumed(val sector: String?, val xy: XY, val text: String)

    data class Route(
        val points: List<XYL>,
        val nodes: List<Int>,
        /** Metres. */
        val length: Int,
        val seconds: Int,
        /** Consecutive, covering all points; the last one is the arrive step. */
        val steps: List<Step>,
        /** Metres from the start at each point (stairs and ramps along the slope, lifts 0). */
        val dists: List<Double>,
        /** Graph edge for each piece points[i] → points[i + 1] (-1: none). */
        val edges: List<Int>,
        val fromDist: Double,
        val toDist: Double,
        val same: Boolean = false,
        val relaxed: List<Relaxed> = emptyList(),
        val closed: List<ClosureInfo> = emptyList(),
        val incomplete: Boolean = false,
        val throughClosed: Boolean = false,
        val blocked: Boolean = false,
        val fromAssumed: Assumed? = null,
        val toAssumed: Assumed? = null,
        val notice: String? = null,
        val fromStop: Station3D.Stop? = null,
        val toStop: Station3D.Stop? = null,
        val fromSectors: List<String>? = null,
        val toSectors: List<String>? = null,
        val fromAt: Boolean = false,
        val toAt: Boolean = false,
        /** Rust has already fitted this walk to the floors and obstacles in the 3D model. */
        val isLaid: Boolean = false,
        internal val floors: List<Station3D.Level> = emptyList(),
    ) {
        internal val markers by lazy { previewMarkers() }

        /** The point that many metres along the route (clamped). At a lift (two points at one x, y) the later one. */
        fun pointAt(m: Double): XYL {
            if (points.isEmpty()) return XYL(0.0, 0.0, 0.0)
            if (m <= 0) return points[0]
            if (m >= dists.last()) return points.last()
            var lo = 0
            var hi = dists.size - 1
            while (hi - lo > 1) {
                val mid = (lo + hi) ushr 1
                if (dists[mid] <= m) lo = mid else hi = mid
            }
            val seg = dists[hi] - dists[lo]
            val t = if (seg > 0) (m - dists[lo]) / seg else 0.0
            val p = points[lo]
            val q = points[hi]
            return XYL(p.x + t * (q.x - p.x), p.y + t * (q.y - p.y), p.level + t * (q.level - p.level))
        }

        /** Metres along the route where a step starts. */
        fun distanceOfStep(i: Int): Double = if (i in steps.indices) dists[steps[i].from] else 0.0
    }

    data class SectorTime(
        val name: String,
        val seconds: Int,
        val length: Int,
        val via: String?,
        val warn: Boolean = false,
    )

    data class SectorTimes(val best: String, val sectors: List<SectorTime>, val spreadSeconds: Int)

    object Time {
        const val WALK_KMH = 4.7
    }

    fun platformKey(p: String?): String = StationIdentity.key(p)

    // MARK: Dates

    /** Today in Switzerland, "YYYY-MM-DD". */
    fun today(): String = LocalDate.now(ZoneId.of("Europe/Zurich")).toString()
}
