package app.omniroute.santiago.map

import kotlin.math.asinh
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.cosh
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.tan
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.maps.MapLibreMap

private const val RADIUS = 6_378_137.0
private const val METRES_AROUND = 2 * Math.PI * RADIUS

private fun mercX(longitude: Double) = Math.toRadians(longitude) * RADIUS

private fun mercY(latitude: Double) = asinh(tan(Math.toRadians(latitude))) * RADIUS

/**
 * Station coordinates are local east/north metres (stations3d/SCHEMA.md). Project them once while loading. Keeping only
 * the *offset* from the origin as a Float preserves centimetres even at the highest zoom. Z always stays in measured
 * metres relative to station level zero.
 */
internal class StationFrame(val longitude: Double, val latitude: Double) {
    val x = mercX(longitude)
    val y = mercY(latitude)
    private val longitudeScale = 111_320 * cos(Math.toRadians(latitude))

    fun longitude(east: Double) = longitude + east / longitudeScale

    fun latitude(north: Double) = latitude + north / 110_540

    fun east(longitude: Double) = (longitude - this.longitude) * longitudeScale

    fun north(latitude: Double) = (latitude - this.latitude) * 110_540

    fun x(east: Double) = mercX(longitude(east)) - x

    fun y(north: Double) = mercY(latitude(north)) - y
}

internal const val BEHIND_EYE = 16

/** Share the very same padded origin and projection for station shells, paths and vehicles. */
internal fun MapLibreMap.projection3d(
    camera: CameraPosition,
    width: Int,
    height: Int,
    ratio: Float,
): MapProjection3d? {
    val at = camera.target ?: return null
    val target = projection.toScreenLocation(at)
    return MapProjection3d(
        width,
        height,
        ratio.toDouble(),
        at.longitude,
        at.latitude,
        camera.zoom,
        camera.bearing,
        camera.tilt,
        camera.fov,
        target.x.toDouble(),
        target.y.toDouble(),
    )
}

/**
 * MapLibre Native's perspective transform (TransformState::getProjMatrix, Camera::getWorldToCamera). The geographic
 * target can sit away from screen centre due to planner/sheet padding. Its pixel position comes directly from MapLibre.
 * Use the camera latitude, not the target latitude, for altitude scale, and round up the logical viewport exactly as
 * NativeMapView.resizeView does.
 */
internal class MapProjection3d(
    private val width: Int,
    private val height: Int,
    pixelRatio: Double,
    longitude: Double,
    latitude: Double,
    zoom: Double,
    bearing: Double,
    pitch: Double,
    verticalField: Double,
    private val targetX: Double,
    private val targetY: Double,
) {
    private val x0 = mercX(longitude)
    private val y0 = mercY(latitude)
    private val cosB = cos(Math.toRadians(bearing))
    private val sinB = sin(Math.toRadians(bearing))
    private val sinP = sin(Math.toRadians(pitch))
    private val cosP = cos(Math.toRadians(pitch))
    private val field = Math.toRadians(verticalField.takeIf { it in 1.0..130.0 } ?: 36.86989764584402)
    private val focal = 0.5 * ceil(height / pixelRatio) * pixelRatio / tan(field / 2)
    private val world = 512 * 2.0.pow(zoom) * pixelRatio / METRES_AROUND
    private val vertical = world * cosh((y0 - focal * sinP * cosB / world) / RADIUS)
    private val localScale = cosh(y0 / RADIUS)
    private val horizontal = world * localScale

    /** Metres from the map target for a moving object without a fixed station origin. */
    fun east(longitude: Double) = (mercX(longitude) - x0) / localScale

    fun north(latitude: Double) = (mercY(latitude) - y0) / localScale

    /** Returns depth for painter's ordering. A negative value clips an object behind the eye. */
    fun projectMetres(east: Double, north: Double, up: Double, output: FloatArray, offset: Int) =
        projectPixels(east * horizontal, north * horizontal, up * vertical, output, offset)

    private fun projectPixels(east: Double, north: Double, up: Double, output: FloatArray, offset: Int): Double {
        val along = east * sinB + north * cosB
        val depth = focal + sinP * along - cosP * up
        if (depth < focal * 0.025) return -1.0
        val k = focal / depth
        output[offset] = (targetX + (east * cosB - north * sinB) * k).toFloat()
        output[offset + 1] = (targetY - (along * cosP + sinP * up) * k).toFloat()
        return depth
    }

    /**
     * Transform a whole station, leaving a clip code for each projected point. A nonzero common code means that the
     * whole mesh lies outside one screen edge or behind the eye.
     */
    fun project(frame: StationFrame, xyz: FloatArray, xy: FloatArray, clip: IntArray): Boolean {
        val dx = frame.x - x0
        val dy = frame.y - y0
        var shared = 31
        for (i in clip.indices) {
            val east = (dx + xyz[3 * i]) * world
            val north = (dy + xyz[3 * i + 1]) * world
            val up = xyz[3 * i + 2] * vertical
            if (projectPixels(east, north, up, xy, i * 2) < 0) {
                clip[i] = BEHIND_EYE
                shared = shared and BEHIND_EYE
                continue
            }
            val x = xy[i * 2]
            val y = xy[i * 2 + 1]
            val code = (if (x < 0) 1 else if (x > width) 2 else 0) or (if (y < 0) 4 else if (y > height) 8 else 0)
            clip[i] = code
            shared = shared and code
        }
        return shared == 0
    }
}
