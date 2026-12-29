package app.omniroute.santiago.indoor

import app.omniroute.santiago.indoor.IndoorModel.Companion.ELEVATOR
import app.omniroute.santiago.indoor.IndoorModel.Companion.ESCALATOR
import app.omniroute.santiago.indoor.IndoorModel.Companion.F_INDOOR
import app.omniroute.santiago.indoor.IndoorModel.Companion.F_ONEWAY
import app.omniroute.santiago.indoor.IndoorModel.Companion.STAIRS
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * xorshift32 as `INDOORLOC.rng` (apps/web/src/indoorloc.ts): the same seed gives the same walk, for tests and replays.
 */
class IndoorRandom(seed: Int) {
    private var s: Int = if (seed == 0) 0x9e3779b9.toInt() else seed

    fun next(): Double {
        s = s xor (s shl 13)
        s = s xor (s ushr 17)
        s = s xor (s shl 5)
        return (s.toLong() and 0xFFFFFFFFL).toDouble() / 4294967296.0
    }

    fun gauss(): Double {
        var u = 0.0
        var v = 0.0
        while (u == 0.0) u = next()
        while (v == 0.0) v = next()
        return sqrt(-2 * ln(u)) * cos(2 * PI * v)
    }
}

/** Signed difference a − b in degrees, in −180..180. */
internal fun angDiff(a: Double, b: Double): Double = ((a - b + 540.0) % 360.0 + 360.0) % 360.0 - 180.0

/**
 * The indoor particle filter, a port of `INDOORLOC.Filter` (apps/web/src/indoorloc.ts; behaviour and numbers in
 * docs/indoor-positioning.md). Particles live ON the walking network; a particle changes floor only along a stair,
 * escalator, ramp or lift edge, so a pressure jump, a heading glitch or a GPS jump cannot move you to another floor by
 * itself. Steps alone never place you: a GPS fix near the station, a sign, the journey or your own word does.
 *
 * Every evidence method returns the new estimate. Times are seconds on any monotonic clock.
 */
class IndoorFilter(
    val model: IndoorModel,
    val opts: Options = Options(),
    seed: Int = (System.nanoTime() and 0x7fffffff).toInt(),
) {
    /** Defaults as indoorloc.ts DEFAULTS. */
    data class Options(
        val particles: Int = 1500,
        val stepLength: Double = 0.7,
        val stepSigma: Double = 0.12,
        val headingSigma: Double = 30.0,
        val escalatorSpeed: Double = 0.5,
        val liftSpeed: Double = 1.0,
        val liftRate: Double = 0.08,
        val baroSigma: Double = 1.2,
        val baroOutlier: Double = 0.05,
        val baroJump: Double = 2.5,
        val gpsMinSigma: Double = 12.0,
        val gpsOutlier: Double = 0.15,
        val resampleEss: Double = 0.5,
    )

    /** A place something seen can be. li null: any floor. */
    data class Candidate(
        val x: Double,
        val y: Double,
        val li: Int?,
        val sigma: Double = 10.0,
        val w: Double = 1.0,
        val label: String = "",
    )

    /** What the last evidence did, for a read-out. */
    data class Evidence(
        val baro: String? = null,
        val signCandidates: Int? = null,
        val signStrength: Double? = null,
        val recovered: Int? = null,
        val relocalised: String? = null,
        val reset: String? = null,
    )

    sealed interface Estimate {
        val confident: Boolean
    }

    data object Unknown : Estimate {
        override val confident = false
    }

    data class Tracking(
        /** On the most likely floor, snapped to the walking network (model metres). */
        val x: Double,
        val y: Double,
        val lat: Double,
        val lng: Double,
        /** Index into the model's levels, its OSM id, and how likely. */
        val li: Int,
        val level: Double,
        val levelProb: Double,
        /** Level id → probability (floors under 0.5 % left out). */
        val levelProbs: Map<Double, Double>,
        /** Spread of the particles on that floor (m). */
        val sigma: Double,
        /** One floor clearly wins (> 0.8) and the spread is small (< 15 m). */
        override val confident: Boolean,
        val z: Double,
        val t: Double?,
        val evidence: Evidence,
    ) : Estimate

    private val M = model
    private val rand = IndoorRandom(seed)
    val n: Int = opts.particles
    val e = IntArray(n)
    val s = DoubleArray(n)
    val d = IntArray(n)
    val k = DoubleArray(n)
    val hb = DoubleArray(n)
    val bo = DoubleArray(n)
    val ride = DoubleArray(n)
    val w = DoubleArray(n) { 1.0 / n }
    var t: Double? = null
        private set

    var initialised = false
        private set

    var ess: Double = n.toDouble()
        private set

    private var baroSet = false
    private var lastBaroZ: Double? = null
    private var lastBaroT: Double? = null
    private var baroHoldUntil: Double? = null
    private val baroHist = ArrayList<DoubleArray>()
    private var still = 0.0
    private var evidence = Evidence()
    private var lastGpsT: Double? = null
    private var gpsMiss = 0
    private var wSlow: Double? = null
    private var wFast: Double? = null
    private var cum: DoubleArray? = null
    private var last: Tracking? = null
    private val listeners = ArrayList<(Estimate) -> Unit>()

    fun on(fn: (Estimate) -> Unit): IndoorFilter {
        listeners.add(fn)
        return this
    }

    private fun emit(): Estimate {
        val est = estimate()
        for (f in listeners) f(est)
        return est
    }

    private fun bearing(edge: Int, dir: Int) = if (dir > 0) M.ebear[edge] else (M.ebear[edge] + 180) % 360

    private fun spawn(i: Int, cand: List<IndoorModel.Hit>?) {
        val edge: Int
        val pos: Double
        if (!cand.isNullOrEmpty()) {
            val c = cand[floor(rand.next() * cand.size).toInt().coerceAtMost(cand.size - 1)]
            edge = c.e
            pos = min(M.elen[edge], max(0.0, c.s + (rand.next() - 0.5) * 4))
        } else {
            val cm =
                cum
                    ?: DoubleArray(M.ne)
                        .also { a ->
                            var acc = 0.0
                            for (j in 0 until M.ne) {
                                acc += M.elen[j]
                                a[j] = acc
                            }
                        }
                        .also { cum = it }
            val r = rand.next() * cm[M.ne - 1]
            var lo = 0
            var hi = M.ne - 1
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (cm[mid] < r) lo = mid + 1 else hi = mid
            }
            edge = lo
            pos = rand.next() * M.elen[edge]
        }
        e[i] = edge
        s[i] = pos
        d[i] = if (rand.next() < 0.5) 1 else -1
        if (M.ef[edge] and F_ONEWAY != 0) d[i] = 1
        k[i] = 1 + 0.12 * rand.gauss()
        hb[i] = 8 * rand.gauss()
        ride[i] = 0.0
        // a particle placed on another floor must not inherit the old one's barometer offset
        bo[i] = if (baroSet && lastBaroZ != null) lastBaroZ!! - M.at(edge, pos).z else 0.0
    }

    /** Start (or restart) around (x, y) within r metres and/or on these floors; nothing: anywhere in the station. */
    fun init(x: Double? = null, y: Double? = null, r: Double = 20.0, levels: List<Int>? = null): Estimate {
        if (M.ne == 0) return Unknown
        var cand: MutableList<IndoorModel.Hit>? = null
        if (x != null && y != null) {
            cand = mutableListOf()
            for (l in levels?.takeIf { it.isNotEmpty() } ?: listOf(null)) cand.addAll(M.nearEdges(x, y, l, r))
            if (cand.isEmpty()) cand = null
        } else if (!levels.isNullOrEmpty()) {
            val set = levels.toSet()
            cand = mutableListOf()
            for (edge in 0 until M.ne) if (M.li[M.ea[edge]] in set)
                repeat(max(1, kotlin.math.ceil(M.elen[edge] / 5).toInt())) {
                    cand.add(IndoorModel.Hit(edge, M.elen[edge] * rand.next(), 0.0))
                }
        }
        baroSet = false
        lastBaroZ = null
        lastBaroT = null
        baroHoldUntil = null
        baroHist.clear()
        lastGpsT = null
        gpsMiss = 0
        wSlow = null
        wFast = null
        evidence = Evidence()
        still = 0.0
        for (i in 0 until n) spawn(i, cand)
        w.fill(1.0 / n)
        bo.fill(0.0)
        initialised = true
        return emit()
    }

    // Move particle i by dist metres along the network, choosing at junctions the way that best fits the heading
    private fun move(i: Int, distIn: Double, heading: Double?, sigma: Double, allowVertical: Boolean = true): Double {
        var dist = distIn
        var edge = e[i]
        var pos = s[i]
        var dir = d[i]
        var fit = 1.0
        var guard = 0
        if (M.ek[edge] == ELEVATOR) {
            dir = if (pos > M.elen[edge] / 2) 1 else -1
            ride[i] = 0.0
        } else if (heading != null) {
            if (abs(angDiff(heading + hb[i], bearing(edge, dir))) > 100 && M.ef[edge] and F_ONEWAY == 0) dir = -dir
        }
        while (dist > 1e-6 && guard++ < 50) {
            val len = M.elen[edge]
            val left = if (dir > 0) len - pos else pos
            if (dist <= left) {
                pos += dir * dist
                dist = 0.0
                break
            }
            dist -= left
            val node = if (dir > 0) M.eb[edge] else M.ea[edge]
            val cur = edge
            val opts = M.out[node].filter { (f, _) -> f != cur && (allowVertical || M.li[M.ea[f]] == M.li[M.eb[f]]) }
            if (opts.isEmpty()) {
                dir = -dir
                pos = if (dir > 0) 0.0 else len
                fit *= 0.1
                continue
            }
            val curBear = bearing(edge, dir)
            var tot = 0.0
            val ws = DoubleArray(opts.size)
            for ((j, o) in opts.withIndex()) {
                val (f, fd) = o
                val b = bearing(f, fd)
                val ref = if (heading != null) heading + hb[i] else curBear
                val sg = if (heading != null) sigma else 50.0
                val dd = if (M.ek[f] == ELEVATOR) 0.0 else angDiff(ref, b)
                val wj = (if (M.ek[f] == ELEVATOR) 0.02 else 1.0) * exp(-dd * dd / (2 * sg * sg)) + 1e-4
                ws[j] = wj
                tot += wj
            }
            var r = rand.next() * tot
            var j = 0
            while (r > ws[j] && j < ws.size - 1) {
                r -= ws[j]
                j++
            }
            if (heading != null) fit *= min(1.0, ws[j] * 1.2)
            val (f, fd) = opts[j]
            edge = f
            dir = fd
            pos = if (fd > 0) 0.0 else M.elen[f]
        }
        e[i] = edge
        s[i] = pos
        d[i] = dir
        return fit
    }

    // Time passes: escalators carry particles on them, lifts take particles that wait at them
    private fun time(dt: Double) {
        if (dt <= 0) return
        still += dt
        for (i in 0 until n) {
            val edge = e[i]
            val kind = M.ek[edge]
            if (kind == ESCALATOR) {
                d[i] = if (M.ef[edge] and F_ONEWAY != 0) 1 else d[i]
                move(i, opts.escalatorSpeed * dt, null, 50.0)
            } else if (kind == ELEVATOR) {
                if (ride[i] <= 0) {
                    if (still > 4 && rand.next() < opts.liftRate * dt) {
                        ride[i] = 1.0
                        d[i] = if (rand.next() < 0.5) 1 else -1
                    }
                    continue
                }
                val dz = abs(M.z[M.ea[edge]] - M.z[M.eb[edge]]).takeIf { it > 0 } ?: 4.0
                s[i] += d[i] * M.elen[edge] * (opts.liftSpeed * dt / dz)
                if (s[i] <= 0 || s[i] >= M.elen[edge]) {
                    val node = if (s[i] <= 0) M.ea[edge] else M.eb[edge]
                    val next = M.out[node].filter { (f, _) -> M.ek[f] == ELEVATOR && f != edge }
                    if (next.isNotEmpty() && rand.next() < 0.5) {
                        val (f, fd) = next[floor(rand.next() * next.size).toInt().coerceAtMost(next.size - 1)]
                        e[i] = f
                        d[i] = fd
                        s[i] = if (fd > 0) 0.0 else M.elen[f]
                    } else {
                        s[i] = min(M.elen[edge], max(0.0, s[i]))
                        ride[i] = 0.0
                    }
                }
            } else if (still > 4) {
                val node = if (s[i] < 3) M.ea[edge] else if (M.elen[edge] - s[i] < 3) M.eb[edge] else -1
                if (node >= 0 && rand.next() < opts.liftRate * dt) {
                    val lifts = M.out[node].filter { (f, _) -> M.ek[f] == ELEVATOR }
                    if (lifts.isNotEmpty()) {
                        val (f, fd) = lifts[floor(rand.next() * lifts.size).toInt().coerceAtMost(lifts.size - 1)]
                        e[i] = f
                        d[i] = fd
                        s[i] = if (fd > 0) 0.0 else M.elen[f]
                        ride[i] = 1.0
                    }
                }
            }
            bo[i] += 0.04 * sqrt(dt) * rand.gauss()
        }
    }

    private fun advance(at: Double?) {
        if (at == null) return
        val t0 = t
        if (t0 != null && at > t0) time(min(at - t0, 30.0))
        if (t0 == null || at > t0) t = at
    }

    /**
     * A step: [length] metres (default 0.7), [heading] the walking direction (deg, true north) or null, [stairs] if
     * known.
     */
    fun step(
        at: Double,
        length: Double? = null,
        heading: Double? = null,
        headingSigma: Double? = null,
        stairs: Boolean? = null,
    ): Estimate {
        if (!initialised) return estimate()
        advance(at)
        still = 0.0
        val len = length ?: opts.stepLength
        val h = heading?.takeIf { it.isFinite() }
        val sg = headingSigma ?: opts.headingSigma
        var lik = 0.0
        for (i in 0 until n) {
            val dist = max(0.2, len * k[i] + opts.stepSigma * rand.gauss())
            val fit = move(i, dist, h, sg)
            var m: Double
            if (h != null) {
                val edge = e[i]
                val dd = if (M.ek[edge] == ELEVATOR) 0.0 else angDiff(h + hb[i], bearing(edge, d[i]))
                m = 0.1 + exp(-dd * dd / (2 * sg * sg)) * (0.2 + 0.8 * fit)
            } else m = 0.3 + 0.7 * fit
            if (stairs != null) {
                val edge = e[i]
                val onStairs = (M.ek[edge] == STAIRS || M.ek[edge] == ESCALATOR) && M.li[M.ea[edge]] != M.li[M.eb[edge]]
                m *= if (onStairs == stairs) 1.0 else 0.35
            }
            lik += w[i] * m
            w[i] *= m
            hb[i] += 1.5 * rand.gauss()
            k[i] = min(1.5, max(0.6, k[i] + 0.01 * rand.gauss()))
        }
        recover(lik)
        normalise("step")
        return emit()
    }

    // Augmented MCL: particles explain the steps much worse lately than they used to: some start again near the
    // estimate
    private fun recover(lik: Double) {
        val ws = wSlow?.let { it + 0.02 * (lik - it) } ?: lik
        val wf = wFast?.let { it + 0.25 * (lik - it) } ?: lik
        wSlow = ws
        wFast = wf
        val p = max(0.0, 1 - wf / (ws * 0.9))
        val est = last
        if (p > 0.05 && est != null) {
            val cnt = floor(n * min(0.3, p)).toInt()
            val same = M.nearEdges(est.x, est.y, est.li, 35.0)
            val any = M.nearEdges(est.x, est.y, null, 35.0)
            repeat(cnt) {
                val i = floor(rand.next() * n).toInt().coerceAtMost(n - 1)
                val r = rand.next()
                spawn(i, if (r < 0.6 && same.isNotEmpty()) same else if (r < 0.85 && any.isNotEmpty()) any else null)
                w[i] = lik / n
            }
            evidence = evidence.copy(recovered = cnt)
            wFast = wSlow
        }
    }

    /** Nothing but time (every second or so: escalators and lifts move you while you stand). */
    fun tick(at: Double): Estimate {
        if (!initialised) {
            t = at
            return estimate()
        }
        advance(at)
        return emit()
    }

    /** Relative barometric height from hPa (only changes matter); [zMetres] instead for tests. */
    fun pressure(at: Double, hPa: Double? = null, zMetres: Double? = null): Estimate {
        if (!initialised) return estimate()
        advance(at)
        val zz = zMetres ?: hPa?.let { -(it - 1013.25) * HPA_TO_M } ?: return estimate()
        baroHist.removeAll { at - it[0] > 4 }
        baroHist.add(doubleArrayOf(at, zz))
        val old = baroHist[0]
        val v = if (at - old[0] >= 1.5) abs(zz - old[1]) / (at - old[0]) else 0.0
        val hold = baroHoldUntil
        if (v > opts.baroJump * 0.6 || (hold != null && at < hold)) {
            if (hold == null || at >= hold) baroHoldUntil = at + 20
            else if (v > opts.baroJump * 0.6) baroHoldUntil = max(hold, at + 10)
            evidence = evidence.copy(baro = "disturbed")
            return estimate()
        }
        if (hold != null) {
            baroHoldUntil = null
            for (i in 0 until n) bo[i] = zz - M.at(e[i], s[i]).z
            lastBaroZ = zz
            evidence = evidence.copy(baro = "re-anchored")
            return estimate()
        }
        if (!baroSet) {
            for (i in 0 until n) bo[i] = zz - M.at(e[i], s[i]).z
            baroSet = true
            lastBaroZ = zz
            return estimate()
        }
        val dtb = lastBaroT?.let { min(5.0, max(0.2, at - it)) } ?: 1.0
        lastBaroT = at
        val temper = min(1.0, 0.3 * dtb)
        for (i in 0 until n) {
            val p = M.at(e[i], s[i])
            val lvl = M.levels[p.li]
            val sg = hypot(opts.baroSigma, min(lvl.sh, 3.0) * 0.5)
            val r = zz - (p.z + bo[i])
            w[i] *= (opts.baroOutlier + exp(-r * r / (2 * sg * sg))).pow(temper)
            bo[i] += 0.01 * dtb * r
        }
        lastBaroZ = zz
        evidence = evidence.copy(baro = "ok")
        normalise("pressure")
        return emit()
    }

    // a usable fix needs sky: you are most likely outdoors or near street level
    private fun gpsFloor(edge: Int, p: IndoorModel.EdgePoint, acc: Double): Double {
        val outdoor = M.ef[edge] and F_INDOOR == 0
        val nearStreet = abs(p.z) < 2.5
        return when {
            acc < 15 -> if (outdoor) 1.0 else if (nearStreet) 0.45 else 0.12
            acc < 50 -> if (outdoor) 1.0 else if (nearStreet) 0.7 else 0.4
            else -> 1.0
        }
    }

    /**
     * A GPS fix (WGS 84) with its accuracy in metres (default 30). Weak indoors, heavy-tailed, tempered when frequent.
     */
    fun gps(at: Double, lat: Double, lng: Double, accuracy: Double? = null): Estimate {
        val xy = M.fromLatLng(lat, lng)
        val acc = accuracy?.takeIf { it > 0 } ?: 30.0
        val sg = max(opts.gpsMinSigma, acc * 1.2)
        if (!initialised) {
            val r = min(80.0, sg * 2)
            if (M.nearEdges(xy.x, xy.y, null, r).isEmpty()) return estimate()
            init(xy.x, xy.y, r)
            lastGpsT = at
            t = at
            for (i in 0 until n) w[i] *= gpsFloor(e[i], M.at(e[i], s[i]), acc)
            normalise("gps")
            return emit()
        }
        advance(at)
        val temper = lastGpsT?.let { min(1.0, max(0.1, (at - it) / 8)) } ?: 1.0
        lastGpsT = at
        val outlier = if (acc < 15) 0.01 else if (acc < 50) 0.05 else opts.gpsOutlier
        var best = 0.0
        for (i in 0 until n) {
            val p = M.at(e[i], s[i])
            val dd = hypot(p.x - xy.x, p.y - xy.y)
            val g = exp(-dd * dd / (2 * sg * sg))
            best = max(best, g)
            w[i] *= ((outlier + g) * gpsFloor(e[i], p, acc)).pow(temper)
        }
        gpsMiss = if (best < 0.01 && acc < 20) gpsMiss + 1 else 0
        if (gpsMiss >= 3) {
            val mass = w.sum()
            val near = M.nearEdges(xy.x, xy.y, null, min(60.0, sg * 2))
            if (near.isNotEmpty())
                repeat((n * 0.3).toInt()) {
                    val i = floor(rand.next() * n).toInt().coerceAtMost(n - 1)
                    spawn(i, near)
                    w[i] = mass / n * gpsFloor(e[i], M.at(e[i], s[i]), acc)
                }
            evidence = evidence.copy(relocalised = "gps")
            gpsMiss = 0
        }
        normalise("gps")
        return emit()
    }

    /** A lift started moving ([up]: true up, false down, null unknown). */
    fun lift(at: Double, up: Boolean?): Estimate {
        if (!initialised) init()
        advance(at)
        for (i in 0 until n) {
            val edge = e[i]
            if (M.ek[edge] == ELEVATOR) {
                ride[i] = 1.0
                continue
            }
            val node = if (s[i] < 4) M.ea[edge] else if (M.elen[edge] - s[i] < 4) M.eb[edge] else -1
            val lifts =
                if (node >= 0)
                    M.out[node].filter { (f, fd) ->
                        M.ek[f] == ELEVATOR && (up == null || up == (M.z[if (fd > 0) M.eb[f] else M.ea[f]] > M.z[node]))
                    }
                else emptyList()
            if (lifts.isNotEmpty()) {
                val (f, fd) = lifts[floor(rand.next() * lifts.size).toInt().coerceAtMost(lifts.size - 1)]
                e[i] = f
                d[i] = fd
                s[i] = if (fd > 0) 0.0 else M.elen[f]
                ride[i] = 1.0
            } else w[i] *= 0.05
        }
        normalise("motion")
        return emit()
    }

    /** Something seen (a sign): candidate places and a strength 0..1 (default 0.8). Several candidates: ambiguous. */
    fun landmark(at: Double, candidates: List<Candidate>, strength: Double? = null): Estimate {
        if (!initialised) init()
        advance(at)
        val kk = strength ?: 0.8
        if (candidates.isEmpty()) return estimate()
        var best = 0.0
        for (i in 0 until n) {
            val p = M.at(e[i], s[i])
            var lik = 0.0
            for (c in candidates) {
                val dd = hypot(p.x - c.x, p.y - c.y)
                val lvl = if (c.li == null || c.li == p.li) 1.0 else 0.02
                lik = max(lik, c.w * lvl * exp(-dd * dd / (2 * c.sigma * c.sigma)))
            }
            best = max(best, lik)
            w[i] *= (1 - kk) * (1 - kk) + kk * lik
        }
        if (kk >= 0.5 && (kk >= 0.7 || best < 0.05)) {
            val mix = if (best < 0.05) 0.5 else 0.2
            val frac = if (best < 0.05) 0.3 else 0.15
            inject(candidates, frac, mix / (frac * n) * ((1 - kk) * (1 - kk) + kk))
        }
        evidence = evidence.copy(signCandidates = candidates.size, signStrength = Math.round(kk * 100) / 100.0)
        normalise("landmark")
        return emit()
    }

    /**
     * You (or the journey) say: on this floor (index), maybe near this spot (model metres). Restarts the filter there.
     */
    fun prior(li: Int? = null, x: Double? = null, y: Double? = null, r: Double = 40.0): Estimate =
        init(x, y, r, li?.let { listOf(it) })

    /** The app was in the background for dt seconds: anything could have happened nearby. */
    fun gap(at: Double, dt: Double): Estimate {
        if (!initialised) return estimate()
        for (i in 0 until n) move(i, rand.next() * min(dt, 120.0) * 1.2, null, 60.0)
        t = at
        return emit()
    }

    private fun inject(cands: List<Candidate>, frac: Double, weight: Double) {
        repeat(floor(n * frac).toInt()) {
            val i = floor(rand.next() * n).toInt().coerceAtMost(n - 1)
            val c = cands[floor(rand.next() * cands.size).toInt().coerceAtMost(cands.size - 1)]
            val near = M.nearEdges(c.x, c.y, c.li, c.sigma * 1.5)
            if (near.isEmpty()) return@repeat
            spawn(i, near)
            w[i] = weight
        }
    }

    private fun normalise(why: String) {
        var sum = 0.0
        for (i in 0 until n) {
            if (!(w[i] >= 0)) w[i] = 0.0
            sum += w[i]
        }
        if (!(sum > 1e-300)) {
            val est = last
            if (est != null) init(est.x, est.y, 60.0) else init()
            evidence = evidence.copy(reset = why)
            return
        }
        var q = 0.0
        for (i in 0 until n) {
            w[i] /= sum
            q += w[i] * w[i]
        }
        ess = 1 / q
        if (ess < n * opts.resampleEss) resample()
    }

    private fun resample() {
        val idx = IntArray(n)
        var c = w[0]
        var j = 0
        val u0 = rand.next() / n
        for (i in 0 until n) {
            val u = u0 + i.toDouble() / n
            while (u > c && j < n - 1) {
                j++
                c += w[j]
            }
            idx[i] = j
        }
        fun cp(a: IntArray) {
            val b = a.copyOf()
            for (i in 0 until n) a[i] = b[idx[i]]
        }
        fun cp(a: DoubleArray) {
            val b = a.copyOf()
            for (i in 0 until n) a[i] = b[idx[i]]
        }
        cp(e)
        cp(s)
        cp(d)
        cp(k)
        cp(hb)
        cp(bo)
        cp(ride)
        w.fill(1.0 / n)
        for (i in 0 until n) s[i] = min(M.elen[e[i]], max(0.0, s[i] + (rand.next() - 0.5) * 0.6))
    }

    /** Where are we? Never averaged across floors; [Unknown] until something placed you. */
    fun estimate(): Estimate {
        if (!initialised) return Unknown
        val pl = DoubleArray(M.levels.size)
        val pts = Array(n) { M.at(e[it], s[it]) }
        for (i in 0 until n) pl[pts[i].li] += w[i]
        var li = 0
        for (j in 1 until pl.size) if (pl[j] > pl[li]) li = j
        var sx = 0.0
        var sy = 0.0
        var sw = 0.0
        for (i in 0 until n) if (pts[i].li == li) {
            sx += pts[i].x * w[i]
            sy += pts[i].y * w[i]
            sw += w[i]
        }
        if (!(sw > 0)) return Unknown
        val x = sx / sw
        val y = sy / sw
        var v = 0.0
        for (i in 0 until n) if (pts[i].li == li) v += w[i] * ((pts[i].x - x).pow(2) + (pts[i].y - y).pow(2))
        val sigma = sqrt(v / sw)
        val snap = M.nearestOnLevel(x, y, li, 40.0)
        val sp = snap?.let { M.at(it.e, it.s) }
        val px = sp?.x ?: x
        val py = sp?.y ?: y
        val probs = LinkedHashMap<Double, Double>()
        M.levels.forEachIndexed { j, l -> if (pl[j] > 0.005) probs[l.id] = Math.round(pl[j] * 1000) / 1000.0 }
        val (lat, lng) = M.toLatLng(px, py)
        val est =
            Tracking(
                px,
                py,
                lat,
                lng,
                li,
                M.levels[li].id,
                pl[li],
                probs,
                sigma,
                pl[li] > 0.8 && sigma < 15,
                M.levels[li].h,
                t,
                evidence,
            )
        last = est
        return est
    }

    companion object {
        /** m per hPa near 960 hPa (Swiss lowlands), as indoorloc.ts. */
        const val HPA_TO_M = 8.43 * 1013.25 / 960
    }
}
