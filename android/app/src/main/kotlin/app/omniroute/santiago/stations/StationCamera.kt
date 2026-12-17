package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * An orbit camera round a target, in world coordinates: x = east, y = up (metres × the view's stretch), z = south
 * (so a model point (x, y, height) is at (x, height × stretch, −y)). [yaw] turns round the vertical (0 = looking north),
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
        return doubleArrayOf(targetX + distance * cp * sin(yaw), targetY + distance * sin(pitch), targetZ + distance * cp * cos(yaw))
    }

    fun viewProjection(width: Float, height: Float): FloatArray {
        val e = eye()
        val near = if (firstPerson) 0.1 else max(0.5, distance / 200)
        val far = if (firstPerson) StationFirstPerson.FOG_FAR + 60 else distance * 6 + 2000
        val proj = perspective(fovDeg, (width / max(1f, height)).toDouble(), near, far)
        val view = lookAt(e[0], e[1], e[2], targetX, targetY, targetZ)
        return multiply(proj, view)
    }

    /** Clamped to what reads: pitch 8°…89°, distance 15 m…3 km. */
    fun clamped(): StationCamera =
        if (firstPerson) copy(pitch = pitch.coerceIn(-POV_PITCH, POV_PITCH))
        else copy(pitch = pitch.coerceIn(MIN_PITCH, MAX_PITCH), distance = distance.coerceIn(15.0, 3000.0))

    /** First person: turns the view round the eye (the eye stays where it is). */
    fun lookedAround(dYaw: Double, dPitch: Double): StationCamera {
        val e = eye()
        val y = yaw + dYaw
        val p = (pitch + dPitch).coerceIn(-POV_PITCH, POV_PITCH)
        val cp = cos(p)
        return copy(targetX = e[0] - distance * cp * sin(y), targetY = e[1] - distance * sin(p), targetZ = e[2] - distance * cp * cos(y), yaw = y, pitch = p)
    }

    /** Moves the target in the ground plane by screen-ish metres (dx right, dy forward). */
    fun panned(dxMetres: Double, dyMetres: Double): StationCamera {
        // right = (cos yaw, 0, −sin yaw); forward (into the screen, on the ground) = (−sin yaw, 0, −cos yaw)
        val c = cos(yaw); val s = sin(yaw)
        return copy(targetX = targetX + dxMetres * c - dyMetres * s, targetZ = targetZ - dxMetres * s - dyMetres * c)
    }

    /** Unit horizontal look vector in model plan (x = east, y = north; inverse of `atan2(-look.x, look.y)`). */
    fun planLookDirection(): XY = XY(-sin(yaw), cos(yaw))

    companion object {
        const val MIN_PITCH = 0.14
        const val MAX_PITCH = 1.553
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
            var fx = cx - ex; var fy = cy - ey; var fz = cz - ez
            val fl = sqrt(fx * fx + fy * fy + fz * fz).takeIf { it > 1e-9 } ?: 1.0
            fx /= fl; fy /= fl; fz /= fl
            // up = +y; s = f × up
            var sx = -fz; var sy = 0.0; var sz = fx
            val sl = sqrt(sx * sx + sz * sz)
            if (sl < 1e-9) { sx = 1.0; sz = 0.0 } else { sx /= sl; sz /= sl }
            // u = s × f
            val ux = sy * fz - sz * fy; val uy = sz * fx - sx * fz; val uz = sx * fy - sy * fx
            val m = FloatArray(16)
            m[0] = sx.toFloat(); m[4] = sy.toFloat(); m[8] = sz.toFloat()
            m[1] = ux.toFloat(); m[5] = uy.toFloat(); m[9] = uz.toFloat()
            m[2] = (-fx).toFloat(); m[6] = (-fy).toFloat(); m[10] = (-fz).toFloat()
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
        fun project(m: FloatArray, x: Float, y: Float, z: Float, width: Float, height: Float): FloatArray? {
            val cx = m[0] * x + m[4] * y + m[8] * z + m[12]
            val cy = m[1] * x + m[5] * y + m[9] * z + m[13]
            val cz = m[2] * x + m[6] * y + m[10] * z + m[14]
            val cw = m[3] * x + m[7] * y + m[11] * z + m[15]
            if (cw <= 1e-4f) return null
            val nx = cx / cw; val ny = cy / cw; val nz = cz / cw
            return floatArrayOf((nx + 1) / 2 * width, (1 - ny) / 2 * height, (nz + 1) / 2)
        }

        /**
         * A camera that fills the view with a box of world points (as [framing]) at this yaw and pitch, fitted to the
         * box's corners rather than the sphere round it: the box's projection reaches [margin] (a share of the half view)
         * from the nearer pair of edges and is centred. [bottomShare]: a share of the view's height kept free at the
         * bottom (for cards over the view).
         */
        fun fitting(box: DoubleArray, aspect: Double, yaw: Double, pitch: Double, fovDeg: Double = 45.0, margin: Double = 0.1, bottomShare: Double = 0.0): StationCamera {
            val cx = (box[0] + box[3]) / 2; val cy = (box[1] + box[4]) / 2; val cz = (box[2] + box[5]) / 2
            val w = 1000f; val h = (1000 / aspect.coerceIn(0.1, 10.0)).toFloat()
            val lim = 1 - margin.coerceIn(0.0, 0.45)
            val bottom = -1 + 2 * bottomShare.coerceIn(0.0, 0.5)
            fun extents(c: StationCamera): DoubleArray? {
                val m = c.viewProjection(w, h)
                var x0 = 1e9; var x1 = -1e9; var y0 = 1e9; var y1 = -1e9
                for (i in 0 until 8) {
                    val x = if (i and 1 == 0) box[0] else box[3]
                    val y = if (i and 2 == 0) box[1] else box[4]
                    val z = if (i and 4 == 0) box[2] else box[5]
                    val p = project(m, x.toFloat(), y.toFloat(), z.toFloat(), w, h) ?: return null
                    val nx = p[0] / w * 2 - 1; val ny = 1 - p[1] / h * 2
                    x0 = min(x0, nx.toDouble()); x1 = max(x1, nx.toDouble()); y0 = min(y0, ny.toDouble()); y1 = max(y1, ny.toDouble())
                }
                return doubleArrayOf(x0, x1, y0, y1)
            }
            fun fits(e: DoubleArray?) = e != null && e[0] >= -lim && e[1] <= lim && e[2] >= bottom + (1 - lim) && e[3] <= lim
            var c = StationCamera(cx, cy, cz, 300.0, yaw, pitch, fovDeg)
            val half = tan(Math.toRadians(fovDeg) / 2)
            fun nearest(c: StationCamera): StationCamera {
                var lo = 1.0; var hi = 20000.0
                repeat(40) {
                    val mid = sqrt(lo * hi)
                    if (fits(extents(c.copy(distance = mid)))) hi = mid else lo = mid
                }
                return c.copy(distance = hi)
            }
            for (i in 0 until 4) {
                c = nearest(c)
                // centre the box's projection in the free part of the view: pan by the offset, in metres at the target
                val e = extents(c) ?: break
                val mx = (e[0] + e[1]) / 2; val my = (e[2] + e[3]) / 2 - (bottom + 1) / 2
                if (abs(mx) < 0.01 && abs(my) < 0.01) return c.clamped()
                c = c.panned(mx * c.distance * half * aspect, my * c.distance * half / max(0.2, sin(pitch)))
            }
            return nearest(c).clamped()
        }

        /** A camera that shows a box of world points (minX, minY, minZ, maxX, maxY, maxZ) whole, keeping yaw and pitch. */
        fun framing(box: DoubleArray, aspect: Double, yaw: Double, pitch: Double, fovDeg: Double = 45.0): StationCamera {
            val cx = (box[0] + box[3]) / 2; val cy = (box[1] + box[4]) / 2; val cz = (box[2] + box[5]) / 2
            val dx = box[3] - box[0]; val dy = box[4] - box[1]; val dz = box[5] - box[2]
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
