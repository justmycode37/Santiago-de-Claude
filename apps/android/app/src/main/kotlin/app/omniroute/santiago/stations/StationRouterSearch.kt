package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.ESC
import app.omniroute.santiago.stations.StationRouter.End
import app.omniroute.santiago.stations.StationRouter.LIFT
import app.omniroute.santiago.stations.StationRouter.NONE
import app.omniroute.santiago.stations.StationRouter.Prepared
import app.omniroute.santiago.stations.StationRouter.RAMP
import app.omniroute.santiago.stations.StationRouter.STAIRS
import app.omniroute.santiago.stations.StationRouter.Time
import app.omniroute.santiago.stations.StationRouter.V_ESC
import app.omniroute.santiago.stations.StationRouter.V_STAIRS
import app.omniroute.santiago.stations.StationRouter.V_STEEP
import app.omniroute.santiago.stations.StationRouter.V_WCF
import app.omniroute.santiago.stations.StationRouter.WALK
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * The search of the station router: Dijkstra over directed edges (arcs 2e: a → b, 2e + 1: b → a) plus virtual arcs out
 * of the start S and into the end T for points on edges.
 */
internal class RouterSettings(p: StationRouter.Prefs) {
    val wheel = p.wheelchair
    val stepFree = wheel || p.stepFree
    val fewer = stepFree || p.fewerStairs
    val noEsc = stepFree || p.noEscalators
    private val kmh = if (p.walkKmh.isFinite() && p.walkKmh > 0) p.walkKmh else Time.WALK_KMH
    /** Walking speed in m/s, and its ratio to the default speed. */
    val v = kmh / 3.6
    val scale = kmh / Time.WALK_KMH
    val active: Int =
        (if (stepFree) V_STAIRS else 0) or (if (noEsc) V_ESC else 0) or (if (wheel) V_WCF or V_STEEP else 0)
    val day: String = Station3D.Closure.validDay(p.day) ?: StationRouter.today()
}

/** Seconds and steering cost of a whole edge in one direction. */
internal fun edgeCost(P: Prepared, e: Int, fwd: Boolean, S: RouterSettings): Pair<Double, Double> {
    val k = P.kind[e]
    val L = P.L[e]
    val dz = if (fwd) P.dz[e] else -P.dz[e]
    val h = abs(dz)
    var time = 0.0
    var extra = 0.0
    when (k) {
        WALK,
        RAMP -> {
            var g = P.incl[e]
            g = if (g.isFinite()) (if (fwd) g else -g) else 0.0
            var f = exp(-3.5 * abs(g + 0.05)) / exp(-3.5 * 0.05)
            f = min(1.15, max(0.3, f))
            time = L / (S.v * f)
            if (g > 0.02) extra += Time.CLIMB_EFFORT * g * L
        }
        STAIRS -> {
            val vert = (if (dz >= 0) Time.STAIRS_UP_VERT else Time.STAIRS_DOWN_VERT) * S.scale
            time = h / vert + max(0.0, L - h * Time.STAIRS_RUN) / S.v
            if (h < 0.05) time = L / S.v
            extra += h * (if (dz >= 0) Time.STAIRS_UP_EFFORT else Time.STAIRS_DOWN_EFFORT)
            if (S.fewer) extra += (Time.FEWER_STAIRS_FACTOR - 1) * time
        }
        ESC -> {
            val hl = max(L, h * Time.ESCALATOR_SLOPE)
            time = hypot(hl, h) / Time.ESCALATOR_SPEED
        }
        LIFT -> time = Time.LIFT_PER_EDGE + h / Time.LIFT_SPEED
    }
    return Pair(time, extra)
}

internal fun changesLevel(P: Prepared, e: Int) = abs(P.dz[e]) > 0.5 || P.kind[e] == LIFT

/** One search. */
internal class Query(
    val P: Prepared,
    val S: RouterSettings,
    val closed: BooleanArray?,
    val src: List<End>,
    val dst: List<End>,
) {
    val B = 2 * P.E
    val SN = P.N
    val TN = P.N + 1
    val vF = ArrayList<Int>()
    val vT = ArrayList<Int>()
    val vE = ArrayList<Int>()
    val vS0 = ArrayList<Double>()
    val vS1 = ArrayList<Double>()
    val vCs = ArrayList<Int>()
    val vCd = ArrayList<Int>()
    val extraOut = HashMap<Int, MutableList<Int>>()
    val extraIn = HashMap<Int, MutableList<Int>>()
    val sOut = ArrayList<Int>()
    val tIn = ArrayList<Int>()
    val nA: Int
    private val bCost = DoubleArray(B)
    private val bTime = DoubleArray(B)
    var through = false
    var wantedPoint: XYL? = null
    var wanted: End? = null

    init {
        for (e in 0 until P.E) if (P.ok[e]) {
            val f = edgeCost(P, e, true, S)
            val r = edgeCost(P, e, false, S)
            bTime[2 * e] = f.first
            bCost[2 * e] = f.first + f.second
            bTime[2 * e + 1] = r.first
            bCost[2 * e + 1] = r.first + r.second
        }
        src.forEachIndexed { ci, c ->
            if (c.node != null) addV(SN, c.node, -1, 0.0, 0.0, ci, -1)
            else {
                addV(SN, P.EB[c.edge], c.edge, c.s, 1.0, ci, -1)
                if (!P.oneway[c.edge]) addV(SN, P.EA[c.edge], c.edge, c.s, 0.0, ci, -1)
            }
        }
        dst.forEachIndexed { ci, c ->
            if (c.node != null) addV(c.node, TN, -1, 0.0, 0.0, -1, ci)
            else {
                addV(P.EA[c.edge], TN, c.edge, 0.0, c.s, -1, ci)
                if (!P.oneway[c.edge]) addV(P.EB[c.edge], TN, c.edge, 1.0, c.s, -1, ci)
            }
        }
        src.forEachIndexed { ai, a ->
            dst.forEachIndexed { bi, b ->
                if (a.node == null && b.node == null && a.edge == b.edge && (b.s >= a.s || !P.oneway[a.edge]))
                    addV(SN, TN, a.edge, a.s, b.s, ai, bi)
            }
        }
        nA = B + vF.size
    }

    private fun addV(from: Int, to: Int, e: Int, s0: Double, s1: Double, cs: Int, cd: Int) {
        if (e >= 0 && (closed?.get(e) == true)) return
        val id = B + vF.size
        vF.add(from)
        vT.add(to)
        vE.add(e)
        vS0.add(s0)
        vS1.add(s1)
        vCs.add(cs)
        vCd.add(cd)
        if (from == SN) sOut.add(id) else extraOut.getOrPut(from) { mutableListOf() }.add(id)
        if (to == TN) tIn.add(id) else extraIn.getOrPut(to) { mutableListOf() }.add(id)
    }

    fun edge(id: Int) = if (id < B) id shr 1 else vE[id - B]

    fun fwd(id: Int) = if (id < B) (id and 1) == 0 else vS1[id - B] >= vS0[id - B]

    fun frac(id: Int) = if (id < B) 1.0 else abs(vS1[id - B] - vS0[id - B])

    fun to(id: Int) = if (id < B) (if ((id and 1) != 0) P.EA[id shr 1] else P.EB[id shr 1]) else vT[id - B]

    fun from(id: Int) = if (id < B) (if ((id and 1) != 0) P.EB[id shr 1] else P.EA[id shr 1]) else vF[id - B]

    fun kind(id: Int): Int {
        val e = edge(id)
        return if (e < 0) NONE else P.kind[e]
    }

    fun usable(id: Int): Boolean {
        val e = edge(id)
        return !(e >= 0 && closed?.get(e) == true)
    }

    fun cost(id: Int): Double {
        if (id < B) return bCost[id]
        val e = vE[id - B]
        return if (e < 0) 0.0 else frac(id) * bCost[2 * e + if (fwd(id)) 0 else 1]
    }

    fun time(id: Int): Double {
        if (id < B) return bTime[id]
        val e = vE[id - B]
        return if (e < 0) 0.0 else frac(id) * bTime[2 * e + if (fwd(id)) 0 else 1]
    }

    private fun head(id: Int): Double {
        val e = edge(id)
        if (e < 0 || P.L[e] * frac(id) < 0.3) return Double.NaN
        return if (fwd(id)) P.hd[e] else P.hd[e] + Math.PI
    }

    fun mask(id: Int): Int {
        val e = edge(id)
        return if (e < 0) 0 else P.vmask[e]
    }

    private fun tmask(id: Int): Int {
        val e = edge(id)
        return if (e < 0) 0 else P.tmask[e]
    }

    private fun runKind(id: Int): Int {
        val k = kind(id)
        return if (k == WALK && (tmask(id) and V_STAIRS) != 0) STAIRS else k
    }

    /** The cost (or with [real], only the real seconds) of going on from arc i (-1: the start) into arc o. */
    fun trans(i: Int, o: Int, real: Boolean = false): Double {
        val ki = if (i < 0) NONE else kind(i)
        val ko = kind(o)
        if (ko == NONE) return 0.0
        var t = 0.0
        var c = 0.0
        val eo = edge(o)
        val ro = runKind(o)
        val ri = if (i < 0) NONE else runKind(i)
        if (ro != ri && ro != WALK) {
            if (ro == ESC) t += Time.ESCALATOR_BOARD
            if (ro == LIFT) t += Time.LIFT_WAIT
            if (changesLevel(P, eo) || ro != ko) c += Time.LEVEL_CHANGE
            if (ro == STAIRS && S.fewer) c += Time.FEWER_STAIRS_ENTRY
        }
        if (real) return t
        val nm = tmask(o) and (if (i < 0) 0 else tmask(i)).inv() and S.active
        if (nm != 0) {
            if (nm and V_STAIRS != 0) c += Time.V_STAIRS_COST
            if (nm and V_ESC != 0) c += Time.V_ESCALATOR_COST
            if (nm and V_WCF != 0) c += Time.V_WHEELCHAIR_COST
            if (nm and V_STEEP != 0) c += Time.V_STEEP_COST
        }
        if (i >= 0 && ki != LIFT && ko != LIFT) {
            val h1 = head(i)
            val h2 = head(o)
            if (!h1.isNaN() && !h2.isNaN()) {
                val a = abs(StationRouter.angleDiff(h1, h2)) * 180 / Math.PI
                if (a > Time.TURN_FROM) c += Time.TURN_MAX * (a - Time.TURN_FROM) / (180 - Time.TURN_FROM)
            }
            val ei = edge(i)
            if (ki == WALK && ko == WALK && P.outdoor[ei] != P.outdoor[eo]) c += Time.OUTDOOR_SWITCH
        }
        return c + t
    }

    fun uturn(a: Int, b: Int): Boolean {
        val ea = edge(a)
        val eb = edge(b)
        return eb >= 0 && eb == ea && fwd(b) != fwd(a)
    }

    inline fun forOuts(v: Int, f: (Int) -> Unit) {
        if (v < P.N) {
            val l = P.outs[v]
            for (k in 0 until l.size) f(l[k])
        }
        extraOut[v]?.forEach(f)
    }

    inline fun forIns(v: Int, f: (Int) -> Unit) {
        if (v < P.N) {
            val l = P.ins[v]
            for (k in 0 until l.size) f(l[k])
        }
        extraIn[v]?.forEach(f)
    }
}

/** A min-heap of ids by cost. */
internal class MinHeap {
    private var k = DoubleArray(64)
    private var v = IntArray(64)
    private var n = 0
    val isEmpty
        get() = n == 0

    fun push(key: Double, value: Int) {
        if (n == k.size) {
            k = k.copyOf(n * 2)
            v = v.copyOf(n * 2)
        }
        var i = n++
        while (i > 0) {
            val p = (i - 1) shr 1
            if (k[p] <= key) break
            k[i] = k[p]
            v[i] = v[p]
            i = p
        }
        k[i] = key
        v[i] = value
    }

    var topKey = 0.0
        private set

    /** Pops the smallest; its key is in [topKey]. */
    fun pop(): Int {
        val top = v[0]
        topKey = k[0]
        n--
        if (n > 0) {
            val lk = k[n]
            val lv = v[n]
            var i = 0
            while (true) {
                var c = 2 * i + 1
                if (c >= n) break
                if (c + 1 < n && k[c + 1] < k[c]) c++
                if (k[c] >= lk) break
                k[i] = k[c]
                v[i] = v[c]
                i = c
            }
            k[i] = lk
            v[i] = lv
        }
        return top
    }
}

internal class Found(val arcs: List<Int>, val cost: Double)

/** Forward Dijkstra from S to T → the arcs and their cost, or null. */
internal fun forward(Q: Query): Found? {
    val dist = DoubleArray(Q.nA) { Double.POSITIVE_INFINITY }
    val prev = IntArray(Q.nA) { -1 }
    val heap = MinHeap()
    for (a in Q.sOut) {
        val d = Q.trans(-1, a) + Q.cost(a)
        if (d < dist[a]) {
            dist[a] = d
            heap.push(d, a)
        }
    }
    var goal = -1
    while (!heap.isEmpty) {
        val a = heap.pop()
        val d = heap.topKey
        if (d > dist[a]) continue
        val v = Q.to(a)
        if (v == Q.TN) {
            goal = a
            break
        }
        Q.forOuts(v) { b ->
            if (Q.usable(b) && !Q.uturn(a, b)) {
                val nd = d + Q.trans(a, b) + Q.cost(b)
                if (nd < dist[b]) {
                    dist[b] = nd
                    prev[b] = a
                    heap.push(nd, b)
                }
            }
        }
    }
    if (goal < 0) return null
    val arcs = ArrayList<Int>()
    var a = goal
    while (a >= 0) {
        arcs.add(a)
        a = prev[a]
    }
    arcs.reverse()
    return Found(arcs, dist[goal])
}

/** Backward Dijkstra from T: g[a] = cost from arc a (its start) to the end, nxt[a] = the arc after it. */
internal fun backward(Q: Query): Pair<DoubleArray, IntArray> {
    val g = DoubleArray(Q.nA) { Double.POSITIVE_INFINITY }
    val nxt = IntArray(Q.nA) { -1 }
    val heap = MinHeap()
    for (t in Q.tIn) {
        val c = Q.cost(t)
        if (c < g[t]) {
            g[t] = c
            heap.push(c, t)
        }
    }
    while (!heap.isEmpty) {
        val b = heap.pop()
        val d = heap.topKey
        if (d > g[b]) continue
        val v = Q.from(b)
        if (v == Q.SN) continue
        Q.forIns(v) { a ->
            if (Q.usable(a) && !Q.uturn(a, b)) {
                val nd = Q.cost(a) + Q.trans(a, b) + d
                if (nd < g[a]) {
                    g[a] = nd
                    nxt[a] = b
                    heap.push(nd, a)
                }
            }
        }
    }
    return Pair(g, nxt)
}

/** The nodes reachable from S through usable arcs. */
internal fun reachable(Q: Query): BooleanArray {
    val seen = BooleanArray(Q.P.N + 2)
    val stack = ArrayDeque<Int>()
    for (a in Q.sOut) {
        val v = Q.to(a)
        if (v < Q.P.N && !seen[v]) {
            seen[v] = true
            stack.addLast(v)
        }
    }
    while (stack.isNotEmpty()) {
        val v = stack.removeLast()
        val l = Q.P.outs[v]
        for (k in 0 until l.size) {
            val b = l[k]
            if (!Q.usable(b)) continue
            val w = Q.to(b)
            if (!seen[w]) {
                seen[w] = true
                stack.addLast(w)
            }
        }
    }
    return seen
}

/** One piece of a route, pts[i] → pts[i + 1]. */
internal data class Seg(
    val kind: String,
    val edge: Int,
    /** Along the slope / in plan, metres. */
    val len: Double,
    val hlen: Double,
    var time: Double,
    val dz: Double,
    val l0: Double,
    val l1: Double,
    val outdoor: Boolean,
    val warn: Boolean,
)

internal class Walked(
    val pts: List<XYL>,
    val segs: List<Seg>,
    val nodes: List<Int>,
    val used: Int,
    val srcCand: End?,
    val dstCand: End?,
)

/** Arcs → points, pieces and what the steps need. */
internal fun reconstruct(Q: Query, arcs: List<Int>): Walked {
    val P = Q.P
    val B = Q.B
    fun pointOn(e: Int, s: Double): XYL {
        val pa = P.nodes[P.EA[e]]
        val pb = P.nodes[P.EB[e]]
        return XYL(pa.x + s * (pb.x - pa.x), pa.y + s * (pb.y - pa.y), pa.level + s * (pb.level - pa.level))
    }
    fun fromPoint(id: Int): XYL {
        if (id < B) return P.nodes[Q.from(id)]
        val j = id - B
        if (Q.vE[j] >= 0) return pointOn(Q.vE[j], Q.vS0[j])
        return if (Q.vF[j] == Q.SN) Q.src[Q.vCs[j]].point else P.nodes[Q.vF[j]]
    }
    fun toPoint(id: Int): XYL {
        if (id < B) return P.nodes[Q.to(id)]
        val j = id - B
        if (Q.vE[j] >= 0) return pointOn(Q.vE[j], Q.vS1[j])
        return if (Q.vT[j] == Q.TN) Q.dst[Q.vCd[j]].point else P.nodes[Q.vT[j]]
    }
    fun same(p: XYL, q: XYL) = abs(p.x - q.x) < 1e-6 && abs(p.y - q.y) < 1e-6 && abs(p.level - q.level) < 1e-6
    val pts = ArrayList<XYL>()
    val segs = ArrayList<Seg>()
    val nodesOut = ArrayList<Int>()
    var used = 0
    var pending = 0.0
    arcs.forEachIndexed { i, a ->
        val p0 = fromPoint(a)
        val p1 = toPoint(a)
        if (pts.isEmpty()) pts.add(p0)
        val toN = Q.to(a)
        val fromN = Q.from(a)
        if (nodesOut.isEmpty() && fromN < P.N) nodesOut.add(fromN)
        if (toN < P.N && nodesOut.lastOrNull() != toN) nodesOut.add(toN)
        val t = Q.trans(if (i > 0) arcs[i - 1] else -1, a, real = true) + Q.time(a)
        used = used or (Q.mask(a) and Q.S.active)
        if (same(pts.last(), p1)) {
            pending += t
            return@forEachIndexed
        }
        val e = Q.edge(a)
        val k = Q.kind(a)
        val hl = hypot(p1.x - p0.x, p1.y - p0.y)
        val dzs = P.zf(p1.level) - P.zf(p0.level)
        val flat = if (e >= 0) P.L[e] * Q.frac(a) else hl
        val len = if (k == LIFT) 0.0 else if (k == WALK && abs(dzs) < 0.05) flat else hypot(flat, dzs)
        segs.add(
            Seg(
                StationRouter.kindNames[if (k == NONE) WALK else k],
                e,
                len,
                hl,
                t + pending,
                dzs,
                p0.level,
                p1.level,
                if (e >= 0) P.outdoor[e] else false,
                (Q.mask(a) and Q.S.active) != 0,
            ),
        )
        pending = 0.0
        pts.add(p1)
    }
    if (pending > 0 && segs.isNotEmpty()) segs.last().time += pending
    val first = arcs.firstOrNull() ?: -1
    val last = arcs.lastOrNull() ?: -1
    val sc = if (first >= B) Q.src[Q.vCs[first - B]] else Q.src.firstOrNull()
    val dc = if (last >= B) Q.dst[Q.vCd[last - B]] else Q.dst.firstOrNull()
    return Walked(pts, segs, nodesOut, used, sc, dc)
}
