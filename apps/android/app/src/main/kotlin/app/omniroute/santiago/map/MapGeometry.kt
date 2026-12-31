package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Trip
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

/**
 * A GPX track, a ski route or another path in travel order; colors are six-digit CSS hex. [lift]: it is one, "open" or
 * "closed", and from near the engine shows its ropes instead.
 */
data class MapTrail(
    val points: List<Coord>,
    val color: String,
    val dashed: Boolean = false,
    val lift: String? = null,
)

internal data class SignText(
    val platform: String = "Platform",
    val bay: String = "Bay",
    val pier: String = "Pier",
    val stairs: String = "Stairs",
    val escalator: String = "Escalator",
    val lift: String = "Lift",
    val ramp: String = "Ramp",
    /** What a screen reader says where a walk changes its level, with `{1}` for the level. */
    val up: String = "up to level {1}",
    val down: String = "down to level {1}",
    val start: String = "Starting point",
    val destination: String = "Destination",
)

internal data class RouteInput(
    val journey: Journey?,
    val trip: Trip?,
    val dark: Boolean,
    val activeLeg: Int?,
    val labels: SignText,
    val friend: Journey? = null,
)

internal fun Coord.usable() = lat in -85.0..85.0 && lon in -180.0..180.0 && (latE7 != 0 || lonE7 != 0)

internal class Bounds {
    var west = Double.POSITIVE_INFINITY
        private set

    var south = Double.POSITIVE_INFINITY
        private set

    var east = Double.NEGATIVE_INFINITY
        private set

    var north = Double.NEGATIVE_INFINITY
        private set

    val empty
        get() = west > east

    val center
        get() = coord((north + south) / 2, (east + west) / 2)

    val corners
        get() = listOf(coord(south, west), coord(south, east), coord(north, west), coord(north, east))

    fun add(point: Coord) {
        if (!point.usable()) return
        west = min(west, point.lon)
        east = max(east, point.lon)
        south = min(south, point.lat)
        north = max(north, point.lat)
    }

    fun add(other: Bounds) {
        west = min(west, other.west)
        east = max(east, other.east)
        south = min(south, other.south)
        north = max(north, other.north)
    }
}

/** Something the planner or a sheet shows on the ground: a channel's message, and where it lies. */
internal class Shapes(val json: String, val bounds: Bounds)

private val hexColor = Regex("#[A-Fa-f0-9]{6}")

/** Paths under the journey: one of a kind of its own is dashed, the others have an edge. */
internal fun trailShapes(trails: List<MapTrail>, dark: Boolean): Shapes {
    val bounds = Bounds()
    val shapes = JSONArray()
    trails.forEach { trail ->
        val points = trail.points
        if (points.size < 2 || points.any { !it.usable() } || points.all { it == points[0] }) return@forEach
        points.forEach(bounds::add)
        val line = JSONArray().put(JSONArray(points.map { JSONArray().put(it.lon).put(it.lat) }))
        fun stroke(color: String, alpha: Double, width: Int, order: Int) =
            JSONObject()
                .put("lines", line)
                .put("stroke", JSONArray(color.drop(1).chunked(2).map { it.toInt(16) / 255.0 } + alpha))
                .put("width", width)
                .put("order", order)
        val color = trail.color.takeIf(hexColor::matches) ?: "#097568"
        if (trail.dashed)
            shapes.put(
                stroke(color, 1.0, 4, 1).put("dash", JSONArray("[1.4,1]")).put("butt", true).putOpt("lift", trail.lift),
            )
        else shapes.put(stroke(if (dark) "#0b0d10" else "#ffffff", 0.93, 7, 0)).put(stroke(color, 1.0, 4, 1))
    }
    return Shapes(shapes.toString(), bounds)
}

internal data class PlatformSelection(val stationId: String, val ref: String)
