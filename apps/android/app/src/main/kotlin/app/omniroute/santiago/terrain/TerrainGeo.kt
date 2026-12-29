package app.omniroute.santiago.terrain

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sinh
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * Pure geometry for the terrain viewer, free of Android types so it runs in plain JVM tests.
 *
 * World units are Web Mercator metres relative to a fixed origin: x grows east, y grows north, z is height. Mercator
 * stretches lengths by sec(latitude), so a real height h metres is drawn as h · sec(lat) world units to keep slopes
 * true. Heights are never exaggerated.
 */
internal const val EARTH_CIRCUMFERENCE = 40_075_016.685_578_5
internal const val MAX_LATITUDE = 85.051_128_78

/** German abbreviates Ost with O. French and Italian use O for ouest and ovest. */
internal fun terrainDirection(degrees: Int, language: String): String {
    val index = ((Math.floorMod(degrees, 360) + 22) / 45) % 8
    val label =
        when (index) {
            0 -> "N"
            1 -> "NE"
            2 -> "E"
            3 -> "SE"
            4 -> "S"
            5 -> "SW"
            6 -> "W"
            else -> "NW"
        }
    return when (language.substringBefore('-')) {
        "de" -> label.replace('E', 'O')
        "fr",
        "it" -> label.replace('W', 'O')
        else -> label
    }
}

/** MapLibre's camera: a 512 dp world at zoom 0 and a vertical field of view of about 36.87°. */
internal const val WORLD_TILE_DP = 512.0
internal const val FIELD_OF_VIEW_DEG = 36.869_897_645_844_02
internal const val MIN_ZOOM = 3.0
internal const val MAX_ZOOM = 17.5
internal const val MIN_PITCH = 0.0
internal const val MAX_PITCH = 72.0

internal object Mercator {
    fun x01(lon: Double) = (lon + 180.0) / 360.0

    fun y01(lat: Double): Double {
        val phi = lat.coerceIn(-MAX_LATITUDE, MAX_LATITUDE) * PI / 180.0
        return (1.0 - ln(tan(phi) + 1.0 / cos(phi)) / PI) / 2.0
    }

    fun lon(x01: Double) = x01 * 360.0 - 180.0

    fun lat(y01: Double) = atan(sinh(PI * (1.0 - 2.0 * y01))) * 180.0 / PI

    /** World units per real metre at this latitude. */
    fun stretch(lat: Double) = 1.0 / cos(lat.coerceIn(-MAX_LATITUDE, MAX_LATITUDE) * PI / 180.0)
}

/** Converts between latitude/longitude, normalized Mercator [0, 1] and world metres around [originLat], [originLon]. */
internal class WorldFrame(val originLat: Double, val originLon: Double) {
    val ox = Mercator.x01(originLon)
    val oy = Mercator.y01(originLat)

    fun x(lon: Double) = (Mercator.x01(lon) - ox) * EARTH_CIRCUMFERENCE

    fun y(lat: Double) = (oy - Mercator.y01(lat)) * EARTH_CIRCUMFERENCE

    fun x01(worldX: Double) = ox + worldX / EARTH_CIRCUMFERENCE

    fun y01(worldY: Double) = oy - worldY / EARTH_CIRCUMFERENCE

    fun lon(worldX: Double) = Mercator.lon(x01(worldX))

    fun lat(worldY: Double) = Mercator.lat(y01(worldY))

    /** World z of a real height at this world y. */
    fun z(heightMetres: Double, worldY: Double) = heightMetres * Mercator.stretch(lat(worldY))

    fun height(worldZ: Double, worldY: Double) = worldZ / Mercator.stretch(lat(worldY))
}

/** A slippy-map tile address; x and y are wrapped or clamped by [TileMath.tile]. */
internal data class TileXY(val z: Int, val x: Int, val y: Int) {
    val valid
        get() = z in 0..22 && x in 0 until (1 shl z) && y in 0 until (1 shl z)

    /** The tile at [zoom] (≤ z) that contains this one. */
    fun parent(zoom: Int): TileXY {
        require(zoom in 0..z)
        val shift = z - zoom
        return TileXY(zoom, x shr shift, y shr shift)
    }
}

internal object TileMath {
    fun tile(x01: Double, y01: Double, z: Int): TileXY {
        val n = 1 shl z
        val x = floor(x01 * n).toInt().coerceIn(0, n - 1)
        val y = floor(y01 * n).toInt().coerceIn(0, n - 1)
        return TileXY(z, x, y)
    }

    /** West, north, east, south edges of a tile in world units. */
    fun bounds(t: TileXY, frame: WorldFrame): DoubleArray {
        val n = (1 shl t.z).toDouble()
        val west = (t.x / n - frame.ox) * EARTH_CIRCUMFERENCE
        val east = ((t.x + 1) / n - frame.ox) * EARTH_CIRCUMFERENCE
        val north = (frame.oy - t.y / n) * EARTH_CIRCUMFERENCE
        val south = (frame.oy - (t.y + 1) / n) * EARTH_CIRCUMFERENCE
        return doubleArrayOf(west, north, east, south)
    }

    fun size(z: Int) = EARTH_CIRCUMFERENCE / (1 shl z)

    /**
     * A square of (2·radius+1)² tiles (the fallback when the view has no ground footprint) at [z] around the camera
     * target, pushed forward when tilted so fewer tiles lie behind the camera. Nearest first.
     */
    fun around(
        frame: WorldFrame,
        centerX: Double,
        centerY: Double,
        z: Int,
        radius: Int,
        bearingDeg: Double,
        pitchDeg: Double,
    ): List<TileXY> {
        val forward = radius * 0.55 * sin(pitchDeg.coerceIn(0.0, 90.0) * PI / 180.0) * size(z)
        val b = bearingDeg * PI / 180.0
        val cx = centerX + sin(b) * forward
        val cy = centerY + cos(b) * forward
        val mid = tile(frame.x01(cx), frame.y01(cy), z)
        val n = 1 shl z
        val out = ArrayList<TileXY>()
        for (dy in -radius..radius) for (dx in -radius..radius) {
            val x = mid.x + dx
            val y = mid.y + dy
            if (x in 0 until n && y in 0 until n) out += TileXY(z, x, y)
        }
        val tx = frame.x01(centerX) * n
        val ty = frame.y01(centerY) * n
        return out.sortedBy { (it.x + 0.5 - tx).let { d -> d * d } + (it.y + 0.5 - ty).let { d -> d * d } }
    }
}

/** Decoded elevation: [size]² real heights in metres, pixel-centre sampled, row 0 at the north edge. */
internal class DemTile(val tile: TileXY, val size: Int, val heights: FloatArray) {
    init {
        require(size >= 2 && heights.size == size * size)
    }

    val bytes
        get() = heights.size * 4L

    /** Bilinear height at tile-local [u] (west→east) and [v] (north→south), both in 0..1. */
    fun sample(u: Double, v: Double): Double {
        val px = (u * size - 0.5).coerceIn(0.0, size - 1.0)
        val py = (v * size - 0.5).coerceIn(0.0, size - 1.0)
        val x0 = min(px.toInt(), size - 2)
        val y0 = min(py.toInt(), size - 2)
        val fx = px - x0
        val fy = py - y0
        val i = y0 * size + x0
        val top = heights[i] * (1 - fx) + heights[i + 1] * fx
        val bottom = heights[i + size] * (1 - fx) + heights[i + size + 1] * fx
        return top * (1 - fy) + bottom * fy
    }
}

/** Mapterhorn's Terrarium encoding: height = R·256 + G + B/256 − 32768 metres. */
internal object Terrarium {
    const val MIN_HEIGHT = -11_500.0
    const val MAX_HEIGHT = 9_000.0

    fun height(argb: Int): Double {
        val r = (argb ushr 16) and 0xff
        val g = (argb ushr 8) and 0xff
        val b = argb and 0xff
        return r * 256.0 + g + b / 256.0 - 32_768.0
    }

    /**
     * Decodes [width]×[height] ARGB pixels into a [DemTile] with at most [maxSize]² samples, box averaging when it
     * shrinks. A tile with any transparent pixel or impossible height is refused rather than patched, so the viewer
     * never draws a height that is not in the data.
     */
    fun decode(tile: TileXY, pixels: IntArray, width: Int, height: Int, maxSize: Int): DemTile {
        require(width == height && width >= 2 && pixels.size >= width * height) { "Elevation tile is not square" }
        var size = width
        while (size > maxSize && size % 2 == 0) size /= 2
        val factor = width / size
        val out = FloatArray(size * size)
        for (row in 0 until size) for (col in 0 until size) {
            var sum = 0.0
            for (dy in 0 until factor) for (dx in 0 until factor) {
                val p = pixels[(row * factor + dy) * width + col * factor + dx]
                require((p ushr 24) == 0xff) { "Elevation tile has missing pixels" }
                val h = height(p)
                require(h in MIN_HEIGHT..MAX_HEIGHT) { "Elevation out of range" }
                sum += h
            }
            out[row * size + col] = (sum / (factor * factor)).toFloat()
        }
        return DemTile(tile, size, out)
    }
}

internal data class HeightSample(val metres: Double, val zoom: Int)

/** Finds the best loaded height at a world point: the finest of [maxZoom] down to [maxZoom] − [fallback]. */
internal class HeightField(val frame: WorldFrame, private val lookup: (TileXY) -> DemTile?) {
    fun metres(worldX: Double, worldY: Double, maxZoom: Int, fallback: Int = 5): Double? {
        val x01 = frame.x01(worldX)
        val y01 = frame.y01(worldY)
        if (x01 !in 0.0..1.0 || y01 !in 0.0..1.0) return null
        for (z in maxZoom downTo max(0, maxZoom - fallback)) {
            val t = TileMath.tile(x01, y01, z)
            val dem = lookup(t) ?: continue
            val n = (1 shl z).toDouble()
            return dem.sample(x01 * n - t.x, y01 * n - t.y)
        }
        return null
    }

    /** Like [metres], also telling which elevation zoom answered, so figures can say how fine their data was. */
    fun sample(worldX: Double, worldY: Double, maxZoom: Int, fallback: Int = 5): HeightSample? {
        val x01 = frame.x01(worldX)
        val y01 = frame.y01(worldY)
        if (x01 !in 0.0..1.0 || y01 !in 0.0..1.0) return null
        for (z in maxZoom downTo max(0, maxZoom - fallback)) {
            val t = TileMath.tile(x01, y01, z)
            val dem = lookup(t) ?: continue
            val n = (1 shl z).toDouble()
            return HeightSample(dem.sample(x01 * n - t.x, y01 * n - t.y), z)
        }
        return null
    }

    fun worldZ(worldX: Double, worldY: Double, maxZoom: Int): Double? =
        metres(worldX, worldY, maxZoom)?.let { frame.z(it, worldY) }
}

/**
 * The orbit camera: looks at a ground [target] from [pitchDeg] off vertical, heading [bearingDeg] clockwise from north.
 */
internal data class TerrainCamera(
    val targetX: Double,
    val targetY: Double,
    val targetZ: Double,
    val zoom: Double,
    val pitchDeg: Double,
    val bearingDeg: Double,
) {
    /** World units per dp at the target. */
    val unitsPerDp
        get() = EARTH_CIRCUMFERENCE / (WORLD_TILE_DP * 2.0.pow(zoom))

    fun distance(heightDp: Double) = heightDp * unitsPerDp / 2.0 / tan(FIELD_OF_VIEW_DEG * PI / 360.0)

    fun eye(heightDp: Double): DoubleArray {
        val d = distance(heightDp)
        val p = pitchDeg * PI / 180.0
        val b = bearingDeg * PI / 180.0
        return doubleArrayOf(targetX - d * sin(p) * sin(b), targetY - d * sin(p) * cos(b), targetZ + d * cos(p))
    }

    /** Column-major view-projection matrix for a viewport of [widthPx]×[heightPx] at [density] px per dp. */
    fun viewProjection(widthPx: Int, heightPx: Int, density: Float): DoubleArray {
        val hDp = max(1.0, heightPx / density.toDouble())
        val d = distance(hDp)
        val p = pitchDeg * PI / 180.0
        val b = bearingDeg * PI / 180.0
        val eye = eye(hDp)
        val forward = doubleArrayOf(sin(p) * sin(b), sin(p) * cos(b), -cos(p))
        val up = doubleArrayOf(cos(p) * sin(b), cos(p) * cos(b), sin(p))
        val near = d * 0.05
        val far = d * 30.0
        val proj = Mat4.perspective(FIELD_OF_VIEW_DEG, max(1, widthPx).toDouble() / max(1, heightPx), near, far)
        return Mat4.multiply(proj, Mat4.lookAt(eye, forward, up))
    }

    fun withTarget(x: Double, y: Double) = copy(targetX = x, targetY = y)

    fun zoomBy(delta: Double) = copy(zoom = (zoom + delta).coerceIn(MIN_ZOOM, MAX_ZOOM))

    fun tiltBy(delta: Double) = copy(pitchDeg = (pitchDeg + delta).coerceIn(MIN_PITCH, MAX_PITCH))

    fun rotateBy(delta: Double) = copy(bearingDeg = normalizeBearing(bearingDeg + delta))

    /** Moves the target so the ground follows a finger drag of [dxDp], [dyDp]. */
    fun panBy(dxDp: Double, dyDp: Double): TerrainCamera {
        val u = unitsPerDp
        // A tilted view foreshortens vertical drags; stretch them, but not without bound.
        val stretch = 1.0 / max(0.35, cos(pitchDeg * PI / 180.0))
        val b = bearingDeg * PI / 180.0
        val right = -dxDp * u
        val ahead = dyDp * u * stretch
        return withTarget(targetX + right * cos(b) + ahead * sin(b), targetY - right * sin(b) + ahead * cos(b))
    }

    /**
     * Lowers the tilt until the eye clears the ground below it by a margin, so the camera never sits inside a mountain.
     */
    fun clearOfGround(heightDp: Double, ground: (Double, Double) -> Double?): TerrainCamera {
        var cam = this
        repeat(40) {
            val eye = cam.eye(heightDp)
            val g = ground(eye[0], eye[1]) ?: return cam
            val margin = max(20.0, cam.distance(heightDp) * 0.04)
            if (eye[2] >= g + margin || cam.pitchDeg <= 0.0) return cam
            cam = cam.copy(pitchDeg = max(0.0, cam.pitchDeg - 2.0))
        }
        return cam
    }

    companion object {
        fun normalizeBearing(value: Double): Double {
            val v = value % 360.0
            return if (v < 0) v + 360.0 else v
        }
    }
}

internal object Mat4 {
    fun identity() =
        DoubleArray(16).also {
            it[0] = 1.0
            it[5] = 1.0
            it[10] = 1.0
            it[15] = 1.0
        }

    fun multiply(a: DoubleArray, b: DoubleArray): DoubleArray {
        val out = DoubleArray(16)
        for (col in 0..3) for (row in 0..3) {
            var s = 0.0
            for (k in 0..3) s += a[k * 4 + row] * b[col * 4 + k]
            out[col * 4 + row] = s
        }
        return out
    }

    fun perspective(fovYDeg: Double, aspect: Double, near: Double, far: Double): DoubleArray {
        val f = 1.0 / tan(fovYDeg * PI / 360.0)
        val out = DoubleArray(16)
        out[0] = f / aspect
        out[5] = f
        out[10] = (far + near) / (near - far)
        out[11] = -1.0
        out[14] = 2.0 * far * near / (near - far)
        return out
    }

    fun lookAt(eye: DoubleArray, forward: DoubleArray, up: DoubleArray): DoubleArray {
        val f = normalize(forward)
        val s = normalize(cross(f, up))
        val u = cross(s, f)
        val out = identity()
        out[0] = s[0]
        out[4] = s[1]
        out[8] = s[2]
        out[1] = u[0]
        out[5] = u[1]
        out[9] = u[2]
        out[2] = -f[0]
        out[6] = -f[1]
        out[10] = -f[2]
        out[12] = -(s[0] * eye[0] + s[1] * eye[1] + s[2] * eye[2])
        out[13] = -(u[0] * eye[0] + u[1] * eye[1] + u[2] * eye[2])
        out[14] = f[0] * eye[0] + f[1] * eye[1] + f[2] * eye[2]
        return out
    }

    fun invert(m: DoubleArray): DoubleArray? {
        val inv = DoubleArray(16)
        inv[0] =
            m[5] * m[10] * m[15] - m[5] * m[11] * m[14] - m[9] * m[6] * m[15] +
                m[9] * m[7] * m[14] +
                m[13] * m[6] * m[11] - m[13] * m[7] * m[10]
        inv[4] =
            -m[4] * m[10] * m[15] + m[4] * m[11] * m[14] + m[8] * m[6] * m[15] -
                m[8] * m[7] * m[14] -
                m[12] * m[6] * m[11] + m[12] * m[7] * m[10]
        inv[8] =
            m[4] * m[9] * m[15] - m[4] * m[11] * m[13] - m[8] * m[5] * m[15] +
                m[8] * m[7] * m[13] +
                m[12] * m[5] * m[11] - m[12] * m[7] * m[9]
        inv[12] =
            -m[4] * m[9] * m[14] + m[4] * m[10] * m[13] + m[8] * m[5] * m[14] -
                m[8] * m[6] * m[13] -
                m[12] * m[5] * m[10] + m[12] * m[6] * m[9]
        inv[1] =
            -m[1] * m[10] * m[15] + m[1] * m[11] * m[14] + m[9] * m[2] * m[15] -
                m[9] * m[3] * m[14] -
                m[13] * m[2] * m[11] + m[13] * m[3] * m[10]
        inv[5] =
            m[0] * m[10] * m[15] - m[0] * m[11] * m[14] - m[8] * m[2] * m[15] +
                m[8] * m[3] * m[14] +
                m[12] * m[2] * m[11] - m[12] * m[3] * m[10]
        inv[9] =
            -m[0] * m[9] * m[15] + m[0] * m[11] * m[13] + m[8] * m[1] * m[15] -
                m[8] * m[3] * m[13] -
                m[12] * m[1] * m[11] + m[12] * m[3] * m[9]
        inv[13] =
            m[0] * m[9] * m[14] - m[0] * m[10] * m[13] - m[8] * m[1] * m[14] +
                m[8] * m[2] * m[13] +
                m[12] * m[1] * m[10] - m[12] * m[2] * m[9]
        inv[2] =
            m[1] * m[6] * m[15] - m[1] * m[7] * m[14] - m[5] * m[2] * m[15] +
                m[5] * m[3] * m[14] +
                m[13] * m[2] * m[7] - m[13] * m[3] * m[6]
        inv[6] =
            -m[0] * m[6] * m[15] + m[0] * m[7] * m[14] + m[4] * m[2] * m[15] -
                m[4] * m[3] * m[14] -
                m[12] * m[2] * m[7] + m[12] * m[3] * m[6]
        inv[10] =
            m[0] * m[5] * m[15] - m[0] * m[7] * m[13] - m[4] * m[1] * m[15] +
                m[4] * m[3] * m[13] +
                m[12] * m[1] * m[7] - m[12] * m[3] * m[5]
        inv[14] =
            -m[0] * m[5] * m[14] + m[0] * m[6] * m[13] + m[4] * m[1] * m[14] -
                m[4] * m[2] * m[13] -
                m[12] * m[1] * m[6] + m[12] * m[2] * m[5]
        inv[3] =
            -m[1] * m[6] * m[11] + m[1] * m[7] * m[10] + m[5] * m[2] * m[11] -
                m[5] * m[3] * m[10] -
                m[9] * m[2] * m[7] + m[9] * m[3] * m[6]
        inv[7] =
            m[0] * m[6] * m[11] - m[0] * m[7] * m[10] - m[4] * m[2] * m[11] + m[4] * m[3] * m[10] + m[8] * m[2] * m[7] -
                m[8] * m[3] * m[6]
        inv[11] =
            -m[0] * m[5] * m[11] + m[0] * m[7] * m[9] + m[4] * m[1] * m[11] - m[4] * m[3] * m[9] - m[8] * m[1] * m[7] +
                m[8] * m[3] * m[5]
        inv[15] =
            m[0] * m[5] * m[10] - m[0] * m[6] * m[9] - m[4] * m[1] * m[10] + m[4] * m[2] * m[9] + m[8] * m[1] * m[6] -
                m[8] * m[2] * m[5]
        val det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12]
        if (abs(det) < 1e-300 || !det.isFinite()) return null
        for (i in 0..15) inv[i] /= det
        return inv
    }

    fun toFloat(m: DoubleArray) = FloatArray(16) { m[it].toFloat() }

    private fun cross(a: DoubleArray, b: DoubleArray) =
        doubleArrayOf(a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])

    private fun normalize(v: DoubleArray): DoubleArray {
        val l = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])
        return if (l == 0.0) v else doubleArrayOf(v[0] / l, v[1] / l, v[2] / l)
    }
}

/** Projects world points to screen pixels (x right, y down) and casts screen points back to the ground. */
internal class Projector(private val matrix: DoubleArray, val widthPx: Int, val heightPx: Int) {
    private val inverse = Mat4.invert(matrix)

    /** Screen pixel and depth (−1..1), or null behind the camera or outside the depth range. */
    fun project(x: Double, y: Double, z: Double): DoubleArray? {
        val m = matrix
        val cx = m[0] * x + m[4] * y + m[8] * z + m[12]
        val cy = m[1] * x + m[5] * y + m[9] * z + m[13]
        val cz = m[2] * x + m[6] * y + m[10] * z + m[14]
        val cw = m[3] * x + m[7] * y + m[11] * z + m[15]
        if (cw <= 1e-9) return null
        val nz = cz / cw
        if (nz !in -1.0..1.0) return null
        return doubleArrayOf((cx / cw + 1) / 2 * widthPx, (1 - cy / cw) / 2 * heightPx, nz)
    }

    /** Where the ray through a screen pixel meets the horizontal plane z = [planeZ], or null if it misses. */
    fun ground(px: Double, py: Double, planeZ: Double): DoubleArray? {
        val inv = inverse ?: return null
        val nx = px / widthPx * 2 - 1
        val ny = 1 - py / heightPx * 2
        fun unproject(nz: Double): DoubleArray? {
            val x = inv[0] * nx + inv[4] * ny + inv[8] * nz + inv[12]
            val y = inv[1] * nx + inv[5] * ny + inv[9] * nz + inv[13]
            val z = inv[2] * nx + inv[6] * ny + inv[10] * nz + inv[14]
            val w = inv[3] * nx + inv[7] * ny + inv[11] * nz + inv[15]
            if (abs(w) < 1e-12) return null
            return doubleArrayOf(x / w, y / w, z / w)
        }
        val a = unproject(-1.0) ?: return null
        val b = unproject(1.0) ?: return null
        val dz = b[2] - a[2]
        if (abs(dz) < 1e-9) return null
        val t = (planeZ - a[2]) / dz
        if (t < 0) return null
        return doubleArrayOf(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, planeZ)
    }
}

internal data class ScaleBar(val metres: Double, val widthDp: Double, val label: String)

internal object TerrainScale {
    /** The longest 1·2·5·10ⁿ distance that fits in [maxDp] at [metresPerDp]. */
    fun bar(metresPerDp: Double, maxDp: Double = 96.0): ScaleBar? {
        if (!metresPerDp.isFinite() || metresPerDp <= 0) return null
        val max = metresPerDp * maxDp
        val exp = floor(log10(max))
        val base = 10.0.pow(exp)
        val step = listOf(5.0, 2.0, 1.0).first { it * base <= max }
        val metres = step * base
        return ScaleBar(metres, metres / metresPerDp, distanceLabel(metres))
    }

    fun distanceLabel(metres: Double): String =
        when {
            metres >= 10_000 -> "${(metres / 1000).roundToInt()} km"
            metres >= 1000 -> {
                val km = metres / 1000
                if (abs(km - km.toLong()) < 1e-9) "${km.toLong()} km"
                else String.format(java.util.Locale.ROOT, "%.1f km", km)
            }
            else -> "${metres.roundToInt()} m"
        }

    fun metresPerDp(camera: TerrainCamera, frame: WorldFrame) =
        camera.unitsPerDp / Mercator.stretch(frame.lat(camera.targetY))

    /** The 256 px imagery level that draws about one tile pixel per screen dp at [zoom]. */
    fun imageryZoom(zoom: Double, maxZoom: Int) = (floor(zoom + 1.0 + 0.35).toInt()).coerceIn(2, maxZoom)

    /** Mapterhorn's 512 px tiles: two levels coarser still gives over 100 samples across each drawn tile. */
    fun demZoom(imageryZoom: Int) = (imageryZoom - 2).coerceIn(0, 13)

    /**
     * The zoom that fits world extents [width]×[height] (units) in a viewport of [viewWidthDp]×[viewHeightDp] with
     * [padding] (fraction) to spare; a tilted view shows more ground, so it backs off a little.
     */
    fun fitZoom(
        width: Double,
        height: Double,
        viewWidthDp: Double,
        viewHeightDp: Double,
        pitchDeg: Double,
        padding: Double = 0.18,
    ): Double {
        val usable = 1.0 - 2 * padding
        val perDp = max(width / max(1.0, viewWidthDp * usable), height / max(1.0, viewHeightDp * usable))
        if (perDp <= 0 || !perDp.isFinite()) return 15.0
        val zoom = log2(EARTH_CIRCUMFERENCE / (WORLD_TILE_DP * perDp)) - 0.6 * sin(pitchDeg * PI / 180.0)
        return zoom.coerceIn(MIN_ZOOM, 16.0)
    }

    /** Exponential ease toward [target] for smooth target height changes. */
    fun ease(current: Double, target: Double, rate: Double) = current + (target - current) * (1 - exp(-rate))
}
