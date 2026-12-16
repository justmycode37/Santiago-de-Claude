package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * The clock of a play-through, as the web view times it (`buildTimeline` in src/station3d-solid.ts): each step that
 * moves gets a duration from the router's seconds, sped up and capped so a long walk does not drag — around the model
 * about six times walking pace (1.2 … 9 s a walk, 2.5 … 5 s a stair, escalator, ramp or lift), in first person 3.5 times
 * (1.5 … 30 s, 3 … 14 s). Within a step the walker goes by 3D metres (a lift ride by its height), starting and stopping
 * gently on stairs, escalators and in lifts. Times are seconds of real time.
 */
class StationPlayClock(val route: StationRouter.Route, private val heightOf: (Double) -> Double, val firstPerson: Boolean) {
    class Piece(val step: Int, val t0: Double, val t1: Double, val idx: IntArray, val cum: DoubleArray, val conn: Boolean)

    /** Where the walker is: its point, the step it is in, metres along the route, and the way it faces in plan (radians from east, counter-clockwise; null in a lift shaft). */
    data class Pose(val point: XYL, val step: Int, val along: Double, val dir: Double?)

    val pieces: List<Piece>
    val total: Double

    init {
        val out = ArrayList<Piece>()
        var t = 0.0
        route.steps.forEachIndexed { i, s ->
            if (s.kind == StationRouter.StepKind.ARRIVE || s.to <= s.from) return@forEachIndexed
            val conn = s.kind != StationRouter.StepKind.WALK
            val sec = max(0, s.seconds).toDouble()
            val d = if (firstPerson) min(if (conn) 14.0 else 30.0, max(if (conn) 3.0 else 1.5, sec / POV_SPEED))
            else min(if (conn) 5.0 else 9.0, max(if (conn) 2.5 else 1.2, sec / PLAY_SPEED))
            val a = min(s.from, route.points.size - 1); val b = min(s.to, route.points.size - 1)
            val idx = IntArray(b - a + 1) { a + it }
            val cum = DoubleArray(idx.size)
            for (k in 1 until idx.size) {
                val p = route.points[idx[k - 1]]; val q = route.points[idx[k]]
                val dz = heightOf(q.level) - heightOf(p.level)
                cum[k] = cum[k - 1] + sqrt((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y) + dz * dz)
            }
            out.add(Piece(i, t, t + d, idx, cum, conn))
            t += d
        }
        pieces = out
        total = t
    }

    /** When step i starts; a step that does not move (the arrival) starts at the end. */
    fun timeOfStep(i: Int): Double = pieces.firstOrNull { it.step >= i }?.t0 ?: total

    fun pieceAt(t: Double): Piece? = pieces.firstOrNull { t < it.t1 } ?: pieces.lastOrNull()

    fun stepAt(t: Double): Int = pieceAt(t)?.step ?: 0

    /** The time at which the walker is [along] metres along the route (the first such time; a lift ride is passed at its start). */
    fun timeAtAlong(along: Double): Double {
        if (pieces.isEmpty()) return 0.0
        val end = route.dists.lastOrNull() ?: 0.0
        if (along >= end - 1e-6) return total
        val pc = pieces.firstOrNull { route.dists[it.idx.last()] > along + 1e-6 } ?: return total
        var lo = pc.t0; var hi = pc.t1
        if (poseAt(lo).along >= along) return lo
        repeat(40) {
            val mid = (lo + hi) / 2
            if (poseAt(mid).along < along) lo = mid else hi = mid
        }
        return hi
    }

    fun poseAt(t: Double): Pose {
        val pc = pieceAt(t)
        if (pc == null) {
            val p = route.points.lastOrNull() ?: XYL(0.0, 0.0, 0.0)
            return Pose(p, max(0, route.steps.size - 1), route.dists.lastOrNull() ?: 0.0, null)
        }
        var f = ((t - pc.t0) / max(1e-6, pc.t1 - pc.t0)).coerceIn(0.0, 1.0)
        if (pc.conn) f = f * f * (3 - 2 * f)
        val L = pc.cum.last() * f
        var k = 0
        while (k + 2 < pc.cum.size && pc.cum[k + 1] < L) k++
        val kb = min(k + 1, pc.idx.size - 1)
        val seg = pc.cum[kb] - pc.cum[k]
        val u = if (seg > 0) ((L - pc.cum[k]) / seg).coerceIn(0.0, 1.0) else 1.0
        val a = route.points[pc.idx[k]]; val q = route.points[pc.idx[kb]]
        val p = XYL(a.x + (q.x - a.x) * u, a.y + (q.y - a.y) * u, a.level + (q.level - a.level) * u)
        val da = route.dists[pc.idx[k]]; val db = route.dists[pc.idx[kb]]
        val flat = hypot(q.x - a.x, q.y - a.y)
        return Pose(p, pc.step, da + (db - da) * u, if (flat > 0.3) atan2(q.y - a.y, q.x - a.x) else null)
    }

    companion object {
        const val PLAY_SPEED = 6.0
        const val POV_SPEED = 3.5
    }
}

/** A sign for what comes next on the way: the step it starts, how far ahead it is, its turn or change of floor. */
data class StationCue(val step: Int, val metres: Int, val kind: StationRouter.StepKind, val turn: StationRouter.Turn?, val dir: String?, val toLevel: Double)

/**
 * First person: the walk at eye height (1.65 m) and true heights, looking where the way goes 7 m ahead (2.5 m on
 * stairs, escalators and ramps, so the view looks down an escalator), pitched at most 20° (the web view's values).
 * Positions here are model metres (x east, y north) with heights from the model's levels; world coordinates for the
 * camera are (x, height, −y).
 */
object StationFirstPerson {
    const val EYE = 1.65
    val MAX_PITCH: Double = atan(tan(20 * PI / 180))
    const val LOOK_WALK = 7.0
    const val LOOK_CONN = 2.5
    /** Fog starts and ends (metres), as in the web view. */
    const val FOG_NEAR = 16.0
    const val FOG_FAR = 110.0
    /** How far one tap on the step buttons moves you along the way. */
    const val STRIDE = 4.0

    /** A unit look direction in world terms (x east, y up, z south). */
    data class Look(val x: Double, val y: Double, val z: Double) {
        val yaw: Double get() = atan2(z, x)
        val pitch: Double get() = asin(y.coerceIn(-1.0, 1.0))

        companion object {
            fun of(yaw: Double, pitch: Double) = Look(cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw))
            /** Along a plan direction (radians from east, counter-clockwise, as [StationPlayClock.Pose.dir]). */
            fun plan(dir: Double) = Look(cos(dir), 0.0, -sin(dir))
        }
    }

    /** The eye in world metres over a point of the way. */
    fun eye(p: XYL, heightOf: (Double) -> Double): DoubleArray = doubleArrayOf(p.x, heightOf(p.level) + EYE, -p.y)

    /**
     * Where to look from [eye] at [along] metres on the route: the point L ahead (fewer metres where the way turns too
     * soon to see that far, that is where the point ahead is on another floor); null where nothing ahead lies off the
     * vertical (a lift shaft: keep looking the way you did).
     */
    fun want(route: StationRouter.Route, heightOf: (Double) -> Double, eye: DoubleArray, along: Double, kind: StationRouter.StepKind?): Look? {
        val conn = kind != null && kind != StationRouter.StepKind.WALK && kind != StationRouter.StepKind.ARRIVE
        val tries = if (conn) listOf(LOOK_CONN) else listOf(LOOK_WALK, 5.0, 3.5, 2.2)
        val eyeLevelZ = eye[1] - EYE
        var pick: XYL? = null
        for (L in tries) {
            val a = route.pointAt(along + L)
            pick = a
            // on a walk, a point on another floor is round a bend we cannot see past: look less far
            if (conn || abs(heightOf(a.level) - eyeLevelZ) < 0.6) break
        }
        val a = pick ?: return null
        val wx = a.x - eye[0]; val wz = -a.y - eye[2]; val wy = heightOf(a.level) + EYE - eye[1]
        val h = hypot(wx, wz)
        if (h <= 0.5) return null
        val pitch = atan2(wy, h).coerceIn(-MAX_PITCH, MAX_PITCH)
        return Look.of(atan2(wz, wx), pitch)
    }

    /** Turns [from] towards [to] by yaw and pitch (never a blend of the vectors, which would not turn round when the way doubles back). */
    fun turnTowards(from: Look, to: Look, dt: Double): Look {
        val k = 1 - exp(-dt * 3.5)
        return Look.of(from.yaw + wrap(to.yaw - from.yaw) * k, from.pitch + (to.pitch - from.pitch) * k)
    }

    /** Along the way from point k0: to the first point ahead more than 1 m off in plan; null if none. */
    fun aimAlong(route: StationRouter.Route, k0: Int): Look? {
        if (route.points.isEmpty()) return null
        val p = route.points[k0.coerceIn(0, route.points.size - 1)]
        for (k in k0 + 1 until route.points.size) {
            val q = route.points[k]
            if (hypot(q.x - p.x, q.y - p.y) > 1) return Look.plan(atan2(q.y - p.y, q.x - p.x))
        }
        return null
    }

    /** The camera at [eye] looking along [look]: an orbit 0.6 m round a point just in front of the eye. */
    fun camera(eye: DoubleArray, look: Look, fovDeg: Double): StationCamera {
        val d = 0.6
        // StationCamera: eye = target + d·(cos p·sin yaw, sin p, cos p·cos yaw), so that vector is −look
        val yaw = atan2(-look.x, -look.z)
        val pitch = asin((-look.y).coerceIn(-1.0, 1.0))
        return StationCamera(eye[0] + look.x * d, eye[1] + look.y * d, eye[2] + look.z * d, d, yaw, pitch, fovDeg, firstPerson = true)
    }

    /** What a first-person camera looks along. */
    fun lookOf(c: StationCamera): Look {
        val cp = cos(c.pitch)
        return Look(-cp * sin(c.yaw), -sin(c.pitch), -cp * cos(c.yaw))
    }

    /** A vertical field of view that keeps about 60° across on a tall screen and 38° up and down on a wide one. */
    fun fovFor(aspect: Double): Double {
        if (aspect <= 0) return 60.0
        val wide = Math.toDegrees(2 * atan(tan(Math.toRadians(30.0)) / aspect))
        return wide.coerceIn(38.0, 75.0)
    }

    /**
     * The next sign on the way from [along]: the first later step that turns (not straight on), or changes floor; its
     * distance from where you are, in whole metres. Null after the last one.
     */
    fun cueAhead(route: StationRouter.Route, along: Double): StationCue? {
        for ((i, s) in route.steps.withIndex()) {
            val start = route.distanceOfStep(i)
            if (start < along - 0.5) continue
            val changes = s.kind != StationRouter.StepKind.WALK && s.kind != StationRouter.StepKind.ARRIVE
            val turns = s.kind == StationRouter.StepKind.WALK && s.turn != null && s.turn != StationRouter.Turn.STRAIGHT
            if (changes || turns || s.kind == StationRouter.StepKind.ARRIVE) {
                if (i == 0 && !changes) continue
                return StationCue(i, max(0, Math.round(start - along).toInt()), s.kind, s.turn, s.dir, s.toLevel)
            }
        }
        return null
    }

    /** The step under way at [along] metres: the last that starts at or before it (the arrival only at the very end). */
    fun stepAt(r: StationRouter.Route, along: Double): Int {
        var s = 0
        val end = r.dists.lastOrNull() ?: 0.0
        for (i in r.steps.indices) {
            if (r.steps[i].kind == StationRouter.StepKind.ARRIVE && along < end - 0.01) continue
            if (r.distanceOfStep(i) <= along + 1e-6) s = i
        }
        return s
    }

    /** The signed turn at a corner of the way, degrees (positive: left), from the plan headings before and after. */
    fun turnDegrees(before: Double, after: Double): Double = Math.toDegrees(wrap(after - before))

    fun wrap(a: Double): Double {
        var d = a
        while (d > PI) d -= 2 * PI
        while (d <= -PI) d += 2 * PI
        return d
    }
}
