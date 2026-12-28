package app.omniroute.santiago.camera

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtLoggingLevel
import ai.onnxruntime.OrtSession
import java.io.Closeable
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** CameraX and the file picker share this reader on a single worker. No frame leaves the phone. */
internal class VisionModels(private val asset: (String) -> ByteArray) : Closeable {
    private val env = OrtEnvironment.getEnvironment().apply { setTelemetry(false) }
    private val options =
        OrtSession.SessionOptions().apply {
            setIntraOpNumThreads(2)
            setInterOpNumThreads(1)
            setSessionLogLevel(OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR)
            // Variable-sized crops would otherwise grow an arena for each model on the biggest picture.
            setCPUArenaAllocator(false)
            setMemoryPatternOptimization(false)
            addConfigEntry("session.intra_op.allow_spinning", "0")
        }

    private val sessions = mutableMapOf<String, OrtSession>()
    private var input = FloatArray(0)
    private var direct: FloatBuffer? = null
    private var vehicleModel = TINY
    private var detectionCount = 0
    private var detectionTime = 0L

    private fun run(
        model: String,
        image: Pixels,
        box: ViewBox,
        prep: Prep,
        width: Int,
        height: Int,
        w: Int = width,
        h: Int = height,
    ): FloatArray {
        val session = sessions.getOrPut(model) { env.createSession(asset("public/models/$model"), options) }
        val size = width * height * 3
        if (input.size < size) {
            input = FloatArray(size)
            direct = ByteBuffer.allocateDirect(size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        }
        image.prepare(box, w, h, width, height, prep, input)
        val buffer = checkNotNull(direct)
        buffer.clear()
        buffer.put(input, 0, size)
        buffer.flip()
        val shape = longArrayOf(1, 3, height.toLong(), width.toLong())
        OnnxTensor.createTensor(env, buffer, shape).use { tensor ->
            session.run(mapOf(session.inputNames.first() to tensor)).use { results ->
                val value = if (prep == Prep.PHOTO) results.get("last_hidden_state").get() else results[0]
                val output = (value as OnnxTensor).floatBuffer
                return FloatArray(output.remaining()).also { output.get(it) }
            }
        }
    }

    /** PP-OCRv5 mobile detector + Latin recogniser. Display crops include the taller line number. */
    fun read(
        image: Pixels,
        region: ViewBox = ViewBox.Full,
        display: Boolean = false,
        longSide: Int = if (display) 640 else 1280,
        maxLines: Int = if (display) 8 else 30,
        active: () -> Boolean = { true },
    ): List<Reading> {
        val iw = image.width * region.width
        val ih = image.height * region.height
        if (iw < 5 || ih < 5) return emptyList()
        val scale = min(2f, longSide.coerceIn(320, 1280).toFloat() / max(iw, ih))
        val width = max(1, (iw * scale / 32).roundToInt()) * 32
        val height = max(1, (ih * scale / 32).roundToInt()) * 32
        val probs = run(DETECT, image, region, Prep.DETECT_TEXT, width, height)
        val lines = textRegions(probs, width, height)
        val output = mutableListOf<Reading>()
        for (rect in lines.take(maxLines.coerceIn(1, 30))) {
            if (!active()) break
            val pad = if (display) rect.height * .2f else 0f
            val box = region.region(rect.left, max(0f, rect.top - pad), rect.right, min(1f, rect.bottom + pad))
            val rw = box.width * image.width
            val rh = box.height * image.height
            if (rw < 5 || rh < 5) continue
            val w = ceil(48f * rw / rh).toInt().coerceIn(16, 960)
            val data = run(READ, image, box, Prep.READ_TEXT, max(320, w), 48, w)
            val (text, score) = readCtc(data)
            if (text.isNotBlank()) output += Reading(text, score, box)
        }
        return output
    }

    /** YOLOX-tiny uses the same int8 weights as the web app, with nano on slower chips. */
    fun vehicles(image: Pixels, reduced: Boolean = false): List<Detection> {
        if (reduced && vehicleModel == TINY) useNano()
        val scale = 416f / max(image.width, image.height)
        val w = (image.width * scale).roundToInt().coerceIn(1, 416)
        val h = (image.height * scale).roundToInt().coerceIn(1, 416)
        val cold = vehicleModel !in sessions
        val start = System.nanoTime()
        val raw =
            try {
                run(vehicleModel, image, ViewBox.Full, Prep.DETECT_VEHICLE, 416, 416, w, h)
            } catch (e: Exception) {
                if (vehicleModel == NANO) throw e
                useNano()
                return vehicles(image)
            }
        if (!cold && vehicleModel == TINY) {
            detectionTime += System.nanoTime() - start
            detectionCount++
            if (detectionCount >= 8 && detectionTime / detectionCount > 220_000_000L) useNano()
        }
        return vehicleBoxes(raw, image.width * scale, image.height * scale)
    }

    private fun useNano() {
        sessions.remove(TINY)?.close()
        vehicleModel = NANO
    }

    val detectorName
        get() = if (vehicleModel == TINY) "tiny" else "nano"

    /** Scan only. The correspondence index uses the centre square resized to 224 px. */
    fun photo(image: Pixels, projection: PhotoProjection): FloatArray {
        val side = min(image.width, image.height)
        val dx = (image.width - side) * .5f / image.width
        val dy = (image.height - side) * .5f / image.height
        val raw = run(PHOTO, image, ViewBox(dx, dy, 1 - dx, 1 - dy), Prep.PHOTO, 224, 224)
        return projection.fingerprint(raw)
    }

    fun releasePhotos() {
        sessions.remove(PHOTO)?.close()
    }

    override fun close() {
        sessions.values.forEach { it.close() }
        sessions.clear()
        options.close()
        direct = null
        input = FloatArray(0)
    }

    private companion object {
        const val DETECT =
            "hf/PaddlePaddle/PP-OCRv5_mobile_det_onnx/e6f4fa85f00e168c862bc462aebca69eef9b3d3d/inference.onnx"
        const val READ =
            "hf/PaddlePaddle/latin_PP-OCRv5_mobile_rec_onnx/89d3a50e2c27e2e7cceeab0e944c25c807d5db4f/inference.onnx"
        const val TINY = "yolox/yolox_tiny_int8.onnx"
        const val NANO = "yolox/yolox_nano.onnx"
        const val PHOTO =
            "hf/onnx-community/dinov2-small/8b1f705a3a7f6f062f6bdd21986c1583d3ef105d/onnx/model_quantized.onnx"
    }
}

/** DB detector. Dilate one pixel to connect LED dots, then grow each confident component. */
internal fun textRegions(prob: FloatArray, width: Int, height: Int): List<ViewBox> {
    require(prob.size == width * height)
    val mark = BooleanArray(prob.size)
    for (i in prob.indices) if (prob[i] > .3f) {
        val right = (i + 1) % width != 0
        mark[i] = true
        if (right) mark[i + 1] = true
        if (i + width < prob.size) {
            mark[i + width] = true
            if (right) mark[i + width + 1] = true
        }
    }
    val stack = IntArray(prob.size)
    var size = 0
    fun add(p: Int) {
        if (mark[p]) {
            mark[p] = false
            stack[size++] = p
        }
    }
    val boxes = mutableListOf<Pair<Int, ViewBox>>()
    for (i in mark.indices) {
        if (!mark[i]) continue
        add(i)
        var left = width
        var top = height
        var right = 0
        var bottom = 0
        var total = 0f
        var count = 0
        while (size > 0) {
            val p = stack[--size]
            val x = p % width
            val y = p / width
            if (prob[p] > .3f) {
                total += prob[p]
                count++
            }
            left = min(left, x)
            right = max(right, x + 1)
            top = min(top, y)
            bottom = max(bottom, y + 1)
            if (x > 0) add(p - 1)
            if (x + 1 < width) add(p + 1)
            if (y > 0) add(p - width)
            if (y + 1 < height) add(p + width)
        }
        if (count < 6 || total / count < .6f) continue
        val w = right - left
        val h = bottom - top
        val gap = w * h * .8f / (w + h)
        boxes +=
            w * h to
                ViewBox(
                    max(0f, (left - gap) / width),
                    max(0f, (top - gap) / height),
                    min(1f, (right + gap) / width),
                    min(1f, (bottom + gap) / height),
                )
    }
    return boxes.sortedByDescending { it.first }.map { it.second }
}

/** Greedy CTC: drop blanks and repeated class indices, average retained probabilities. */
internal fun readCtc(data: FloatArray): Pair<String, Float> {
    val classes = latinChars.size
    require(data.size % classes == 0)
    var previous = -1
    var total = 0f
    var count = 0
    val text = buildString {
        for (start in data.indices step classes) {
            var best = 0
            for (i in 1 until classes) if (data[start + i] > data[start + best]) best = i
            if (best > 0 && best != previous) {
                appendCodePoint(latinChars[best])
                total += data[start + best]
                count++
            }
            previous = best
        }
    }
        .trim()
    return text to (if (count == 0) 0f else total / count)
}

/** COCO's best class must be bus (5) or train (6). Trams can match either. */
internal fun vehicleBoxes(raw: FloatArray, width: Float, height: Float): List<Detection> {
    require(raw.size == 3549 * 85)
    val found = mutableListOf<Detection>()
    var offset = -85
    for (stride in intArrayOf(8, 16, 32)) {
        val side = 416 / stride
        for (y in 0 until side) for (x in 0 until side) {
            offset += 85
            val certainty = raw[offset + 4]
            if (certainty < .3f) continue
            var best = 0
            for (c in 1 until 80) if (raw[offset + 5 + c] > raw[offset + 5 + best]) best = c
            if (best != 5 && best != 6) continue
            val score = certainty * raw[offset + 5 + best]
            if (score < .3f) continue
            val cx = (raw[offset] + x) * stride
            val cy = (raw[offset + 1] + y) * stride
            val halfW = exp(raw[offset + 2]) * stride * .5f
            val halfH = exp(raw[offset + 3]) * stride * .5f
            val box =
                ViewBox(
                    max(0f, (cx - halfW) / width),
                    max(0f, (cy - halfH) / height),
                    min(1f, (cx + halfW) / width),
                    min(1f, (cy + halfH) / height),
                )
            if (box.width > 0 && box.height > 0) found += Detection(box, score)
        }
    }
    val output = mutableListOf<Detection>()
    for (candidate in found.sortedByDescending { it.score }) {
        if (output.none { it.box.iou(candidate.box) >= .45f }) output += candidate
        if (output.size == 6) break
    }
    return output
}
