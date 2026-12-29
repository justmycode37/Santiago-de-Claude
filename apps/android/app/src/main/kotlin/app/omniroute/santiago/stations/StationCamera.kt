package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * Fractions of the full 3D canvas covered on each edge by floating chrome (top header/cue cards, bottom guidance or
 * coach sheet, side-docked horizontal sheet, and right-hand rail). Camera framing fits and centres targets inside the
 * remaining unobstructed sub-viewport while keeping the projection matrix symmetric so ray-picking matches every pixel.
 */
data class StationViewportInsets(
    val topShare: Double = 0.0,
    val bottomShare: Double = 0.0,
    val leftShare: Double = 0.0,
    val rightShare: Double = 0.0,
) {
    /** Clamped so at least 22% of width and 22% of height always remain open for 3D framing. */
    fun sanitized(): StationViewportInsets {
        var l = leftShare.coerceIn(0.0, 0.65)
        var r = rightShare.coerceIn(0.0, 0.45)
        if (l + r > 0.78) {
            val k = 0.78 / (l + r)
            l *= k
            r *= k
        }
        var t = topShare.coerceIn(0.0, 0.45)
        var b = bottomShare.coerceIn(0.0, 0.65)
        if (t + b > 0.78) {
            val k = 0.78 / (t + b)
            t *= k
            b *= k
        }
        return StationViewportInsets(t, b, l, r)
    }

    /** Quantizes shares to [step] increments so sub-pixel layout jitter does not re-trigger camera transitions. */
    fun quantized(step: Double = 0.02): StationViewportInsets {
        val s = sanitized()
        val q = step.coerceAtLeast(0.005)
        fun snap(v: Double) = (v / q).roundToInt() * q
        return StationViewportInsets(snap(s.topShare), snap(s.bottomShare), snap(s.leftShare), snap(s.rightShare))
            .sanitized()
    }

    val ndcLeft: Double
        get() = -1.0 + 2.0 * sanitized().leftShare

    val ndcRight: Double
        get() = 1.0 - 2.0 * sanitized().rightShare

    val ndcBottom: Double
        get() = -1.0 + 2.0 * sanitized().bottomShare

    val ndcTop: Double
        get() = 1.0 - 2.0 * sanitized().topShare

    val centerNdcX: Double
        get() = (ndcLeft + ndcRight) * 0.5

    val centerNdcY: Double
        get() = (ndcBottom + ndcTop) * 0.5

    companion object {
        val NONE = StationViewportInsets()
    }
}

/**
 * An orbit camera round a target, in world coordinates: x = east, y = up (metres × the view's stretch), z = south (so a
 * model point (x, y, height) is at (x, height × stretch, −y)). [yaw] turns round the vertical (0 = looking north),
 * [pitch] is the angle above the horizon. Matrices are column-major, as OpenGL takes them; the same ones place the
 * labels over the view, so they stay on what they name.
 */
data class StationCamera(
    val targetX: Double = 0.0,
    val targetY: Double = 0.0,
    val targetZ: Double = 0.0,
    val distance: Double = 300.0,
    val yaw: Double = 0.5,
    val pitch: Double = 0.85,
    val fovDeg: Double = 45.0,
    /** At eye height ([StationFirstPerson]): a near plane of 10 cm, a far one past the fog, no orbit limits. */
    val firstPerson: Boolean = false,
) {
    fun eye(): DoubleArray {
        val cp = cos(pitch)
        return doubleArrayOf(
            targetX + distance * cp * sin(yaw),
            targetY + distance * sin(pitch),
            targetZ + distance * cp * cos(yaw),
        )
    }

    fun viewProjection(width: Float, height: Float): FloatArray {
        val e = eye()
        val near = if (firstPerson) 0.12 else max(0.5, distance / 200)
        val far = if (firstPerson) StationFirstPerson.OUTDOOR_FOG_FAR + 100.0 else distance * 6 + 2000
        val proj = perspective(fovDeg, (width / max(1f, height)).toDouble(), near, far)
        val view = lookAt(e[0], e[1], e[2], targetX, targetY, targetZ)
        return multiply(proj, view)
    }

    /** Clamped to what reads: pitch 8°…89°, distance 15 m…4.5 km. */
    fun clamped(): StationCamera =
        if (firstPerson) copy(pitch = pitch.coerceIn(-POV_PITCH, POV_PITCH))
        else
            copy(pitch = pitch.coerceIn(MIN_PITCH, MAX_PITCH), distance = distance.coerceIn(MIN_DISTANCE, MAX_DISTANCE))

    /** First person: turns the view round the eye (the eye stays where it is). */
    fun lookedAround(dYaw: Double, dPitch: Double): StationCamera {
        val e = eye()
        val y = yaw + dYaw
        val p = (pitch + dPitch).coerceIn(-POV_PITCH, POV_PITCH)
        val cp = cos(p)
        return copy(
            targetX = e[0] - distance * cp * sin(y),
            targetY = e[1] - distance * sin(p),
            targetZ = e[2] - distance * cp * cos(y),
            yaw = y,
            pitch = p,
        )
    }

    /** Moves the target in the ground plane by screen-ish metres (dx right, dy forward). */
    fun panned(dxMetres: Double, dyMetres: Double): StationCamera {
        // right = (cos yaw, 0, −sin yaw); forward (into the screen, on the ground) = (−sin yaw, 0, −cos yaw)
        val c = cos(yaw)
        val s = sin(yaw)
        return copy(targetX = targetX + dxMetres * c - dyMetres * s, targetZ = targetZ - dxMetres * s - dyMetres * c)
    }

    /** World point at depth [distance] projecting to normalized device coordinates ([ndcX], [ndcY]). */
    @JvmOverloads
    fun focusPointAt(aspect: Double = 1.0, ndcX: Double = 0.0, ndcY: Double = 0.0): DoubleArray {
        val a = aspect.coerceIn(0.1, 10.0)
        val half = tan(Math.toRadians(fovDeg) / 2.0)
        val offX = ndcX * distance * half * a
        val offY = ndcY * distance * half
        val sy = sin(yaw)
        val cy = cos(yaw)
        val sp = sin(pitch)
        val cp = cos(pitch)
        val sx = cy
        val sz = -sy
        val ux = -sp * sy
        val uy = cp
        val uz = -sp * cy
        return doubleArrayOf(
            targetX + offX * sx + offY * ux,
            targetY + offY * uy,
            targetZ + offX * sz + offY * uz,
        )
    }

    /**
     * Orbits around the 3D focus point at ([pivotNdcX], [pivotNdcY]) so framed content stays in the usable viewport.
     */
    @JvmOverloads
    fun orbited(
        dYaw: Double,
        dPitch: Double,
        aspect: Double = 1.0,
        pivotNdcX: Double = 0.0,
        pivotNdcY: Double = 0.0,
    ): StationCamera {
        if (firstPerson) return lookedAround(dYaw, dPitch)
        val a = aspect.coerceIn(0.1, 10.0)
        val p = focusPointAt(a, pivotNdcX, pivotNdcY)
        val ny = yaw + dYaw
        val np = (pitch + dPitch).coerceIn(MIN_PITCH, MAX_PITCH)
        val half = tan(Math.toRadians(fovDeg) / 2.0)
        val offX = pivotNdcX * distance * half * a
        val offY = pivotNdcY * distance * half
        val sy = sin(ny)
        val cy = cos(ny)
        val sp = sin(np)
        val cp = cos(np)
        val sx = cy
        val sz = -sy
        val ux = -sp * sy
        val uy = cp
        val uz = -sp * cy
        return copy(
                targetX = p[0] - offX * sx - offY * ux,
                targetY = p[1] - offY * uy,
                targetZ = p[2] - offX * sz - offY * uz,
                yaw = ny,
                pitch = np,
            )
            .clamped()
    }

    /** Scales distance by [factor] while keeping the focus point at ([pivotNdcX], [pivotNdcY]) stationary on screen. */
    @JvmOverloads
    fun zoomed(
        factor: Double,
        aspect: Double = 1.0,
        pivotNdcX: Double = 0.0,
        pivotNdcY: Double = 0.0,
    ): StationCamera {
        if (firstPerson) return this
        val a = aspect.coerceIn(0.1, 10.0)
        val p = focusPointAt(a, pivotNdcX, pivotNdcY)
        val nd = (distance * factor).coerceIn(MIN_DISTANCE, MAX_DISTANCE)
        val half = tan(Math.toRadians(fovDeg) / 2.0)
        val offX = pivotNdcX * nd * half * a
        val offY = pivotNdcY * nd * half
        val sy = sin(yaw)
        val cy = cos(yaw)
        val sp = sin(pitch)
        val cp = cos(pitch)
        val sx = cy
        val sz = -sy
        val ux = -sp * sy
        val uy = cp
        val uz = -sp * cy
        return copy(
                targetX = p[0] - offX * sx - offY * ux,
                targetY = p[1] - offY * uy,
                targetZ = p[2] - offX * sz - offY * uz,
                distance = nd,
            )
            .clamped()
    }

    /** Unit horizontal look vector in model plan (x = east, y = north; inverse of `atan2(-look.x, look.y)`). */
    fun planLookDirection(): XY = XY(-sin(yaw), cos(yaw))

    companion object {
        const val MIN_PITCH = 0.14
        const val MAX_PITCH = 1.553
        const val MIN_DISTANCE = 15.0
        const val MAX_DISTANCE = 4500.0
        /** First person: up or down at most 70°. */
        const val POV_PITCH = 1.22

        fun perspective(fovDeg: Double, aspect: Double, near: Double, far: Double): FloatArray {
            val f = 1.0 / tan(Math.toRadians(fovDeg) / 2)
            val m = FloatArray(16)
            m[0] = (f / aspect).toFloat()
            m[5] = f.toFloat()
            m[10] = ((far + near) / (near - far)).toFloat()
            m[11] = -1f
            m[14] = (2 * far * near / (near - far)).toFloat()
            return m
        }

        fun lookAt(ex: Double, ey: Double, ez: Double, cx: Double, cy: Double, cz: Double): FloatArray {
            var fx = cx - ex
            var fy = cy - ey
            var fz = cz - ez
            val fl = sqrt(fx * fx + fy * fy + fz * fz).takeIf { it > 1e-9 } ?: 1.0
            fx /= fl
            fy /= fl
            fz /= fl
            // up = +y; s = f × up
            var sx = -fz
            var sy = 0.0
            var sz = fx
            val sl = sqrt(sx * sx + sz * sz)
            if (sl < 1e-9) {
                sx = 1.0
                sz = 0.0
            } else {
                sx /= sl
                sz /= sl
            }
            // u = s × f
            val ux = sy * fz - sz * fy
            val uy = sz * fx - sx * fz
            val uz = sx * fy - sy * fx
            val m = FloatArray(16)
            m[0] = sx.toFloat()
            m[4] = sy.toFloat()
            m[8] = sz.toFloat()
            m[1] = ux.toFloat()
            m[5] = uy.toFloat()
            m[9] = uz.toFloat()
            m[2] = (-fx).toFloat()
            m[6] = (-fy).toFloat()
            m[10] = (-fz).toFloat()
            m[12] = (-(sx * ex + sy * ey + sz * ez)).toFloat()
            m[13] = (-(ux * ex + uy * ey + uz * ez)).toFloat()
            m[14] = (fx * ex + fy * ey + fz * ez).toFloat()
            m[15] = 1f
            return m
        }

        fun multiply(a: FloatArray, b: FloatArray): FloatArray {
            val r = FloatArray(16)
            for (c in 0 until 4) for (row in 0 until 4) {
                var s = 0f
                for (k in 0 until 4) s += a[k * 4 + row] * b[c * 4 + k]
                r[c * 4 + row] = s
            }
            return r
        }

        /** Screen pixels (x right, y down) and depth (0…1) of a world point; null behind the camera. */
        fun project(
            m: FloatArray,
            x: Float,
            y: Float,
            z: Float,
            width: Float,
            height: Float,
            out: FloatArray? = null,
        ): FloatArray? {
            val cx = m[0] * x + m[4] * y + m[8] * z + m[12]
            val cy = m[1] * x + m[5] * y + m[9] * z + m[13]
            val cz = m[2] * x + m[6] * y + m[10] * z + m[14]
            val cw = m[3] * x + m[7] * y + m[11] * z + m[15]
            if (cw <= 1e-4f) return null
            val nx = cx / cw
            val ny = cy / cw
            val nz = cz / cw
            val result = out ?: FloatArray(3)
            result[0] = (nx + 1) / 2 * width
            result[1] = (1 - ny) / 2 * height
            result[2] = (nz + 1) / 2
            return result
        }

        /**
         * A camera that fills the unobstructed sub-viewport with [box] (`minX, minY, minZ, maxX, maxY, maxZ` in world
         * coordinates) at this [yaw] and [pitch], fitted to the box's 8 corners with [margin] around the usable edges
         * and centred inside the open area left by [bottomShare], [topShare], [leftShare], and [rightShare].
         */
        @JvmOverloads
        fun fitting(
            box: DoubleArray,
            aspect: Double,
            yaw: Double,
            pitch: Double,
            fovDeg: Double = 45.0,
            margin: Double = 0.1,
            bottomShare: Double = 0.0,
            topShare: Double = 0.0,
            leftShare: Double = 0.0,
            rightShare: Double = 0.0,
        ): StationCamera {
            val corners = ArrayList<DoubleArray>(8)
            for (i in 0 until 8) {
                corners.add(
                    doubleArrayOf(
                        if (i and 1 == 0) box[0] else box[3],
                        if (i and 2 == 0) box[1] else box[4],
                        if (i and 4 == 0) box[2] else box[5],
                    ),
                )
            }
            return fittingPoints(
                points = corners,
                aspect = aspect,
                yaw = yaw,
                pitch = pitch,
                fovDeg = fovDeg,
                margin = margin,
                insets =
                    StationViewportInsets(
                        topShare = topShare,
                        bottomShare = bottomShare,
                        leftShare = leftShare,
                        rightShare = rightShare,
                    ),
            )
        }

        /**
         * Fits an arbitrary cloud of 3D world points `(x, y, z)` tightly inside the unobstructed viewport defined by
         * [insets], keeping [margin] free inside the usable half-spans. Offsets the look-at target along the camera's
         * image-plane axes AT each candidate distance during binary search so asymmetric top/bottom/side sheets never
         * cause a degenerate uncentered search or 20 km zoom-out blowup.
         */
        @JvmOverloads
        fun fittingPoints(
            points: List<DoubleArray>,
            aspect: Double,
            yaw: Double,
            pitch: Double,
            fovDeg: Double = 45.0,
            margin: Double = 0.1,
            insets: StationViewportInsets = StationViewportInsets.NONE,
        ): StationCamera {
            val hull = reduceHullPoints(points)
            if (hull.isEmpty()) return StationCamera(yaw = yaw, pitch = pitch, fovDeg = fovDeg).clamped()

            val safeAspect = aspect.coerceIn(0.1, 10.0)
            val safePitch = pitch.coerceIn(MIN_PITCH, MAX_PITCH)
            val safeMargin = margin.coerceIn(0.0, 0.45)
            val cleanInsets = insets.sanitized()

            val uX0 = cleanInsets.ndcLeft
            val uX1 = cleanInsets.ndcRight
            val uY0 = cleanInsets.ndcBottom
            val uY1 = cleanInsets.ndcTop
            val cxNdc = (uX0 + uX1) * 0.5
            val cyNdc = (uY0 + uY1) * 0.5
            val halfSpanX = ((uX1 - uX0) * 0.5) * (1.0 - safeMargin)
            val halfSpanY = ((uY1 - uY0) * 0.5) * (1.0 - safeMargin)
            val limX0 = cxNdc - halfSpanX
            val limX1 = cxNdc + halfSpanX
            val limY0 = cyNdc - halfSpanY
            val limY1 = cyNdc + halfSpanY

            val w = 1000f
            val h = (1000.0 / safeAspect).toFloat()
            val half = tan(Math.toRadians(fovDeg) / 2.0)
            val sy = sin(yaw)
            val cy = cos(yaw)
            val sp = sin(safePitch)
            val cp = cos(safePitch)
            val sx = cy
            val sz = -sy
            val ux = -sp * sy
            val uy = cp
            val uz = -sp * cy

            var minX = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            var minZ = Double.POSITIVE_INFINITY
            var maxZ = Double.NEGATIVE_INFINITY
            for (p in hull) {
                minX = min(minX, p[0])
                maxX = max(maxX, p[0])
                minY = min(minY, p[1])
                maxY = max(maxY, p[1])
                minZ = min(minZ, p[2])
                maxZ = max(maxZ, p[2])
            }
            var px = (minX + maxX) * 0.5
            var py = (minY + maxY) * 0.5
            var pz = (minZ + maxZ) * 0.5

            fun cameraAt(dist: Double): StationCamera {
                val offX = cxNdc * dist * half * safeAspect
                val offY = cyNdc * dist * half
                return StationCamera(
                    targetX = px - offX * sx - offY * ux,
                    targetY = py - offY * uy,
                    targetZ = pz - offX * sz - offY * uz,
                    distance = dist,
                    yaw = yaw,
                    pitch = safePitch,
                    fovDeg = fovDeg,
                )
            }

            fun extents(c: StationCamera): DoubleArray? {
                val m = c.viewProjection(w, h)
                var x0 = 1e9
                var x1 = -1e9
                var y0 = 1e9
                var y1 = -1e9
                for (pt in hull) {
                    val p = project(m, pt[0].toFloat(), pt[1].toFloat(), pt[2].toFloat(), w, h) ?: return null
                    val nx = (p[0] / w * 2f - 1f).toDouble()
                    val ny = (1f - p[1] / h * 2f).toDouble()
                    x0 = min(x0, nx)
                    x1 = max(x1, nx)
                    y0 = min(y0, ny)
                    y1 = max(y1, ny)
                }
                return doubleArrayOf(x0, x1, y0, y1)
            }

            fun fits(e: DoubleArray?): Boolean =
                e != null && e[0] >= limX0 && e[1] <= limX1 && e[2] >= limY0 && e[3] <= limY1

            fun nearestDistance(): Double {
                var lo = MIN_DISTANCE
                var hi = MAX_DISTANCE
                if (fits(extents(cameraAt(lo)))) return lo
                repeat(40) {
                    val mid = sqrt(lo * hi)
                    if (fits(extents(cameraAt(mid)))) hi = mid else lo = mid
                }
                return hi
            }

            var d = nearestDistance()
            for (iter in 0 until 4) {
                val c = cameraAt(d)
                val e = extents(c) ?: break
                val errX = (e[0] + e[1]) * 0.5 - cxNdc
                val errY = (e[2] + e[3]) * 0.5 - cyNdc
                if (abs(errX) < 0.004 && abs(errY) < 0.004) return c.clamped()
                val shiftX = errX * d * half * safeAspect
                val shiftY = errY * d * half
                px += shiftX * sx + shiftY * ux
                py += shiftY * uy
                pz += shiftX * sz + shiftY * uz
                d = nearestDistance()
            }
            return cameraAt(d.coerceIn(MIN_DISTANCE, MAX_DISTANCE)).clamped()
        }

        internal fun reduceHullPoints(points: List<DoubleArray>): List<DoubleArray> {
            val valid = points.filter { it.size >= 3 && it[0].isFinite() && it[1].isFinite() && it[2].isFinite() }
            if (valid.isEmpty()) return emptyList()
            if (valid.size == 1) {
                val p = valid[0]
                return listOf(
                    doubleArrayOf(p[0] - 8.0, p[1], p[2] - 8.0),
                    doubleArrayOf(p[0] + 8.0, p[1] + 3.0, p[2] + 8.0),
                )
            }
            if (valid.size <= 56) return valid
            var yMin = Double.POSITIVE_INFINITY
            var yMax = Double.NEGATIVE_INFINITY
            for (p in valid) {
                yMin = min(yMin, p[1])
                yMax = max(yMax, p[1])
            }
            val picked = LinkedHashSet<Int>(24)
            val dirs = 24
            for (d in 0 until dirs) {
                val a = 2.0 * PI * d / dirs
                val ca = cos(a)
                val sa = sin(a)
                var bestIdx = 0
                var bestProj = Double.NEGATIVE_INFINITY
                for (i in valid.indices) {
                    val v = valid[i][0] * ca + valid[i][2] * sa
                    if (v > bestProj) {
                        bestProj = v
                        bestIdx = i
                    }
                }
                picked.add(bestIdx)
            }
            val out = ArrayList<DoubleArray>(picked.size * 2)
            for (idx in picked) {
                val p = valid[idx]
                out.add(doubleArrayOf(p[0], yMin, p[2]))
                if (yMax - yMin > 1e-3) out.add(doubleArrayOf(p[0], yMax, p[2]))
            }
            return out
        }

        /**
         * A camera that shows a box of world points (minX, minY, minZ, maxX, maxY, maxZ) whole, keeping yaw and pitch.
         */
        fun framing(
            box: DoubleArray,
            aspect: Double,
            yaw: Double,
            pitch: Double,
            fovDeg: Double = 45.0,
        ): StationCamera {
            val cx = (box[0] + box[3]) / 2
            val cy = (box[1] + box[4]) / 2
            val cz = (box[2] + box[5]) / 2
            val dx = box[3] - box[0]
            val dy = box[4] - box[1]
            val dz = box[5] - box[2]
            val r = max(12.0, sqrt(dx * dx + dy * dy + dz * dz) / 2)
            val half = Math.toRadians(fovDeg) / 2
            val fit = min(half, kotlin.math.atan(tan(half) * min(1.0, aspect)))
            return StationCamera(cx, cy, cz, r / sin(fit) * 1.05, yaw, pitch, fovDeg).clamped()
        }

        /**
         * Smooth camera interpolation along shortest yaw arc and logarithmic zoom distance, with optional parabolic
         * [arcHop] distance lift (0..0.25) for lateral glides across platforms and coaches.
         */
        @JvmOverloads
        fun lerp(a: StationCamera, b: StationCamera, t: Double, arcHop: Double = 0.0): StationCamera {
            val f = t.coerceIn(0.0, 1.0)
            if (f <= 0.0) return a
            if (f >= 1.0) return b
            var dy = b.yaw - a.yaw
            while (dy > PI) dy -= 2 * PI
            while (dy < -PI) dy += 2 * PI
            fun l(x: Double, y: Double) = x + (y - x) * f
            val d0 = a.distance.coerceAtLeast(0.1)
            val d1 = b.distance.coerceAtLeast(0.1)
            val logDist = exp(ln(d0) + (ln(d1) - ln(d0)) * f)
            val hop = 1.0 + arcHop.coerceIn(0.0, 0.3) * 4.0 * f * (1.0 - f)
            return StationCamera(
                targetX = l(a.targetX, b.targetX),
                targetY = l(a.targetY, b.targetY),
                targetZ = l(a.targetZ, b.targetZ),
                distance = logDist * hop,
                yaw = a.yaw + dy * f,
                pitch = l(a.pitch, b.pitch),
                fovDeg = l(a.fovDeg, b.fovDeg),
                firstPerson = b.firstPerson,
            )
        }
    }
}
