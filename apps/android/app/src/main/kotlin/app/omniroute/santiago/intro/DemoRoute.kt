package app.omniroute.santiago.intro

import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/** A point in the frame of Bern's station model (stations3d/SCHEMA.md): metres, x east, y north. */
internal data class P(val x: Double, val y: Double) {
    operator fun plus(o: P) = P(x + o.x, y + o.y)

    operator fun minus(o: P) = P(x - o.x, y - o.y)

    operator fun times(k: Double) = P(x * k, y * k)
}

internal fun lerp(a: P, b: P, t: Double) = P(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)

internal fun lerp(a: Double, b: Double, t: Double) = a + (b - a) * t

internal fun clamp01(t: Double) = t.coerceIn(0.0, 1.0)

internal fun smoothStep(t: Double): Double {
    val u = clamp01(t)
    return u * u * u * (u * (u * 6 - 15) + 10)
}

internal fun gentleStep(t: Double): Double {
    val u = clamp01(t)
    return u * u * (3 - 2 * u)
}

/** Compass bearing (degrees, 0 = north, clockwise) from [a] to [b]. */
internal fun bearingOf(a: P, b: P): Double = atan2(b.x - a.x, b.y - a.y) * 180 / PI

/** The way round from [a] to [b] that is shortest, [t] of it. */
internal fun lerpAngle(a: Double, b: Double, t: Double): Double {
    val d = ((b - a) % 360 + 540) % 360 - 180
    return a + d * t
}

/** A line measured along its length. */
internal class Path(val points: List<P>) {
    private val cum: DoubleArray =
        DoubleArray(points.size).also { c ->
            for (i in 1 until points.size) c[i] =
                c[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
    val total: Double
        get() = cum.lastOrNull() ?: 0.0

    fun at(s: Double): P {
        if (points.size < 2) return points.firstOrNull() ?: P(0.0, 0.0)
        val d = s.coerceIn(0.0, total)
        var i = 1
        while (i < points.lastIndex && cum[i] < d) i++
        val span = cum[i] - cum[i - 1]
        return if (span <= 0) points[i] else lerp(points[i - 1], points[i], (d - cum[i - 1]) / span)
    }

    /** The way the line goes at [s] (over a few metres either side). */
    fun bearing(s: Double): Double = bearingOf(at(s - 4), at(s + 4)).let { if (it.isFinite()) it else 0.0 }

    /**
     * The way to look from [s]: the average of where the line goes over the next [ahead] metres, so that a short zigzag
     * of a footpath does not swing the map.
     */
    fun look(s: Double, ahead: Double): Double {
        var x = 0.0
        var y = 0.0
        var d = -3.0
        while (d < ahead) {
            val a = at(s + d)
            val b = at(s + d + 1)
            val len = hypot(b.x - a.x, b.y - a.y)
            if (len > 1e-6) {
                x += (b.x - a.x) / len
                y += (b.y - a.y) / len
            }
            d += 1.0
        }
        return if (hypot(x, y) < 1e-6) bearing(total) else atan2(x, y) * 180 / PI
    }

    /** The distance along the line of the point nearest to [p]. */
    fun nearest(p: P): Double {
        var best = Double.MAX_VALUE
        var at = 0.0
        for (i in 1 until points.size) {
            val a = points[i - 1]
            val b = points[i]
            val dx = b.x - a.x
            val dy = b.y - a.y
            val len2 = dx * dx + dy * dy
            val t = if (len2 <= 0) 0.0 else clamp01(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)
            val q = P(a.x + dx * t, a.y + dy * t)
            val dist = hypot(p.x - q.x, p.y - q.y)
            if (dist < best) {
                best = dist
                at = cum[i - 1] + t * (cum[i] - cum[i - 1])
            }
        }
        return at
    }
}

/**
 * The demo's journey in Bern, as the web has it (apps/web/src/onboarding.ts): the two walks as the station router finds
 * them in stations3d/bern.js (Hirschengraben stop C → stop B; Bern, Bahnhof stop B → in front of the main entrance),
 * and tram 9's track from the south end of Hirschengraben past platform B to the stop at the station and on. Fixed: no
 * timetable request, the same at any time of day.
 */
internal object DemoRoute {
    private const val LON0 = 7.4391
    private const val LAT0 = 46.9488
    private val kx = 111_320.0 * cos(LAT0 * PI / 180)
    private const val KY = 110_540.0

    val WALK_1 =
        Path(
            listOf(
                P(-68.8, -200.8),
                P(-78.4, -198.5),
                P(-85.7, -204.2),
                P(-93.0, -202.3),
                P(-94.1, -202.8),
                P(-98.6, -207.9),
                P(-99.9, -210.4),
            ),
        )
    val WALK_3 =
        Path(
            listOf(
                P(120.3, -126.7),
                P(118.7, -120.3),
                P(117.6, -116.1),
                P(116.8, -113.1),
                P(116.6, -112.4),
                P(116.4, -108.7),
                P(103.6, -104.1),
                P(100.0, -93.2),
                P(94.9, -84.9),
                P(94.9, -83.1),
                P(94.3, -81.3),
                P(93.3, -80.1),
                P(86.0, -66.0),
                P(79.4, -53.1),
                P(75.8, -38.9),
            ),
        )
    val TRACK =
        Path(
            listOf(
                P(-124.94, -292.28),
                P(-101.92, -209.02),
                P(-98.92, -201.22),
                P(-96.81, -197.73),
                P(-93.51, -193.85),
                P(-88.1, -189.5),
                P(-81.77, -185.81),
                P(-68.47, -179.57),
                P(-60.85, -176.88),
                P(-51.79, -174.12),
                P(-32.43, -169.1),
                P(6.48, -159.55),
                P(45.36, -150.04),
                P(61.27, -145.76),
                P(75.1, -141.14),
                P(141.57, -117.85),
                P(181.2, -104.6),
            ),
        )

    /** Where the tram's front stops at Hirschengraben B (just past the end of the walk) and at Bern, Bahnhof B. */
    val S_HG = TRACK.nearest(P(-102.4, -207.2))
    val S_BHF = TRACK.nearest(P(113.0, -127.9))
    /** Where you are in the tram: at its first door. */
    val S0 = S_HG - 9
    val S1 = S_BHF - 9

    const val LINE = "9"
    const val OPERATOR = "Städtische Verkehrsbetriebe Bern"
    const val FROM = "Bern, Hirschengraben"
    const val TO = "Bern, Bahnhof"
    const val PLATFORM = "B"

    fun lon(p: P) = LON0 + p.x / kx

    fun lat(p: P) = LAT0 + p.y / KY

    fun coordOf(p: P): Coord = coord(lat(p), lon(p))

    /** The ride from the first door at Hirschengraben to the one at Bern, Bahnhof, every 2 m. */
    fun ridePoints(): List<P> {
        val out = ArrayList<P>()
        var s = S0
        while (s < S1) {
            out += TRACK.at(s)
            s += 2.0
        }
        out += TRACK.at(S1)
        return out
    }
}

/** Encodes a line as Kante does (latitude first, precision 7), the inverse of kante.decodePath. */
internal fun encodePath(points: List<Coord>): String {
    val out = StringBuilder()
    var lat = 0L
    var lon = 0L
    fun put(delta: Long) {
        var v = if (delta < 0) (delta shl 1).inv() else delta shl 1
        while (v >= 0x20) {
            out.append(((0x20 or (v and 0x1f).toInt()) + 63).toChar())
            v = v ushr 5
        }
        out.append((v.toInt() + 63).toChar())
    }
    for (c in points) {
        put(c.latE7 - lat)
        put(c.lonE7 - lon)
        lat = c.latE7.toLong()
        lon = c.lonE7.toLong()
    }
    return out.toString()
}

/** What the card at the top says (what the app tells you at that moment). */
internal enum class DemoCard(val title: String, val detail: String) {
    Walk1("Walk to tram platform B", "Across Hirschengraben, 40 m. Tram 9 comes in 1 min"),
    Waiting("Waiting for tram 9", "Bern, Hirschengraben, platform B"),
    Riding("You’re on tram 9", "The app noticed that you got on. Next stop: Bern, Bahnhof"),
    There("Bern, Bahnhof: get off here", "Then a short walk to the main entrance of the station"),
    Walk3("Walk to the main entrance", "Across Bahnhofplatz and under the Baldachin, 100 m"),
    Done("You have arrived", "Bern main station, main entrance"),
}

/** One picture of the demo: where you are, which way the map looks, how close, and what the card says. */
internal data class DemoFrame(
    val act: Int,
    val card: DemoCard,
    val you: P,
    val bearing: Double,
    val zoom: Double,
    val onTram: Boolean,
    val arrived: Boolean,
)

/**
 * The demo as a function of its own clock (milliseconds of the journey as it was made; see [DemoClock] for the pace).
 * Act 1 walks across Hirschengraben, act 2 waits for tram 9, notices you got on and rides to Bern, Bahnhof, act 3 walks
 * under the Baldachin to the main entrance. Pure, so the same at every frame rate.
 */
internal object DemoScript {
    const val WALK_MS = 1.3 // a normal walking pace, metres a second…
    const val SPEED_1 = 1.5
    const val SPEED_3 = 1.9 // …and how much faster each walk plays it
    const val Z_WALK = 18.6
    const val Z_RIDE = 17.7
    const val PITCH = 54.0
    private const val HOP = 900.0
    private const val WAIT = 2400.0
    private const val NOTICE = 1700.0
    private const val RIDE = 9000.0
    private const val THERE = 1500.0

    private val w1 = DemoRoute.WALK_1
    private val w3 = DemoRoute.WALK_3
    private val track = DemoRoute.TRACK
    private val s0 = DemoRoute.S0
    private val s1 = DemoRoute.S1

    val walk1Ms = w1.total / (WALK_MS * SPEED_1) * 1000
    val walk3Ms = w3.total / (WALK_MS * SPEED_3) * 1000
    /** When acts 2 and 3 begin, and when you have arrived. */
    val act2At = walk1Ms
    val act3At = act2At + HOP + WAIT + NOTICE + RIDE + THERE
    val endAt = act3At + HOP + walk3Ms

    /** Visual column weights of the three acts bar (Walk, Tram 9, Walk), summing to 3.0. */
    const val ACT_1_WEIGHT = 1.16f
    const val ACT_2_WEIGHT = 0.68f
    const val ACT_3_WEIGHT = 1.16f
    private const val WEIGHT_SUM = 3.0
    private const val BAR_ACT_2 = 1.16 / WEIGHT_SUM
    private const val BAR_ACT_3 = (1.16 + 0.68) / WEIGHT_SUM

    private fun walk1Look(s: Double) = w1.look(s, 11.0)

    private fun rideLook(s: Double) = track.look(s, 22.0)

    private fun walk3Look(s: Double) = w3.look(s, 14.0)

    fun actAt(t: Double): Int =
        when {
            t < act2At -> 1
            t < act3At -> 2
            else -> 3
        }

    fun actStartMs(act: Int): Double =
        when (act.coerceIn(1, 3)) {
            1 -> 0.0
            2 -> act2At
            else -> act3At
        }

    fun actEndMs(act: Int): Double =
        when (act.coerceIn(1, 3)) {
            1 -> act2At
            2 -> act3At
            else -> endAt
        }

    /** 0..1 progress within [act] at script clock [t]. */
    fun actProgress(t: Double, act: Int): Float {
        val clamped = t.coerceIn(0.0, endAt)
        val start = actStartMs(act)
        val end = actEndMs(act)
        return when {
            clamped <= start -> 0f
            clamped >= end -> 1f
            end <= start -> 1f
            else -> ((clamped - start) / (end - start)).toFloat().coerceIn(0f, 1f)
        }
    }

    /** Maps a horizontal 0..1 scrub position across the three-act bar to script milliseconds. */
    fun msForBarFraction(fraction: Double): Double {
        val f = clamp01(fraction)
        return when {
            f <= BAR_ACT_2 -> lerp(0.0, act2At, f / BAR_ACT_2)
            f <= BAR_ACT_3 -> lerp(act2At, act3At, (f - BAR_ACT_2) / (BAR_ACT_3 - BAR_ACT_2))
            else -> lerp(act3At, endAt, (f - BAR_ACT_3) / (1.0 - BAR_ACT_3))
        }
    }

    /** Inverse of [msForBarFraction]: 0..1 horizontal position across the three-act bar for script [t]. */
    fun barFractionForMs(t: Double): Float {
        val clamped = t.coerceIn(0.0, endAt)
        val f =
            when {
                clamped < act2At -> (clamped / act2At) * BAR_ACT_2
                clamped < act3At -> BAR_ACT_2 + ((clamped - act2At) / (act3At - act2At)) * (BAR_ACT_3 - BAR_ACT_2)
                else -> BAR_ACT_3 + ((clamped - act3At) / (endAt - act3At)) * (1.0 - BAR_ACT_3)
            }
        return f.toFloat().coerceIn(0f, 1f)
    }

    fun frame(t: Double): DemoFrame {
        if (t < act2At) {
            val s = w1.total * gentleStep(t / walk1Ms)
            return DemoFrame(1, DemoCard.Walk1, w1.at(s), walk1Look(s), Z_WALK, onTram = false, arrived = false)
        }
        if (t < act3At) {
            var u = t - act2At
            val door = track.at(s0)
            if (u < HOP) {
                val v = smoothStep(u / HOP)
                return DemoFrame(
                    2,
                    DemoCard.Waiting,
                    lerp(w1.at(w1.total), door, v),
                    lerpAngle(walk1Look(w1.total), rideLook(s0), v),
                    lerp(Z_WALK, Z_RIDE, v),
                    false,
                    false,
                )
            }
            u -= HOP
            if (u < WAIT) return DemoFrame(2, DemoCard.Waiting, door, rideLook(s0), Z_RIDE, false, false)
            u -= WAIT
            if (u < NOTICE) return DemoFrame(2, DemoCard.Riding, door, rideLook(s0), Z_RIDE, true, false)
            u -= NOTICE
            if (u < RIDE) {
                val k = u / RIDE
                val s = s0 + (s1 - s0) * smoothStep(k)
                return DemoFrame(2, DemoCard.Riding, track.at(s), rideLook(s), Z_RIDE - .55 * sin(PI * k), true, false)
            }
            return DemoFrame(2, DemoCard.There, track.at(s1), rideLook(s1), Z_RIDE, true, false)
        }
        val u = t - act3At
        if (u < HOP) {
            val v = smoothStep(u / HOP)
            return DemoFrame(
                3,
                DemoCard.Walk3,
                lerp(track.at(s1), w3.at(0.0), v),
                lerpAngle(rideLook(s1), walk3Look(0.0), v),
                Z_RIDE,
                false,
                false,
            )
        }
        val k = (u - HOP) / walk3Ms
        val s = w3.total * gentleStep(k)
        val zoom = lerp(Z_RIDE, Z_WALK, smoothStep(k * 4))
        return if (k < 1) DemoFrame(3, DemoCard.Walk3, w3.at(s), walk3Look(s), zoom, false, false)
        else DemoFrame(3, DemoCard.Done, w3.at(w3.total), walk3Look(w3.total), Z_WALK, false, true)
    }

    /** Reduced motion: the end of each act as a still picture. */
    fun still(act: Int): DemoFrame =
        when (act) {
            1 -> DemoFrame(1, DemoCard.Waiting, w1.at(w1.total), w1.bearing(w1.total - 6), Z_WALK, false, false)
            2 -> DemoFrame(2, DemoCard.There, track.at(s1), track.bearing(s1 - 20), Z_RIDE, true, false)
            else -> DemoFrame(3, DemoCard.Done, w3.at(w3.total), w3.bearing(w3.total - 10), Z_WALK - .3, false, true)
        }
}

/**
 * The demo's own clock. The journey plays at [PACE] times the pace it was made at, and [FAST] times that again while a
 * finger holds the picture. A long gap between two frames (the app in the background) does not skip ahead.
 */
internal class DemoClock(var ms: Double = 0.0) {
    var fast = false

    val rate: Double
        get() = if (fast) PACE * FAST else PACE

    fun advance(realMs: Double): Double {
        if (realMs > 0 && realMs.isFinite()) ms += realMs.coerceAtMost(100.0) * rate
        return ms
    }

    companion object {
        const val PACE = 3.0
        const val FAST = 2.0
    }
}
