package app.omniroute.santiago.tracking

import kotlin.math.max
import kotlin.math.min

/**
 * Which vehicle you are on, from the last two minutes of fixes: the pure part of apps/web/src/app/ride-detect.ts.
 * Moving like a vehicle (motion()), along a trip's way, forward, and where its vehicle is by its live times (match()),
 * one answer only (decide()) and confirmed twice (confirm()). The Android port checks the journey's own rides; a ride
 * it does not plan shows as `none` (moving like a vehicle on none of them), which the sheet offers to replan from.
 */
internal object RideDetect {
    data class Stop(val seq: Int, val km: Double, val arr: Long?, val dep: Long?) // times: unix s

    data class Candidate(
        val key: String,
        val planned: Boolean,
        val live: Boolean,
        val path: List<LL>,
        val stops: List<Stop>,
        val continues: Boolean = false,
    ) {
        val cum: DoubleArray by lazy { Geo.cumKm(path) }
    }

    data class Match(
        val key: String,
        val score: Double,
        val boardSeq: Int,
        val lastSeq: Int,
        val nextSeq: Int?,
        val km: Double,
    )

    sealed class Decision {
        object Still : Decision()

        data class Planned(val key: String, val score: Double) : Decision()

        object None : Decision()

        object Unsure : Decision()

        data class Ride(val cand: Candidate, val match: Match) : Decision()
    }

    data class Seen(val key: String, val at: Long, val n: Int)

    const val WINDOW_MS = 120_000L
    const val MAX_ACC = 60.0
    const val MAX_GAP_MS = 30_000L
    const val MIN_FIXES = 4
    const val MIN_SPAN_MS = 40_000L
    const val MIN_DISP_M = 300.0
    const val MIN_SPEED = 3.5
    const val PEAK_SPEED = 6.5
    const val PEAK_MS = 15_000L
    const val STILL_MS = 45_000L
    const val STILL_M = 40.0
    const val MAX_AGE_MS = 20_000L
    const val NEAR_SHARE = 0.8
    const val FORWARD_SHARE = 0.7
    const val MAX_BACK_KM = 0.08
    val GAP_LIVE = 90.0 to 180.0
    val GAP_TIMETABLE = 150.0 to 240.0
    const val BOARD_SLACK_S = 90
    const val RIVAL_S = 40.0
    const val CONFIRM_MS = 15_000L
    const val CONFIRM_GAP_MS = 90_000L

    /**
     * The fixes worth looking at, oldest first: the last two minutes, accurate enough, since the last gap of over 30 s
     * and since you last stood still for 45 s.
     */
    fun recentFixes(fixes: List<Fix>, now: Long): List<Fix> {
        var win = fixes.filter { it.t > now - WINDOW_MS && it.t <= now + 5000 && it.acc <= MAX_ACC }.sortedBy { it.t }
        var k = win.size - 1
        while (k > 0 && win[k].t - win[k - 1].t <= MAX_GAP_MS) k--
        win = win.drop(max(0, k)).let { w -> w.filterIndexed { i, f -> i == 0 || f.t > w[i - 1].t } }
        for (z in win.size - 1 downTo 1) {
            var j = z
            while (j > 0 && Geo.distM(win[j - 1].ll, win[z].ll) <= STILL_M) j--
            if (win[z].t - win[j].t >= STILL_MS) return win.drop(z)
        }
        return win
    }

    data class Motion(val dispM: Double, val speed: Double, val spanMs: Long)

    /** Moving like a vehicle: far enough, fast enough, for long enough. */
    fun motion(win: List<Fix>, now: Long): Motion? {
        if (win.size < MIN_FIXES) return null
        val a = win.first()
        val z = win.last()
        val span = z.t - a.t
        if (span < MIN_SPAN_MS || now - z.t > MAX_AGE_MS) return null
        val disp = Geo.distM(a.ll, z.ll)
        val speed = disp / (span / 1000.0)
        if (disp < MIN_DISP_M || speed < MIN_SPEED) return null
        var peak = 0.0
        var j = 0
        for (i in win.indices) {
            while (j < win.size && win[j].t - win[i].t < PEAK_MS) j++
            if (j >= win.size) break
            peak = max(peak, Geo.distM(win[i].ll, win[j].ll) / ((win[j].t - win[i].t) / 1000.0))
        }
        return if (peak >= PEAK_SPEED) Motion(disp, speed, span) else null
    }

    /** When a trip's vehicle is at km, by its live times: [from, to] (s), a span while it stands at a stop. */
    fun vehicleTimeAt(stops: List<Stop>, km: Double): Pair<Double, Double>? {
        val s = stops.filter { it.arr != null || it.dep != null }
        if (s.size < 2 || km < s.first().km - 0.03 || km > s.last().km + 0.03) return null
        fun arr(x: Stop) = (x.arr ?: x.dep!!).toDouble()
        fun dep(x: Stop) = (x.dep ?: x.arr!!).toDouble()
        s.firstOrNull { kotlin.math.abs(km - it.km) <= 0.03 }
            ?.let {
                return arr(it) to dep(it)
            }
        for (i in s.indices) {
            val n = s.getOrNull(i + 1) ?: break
            if (km < n.km) {
                val f = if (n.km > s[i].km) (km - s[i].km) / (n.km - s[i].km) else 0.0
                val t = dep(s[i]) + (arr(n) - dep(s[i])) * f
                return t to t
            }
        }
        return null
    }

    /**
     * Where a trip's vehicle is at t (unix s) by its live times: km along its way; null without times or once it is
     * over (two minutes after its last stop).
     */
    fun vehicleKmAt(stops: List<Stop>, t: Double): Double? {
        val s = stops.filter { it.arr != null || it.dep != null }
        if (s.size < 2) return null
        fun arr(x: Stop) = (x.arr ?: x.dep!!).toDouble()
        fun dep(x: Stop) = (x.dep ?: x.arr!!).toDouble()
        for (i in 0 until s.size - 1) {
            val a = s[i]
            val b = s[i + 1]
            if (t <= dep(a)) return a.km
            if (t < arr(b)) return a.km + (b.km - a.km) * (t - dep(a)) / max(1.0, arr(b) - dep(a))
        }
        return if (t <= arr(s.last()) + 120) s.last().km else null
    }

    /** Each pass of the way within tol metres of p, in order along it. */
    fun passes(cs: List<LL>, cum: DoubleArray, p: LL, tol: Double): List<LineFoot> {
        val out = ArrayList<LineFoot>()
        var cur: LineFoot? = null
        for (j in 0 until cs.size - 1) {
            val q = Geo.projectOnSeg(p, cs[j], cs[j + 1])
            if (q.d <= tol) {
                if (cur == null || q.d < cur.d) cur = LineFoot(q.d, cum[j] + q.t * (cum[j + 1] - cum[j]))
            } else if (cur != null) {
                out += cur
                cur = null
            }
        }
        cur?.let { out += it }
        return out
    }

    private fun median(xs: List<Double>): Double {
        val s = xs.sorted()
        val m = s.size / 2
        return if (s.size % 2 == 1) s[m] else (s[m - 1] + s[m]) / 2
    }

    private fun tol(f: Fix) = min(90.0, max(40.0, f.acc + 30))

    /** Do the fixes fit this trip: along its way, forward, with its vehicle? */
    fun match(all: List<Fix>, c: Candidate, now: Long): Match? {
        if (c.path.size < 2 || c.stops.size < 2 || all.size < 2) return null
        val cum = c.cum
        val k0 = all.indexOfFirst { f -> Geo.projectOnto(c.path, cum, f.ll)?.let { it.d <= tol(f) } == true }
        if (k0 < 0) return null
        val win = all.drop(k0)
        if (k0 > 0 && motion(win, now) == null) return null
        fun chain(first: LineFoot): List<LineFoot>? {
            val pr = arrayListOf(first)
            for (f in win.drop(1)) {
                val prev = pr.last().km - MAX_BACK_KM
                var q = Geo.projectOnto(c.path, cum, f.ll, prev)
                if (q == null || q.d > tol(f)) {
                    val any = Geo.projectOnto(c.path, cum, f.ll)
                    if (any != null && (q == null || any.d < q.d)) q = any
                }
                pr += q ?: return null
            }
            return pr
        }
        val dispKm = Geo.distKm(win.first().ll, win.last().ll)
        fun fits(pr: List<LineFoot>): Boolean {
            val near = pr.withIndex().count { (k, q) -> q.d <= tol(win[k]) }
            if (near < NEAR_SHARE * win.size || pr.last().d > tol(win.last())) return false
            if (pr.last().km - pr.first().km < FORWARD_SHARE * dispKm) return false
            var top = Double.NEGATIVE_INFINITY
            for (q in pr) {
                if (q.km < top - MAX_BACK_KM) return false
                top = max(top, q.km)
            }
            return true
        }
        return passes(c.path, cum, win.first().ll, tol(win.first()))
            .mapNotNull { chain(it) }
            .filter { fits(it) }
            .mapNotNull { withVehicle(win, c, it) }
            .minByOrNull { it.score }
    }

    private fun withVehicle(win: List<Fix>, c: Candidate, pr: List<LineFoot>): Match? {
        val gaps = ArrayList<Double>()
        for (k in win.indices) {
            if (pr[k].d > tol(win[k])) continue
            val span = vehicleTimeAt(c.stops, pr[k].km) ?: return null
            val t = win[k].t / 1000.0
            gaps += if (t < span.first) span.first - t else if (t > span.second) t - span.second else 0.0
        }
        val (medMax, maxMax) = if (c.live) GAP_LIVE else GAP_TIMETABLE
        if (gaps.isEmpty()) return null
        val score = median(gaps)
        if (score > medMax || gaps.max() > maxMax) return null
        val km0 = pr.first().km
        val board = c.stops.lastOrNull { it.km <= km0 + 0.05 } ?: c.stops.first()
        val left = board.dep ?: board.arr
        if (left != null && left > win.first().t / 1000.0 + BOARD_SLACK_S) return null
        val kz = pr.last().km
        val next = c.stops.firstOrNull { it.km > kz + 0.03 }
        val last = c.stops.lastOrNull { it.km <= kz + 0.03 } ?: board
        return Match(c.key, score, board.seq, last.seq, next?.seq, kz)
    }

    fun decide(fixes: List<Fix>, cands: List<Candidate>, now: Long): Decision {
        val win = recentFixes(fixes, now)
        if (motion(win, now) == null) return Decision.Still
        var fits = cands.mapNotNull { c -> match(win, c, now)?.let { c to it } }
        val plannedKeys = fits.filter { it.first.planned }.map { it.first.key }.toSet()
        fits = fits.filter { it.first.planned || it.first.key !in plannedKeys }
        if (fits.isEmpty()) return Decision.None
        fits = fits.sortedBy { it.second.score }
        val best = fits.first()
        if (best.first.planned) return Decision.Planned(best.first.key, best.second.score)
        if (fits.any { it !== best && it.first.key != best.first.key && it.second.score - best.second.score < RIVAL_S })
            return Decision.Unsure
        return Decision.Ride(best.first, best.second)
    }

    /** Two answers in a row, at least CONFIRM_MS apart, naming the same trip. */
    fun confirm(seen: Seen?, d: Decision, fixAt: Long): Pair<Seen?, Boolean> {
        if (d !is Decision.Ride) return null to false
        val key = d.cand.key
        if (seen == null || seen.key != key || fixAt - seen.at > CONFIRM_GAP_MS) return Seen(key, fixAt, 1) to false
        if (fixAt - seen.at < CONFIRM_MS) return seen to (seen.n >= 2)
        val next = Seen(key, fixAt, seen.n + 1)
        return next to (next.n >= 2)
    }

    /** The journey's rides as candidates. */
    fun candidates(m: TripModel): List<Candidate> =
        m.rides.map { r ->
            Candidate(
                key = r.leg.key,
                planned = true,
                live = r.live != null || r.stops.any { it.live },
                path = r.line,
                continues = m.journey.exitIndex(r.index) != r.index,
                stops =
                    r.stops.mapIndexed { k, c -> Stop(c.seq, r.stopKm[k], c.arrMs()?.div(1000), c.depMs()?.div(1000)) },
            )
        }
}
