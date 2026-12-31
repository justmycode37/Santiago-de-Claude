package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.tan
import org.json.JSONArray
import org.json.JSONObject

/** A sign for what comes next on the way: the step it starts, how far ahead it is, its turn or change of floor. */
data class StationCue(
    val step: Int,
    val metres: Int,
    val kind: StationRouter.StepKind,
    val turn: StationRouter.Turn?,
    val dir: String?,
    /** The floor it leads to, as the signs number it. */
    val toNumber: Double,
)

/**
 * First person: the walk at eye height (1.65 m) and true heights. Where one looks comes with the walk
 * ([StationPlayClock]). World coordinates are (x east, height, −y).
 */
object StationFirstPerson {
    const val EYE = 1.65
    /** Underground enclosure fog range (metres); outdoors uses [OUTDOOR_FOG_NEAR]..[OUTDOOR_FOG_FAR]. */
    const val FOG_NEAR = 28.0
    const val FOG_FAR = 140.0
    const val OUTDOOR_FOG_NEAR = 135.0
    const val OUTDOOR_FOG_FAR = 380.0
    /** How far one tap on the step buttons moves you along the way. */
    const val STRIDE = 4.0

    /** A unit look direction in world terms (x east, y up, z south). */
    data class Look(val x: Double, val y: Double, val z: Double) {
        val yaw: Double
            get() = atan2(z, x)

        val pitch: Double
            get() = asin(y.coerceIn(-1.0, 1.0))

        companion object {
            fun of(yaw: Double, pitch: Double) = Look(cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw))
        }
    }

    /**
     * Turns the view towards [to], or along a line whichever way is nearer; smoothly where a time has passed. Up and
     * down it goes 20 degrees at most.
     */
    internal fun turn(from: Look, to: Look? = null, axis: XY? = null, dt: Double? = null): Look {
        fun Look.v() = JSONArray().put(x).put(y).put(z)
        val input = JSONObject().put("from", from.v()).put("to", to?.v()).put("axis", axis?.pair()).put("dt", dt)
        val a = StationViewer("look", input).result as? JSONArray ?: return from
        return Look(a.getDouble(0), a.getDouble(1), a.getDouble(2))
    }

    /** The camera at [eye] looking along [look]: an orbit 0.6 m round a point just in front of the eye. */
    fun camera(eye: DoubleArray, look: Look, fovDeg: Double): StationCamera {
        val d = 0.6
        // StationCamera: eye = target + d·(cos p·sin yaw, sin p, cos p·cos yaw), so that vector is −look
        val yaw = atan2(-look.x, -look.z)
        val pitch = asin((-look.y).coerceIn(-1.0, 1.0))
        return StationCamera(
            eye[0] + look.x * d,
            eye[1] + look.y * d,
            eye[2] + look.z * d,
            d,
            yaw,
            pitch,
            fovDeg,
            firstPerson = true,
        )
    }

    /** What a first-person camera looks along. */
    fun lookOf(c: StationCamera): Look {
        val cp = cos(c.pitch)
        return Look(-cp * sin(c.yaw), -sin(c.pitch), -cp * cos(c.yaw))
    }

    /** A vertical field of view that keeps about 60° across on a tall screen and 38° up and down on a wide one. */
    fun fovFor(aspect: Double): Double {
        if (aspect <= 0) return 60.0
        val wide = Math.toDegrees(2 * atan(tan(Math.toRadians(30.0)) / aspect))
        return wide.coerceIn(38.0, 75.0)
    }

    /**
     * The next sign on the way from [along]: the first later step that turns (not straight on), or changes floor; its
     * distance from where you are, in whole metres. Null after the last one.
     */
    fun cueAhead(route: StationRouter.Route, along: Double): StationCue? {
        val i = route.markers.indexOfFirst { it.cueUntil != null && along <= it.cueUntil }
        if (i < 0) return null
        val s = route.steps[i]
        val metres = Math.round(route.distanceOfStep(i) - along).toInt()
        return StationCue(i, metres, s.kind, s.turn, s.dir, route.markers[i].toNumber)
    }

    /** At a lift the last step at the same distance takes over. */
    fun stepAt(r: StationRouter.Route, along: Double): Int =
        r.markers.indexOfLast { it.begin <= along }.coerceAtLeast(0)

    fun wrap(a: Double): Double {
        var d = a
        while (d > PI) d -= 2 * PI
        while (d <= -PI) d += 2 * PI
        return d
    }
}
