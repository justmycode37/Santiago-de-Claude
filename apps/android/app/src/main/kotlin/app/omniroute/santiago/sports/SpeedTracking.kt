package app.omniroute.santiago.sports

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * How fast you ski each kind of run, or ride (down, on the flat, up) each kind of trail, measured from the device's own
 * fixes when you have switched it on (src/extensions/ski/track.ts, mtb/track.ts, docs/ski.md, docs/mtb.md). Two fixes
 * one after the other on the same run or trail are one stretch: its time, the metres along the line (as the router
 * counts them), the height (the trail's smoothed heights, never the phone's altitude) and the top speed. Lifts, coarse
 * fixes, jumps, gaps, standing still and pushing are left out. Kept on the device only as a sum per day and kind, no
 * track, never sent anywhere.
 */

/**
 * A position from the device: when (ms), where, how accurate (m), its own speed (m/s; null: none) and whether it is
 * mocked.
 */
data class SportsFix(
    val t: Long,
    val lon: Double,
    val lat: Double,
    val acc: Double,
    val speed: Double? = null,
    val simulated: Boolean = false,
) {
    val at
        get() = LngLat(lon, lat)
}

/**
 * One kind on one day: seconds, metres along the line, metres up (+) or down (bike), top speed (km/h; 0: none
 * measured).
 */
data class Tally(val s: Double, val m: Double, val dz: Double = 0.0, val top: Double = 0.0) {
    val kmh
        get() = if (s > 0) m / s * 3.6 else 0.0

    operator fun plus(o: Tally) = Tally(s + o.s, m + o.m, dz + o.dz, max(top, o.top))
}

/** By Swiss date ("2026-12-12"), then by kind: ski "easy"…, bike "down2:-8", "flat0:+2", "up1:+6". */
typealias SpeedHistory = Map<String, Map<String, Tally>>

/** A stretch between two fixes, under its key in the history. */
data class Stretch(val key: String, val tally: Tally)

internal object SpeedTrack {
    const val MAX_ACC = 25.0
    const val MIN_KMH = 3.0
    const val HOLD_S = 5.0
    const val HOLD_ERROR_S = 60.0
    const val MAX_GAP_S = 20.0
    const val TOP_WINDOW_S = 5.0
    const val MAX_DAYS = 100
    const val ENOUGH_S = 600.0
    const val MAX_CLIMB_MH = 1800.0
    const val FLAT_G = .03

    fun snapM(sport: Sport) = if (sport == Sport.SKI) 40.0 else 25.0

    fun maxKmh(sport: Sport) = if (sport == Sport.SKI) 120.0 else 80.0

    private val DAY = Regex("^\\d{4}-\\d{2}-\\d{2}$")
    private val BIKE_KEY = Regex("^((down|flat)[0-5]|up[0-3]):[+-]\\d+$")

    fun validKey(sport: Sport, k: String) = if (sport == Sport.SKI) k in SkiRouter.GRADE_NAMES else BIKE_KEY.matches(k)

    /** Adds a stretch to the day's sums and forgets the oldest days beyond MAX_DAYS. */
    fun add(h: SpeedHistory, day: String, x: Stretch): SpeedHistory {
        val out = LinkedHashMap(h)
        val d = LinkedHashMap(out[day].orEmpty())
        d[x.key] = d[x.key]?.plus(x.tally) ?: x.tally
        out[day] = d
        return trim(out)
    }

    private fun trim(h: Map<String, Map<String, Tally>>): SpeedHistory {
        if (h.size <= MAX_DAYS) return h
        val keep = h.keys.sorted().takeLast(MAX_DAYS).toSet()
        return h.filterKeys { it in keep }
    }

    /**
     * The sums of the given days (all by default), by kind; bike keys without their grade ("down2") unless `grades`.
     */
    fun tally(h: SpeedHistory, days: Collection<String> = h.keys, grades: Boolean = false): Map<String, Tally> {
        val out = LinkedHashMap<String, Tally>()
        for (day in days) for ((k, t) in h[day].orEmpty()) {
            val key = if (grades) k else k.substringBefore(':')
            out[key] = out[key]?.plus(t) ?: t
        }
        return out
    }

    /**
     * The ski router's speed on an easy run (5–80 km/h) that gives the time measured on all runs, or null before
     * ENOUGH_S.
     */
    fun skiKmh(h: SpeedHistory): Double? {
        var s = 0.0
        var easyM = 0.0
        for ((k, t) in tally(h)) {
            val d = SkiRouter.GRADE_NAMES.indexOf(k)
            if (d < 0) continue
            s += t.s
            easyM += t.m / SkiRouter.PACE[d]
        }
        return if (s >= ENOUGH_S) min(80.0, max(5.0, (easyM / s * 3.6).roundToInt().toDouble())) else null
    }

    private class Seg(val t: Tally, val d: Int)

    private fun segments(h: SpeedHistory, kinds: Set<String>) =
        tally(h, grades = true).mapNotNull { (k, t) ->
            val kd = k.substringBefore(':')
            if (kd.dropLast(1) in kinds) Seg(t, kd.last() - '0') else null
        }

    private fun solve(time: (Double) -> Double, s: Double, lo0: Double, hi0: Double, step: Double): Double {
        var lo = lo0
        var hi = hi0
        repeat(30) {
            val mid = (lo + hi) / 2
            if (time(mid) > s) lo = mid else hi = mid
        }
        return Math.round((lo + hi) / 2 / step) * step
    }

    private fun segTime(segs: List<Seg>, kmh: Double, climb: Double) = segs.sumOf {
        MtbRouter.segmentSeconds(it.t.m, it.t.dz, it.d, MtbRouter.Prefs(kmh, climb, 5))
    }

    /**
     * The bike router's climbing rate (100–2000 m/h, to 10) that with `kmh` gives the time measured climbing, or null
     * before ENOUGH_S.
     */
    fun bikeClimb(h: SpeedHistory, kmh: Double): Double? {
        val segs = segments(h, setOf("up"))
        val s = segs.sumOf { it.t.s }
        if (s < ENOUGH_S) return null
        return solve({ c -> segTime(segs, kmh, c) }, s, 100.0, 2000.0, 10.0)
    }

    /**
     * The bike router's speed (6–40 km/h) that gives the time measured descending and on the level, or null before
     * ENOUGH_S.
     */
    fun bikeKmh(h: SpeedHistory): Double? {
        val segs = segments(h, setOf("down", "flat"))
        val s = segs.sumOf { it.t.s }
        if (s < ENOUGH_S) return null
        var kmh = MtbRouter.DEFAULT_KMH
        if (bikeClimb(h, kmh) == null)
            return solve({ v -> segTime(segs, v, v * MtbRouter.CLIMB_PER_KMH) }, s, 6.0, 40.0, 1.0)
        repeat(3) {
            val climb = bikeClimb(h, kmh)!!
            kmh = solve({ v -> segTime(segs, v, climb) }, s, 6.0, 40.0, 1.0)
        }
        return kmh
    }

    // ---- kept as JSON, as the web keeps it (and read back as it may be, any version, maybe edited) ----

    fun toJson(h: SpeedHistory): String = buildString {
        append('{')
        for ((i, day) in h.keys.sorted().withIndex()) {
            if (i > 0) append(',')
            append('"').append(day).append("\":{")
            for ((j, e) in h[day].orEmpty().entries.withIndex()) {
                if (j > 0) append(',')
                val t = e.value
                append('"')
                    .append(e.key.replace("\"", ""))
                    .append("\":{\"s\":")
                    .append(num(t.s))
                    .append(",\"m\":")
                    .append(num(t.m))
                    .append(",\"dz\":")
                    .append(num(t.dz))
                    .append(",\"top\":")
                    .append(num(t.top))
                    .append('}')
            }
            append('}')
        }
        append('}')
    }

    private fun num(v: Double) = if (v.isFinite()) (Math.round(v * 100) / 100.0).toString() else "0"

    fun fromJson(sport: Sport, text: String?): SpeedHistory {
        val o = text?.let { MiniJson.parse(it) } as? Map<*, *> ?: return emptyMap()
        val out = LinkedHashMap<String, Map<String, Tally>>()
        for ((day, kinds) in o) {
            if (day !is String || !DAY.matches(day) || runCatching { java.time.LocalDate.parse(day) }.isFailure)
                continue
            val m = kinds as? Map<*, *> ?: continue
            val d = LinkedHashMap<String, Tally>()
            for ((k, v) in m) {
                if (k !is String || !validKey(sport, k)) continue
                val t = v as? Map<*, *> ?: continue
                val s = t["s"] as? Double ?: continue
                val mm = t["m"] as? Double ?: continue
                val dz = (t["dz"] as? Double) ?: 0.0
                val top = (t["top"] as? Double) ?: 0.0
                if (
                    !(s > 0) ||
                        !(mm >= 0) ||
                        !dz.isFinite() ||
                        !(top >= 0) ||
                        !s.isFinite() ||
                        !mm.isFinite() ||
                        !top.isFinite()
                )
                    continue
                d[k] = Tally(s, mm, dz, top)
            }
            if (d.isNotEmpty()) out[day] = d
        }
        return trim(out)
    }
}

/**
 * Takes the device's fixes one at a time, for one sport: the stretch since the last one, if it counts. Not thread-safe:
 * feed it from one coroutine.
 */
internal class StretchTracker(val sport: Sport) {
    private class Taken(
        val t: Long,
        val at: LngLat,
        val acc: Double,
        val area: Area,
        val p: Int,
        val along: Double,
        val z: Double,
        val walked: Double,
    ) {
        var from: Taken? = null
    }

    private var last: Taken? = null
    private val win = ArrayList<Pair<Long, Double>>()
    private var jump: Pair<Long, LngLat>? = null
    private var profileArea: Area? = null
    private val profiles = HashMap<Int, DoubleArray>()

    /** A trail's smoothed heights, worked out once per area and trail. */
    private fun profileOf(area: Area, p: Int): DoubleArray {
        if (profileArea !== area) {
            profileArea = area
            profiles.clear()
        }
        return profiles.getOrPut(p) { MtbRouter.profile(area.tracks[p]) }
    }

    /** The run/trail the fix is on (-1: none, or a lift is nearer), how far along it, its height there (bike). */
    private fun on(area: Area, at: LngLat): Triple<Int, Double, Double> {
        val snap = SpeedTrack.snapM(sport)
        var p = -1
        var best: Beside? = null
        for ((i, x) in area.tracks.withIndex()) {
            // (ski: unrated runs would blur the kinds; on a two-way run going up is not told from skiing it)
            if (sport == Sport.SKI && (x.grade < 0 || x.twoWay)) continue
            val b = beside(x.line, at.lon, at.lat)
            if (b.d < (best?.d ?: snap)) {
                p = i
                best = b
            }
        }
        val b = best ?: return Triple(-1, 0.0, 0.0)
        // a lift beside or over it (ski: riding down a gondola; bike: lifts carry bikes up)
        val lifts = if (sport == Sport.SKI) area.lifts.filter { it.kind in SkiRouter.RIDE_DOWN } else area.lifts
        if (lifts.any { beside(it.line, at.lon, at.lat).d < b.d }) return Triple(-1, 0.0, 0.0)
        if (sport == Sport.SKI) return Triple(p, b.along, 0.0)
        val z = profileOf(area, p)
        return Triple(p, b.along, z[b.i - 1] + (z[b.i] - z[b.i - 1]) * b.t)
    }

    fun take(area: Area, fix: SportsFix): Stretch? {
        if (fix.simulated || !(fix.acc <= SpeedTrack.MAX_ACC)) return null
        var prev = last?.takeIf { it.area === area }
        val dt = if (prev != null) (fix.t - prev.t) / 1000.0 else Double.POSITIVE_INFINITY
        if (dt <= 0) return null
        val moved = if (prev != null) distM(prev.at, fix.at) else 0.0
        val maxKmh = SpeedTrack.maxKmh(sport)
        val snap = SpeedTrack.snapM(sport)
        var anew = false
        if (dt <= SpeedTrack.MAX_GAP_S && moved / dt * 3.6 > maxKmh) {
            val j = jump
            val jdt = if (j != null) (fix.t - j.first) / 1000.0 else 0.0
            jump = fix.t to fix.at
            if (
                j == null ||
                    moved - maxKmh / 3.6 * dt < snap ||
                    !(jdt > 0 && jdt <= SpeedTrack.MAX_GAP_S && distM(j.second, fix.at) / jdt * 3.6 <= maxKmh)
            )
                return null
            prev = null
            anew = true
        }
        jump = null
        val walked = (last?.walked ?: 0.0) + moved
        val (p0, along, z) = on(area, fix.at)
        val p = if (anew) -1 else p0
        val now = Taken(fix.t, fix.at, fix.acc, area, p, along, z, walked)
        last = now
        val x = counts(area, prev, now, fix, dt, p0)
        if (x == HELD) return null
        if (x == null) {
            win.clear()
            win.add(fix.t to along)
            return null
        }
        // the top speed: the phone's own (Doppler, steadier than positions) when it fits the stretch, else along the
        // line over TOP_WINDOW_S or more
        val kmh = x.tally.m / x.tally.s * 3.6
        val phone = fix.speed?.let { it * 3.6 } ?: Double.NaN
        win.add(fix.t to along)
        var from = -1
        var i = 0
        while (i < win.size - 1 && fix.t - win[i].first >= SpeedTrack.TOP_WINDOW_S * 1000) {
            from = i
            i++
        }
        if (from > 0) repeat(from) { win.removeAt(0) }
        val w = if (from >= 0) win[0] else null
        val overWin = if (w != null) abs(along - w.second) / (fix.t - w.first) * 3600 else 0.0
        val top =
            if (phone.isFinite() && phone > 0 && phone <= min(maxKmh, max(1.5 * kmh, kmh + 15))) phone else overWin
        return x.copy(tally = x.tally.copy(top = top))
    }

    private val HELD = Stretch("", Tally(0.0, 0.0))

    private fun counts(area: Area, prev: Taken?, now: Taken, fix: SportsFix, dt: Double, p: Int): Stretch? {
        if (prev == null || dt > SpeedTrack.MAX_GAP_S || now.p < 0) return null
        if (sport == Sport.BIKE && fix.speed == 0.0) return null
        val from = prev.from ?: prev
        val s = (fix.t - from.t) / 1000.0
        if (now.p != from.p) return null
        val snap = SpeedTrack.snapM(sport)
        val maxKmh = SpeedTrack.maxKmh(sport)
        if (sport == Sport.SKI) {
            // runs are drawn downhill: going back up one is a lift or a walk
            val m = now.along - from.along
            val kmh = m / s * 3.6
            if (kmh < SpeedTrack.MIN_KMH && m > -snap && s < SpeedTrack.HOLD_S) {
                now.from = from
                return HELD
            }
            if (kmh < SpeedTrack.MIN_KMH || kmh > maxKmh) return null
            // further along than across the ground: snapped onto the run's other leg
            if (m > distM(from.at, now.at) * 1.3 + 5) return null
            return Stretch(SkiRouter.GRADE_NAMES[area.tracks[p].grade], Tally(s, m))
        }
        val t = area.tracks[p]
        val fwd = now.along - from.along
        val m = abs(fwd)
        val kmh = m / s * 3.6
        val inError = m <= from.acc + fix.acc
        if (
            (inError || kmh < SpeedTrack.MIN_KMH) &&
                s < (if (inError) SpeedTrack.HOLD_ERROR_S else SpeedTrack.HOLD_S) &&
                (!t.oneWay || fwd > -snap)
        ) {
            now.from = from
            return HELD
        }
        if (inError || kmh < SpeedTrack.MIN_KMH || kmh > maxKmh || (t.oneWay && fwd < 0)) return null
        if (m > (now.walked - from.walked) * 1.3 + 5) return null
        val dz = now.z - from.z
        val g = dz / m
        val d = MtbRouter.difficultyOf(t)
        if (g > 0 && (g > MtbRouter.RIDE_MAX[d] || dz / s * 3600 > SpeedTrack.MAX_CLIMB_MH)) return null
        val kind = if (g < -SpeedTrack.FLAT_G) "down" else if (g > SpeedTrack.FLAT_G) "up" else "flat"
        val bin = (if (g > 0) "+" else "-") + (Math.round(abs(g) * 50) * 2)
        return Stretch("$kind$d:$bin", Tally(s, m, dz))
    }
}
