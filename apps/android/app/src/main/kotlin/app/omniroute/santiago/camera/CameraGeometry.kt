package app.omniroute.santiago.camera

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
import kotlin.math.sin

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
    if (run.quayLabel.isNotBlank()) return singleOrNull { it.label.equals(run.quayLabel, ignoreCase = true) }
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
): RoadSide? {
    if (mode != Mode.MODE_BUS && mode != Mode.MODE_TRAM) return null
    val accuracy = fix?.accuracy ?: return null
    if (accuracy > 30) return null
    data class Pairing(
        val first: StopEdge,
        val second: StopEdge,
        val offset: Double,
        val width: Double,
        val near: Double,
    )
    val candidates = mutableListOf<Pairing>()
    val ground = edges.filter { it.bearing != null && (it.level == null || it.level == 0f) }
    for ((i, left) in ground.withIndex()) for (right in ground.drop(i + 1)) {
        val a = left.bearing ?: continue
        val b = right.bearing ?: continue
        if (abs(turn(a.toFloat(), b.toFloat())) < 150) continue
        val theta = Math.toRadians(a.toDouble())
        val e = fix.position.offset(left.position)
        val f = fix.position.offset(right.position)
        val across = (e.east - f.east) * cos(theta) - (e.north - f.north) * sin(theta)
        val along = (e.east - f.east) * sin(theta) + (e.north - f.north) * cos(theta)
        if (across !in 3.0..40.0 || abs(along) > 80) continue
        val x = (e.east + f.east) * .5
        val y = (e.north + f.north) * .5
        val near = hypot(x, y)
        if (near > 35 + accuracy) continue
        candidates += Pairing(left, right, -x * cos(theta) + y * sin(theta), across, near)
    }
    val best = candidates.minByOrNull { it.near } ?: return null
    if (candidates.any { it !== best && it.near <= best.near + 10 }) return null
    val confidence = abs(best.offset) / max(accuracy, 3f)
    val mine = if (best.offset > 0) best.first else best.second
    val other = if (best.offset > 0) best.second else best.first
    if (confidence >= 1.5) return RoadSide(mine, other, true)
    if (
        seen?.bearing != null &&
            (seen == mine || seen == other) &&
            heading != null &&
            abs(turn(heading, (seen.bearing + 90f) % 360f)) < 40 &&
            fix.position.offset(seen.position).metres > max(best.width * .6, accuracy.toDouble())
    )
        return RoadSide(if (seen == mine) other else mine, seen, false)
    return if (confidence >= .8) RoadSide(mine, other, false) else RoadSide(null, null, false)
}
