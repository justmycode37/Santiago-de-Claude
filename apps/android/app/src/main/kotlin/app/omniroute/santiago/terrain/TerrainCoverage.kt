package app.omniroute.santiago.terrain

import java.util.PriorityQueue
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * The tiles to draw for one frame and where the haze must be complete. Haze grows with the horizontal distance from
 * ([centerX], [centerY]), the point on the ground under the eye, and is total at [hazeEnd]: every piece of visible
 * ground nearer than that lies on one of [tiles], so the outer edge of the drawn land always sits inside full haze and
 * never shows as a cut.
 */
internal class Coverage(
    val tiles: List<TileXY>,
    val centerX: Double,
    val centerY: Double,
    val hazeStart: Double,
    val hazeEnd: Double,
)

/** The visible ground as a convex polygon (counter-clockwise, world x/y) seen from [eyeX], [eyeY]. */
internal class Footprint(
    val xs: DoubleArray,
    val ys: DoubleArray,
    val eyeX: Double,
    val eyeY: Double,
    val capped: Boolean,
)

internal object ViewCoverage {
    /** How far (in camera distances) the ground is followed before the view counts as reaching the horizon. */
    const val FAR = 8.0

    /** At most this many tiles away from the eye in either direction are looked at. */
    const val MAX_SPAN = 40

    /**
     * Vertical relief envelope around [TerrainCamera.targetZ] (world units) for [footprint]: [below] covers valleys and
     * gorges lower than the target, and [above] covers close-up slopes rising above it toward the camera so the near
     * (bottom) edge of a tilted screen never clips.
     */
    internal fun reliefEnvelope(lift: Double): Pair<Double, Double> {
        val h = max(0.0, lift)
        val below = min(h * 0.45, max(h * 0.1, 120.0))
        val above = min(min(h * 0.35, 1500.0), max(h * 0.06, 140.0))
        return below to above
    }

    /**
     * Where the four screen corners meet the slab of ground around the target (both below it for valleys and above it
     * for close-up rising slopes). Using both planes avoids pulling the near edge of a tilted view inward into the
     * viewport, which otherwise exposes sky along the bottom edge. A corner that looks above the horizon or further
     * than [FAR] camera distances is cut there ([Footprint.capped]), and when a side edge hits [FAR] below the top
     * corner that intersection is included too so steep tilted views stay covered out to the screen sides.
     */
    fun footprint(cam: TerrainCamera, widthPx: Int, heightPx: Int, density: Float): Footprint {
        val hDp = max(1.0, heightPx / density.toDouble())
        val d = cam.distance(hDp)
        val eye = cam.eye(hDp)
        val p = cam.pitchDeg * PI / 180.0
        val b = cam.bearingDeg * PI / 180.0
        val sinP = sin(p)
        val cosP = cos(p)
        val f = doubleArrayOf(sinP * sin(b), sinP * cos(b), -cosP)
        val u = doubleArrayOf(cosP * sin(b), cosP * cos(b), sinP)
        val s = doubleArrayOf(cos(b), -sin(b), 0.0)
        val t = tan(FIELD_OF_VIEW_DEG * PI / 360.0)
        val aspect = max(1, widthPx).toDouble() / max(1, heightPx)
        val ax = t * aspect
        val (below, above) = reliefEnvelope(eye[2] - cam.targetZ)
        val planes =
            if (above > 0.0) doubleArrayOf(cam.targetZ - below, cam.targetZ + above)
            else doubleArrayOf(cam.targetZ - below)
        val far = d * FAR
        var capped = false
        val px = ArrayList<Double>(12)
        val py = ArrayList<Double>(12)
        val corners =
            arrayOf(
                doubleArrayOf(-1.0, -1.0),
                doubleArrayOf(1.0, -1.0),
                doubleArrayOf(1.0, 1.0),
                doubleArrayOf(-1.0, 1.0),
            )

        fun sampleRay(nx: Double, ny: Double, plane: Double): Boolean {
            val dx = f[0] + ny * t * u[0] + nx * ax * s[0]
            val dy = f[1] + ny * t * u[1] + nx * ax * s[1]
            val dz = f[2] + ny * t * u[2] + nx * ax * s[2]
            val flat = hypot(dx, dy)
            var hx = Double.NaN
            var hy = Double.NaN
            if (dz < -1e-9) {
                val k = (plane - eye[2]) / dz
                if (k > 0.0) {
                    hx = eye[0] + dx * k
                    hy = eye[1] + dy * k
                }
            }
            if (hx.isNaN() || hypot(hx - eye[0], hy - eye[1]) > far) {
                capped = true
                // Straight down with no horizontal part cannot be capped; only a corner of a steep view comes near.
                val ux = if (flat > 1e-12) dx / flat else 0.0
                val uy = if (flat > 1e-12) dy / flat else 0.0
                px += eye[0] + ux * far
                py += eye[1] + uy * far
                return true
            }
            px += hx
            py += hy
            return false
        }

        for (plane in planes) {
            var planeCapped = false
            for ((nx, ny) in corners) {
                if (sampleRay(nx, ny, plane)) planeCapped = true
            }
            if (planeCapped) {
                // Perspective side rays widen in azimuth below the top corner; include where the side edges reach
                // [far].
                val r = (eye[2] - plane) / far
                val qa = sinP * sinP - r * r * cosP * cosP
                val qb = -2.0 * sinP * cosP * (1.0 + r * r)
                val qc = cosP * cosP - r * r * (sinP * sinP + ax * ax)
                val disc = qb * qb - 4.0 * qa * qc
                if (qa > 1e-12 && disc >= 0.0) {
                    val nyFar = (-qb - sqrt(disc)) / (2.0 * qa) / t
                    if (nyFar > -1.0 && nyFar < 1.0) {
                        sampleRay(-1.0, nyFar, plane)
                        sampleRay(1.0, nyFar, plane)
                    }
                }
            }
        }
        val (hx, hy) = hull(px.toDoubleArray(), py.toDoubleArray())
        return Footprint(hx, hy, eye[0], eye[1], capped)
    }

    /** Convex hull, counter-clockwise with y up (monotone chain). */
    fun hull(xs: DoubleArray, ys: DoubleArray): Pair<DoubleArray, DoubleArray> {
        val pts = xs.indices.map { xs[it] to ys[it] }.distinct().sortedWith(compareBy({ it.first }, { it.second }))
        if (pts.size < 3) return pts.map { it.first }.toDoubleArray() to pts.map { it.second }.toDoubleArray()
        fun cross(o: Pair<Double, Double>, a: Pair<Double, Double>, b: Pair<Double, Double>) =
            (a.first - o.first) * (b.second - o.second) - (a.second - o.second) * (b.first - o.first)
        val lower = ArrayList<Pair<Double, Double>>()
        for (p in pts) {
            while (lower.size >= 2 && cross(lower[lower.size - 2], lower[lower.size - 1], p) <= 0) lower.removeAt(
                lower.size - 1,
            )
            lower += p
        }
        val upper = ArrayList<Pair<Double, Double>>()
        for (p in pts.asReversed()) {
            while (upper.size >= 2 && cross(upper[upper.size - 2], upper[upper.size - 1], p) <= 0) upper.removeAt(
                upper.size - 1,
            )
            upper += p
        }
        val out = lower.dropLast(1) + upper.dropLast(1)
        return out.map { it.first }.toDoubleArray() to out.map { it.second }.toDoubleArray()
    }

    /** True when the rectangle overlaps the convex counter-clockwise polygon (separating axes). */
    fun rectHitsPolygon(
        west: Double,
        south: Double,
        east: Double,
        north: Double,
        xs: DoubleArray,
        ys: DoubleArray,
    ): Boolean {
        val n = xs.size
        if (n < 3) return false
        if (xs.max() < west || xs.min() > east || ys.max() < south || ys.min() > north) return false
        for (i in 0 until n) {
            val ax = xs[i]
            val ay = ys[i]
            val ex = xs[(i + 1) % n] - ax
            val ey = ys[(i + 1) % n] - ay
            fun outside(x: Double, y: Double) = ex * (y - ay) - ey * (x - ax) < 0
            if (outside(west, south) && outside(east, south) && outside(east, north) && outside(west, north))
                return false
        }
        return true
    }

    /**
     * The tiles at [z] that the view needs, nearest the eye first and at most [budget] of them, and the haze range that
     * hides where they end. With room for all of them only a light distance haze remains, none when looking straight
     * down.
     */
    fun tiles(
        frame: WorldFrame,
        cam: TerrainCamera,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        z: Int,
        budget: Int,
    ): Coverage {
        val fp = footprint(cam, widthPx, heightPx, density)
        val ex = fp.eyeX
        val ey = fp.eyeY
        val size = TileMath.size(z)
        if (fp.xs.size < 3) {
            val r = ((sqrt(budget.toDouble()) - 1) / 2).toInt().coerceAtLeast(1)
            val square = TileMath.around(frame, cam.targetX, cam.targetY, z, r, cam.bearingDeg, 0.0)
            return Coverage(square, cam.targetX, cam.targetY, size * (r - 0.4), size * (r + 0.5))
        }
        val n = 1 shl z
        val eyeTx = floor(frame.x01(ex) * n).toInt()
        val eyeTy = floor(frame.y01(ey) * n).toInt()
        val x0 = max(max(0, eyeTx - MAX_SPAN), floor(frame.x01(fp.xs.min()) * n).toInt())
        val x1 = min(min(n - 1, eyeTx + MAX_SPAN), floor(frame.x01(fp.xs.max()) * n).toInt())
        val y0 = max(max(0, eyeTy - MAX_SPAN), floor(frame.y01(fp.ys.max()) * n).toInt())
        val y1 = min(min(n - 1, eyeTy + MAX_SPAN), floor(frame.y01(fp.ys.min()) * n).toInt())
        val found = ArrayList<Pair<TileXY, Double>>()
        for (ty in y0..y1) {
            val north = (frame.oy - ty / n.toDouble()) * EARTH_CIRCUMFERENCE
            val south = north - size
            for (tx in x0..x1) {
                val west = (tx / n.toDouble() - frame.ox) * EARTH_CIRCUMFERENCE
                val east = west + size
                if (!rectHitsPolygon(west, south, east, north, fp.xs, fp.ys)) continue
                val dx = max(max(west - ex, 0.0), ex - east)
                val dy = max(max(south - ey, 0.0), ey - north)
                found += TileXY(z, tx, ty) to hypot(dx, dy)
            }
        }
        found.sortBy { it.second }
        var reach = if (found.size > budget) found[budget].second else Double.POSITIVE_INFINITY
        // Tiles past the span limit were never looked at; beyond it nothing is known to be covered.
        val spanLimited =
            x0 == eyeTx - MAX_SPAN || x1 == eyeTx + MAX_SPAN || y0 == eyeTy - MAX_SPAN || y1 == eyeTy + MAX_SPAN
        if (spanLimited) reach = min(reach, (MAX_SPAN - 1) * size)
        val farthest = fp.xs.indices.maxOf { hypot(fp.xs[it] - ex, fp.ys[it] - ey) }
        val targetDistance = hypot(cam.targetX - ex, cam.targetY - ey)
        val chosen = found.take(budget).map { it.first }
        val (start, end) = haze(reach, farthest, fp.capped, targetDistance, cam.pitchDeg)
        return Coverage(chosen, ex, ey, start, end)
    }

    /**
     * Tiles of mixed levels for the view, like MapLibre's: each as fine as its on-screen size asks, so the ground near
     * the eye gets sharp imagery and the far ground coarse tiles, all within [budget]. Starting from a few coarse tiles
     * over the whole visible ground, the tile that covers the most screen pixels is split into its (visible) children
     * while it covers at least [splitPx] and is coarser than [maxZoom]. No two tiles overlap, every visible ground
     * point lies on exactly one of them up to the haze, and (with room for the coarse start) the haze ends no nearer
     * than with [tiles]. Straight down with [TerrainTier.splitPx]'s legacy limit, the tile under the target has
     * [TerrainScale.imageryZoom]'s level.
     */
    fun lod(
        frame: WorldFrame,
        cam: TerrainCamera,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        budget: Int,
        splitPx: Double,
        maxZoom: Int,
        minZoom: Int = 2,
    ): Coverage {
        val legacy = TerrainScale.imageryZoom(cam.zoom, maxZoom)
        val fp = footprint(cam, widthPx, heightPx, density)
        if (fp.xs.size < 3 || budget < 4 || !(splitPx > 0))
            return tiles(frame, cam, widthPx, heightPx, density, legacy, budget)
        val hDp = max(1.0, heightPx / density.toDouble())
        val eye = cam.eye(hDp)
        val lift = max(1e-6, eye[2] - cam.targetZ)
        // Screen pixels per world unit at unit distance from the eye.
        val pxPerUnit = max(1, heightPx) / (2.0 * tan(FIELD_OF_VIEW_DEG * PI / 360.0))
        val ex = fp.eyeX
        val ey = fp.eyeY
        fun flat(t: TileXY): Double {
            val b = TileMath.bounds(t, frame)
            return hypot(max(max(b[0] - ex, 0.0), ex - b[2]), max(max(b[3] - ey, 0.0), ey - b[1]))
        }
        fun error(t: TileXY) = TileMath.size(t.z) * pxPerUnit / hypot(flat(t), lift) / splitPx
        fun hits(t: TileXY): Boolean {
            val b = TileMath.bounds(t, frame)
            return rectHitsPolygon(b[0], b[3], b[2], b[1], fp.xs, fp.ys)
        }
        fun rootsAt(z: Int): List<TileXY>? {
            val n = 1 shl z
            val x0 = floor(frame.x01(fp.xs.min()) * n).toInt().coerceIn(0, n - 1)
            val x1 = floor(frame.x01(fp.xs.max()) * n).toInt().coerceIn(0, n - 1)
            val y0 = floor(frame.y01(fp.ys.max()) * n).toInt().coerceIn(0, n - 1)
            val y1 = floor(frame.y01(fp.ys.min()) * n).toInt().coerceIn(0, n - 1)
            if ((x1 - x0 + 1).toLong() * (y1 - y0 + 1) > 4096) return null
            val out = ArrayList<TileXY>()
            for (ty in y0..y1) for (tx in x0..x1) TileXY(z, tx, ty).let { if (hits(it)) out += it }
            return out
        }
        val low = minZoom.coerceIn(0, legacy)
        var zr = (legacy - 4).coerceIn(low, legacy)
        var roots = rootsAt(zr)
        while ((roots == null || roots.size > budget / 2) && zr > low) {
            zr--
            roots = rootsAt(zr)
        }
        if (roots.isNullOrEmpty()) return tiles(frame, cam, widthPx, heightPx, density, legacy, budget)
        val sortedRoots = roots.sortedBy { flat(it) }
        var reach = Double.POSITIVE_INFINITY
        val start =
            if (sortedRoots.size > budget) {
                reach = flat(sortedRoots[budget])
                sortedRoots.take(budget)
            } else sortedRoots
        val queue = PriorityQueue(64, compareByDescending<Pair<TileXY, Double>> { it.second })
        for (t in start) queue += t to error(t)
        val leaves = ArrayList<TileXY>()
        var count = start.size
        val top = min(maxZoom, 22)
        while (queue.isNotEmpty()) {
            val (t, e) = queue.poll()!!
            if (e < 1.0 || t.z >= top) {
                leaves += t
                continue
            }
            val kids = TileFallback.children(t).filter { hits(it) }
            if (kids.isEmpty() || count - 1 + kids.size > budget) {
                leaves += t
                continue
            }
            count += kids.size - 1
            for (k in kids) queue += k to error(k)
        }
        val chosen = leaves.sortedBy { flat(it) }
        val farthest = fp.xs.indices.maxOf { hypot(fp.xs[it] - ex, fp.ys[it] - ey) }
        val targetDistance = hypot(cam.targetX - ex, cam.targetY - ey)
        val (hazeStart, hazeEnd) = haze(reach, farthest, fp.capped, targetDistance, cam.pitchDeg)
        return Coverage(chosen, ex, ey, hazeStart, hazeEnd)
    }

    /**
     * Haze range for ground covered up to [reach] (infinite: all of it) whose farthest visible point is [farthest]
     * away, [capped] when the view reaches the horizon. The target stays clear when it can.
     */
    fun haze(
        reach: Double,
        farthest: Double,
        capped: Boolean,
        targetDistance: Double,
        pitchDeg: Double,
    ): Pair<Double, Double> {
        val limit = if (capped) min(reach, farthest) else reach
        if (limit.isFinite() && limit > 0) {
            val band = (limit - 1.1 * targetDistance).coerceIn(0.12 * limit, 0.45 * limit)
            return (limit - band) to limit
        }
        // Everything in view is drawn: only a light aerial haze on the far ground of a tilted view.
        val end = max(1.0, farthest) * (1.1 + 1.2 * cos(pitchDeg * PI / 180.0))
        return end * 0.45 to end
    }
}

/** Screen margins in dp that the route should stay clear of (buttons, cards, system bars). */
internal data class SafeInsets(val left: Double, val top: Double, val right: Double, val bottom: Double)

internal object CameraFit {
    private const val MAX_POINTS = 400

    /** Up to [MAX_POINTS] world x/y points evenly taken from [xs], [ys], ends kept. */
    fun sample(xs: DoubleArray, ys: DoubleArray): Pair<DoubleArray, DoubleArray> {
        if (xs.size <= MAX_POINTS) return xs to ys
        val idx = (0 until MAX_POINTS).map { (it.toLong() * (xs.size - 1) / (MAX_POINTS - 1)).toInt() }
        return DoubleArray(idx.size) { xs[idx[it]] } to DoubleArray(idx.size) { ys[idx[it]] }
    }

    /**
     * The safe rectangle in px (left, top, right, bottom); the whole screen less 8 dp when the insets leave too little.
     */
    fun safeRect(widthPx: Int, heightPx: Int, density: Float, insets: SafeInsets): DoubleArray {
        val l = insets.left * density
        val t = insets.top * density
        val r = widthPx - insets.right * density
        val b = heightPx - insets.bottom * density
        if (r - l < 80 * density || b - t < 80 * density) {
            val m = 8.0 * density
            return doubleArrayOf(m, m, widthPx - m, heightPx - m)
        }
        return doubleArrayOf(l, t, r, b)
    }

    /** True when every point, on the plane of the target, is drawn inside the safe rectangle. */
    fun fits(
        cam: TerrainCamera,
        xs: DoubleArray,
        ys: DoubleArray,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        insets: SafeInsets,
    ): Boolean {
        val rect = safeRect(widthPx, heightPx, density, insets)
        val proj = Projector(cam.viewProjection(widthPx, heightPx, density), widthPx, heightPx)
        for (i in xs.indices) {
            val p = proj.project(xs[i], ys[i], cam.targetZ) ?: return false
            if (p[0] < rect[0] || p[0] > rect[2] || p[1] < rect[1] || p[1] > rect[3]) return false
        }
        return true
    }

    /**
     * Moves and zooms [start] (keeping its tilt and heading) so all points fill the safe rectangle, then backs off
     * until they really fit. Null without points or a viewport.
     */
    fun fit(
        start: TerrainCamera,
        xs: DoubleArray,
        ys: DoubleArray,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        insets: SafeInsets,
        maxZoom: Double = 16.0,
    ): TerrainCamera? {
        if (xs.isEmpty() || xs.size != ys.size || widthPx <= 0 || heightPx <= 0) return null
        val (px, py) = sample(xs, ys)
        val rect = safeRect(widthPx, heightPx, density, insets)
        val safeW = rect[2] - rect[0]
        val safeH = rect[3] - rect[1]
        val cx = (rect[0] + rect[2]) / 2
        val cy = (rect[1] + rect[3]) / 2
        var cam =
            start.copy(
                targetX = (px.min() + px.max()) / 2,
                targetY = (py.min() + py.max()) / 2,
                zoom =
                    TerrainScale.fitZoom(
                            px.max() - px.min(),
                            py.max() - py.min(),
                            safeW / density,
                            safeH / density,
                            start.pitchDeg,
                            0.0,
                        )
                        .coerceAtMost(maxZoom),
            )
        for (round in 0 until 16) {
            val proj = Projector(cam.viewProjection(widthPx, heightPx, density), widthPx, heightPx)
            var minX = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            for (i in px.indices) {
                val p = proj.project(px[i], py[i], cam.targetZ)
                if (p == null) {
                    minX = Double.NaN
                    break
                }
                minX = min(minX, p[0])
                maxX = max(maxX, p[0])
                minY = min(minY, p[1])
                maxY = max(maxY, p[1])
            }
            if (minX.isNaN()) {
                // Some point lies behind the eye or past the far plane: step back and try again.
                cam = cam.copy(zoom = (cam.zoom - 1).coerceIn(MIN_ZOOM, maxZoom))
                continue
            }
            val scale = max(max((maxX - minX) / safeW, (maxY - minY) / safeH), 1e-6)
            val a = proj.ground((minX + maxX) / 2, (minY + maxY) / 2, cam.targetZ)
            val b = proj.ground(cx, cy, cam.targetZ)
            if (a != null && b != null) cam = cam.withTarget(cam.targetX + a[0] - b[0], cam.targetY + a[1] - b[1])
            val step = (-log2(scale)).coerceIn(-2.0, 2.0)
            cam = cam.copy(zoom = (cam.zoom + step).coerceIn(MIN_ZOOM, maxZoom))
            val off = max(abs((minX + maxX) / 2 - cx) / safeW, abs((minY + maxY) / 2 - cy) / safeH)
            if (abs(step) < 0.02 && off < 0.01) break
        }
        var tries = 0
        while (!fits(cam, px, py, widthPx, heightPx, density, insets) && cam.zoom > MIN_ZOOM && tries++ < 40) {
            cam = cam.copy(zoom = max(MIN_ZOOM, cam.zoom - 0.1))
        }
        if (!cam.targetX.isFinite() || !cam.targetY.isFinite()) return null
        return cam
    }
}
