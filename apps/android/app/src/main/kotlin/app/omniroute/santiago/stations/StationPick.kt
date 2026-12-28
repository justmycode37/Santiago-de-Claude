package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * Tapping the 3D view: the ray from the camera through the tapped pixel, and the platform it meets first — a platform
 * outline of the model (its refs) whose floor the ray crosses inside the outline (not in a hole), on a floor that is
 * not lifted away. A platform label within reach of the tap wins (it stands over its platform).
 */
object StationPick {
    data class Ray(val ox: Double, val oy: Double, val oz: Double, val dx: Double, val dy: Double, val dz: Double)

    /**
     * A platform that can be chosen: its refs ("7", "8"; one tile per ref), its level and where it was hit (model
     * metres).
     */
    data class Hit(val refs: List<String>, val level: Double, val x: Double, val y: Double, val distance: Double)

    /** The ray through pixel (px, py) (y down) of a view w × h. */
    fun ray(c: StationCamera, px: Float, py: Float, w: Float, h: Float): Ray {
        val e = c.eye()
        var fx = c.targetX - e[0]
        var fy = c.targetY - e[1]
        var fz = c.targetZ - e[2]
        val fl = sqrt(fx * fx + fy * fy + fz * fz).takeIf { it > 1e-9 } ?: 1.0
        fx /= fl
        fy /= fl
        fz /= fl
        // right = f × up(0,1,0) = (−fz, 0, fx); up' = right × f
        var rx = -fz
        var rz = fx
        val rl = hypot(rx, rz)
        if (rl < 1e-9) {
            rx = cos(c.yaw)
            rz = -sin(c.yaw)
        } else {
            rx /= rl
            rz /= rl
        }
        val ux = -rz * fy
        val uy = rz * fx - rx * fz
        val uz = rx * fy
        val t = tan(Math.toRadians(c.fovDeg) / 2)
        val aspect = w / maxOf(1f, h)
        val nx = (2.0 * px / maxOf(1f, w) - 1) * t * aspect
        val ny = (1 - 2.0 * py / maxOf(1f, h)) * t
        var dx = fx + rx * nx + ux * ny
        var dy = fy + uy * ny
        var dz = fz + rz * nx + uz * ny
        val dl = sqrt(dx * dx + dy * dy + dz * dz)
        dx /= dl
        dy /= dl
        dz /= dl
        return Ray(e[0], e[1], e[2], dx, dy, dz)
    }

    /**
     * The nearest platform outline the ray meets. [stretch]: the view's upward stretch; [focusHi]: floors above are
     * lifted away and cannot be hit.
     */
    fun platform(model: Station3D.Model, ray: Ray, stretch: Double, focusHi: Double = 1e9): Hit? {
        var best: Hit? = null
        for (a in model.areas) {
            if (a.kind != Station3D.AreaKind.PLATFORM || a.ring.size < 3) continue
            if (a.level > focusHi + 0.01) continue
            val refs = a.refs.filter { it.isNotBlank() }
            if (refs.isEmpty()) continue
            val h = model.z(a.level) * stretch
            if (abs(ray.dy) < 1e-9) continue
            val t = (h - ray.oy) / ray.dy
            if (t <= 0) continue
            val x = ray.ox + ray.dx * t
            val y = -(ray.oz + ray.dz * t)
            if (!inside(a.ring, x, y) || a.holes.any { inside(it, x, y) }) continue
            if (best == null || t < best.distance) best = Hit(refs, a.level, x, y, t)
        }
        return best
    }

    /**
     * The nearest walkable surface the ray meets (a platform, floor, plaza or room of the model), for "I am here": its
     * refs when it is a platform, its level and where it was hit.
     */
    fun surface(model: Station3D.Model, ray: Ray, stretch: Double, focusHi: Double = 1e9): Hit? {
        var best: Hit? = null
        for (a in model.areas) {
            if (a.kind == Station3D.AreaKind.OTHER || a.ring.size < 3) continue
            if (a.level > focusHi + 0.01) continue
            if (abs(ray.dy) < 1e-9) continue
            val t = (model.z(a.level) * stretch - ray.oy) / ray.dy
            if (t <= 0) continue
            val x = ray.ox + ray.dx * t
            val y = -(ray.oz + ray.dz * t)
            if (!inside(a.ring, x, y) || a.holes.any { inside(it, x, y) }) continue
            val refs = if (a.kind == Station3D.AreaKind.PLATFORM) a.refs.filter { it.isNotBlank() } else emptyList()
            if (best == null || t < best.distance) best = Hit(refs, a.level, x, y, t)
        }
        return best
    }

    /** Even-odd point in polygon. */
    fun inside(ring: List<XY>, x: Double, y: Double): Boolean {
        var c = false
        var j = ring.size - 1
        for (i in ring.indices) {
            val a = ring[i]
            val b = ring[j]
            if ((a.y > y) != (b.y > y) && x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x) c = !c
            j = i
        }
        return c
    }

    /** The train platforms of the model a choice can be made of, matching the hit's refs against the stops' refs. */
    fun choosable(model: Station3D.Model, hit: Hit): List<String> {
        val known = model.platformRefs.toSet()
        val keys = model.platformRefs.associateBy { StationRouter.platformKey(it) }
        return hit.refs.mapNotNull { r -> if (r in known) r else keys[StationRouter.platformKey(r)] }.distinct()
    }
}

/**
 * Where you are, on the way: a position fix (from the caller: the phone's location, an indoor position) sets the step
 * at hand when it is on the way — within 25 m of it, accuracy 40 m or better — after two fixes on a new step or 3 m
 * into it, never within 20 s of you stepping through the way yourself (the web view's rules, `setUser`). It never moves
 * the camera.
 */
class StationHereTracker {
    private var pendingStep = -1
    private var pendingCount = 0
    private var manualAt = Long.MIN_VALUE / 2

    /** You chose a step yourself at [nowMs]. */
    fun manual(nowMs: Long) {
        manualAt = nowMs
        pendingStep = -1
        pendingCount = 0
    }

    /**
     * Metres along the route of the nearest point to (x, y) on the same floor (±0.5 level), and its distance; null if
     * none.
     */
    fun snap(route: StationRouter.Route, x: Double, y: Double, level: Double?): Pair<Double, Double>? {
        var bestAlong = 0.0
        var bestD = Double.POSITIVE_INFINITY
        val pts = route.points
        for (i in 0 until pts.size - 1) {
            val p = pts[i]
            val q = pts[i + 1]
            if (level != null && abs(p.level - level) > 0.5 && abs(q.level - level) > 0.5) continue
            val ex = q.x - p.x
            val ey = q.y - p.y
            val l2 = ex * ex + ey * ey
            val u = if (l2 > 1e-9) (((x - p.x) * ex + (y - p.y) * ey) / l2).coerceIn(0.0, 1.0) else 0.0
            val d = hypot(p.x + ex * u - x, p.y + ey * u - y)
            if (d < bestD) {
                bestD = d
                bestAlong = route.dists[i] + (route.dists[i + 1] - route.dists[i]) * u
            }
        }
        return if (bestD.isFinite()) Pair(bestAlong, bestD) else null
    }

    /** The step a fix puts you in, or null to leave the step as it is. */
    fun fix(
        route: StationRouter.Route,
        current: Int?,
        x: Double,
        y: Double,
        level: Double?,
        accuracy: Double?,
        nowMs: Long,
    ): Int? {
        if (accuracy != null && accuracy > MAX_ACCURACY) return null
        val (along, d) = snap(route, x, y, level) ?: return null
        if (d > ON_WAY) return null
        if (nowMs - manualAt < MANUAL_HOLD_MS) return null
        var s = 0
        for (i in route.steps.indices) if (
            route.steps[i].kind != StationRouter.StepKind.ARRIVE && route.distanceOfStep(i) <= along + 1e-6
        )
            s = i
        if (s == current) {
            pendingStep = -1
            pendingCount = 0
            return null
        }
        val into = along - route.distanceOfStep(s)
        if (s == pendingStep) pendingCount++
        else {
            pendingStep = s
            pendingCount = 1
        }
        return if (pendingCount >= 2 || into >= 3.0) {
            pendingStep = -1
            pendingCount = 0
            s
        } else null
    }

    companion object {
        const val ON_WAY = 25.0
        const val MAX_ACCURACY = 40.0
        const val MANUAL_HOLD_MS = 20_000L
    }
}
