package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Platforms
import kante.v1.Coord
import kante.v1.Due
import kante.v1.Mode
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import org.json.JSONArray
import org.json.JSONObject

internal data class CameraFix(val position: Coord, val accuracy: Float?)

internal fun cameraFix(position: Coord?, accuracy: Float?, age: Long?): CameraFix? {
    if (position == null || age == null || age !in 0..45_000) return null
    if (accuracy != null && (!accuracy.isFinite() || accuracy <= 0 || accuracy > 250f)) return null
    return CameraFix(position, accuracy)
}

internal data class Offset(val east: Double, val north: Double) {
    val metres
        get() = hypot(east, north)

    val bearing
        get() = ((Math.toDegrees(atan2(east, north)) + 360) % 360).toFloat()
}

/** Tangent plane at the camera, in metres. The arrow is a direction, never a floor anchor. */
internal fun Coord.offset(target: Coord) =
    Offset(
        (target.lon - lon) * 111_195.0 * cos(Math.toRadians(lat)),
        (target.lat - lat) * 111_195.0,
    )

internal fun CameraFix.arrow(target: Coord?, heading: Float?): Float? {
    if (target == null || heading == null || !heading.isFinite() || accuracy == null || accuracy > 30f) return null
    val delta = position.offset(target)
    return if (delta.metres > max(accuracy, 3f)) turn(delta.bearing, heading) else null
}

internal data class StopEdge(val id: Int, val label: String, val position: Coord, val bearing: Int?, val level: Float?)

internal fun Platforms.stopEdges(place: Place) =
    edges(place.id).mapNotNull { index ->
        val pos = at(index)?.pos ?: return@mapNotNull null
        StopEdge(index, ref(index), pos, bearing(index), level(index))
    }

/** A changed unlabelled quay can still be resolved by the vehicle's departure bearing. */
internal fun List<StopEdge>.departure(run: Due): StopEdge? {
    val key = StationIdentity.key(run.quayLabel)
    if (key.isNotEmpty()) return singleOrNull { StationIdentity.key(it.label) == key }
    if (size == 1) return first()
    if (!run.hasDepartBearing()) return null
    return singleOrNull { edge ->
        edge.bearing != null && abs(turn(run.departBearing, edge.bearing.toFloat())) <= 35
    }
}

internal data class RoadSide(val here: StopEdge?, val opposite: StopEdge?, val certain: Boolean)

/** Two kerbs facing each other in right-hand traffic. Exclude islands, loops and ambiguous stations. */
internal fun roadSide(
    mode: Mode?,
    edges: List<StopEdge>,
    fix: CameraFix?,
    heading: Float?,
    seen: StopEdge?,
    sight: Sight? = null,
): RoadSide? {
    if (mode != Mode.MODE_BUS && mode != Mode.MODE_TRAM) return null
    val accuracy = fix?.accuracy ?: return null
    if (accuracy > 30) return null
    if (edges.size < 2) return null
    val posts = JSONArray()
    for (edge in edges) {
        posts.put(
            JSONObject()
                .put("ll", JSONArray().put(edge.position.lon).put(edge.position.lat))
                .put("bearing", edge.bearing)
                .put("level", edge.level?.toDouble()),
        )
    }
    val question =
        JSONObject()
            .put("position", JSONArray().put(fix.position.lon).put(fix.position.lat))
            .put("accuracy", accuracy.toDouble())
            .put("heading", heading?.takeIf { it.isFinite() }?.toDouble())
            .put("road", true)
            .put("edges", posts)
            .put("seen", seen?.let { edges.indexOf(it).takeIf { i -> i >= 0 } })
    val result =
        (if (sight != null) sight.ask("standing", question) else Sight().use { it.ask("standing", question) })
            ?: return null
    return RoadSide(
        if (result.isNull("index")) null else edges[result.getInt("index")],
        if (result.isNull("other")) null else edges[result.getInt("other")],
        !result.getBoolean("maybe") && !result.getBoolean("unsure"),
    )
}
