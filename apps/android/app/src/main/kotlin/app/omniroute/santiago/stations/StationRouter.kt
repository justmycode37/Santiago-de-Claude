package app.omniroute.santiago.stations

import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/**
 * The indoor router for the station 3D models: the quickest walk through a model's graph, with step-by-step
 * instructions. A port of the web app's `apps/web/src/station-route.ts` (by way of the iOS port), with its time model:
 *
 * - real seconds: walking at `walkKmh` with Tobler's slope factor; stairs by their rise (0.34 m/s up, 0.45 m/s down);
 *   escalators 2 s to step on, then 0.6 m/s along the slope; lifts 30 s wait, then 2 s + 1 s per metre;
 * - steering costs that are not time: +5 s a change of level, effort on stairs, turns, switching indoor/outdoor;
 *   `fewerStairs` makes each flight cost 3 × its time + 90 s;
 * - preferences that forbid something are hard (stairs 10000 s, escalators 8000 s, wheelchair 5000 s, steep 3000 s a
 *   run), so a route breaks them only when nothing else connects, and says so ([Route.relaxed]).
 *
 * The search runs over directed edges (Dijkstra on arcs), so a lift's wait, the level-change cost and turns can depend
 * on how you arrived.
 */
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

    // MARK: Constants (station-route.ts TIME)

    object Time {
        const val WALK_KMH = 4.7
        const val STAIRS_UP_VERT = 0.34
        const val STAIRS_DOWN_VERT = 0.45
        const val STAIRS_RUN = 1.7
        const val ESCALATOR_SPEED = 0.6
        const val ESCALATOR_BOARD = 2.0
        const val ESCALATOR_SLOPE = 1.73
        const val LIFT_WAIT = 30.0
        const val LIFT_PER_EDGE = 2.0
        const val LIFT_SPEED = 1.0
        const val LEVEL_CHANGE = 5.0
        const val STAIRS_UP_EFFORT = 2.0
        const val STAIRS_DOWN_EFFORT = 0.8
        const val CLIMB_EFFORT = 0.5
        const val TURN_FROM = 40.0
        const val TURN_MAX = 3.0
        const val OUTDOOR_SWITCH = 2.0
        const val FEWER_STAIRS_FACTOR = 3.0
        const val FEWER_STAIRS_ENTRY = 90.0
        const val STEEP_INCLINE = 0.08
        const val V_STAIRS_COST = 10000.0
        const val V_ESCALATOR_COST = 8000.0
        const val V_WHEELCHAIR_COST = 5000.0
        const val V_STEEP_COST = 3000.0
        const val SNAP_NEAR = 25.0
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
    private const val AT_MAX_M = 9.0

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

    /** The sectors a ref names: "7A-D" → range A…D, "7 B" → [B], "7BC" → [B, C]; "7" / "K1" → null. */
    sealed interface SectorSpec {
        data class Range(val a: String, val b: String) : SectorSpec

        data class Names(val names: List<String>) : SectorSpec
    }

    private val sectorRe =
        Regex(
            """^(\d+)\s*(?:SEKTOREN|SEKTOR|SECTORS|SECTOR|SECT\.?)?\s*([A-Z](?:\s*[-–—]\s*[A-Z])?|[A-Z](?:\s*[,/]?\s*[A-Z])*)$""",
        )

    fun refSectors(ref: String?): SectorSpec? {
        val s = stripPrefix(ref)
        val m = sectorRe.find(s) ?: return null
        val t = m.groupValues[2].replace(Regex("""\s+"""), "")
        if (t.length == 3 && t[1] in "-–—") return SectorSpec.Range(t[0].toString(), t[2].toString())
        return SectorSpec.Names(t.replace(Regex("[,/]"), "").map { it.toString() })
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

    internal class ClosureSource(
        val what: String,
        val closure: Station3D.Closure,
        val kind: String? = null,
        val name: String,
        val ref: String? = null,
        val edges: List<Int>,
    )

    internal class ClosedOn(val mask: BooleanArray, val by: Map<Int, List<Int>>, val any: Boolean)

    internal class Prepared(val model: Station3D.Model) {
        val nodes: List<XYL> = model.graph.nodes
        val N = nodes.size
        val E = model.graph.edges.size
        val nz = DoubleArray(N)
        val EA = IntArray(E)
        val EB = IntArray(E)
        val kind = IntArray(E)
        val L = DoubleArray(E)
        val dz = DoubleArray(E)
        val hd = DoubleArray(E) { Double.NaN }
        val incl = DoubleArray(E) { Double.NaN }
        val outdoor = BooleanArray(E)
        val oneway = BooleanArray(E)
        val ok = BooleanArray(E)
        val vmask = IntArray(E)
        var tmask = IntArray(E)
        val outs = Array(N) { IntArrayList() }
        val ins = Array(N) { IntArrayList() }
        var comp = IntArray(N)
        var main = -1
        var areas: List<PArea> = emptyList()
        var platKeys: Array<List<String>?> = arrayOfNulls(E)
        var closeSrc: List<ClosureSource> = emptyList()
        var stopNodes: List<List<Int>> = emptyList()
        val platNodes = HashMap<String, MutableList<String>>()
        var stationNames: Set<String> = emptySet()
        private val closedCache = HashMap<String, ClosedOn>()

        fun zf(level: Double) = model.z(level)

        @Synchronized
        fun closed(day: String): ClosedOn {
            closedCache[day]?.let {
                return it
            }
            val mask = BooleanArray(E)
            val by = HashMap<Int, MutableList<Int>>()
            var any = false
            closeSrc.forEachIndexed { si, s ->
                if (s.closure.active(day))
                    for (e in s.edges) {
                        mask[e] = true
                        any = true
                        by.getOrPut(e) { mutableListOf() }.add(si)
                    }
            }
            val c = ClosedOn(mask, by, any)
            if (closedCache.size > 16) closedCache.clear()
            closedCache[day] = c
            return c
        }
    }

    /** A growable list of ints without boxing. */
    internal class IntArrayList {
        var data = IntArray(4)
        var size = 0

        fun add(v: Int) {
            if (size == data.size) data = data.copyOf(size * 2)
            data[size++] = v
        }

        operator fun get(i: Int) = data[i]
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
        val N = P.N
        val E = P.E
        for (i in 0 until N) P.nz[i] = model.z(nodes[i].level)
        val parent = IntArray(N) { it }
        fun find(i0: Int): Int {
            var i = i0
            while (parent[i] != i) {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        for (e in 0 until E) {
            val ed = edges[e]
            val a = ed.a
            val b = ed.b
            if (a < 0 || a >= N || b < 0 || b >= N || a == b) continue
            P.ok[e] = true
            P.EA[e] = a
            P.EB[e] = b
            val k = kindCode(ed.kind)
            P.kind[e] = k
            val geo = hypot(nodes[b].x - nodes[a].x, nodes[b].y - nodes[a].y)
            val l = ed.len
            P.L[e] = if (k == LIFT) 0.0 else if (l != null && l.isFinite() && l >= 0) l else geo
            P.dz[e] = P.nz[b] - P.nz[a]
            P.hd[e] = if (geo > 0.3) atan2(nodes[b].y - nodes[a].y, nodes[b].x - nodes[a].x) else Double.NaN
            P.outdoor[e] = ed.outdoor
            P.oneway[e] = ed.oneway
            var s = Double.NaN
            val inc = ed.incline ?: 0.0
            val hasInc = inc.isFinite() && inc != 0.0
            if (abs(P.dz[e]) > 0.05 && (k == RAMP || k == WALK)) {
                val mag = if (hasInc) abs(inc) else if (P.L[e] > 0.5) abs(P.dz[e]) / P.L[e] else 1.0
                s = (if (P.dz[e] < 0) -1.0 else 1.0) * mag
            } else if (hasInc) s = inc
            P.incl[e] = s
            var m = 0
            if (k == STAIRS) m = m or V_STAIRS
            if (k == ESC) m = m or V_ESC
            if (ed.wheelchair == false) m = m or V_WCF
            if ((k == RAMP || k == WALK) && s.isFinite() && abs(s) > Time.STEEP_INCLINE + 1e-9) m = m or V_STEEP
            P.vmask[e] = m
            P.outs[a].add(2 * e)
            P.ins[b].add(2 * e)
            if (!P.oneway[e]) {
                P.outs[b].add(2 * e + 1)
                P.ins[a].add(2 * e + 1)
            }
            parent[find(a)] = find(b)
        }
        // landings: a short walk between two flights carries their mask (stairs – landing – stairs is one run)
        P.tmask = P.vmask.copyOf()
        val nodeMask = IntArray(N)
        for (e in 0 until E) if (P.ok[e] && (P.kind[e] == STAIRS || P.kind[e] == ESC)) {
            nodeMask[P.EA[e]] = nodeMask[P.EA[e]] or P.vmask[e]
            nodeMask[P.EB[e]] = nodeMask[P.EB[e]] or P.vmask[e]
        }
        for (e in 0 until E) if (P.ok[e] && P.kind[e] == WALK && P.L[e] < 8) {
            val common = nodeMask[P.EA[e]] and nodeMask[P.EB[e]] and (V_STAIRS or V_ESC)
            if (common != 0) P.tmask[e] = P.tmask[e] or common
        }
        // the main connected part: the one with the stops, else the biggest
        P.comp = IntArray(N) { find(it) }
        val st0 = model.stops.firstOrNull { it.node in 0 until N }
        P.main =
            if (st0 != null) P.comp[st0.node]
            else {
                P.comp.toList().groupingBy { it }.eachCount().maxByOrNull { it.value }?.key ?: -1
            }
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
        // the platform each edge lies on
        P.platKeys = arrayOfNulls(E)
        for (e in 0 until E) if (P.ok[e]) {
            val pa = nodes[P.EA[e]]
            val pb = nodes[P.EB[e]]
            val a =
                areasAt(P, (pa.x + pb.x) / 2, (pa.y + pb.y) / 2, (pa.level + pb.level) / 2).firstOrNull {
                    it.kind == Station3D.AreaKind.PLATFORM
                }
            if (a != null) P.platKeys[e] = platformRefs(a)
        }
        P.closeSrc = closureSources(P)
        P.stopNodes = model.stops.map { computeStopNodes(P, it) }
        // platform refs at each stop node
        model.stops.forEachIndexed { si, s ->
            val k = platformKey(s.ref)
            if (k.isEmpty() || !k.all { it.isDigit() }) return@forEachIndexed
            for (n in P.stopNodes[si]) {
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

    private fun closureSources(P: Prepared): List<ClosureSource> {
        val src = ArrayList<ClosureSource>()
        val model = P.model
        val nodes = P.nodes
        fun edgesOf(test: (Int) -> Boolean): List<Int> = (0 until P.E).filter { P.ok[it] && test(it) }
        model.graph.edges.forEachIndexed { e, ed ->
            ed.closed?.let { src.add(ClosureSource("edge", it, kindNames[P.kind[e]], ed.name, edges = listOf(e))) }
        }
        for (c in model.connectors) {
            val cl = c.closed ?: continue
            var es: List<Int> = emptyList()
            val xy = c.xy
            if (c.kind == "elevator" && xy != null) {
                val lv = c.levels
                val at = { n: Int ->
                    hypot(nodes[n].x - xy.x, nodes[n].y - xy.y) < 2.5 &&
                        (lv.isEmpty() || lv.any { abs(it - nodes[n].level) < 0.3 })
                }
                es = edgesOf { P.kind[it] == LIFT && at(P.EA[it]) && at(P.EB[it]) }
            } else if (c.line.size >= 2) {
                val k = kindCode(c.kind)
                val lvs = c.line.map { it.level }
                val lo = (lvs.minOrNull() ?: 0.0) - 0.15
                val hi = (lvs.maxOrNull() ?: 0.0) + 0.15
                val line = c.line.map { it.xy }
                val near = { n: Int -> nodes[n].level in lo..hi && lineDist(nodes[n].x, nodes[n].y, line) < 1.5 }
                es = edgesOf { P.kind[it] == k && near(P.EA[it]) && near(P.EB[it]) }
            }
            src.add(ClosureSource("connector", cl, c.kind, c.name, edges = es))
        }
        for (a in model.areas) {
            val cl = a.closed ?: continue
            if (a.ring.size < 3) continue
            val lv = a.level
            val inside = { p: XYL ->
                abs(p.level - lv) <= 0.3 &&
                    inRing(p.x, p.y, a.ring) &&
                    a.holes.none { it.size >= 3 && inRing(p.x, p.y, it) }
            }
            val es = edgesOf { inside(nodes[P.EA[it]]) || inside(nodes[P.EB[it]]) }
            src.add(ClosureSource("area", cl, a.kind.name.lowercase(), a.name, a.refs.joinToString("/"), es))
        }
        for (en in model.entrances) {
            val cl = en.closed ?: continue
            if (en.node < 0 || en.node >= P.N) continue
            val es = edgesOf { (P.EA[it] == en.node || P.EB[it] == en.node) && !P.outdoor[it] }
            src.add(ClosureSource("entrance", cl, name = en.name, edges = es))
        }
        return src
    }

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

    /** Every graph node along a stop's platform: stop.nodes, else the nodes in its platform areas, else stop.node. */
    private fun computeStopNodes(P: Prepared, s: Station3D.Stop): List<Int> {
        val ok = { n: Int -> n >= 0 && n < P.N }
        if (s.nodes.any(ok)) return s.nodes.filter(ok).distinct()
        val ns = ArrayList<Int>()
        val key = platformKey(s.ref)
        val lvl = s.level
        if (key.isNotEmpty()) {
            val plats =
                P.areas.filter {
                    it.area.kind == Station3D.AreaKind.PLATFORM &&
                        abs(it.level - lvl) < 0.3 &&
                        key in platformRefs(it.area)
                }
            if (plats.isNotEmpty()) {
                for (n in 0 until P.N) {
                    val p = P.nodes[n]
                    if (abs(p.level - lvl) > 0.3 || P.comp[n] != P.comp[if (ok(s.node)) s.node else n]) continue
                    for (A in plats) {
                        if (p.x < A.x0 || p.x > A.x1 || p.y < A.y0 || p.y > A.y1 || !inRing(p.x, p.y, A.area.ring))
                            continue
                        if (A.area.holes.any { it.size >= 3 && inRing(p.x, p.y, it) }) continue
                        ns.add(n)
                        break
                    }
                }
            }
        }
        if (ok(s.node) && s.node !in ns) ns.add(0, s.node)
        return ns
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

    internal class EdgePoint(val edge: Int, val s: Double, val point: XYL, val dist: Double, var score: Double = 0.0)

    /**
     * The nearest point on an open edge to (x, y): on the given level (another floor only when nothing on this one is
     * within ~30 m), else street level outdoors first. Far from everything: only a street-level outdoor walk.
     */
    internal fun snapToGraph(
        P: Prepared,
        x: Double,
        y: Double,
        level: Double?,
        closed: BooleanArray?,
        filter: ((Int) -> Boolean)? = null,
    ): EdgePoint? {
        val hasLevel = level != null && level.isFinite()
        fun usable(e: Int) = P.ok[e] && P.kind[e] != LIFT && !(closed?.get(e) ?: false) && (filter?.invoke(e) ?: true)
        fun onEdge(e: Int): EdgePoint {
            val pa = P.nodes[P.EA[e]]
            val pb = P.nodes[P.EB[e]]
            val dx = pb.x - pa.x
            val dy = pb.y - pa.y
            val l2 = dx * dx + dy * dy
            var t = if (l2 > 1e-9) ((x - pa.x) * dx + (y - pa.y) * dy) / l2 else 0.0
            t = max(0.0, min(1.0, t))
            val px = pa.x + t * dx
            val py = pa.y + t * dy
            return EdgePoint(e, t, XYL(px, py, pa.level + t * (pb.level - pa.level)), hypot(x - px, y - py))
        }
        fun street(e: Int, c: EdgePoint) =
            P.kind[e] == WALK && P.outdoor[e] && abs(c.point.level) <= 0.6 && P.platKeys[e] == null
        var best: EdgePoint? = null
        var bestStreet: EdgePoint? = null
        var bestOut: EdgePoint? = null
        var bestWalk: EdgePoint? = null
        for (e in 0 until P.E) {
            if (!usable(e)) continue
            val c = onEdge(e)
            val lv = c.point.level
            var score = c.dist
            if (hasLevel) {
                val dl = abs(lv - level!!)
                if (dl > 0.26) score += 30 * dl
                if (P.kind[e] != WALK) score += 3
            } else {
                if (street(e, c)) score += 0
                else if (P.outdoor[e] && P.kind[e] == WALK)
                    score += if (P.platKeys[e] != null) 6.0 else 15 + 10 * abs(lv)
                else if (abs(lv) < 0.26 && P.kind[e] == WALK) score += if (P.platKeys[e] != null) 6.0 else 3.0
                else score += 25 + 10 * abs(lv)
                if (P.kind[e] != WALK) score += 8
            }
            if (P.comp[P.EA[e]] != P.main) score += 50
            c.score = score
            if (best == null || score < best.score) best = c
            if (street(e, c) && (bestStreet == null || c.dist < bestStreet.dist)) bestStreet = c
            if (P.outdoor[e] && P.kind[e] == WALK && (bestOut == null || c.dist < bestOut.dist)) bestOut = c
            if (P.kind[e] == WALK && (bestWalk == null || c.dist < bestWalk.dist)) bestWalk = c
        }
        val b = best ?: return null
        if (filter != null || b.dist <= Time.SNAP_NEAR) return b
        return bestStreet ?: bestOut ?: bestWalk ?: b
    }

    internal fun sectorsOf(model: Station3D.Model, key: String): List<Station3D.Sector> =
        model.sectors.filter { platformKey(it.ref) == key && (it.xy != null || it.node != null) }.sortedBy { it.name }

    internal fun sectorXY(P: Prepared, s: Station3D.Sector): XY = s.xy ?: P.nodes[s.node!!].xy

    /**
     * The point to aim at for some sectors of a platform: the sector's node (one sector), else the middle of the range
     * snapped onto that platform's edges.
     */
    internal fun sectorAim(P: Prepared, key: String, spec: SectorSpec?, level: Double?, closed: BooleanArray?): End? {
        val all = sectorsOf(P.model, key)
        if (all.isEmpty() || spec == null) return null
        val chosen =
            when (spec) {
                is SectorSpec.Range -> {
                    val a = if (spec.a <= spec.b) spec.a else spec.b
                    val b = if (spec.a <= spec.b) spec.b else spec.a
                    all.filter { it.name.uppercase() >= a && it.name.uppercase() <= b }
                }
                is SectorSpec.Names -> all.filter { it.name.uppercase() in spec.names }
            }
        val first = chosen.firstOrNull() ?: return null
        val last = chosen.last()
        val names = chosen.map { it.name }
        val n = first.node
        if (chosen.size == 1 && n != null && n >= 0 && n < P.N)
            return End(node = n, point = P.nodes[n], sectors = names)
        val mx = (sectorXY(P, first).x + sectorXY(P, last).x) / 2
        val my = (sectorXY(P, first).y + sectorXY(P, last).y) / 2
        val lv = level ?: 0.0
        var c =
            snapToGraph(P, mx, my, lv, closed) { e ->
                (P.platKeys[e]?.contains(key) ?: false) && abs(P.nodes[P.EA[e]].level - lv) < 0.3
            }
        if (c == null || c.dist > 25) {
            c = snapToGraph(P, mx, my, lv, closed) { e -> P.kind[e] == WALK && abs(P.nodes[P.EA[e]].level - lv) < 0.3 }
        }
        if (c == null || c.dist > 25) return null
        return End(edge = c.edge, s = c.s, point = c.point, sectors = names)
    }

    /** Every place on the graph an endpoint can mean on that day (open ones first); empty when it is unknown. */
    internal fun resolve(P: Prepared, ep: Endpoint, day: String): List<End> {
        val model = P.model
        val closed = P.closed(day).mask
        val nodeOk = { n: Int -> n >= 0 && n < P.N }
        fun fromNode(n: Int) = End(node = n, point = P.nodes[n])
        fun fromXY(xy: XY, level: Double?, keepDist: Boolean): End? {
            val s = snapToGraph(P, xy.x, xy.y, level, closed) ?: return null
            return End(edge = s.edge, s = s.s, point = s.point, dist = if (keepDist) s.dist else 0.0)
        }
        fun openFirst(list: List<End>, test: (End) -> Boolean): List<End> {
            val open = list.filter { !test(it) }
            return if (open.isEmpty()) list else open
        }
        var fallback: Pair<XY, Double?>? = null
        when (ep) {
            is Endpoint.Stop -> {
                val ref = ep.ref
                if (ep.fallback != null) fallback = Pair(ep.fallback, ep.level)
                val key = platformKey(ref.ref)
                val sec = refSectors(ref.ref)
                val stops = model.stops
                var pool: List<Int> = stops.indices.toList()
                val uic = ref.uic
                if (!uic.isNullOrEmpty()) {
                    pool = stops.indices.filter { stops[it].uic == uic }
                    if (pool.isEmpty() && key.isNotEmpty()) pool = stops.indices.toList()
                }
                var c = pool.filter { key.isEmpty() || platformKey(stops[it].ref) == key }
                if (c.isEmpty() && key.isNotEmpty() && !key.all { it.isDigit() }) {
                    c = pool.filter { i ->
                        val k = platformKey(stops[i].ref)
                        k.isNotEmpty() && !k.all { it.isDigit() } && (k.startsWith(key) || key.startsWith(k))
                    }
                }
                var out = ArrayList<End>()
                val seen = HashSet<Int>()
                for (si in c) {
                    val s = stops[si]
                    val isClosed = s.closed?.active(day) ?: false
                    val ns = P.stopNodes[si]
                    if (ns.isNotEmpty()) {
                        for (n in ns) if (seen.add(n))
                            out.add(fromNode(n).copy(stop = si, closedStop = isClosed, onPlatform = ns.size > 1))
                    } else {
                        fromXY(s.xy, s.level, false)?.let { out.add(it.copy(stop = si, closedStop = isClosed)) }
                    }
                }
                out = ArrayList(openFirst(out) { it.closedStop })
                val first = out.firstOrNull()
                val at = ref.at
                if (first != null && at != null && key.isNotEmpty()) {
                    val lv = model.stops[first.stop!!].level
                    val cc =
                        snapToGraph(P, at.x, at.y, lv, closed) { e ->
                            (P.platKeys[e]?.contains(key) ?: false) && abs(P.nodes[P.EA[e]].level - lv) < 0.3
                        }
                    if (cc != null && cc.dist <= AT_MAX_M) {
                        return listOf(
                            End(
                                edge = cc.edge,
                                s = cc.s,
                                point = cc.point,
                                stop = first.stop,
                                closedStop = first.closedStop,
                                at = true,
                                sectors = ref.sector?.let { listOf(it.uppercase()) },
                            ),
                        )
                    }
                }
                val secSpec = if (ref.sector != null) refSectors("${key.ifEmpty { "0" }} ${ref.sector}") else sec
                if (first != null && secSpec != null && key.isNotEmpty() && key.all { it.isDigit() }) {
                    val aim = sectorAim(P, key, secSpec, model.stops[first.stop!!].level, closed)
                    if (aim != null) out = arrayListOf(aim.copy(stop = first.stop, closedStop = first.closedStop))
                }
                if (out.isNotEmpty() || fallback == null) return out
            }
            is Endpoint.Node -> return if (nodeOk(ep.index)) listOf(fromNode(ep.index)) else emptyList()
            is Endpoint.Entrance -> {
                val ents = model.entrances
                val want = ep.name.trim().lowercase()
                var c = ents.indices.filter { ents[it].name.trim().lowercase() == want }
                if (c.isEmpty() && want.isNotEmpty())
                    c = ents.indices.filter { ents[it].name.lowercase().contains(want) }
                val out = ArrayList<End>()
                for (i in c) {
                    val en = ents[i]
                    val isClosed = en.closed?.active(day) ?: false
                    if (nodeOk(en.node)) out.add(fromNode(en.node).copy(entrance = i, closedEntrance = isClosed))
                    else
                        fromXY(en.xy, en.level, false)?.let {
                            out.add(it.copy(entrance = i, closedEntrance = isClosed))
                        }
                }
                return openFirst(out) { it.closedEntrance }
            }
            is Endpoint.Position -> fallback = Pair(ep.xy, ep.level)
        }
        val (xy, level) = fallback ?: return emptyList()
        // the timetable data's position of a stop without a number (stops[].at, within 3 m) is that stop
        var atStop: Int? = null
        var best = 3.0
        model.stops.forEachIndexed { i, s ->
            if (s.ref.isNotEmpty()) return@forEachIndexed
            val a = s.at ?: return@forEachIndexed
            val d = hypot(a.x - xy.x, a.y - xy.y)
            if (d <= best) {
                best = d
                atStop = i
            }
        }
        atStop?.let { si ->
            val s = model.stops[si]
            val isClosed = s.closed?.active(day) ?: false
            val ns = P.stopNodes[si]
            if (ns.isNotEmpty())
                return ns.map { n -> fromNode(n).copy(stop = si, closedStop = isClosed, onPlatform = ns.size > 1) }
            fromXY(s.xy, s.level, false)?.let {
                return listOf(it.copy(stop = si, closedStop = isClosed))
            }
        }
        return listOfNotNull(fromXY(xy, level?.takeIf { it.isFinite() }, true))
    }
}
