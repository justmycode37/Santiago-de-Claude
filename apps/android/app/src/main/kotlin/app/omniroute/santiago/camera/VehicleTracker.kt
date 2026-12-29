package app.omniroute.santiago.camera

import java.io.Closeable
import kotlin.math.abs
import org.json.JSONArray
import org.json.JSONObject

internal data class VehicleLabel(
    val box: ViewBox,
    val names: List<Display>,
    val verdict: Verdict,
    val raw: String = "",
    val observations: Int = 0,
    val confidence: Float = 0f,
)

/** Both detectors read the same picture on one worker. The rules use seconds on the camera clock. */
internal class VehicleTracker : Closeable {
    private val sight = Sight()
    private var displays: Displays? = null
    private var lastHeading: Float? = null
    private var at = -1L
    private var boxes = emptyList<Detection>()
    private var view: JSONObject? = null

    fun reset() {
        sight.ask("reset")
        view = null
        boxes = emptyList()
        at = -1L
        lastHeading = null
    }

    override fun close() {
        reset()
        displays = null
        sight.close()
    }

    fun detect(now: Long, heading: Float?, detections: List<Detection>, current: DepartureBoard?) {
        if (now <= at) return
        val was = lastHeading
        if (heading != null && was != null && abs(turn(heading, was)) > 12f) reset()
        lastHeading = heading
        at = now
        boxes = detections
        val seconds = now / 1000.0
        if (displays == null || current !== displays?.board) displays = Displays(current, sight, seconds)
        val dets = JSONArray()
        for (d in detections) dets.put(JSONObject().put("box", d.box.json()).put("score", d.score.toDouble()))
        val frame = JSONObject().put("at", seconds).put("dets", dets).put("raw", true)
        view = sight.ask("frame", frame)
    }

    fun target(now: Long): ViewBox? {
        if (boxes.isEmpty()) return null
        val answer = sight.ask("target", JSONObject().put("at", now / 1000.0).put("road", false)) ?: return null
        return boxes.getOrNull(answer.optInt("index", -1))?.box?.region(-.06f, -.06f, 1.06f, .72f)
    }

    fun read(region: ViewBox, text: List<Reading>) {
        if (boxes.isEmpty() || view == null) return
        val seconds = at / 1000.0
        val board = displays?.board
        val words =
            JSONObject()
                .put("at", seconds)
                .put("capturedAt", seconds)
                .put("remember", board != null && board.complete && board.fresh(at))
                .put("region", region.json())
                .put("texts", text.json())
        view = sight.ask("words", words)
    }

    fun labels(now: Long): List<VehicleLabel> {
        val snapshot = view ?: return emptyList()
        if (now < at || now / 1000.0 > snapshot.optDouble("visibleUntil", -1.0)) return emptyList()
        val tracks = snapshot.getJSONArray("tracks")
        val shown = displays ?: return emptyList()
        val labels = buildList {
            for (i in 0 until tracks.length()) {
                val track = tracks.getJSONObject(i)
                val box = boxes.getOrNull(track.getInt("index"))?.box ?: continue
                shown.label(box, track, now)?.let { add(it) }
            }
        }
        if (labels.count { it.verdict == Verdict.YOURS } <= 1) return labels
        return labels.map { if (it.verdict == Verdict.YOURS) it.copy(verdict = Verdict.DISPLAY) else it }
    }
}

internal fun turn(to: Float, from: Float) = ((to - from + 540f) % 360f) - 180f
