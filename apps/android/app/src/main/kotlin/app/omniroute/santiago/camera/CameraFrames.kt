package app.omniroute.santiago.camera

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import androidx.camera.core.ImageProxy
import androidx.exifinterface.media.ExifInterface
import app.omniroute.santiago.map.Platforms
import java.io.Closeable
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal data class Pose(val heading: Float?, val elevation: Float?, val elapsed: Long, val pan: Float? = heading) {
    fun movedFrom(previous: Pose?, limit: Float = 10f): Boolean {
        if (previous == null) return false
        if (pan != null && previous.pan != null && abs(turn(pan, previous.pan)) > limit) return true
        return elevation != null && previous.elevation != null && abs(elevation - previous.elevation) > limit
    }
}

internal data class Focus(val x: Float, val y: Float, val at: Long) {
    fun region(image: Pixels): ViewBox {
        val dx = min(.5f, .38f * max(image.width, image.height) / image.width)
        val dy = min(.5f, .22f * max(image.width, image.height) / image.height)
        val cx = x.coerceIn(dx, 1f - dx)
        val cy = y.coerceIn(dy, 1f - dy)
        return ViewBox(cx - dx, cy - dy, cx + dx, cy + dy)
    }
}

internal data class FrameInput(
    val session: Any,
    val board: DepartureBoard?,
    val wanted: String?,
    val fix: CameraFix?,
    val pose: Pose?,
    val focus: Focus?,
    val platforms: Platforms?,
    val signs: Boolean,
    val vehicles: Boolean,
    val still: Boolean,
    val diagnostics: Boolean = false,
    val stationSign: Boolean = false,
)

internal data class SignFrame(
    val at: Long,
    val pose: Pose?,
    val result: StopReading?,
    val text: String,
    val focused: Boolean,
)

internal enum class FrameFault {
    CAMERA,
    PHOTO,
    MODELS,
    MEMORY,
}

internal data class FrameOutput(
    val session: Any,
    val at: Long,
    val pose: Pose?,
    val board: DepartureBoard? = null,
    val vehicles: List<VehicleLabel> = emptyList(),
    val sign: SignFrame? = null,
    val dark: Boolean = false,
    val fault: FrameFault? = null,
    val sample: CameraSample? = null,
)

/**
 * One frame in flight, no backlog. Copy and close the camera image before inference. The UI replaces the session token
 * for every target, lifecycle, still image or zoom change, so a slow answer cannot attach itself to a later scene.
 * Camera frames are neither saved nor sent.
 */
internal class CameraFrames(
    context: Context,
    private val main: Executor,
    private val onOutput: (FrameOutput) -> Unit,
) : Closeable {
    private val assets = context.applicationContext.assets
    private val power = context.getSystemService(PowerManager::class.java)
    private var lastPowerCheck = -1L
    @Volatile private var reduced = false
    private val references by lazy {
        runCatching { StopReferences { name -> assets.open(name).use { it.readBytes() } } }.getOrNull()
    }
    private var allowPhotos =
        context.getSystemService(ActivityManager::class.java)?.isLowRamDevice != true &&
            Runtime.getRuntime().maxMemory() >= 192L * 1024 * 1024
    private var photoVotes = PhotoVotes()
    private var lastPhoto: PhotoMatch? = null
    private var lastCompare = 0L
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "Santiago camera") }
    private val busy = AtomicBoolean()
    @Volatile private var closed = false
    @Volatile var input: FrameInput? = null
    @Volatile private var session: Any? = null
    private var lastFrame = 0L
    private var lastStamp = Long.MIN_VALUE
    private var lastPose: Pose? = null
    private var latestSign: SignFrame? = null
    private var lastTap = -1L
    private var signSize = 1280
    private var failed: Any? = null
    private val tracker = VehicleTracker()
    private var stops: StopReader? = null
    private var vision: VisionModels? = null
    private var colors = IntArray(0)

    /** Called on the main executor. CameraX may offer a frame just as its use case is unbound. */
    fun camera(image: ImageProxy) {
        val state = input
        val at = SystemClock.elapsedRealtime()
        val stamp = image.imageInfo.timestamp
        if (lastPowerCheck < 0 || at - lastPowerCheck >= 5_000) {
            lastPowerCheck = at
            reduced =
                power?.isPowerSaveMode == true ||
                    (Build.VERSION.SDK_INT >= 29 &&
                        (power?.currentThermalStatus ?: 0) >= PowerManager.THERMAL_STATUS_SEVERE)
        }
        val interval = if (state?.vehicles == true) (if (reduced) 520 else 260) else (if (reduced) 1_800 else 900)
        if (
            closed ||
                state == null ||
                state.still ||
                failed === state.session ||
                session === state.session && (stamp == lastStamp || at - lastFrame < interval) ||
                !busy.compareAndSet(false, true)
        ) {
            image.close()
            return
        }
        lastStamp = stamp
        lastFrame = at
        try {
            worker.execute {
                try {
                    if (!active(state)) {
                        image.close()
                        return@execute
                    }
                    val pixels =
                        try {
                            image.upright().let { bitmap ->
                                try {
                                    pixels(bitmap)
                                } finally {
                                    bitmap.recycle()
                                }
                            }
                        } finally {
                            image.close()
                        }
                    process(pixels, state, at)
                } catch (_: OutOfMemoryError) {
                    fail(state, FrameFault.MEMORY)
                } catch (_: Exception) {
                    fail(state, FrameFault.CAMERA)
                } finally {
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            busy.set(false)
            image.close()
        }
    }

    fun photo(bitmap: Bitmap, state: FrameInput) {
        if (closed) return
        worker.execute {
            if (!active(state)) return@execute
            try {
                process(pixels(bitmap), state, SystemClock.elapsedRealtime())
            } catch (_: OutOfMemoryError) {
                fail(state, FrameFault.MEMORY)
            } catch (_: Exception) {
                fail(state, FrameFault.PHOTO)
            }
        }
    }

    private fun active(state: FrameInput) = !closed && input?.session === state.session

    private fun fail(state: FrameInput, problem: FrameFault) {
        release()
        main.execute {
            if (!active(state)) return@execute
            failed = state.session
            onOutput(FrameOutput(state.session, SystemClock.elapsedRealtime(), state.pose, fault = problem))
        }
    }

    private fun pixels(bitmap: Bitmap): Pixels {
        val w = bitmap.width
        val h = bitmap.height
        if (colors.size != w * h) colors = IntArray(w * h)
        bitmap.getPixels(colors, 0, w, 0, 0, w, h)
        return Pixels(w, h, colors)
    }

    private fun process(image: Pixels, state: FrameInput, at: Long) {
        if (!active(state)) return
        if (session !== state.session || state.pose?.movedFrom(lastPose) == true) {
            session = state.session
            latestSign = null
            stops?.clearSigns()
            tracker.reset()
            photoVotes = PhotoVotes()
            lastPhoto = null
            lastCompare = 0L
            if (state.vehicles) vision?.releasePhotos()
        }
        lastPose = state.pose
        val freshBoard = state.board?.takeIf { it.fresh(at) }
        val dark = image.dark()
        val tap = state.focus?.takeIf { it.at != lastTap && (state.still || at - it.at in 0..2_500) }
        val pulse = state.signs && (latestSign == null || at - (latestSign?.at ?: 0L) >= 3_000)
        try {
            val models =
                vision ?: VisionModels { name -> assets.open(name).use { it.readBytes() } }.also { vision = it }
            val searching = state.vehicles && !state.still
            val beforeDetect = SystemClock.elapsedRealtime()
            val detections = if (searching) models.vehicles(image, reduced) else emptyList()
            val detectionMs = SystemClock.elapsedRealtime() - beforeDetect
            var readMs = 0L
            var photoMs = 0L
            var lines = 0
            var readKind = "idle"
            if (!active(state)) return
            tracker.detect(at, state.pose?.pan, detections, freshBoard)
            val target = tracker.target(at)
            // Never spend a long full-frame pass on a vehicle already in view.
            if (state.still || tap != null || (state.signs && !searching) || (pulse && detections.isEmpty())) {
                if (tap != null) lastTap = tap.at
                val crop = tap?.region(image) ?: ViewBox.Full
                val precise = state.still || tap != null
                val started = SystemClock.elapsedRealtime()
                val readings =
                    models.read(
                        image,
                        crop,
                        longSide = if (precise) 1280 else if (reduced) min(768, signSize) else signSize,
                        maxLines = if (precise) 30 else 16,
                    ) {
                        active(state)
                    }
                if (!active(state)) return
                val took = SystemClock.elapsedRealtime() - started
                readMs = took
                lines = readings.size
                readKind = if (tap != null) "tap" else "sign"
                if (!precise) {
                    if (took > 1_000) signSize = max(768, signSize - 256)
                    else if (took < 400) signSize = min(1280, signSize + 128)
                }
                if (searching) tracker.read(crop, readings)
                val words =
                    if (state.stationSign) stationSignText(readings)
                    else readings.filter { it.score >= .65f }.take(3).joinToString(" · ") { it.text }.take(96)
                val sign =
                    if (state.stationSign) null
                    else
                        state.platforms?.let { db ->
                            val reader =
                                stops?.takeIf { it.platforms === db }
                                    ?: StopReader(db, references).also {
                                        stops?.close()
                                        stops = it
                                    }
                            reader.scan(
                                readings,
                                image.width.toFloat() / image.height,
                                state.fix,
                                state.pose?.heading,
                                freshBoard,
                                state.wanted,
                                state.still,
                                at,
                            )
                        }
                latestSign = SignFrame(at, state.pose, sign, words, tap != null)
                if (!searching && sign?.evidence == StopEvidence.NEARBY && allowPhotos && !reduced && tap == null) {
                    // A cold photo comparison needn't hold up the first, GPS-only answer.
                    val preliminary = FrameOutput(state.session, at, state.pose, sign = latestSign, dark = dark)
                    if (lastCompare == 0L) main.execute { if (active(state)) onOutput(preliminary) }
                    val beforePhoto = SystemClock.elapsedRealtime()
                    val ranked = comparePhotos(models, image, sign, state, at)
                    photoMs = SystemClock.elapsedRealtime() - beforePhoto
                    latestSign = latestSign?.copy(result = ranked)
                }
            } else if (target != null) {
                val started = SystemClock.elapsedRealtime()
                val readings = models.read(image, target, display = true) { active(state) }
                readMs = SystemClock.elapsedRealtime() - started
                readKind = "display"
                lines = readings.size
                tracker.read(target, readings)
            }
            val labels = tracker.labels(at)
            val sample =
                if (!state.diagnostics) null
                else
                    CameraSample(
                        at,
                        image.width,
                        image.height,
                        models.detectorName.takeIf { searching },
                        detectionMs,
                        detections,
                        readMs,
                        readKind,
                        lines,
                        latestSign?.result?.evidence,
                        photoMs,
                        SystemClock.elapsedRealtime() - at,
                        freshBoard?.let { at - it.receivedAt },
                        freshBoard?.complete,
                        labels.map { CameraSample.Decision(it.box, it.verdict, it.observations, it.confidence) },
                        reduced,
                    )
            val output =
                FrameOutput(state.session, at, state.pose, freshBoard, labels, latestSign, dark, sample = sample)
            main.execute { if (active(state)) onOutput(output) }
        } catch (_: Exception) {
            fail(state, FrameFault.MODELS)
        } catch (_: LinkageError) {
            fail(state, FrameFault.MODELS)
        }
    }

    private fun comparePhotos(
        models: VisionModels,
        image: Pixels,
        reading: StopReading,
        state: FrameInput,
        at: Long,
    ): StopReading {
        val data = references ?: return reading
        val nearby = listOf(reading.place) + reading.alternatives
        val pool = nearby.filter { it.hasDistM() && it.distM <= 250 }
        if (pool.isEmpty()) return reading
        if (at - lastCompare >= 1_800 || lastCompare == 0L) {
            lastCompare = at
            try {
                val candidates = pool.associateWith(data::photos)
                if (candidates.values.all { it.isEmpty() } || !active(state)) return reading
                val vector = models.photo(image, data.projection)
                lastPhoto = photoVotes.select(candidates, vector, state.pose?.heading, state.still)
            } catch (_: Exception) {
                // The photo tie-break is optional. A bad tile or unsupported operator must not stop OCR.
                allowPhotos = false
                models.releasePhotos()
                return reading
            } catch (_: OutOfMemoryError) {
                allowPhotos = false
                models.releasePhotos()
                return reading
            }
        }
        val match = lastPhoto ?: return reading
        val choice = pool.firstOrNull { it.id == match.place.id } ?: return reading
        return reading.copy(
            place = choice,
            credit = match.credit,
            visuallySimilar = true,
            edges = emptyList(),
            signEdge = null,
            side = null,
            alternatives = nearby.filter { it.id != choice.id },
        )
    }

    private fun release() {
        vision?.close()
        vision = null
        tracker.close()
        stops?.close()
        stops = null
        colors = IntArray(0)
    }

    override fun close() {
        if (closed) return
        closed = true
        input = null
        worker.execute { release() }
        worker.shutdown()
    }
}

private fun Pixels.dark(): Boolean {
    var sum = 0L
    var count = 0
    for (i in argb.indices step max(1, argb.size / 2048)) {
        val color = argb[i]
        sum += (color shr 16 and 255) * 3 + (color shr 8 and 255) * 6 + (color and 255)
        count++
    }
    return sum < count * 450L
}

/** PreviewView and analysis share CameraController's viewport. Crop first, then rotate upright. */
private fun ImageProxy.upright(): Bitmap {
    val source = toBitmap()
    val crop = cropRect
    val matrix = Matrix().apply { postRotate(imageInfo.rotationDegrees.toFloat()) }
    val result = Bitmap.createBitmap(source, crop.left, crop.top, crop.width(), crop.height(), matrix, false)
    if (result !== source) source.recycle()
    return result
}

/** Decode only the picked image, bounded in memory, and respect EXIF on the two pre-ImageDecoder APIs. */
internal suspend fun openPhoto(context: Context, uri: Uri): Bitmap =
    withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        if (Build.VERSION.SDK_INT >= 28) {
            val source = ImageDecoder.createSource(resolver, uri)
            return@withContext ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val w = info.size.width
                val h = info.size.height
                val scale = min(1f, 1920f / max(w, h))
                decoder.setTargetSize(max(1, (w * scale).roundToInt()), max(1, (h * scale).roundToInt()))
            }
        }
        val orientation = runCatching {
            resolver.openInputStream(uri)?.use {
                ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            }
        }
            .getOrNull()
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
        require(options.outWidth > 0 && options.outHeight > 0)
        options.inJustDecodeBounds = false
        while (max(options.outWidth, options.outHeight) / options.inSampleSize.coerceAtLeast(1) > 2_560) {
            options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
        }
        val bitmap =
            requireNotNull(resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) })
        val transform =
            Matrix().apply {
                when (orientation) {
                    ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> setScale(-1f, 1f)
                    ExifInterface.ORIENTATION_FLIP_VERTICAL -> setScale(1f, -1f)
                    ExifInterface.ORIENTATION_ROTATE_90 -> setRotate(90f)
                    ExifInterface.ORIENTATION_ROTATE_180 -> setRotate(180f)
                    ExifInterface.ORIENTATION_ROTATE_270 -> setRotate(-90f)
                    ExifInterface.ORIENTATION_TRANSPOSE -> {
                        setRotate(90f)
                        postScale(-1f, 1f)
                    }
                    ExifInterface.ORIENTATION_TRANSVERSE -> {
                        setRotate(-90f)
                        postScale(-1f, 1f)
                    }
                }
            }
        val upright = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, transform, false)
        if (upright !== bitmap) bitmap.recycle()
        upright
    }
