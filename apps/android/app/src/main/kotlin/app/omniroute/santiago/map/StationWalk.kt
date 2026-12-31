package app.omniroute.santiago.map

import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.uicOf
import kante.v1.Coord
import kante.v1.Walk
import kante.v1.WalkStepKind
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/** Extents of a slab in the station's own metre coordinates. */
internal class FloorBox(val z: Double, points: List<StationPoint>) {
    private val left = points.minOf { it.x }
    private val right = points.maxOf { it.x }
    private val bottom = points.minOf { it.y }
    private val top = points.maxOf { it.y }

    // A boarding point can be on the adjacent track, on the other side of the platform edge.
    fun near(x: Double, y: Double) = x in left - 12.0..right + 12.0 && y in bottom - 12.0..top + 12.0
}

/**
 * An explicit floor table from the model, never a fixed storey height or extrapolated depth. Its [levels] go by the
 * numbers on the signs.
 */
internal class StationProfile(
    val frame: StationFrame,
    private val uics: Set<String>,
    private val levels: Map<Double, Double>,
    private val slabs: List<FloorBox>,
) {
    fun serves(station: String) = (uicOf(station) ?: station) in uics

    fun height(level: Double, point: Coord): Double? {
        if (level == 0.0) return 0.0
        val x = frame.east(point.lon)
        val y = frame.north(point.lat)
        levels[level]?.let { known ->
            return known.takeIf { slabs.any { abs(it.z - known) < 0.01 && it.near(x, y) } }
        }
        // ceil(-0.5) is -0.0. A boxed Double map treats that as a different key from 0.0.
        val lo = floor(level).toInt()
        val hi = ceil(level).toInt()
        val a = levels[lo.toDouble()] ?: return null
        val b = levels[hi.toDouble()] ?: return null
        if (slabs.none { (abs(it.z - a) < 0.01 || abs(it.z - b) < 0.01) && it.near(x, y) }) return null
        return a + (b - a) * (level - lo)
    }
}

internal class StationWalk(
    val frame: StationFrame,
    val begin: Int,
    val end: Int,
    val vertices: FloatArray,
    val stairs: BooleanArray,
    val opacity: Double,
)

/**
 * Keep the route geometry Kante chose. Only lift contiguous runs with an unambiguous station, explicit floor numbers, a
 * matching model, and a complete height table at that location. A missing height keeps the entire run in the ordinary
 * map layer.
 */
internal fun stationWalks(
    walk: Walk,
    points: List<Coord>,
    start: Int,
    end: Int,
    profiles: List<StationProfile>,
    opacity: Double,
): List<StationWalk> {
    if (profiles.isEmpty() || walk.levelsCount == 0) return emptyList()
    val stations = profiles.filter {
        it.serves(walk.from.quay.stationId) || it.serves(walk.to.quay.stationId)
    }
    if (stations.isEmpty()) return emptyList()
    fun level(index: Int): Double? {
        if (index >= walk.levelsCount) return null
        val floor = walk.getLevels(index)
        return if (floor.hasLevel() && floor.level.isFinite()) floor.level.toDouble() else null
    }
    fun offStreet(index: Int) = (level(index) ?: 0.0) != 0.0

    val result = ArrayList<StationWalk>()
    var i = start
    while (i <= end) {
        if (!offStreet(i)) {
            i++
            continue
        }
        val from = maxOf(start, i - 1)
        while (i <= end && offStreet(i)) i++
        val to = minOf(end, i)
        if (to <= from) continue

        fun lifted(station: StationProfile): StationWalk? {
            val frame = station.frame
            val vertices = FloatArray((to - from + 1) * 3)
            for (index in from..to) {
                val point = points[index]
                val height = station.height(level(index) ?: return null, point) ?: return null
                val offset = 3 * (index - from)
                vertices[offset] = frame.x(frame.east(point.lon)).toFloat()
                vertices[offset + 1] = frame.y(frame.north(point.lat)).toFloat()
                vertices[offset + 2] = height.toFloat()
            }
            val stairs = BooleanArray(to - from)
            for (step in walk.stepsList) {
                if (
                    step.kind != WalkStepKind.WALK_STEP_KIND_STAIRS_UP &&
                        step.kind != WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN
                )
                    continue
                for (j in maxOf(step.from, from) until minOf(step.to, to)) stairs[j - from] = true
            }
            return StationWalk(frame, from, to, vertices, stairs, opacity)
        }

        stations.mapNotNull { lifted(it) }.singleOrNull()?.let { result.add(it) }
    }
    return result
}
