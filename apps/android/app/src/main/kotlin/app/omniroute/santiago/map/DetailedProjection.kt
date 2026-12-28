package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.BuildingCells
import app.omniroute.santiago.terrain.BuildingRules
import kotlin.math.abs
import kotlin.math.asinh
import kotlin.math.cos
import kotlin.math.cosh
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.tan

// ---------- The detailed buildings' camera: MapLibre's own frame ----------
// The buildings are drawn inside MapLibre's frame (rendering/MapLayerBridge.kt) with the projection matrix MapLibre
// hands the layer, so nothing here models its camera: CityView only places a mesh's origin in MapLibre's world
// pixels and keeps the sums in double precision, which a float matrix of world pixels alone could not.
// DetailedProjectionTest checks its corners against MapProjection3d (the markers' projection).

private const val RADIUS = 6_378_137.0
private const val METRES_AROUND = 2 * Math.PI * RADIUS

internal fun cityMercX(longitude: Double) = Math.toRadians(longitude) * RADIUS

internal fun cityMercY(latitude: Double) = asinh(tan(Math.toRadians(latitude))) * RADIUS

/**
 * Metres east and north round an origin on the map's flat ground, true metres at the origin's latitude (Mercator
 * offsets divided by its stretch): exactly what a matrix of the origin (CityView.matrix, scale 1) puts in place.
 */
internal class CityOrigin(val longitude: Double, val latitude: Double) {
    private val x0 = cityMercX(longitude)
    private val y0 = cityMercY(latitude)
    val stretch = cosh(y0 / RADIUS)

    fun x(longitude: Double) = (cityMercX(longitude) - x0) / stretch

    fun y(latitude: Double) = (cityMercY(latitude) - y0) / stretch
}

/**
 * One frame of the map as MapLibre draws it: its projection from world pixels (x east, y south from the world's
 * north-west corner at this zoom, z metres up) to clip space, column-major, and where its middle is. Sizes and depths
 * are MapLibre's logical pixels. Made once and [set] every frame on the render thread.
 */
internal class CityView {
    private val p = DoubleArray(16)
    private val m = DoubleArray(16)
    var longitude = 0.0
        private set

    var latitude = 0.0
        private set

    var zoom = 0.0
        private set

    var tilt = 0.0
        private set

    /** World pixels a Mercator metre. */
    var world = 0.0
        private set

    /** The nearest depth (px) anything is drawn at, as MapProjection3d clips. */
    var near = 0.0
        private set

    private var size = 0.0

    /**
     * [projection]: 16 doubles from [offset]; [height] in logical pixels and [fieldOfView] in radians give the eye's
     * distance.
     */
    fun set(
        projection: DoubleArray,
        offset: Int,
        longitude: Double,
        latitude: Double,
        zoom: Double,
        tilt: Double,
        height: Double,
        fieldOfView: Double,
    ) {
        System.arraycopy(projection, offset, p, 0, 16)
        this.longitude = longitude
        this.latitude = latitude
        this.zoom = zoom
        this.tilt = tilt
        size = 512 * 2.0.pow(zoom)
        world = size / METRES_AROUND
        val field = fieldOfView.takeIf { it in 0.02..2.3 } ?: 0.6435011087932844
        near = 0.5 * height / tan(field / 2) * 0.025
    }

    /** Mesh units to clip space in doubles (into [m]): the origin's world pixel, then east, south and up scales. */
    private fun compose(originLon: Double, originLat: Double, horizontal: Double, vertical: Double) {
        val x0 = (originLon + 180.0) / 360.0 * size
        val y0 = (0.5 - cityMercY(originLat) / METRES_AROUND) * size
        for (r in 0..3) {
            m[r] = p[r] * horizontal
            m[4 + r] = -p[4 + r] * horizontal
            m[8 + r] = p[8 + r] * vertical
            m[12 + r] = p[r] * x0 + p[4 + r] * y0 + p[12 + r]
        }
    }

    /**
     * The column-major matrix from a mesh's units to clip space, depth mapped from [nearPx] to [farPx]. A mesh in true
     * metres round its origin times [scale] (the buildings; up included), or with [mercator] in Web Mercator metres
     * east and north and plain metres up (the stations, StationFrame).
     */
    fun matrix(
        originLon: Double,
        originLat: Double,
        scale: Double,
        nearPx: Double,
        farPx: Double,
        out: FloatArray,
        mercator: Boolean = false,
    ) {
        if (mercator) compose(originLon, originLat, world, 1.0)
        else compose(originLon, originLat, scale * cosh(cityMercY(originLat) / RADIUS) * world, scale)
        val za = (farPx + nearPx) / (farPx - nearPx)
        val zb = -2 * farPx * nearPx / (farPx - nearPx)
        for (c in 0..3) {
            out[4 * c] = m[4 * c].toFloat()
            out[4 * c + 1] = m[4 * c + 1].toFloat()
            // (depth from the eye is the w row: MapLibre's own z row keeps too few bits for a city)
            out[4 * c + 2] = (za * m[4 * c + 3] + if (c == 3) zb else 0.0).toFloat()
            out[4 * c + 3] = m[4 * c + 3].toFloat()
        }
    }

    /**
     * A mesh's box on the screen: false when it is off the screen (or all behind the eye). Its nearest and farthest
     * depth (px) go into [range] (0, 1) for the depth range of the frame. Units as [matrix].
     */
    fun box(
        originLon: Double,
        originLat: Double,
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double,
        bottom: Double,
        top: Double,
        range: DoubleArray,
        mercator: Boolean = false,
    ): Boolean {
        if (mercator) compose(originLon, originLat, world, 1.0)
        else compose(originLon, originLat, cosh(cityMercY(originLat) / RADIUS) * world, 1.0)
        var left = 0
        var right = 0
        var below = 0
        var above = 0
        var behind = 0
        var lo = Double.POSITIVE_INFINITY
        var hi = Double.NEGATIVE_INFINITY
        for (i in 0 until 8) {
            val x = if (i and 1 == 0) minX else maxX
            val y = if (i and 2 == 0) minY else maxY
            val z = if (i and 4 == 0) bottom else top
            val w = m[3] * x + m[7] * y + m[11] * z + m[15]
            lo = min(lo, w)
            hi = max(hi, w)
            if (w < near) {
                behind++
                continue
            }
            val cx = m[0] * x + m[4] * y + m[8] * z + m[12]
            val cy = m[1] * x + m[5] * y + m[9] * z + m[13]
            if (cx < -w) left++ else if (cx > w) right++
            if (cy < -w) below++ else if (cy > w) above++
        }
        range[0] = lo
        range[1] = hi
        if (behind == 8) return false
        if (behind > 0) return true
        return left < 8 && right < 8 && below < 8 && above < 8
    }

    /**
     * Where a point (units as [matrix], scale 1) lands, into [out]: x and y from -1 to 1 across the screen (y up) and
     * its depth in pixels, which is under [near] when the point is behind the eye.
     */
    fun project(
        originLon: Double,
        originLat: Double,
        x: Double,
        y: Double,
        up: Double,
        out: DoubleArray,
        mercator: Boolean = false,
    ): Double {
        if (mercator) compose(originLon, originLat, world, 1.0)
        else compose(originLon, originLat, cosh(cityMercY(originLat) / RADIUS) * world, 1.0)
        val w = m[3] * x + m[7] * y + m[11] * up + m[15]
        out[0] = (m[0] * x + m[4] * y + m[8] * up + m[12]) / w
        out[1] = (m[1] * x + m[5] * y + m[9] * up + m[13]) / w
        return w
    }

    /** Metres from the map's middle to a point, east and north at the origin's scale (round [origin]). */
    fun middleIn(origin: CityOrigin, out: DoubleArray) {
        out[0] = origin.x(longitude)
        out[1] = origin.y(latitude)
    }

    /** The eye in metres round [origin]: east, north (true metres there) and up from the ground. */
    fun eyeIn(origin: CityOrigin, out: DoubleArray) {
        // The eye is the one point the projection sends to nowhere: x, y and w all zero.
        val a = p[0]
        val b = p[4]
        val c = p[8]
        val d = -p[12]
        val e = p[1]
        val f = p[5]
        val g = p[9]
        val h = -p[13]
        val i = p[3]
        val j = p[7]
        val k = p[11]
        val l = -p[15]
        val det = a * (f * k - g * j) - b * (e * k - g * i) + c * (e * j - f * i)
        if (abs(det) < 1e-300) {
            out[0] = 0.0
            out[1] = 0.0
            out[2] = 1e6
            return
        }
        val x = (d * (f * k - g * j) - b * (h * k - g * l) + c * (h * j - f * l)) / det
        val y = (a * (h * k - g * l) - d * (e * k - g * i) + c * (e * l - h * i)) / det
        val z = (a * (f * l - h * j) - b * (e * l - h * i) + d * (e * j - f * i)) / det
        val k0 = origin.stretch * world
        out[0] = (x - (origin.longitude + 180.0) / 360.0 * size) / k0
        out[1] = ((0.5 - cityMercY(origin.latitude) / METRES_AROUND) * size - y) / k0
        out[2] = z
    }
}

/**
 * When the detailed buildings stand and how: the web app's rules (apps/web/src/app/buildings.ts), shared with the
 * terrain view.
 */
internal object DetailedRules {
    /**
     * A cell that comes this near the map's middle (a share of the radius) rises out of the ground; farther ones only
     * fade in.
     */
    const val RISE_WITHIN = 0.3
    /** How long a cell takes to fade in over the blocks it replaces, or out over the blocks that came back (ms). */
    const val FADE_MS = 280.0
    /** From this much of [visibility] on the detailed buildings stand in for the blocks under them. */
    const val STAND = 0.5f
    /** Once standing they stay so down to this much, and then the blocks come back while they sink. */
    const val STAND_LEAVE = 0.35f

    /** 0–1: nothing flat or zoomed out, all standing tilted 16° from zoom 15.5 (BuildingRules.visibility). */
    fun visibility(zoom: Double, tilt: Double) = BuildingRules.visibility(zoom, tilt)

    /** How far round the map's middle cells are loaded (m). */
    fun radius(zoom: Double, saver: Boolean) = BuildingCells.radius(zoom, saver)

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
 * Which detailed cells are on the screen and how far each has come, so that an area always shows either MapLibre's
 * block extrusions or the surveyed buildings, and the two change places without a jump.
 *
 * A cell comes in over the blocks still standing under it: near the map's middle it rises out of the ground, farther
 * away it only fades in at full height, so nothing in the distance is seen growing. Once it is whole it counts as
 * settled and the blocks under it may be taken away. On the way out the order is the other: a cell whose blocks are (or
 * may still be) hidden stays whole, wanted or not, and only fades once they are back. Pure, for the tests; the render
 * thread calls [step] once a frame for every cell it could draw.
 */
internal class CityHandoff {
    private class Cell(var progress: Double, var rising: Boolean, var at: Long)

    private val cells = HashMap<String, Cell>()

    /** Height (0–1) and opacity (0–1) to draw with; [settled] once whole, [moving] while another frame is needed. */
    var lift = 0f
        private set

    var alpha = 0f
        private set

    var settled = false
        private set

    var moving = false
        private set

    val size
        get() = cells.size

    operator fun contains(key: String) = key in cells

    fun forget(key: String) {
        cells.remove(key)
    }

    fun clear() = cells.clear()

    /** Cells that came in at some time and [step] has not let go of. */
    fun keys(): Set<String> = cells.keys

    /**
     * Brings [key] a frame on. [wanted]: within the loaded radius. [hidden]: the blocks under it are or may be hidden.
     * [near]: close to the map's middle (see [DetailedRules.RISE_WITHIN]). Returns false when the cell is gone (faded
     * out, or never wanted): draw nothing and let its mesh go.
     */
    fun step(key: String, wanted: Boolean, hidden: Boolean, near: Boolean, now: Long, animate: Boolean): Boolean {
        val show = wanted || hidden
        var cell = cells[key]
        if (cell == null) {
            if (!show) {
                lift = 0f
                alpha = 0f
                settled = false
                moving = false
                return false
            }
            // (nothing stands under a cell whose blocks are hidden: no coming in, it is simply there)
            cell = Cell(if (hidden || !animate) 1.0 else 0.0, near && !hidden, now)
            cells[key] = cell
        }
        val elapsed = (now - cell.at).coerceAtLeast(0L)
        cell.at = now
        if (show) {
            if (cell.progress < 1.0) {
                val span = if (cell.rising) BuildingRules.RISE_MS.toDouble() else DetailedRules.FADE_MS
                cell.progress = if (animate) min(1.0, cell.progress + elapsed / span) else 1.0
            }
            if (cell.progress >= 1.0) cell.rising = false
        } else {
            // (out by fading, whatever way it came in: the blocks are back under it)
            cell.rising = false
            cell.progress = if (animate) max(0.0, cell.progress - elapsed / DetailedRules.FADE_MS) else 0.0
            if (cell.progress <= 0.0) {
                cells.remove(key)
                lift = 0f
                alpha = 0f
                settled = false
                moving = false
                return false
            }
        }
        val t = cell.progress
        val eased = t * t * (3 - 2 * t)
        lift = if (cell.rising) eased.toFloat() else 1f
        alpha = if (cell.rising) DetailedRules.arrival(eased) else eased.toFloat()
        settled = wanted && t >= 1.0
        moving = if (show) t < 1.0 else true
        return true
    }
}

/**
 * Where MapLibre's own block extrusions step aside for the detailed buildings: boxes (west, south, east, north, in
 * degrees), each a run of cells side by side; a block that touches one is hidden.
 *
 * Only cells whose neighbours all stand whole too are in it. A block on a cell's edge may be a building the survey
 * keeps in the cell next door, and would be gone with nothing in its place if that one were not there. [cells] are the
 * keys of every cell that stands in for a hidden block (those in the boxes and the ring round them): their buildings
 * have to stay while the hole is applied.
 */
internal class CityHole(val boxes: List<DoubleArray>, val cells: Set<String> = emptySet()) {
    override fun equals(other: Any?) =
        other is CityHole &&
            other.boxes.size == boxes.size &&
            boxes.indices.all { other.boxes[it].contentEquals(boxes[it]) }

    override fun hashCode() = boxes.fold(17) { h, b -> h * 31 + b.contentHashCode() }

    companion object {
        /**
         * The hole for the cells standing [whole], or null for none. The same cells give the same hole whatever their
         * order, so a camera that only moved sets no new filter.
         */
        fun of(whole: List<BuildingCell>): CityHole? {
            if (whole.isEmpty()) return null
            val keys = HashSet<String>(whole.size * 2)
            for (c in whole) keys.add(c.key)
            val inside = ArrayList<BuildingCell>()
            val taken = HashSet<String>()
            val cells = HashSet<String>()
            val ring = ArrayList<String>(8)
            for (c in whole) {
                if (!taken.add(c.key)) continue
                ring.clear()
                val n = 1 shl c.dataset.level
                var ringed = true
                for (dx in -1..1) for (dy in -1..1) {
                    if (dx == 0 && dy == 0) continue
                    val x = c.x + dx
                    val y = c.y + dy
                    // (the dataset ends here: no cell, so no building of its own, on that side)
                    if (x < 0 || y < 0 || x >= n || y >= n) continue
                    val key = "${c.dataset.name}/$x/$y"
                    if (key !in keys) ringed = false else ring.add(key)
                }
                if (!ringed) continue
                inside.add(c)
                cells.add(c.key)
                cells.addAll(ring)
            }
            if (inside.isEmpty()) return null
            inside.sortWith(compareBy<BuildingCell> { it.dataset.name }.thenBy { it.y }.thenBy { it.x })
            val boxes = ArrayList<DoubleArray>()
            var first = inside[0]
            var last = first
            for (i in 1..inside.size) {
                val c = inside.getOrNull(i)
                if (c != null && c.dataset.name == last.dataset.name && c.y == last.y && c.x == last.x + 1) {
                    last = c
                    continue
                }
                boxes.add(doubleArrayOf(first.west, first.south, last.east, first.north))
                if (c != null) {
                    first = c
                    last = c
                }
            }
            return CityHole(boxes, cells)
        }
    }
}

/** Kilometre-scale distance between two places (m), for how far the middle moved. */
internal fun cityDistance(lon0: Double, lat0: Double, lon1: Double, lat1: Double): Double {
    val kx = RADIUS * Math.PI / 180 * cos(Math.toRadians((lat0 + lat1) / 2))
    return hypot((lon1 - lon0) * kx, (lat1 - lat0) * RADIUS * Math.PI / 180)
}
