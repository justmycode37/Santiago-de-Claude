package app.omniroute.santiago.terrain

import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapTrail
import kante.v1.Coord
import kante.v1.Journey
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** A line to drape over the land, in latitude/longitude, with an ARGB colour. */
internal data class TerrainPath(
    val lats: DoubleArray,
    val lons: DoubleArray,
    val color: Int,
    val dashed: Boolean,
    val widthDp: Float,
    val kind: Kind,
) {
    enum class Kind {
        TRAIL,
        RIDE,
        WALK,
    }

    val size
        get() = lats.size
}

internal const val MAX_PATH_POINTS = 6_000
internal const val MAX_DRAPED_POINTS = 24_000
private const val WALK_COLOR = 0xFF5A6270.toInt()
private const val TRAIL_FALLBACK = 0xFFD33A2C.toInt()

internal object TerrainRoutes {
    /** "#a1b2c3", "a1b2c3", "#abc" or "#80a1b2c3" (alpha first); anything else gives null. */
    fun parseColor(text: String?): Int? {
        val hex = text?.trim()?.removePrefix("#") ?: return null
        if (hex.any { it !in '0'..'9' && it.lowercaseChar() !in 'a'..'f' }) return null
        return when (hex.length) {
            3 -> (0xFF000000 or hex.map { "$it$it" }.joinToString("").toLong(16)).toInt()
            6 -> (0xFF000000 or hex.toLong(16)).toInt()
            8 -> hex.toLong(16).toInt()
            else -> null
        }
    }

    private fun usable(lat: Double, lon: Double) =
        lat.isFinite() &&
            lon.isFinite() &&
            lat in -MAX_LATITUDE..MAX_LATITUDE &&
            lon in -180.0..180.0 &&
            !(lat == 0.0 && lon == 0.0)

    /** Drops unusable and repeated points and thins evenly to [MAX_PATH_POINTS]; null when under two points remain. */
    fun path(points: List<Coord>, color: Int, dashed: Boolean, widthDp: Float, kind: TerrainPath.Kind): TerrainPath? {
        val lats = ArrayList<Double>(points.size)
        val lons = ArrayList<Double>(points.size)
        for (p in points) {
            val la = p.lat
            val lo = p.lon
            if (!usable(la, lo)) continue
            if (lats.isNotEmpty() && lats.last() == la && lons.last() == lo) continue
            lats += la
            lons += lo
        }
        if (lats.size < 2) return null
        val step = ceil(lats.size / MAX_PATH_POINTS.toDouble()).toInt().coerceAtLeast(1)
        val idx = (lats.indices step step).toMutableList()
        if (idx.last() != lats.lastIndex) idx += lats.lastIndex
        return TerrainPath(
            DoubleArray(idx.size) { lats[idx[it]] },
            DoubleArray(idx.size) { lons[idx[it]] },
            color,
            dashed,
            widthDp,
            kind,
        )
    }

    fun trails(trails: List<MapTrail>): List<TerrainPath> = trails.mapNotNull {
        path(it.points, parseColor(it.color) ?: TRAIL_FALLBACK, it.dashed, 5f, TerrainPath.Kind.TRAIL)
    }

    /**
     * Rides follow their recorded path or shape, else the straight line through their stops; walks their geometry, else
     * from door to door (dashed, as a guess). The same sources as the 2D map.
     */
    fun journey(journey: Journey?): List<TerrainPath> {
        if (journey == null) return emptyList()
        val out = ArrayList<TerrainPath>()
        for (leg in journey.legsList) {
            if (leg.hasRide()) {
                val ride = leg.ride
                val color = parseColor(lineColors(ride.line, ride.headsign).line) ?: TRAIL_FALLBACK
                val decoded =
                    decodePath(ride.path).takeIf { it.size > 1 } ?: decodePath(ride.geometry).takeIf { it.size > 1 }
                val stops =
                    (listOf(ride.from) + ride.intermediateList + ride.to).filter { !it.skipped }.map { it.quay.pos }
                path(decoded ?: stops, color, decoded == null, 6f, TerrainPath.Kind.RIDE)?.let(out::add)
            } else if (leg.hasWalk()) {
                val walk = leg.walk
                val decoded = decodePath(walk.geometry).takeIf { it.size > 1 }
                path(
                        decoded ?: listOf(walk.from.pos, walk.to.pos),
                        WALK_COLOR,
                        decoded == null || walk.approximate,
                        4f,
                        TerrainPath.Kind.WALK,
                    )
                    ?.let(out::add)
            }
        }
        return out
    }

    /** Great-circle distance in metres. */
    fun haversine(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = 6_371_008.8
        val p1 = lat1 * PI / 180
        val p2 = lat2 * PI / 180
        val dp = p2 - p1
        val dl = (lon2 - lon1) * PI / 180
        val a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(sqrt(a.coerceIn(0.0, 1.0)))
    }

    fun length(path: TerrainPath): Double {
        var sum = 0.0
        for (i in 1 until path.size) sum += haversine(path.lats[i - 1], path.lons[i - 1], path.lats[i], path.lons[i])
        return sum
    }

    /** World extents west, south, east, north of all paths plus optional extra points, or null if empty. */
    fun extents(
        frame: WorldFrame,
        paths: List<TerrainPath>,
        extra: List<Pair<Double, Double>> = emptyList(),
    ): DoubleArray? {
        var w = Double.POSITIVE_INFINITY
        var s = Double.POSITIVE_INFINITY
        var e = Double.NEGATIVE_INFINITY
        var n = Double.NEGATIVE_INFINITY
        fun add(lat: Double, lon: Double) {
            val x = frame.x(lon)
            val y = frame.y(lat)
            w = min(w, x)
            e = max(e, x)
            s = min(s, y)
            n = max(n, y)
        }
        for (p in paths) for (i in 0 until p.size) add(p.lats[i], p.lons[i])
        for ((la, lo) in extra) if (usable(la, lo)) add(la, lo)
        return if (w > e) null else doubleArrayOf(w, s, e, n)
    }
}

/** A path in world x/y, densified so it follows the land between its points. */
internal class WorldPath(val source: TerrainPath, val xs: DoubleArray, val ys: DoubleArray, val distances: DoubleArray)

internal object Drape {
    /** Inserts points so no segment is longer than [maxStep] world units, within an overall [budget]. */
    fun densify(frame: WorldFrame, path: TerrainPath, maxStep: Double, budget: Int): WorldPath {
        val xs0 = DoubleArray(path.size) { frame.x(path.lons[it]) }
        val ys0 = DoubleArray(path.size) { frame.y(path.lats[it]) }
        var total = 0.0
        for (i in 1 until path.size) total += hypot(xs0[i] - xs0[i - 1], ys0[i] - ys0[i - 1])
        val step = max(maxStep, total / max(2, budget - path.size))
        val xs = ArrayList<Double>()
        val ys = ArrayList<Double>()
        val ds = ArrayList<Double>()
        var dist = 0.0
        xs += xs0[0]
        ys += ys0[0]
        ds += 0.0
        for (i in 1 until path.size) {
            val dx = xs0[i] - xs0[i - 1]
            val dy = ys0[i] - ys0[i - 1]
            val len = hypot(dx, dy)
            val parts = max(1, ceil(len / step).toInt())
            for (k in 1..parts) {
                val t = k / parts.toDouble()
                xs += xs0[i - 1] + dx * t
                ys += ys0[i - 1] + dy * t
                ds += dist + len * t
            }
            dist += len
        }
        return WorldPath(path, xs.toDoubleArray(), ys.toDoubleArray(), ds.toDoubleArray())
    }

    /** Splits [budget] points over paths by length, at least 64 each. */
    fun budgets(lengths: List<Double>, budget: Int = MAX_DRAPED_POINTS): List<Int> {
        val total = lengths.sum()
        return lengths.map { if (total <= 0) 64 else max(64, (budget * it / total).toInt()) }
    }

    /**
     * Ribbon vertices for a triangle strip, 7 floats each: x, y, z, dirX, dirY, side (−1/1), distance. Runs without a
     * known height are left out, never guessed: [heights] returns null there. Returns the vertex array and the (first,
     * count) of each strip.
     */
    fun ribbon(path: WorldPath, heights: (Double, Double) -> Double?): Pair<FloatArray, List<IntArray>> {
        val n = path.xs.size
        val z = DoubleArray(n) { heights(path.xs[it], path.ys[it]) ?: Double.NaN }
        val out = FloatArray(n * 2 * RIBBON_STRIDE)
        val strips = ArrayList<IntArray>()
        var v = 0
        var runStart = -1
        fun close() {
            if (runStart >= 0) {
                val count = v - runStart
                if (count >= 4) strips += intArrayOf(runStart, count) else v = runStart
            }
            runStart = -1
        }
        for (i in 0 until n) {
            if (z[i].isNaN()) {
                close()
                continue
            }
            if (runStart < 0) runStart = v
            val a = if (i > 0 && !z[i - 1].isNaN()) i - 1 else i
            val b = if (i < n - 1 && !z[i + 1].isNaN()) i + 1 else i
            var dx = path.xs[b] - path.xs[a]
            var dy = path.ys[b] - path.ys[a]
            val len = hypot(dx, dy)
            if (len < 1e-9) {
                dx = 1.0
                dy = 0.0
            } else {
                dx /= len
                dy /= len
            }
            for (side in intArrayOf(-1, 1)) {
                val o = v * RIBBON_STRIDE
                out[o] = path.xs[i].toFloat()
                out[o + 1] = path.ys[i].toFloat()
                out[o + 2] = z[i].toFloat()
                out[o + 3] = dx.toFloat()
                out[o + 4] = dy.toFloat()
                out[o + 5] = side.toFloat()
                out[o + 6] = path.distances[i].toFloat()
                v++
            }
        }
        close()
        return out.copyOf(v * RIBBON_STRIDE) to strips
    }
}

internal const val RIBBON_STRIDE = 7

/**
 * Length and real height figures of a route from the loaded elevation; null figures where they cannot be told honestly.
 * [approximate]: some part is a straight-line guess between stops or doors. [demZoom]: the coarsest elevation zoom any
 * height came from.
 */
internal data class RouteStats(
    val metres: Double,
    val minM: Double?,
    val maxM: Double?,
    val ascentM: Double?,
    val descentM: Double?,
    val approximate: Boolean = false,
    val demZoom: Int? = null,
)

internal object RouteFigures {
    /** Coarser elevation than this smooths climbs away; ascent and descent are then not claimed. */
    const val MIN_CLIMB_ZOOM = 11

    /** Coarser elevation than this misses peaks and valley floors; lowest and highest are then not claimed. */
    const val MIN_RANGE_ZOOM = 9

    /** As [measure], for heights of unknown (taken as full) resolution. */
    fun stats(
        paths: List<TerrainPath>,
        heightAt: (Double, Double) -> Double?,
        threshold: Double = 3.0,
        samplesPerKm: Double = 50.0,
    ): RouteStats? =
        measure(paths, { la, lo -> heightAt(la, lo)?.let { HeightSample(it, 99) } }, threshold, samplesPerKm)

    /**
     * Ascent and descent with a hysteresis of [threshold] metres so DEM noise does not add up. Heights come only from
     * walks and trails, which follow the ground: rides run through tunnels and over bridges, so the land surface above
     * them is not their height. Height figures need every sampled point to have a height, fine enough for what they
     * claim.
     */
    fun measure(
        paths: List<TerrainPath>,
        sampleAt: (Double, Double) -> HeightSample?,
        threshold: Double = 3.0,
        samplesPerKm: Double = 50.0,
    ): RouteStats? {
        if (paths.isEmpty()) return null
        var metres = 0.0
        var lo = Double.POSITIVE_INFINITY
        var hi = Double.NEGATIVE_INFINITY
        var up = 0.0
        var down = 0.0
        var complete = true
        var coarsest = Int.MAX_VALUE
        var surface = false
        for (p in paths) {
            metres += TerrainRoutes.length(p)
            if (p.kind == TerrainPath.Kind.RIDE) continue
            surface = true
            var ref: Double? = null
            val step = 1000.0 / samplesPerKm
            for (i in 0 until p.size) {
                val pieces =
                    if (i == 0) 1
                    else
                        max(
                            1,
                            ceil(TerrainRoutes.haversine(p.lats[i - 1], p.lons[i - 1], p.lats[i], p.lons[i]) / step)
                                .toInt(),
                        )
                for (k in 1..pieces) {
                    val t = k / pieces.toDouble()
                    val la = if (i == 0) p.lats[0] else p.lats[i - 1] + (p.lats[i] - p.lats[i - 1]) * t
                    val lo2 = if (i == 0) p.lons[0] else p.lons[i - 1] + (p.lons[i] - p.lons[i - 1]) * t
                    val sample = sampleAt(la, lo2)
                    if (sample == null) {
                        complete = false
                        continue
                    }
                    val h = sample.metres
                    coarsest = min(coarsest, sample.zoom)
                    lo = min(lo, h)
                    hi = max(hi, h)
                    val r = ref
                    if (r == null) ref = h
                    else if (h - r >= threshold) {
                        up += h - r
                        ref = h
                    } else if (r - h >= threshold) {
                        down += r - h
                        ref = h
                    }
                }
            }
        }
        val known = surface && complete && lo <= hi
        val range = known && coarsest >= MIN_RANGE_ZOOM
        val climb = known && coarsest >= MIN_CLIMB_ZOOM
        return RouteStats(
            metres,
            if (range) lo else null,
            if (range) hi else null,
            if (climb) up else null,
            if (climb) down else null,
            approximate = paths.any { it.dashed && it.kind != TerrainPath.Kind.TRAIL },
            demZoom = if (coarsest == Int.MAX_VALUE) null else coarsest,
        )
    }
}
