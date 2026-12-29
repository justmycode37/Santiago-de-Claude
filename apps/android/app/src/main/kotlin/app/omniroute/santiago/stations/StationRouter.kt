package app.omniroute.santiago.stations

import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/** Local geometry and instructions for the routes returned by kante-ways. */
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
        data class Stop(val ref: StopRef, val fallback: XY? = null, val level: Double? = null) : Endpoint

        data class Node(val index: Int) : Endpoint

        data class Entrance(val name: String) : Endpoint

        /** A free position, on a level when it is known (else outdoor street level is preferred). */
        data class Position(val xy: XY, val level: Double? = null) : Endpoint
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
    )

    enum class StepKind(val id: String) {
        WALK("walk"),
        STAIRS("stairs"),
        ESCALATOR("escalator"),
        RAMP("ramp"),
        ELEVATOR("elevator"),
        ARRIVE("arrive");

        companion object {
            fun of(s: String) = entries.firstOrNull { it.id == s } ?: WALK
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
    ) {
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
        fun distanceOfStep(i: Int): Double = if (i in steps.indices) dists[min(steps[i].from, dists.size - 1)] else 0.0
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

    internal const val WALK = 0
    internal const val STAIRS = 1
    internal const val ESC = 2
    internal const val RAMP = 3
    internal const val LIFT = 4
    internal const val NONE = 5
    internal val kindNames = listOf("walk", "stairs", "escalator", "ramp", "elevator", "none")

    internal fun kindCode(s: String): Int =
        when (s) {
            "stairs",
            "steps" -> STAIRS
            "escalator" -> ESC
            "ramp" -> RAMP
            "elevator",
            "lift" -> LIFT
            else -> WALK
        }

    internal const val V_STAIRS = 1
    internal const val V_ESC = 2
    internal const val V_WCF = 4
    internal const val V_STEEP = 8
    // MARK: platformKey

    private val pkPrefix =
        Regex("""^(GLEIS|GL\.|GL|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON|PLATFORM|TRACK|BAY|PIER)\s*(?=\S)""")
    private val leadingDigits = Regex("""^\d+""")
    private val notAlnum = Regex("""[^0-9A-Z]""")
    private val anyAlnum = Regex("[0-9A-Z]")

    /**
     * The comparable form of a platform / stop edge name: "Gleis 7" → "7", "7A-D" → "7", "Kante H" → "H", "K 1" → "K1".
     */
    fun platformKey(p: String?): String {
        val s = stripPrefix(p)
        leadingDigits.find(s)?.let {
            return it.value
        }
        return s.replace(notAlnum, "")
    }

    private fun stripPrefix(p: String?): String {
        var s = (p ?: "").uppercase().trim()
        val rest = s.replaceFirst(pkPrefix, "")
        if (rest != s && anyAlnum.containsMatchIn(rest)) s = rest.trim()
        return s
    }

    // MARK: Dates

    /** Today in Switzerland, "YYYY-MM-DD". */
    fun today(): String = LocalDate.now(ZoneId.of("Europe/Zurich")).toString()

    // MARK: Geometry

    internal fun inRing(x: Double, y: Double, ring: List<XY>): Boolean {
        var inside = false
        var j = ring.size - 1
        for (i in ring.indices) {
            val xi = ring[i].x
            val yi = ring[i].y
            val xj = ring[j].x
            val yj = ring[j].y
            if ((yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) inside = !inside
            j = i
        }
        return inside
    }

    internal fun segDist(x: Double, y: Double, a: XY, b: XY): Double {
        val dx = b.x - a.x
        val dy = b.y - a.y
        val l2 = dx * dx + dy * dy
        val t = if (l2 > 1e-12) max(0.0, min(1.0, ((x - a.x) * dx + (y - a.y) * dy) / l2)) else 0.0
        return hypot(x - (a.x + t * dx), y - (a.y + t * dy))
    }

    internal fun lineDist(x: Double, y: Double, line: List<XY>): Double {
        if (line.size == 1) return hypot(x - line[0].x, y - line[0].y)
        var best = Double.POSITIVE_INFINITY
        for (i in 1 until max(1, line.size)) best = min(best, segDist(x, y, line[i - 1], line[i]))
        return best
    }

    internal fun angleDiff(a: Double, b: Double): Double {
        var d = b - a
        while (d > Math.PI) d -= 2 * Math.PI
        while (d <= -Math.PI) d += 2 * Math.PI
        return d
    }

    internal fun r2(v: Double): Double = round(v * 100) / 100

    // MARK: Prepared model (cached per model)

    internal class PArea(
        val area: Station3D.Area,
        val level: Int,
        val x0: Double,
        val y0: Double,
        val x1: Double,
        val y1: Double,
        val prio: Int,
    )

    internal class Prepared(val model: Station3D.Model) {
        val rules = StationRules(model)
        val nodes = model.graph.nodes
        val kind = model.graph.edges.map { kindCode(it.kind) }
        var areas: List<PArea> = emptyList()
        var platKeys: Array<List<String>?> = arrayOfNulls(model.graph.edges.size)
        val platNodes = HashMap<String, MutableList<String>>()
        var stationNames: Set<String> = emptySet()
    }

    private val prepCache = LinkedHashMap<String, Prepared>()

    internal fun clearCache() {
        synchronized(prepCache) { prepCache.clear() }
    }

    internal fun prepare(model: Station3D.Model): Prepared {
        val id =
            "${model.key}|${model.built}|${model.graph.nodes.size}|${model.graph.edges.size}|${System.identityHashCode(model.graph)}"
        synchronized(prepCache) {
            prepCache[id]?.let {
                return it
            }
        }
        val p = build(model)
        synchronized(prepCache) {
            if (prepCache.size > 12) prepCache.clear()
            prepCache[id] = p
        }
        return p
    }

    private fun build(model: Station3D.Model): Prepared {
        val P = Prepared(model)

        val nodes = P.nodes
        val edges = model.graph.edges
        // areas with boxes, for names of places
        P.areas =
            model.areas
                .filter { it.ring.size >= 3 && it.kind != Station3D.AreaKind.ROOM }
                .map { a ->
                    var x0 = Double.POSITIVE_INFINITY
                    var y0 = Double.POSITIVE_INFINITY
                    var x1 = Double.NEGATIVE_INFINITY
                    var y1 = Double.NEGATIVE_INFINITY
                    for (p in a.ring) {
                        x0 = min(x0, p.x)
                        x1 = max(x1, p.x)
                        y0 = min(y0, p.y)
                        y1 = max(y1, p.y)
                    }
                    val prio =
                        when (a.kind) {
                            Station3D.AreaKind.PLATFORM -> 0
                            Station3D.AreaKind.FLOOR -> 1
                            Station3D.AreaKind.PLAZA -> 2
                            else -> 3
                        }

                    PArea(a, Math.round(a.level).toInt(), x0, y0, x1, y1, prio)
                }
        for ((e, edge) in edges.withIndex()) {
            val pa = nodes.getOrNull(edge.a) ?: continue
            val pb = nodes.getOrNull(edge.b) ?: continue
            val area =
                areasAt(P, (pa.x + pb.x) / 2, (pa.y + pb.y) / 2, (pa.level + pb.level) / 2).firstOrNull {
                    it.kind == Station3D.AreaKind.PLATFORM
                }
            if (area != null) P.platKeys[e] = platformRefs(area)
        }
        val stopNodes = P.rules.load()
        // platform refs at each stop node
        model.stops.forEachIndexed { si, s ->
            val k = platformKey(s.ref)
            if (k.isEmpty() || !k.all { it.isDigit() }) return@forEachIndexed
            for (n in stopNodes[si]) {
                val list = P.platNodes.getOrPut(nodeKey(nodes[n])) { mutableListOf() }
                if (k !in list) list.add(k)
            }
        }
        P.stationNames =
            (listOf(model.name) + model.stops.map { it.name }).filter { it.isNotEmpty() }.map { normName(it) }.toSet()
        return P
    }

    /** Swift's `"\(Double)"` of a value rounded to 0.01: "12.0", "-3.5". */
    internal fun nodeKey(p: XYL): String = "${r2(p.x)},${r2(p.y)},${r2(p.level)}"

    /** Areas containing (x, y) on that floor (whole level ± 0.3), best first: platform, floor, plaza, other. */
    internal fun areasAt(P: Prepared, x: Double, y: Double, level: Double): List<Station3D.Area> {
        val lr = Math.round(level).toDouble()
        if (abs(level - lr) > 0.3) return emptyList()
        val out = ArrayList<PArea>()
        for (A in P.areas) {
            if (A.level != lr.toInt()) continue
            if (x < A.x0 || x > A.x1 || y < A.y0 || y > A.y1) continue
            if (!inRing(x, y, A.area.ring)) continue
            if (A.area.holes.any { it.size >= 3 && inRing(x, y, it) }) continue
            out.add(A)
        }
        return out.sortedBy { it.prio }.map { it.area }
    }

    internal fun platformRefs(area: Station3D.Area): List<String> =
        area.refs
            .map { platformKey(it) }
            .filter { it.isNotEmpty() }
            .toSet()
            .sortedWith { a, b ->
                val ia = a.toIntOrNull() ?: 0
                val ib = b.toIntOrNull() ?: 0
                if (ia != ib) ia.compareTo(ib) else a.compareTo(b)
            }

    // MARK: Endpoints

    /** A place on the graph a route can start or end at: a node, or a point on an edge (s = 0…1 from a to b). */
    internal data class End(
        val node: Int? = null,
        val edge: Int = -1,
        val s: Double = 0.0,
        val point: XYL,
        val dist: Double = 0.0,
        val stop: Int? = null,
        val closedStop: Boolean = false,
        val onPlatform: Boolean = false,
        val entrance: Int? = null,
        val closedEntrance: Boolean = false,
        val sectors: List<String>? = null,
        val at: Boolean = false,
    )

    internal fun sectorsOf(model: Station3D.Model, key: String): List<Station3D.Sector> =
        model.sectors.filter { platformKey(it.ref) == key && (it.xy != null || it.node != null) }.sortedBy { it.name }

    internal fun sectorXY(P: Prepared, s: Station3D.Sector): XY = s.xy ?: P.nodes[s.node!!].xy
}
