package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Trip
import kotlin.math.max
import kotlin.math.min
import org.json.JSONObject

/** A GPX track, a ski route or another path in travel order; colors are six-digit CSS hex. */
data class MapTrail(val points: List<Coord>, val color: String, val dashed: Boolean = false)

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
    val profiles: List<StationProfile> = emptyList(),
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

internal const val EMPTY_FEATURES = """{"type":"FeatureCollection","features":[]}"""

internal data class Shapes(
    val json: String = EMPTY_FEATURES,
    val bounds: Bounds = Bounds(),
    val walks: List<StationWalk> = emptyList(),
)

private class Features {
    private val output = StringBuilder("""{"type":"FeatureCollection","features":[""")
    private val bounds = Bounds()
    private var first = true

    private fun feature(type: String, properties: Array<out Pair<String, Any>>) {
        if (!first) output.append(',')
        first = false
        output.append("""{"type":"Feature","properties":{""")
        properties.forEachIndexed { index, (key, value) ->
            if (index > 0) output.append(',')
            output.append(JSONObject.quote(key)).append(':')
            when (value) {
                is Number,
                is Boolean -> output.append(value)
                else -> output.append(JSONObject.quote(value.toString()))
            }
        }
        output.append("""},"geometry":{"type":"$type","coordinates":""")
    }

    private fun coordinate(lon: Double, lat: Double) {
        output.append('[').append(lon).append(',').append(lat).append(']')
    }

    fun point(lon: Double, lat: Double, vararg properties: Pair<String, Any>) {
        feature("Point", properties)
        coordinate(lon, lat)
        output.append("}}")
    }

    fun point(point: Coord, vararg properties: Pair<String, Any>) {
        if (point.usable()) {
            bounds.add(point)
            this.point(point.lon, point.lat, *properties)
        }
    }

    fun line(points: List<Coord>, vararg properties: Pair<String, Any>) {
        if (points.size < 2 || points.any { !it.usable() } || points.all { it == points[0] }) return
        feature("LineString", properties)
        output.append('[')
        points.forEachIndexed { i, point ->
            bounds.add(point)
            if (i > 0) output.append(',')
            coordinate(point.lon, point.lat)
        }
        output.append("]}}")
    }

    fun finish() = Shapes(output.append("]}").toString(), bounds)
}

internal fun roadPortalShapes(portals: List<Coord>): String {
    val features = Features()
    for (point in portals) features.point(point)
    return features.finish().json
}

private val hexColor = Regex("#[A-Fa-f0-9]{6}")

internal fun trailShapes(trails: List<MapTrail>): Shapes {
    val features = Features()
    for (trail in trails) {
        val color = trail.color.takeIf(hexColor::matches) ?: "#097568"
        features.line(trail.points, "color" to color, "dashed" to trail.dashed)
    }
    return features.finish()
}

internal data class PlatformSelection(val stationId: String, val ref: String)
