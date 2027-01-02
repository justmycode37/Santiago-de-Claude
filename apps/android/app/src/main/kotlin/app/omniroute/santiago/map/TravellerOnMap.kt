package app.omniroute.santiago.map

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import org.json.JSONArray
import org.json.JSONObject

/** The traveller's dot, and where the times of their journey have them (the `follow` channel of docs/map-engine.md). */
internal class TravellerOnMap(
    private val update: (String) -> Unit,
    private val clockMs: () -> Long = SystemClock::elapsedRealtime,
) {
    private val dots = FollowMarkerController()
    private val later = Handler(Looper.getMainLooper())
    private val step = Runnable(::show)
    private var frame: MapFrame? = null
    private var heading: Float? = null
    private var said: String? = null

    /** The map has the vehicle of the ride they are on. */
    var hasRide = false
        set(value) {
            field = value
            bind()
        }

    var isRunning = false
        set(value) {
            field = value
            if (value) bind() else later.removeCallbacks(step)
        }

    fun bind(next: MapFrame) {
        frame = next
        heading = next.course ?: next.heading
        bind()
    }

    /** The phone is turned, many times a second. */
    fun turn(to: Float?) {
        if (to == heading) return
        heading = to
        bind()
    }

    private fun bind() {
        val frame = frame ?: return
        val isNew =
            dots.bind(
                follow = frame.follow,
                userLocation = frame.userLocation,
                heading = heading,
                accuracy = frame.accuracy,
                hasRide = hasRide,
                reducedMotion = frame.reducedMotion,
                nowMs = clockMs(),
            )
        if (isNew || said == null) show()
    }

    private fun show() {
        later.removeCallbacks(step)
        if (!isRunning || frame?.covered != false || frame?.unseen != false) return
        val now = dots.sample(clockMs())
        val next = now.told()
        if (next != said) {
            said = next
            update(next)
        }
        if (now.animating) later.postDelayed(step, STEP_MS)
    }

    fun release() {
        isRunning = false
    }

    internal companion object {
        /** It is drawn thirty times a second. */
        const val STEP_MS = 33L
    }
}

internal fun RenderedFollowMarkers.told(): String {
    fun dot(at: Coord, alpha: Float) =
        JSONObject().put("at", JSONArray().put(at.lat).put(at.lon)).put("alpha", alpha.toDouble())
    val all = JSONObject()
    estimatedCoord?.takeIf { it.usable() }?.let { all.put("estimated", dot(it, estimatedAlpha)) }
    gpsCoord
        ?.takeIf { it.usable() }
        ?.let {
            all.put(
                "gps",
                dot(it, gpsAlpha)
                    .put("accuracy", gpsAccuracyM?.takeIf { v -> v.isFinite() })
                    .put("heading", gpsHeading?.takeIf { v -> v.isFinite() }),
            )
        }
    return all.toString()
}
