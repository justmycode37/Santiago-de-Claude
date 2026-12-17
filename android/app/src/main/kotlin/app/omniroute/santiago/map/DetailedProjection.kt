package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.BuildingCells
import app.omniroute.santiago.terrain.BuildingRules
import kotlin.math.asinh
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.cosh
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.tan

// ---------- The detailed buildings' camera: MapLibre Native's own transform, as a GL matrix ----------
// MapProjection3d (stations, walks, vehicles) projects point by point on the CPU. The buildings need the very same
// transform as one 4×4 matrix a cell, so the GPU projects their millions of corners: built here, in double precision,
// from the same camera numbers (target pixel, zoom, bearing, tilt, field of view, pixel ratio) and the same formulas.
// DetailedProjectionTest checks every corner against MapProjection3d.

private const val RADIUS = 6_378_137.0
private const val METRES_AROUND = 2 * Math.PI * RADIUS
internal fun cityMercX(longitude: Double) = Math.toRadians(longitude) * RADIUS
internal fun cityMercY(latitude: Double) = asinh(tan(Math.toRadians(latitude))) * RADIUS

/** One frame's camera, read on the main thread (MapLibre's camera and target pixel) and drawn on the GL thread. */
internal class CityCamera(
    val width: Int,
    val height: Int,
    val ratio: Double,
    val longitude: Double,
    val latitude: Double,
    val zoom: Double,
    val bearing: Double,
    val tilt: Double,
    val fov: Double,
    val targetX: Double,
    val targetY: Double,
) {
    /** Where the map's middle went and how far in, against another frame's (whether the map moves). */
    fun moved(other: CityCamera?) = other == null || other.longitude != longitude || other.latitude != latitude ||
        other.zoom != zoom
}

/**
 * Metres east and north round an origin on the map's flat ground, true metres at the origin's latitude (Mercator
 * offsets divided by its stretch): exactly what a matrix of the origin (DetailedView.matrix, scale 1) puts in place.
 */
internal class CityOrigin(val longitude: Double, val latitude: Double) {
    private val x0 = cityMercX(longitude)
    private val y0 = cityMercY(latitude)
    val stretch = cosh(y0 / RADIUS)
    fun x(longitude: Double) = (cityMercX(longitude) - x0) / stretch
    fun y(latitude: Double) = (cityMercY(latitude) - y0) / stretch
}

/** The transform of [camera] (MapProjection3d's, see there for why each number is what it is). */
internal class DetailedView(val camera: CityCamera) {
    private val x0 = cityMercX(camera.longitude)
    private val y0 = cityMercY(camera.latitude)
    private val cosB = cos(Math.toRadians(camera.bearing))
    private val sinB = sin(Math.toRadians(camera.bearing))
    private val sinP = sin(Math.toRadians(camera.tilt))
    private val cosP = cos(Math.toRadians(camera.tilt))
    private val field = Math.toRadians(camera.fov.takeIf { it in 1.0..130.0 } ?: 36.86989764584402)
    val focal = 0.5 * ceil(camera.height / camera.ratio) * camera.ratio / tan(field / 2)
    /** Pixels a Mercator metre. */
    val world = 512 * 2.0.pow(camera.zoom) * camera.ratio / METRES_AROUND
    /** Pixels a metre up (MapLibre scales heights by the camera's latitude). */
    val vertical = world * cosh((y0 - focal * sinP * cosB / world) / RADIUS)
    /** The nearest depth (px) anything is drawn at, as MapProjection3d clips. */
    val near = focal * 0.025

    /** Depth (px) of a point given in pixels east, north and up of the target. */
    private fun depth(e: Double, n: Double, u: Double) = focal + sinP * (e * sinB + n * cosB) - cosP * u

    /**
     * The column-major matrix from a mesh's units (metres round [originLon]/[originLat] times [scale]; up included)
     * to clip space, depth mapped from [nearPx] to [farPx]: what [project] does to the same point, as GL does it.
     */
    fun matrix(originLon: Double, originLat: Double, scale: Double, nearPx: Double, farPx: Double, out: FloatArray) {
        val oy = cityMercY(originLat)
        val eo = (cityMercX(originLon) - x0) * world
        val no = (oy - y0) * world
        val kx = scale * cosh(oy / RADIUS) * world
        val ku = scale * vertical
        val w = camera.width.toDouble(); val h = camera.height.toDouble()
        val cx = 2 * camera.targetX / w - 1
        val cy = 1 - 2 * camera.targetY / h
        val fx = 2 * focal / w
        val fy = 2 * focal / h
        val za = (farPx + nearPx) / (farPx - nearPx)
        val zb = -2 * farPx * nearPx / (farPx - nearPx)
        // Each row as a linear form of (east px, north px, up px, 1); the depth D is the w row.
        val dE = sinP * sinB; val dN = sinP * cosB; val dU = -cosP; val d1 = focal
        val rows = arrayOf(
            doubleArrayOf(cx * dE + fx * cosB, cx * dN - fx * sinB, cx * dU, cx * d1),
            doubleArrayOf(cy * dE + fy * cosP * sinB, cy * dN + fy * cosP * cosB, cy * dU + fy * sinP, cy * d1),
            doubleArrayOf(za * dE, za * dN, za * dU, za * d1 + zb),
            doubleArrayOf(dE, dN, dU, d1),
        )
        for (r in 0..3) {
            val f = rows[r]
            out[r] = (f[0] * kx).toFloat()
            out[4 + r] = (f[1] * kx).toFloat()
            out[8 + r] = (f[2] * ku).toFloat()
            out[12 + r] = (f[0] * eo + f[1] * no + f[3]).toFloat()
        }
    }

    /** Screen pixels of a point (metres round the origin, up in metres) into [out]; its depth, or -1 behind the eye. */
    fun project(originLon: Double, originLat: Double, x: Double, y: Double, up: Double, out: DoubleArray): Double {
        val oy = cityMercY(originLat)
        val k = cosh(oy / RADIUS) * world
        val e = (cityMercX(originLon) - x0) * world + x * k
        val n = (oy - y0) * world + y * k
        val u = up * vertical
        val d = depth(e, n, u)
        if (d < near) return -1.0
        val along = e * sinB + n * cosB
        out[0] = camera.targetX + (e * cosB - n * sinB) * focal / d
        out[1] = camera.targetY - (along * cosP + sinP * u) * focal / d
        return d
    }

    /**
     * A mesh's box on the screen: false when it is off the screen (or all behind the eye). Its nearest and farthest
     * depth go into [range] (0, 1) for the depth range of the frame.
     */
    fun box(
        originLon: Double, originLat: Double, minX: Double, minY: Double, maxX: Double, maxY: Double, top: Double,
        range: DoubleArray,
    ): Boolean {
        val oy = cityMercY(originLat)
        val k = cosh(oy / RADIUS) * world
        val eo = (cityMercX(originLon) - x0) * world
        val no = (oy - y0) * world
        var left = 0; var right = 0; var below = 0; var above = 0; var behind = 0
        var lo = Double.POSITIVE_INFINITY; var hi = Double.NEGATIVE_INFINITY
        val w = camera.width; val h = camera.height
        for (i in 0 until 8) {
            val e = eo + (if (i and 1 == 0) minX else maxX) * k
            val n = no + (if (i and 2 == 0) minY else maxY) * k
            val u = (if (i and 4 == 0) 0.0 else top) * vertical
            val d = depth(e, n, u)
            lo = min(lo, d); hi = max(hi, d)
            if (d < near) { behind++; continue }
            val along = e * sinB + n * cosB
            val sx = camera.targetX + (e * cosB - n * sinB) * focal / d
            val sy = camera.targetY - (along * cosP + sinP * u) * focal / d
            if (sx < 0) left++ else if (sx > w) right++
            if (sy < 0) above++ else if (sy > h) below++
        }
        range[0] = lo; range[1] = hi
        if (behind == 8) return false
        if (behind > 0) return true
        return left < 8 && right < 8 && below < 8 && above < 8
    }

    /** Metres from the map's middle to a point, east and north at the origin's scale (round [origin]). */
    fun middleIn(origin: CityOrigin, out: DoubleArray) {
        out[0] = origin.x(camera.longitude)
        out[1] = origin.y(camera.latitude)
    }

    /** The eye in metres round [origin]: east, north (true metres there) and up from the ground. */
    fun eyeIn(origin: CityOrigin, out: DoubleArray) {
        val back = focal * sinP / world // Mercator metres from the target to under the eye
        out[0] = origin.x(camera.longitude) - back * sinB / origin.stretch
        out[1] = origin.y(camera.latitude) - back * cosB / origin.stretch
        out[2] = focal * cosP / vertical
    }
}

/** When the detailed buildings stand and how: the web app's rules (src/app/buildings.ts), shared with the terrain view. */
internal object DetailedRules {
    /** 0–1: nothing flat or zoomed out, all standing tilted 16° from zoom 15.5 (BuildingRules.visibility). */
    fun visibility(zoom: Double, tilt: Double) = BuildingRules.visibility(zoom, tilt)
    /** How far round the map's middle cells are loaded (m). */
    fun radius(zoom: Double, saver: Boolean) = BuildingCells.radius(zoom, saver)
    /** Sunk towards the edge of what is loaded, by its box's distance from the middle (buildings.ts prepare()). */
    fun sink(boxDistance: Double, radius: Double) = 1.0 - ramp(boxDistance, radius * 0.85, radius * 1.1)
    /** How far a cell has risen [sinceMs] after it came; at once with animations off (system setting). */
    fun rise(sinceMs: Long, animate: Boolean): Double {
        if (!animate) return 1.0
        val t = (sinceMs.toDouble() / BuildingRules.RISE_MS).coerceIn(0.0, 1.0)
        return t * t * (3 - 2 * t)
    }
    /** How opaque a cell is as it rises ([rise] 0–1): faint at first, whole from two thirds of the way up. */
    fun arrival(rise: Double) = (0.3 + 1.05 * rise).coerceIn(0.0, 1.0).toFloat()
    /** Smoothstep from [a] to [b]. */
    fun ramp(v: Double, a: Double, b: Double): Double {
        val t = ((v - a) / (b - a)).coerceIn(0.0, 1.0)
        return t * t * (3 - 2 * t)
    }
}

/**
 * Where the detailed buildings stand now, for MapLibre's own block extrusions to step aside: groups of points
 * (longitude, latitude pairs) and the distance (m) round each within which an extruded block is hidden. A cell is
 * covered by a grid of points about 140 m apart, each reaching 0.62 of the spacing (its square, but the corners).
 */
internal class CityHole(val groups: List<Pair<DoubleArray, Double>>) {
    override fun equals(other: Any?) = other is CityHole && other.groups.size == groups.size &&
        groups.indices.all { other.groups[it].second == groups[it].second && other.groups[it].first.contentEquals(groups[it].first) }
    override fun hashCode() = groups.fold(17) { h, g -> h * 31 + g.first.contentHashCode() * 7 + g.second.hashCode() }

    companion object {
        const val SPACING = 140.0
        const val MAX_POINTS = 240

        /** The hole for [cells] (nearest first; the farthest left out beyond MAX_POINTS), or null for none. */
        fun of(cells: List<BuildingCell>): CityHole? {
            if (cells.isEmpty()) return null
            val byRadius = LinkedHashMap<Int, ArrayList<Double>>()
            var points = 0
            for (c in cells) {
                val kx = RADIUS * Math.PI / 180 * cos(Math.toRadians((c.south + c.north) / 2))
                val ky = RADIUS * Math.PI / 180
                val sx = (c.east - c.west) * kx; val sy = (c.north - c.south) * ky
                val k = max(1, ceil(max(sx, sy) / SPACING).toInt())
                if (points + k * k > MAX_POINTS) break
                // (rounded to 5 m, so neighbouring cells of one dataset share a group)
                val reach = (Math.round(0.62 * max(sx, sy) / k / 5.0) * 5).toInt().coerceAtLeast(5)
                val list = byRadius.getOrPut(reach) { ArrayList() }
                for (i in 0 until k) for (j in 0 until k) {
                    list.add(c.west + (c.east - c.west) * (i + 0.5) / k)
                    list.add(c.south + (c.north - c.south) * (j + 0.5) / k)
                }
                points += k * k
            }
            if (points == 0) return null
            return CityHole(byRadius.entries.sortedBy { it.key }.map { it.value.toDoubleArray() to it.key.toDouble() })
        }

        /** How far (m) a point lies outside a cell's box: 0 inside (BuildingCells.distance). */
        fun boxDistance(c: BuildingCell, lon: Double, lat: Double) = BuildingCells.distance(c, lon, lat)
    }
}

/** Kilometre-scale distance between two places (m), for how far the middle moved. */
internal fun cityDistance(lon0: Double, lat0: Double, lon1: Double, lat1: Double): Double {
    val kx = RADIUS * Math.PI / 180 * cos(Math.toRadians((lat0 + lat1) / 2))
    return hypot((lon1 - lon0) * kx, (lat1 - lat0) * RADIUS * Math.PI / 180)
}
