package app.omniroute.santiago.camera

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Coordinates always refer to the camera's upright, visible rectangle, in [0, 1]. */
internal data class ViewBox(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width
        get() = right - left

    val height
        get() = bottom - top

    val area
        get() = width * height

    val x
        get() = (left + right) * 0.5f

    val y
        get() = (top + bottom) * 0.5f

    fun contains(b: ViewBox) = b.left >= left && b.right <= right && b.top >= top && b.bottom <= bottom

    fun intersection(b: ViewBox) =
        max(0f, min(right, b.right) - max(left, b.left)) * max(0f, min(bottom, b.bottom) - max(top, b.top))

    fun iou(b: ViewBox): Float {
        val shared = intersection(b)
        return if (shared <= 0f) 0f else shared / (area + b.area - shared)
    }

    fun union(b: ViewBox) = ViewBox(min(left, b.left), min(top, b.top), max(right, b.right), max(bottom, b.bottom))

    fun region(x0: Float, y0: Float, x1: Float, y1: Float) =
        ViewBox(
            (left + x0 * width).coerceIn(0f, 1f),
            (top + y0 * height).coerceIn(0f, 1f),
            (left + x1 * width).coerceIn(0f, 1f),
            (top + y1 * height).coerceIn(0f, 1f),
        )

    companion object {
        val Full = ViewBox(0f, 0f, 1f, 1f)
    }
}

internal data class Reading(val text: String, val score: Float, val box: ViewBox)

internal data class Detection(val box: ViewBox, val score: Float)

internal class Pixels(val width: Int, val height: Int, val argb: IntArray) {
    init {
        require(width > 0 && height > 0 && argb.size == width * height)
    }
}

internal enum class Prep {
    DETECT_TEXT,
    READ_TEXT,
    DETECT_VEHICLE,
    PHOTO,
}

/**
 * Sampling tables are per axis, not per output pixel. For small, distant displays use OpenCV's cubic kernel. When
 * shrinking, integrate adjacent pixels instead of sampling single dots of an LED grid. See apps/web/src/ppocr.ts and
 * src/yolox.ts.
 */
private class Axis(start: Float, span: Float, count: Int, maxIndex: Int, stride: Int) {
    private val step = span / count
    val taps = if (step < 1) 4 else ceil(step).toInt() + 1
    val offsets = IntArray(count * taps)
    val weights = FloatArray(count * taps)

    init {
        for (i in 0 until count) {
            val a = start + i * step
            val mid = a + (step - 1) * .5f
            val from = if (step < 1) floor(mid).toInt() - 1 else floor(a).toInt()
            for (j in 0 until taps) {
                val index = from + j
                offsets[i * taps + j] = index.coerceIn(0, maxIndex) * stride
                weights[i * taps + j] =
                    if (step < 1) {
                        val u = abs(mid - index)
                        if (u <= 1) (1.25f * u - 2.25f) * u * u + 1 else ((-.75f * u + 3.75f) * u - 6) * u + 3
                    } else {
                        (min(a + step, index + 1f) - max(a, index.toFloat())).coerceAtLeast(0f) / step
                    }
            }
        }
    }
}

/** Channel-first into one reusable buffer. PP-OCR and YOLO take BGR, DINOv2 takes RGB. */
internal fun Pixels.prepare(
    box: ViewBox,
    w: Int,
    h: Int,
    tensorWidth: Int,
    tensorHeight: Int,
    prep: Prep,
    out: FloatArray,
) {
    val cols = Axis(box.left * width, box.width * width, w, width - 1, 1)
    val rows = Axis(box.top * height, box.height * height, h, height - 1, width)
    val plane = tensorWidth * tensorHeight
    if (w < tensorWidth || h < tensorHeight) {
        out.fill(if (prep == Prep.DETECT_VEHICLE) 114f else 0f, 0, plane * 3)
    }
    for (y in 0 until h) for (x in 0 until w) {
        var red = 0f
        var green = 0f
        var blue = 0f
        val firstX = x * cols.taps
        val firstY = y * rows.taps
        for (j in firstY until firstY + rows.taps) {
            val ky = rows.weights[j]
            if (ky == 0f) continue
            val row = rows.offsets[j]
            for (i in firstX until firstX + cols.taps) {
                val k = cols.weights[i] * ky
                val pixel = argb[row + cols.offsets[i]]
                red += k * (pixel shr 16 and 255)
                green += k * (pixel shr 8 and 255)
                blue += k * (pixel and 255)
            }
        }
        val p = y * tensorWidth + x
        when (prep) {
            Prep.DETECT_VEHICLE -> {
                out[p] = blue
                out[plane + p] = green
                out[2 * plane + p] = red
            }
            Prep.DETECT_TEXT -> {
                out[p] = (blue.coerceIn(0f, 255f) / 255f - .485f) / .229f
                out[plane + p] = (green.coerceIn(0f, 255f) / 255f - .456f) / .224f
                out[2 * plane + p] = (red.coerceIn(0f, 255f) / 255f - .406f) / .225f
            }
            Prep.READ_TEXT -> {
                out[p] = blue.coerceIn(0f, 255f) / 127.5f - 1
                out[plane + p] = green.coerceIn(0f, 255f) / 127.5f - 1
                out[2 * plane + p] = red.coerceIn(0f, 255f) / 127.5f - 1
            }
            Prep.PHOTO -> {
                out[p] = (red.coerceIn(0f, 255f) / 255f - .485f) / .229f
                out[plane + p] = (green.coerceIn(0f, 255f) / 255f - .456f) / .224f
                out[2 * plane + p] = (blue.coerceIn(0f, 255f) / 255f - .406f) / .225f
            }
        }
    }
}
