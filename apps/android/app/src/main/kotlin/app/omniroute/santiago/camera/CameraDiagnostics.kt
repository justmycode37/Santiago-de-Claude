package app.omniroute.santiago.camera

import java.util.ArrayDeque
import org.json.JSONArray
import org.json.JSONObject

/**
 * Opt-in field timing. Keep only geometry, timings and decision categories. The log has no pixels, OCR text, station
 * names, coordinates, trip identifiers or wall-clock timestamps.
 */
internal data class CameraSample(
    val at: Long,
    val width: Int,
    val height: Int,
    val detector: String?,
    val detectionMs: Long,
    val objects: List<Detection>,
    val readMs: Long,
    val readKind: String,
    val lines: Int,
    val sign: StopEvidence?,
    val photoMs: Long,
    val totalMs: Long,
    val boardAgeMs: Long?,
    val complete: Boolean?,
    val decisions: List<Decision>,
    val reduced: Boolean,
) {
    data class Decision(val box: ViewBox, val verdict: Verdict, val frames: Int, val confidence: Float)

    fun summary(): String =
        listOfNotNull(
                "$width×$height",
                detector?.let { "$it $detectionMs ms" },
                if (readMs > 0) "$readKind $readMs ms" else null,
                if (photoMs > 0) "DINO $photoMs ms" else null,
                if (reduced) "↓" else null,
                if (detector != null) objects.size.toString() + " → " + decisions.size else null,
            )
            .joinToString(" · ")

    fun json(start: Long): JSONObject {
        fun ViewBox.json() =
            JSONArray().put(left.toDouble()).put(top.toDouble()).put(right.toDouble()).put(bottom.toDouble())
        return JSONObject()
            .put("elapsedMs", at - start)
            .put("width", width)
            .put("height", height)
            .put("detector", detector)
            .put("detectMs", detectionMs)
            .put(
                "boxes",
                JSONArray().also { rows ->
                    for (d in objects) rows.put(JSONObject().put("box", d.box.json()).put("score", d.score.toDouble()))
                },
            )
            .put("ocrMs", readMs)
            .put("region", readKind)
            .put("lines", lines)
            .put("stopEvidence", sign?.name)
            .put("photoMs", photoMs)
            .put("pipelineMs", totalMs)
            .put("boardAgeMs", boardAgeMs)
            .put("boardComplete", complete)
            .put("reduced", reduced)
            .put(
                "decisions",
                JSONArray().also { rows ->
                    for (d in decisions) rows.put(
                        JSONObject()
                            .put("box", d.box.json())
                            .put("label", d.verdict.name)
                            .put("frames", d.frames)
                            .put("confidence", d.confidence.toDouble()),
                    )
                },
            )
    }
}

internal class CameraLog {
    private val samples = ArrayDeque<CameraSample>()

    private fun trim(now: Long) {
        while (samples.isNotEmpty() && now - samples.first.at > 10_000) samples.removeFirst()
    }

    fun add(sample: CameraSample) {
        trim(sample.at)
        if (samples.isEmpty() || samples.last.at < sample.at) samples.addLast(sample)
        while (samples.size > 64) samples.removeFirst()
    }

    fun export(now: Long): String? {
        trim(now)
        val start = samples.firstOrNull()?.at ?: return null
        val rows = JSONArray()
        for (sample in samples) rows.put(sample.json(start))
        return JSONObject().put("format", "santiago-android-camera/1").put("samples", rows).toString()
    }
}
