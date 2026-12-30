package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan
import org.json.JSONArray
import org.json.JSONObject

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

/** The last fix and step confirmation belong to this view. Rust decides when to advance. */
class StationHereTracker {
    private var previous: JSONObject? = null
    private var pendingStep = -1
    private var pendingCount = 0
    private var manualAt: Long? = null

    fun reset() {
        previous = null
        pendingStep = -1
        pendingCount = 0
    }

    fun manual(nowMs: Long) {
        manualAt = nowMs
        pendingStep = -1
        pendingCount = 0
    }

    private fun position(x: Double, y: Double, level: Double?) =
        JSONObject().put("xy", JSONArray().put(x).put(y)).put("level", level?.takeIf { it.isFinite() })

    fun snap(route: StationRouter.Route, x: Double, y: Double, level: Double?): Pair<Double, Double>? {
        val fix = route.follow(position(x, y, level)) ?: return null
        val snap = fix.optJSONObject("snap") ?: return null
        if (!fix.getBoolean("sameFloor")) return null
        return snap.getDouble("along") to snap.getDouble("dist")
    }

    fun fix(
        route: StationRouter.Route,
        current: Int?,
        x: Double,
        y: Double,
        level: Double?,
        accuracy: Double?,
        nowMs: Long,
    ): Int? {
        val request =
            position(x, y, level)
                .put("hint", previous)
                .put("accuracy", accuracy?.takeIf { it.isFinite() })
                .put("current", current)
                .put("manualAgo", manualAt?.let { (nowMs - it) / 1000.0 })
                .put("candidate", pendingStep)
                .put("seen", pendingCount)
        val result = route.follow(request) ?: return null
        if (result.getBoolean("onWay")) previous = result.optJSONObject("snap")
        pendingStep = result.getInt("candidate")
        pendingCount = result.getInt("seen")
        return if (result.isNull("turn")) null else result.getInt("turn")
    }
}
