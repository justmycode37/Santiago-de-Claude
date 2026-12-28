package app.omniroute.santiago.tracking

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Your position from the GPS fixes, steadier where they are coarse: the port of apps/web/src/gps-filter.ts. A fix as
 * precise as GOOD_M or better is taken as it is. A coarser one (a street canyon, inside a train or building, a network
 * fix) is blended with where you were: the coarser it is next to how sure that still is, the less it moves you. How
 * sure where you were is fades with the time since and with how fast you were going; how sure the result is never goes
 * below FLOOR of the fix's own accuracy (errors of fixes one after another are alike: they do not average out), unless
 * a precise fix not long before made it so. Nothing is carried on by a speed: a turn or a stop is never overshot.
 *
 * A coarse fix far further off than both accuracies allow is left out, unless more fixes agree with it: two taken at
 * least AGREE_MS apart and both as precise as AGREE_ACC, or three of any precision. After a gap without fixes you are
 * where the next one says. Pure: no Android, no clock.
 *
 * The tracker follows `filtered()` (the position it makes of you); ride detection and the walking-pace measurement read
 * the fixes as the phone gave them, as the web does.
 */
internal class GpsFilter {
    /**
     * What the filter makes of one fix: where you are, how sure (m), as of when. taken: the fix counted (false: left
     * out, `ll` is where you were). raw: it is the fix as it came.
     */
    data class Estimate(val ll: LL, val acc: Double, val t: Long, val taken: Boolean, val raw: Boolean)

    private var p: LL? = null
    private var s = 0.0 // how sure the position is (m)
    private var t = 0L
    private var speed = 0.0 // m/s, as last known
    private var out: List<Fix> = emptyList() // coarse fixes left out, oldest first, that agree with each other
    private var recent: List<Fix> = emptyList() // the fixes of the last SPEED_MS taken
    private var anchor: Pair<Double, Long>? = null // the last precise fix taken: its accuracy and time

    /** Forget everything (another source of fixes). */
    fun reset() {
        p = null
        out = emptyList()
        speed = 0.0
        recent = emptyList()
        anchor = null
        s = 0.0
        t = 0
    }

    /**
     * The fix as the tracker should have it: placed by the filter, with the phone's own course and speed; null when the
     * filter left it out (a coarse stray).
     */
    fun filtered(f: Fix): Fix? {
        val e = update(f)
        if (!e.taken) return null
        return if (e.raw) f else f.copy(ll = e.ll, acc = e.acc, t = e.t)
    }

    fun update(f: Fix): Estimate {
        val acc = max(1.0, f.acc)
        val dt = (f.t - t) / 1000.0
        val here = p
        // (afresh: nothing of before holds, how fast you went neither)
        if (here == null || dt > GAP_MS / 1000.0 || dt < 0) {
            speed = 0.0
            recent = emptyList()
            return take(f, acc)
        }
        if (acc <= GOOD_M) return take(f, acc)
        // how sure where you were still is: less with the time since, more so at speed
        val sp = hypot(s, (WANDER + SPEED_K * speed) * dt)
        val off = Geo.distM(here, f.ll)
        if (off > GATE * hypot(sp, acc) + OUT_M) {
            fun near(a: Fix) = Geo.distM(a.ll, f.ll) <= a.acc + acc + OUT_M
            out = out.filter { it.t < f.t && near(it) } + f
            val first = out.first()
            val agreed =
                out.size >= 3 ||
                    (out.size >= 2 && f.t - first.t >= AGREE_MS && first.acc <= AGREE_ACC && acc <= AGREE_ACC)
            if (agreed) return take(f, acc)
            return Estimate(here, s, t, taken = false, raw = false)
        }
        out = emptyList()
        // blended: as far towards the fix as how sure each is. Never surer than FLOOR of its accuracy, unless a precise
        // fix not long ago made it so (as sure as that one, less what you can have gone since)
        val w = (sp * sp) / (sp * sp + acc * acc)
        val (de, dn) = toXY(here, f.ll)
        val ll = offset(here, w * de, w * dn)
        val a = anchor
        val anchored =
            if (a != null) a.first + (WANDER + SPEED_K * speed) * (f.t - a.second) / 1000.0
            else Double.POSITIVE_INFINITY
        val sure = max(max(sqrt(w) * acc, min(FLOOR * acc, anchored)), MIN_M)
        p = ll
        s = sure
        t = f.t
        noteSpeed(f)
        return Estimate(ll, sure, f.t, taken = true, raw = false)
    }

    // Where you are is where the fix says
    private fun take(f: Fix, acc: Double): Estimate {
        p = f.ll
        s = acc
        t = f.t
        out = emptyList()
        anchor = if (acc <= GOOD_M) acc to f.t else null
        noteSpeed(f)
        return Estimate(f.ll, acc, f.t, taken = true, raw = true)
    }

    // How fast you go (speedOf() over the fixes taken in the last SPEED_MS), eased so that one fix does not swing it
    private fun noteSpeed(f: Fix) {
        recent = recent.filter { it.t > f.t - SPEED_MS && it.t < f.t } + f
        val v = speedOf(recent) ?: return
        speed += (min(v, 70.0) - speed) * 0.5
    }

    companion object {
        /** As precise as this (m), a fix is taken as it is. */
        const val GOOD_M = 20.0
        /** How sure a blended position is: at least this share of the fix's accuracy, and this many m. */
        const val FLOOR = 0.6
        const val MIN_M = 8.0
        /**
         * How far you can have gone each second without it showing in your speed (m/s), and how much of your speed
         * counts towards that.
         */
        const val WANDER = 3.0
        const val SPEED_K = 2.0
        /** A coarse fix further off than this many times the two accuracies together, plus OUT_M, is left out... */
        const val GATE = 3.0
        const val OUT_M = 30.0
        /** ...unless others agree with it: one taken AGREE_MS later, both as precise as AGREE_ACC (m), or two more. */
        const val AGREE_MS = 2000L
        const val AGREE_ACC = 150.0
        /** After this long without a fix (ms), the next one is where you are. */
        const val GAP_MS = 30_000L
        /** How long back (ms) the fixes are looked at for how fast you go. */
        const val SPEED_MS = 12_000L

        private const val RAD = PI / 180
        private const val M_PER_DEG = 6371008.8 * RAD

        /** East and north (m) of `p` that `q` lies. */
        fun toXY(p: LL, q: LL): Pair<Double, Double> =
            (q.lon - p.lon) * cos(p.lat * RAD) * M_PER_DEG to (q.lat - p.lat) * M_PER_DEG

        fun offset(p: LL, east: Double, north: Double) =
            LL(p.lat + north / M_PER_DEG, p.lon + east / (M_PER_DEG * cos(p.lat * RAD)))
    }
}

/**
 * How fast you go (m/s), from fixes (oldest first, the newest last): the phone's own speed with the newest where it
 * gives one, else the straight line that fits the fixes best (its slope, less what their scatter alone could make of
 * it: standing is no speed); with fewer than 4 fixes over 3 s the way from the one before the newest (less both
 * accuracies). null: too few fixes to tell. Port of speedOf() in apps/web/src/gps-filter.ts.
 */
internal fun speedOf(r: List<Fix>): Double? {
    val n = r.size
    val f = r.lastOrNull() ?: return null
    f.speed?.let { if (it.isFinite() && it >= 0) return it.toDouble() }
    val total = (f.t - r[0].t) / 1000.0
    if (n >= 4 && total >= 3) {
        val t0 = r[0].t
        val ts = r.map { (it.t - t0) / 1000.0 }
        val xy = r.map { GpsFilter.toXY(r[0].ll, it.ll) }
        val mt = ts.sum() / n
        val stt = ts.sumOf { (it - mt) * (it - mt) }
        fun slope(k: Int): Double {
            val m = xy.sumOf { if (k == 0) it.first else it.second } / n
            return ts.indices.sumOf { i -> (ts[i] - mt) * ((if (k == 0) xy[i].first else xy[i].second) - m) } / stt
        }
        val acc = r.sumOf { it.acc } / n
        return max(0.0, hypot(slope(0), slope(1)) - 0.8 * acc / sqrt(stt))
    }
    if (n >= 2 && total >= 1) {
        val a = r[n - 2]
        val dt = (f.t - a.t) / 1000.0
        if (dt <= 0) return null
        return max(0.0, Geo.distM(a.ll, f.ll) - a.acc - f.acc) / dt
    }
    return null
}
