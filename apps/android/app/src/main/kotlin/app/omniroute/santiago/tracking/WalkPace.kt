package app.omniroute.santiago.tracking

import kotlin.math.abs
import kotlin.math.roundToLong

/** A walked stretch: how long (s) and how far (m). */
internal data class Stretch(val s: Double, val m: Double)

/**
 * Measures how fast you walk from the location fixes: the port of makeTracker() in apps/web/src/walk-pace.ts. Fixes
 * (the phone's own, not filtered) become walked stretches handed to `commit`. A reading spans at least READ_S, so the
 * scatter of single fixes evens out; the phone's own speed counts when it gives one, else distance over time. Faster
 * than walking (a vehicle, running) drops the stretch and nothing counts until you stand still; slower is standing. A
 * stretch counts from MIN_S and MIN_M, when it led somewhere (start to end at least half its length: a drifting fix
 * wanders on the spot). Pure.
 */
internal class PaceMeter(private val commit: (Stretch) -> Unit) {
    private class Reading(val t: Long, val ll: LL, val speeds: MutableList<Float> = ArrayList())

    private class Bout(var s: Double, var m: Double, val a: LL, var b: LL)

    private var from: Reading? = null
    private var bout: Bout? = null
    private var riding = false // a reading was too fast for walking and there was no standstill since

    private fun end() {
        val w = bout
        bout = null
        if (w != null && w.s >= MIN_S && w.m >= MIN_M && Geo.distM(w.a, w.b) >= STRAIGHT * w.m)
            commit(Stretch(w.s, w.m))
    }

    fun fix(f: Fix) {
        if (!(f.acc <= MAX_ACC)) {
            end()
            from = null
            return
        }
        val r = from
        if (r == null || f.t < r.t || f.t - r.t > GAP_S * 1000) {
            end()
            riding = false
            from = Reading(f.t, f.ll)
            return
        }
        f.speed?.let { if (it >= 0) r.speeds += it }
        val dt = (f.t - r.t) / 1000.0
        if (dt < READ_S) return
        // The phone's own speed (measured from the satellite signal) when it gives one, else distance over time
        val v = if (r.speeds.size >= 3) r.speeds.average() else Geo.distM(r.ll, f.ll) / dt
        val a = r.ll
        from = Reading(f.t, f.ll)
        if (v > WALK_MAX) {
            bout = null
            riding = true
            return
        } // also drops the stretch so far: a tram that crawled, then sped up
        if (v < WALK_MIN) {
            end()
            riding = false
            return
        }
        if (riding) return // a vehicle slowing down or crawling
        val b = bout ?: Bout(0.0, 0.0, a, f.ll).also { bout = it }
        b.s += dt
        b.m += v * dt
        b.b = f.ll
        if (b.s >= MAX_S) end()
    }

    /** The fixes end here (the app goes to the background, the trip ends). */
    fun stop() {
        end()
        from = null
        riding = false
    }

    /** Throw away the stretch under way. */
    fun drop() {
        from = null
        bout = null
        riding = false
    }

    companion object {
        const val READ_S = 12
        const val GAP_S = 45
        const val MAX_ACC = 25.0
        const val WALK_MIN = 0.5
        const val WALK_MAX = 2.3
        const val MIN_S = 45.0
        const val MIN_M = 50.0
        const val STRAIGHT = 0.5
        const val MAX_S = 180.0
    }
}

/** A stretch as kept: its day number (days since 1970), seconds and metres. No positions are kept. */
internal data class Walked(val day: Long, val s: Int, val m: Int)

/**
 * What is kept of the walking measured: each stretch's day, length and duration (nothing else, no positions), on this
 * device only; deleted when "Adjust to how I walk" goes off. Port of the data half of apps/web/src/walk-pace.ts.
 */
internal class PaceBook(walks: List<Walked> = emptyList()) {
    var walks: List<Walked> = walks
        private set

    fun add(st: Stretch, day: Long) {
        walks =
            (walks + Walked(day, st.s.roundToLong().toInt(), st.m.roundToLong().toInt()))
                .filter { it.day > day - KEEP_DAYS }
                .takeLast(KEEP)
    }

    fun clear() {
        walks = emptyList()
    }

    /**
     * Your usual pace in km/h: the middle one of the stretches, each counted by how long it was. null: too little
     * walking yet (at least NEED_WALKS stretches and NEED_S of walking).
     */
    fun usualKmh(): Double? {
        val total = walks.sumOf { it.s }
        if (total <= 0 || walks.size < NEED_WALKS || total < NEED_S) return null
        var seen = 0
        for (w in walks.filter { it.s > 0 }.sortedBy { it.m.toDouble() / it.s }) {
            seen += w.s
            if (seen >= total / 2.0) return w.m.toDouble() / w.s * 3.6
        }
        return null
    }

    /** "day:s:m;day:s:m" */
    fun encode(): String = walks.joinToString(";") { "${it.day}:${it.s}:${it.m}" }

    companion object {
        const val KEEP = 40
        const val KEEP_DAYS = 60
        const val NEED_WALKS = 3
        const val NEED_S = 480

        /** What encode() wrote; whatever is unreadable is left out. */
        fun decode(text: String?): PaceBook =
            PaceBook(
                text.orEmpty().split(';').mapNotNull { part ->
                    val x = part.split(':')
                    if (x.size != 3) return@mapNotNull null
                    val d = x[0].toLongOrNull() ?: return@mapNotNull null
                    val s = x[1].toIntOrNull() ?: return@mapNotNull null
                    val m = x[2].toIntOrNull() ?: return@mapNotNull null
                    if (s > 0 && m > 0) Walked(d, s, m) else null
                },
            )
    }
}

/** The stops of the walking-speed slider (km/h, slow to fast) and which one a usual pace belongs to. */
internal object PaceStops {
    /** km past the halfway point between two stops before the speed moves on (no flipping near a boundary). */
    const val MARGIN = 0.15

    fun indexOf(kmh: Double, stops: List<Double>): Int = stops.indices.minByOrNull { abs(stops[it] - kmh) } ?: 0

    /** The stop a usual pace belongs to, seen from the stop in use `cur` (index). */
    fun stopFor(kmh: Double, cur: Int, stops: List<Double>): Int {
        if (stops.isEmpty()) return 0
        var i = cur.coerceIn(0, stops.size - 1)
        while (i < stops.size - 1 && kmh > (stops[i] + stops[i + 1]) / 2 + MARGIN) i++
        while (i > 0 && kmh < (stops[i] + stops[i - 1]) / 2 - MARGIN) i--
        return i
    }
}
