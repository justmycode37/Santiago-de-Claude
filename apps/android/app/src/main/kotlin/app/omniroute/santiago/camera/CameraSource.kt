package app.omniroute.santiago.camera

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.SystemClock
import android.util.Size
import android.view.GestureDetector
import android.view.MotionEvent
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.TorchState
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.view.CameraController
import androidx.camera.view.LifecycleCameraController
import androidx.camera.view.PreviewView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.Observer
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kotlin.math.atan2
import kotlin.math.hypot
import kotlinx.coroutines.delay

@Composable
internal fun cameraResumed(): Boolean {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var resumed by
        remember(lifecycle) {
            mutableStateOf(lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
        }
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, _ ->
            resumed = lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    return resumed
}

internal const val CAMERA_POSE_SAMPLING_US = 75_000
internal const val CAMERA_POSE_MIN_INTERVAL_MS = 60L

internal fun shouldThrottleCameraPose(nowMs: Long, lastElapsedMs: Long?): Boolean =
    lastElapsedMs != null && nowMs - lastElapsedMs < CAMERA_POSE_MIN_INTERVAL_MS

/** What [cameraPose] turns with; null where it depends on the map's own compass. */
internal fun cameraRotationSensor(sensors: SensorManager?): Sensor? =
    sensors?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        ?: sensors?.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)

/**
 * The rear camera looks along the phone's negative Z axis. Project that vector onto magnetic east/north, then correct
 * to true north. Never rotate an arrow with stale data.
 */
@Composable
internal fun cameraPose(active: Boolean, position: Coord?, fallback: Float?, elapsed: Long): Pose? {
    val context = LocalContext.current
    val sensors = remember(context) { context.getSystemService(Context.SENSOR_SERVICE) as SensorManager }
    val rotation = remember(sensors) { cameraRotationSensor(sensors) }
    val correction by
        rememberUpdatedState(
            remember(position) {
                position?.let {
                    GeomagneticField(it.lat.toFloat(), it.lon.toFloat(), 0f, System.currentTimeMillis()).declination
                } ?: 0f
            },
        )
    val fallbackAt = remember(fallback, active) { SystemClock.elapsedRealtime() }
    var pose by remember(active) { mutableStateOf<Pose?>(null) }
    DisposableEffect(active, rotation, sensors) {
        if (!active || rotation == null) return@DisposableEffect onDispose {}
        val matrix = FloatArray(9)
        val listener =
            object : SensorEventListener {
                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
                    if (accuracy == SensorManager.SENSOR_STATUS_UNRELIABLE) pose = null
                }

                override fun onSensorChanged(event: SensorEvent) {
                    val now = SystemClock.elapsedRealtime()
                    if (shouldThrottleCameraPose(now, pose?.elapsed)) return
                    val accuracy = event.values.getOrNull(4)
                    val usable =
                        event.accuracy != SensorManager.SENSOR_STATUS_UNRELIABLE &&
                            (accuracy == null || accuracy < 0f || accuracy <= .55f)
                    SensorManager.getRotationMatrixFromVector(matrix, event.values)
                    val east = -matrix[2]
                    val north = -matrix[5]
                    val horizontal = hypot(east, north)
                    val elevation = Math.toDegrees(atan2(-matrix[8], horizontal).toDouble()).toFloat()
                    // A game vector is useful for invalidating boxes on a pan. It has no magnetic reference.
                    val pan =
                        if (horizontal > .35f) {
                            (Math.toDegrees(atan2(east, north).toDouble()).toFloat() + 360f) % 360f
                        } else null
                    val heading =
                        if (usable && pan != null && rotation.type == Sensor.TYPE_ROTATION_VECTOR) {
                            (pan + correction + 360f) % 360f
                        } else null
                    val next = Pose(heading, elevation, now, pan)
                    val old = pose
                    if (
                        old != null &&
                            now - old.elapsed < 300 &&
                            (next.heading == null) == (old.heading == null) &&
                            !next.movedFrom(old, .6f)
                    )
                        return
                    pose = next
                }
            }
        // Sample at 75 ms with 0 batching latency; the 60 ms throttle absorbs normal sensor jitter.
        sensors.registerListener(listener, rotation, CAMERA_POSE_SAMPLING_US)
        onDispose { sensors.unregisterListener(listener) }
    }
    if (!active) return null
    if (rotation == null && fallback?.isFinite() == true && elapsed - fallbackAt < 1_500) {
        return Pose(fallback, null, fallbackAt)
    }
    return pose?.takeIf { elapsed - it.elapsed < 1_500 }
}

internal data class CameraControls(
    val ready: Boolean = false,
    val failed: Boolean = false,
    val flash: Boolean = false,
    val torch: Boolean = false,
    val controller: LifecycleCameraController? = null,
)

/** The screen owns one CameraX binding. Removing the live view also extinguishes the torch. */
@SuppressLint("ClickableViewAccessibility")
@Composable
internal fun LivePreview(
    frames: CameraFrames,
    read: Boolean,
    onControls: (CameraControls) -> Unit,
    onTap: (Focus) -> Unit,
    onZoom: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val owner = LocalLifecycleOwner.current
    val context = LocalContext.current
    val tap by rememberUpdatedState(onTap)
    val zoom by rememberUpdatedState(onZoom)
    val controls by rememberUpdatedState(onControls)
    val main = remember(context) { ContextCompat.getMainExecutor(context) }
    val controller = remember(context, frames) { LifecycleCameraController(context) }
    val preview =
        remember(context, controller) {
            PreviewView(context).apply {
                implementationMode = PreviewView.ImplementationMode.COMPATIBLE
                scaleType = PreviewView.ScaleType.FILL_CENTER
                keepScreenOn = true
                val gesture =
                    GestureDetector(
                        context,
                        object : GestureDetector.SimpleOnGestureListener() {
                            override fun onDown(e: MotionEvent) = true

                            override fun onSingleTapUp(e: MotionEvent): Boolean {
                                if (width > 0 && height > 0) {
                                    tap(
                                        Focus(
                                            (e.x / width).coerceIn(0f, 1f),
                                            (e.y / height).coerceIn(0f, 1f),
                                            SystemClock.elapsedRealtime(),
                                        ),
                                    )
                                }
                                return false
                            }
                        },
                    )
                // PreviewView still owns pinch zoom and tap metering.
                setOnTouchListener { _, event ->
                    if (event.pointerCount > 1 && event.actionMasked == MotionEvent.ACTION_POINTER_DOWN) zoom()
                    gesture.onTouchEvent(event)
                    false
                }
            }
        }
    var streaming by remember(controller) { mutableStateOf(false) }
    AndroidView({ preview }, modifier)
    DisposableEffect(controller, frames, owner, read) {
        var disposed = false
        var state = CameraControls(controller = controller)
        fun report(next: CameraControls) {
            if (disposed) return
            state = next
            controls(next)
        }
        val stream =
            Observer<PreviewView.StreamState> { status ->
                streaming = status == PreviewView.StreamState.STREAMING
                val hasFlash = controller.cameraInfo?.hasFlashUnit() == true
                report(state.copy(ready = streaming, failed = state.failed && !streaming, flash = hasFlash))
            }
        val torch = Observer<Int> { report(state.copy(torch = it == TorchState.ON)) }
        try {
            controller.cameraSelector = CameraSelector.DEFAULT_BACK_CAMERA
            controller.setEnabledUseCases(if (read) CameraController.IMAGE_ANALYSIS else 0)
            if (read) {
                controller.imageAnalysisBackpressureStrategy = ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST
                controller.imageAnalysisResolutionSelector =
                    ResolutionSelector.Builder()
                        .setResolutionStrategy(
                            ResolutionStrategy(
                                Size(1920, 1080),
                                ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER,
                            ),
                        )
                        .build()
                controller.setImageAnalysisAnalyzer(main, frames::camera)
            }
            preview.previewStreamState.observe(owner, stream)
            controller.torchState.observe(owner, torch)
            controller.initializationFuture.addListener(
                {
                    if (!disposed) {
                        try {
                            controller.initializationFuture.get()
                            preview.controller = controller
                            controller.bindToLifecycle(owner)
                        } catch (_: Exception) {
                            report(state.copy(failed = true))
                        }
                    }
                },
                main,
            )
        } catch (_: Exception) {
            report(state.copy(failed = true))
        }
        onDispose {
            disposed = true
            preview.previewStreamState.removeObserver(stream)
            controller.torchState.removeObserver(torch)
            controller.clearImageAnalysisAnalyzer()
            if (state.torch) controller.enableTorch(false)
            controller.unbind()
            preview.controller = null
        }
    }
    LaunchedEffect(streaming, controller) {
        if (!streaming) {
            delay(10_000)
            if (!streaming) controls(CameraControls(failed = true, controller = controller))
        }
    }
}
