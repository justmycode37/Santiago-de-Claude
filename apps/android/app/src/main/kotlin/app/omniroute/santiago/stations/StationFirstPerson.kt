package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * The clock of a play-through, as the web view times it (`buildTimeline` in apps/web/src/station3d-solid.ts): each step
 * that moves gets a duration from the router's seconds, sped up and capped so a long walk does not drag — around the
 * model about six times walking pace (1.2 … 9 s a walk, 2.5 … 5 s a stair, escalator, ramp or lift), in first person
 * 3.5 times (1.5 … 30 s, 3 … 14 s). Within a step the walker goes by 3D metres (a lift ride by its height), starting
 * and stopping gently on stairs, escalators and in lifts. Times are seconds of real time.
 */
class StationPlayClock(
    val route: StationRouter.Route,
    private val heightOf: (Double) -> Double,
    val firstPerson: Boolean,
) {
    class Piece(
        val step: Int,
        val t0: Double,
        val t1: Double,
        val idx: IntArray,
        val cum: DoubleArray,
        val conn: Boolean,
    )

    /**
     * Where the walker is: its point, the step it is in, metres along the route, and the way it faces in plan (radians
     * from east, counter-clockwise; null in a lift shaft).
     */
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
            val d =
                if (firstPerson) min(if (conn) 14.0 else 30.0, max(if (conn) 3.0 else 1.5, sec / POV_SPEED))
                else min(if (conn) 5.0 else 9.0, max(if (conn) 2.5 else 1.2, sec / PLAY_SPEED))
            val a = min(s.from, route.points.size - 1)
            val b = min(s.to, route.points.size - 1)
            val idx = IntArray(b - a + 1) { a + it }
            val cum = DoubleArray(idx.size)
            for (k in 1 until idx.size) {
                val p = route.points[idx[k - 1]]
                val q = route.points[idx[k]]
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

    /**
     * The time at which the walker is [along] metres along the route (the first such time; a lift ride is passed at its
     * start).
     */
    fun timeAtAlong(along: Double): Double {
        if (pieces.isEmpty()) return 0.0
        val end = route.dists.lastOrNull() ?: 0.0
        if (along >= end - 1e-6) return total
        val pc = pieces.firstOrNull { route.dists[it.idx.last()] > along + 1e-6 } ?: return total
        var lo = pc.t0
        var hi = pc.t1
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
        val a = route.points[pc.idx[k]]
        val q = route.points[pc.idx[kb]]
        val p = XYL(a.x + (q.x - a.x) * u, a.y + (q.y - a.y) * u, a.level + (q.level - a.level) * u)
        val da = route.dists[pc.idx[k]]
        val db = route.dists[pc.idx[kb]]
        val flat = hypot(q.x - a.x, q.y - a.y)
        return Pose(p, pc.step, da + (db - da) * u, if (flat > 0.3) atan2(q.y - a.y, q.x - a.x) else null)
    }

    companion object {
        const val PLAY_SPEED = 6.0
        const val POV_SPEED = 3.5
    }
}

/** A sign for what comes next on the way: the step it starts, how far ahead it is, its turn or change of floor. */
data class StationCue(
    val step: Int,
    val metres: Int,
    val kind: StationRouter.StepKind,
    val turn: StationRouter.Turn?,
    val dir: String?,
    val toLevel: Double,
)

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
    /** Underground enclosure fog range (metres); outdoors uses [OUTDOOR_FOG_NEAR]..[OUTDOOR_FOG_FAR]. */
    const val FOG_NEAR = 28.0
    const val FOG_FAR = 140.0
    const val OUTDOOR_FOG_NEAR = 135.0
    const val OUTDOOR_FOG_FAR = 380.0
    /** How far one tap on the step buttons moves you along the way. */
    const val STRIDE = 4.0

    /** A unit look direction in world terms (x east, y up, z south). */
    data class Look(val x: Double, val y: Double, val z: Double) {
        val yaw: Double
            get() = atan2(z, x)

        val pitch: Double
            get() = asin(y.coerceIn(-1.0, 1.0))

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
     * soon to see that far, that is where the point ahead is on another floor or hidden behind a wall); null where
     * nothing ahead lies off the vertical (a lift shaft: keep looking the way you did).
     */
    fun want(
        route: StationRouter.Route,
        heightOf: (Double) -> Double,
        eye: DoubleArray,
        along: Double,
        kind: StationRouter.StepKind?,
    ): Look? = want(route, heightOf, eye, along, kind, null)

    internal fun want(
        route: StationRouter.Route,
        heightOf: (Double) -> Double,
        eye: DoubleArray,
        along: Double,
        kind: StationRouter.StepKind?,
        way: StationFirstPersonWay?,
    ): Look? {
        val conn = kind != null && kind != StationRouter.StepKind.WALK && kind != StationRouter.StepKind.ARRIVE
        val tries = if (conn) listOf(LOOK_CONN) else listOf(LOOK_WALK, 5.0, 3.5, 2.2, 1.4)
        val eyeLevelZ = eye[1] - EYE
        var pick: XYL? = null
        for (L in tries) {
            val a = way?.pointAt(along + L) ?: route.pointAt(along + L)
            pick = a
            // on a walk, a point on another floor or behind an opaque corner wall is round a bend we cannot see past:
            // look less far
            val sameFloor = conn || abs(heightOf(a.level) - eyeLevelZ) < 0.6
            val clearSight =
                conn || way == null || !way.arch.wallBetween(eye[0], -eye[2], a.x, a.y, a.level, whole = true)
            if (sameFloor && clearSight) break
        }
        val a = pick ?: return null
        val wx = a.x - eye[0]
        val wz = -a.y - eye[2]
        val wy = heightOf(a.level) + EYE - eye[1]
        val h = hypot(wx, wz)
        if (h <= 0.5) return null
        val pitch = atan2(wy, h).coerceIn(-MAX_PITCH, MAX_PITCH)
        return Look.of(atan2(wz, wx), pitch)
    }

    /**
     * Turns [from] towards [to] by yaw and pitch (never a blend of the vectors, which would not turn round when the way
     * doubles back).
     */
    fun turnTowards(from: Look, to: Look, dt: Double): Look {
        val k = 1 - exp(-dt * 3.5)
        return Look.of(from.yaw + wrap(to.yaw - from.yaw) * k, from.pitch + (to.pitch - from.pitch) * k)
    }

    /** Along the way from point k0: to the first point ahead more than 1 m off in plan; null if none. */
    fun aimAlong(route: StationRouter.Route, k0: Int): Look? = aimAlong(route, k0, null)

    internal fun aimAlong(route: StationRouter.Route, k0: Int, way: StationFirstPersonWay?): Look? {
        if (route.points.isEmpty()) return null
        val idx = k0.coerceIn(0, route.points.size - 1)
        if (way != null && idx < route.dists.size) {
            val d0 = route.dists[idx]
            val p = way.pointAt(d0)
            val end = route.dists.lastOrNull() ?: d0
            var d = d0 + 1.0
            while (d <= end + 0.5) {
                val q = way.pointAt(min(end, d))
                if (hypot(q.x - p.x, q.y - p.y) > 1.0) return Look.plan(atan2(q.y - p.y, q.x - p.x))
                if (d >= end) break
                d += 1.0
            }
        }
        val p = route.points[idx]
        for (k in idx + 1 until route.points.size) {
            val q = route.points[k]
            if (hypot(q.x - p.x, q.y - p.y) > 1) return Look.plan(atan2(q.y - p.y, q.x - p.x))
        }
        return null
    }

    /**
     * Route distance (`along`, metres) where [StationViewState.povJump] places the eye for step [stepIndex]. Keeps the
     * step's exact start unless a walk step begins inside a recessed connector pocket or tight wall corner that
     * obscures the upcoming turn, in which case it steps up to 3.4 m past the doorway jamb onto the open floor.
     */
    internal fun jumpAlong(route: StationRouter.Route, stepIndex: Int, way: StationFirstPersonWay? = null): Double {
        if (route.steps.isEmpty() || route.dists.isEmpty()) return 0.0
        val idx = stepIndex.coerceIn(0, route.steps.size - 1)
        val st = route.steps[idx]
        val d0 = route.dists[min(st.from, route.dists.size - 1)]
        if (way == null || idx <= 0 || st.kind != StationRouter.StepKind.WALK) return d0
        val d1 = route.dists[min(st.to, route.dists.size - 1)]
        val span = d1 - d0
        if (span < 7.0) return d0
        val A = way.arch
        val lv = A.snap(st.level)
        val hasFloors = A.slabs[lv]?.isNotEmpty() == true
        fun sightObstructed(d: Double, checkMargin: Boolean): Boolean {
            val p = way.pointAt(d)
            if (hasFloors && !A.walkable(lv, p.x, p.y)) return true
            for (aheadM in doubleArrayOf(min(8.0, span * 0.5), min(12.5, span * 0.75))) {
                val q = way.pointAt(min(d1, d + aheadM))
                if (abs(A.snap(q.level) - lv) > 0.5) continue
                if (A.wallBetween(p.x, p.y, q.x, q.y, lv, whole = true)) return true
                if (checkMargin && A.wallNearSightline(p.x, p.y, q.x, q.y, lv, 0.85)) return true
            }
            return false
        }
        if (!sightObstructed(d0, checkMargin = true)) return d0
        val maxAdvance = min(3.4, span * 0.25)
        var s = 0.4
        while (s <= maxAdvance + 1e-6) {
            val cand = min(d1, d0 + min(s, maxAdvance))
            if (!sightObstructed(cand, checkMargin = true)) return cand
            s += 0.4
        }
        s = 0.4
        while (s <= maxAdvance + 1e-6) {
            val cand = min(d1, d0 + min(s, maxAdvance))
            if (!sightObstructed(cand, checkMargin = false)) return cand
            s += 0.4
        }
        return d0
    }

    /** The camera at [eye] looking along [look]: an orbit 0.6 m round a point just in front of the eye. */
    fun camera(eye: DoubleArray, look: Look, fovDeg: Double): StationCamera {
        val d = 0.6
        // StationCamera: eye = target + d·(cos p·sin yaw, sin p, cos p·cos yaw), so that vector is −look
        val yaw = atan2(-look.x, -look.z)
        val pitch = asin((-look.y).coerceIn(-1.0, 1.0))
        return StationCamera(
            eye[0] + look.x * d,
            eye[1] + look.y * d,
            eye[2] + look.z * d,
            d,
            yaw,
            pitch,
            fovDeg,
            firstPerson = true,
        )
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

    /**
     * The step under way at [along] metres: the last that starts at or before it (the arrival only at the very end).
     */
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

/**
 * First-person smoothed, corridor-centered, wall-cleared walk path, mirroring `buildSmooth`, `centre`, and
 * `clearOfWalls` in `apps/web/src/station3d-solid.ts` while keeping true obstacles and `along` distances intact:
 * - samples walks every 0.5 m and smooths sharp OSM vertices/zig-zags over ±2.5 m within each floor's walk;
 * - moves wall-hugging paths into the open middle of passages (up to [OPEN_M] off bounding walls/pillars/rooms);
 * - keeps at least [CLEAR_M] off obstacles without cutting across any wall that the raw route went around;
 * - leaves stairs, escalators, ramps, and lift shafts locked to their exact 3D connector geometry.
 */
internal class StationFirstPersonWay
private constructor(
    val arch: StationArch,
    val route: StationRouter.Route,
    private val along: DoubleArray,
    private val x: DoubleArray,
    private val y: DoubleArray,
    private val l: DoubleArray,
    private val walk: BooleanArray,
) {
    /**
     * Smoothed position at [dist] metres along the route (exact connector geometry on stairs, escalators, ramps, and
     * lifts).
     */
    fun pointAt(dist: Double): XYL {
        val stIdx = StationFirstPerson.stepAt(route, dist)
        val kind = route.steps.getOrNull(stIdx)?.kind
        if (kind != null && kind != StationRouter.StepKind.WALK && kind != StationRouter.StepKind.ARRIVE) {
            return route.pointAt(dist)
        }
        return sampleAt(dist)
    }

    /** Smoothed polyline for a walk step `[fromIdx..toIdx]`, meeting both step endpoints seamlessly. */
    fun walkPoints(fromIdx: Int, toIdx: Int): List<XYL> {
        val pts = route.points
        if (pts.isEmpty()) return emptyList()
        val a = fromIdx.coerceIn(0, pts.size - 1)
        val b = toIdx.coerceIn(a, pts.size - 1)
        val d0 = route.dists.getOrElse(a) { 0.0 }
        val d1 = route.dists.getOrElse(b) { d0 }
        if (d1 - d0 < 0.5) return pts.subList(a, b + 1)
        val out = ArrayList<XYL>()
        out.add(sampleAt(d0))
        for (k in along.indices) {
            if (along[k] > d0 + 1e-3 && along[k] < d1 - 1e-3) {
                out.add(XYL(x[k], y[k], l[k]))
            }
        }
        out.add(sampleAt(d1))
        return out
    }

    private fun sampleAt(dist: Double): XYL {
        val n = along.size
        if (n == 0) return route.pointAt(dist)
        if (dist <= along[0]) return XYL(x[0], y[0], l[0])
        if (dist >= along[n - 1]) return XYL(x[n - 1], y[n - 1], l[n - 1])
        var lo = 0
        var hi = n - 1
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (along[mid] <= dist) lo = mid else hi = mid
        }
        val span = max(1e-6, along[hi] - along[lo])
        val f = ((dist - along[lo]) / span).coerceIn(0.0, 1.0)
        return XYL(x[lo] + (x[hi] - x[lo]) * f, y[lo] + (y[hi] - y[lo]) * f, l[lo] + (l[hi] - l[lo]) * f)
    }

    companion object {
        const val SMOOTH_M = 0.5
        const val SMOOTH_W = 2.5
        const val OPEN_M = 2.8
        const val TAPER_M = 4.0
        const val SHIFT_W = 6.0
        const val SHIFT_MAX = 4.0
        const val CLEAR_M = 0.65

        fun build(arch: StationArch, route: StationRouter.Route): StationFirstPersonWay? {
            if (route.same || route.points.size < 2 || route.dists.size < route.points.size) return null
            val alongList = ArrayList<Double>()
            val rawXList = ArrayList<Double>()
            val rawYList = ArrayList<Double>()
            val lList = ArrayList<Double>()
            val walkList = ArrayList<Boolean>()

            for (s in route.steps) {
                val isWalk = s.kind == StationRouter.StepKind.WALK || s.kind == StationRouter.StepKind.ARRIVE
                val endK = min(s.to, route.points.size - 1)
                for (k in max(0, s.from) until endK) {
                    val p0 = route.points[k]
                    val p1 = route.points[k + 1]
                    val a0 = route.dists[k]
                    val a1 = route.dists[k + 1]
                    if (a1 - a0 < 1e-3) continue
                    val n = max(1, ceil((a1 - a0) / SMOOTH_M).toInt())
                    val startJ =
                        if (
                            alongList.isNotEmpty() &&
                                abs(alongList.last() - a0) < 1e-6 &&
                                abs(lList.last() - p0.level) < 1e-6
                        )
                            1
                        else 0
                    for (j in startJ..n) {
                        val f = j.toDouble() / n
                        alongList.add(a0 + (a1 - a0) * f)
                        rawXList.add(p0.x + (p1.x - p0.x) * f)
                        rawYList.add(p0.y + (p1.y - p0.y) * f)
                        lList.add(p0.level + (p1.level - p0.level) * f)
                        walkList.add(isWalk)
                    }
                }
            }

            val N = alongList.size
            if (N < 2) return null
            val alongArr = alongList.toDoubleArray()
            val rawX = rawXList.toDoubleArray()
            val rawY = rawYList.toDoubleArray()
            val lArr = lList.toDoubleArray()
            val walkArr = BooleanArray(N) { walkList[it] }
            val lvSnap = DoubleArray(N) { arch.snap(lArr[it]) }

            fun sameWalkFloor(i: Int, j: Int) = walkArr[i] && walkArr[j] && lvSnap[i] == lvSnap[j]

            val x = rawX.copyOf()
            val y = rawY.copyOf()
            for (i in 0 until N) {
                if (!walkArr[i]) continue
                var w = if (i == 0 || i == N - 1) 0.0 else SMOOTH_W
                var j = i - 1
                while (j >= 0 && alongArr[i] - alongArr[j] <= w) {
                    if (!sameWalkFloor(i, j)) {
                        w = min(w, alongArr[i] - alongArr[j + 1])
                        break
                    }
                    j--
                }
                j = i + 1
                while (j < N && alongArr[j] - alongArr[i] <= w) {
                    if (!sameWalkFloor(i, j)) {
                        w = min(w, alongArr[j - 1] - alongArr[i])
                        break
                    }
                    j++
                }
                var sx = 0.0
                var sy = 0.0
                var cnt = 0
                j = i
                while (j >= 0 && alongArr[i] - alongArr[j] <= w + 1e-6) {
                    sx += rawX[j]
                    sy += rawY[j]
                    cnt++
                    j--
                }
                j = i + 1
                while (j < N && alongArr[j] - alongArr[i] <= w + 1e-6) {
                    sx += rawX[j]
                    sy += rawY[j]
                    cnt++
                    j++
                }
                if (cnt > 0) {
                    x[i] = sx / cnt
                    y[i] = sy / cnt
                }
            }

            centre(arch, alongArr, rawX, rawY, lArr, lvSnap, walkArr, x, y)
            for (i in 1 until N - 1) {
                if (walkArr[i]) {
                    val cleared = clearOfWalls(arch, x[i], y[i], lvSnap[i], CLEAR_M)
                    x[i] = cleared.x
                    y[i] = cleared.y
                }
            }

            for (pass in 0 until 3) {
                var fixed = 0
                for (i in 0 until N - 1) {
                    if (!sameWalkFloor(i, i + 1)) continue
                    val lv = lvSnap[i]
                    val bounds = arch.openBoundsOn(lv)
                    fun hit(ax: Double, ay: Double, bx: Double, by: Double) =
                        arch.wallBetween(ax, ay, bx, by, lv, whole = true, includeKeepOff = true) ||
                            crossesGrid(bounds, ax, ay, bx, by)
                    if (!hit(x[i], y[i], x[i + 1], y[i + 1])) continue
                    if (hit(rawX[i], rawY[i], rawX[i + 1], rawY[i + 1])) continue
                    for (j in max(0, i - 4)..min(N - 1, i + 5)) {
                        if (walkArr[j]) {
                            x[j] = rawX[j]
                            y[j] = rawY[j]
                            fixed++
                        }
                    }
                }
                if (fixed == 0) break
            }

            return StationFirstPersonWay(arch, route, alongArr, x, y, lArr, walkArr)
        }

        private fun centre(
            arch: StationArch,
            along: DoubleArray,
            rawX: DoubleArray,
            rawY: DoubleArray,
            lArr: DoubleArray,
            lvSnap: DoubleArray,
            walk: BooleanArray,
            x: DoubleArray,
            y: DoubleArray,
        ) {
            val N = along.size
            fun same(i: Int, j: Int) = walk[i] && walk[j] && lvSnap[i] == lvSnap[j]
            val runA = DoubleArray(N)
            val runB = DoubleArray(N)
            for (i in 0 until N) runA[i] = if (i > 0 && same(i - 1, i)) runA[i - 1] else along[i]
            for (i in N - 1 downTo 0) runB[i] = if (i + 1 < N && same(i, i + 1)) runB[i + 1] else along[i]

            val doors = ArrayList<Double>()
            for (i in 0 until N - 1) {
                if (!same(i, i + 1)) continue
                val lv = lvSnap[i]
                if (arch.slabs[lv].isNullOrEmpty()) continue
                val W = arch.openBoundsOn(lv)
                val ax = rawX[i]
                val ay = rawY[i]
                val bx = rawX[i + 1]
                val by = rawY[i + 1]
                val segL = hypot(bx - ax, by - ay)
                if (segL < 1e-6) continue
                W.inBox(min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)) { k ->
                    val sx = W.ax(k)
                    val sy = W.ay(k)
                    val tx = W.bx(k)
                    val ty = W.by(k)
                    val sl = hypot(tx - sx, ty - sy).takeIf { it > 1e-6 } ?: 1.0
                    val sinA = abs((bx - ax) * (ty - sy) - (by - ay) * (tx - sx)) / (segL * sl)
                    if (sinA > 0.5 && segmentsCross(ax, ay, bx, by, sx, sy, tx, ty)) doors.add(along[i])
                    false
                }
            }

            fun taper(i: Int): Double {
                var near = min(along[i] - runA[i], runB[i] - along[i])
                for (d in doors) near = min(near, abs(along[i] - d))
                return (near / TAPER_M).coerceIn(0.0, 1.0)
            }

            val shift = DoubleArray(N)
            val nx = DoubleArray(N)
            val ny = DoubleArray(N)
            for (i in 0 until N) {
                if (!walk[i] || abs(lArr[i] - lvSnap[i]) > 0.05) continue
                val lv = lvSnap[i]
                if (arch.slabs[lv].isNullOrEmpty()) continue
                val a = max(0, i - 3)
                val b = min(N - 1, i + 3)
                var tx = x[b] - x[a]
                var ty = y[b] - y[a]
                val tl = hypot(tx, ty)
                if (tl < 0.5) continue
                tx /= tl
                ty /= tl
                nx[i] = -ty
                ny[i] = tx
                val W = arch.openBoundsOn(lv)
                val here = arch.walkable(lv, x[i], y[i])
                val room0 = nearDist(W, x[i], y[i], OPEN_M)
                if (room0 >= OPEN_M && here) continue
                var best = if (here) room0 else -1.0
                var bo = 0.0
                var o = -SHIFT_MAX
                while (o <= SHIFT_MAX + 1e-6) {
                    if (abs(o) >= 1e-6) {
                        val px = x[i] + nx[i] * o
                        val py = y[i] + ny[i] * o
                        if (arch.walkable(lv, px, py) && !(here && crossesGrid(W, x[i], y[i], px, py))) {
                            val room = nearDist(W, px, py, OPEN_M) - 0.04 * abs(o)
                            if (room > best + 0.05) {
                                best = room
                                bo = o
                            }
                        }
                    }
                    o += 0.25
                }
                shift[i] = bo
            }

            for (i in 0 until N) {
                if (nx[i] == 0.0 && ny[i] == 0.0) continue
                var sum = 0.0
                var cnt = 0
                var j = i
                while (j >= 0 && along[i] - along[j] <= SHIFT_W) {
                    if (nx[j] != 0.0 || ny[j] != 0.0) {
                        sum += shift[j]
                        cnt++
                    }
                    j--
                }
                j = i + 1
                while (j < N && along[j] - along[i] <= SHIFT_W) {
                    if (nx[j] != 0.0 || ny[j] != 0.0) {
                        sum += shift[j]
                        cnt++
                    }
                    j++
                }
                val k = (if (cnt > 0) sum / cnt else 0.0) * taper(i)
                x[i] += nx[i] * k
                y[i] += ny[i] * k
            }
        }

        private fun clearOfWalls(arch: StationArch, x0: Double, y0: Double, level: Double, d: Double): XY {
            var x = x0
            var y = y0
            val W = arch.povObstaclesOn(level)
            val inside = arch.roomAt(x, y, level)
            if (inside >= 0) {
                val r = arch.solid.rooms[inside].ring
                var best = Double.POSITIVE_INFINITY
                var bx = x
                var by = y
                for (k in r.indices) {
                    val a = r[k]
                    val c = r[(k + 1) % r.size]
                    val t = segT(x, y, a.x, a.y, c.x, c.y)
                    val qx = a.x + (c.x - a.x) * t
                    val qy = a.y + (c.y - a.y) * t
                    val q = hypot(qx - x, qy - y)
                    if (q < best) {
                        best = q
                        bx = qx
                        by = qy
                    }
                }
                val L = max(best, 1e-4)
                x = bx + (bx - x) / L * d
                y = by + (by - y) / L * d
            }
            val hasSlabs = arch.slabs[level]?.isNotEmpty() == true
            repeat(2) {
                var px = 0.0
                var py = 0.0
                var best = 0.0
                W.near(x, y, d) { i ->
                    val ax = W.ax(i)
                    val ay = W.ay(i)
                    val bx = W.bx(i)
                    val by = W.by(i)
                    val dx = bx - ax
                    val dy = by - ay
                    val dl = hypot(dx, dy)
                    if (dl >= 1e-6) {
                        val t = segT(x, y, ax, ay, bx, by)
                        var qx = x - ax - dx * t
                        var qy = y - ay - dy * t
                        var q = hypot(qx, qy)
                        if (q < 1e-4) {
                            qx = -dy / dl
                            qy = dx / dl
                            q = 0.0
                        } else {
                            qx /= q
                            qy /= q
                        }
                        if (q < d && d - q > best) {
                            best = d - q
                            px = qx * best
                            py = qy * best
                        }
                    }
                    false
                }
                if (px == 0.0 && py == 0.0) return XY(x, y)
                if (!hasSlabs || arch.walkable(level, x + px, y + py)) {
                    x += px
                    y += py
                }
            }
            return XY(x, y)
        }

        private fun crossesGrid(W: SegGrid, ax: Double, ay: Double, bx: Double, by: Double): Boolean =
            W.inBox(min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)) { i ->
                segmentsCross(ax, ay, bx, by, W.ax(i), W.ay(i), W.bx(i), W.by(i))
            }

        private fun nearDist(W: SegGrid, x: Double, y: Double, r: Double): Double {
            var best = r
            W.near(x, y, r) { i ->
                best = min(best, W.dist(i, x, y))
                false
            }
            return best
        }
    }
}
