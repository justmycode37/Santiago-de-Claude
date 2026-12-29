package app.omniroute.santiago.terrain

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.view.accessibility.AccessibilityManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.map.Platforms
import app.omniroute.santiago.map.platformIndex
import java.util.concurrent.ConcurrentHashMap
import kante.v1.Place
import kante.v1.VehiclesResponse
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Stateful holder for the 3D terrain relief station label layer and tap hit-testing.
 *
 * Remembered by `TerrainScreen` (`val stops = remember { TerrainStops() }`) and queried by its single-tap pointer
 * handler via [hit] without intercepting or stealing pan/pinch/orbit gestures.
 */
internal class TerrainStops {
    @Volatile private var snapshot: TerrainStopHitSnapshot = TerrainStopHitSnapshot.EMPTY

    @Volatile internal var onStop: ((Place) -> Unit)? = null

    internal val placer = TerrainStopPlacer()
    internal val previousIds = HashSet<String>(32)
    internal val previousAnchors = HashMap<String, StopLabelAnchor>(32)

    private var cachedTraffic: VehiclesResponse? = null
    private var cachedTrafficBucketX: Long = Long.MIN_VALUE
    private var cachedTrafficBucketY: Long = Long.MIN_VALUE
    private var cachedTrafficTimeBucket: Long = Long.MIN_VALUE
    private var cachedVehiclePoints: DoubleArray = DoubleArray(0)

    /** Returns the visible 3D station under screen pixel ([xPx], [yPx]), or null when none is hit. */
    fun hit(xPx: Float, yPx: Float): Place? = snapshot.hit(xPx, yPx)

    /** Overload accepting Double pixel coordinates for convenience. */
    fun hit(xPx: Double, yPx: Double): Place? = snapshot.hit(xPx.toFloat(), yPx.toFloat())

    internal fun updateSnapshot(next: TerrainStopHitSnapshot) {
        snapshot = next
    }

    internal fun clear() {
        snapshot = TerrainStopHitSnapshot.EMPTY
        previousIds.clear()
        previousAnchors.clear()
        placer.clear()
    }

    internal fun vehiclePointsFor(
        traffic: VehiclesResponse?,
        frame: WorldFrame,
        cam: TerrainCamera,
        engineNowS: Double = EngineClock.engineNow(),
    ): DoubleArray {
        if (traffic == null || !TerrainFleetRules.visible(cam) || traffic.vehiclesCount == 0) {
            return EMPTY_DOUBLES
        }
        val radiusWorld = frame.z(TerrainFleetRules.radius(cam.zoom) * 1.15, cam.targetY)
        val bucketStep = max(120.0, radiusWorld * 0.25)
        val bx = (cam.targetX / bucketStep).roundToInt().toLong()
        val by = (cam.targetY / bucketStep).roundToInt().toLong()
        val tb = if (engineNowS.isFinite()) (engineNowS / 2.0).toLong() else 0L
        if (
            traffic === cachedTraffic &&
                bx == cachedTrafficBucketX &&
                by == cachedTrafficBucketY &&
                tb == cachedTrafficTimeBucket
        ) {
            return cachedVehiclePoints
        }
        val extracted =
            TerrainStopObstacles.extractVehicleWorldPoints(
                vehicles = traffic.vehiclesList,
                frame = frame,
                targetX = cam.targetX,
                targetY = cam.targetY,
                maxRadiusWorld = radiusWorld,
                engineTime = traffic.t.takeIf { it > 0 },
                engineNowS = engineNowS,
            )
        cachedTraffic = traffic
        cachedTrafficBucketX = bx
        cachedTrafficBucketY = by
        cachedTrafficTimeBucket = tb
        cachedVehiclePoints = extracted
        return extracted
    }

    private companion object {
        val EMPTY_DOUBLES = DoubleArray(0)
    }
}

/**
 * Sparse, elevation-projected 3D Swiss transit station symbols and high-contrast haloed labels sourced offline from the
 * bundled ATLAS platform index.
 *
 * Placed before `Markers` in `TerrainScreen`. Attaches zero pointer-input modifiers so drag, pinch, tilt, orbit, and
 * double-tap gestures pass straight through untouched.
 */
@Composable
internal fun TerrainStopLabels(
    stops: TerrainStops,
    scene: TerrainScene,
    info: TerrainFrameInfo,
    density: Float,
    dark: Boolean,
    satellite: Boolean,
    hasUserLocation: Boolean = false,
    showQuickStopOrbit: Boolean = false,
    controlsExpanded: Boolean = false,
    bottomCardWidthPx: Int = 0,
    bottomCardHeightPx: Int = 0,
    onStop: (Place) -> Unit = {},
) {
    val context = LocalContext.current
    val composeDensity = LocalDensity.current
    val layoutDirection = LocalLayoutDirection.current
    val isRtl = layoutDirection == LayoutDirection.Rtl
    val currentOnStop by rememberUpdatedState(onStop)
    val touchExploration = rememberTouchExplorationEnabled(context)

    val safeInsets = WindowInsets.safeDrawing
    val sysLeftPx = safeInsets.getLeft(composeDensity, layoutDirection)
    val sysTopPx = safeInsets.getTop(composeDensity)
    val sysRightPx = safeInsets.getRight(composeDensity, layoutDirection)
    val sysBottomPx = safeInsets.getBottom(composeDensity)

    var stopIndex by remember { mutableStateOf(TerrainStopIndexCache.peek()) }
    LaunchedEffect(context) {
        if (stopIndex == null) {
            stopIndex = TerrainStopIndexCache.get(context)
        }
    }

    DisposableEffect(stops, scene.frame) {
        onDispose {
            stops.onStop = null
            stops.clear()
            TerrainOverlaySync.clearStops(scene.frame)
        }
    }

    val cam = info.camera
    val dp = density.coerceAtLeast(0.5f)
    val pathsVersion = scene.pathsVersion.get()
    val hasRoute = scene.paths.isNotEmpty()
    val optionalButtons =
        (if (hasUserLocation) 1 else 0) + (if (hasRoute) 1 else 0) + (if (showQuickStopOrbit) 1 else 0)

    val hudBoxes =
        remember(
            info.widthPx,
            info.heightPx,
            dp,
            sysLeftPx,
            sysTopPx,
            sysRightPx,
            sysBottomPx,
            hasUserLocation,
            hasRoute,
            showQuickStopOrbit,
            isRtl,
            controlsExpanded,
            bottomCardWidthPx,
            bottomCardHeightPx,
        ) {
            if (info.widthPx <= 0 || info.heightPx <= 0) {
                emptyList()
            } else {
                val availHeightDp = ((info.heightPx - sysTopPx - sysBottomPx) / dp).coerceAtLeast(1f).dp
                val twoColumnRail =
                    terrainRailLayout(
                        availableHeight = availHeightDp,
                        hasUserLocation = hasUserLocation,
                        hasRoute = hasRoute,
                        showQuickStopOrbit = showQuickStopOrbit,
                    ) == TerrainRailLayout.TwoColumn
                TerrainStopObstacles.hudKeepouts(
                    widthPx = info.widthPx,
                    heightPx = info.heightPx,
                    density = dp,
                    sysLeftPx = sysLeftPx,
                    sysTopPx = sysTopPx,
                    sysRightPx = sysRightPx,
                    sysBottomPx = sysBottomPx,
                    twoColumnRail = twoColumnRail,
                    optionalRailButtons = optionalButtons,
                    isRtl = isRtl,
                    controlsExpanded = controlsExpanded,
                    bottomCardWidthPx = bottomCardWidthPx,
                    bottomCardHeightPx = bottomCardHeightPx,
                )
            }
        }

    val activeZoom = cam != null && cam.zoom >= TerrainStopRules.MAJOR_MIN_ZOOM && info.widthPx > 0 && info.heightPx > 0

    val requiredBounds =
        if (activeZoom && cam != null) {
            TerrainStopFraming.requiredBounds(cam, scene.frame, info.widthPx, info.heightPx, dp)
        } else {
            null
        }

    var window by remember(scene.frame) { mutableStateOf<TerrainStopWindow?>(null) }

    LaunchedEffect(stopIndex, requiredBounds, scene.frame) {
        val idx = stopIndex ?: return@LaunchedEffect
        val req = requiredBounds ?: return@LaunchedEffect
        if (window?.bounds?.covers(req) == true) return@LaunchedEffect
        val padded = TerrainStopFraming.paddedWindow(req)
        window =
            withContext(Dispatchers.Default) {
                idx.queryWindow(padded, scene.frame, AndroidStopTextMeasurer)
            }
    }

    if (!activeZoom || cam == null) {
        SideEffect {
            if (info.widthPx > 0 && info.heightPx > 0) {
                TerrainOverlaySync.publishHudKeepouts(scene.frame, info.widthPx, info.heightPx, hudBoxes, hudBoxes)
            }
            TerrainOverlaySync.clearStops(scene.frame)
            stops.onStop = currentOnStop
            stops.clear()
        }
        return
    }

    val activeWindow = window
    if (activeWindow == null || activeWindow.items.isEmpty()) {
        SideEffect {
            TerrainOverlaySync.publishHudKeepouts(scene.frame, info.widthPx, info.heightPx, hudBoxes, hudBoxes)
            TerrainOverlaySync.clearStops(scene.frame)
            stops.onStop = currentOnStop
            stops.clear()
        }
        return
    }

    val demVersion = scene.demVersion.get()
    val traffic = scene.traffic
    val badgeConflictFlow = remember(scene.frame) { TerrainOverlaySync.conflictVersionFlow(scene.frame) }
    val badgeConflictVersion by badgeConflictFlow.collectAsState()
    val paints = remember { StopDrawPaints() }
    val palette = remember(dark, satellite) { TerrainStopRules.palette(dark, satellite) }

    val framePlan =
        remember(
            info,
            activeWindow,
            demVersion,
            pathsVersion,
            traffic,
            badgeConflictVersion,
            dp,
            hudBoxes,
            scene.lowMemory,
        ) {
            val frame = scene.frame
            val proj = Projector(cam.viewProjection(info.widthPx, info.heightPx, dp), info.widthPx, info.heightPx)
            val routeBoxes =
                TerrainStopObstacles.routeEndKeepouts(
                    paths = scene.paths,
                    frame = frame,
                    cam = cam,
                    proj = proj,
                    density = dp,
                    heightMetres = { wx, wy -> scene.heights.metres(wx, wy, 13, 13) },
                )
            val baseHardObstacles = if (routeBoxes.isEmpty()) hudBoxes else hudBoxes + routeBoxes
            TerrainOverlaySync.publishHudKeepouts(frame, info.widthPx, info.heightPx, hudBoxes, baseHardObstacles)

            val liveUnfocused = ArrayList<ScreenRect>(TerrainFleetBadgeRules.MAX_BADGES)
            val liveFocused = ArrayList<ScreenRect>(2)
            val hasTraffic = traffic != null && traffic.vehiclesCount > 0 && TerrainFleetRules.visible(cam)
            val sawLiveBadges =
                if (hasTraffic) {
                    TerrainOverlaySync.projectBadgeKeepouts(frame, cam, proj, dp, liveUnfocused, liveFocused)
                } else {
                    true
                }

            val hardObstacles = if (liveFocused.isEmpty()) baseHardObstacles else baseHardObstacles + liveFocused
            val softObstacles =
                when {
                    !hasTraffic -> emptyList()
                    sawLiveBadges -> liveUnfocused
                    else -> {
                        val vehiclePoints = stops.vehiclePointsFor(traffic, frame, cam)
                        TerrainStopObstacles.projectVehicleBadgeKeepouts(
                            worldXY = vehiclePoints,
                            frame = frame,
                            cam = cam,
                            proj = proj,
                            density = dp,
                            heightMetres = { wx, wy -> scene.heights.metres(wx, wy, 13, 13) },
                        )
                    }
                }

            val fallbackFlat = demVersion == 0 || info.noElevation
            val elevationWorldZ: (Double, Double) -> Double? = { wx, wy ->
                val m = scene.heights.metres(wx, wy, 13, 13)
                when {
                    m != null -> frame.z(m, wy)
                    fallbackFlat -> cam.targetZ
                    else -> null
                }
            }

            stops.placer.plan(
                candidates = activeWindow.items,
                cam = cam,
                proj = proj,
                frame = frame,
                density = dp,
                lowMemory = scene.lowMemory,
                elevationWorldZ = elevationWorldZ,
                checkRidgeOcclusion = !fallbackFlat,
                hardObstacles = hardObstacles,
                softObstacles = softObstacles,
                previousIds = stops.previousIds,
                previousAnchors = stops.previousAnchors,
            )
            stops.previousIds.clear()
            stops.previousAnchors.clear()
            for (i in 0 until stops.placer.count) {
                val s = stops.placer.placed[i]
                val id = s.item?.record?.id
                if (id != null) {
                    stops.previousIds.add(id)
                    stops.previousAnchors[id] = s.anchor
                }
            }
            TerrainOverlaySync.publishPlacedStops(
                frame = frame,
                placer = stops.placer,
                widthPx = info.widthPx,
                heightPx = info.heightPx,
                density = dp,
                sawLiveBadges = sawLiveBadges,
            )
            val snapshot = stops.placer.buildHitSnapshot(dp)
            val drawList =
                Array(stops.placer.count) { idx ->
                    val s = stops.placer.placed[idx]
                    DrawnStop(
                        item = checkNotNull(s.item),
                        anchor = s.anchor,
                        scale = s.scale,
                        alpha = s.alpha,
                        symLeft = s.symLeft,
                        symTop = s.symTop,
                        symRight = s.symRight,
                        symBottom = s.symBottom,
                        txtLeft = s.txtLeft,
                        txtTop = s.txtTop,
                        txtRight = s.txtRight,
                        txtBottom = s.txtBottom,
                    )
                }
            FrameStopPlan(snapshot, drawList)
        }

    SideEffect {
        stops.onStop = currentOnStop
        stops.updateSnapshot(framePlan.snapshot)
    }

    Box(Modifier.fillMaxSize()) {
        Canvas(Modifier.fillMaxSize()) {
            val native = drawContext.canvas.nativeCanvas
            val list = framePlan.drawn
            // Draw back-to-front so top-ranked hubs always sit cleanly on top.
            for (idx in list.lastIndex downTo 0) {
                paints.drawStop(native, list[idx], palette, dp)
            }
        }

        if (touchExploration) {
            for (drawn in framePlan.drawn) {
                val place = drawn.item.record.toPlace()
                val leftPx = minOf(drawn.symLeft, drawn.txtLeft).roundToInt()
                val topPx = minOf(drawn.symTop, drawn.txtTop).roundToInt()
                val rightPx = maxOf(drawn.symRight, drawn.txtRight).roundToInt()
                val bottomPx = maxOf(drawn.symBottom, drawn.txtBottom).roundToInt()
                val wDp = ((rightPx - leftPx) / dp).coerceAtLeast(44f).dp
                val hDp = ((bottomPx - topPx) / dp).coerceAtLeast(44f).dp
                Spacer(
                    Modifier.offset { IntOffset(leftPx, topPx) }
                        .size(wDp, hDp)
                        .semantics {
                            contentDescription = place.name
                            role = Role.Button
                            onClick(label = place.name) {
                                currentOnStop(place)
                                true
                            }
                        },
                )
            }
        }
    }
}

private class DrawnStop(
    val item: TerrainStopWindowItem,
    val anchor: StopLabelAnchor,
    val scale: Float,
    val alpha: Float,
    val symLeft: Float,
    val symTop: Float,
    val symRight: Float,
    val symBottom: Float,
    val txtLeft: Float,
    val txtTop: Float,
    val txtRight: Float,
    val txtBottom: Float,
)

private class FrameStopPlan(
    val snapshot: TerrainStopHitSnapshot,
    val drawn: Array<DrawnStop>,
)

/** Process-wide cache of [TerrainStopIndex] paired with the loaded [Platforms] singleton. */
internal object TerrainStopIndexCache {
    @Volatile private var cachedPlatforms: Platforms? = null

    @Volatile private var cachedIndex: TerrainStopIndex? = null

    @Volatile private var testOverride: TerrainStopIndex? = null
    private val lock = Any()

    fun peek(): TerrainStopIndex? = testOverride ?: cachedIndex

    internal fun overrideForTest(index: TerrainStopIndex?) {
        testOverride = index
    }

    /** Releases the terrain stop index and its reference to [Platforms] under background memory pressure. */
    fun clear() {
        synchronized(lock) {
            cachedPlatforms = null
            cachedIndex = null
        }
    }

    suspend fun get(context: Context): TerrainStopIndex? =
        withContext(Dispatchers.Default) {
            testOverride?.let {
                return@withContext it
            }
            val platforms = platformIndex(context.applicationContext) ?: return@withContext null
            cachedIndex
                ?.takeIf { cachedPlatforms === platforms }
                ?.let {
                    return@withContext it
                }
            synchronized(lock) {
                testOverride?.let {
                    return@synchronized it
                }
                cachedIndex
                    ?.takeIf { cachedPlatforms === platforms }
                    ?.let {
                        return@synchronized it
                    }
                TerrainStopIndex.fromPlatforms(platforms).also { built ->
                    cachedPlatforms = platforms
                    cachedIndex = built
                }
            }
        }
}

/** Thread-safe cached text-width measurer invoked on background window builds (zero UI-thread JNI). */
private object AndroidStopTextMeasurer : StopTextMeasurer {
    private const val REF_SIZE = 32f
    private val boldTypeface: Typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
    private val mediumTypeface: Typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)

    private val boldPaint =
        Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply {
            textSize = REF_SIZE
            typeface = boldTypeface
        }
    private val mediumPaint =
        Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply {
            textSize = REF_SIZE
            typeface = mediumTypeface
        }
    private val cache = ConcurrentHashMap<String, Float>(512)
    private val lock = Any()

    override fun measureWidthDp(text: String, fontSizeDp: Float, bold: Boolean): Float {
        if (text.isEmpty()) return 0f
        val key = if (bold) "B|$text" else "M|$text"
        val unitEm =
            cache[key]
                ?: run {
                    val measured =
                        try {
                            synchronized(lock) {
                                val p = if (bold) boldPaint else mediumPaint
                                p.measureText(text) / REF_SIZE
                            }
                        } catch (_: Throwable) {
                            TerrainStopRules.estimateTextWidthDp(text, 10f) / 10f
                        }
                    if (cache.size > 2048) cache.clear()
                    cache[key] = measured
                    measured
                }
        return unitEm * fontSizeDp + 2.5f
    }

    fun typeface(bold: Boolean): Typeface = if (bold) boldTypeface else mediumTypeface
}

/** Preallocated Canvas drawing paints and symbol bitmap blitter; performs zero per-frame allocations. */
private class StopDrawPaints {
    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val textPaint =
        Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply {
            strokeJoin = Paint.Join.ROUND
            strokeCap = Paint.Cap.ROUND
        }
    private val dstRect = RectF()

    fun drawStop(
        canvas: AndroidCanvas,
        stop: DrawnStop,
        palette: StopLabelPalette,
        dp: Float,
    ) {
        val alpha = stop.alpha.coerceIn(0f, 1f)
        if (alpha <= 0.02f) return
        val record = stop.item.record
        val isMajor = record.eligibleMajorZoom
        val interchangePip = isMajor && record.modeCount >= 2

        val sprite =
            TerrainStopSymbolCache.get(
                mode = record.primaryMode,
                major = isMajor,
                interchangePip = interchangePip,
                palette = palette,
                dp = dp,
            )
        val marginPx = TerrainStopSymbolCache.SPRITE_MARGIN_DP * stop.scale * dp
        dstRect.set(
            stop.symLeft - marginPx,
            stop.symTop - marginPx,
            stop.symRight + marginPx,
            stop.symBottom + marginPx,
        )
        bitmapPaint.alpha = (alpha * 255f).roundToInt().coerceIn(0, 255)
        canvas.drawBitmap(sprite, null, dstRect, bitmapPaint)

        val fontSizePx = stop.item.fontSizeDp * stop.scale * dp
        val lineHeightPx = stop.item.lineHeightDp * stop.scale * dp
        val haloPx = TerrainStopRules.haloWidthDp(isMajor, palette.darkGround) * stop.scale * dp
        textPaint.typeface = AndroidStopTextMeasurer.typeface(isMajor)
        textPaint.textSize = fontSizePx

        val b1 = stop.txtTop + fontSizePx * 0.88f
        val x1 = lineStartX(stop, stop.item.line1WidthDp * stop.scale * dp)
        drawHaloedLine(canvas, record.line1, x1, b1, haloPx, alpha, palette)

        val line2 = record.line2
        if (line2 != null) {
            val b2 = b1 + lineHeightPx
            val x2 = lineStartX(stop, stop.item.line2WidthDp * stop.scale * dp)
            drawHaloedLine(canvas, line2, x2, b2, haloPx, alpha, palette)
        }
    }

    private fun lineStartX(stop: DrawnStop, lineWidthPx: Float): Float =
        when (stop.anchor) {
            StopLabelAnchor.RIGHT -> stop.txtLeft
            StopLabelAnchor.LEFT -> stop.txtRight - lineWidthPx
            StopLabelAnchor.BELOW,
            StopLabelAnchor.ABOVE -> {
                val center = (stop.txtLeft + stop.txtRight) * 0.5f
                (center - lineWidthPx * 0.5f).coerceAtLeast(stop.txtLeft)
            }
        }

    private fun drawHaloedLine(
        canvas: AndroidCanvas,
        text: String,
        x: Float,
        baselineY: Float,
        haloWidthPx: Float,
        alpha: Float,
        palette: StopLabelPalette,
    ) {
        // 1. Soft outer keyline so white halos over snow/light topo and dark halos over shadows stay crisp.
        textPaint.style = Paint.Style.STROKE
        textPaint.strokeWidth = haloWidthPx + 1.5f
        textPaint.color = modulateAlpha(palette.outerKeylineArgb, alpha)
        canvas.drawText(text, x, baselineY, textPaint)

        // 2. High-opacity contrasting halo contour.
        textPaint.strokeWidth = haloWidthPx
        textPaint.color = modulateAlpha(palette.haloStrokeArgb, alpha)
        canvas.drawText(text, x, baselineY, textPaint)

        // 3. Sharp foreground letterform fill.
        textPaint.style = Paint.Style.FILL
        textPaint.color = modulateAlpha(palette.textInkArgb, alpha)
        canvas.drawText(text, x, baselineY, textPaint)
    }

    private fun modulateAlpha(argb: Int, factor: Float): Int {
        val baseA = (argb ushr 24) and 0xff
        val outA = (baseA * factor).roundToInt().coerceIn(0, 255)
        return (outA shl 24) or (argb and 0x00ffffff)
    }
}

/**
 * Bounded cache of crisp Swiss transit station symbol sprites:
 * - Rounded-square BAV/SBB-style transit signs for rail stations & multimodal interchanges;
 * - Compact circular stop discs for z15.5+ local stops. Uses dedicated private 24×24 paths so UI-thread rendering never
 *   contends with GL vehicle locks.
 */
private object TerrainStopSymbolCache {
    const val SPRITE_MARGIN_DP = 2.5f
    private const val MAX_SPRITES = 36

    private data class Key(
        val mode: TerrainStopMode,
        val major: Boolean,
        val interchangePip: Boolean,
        val darkGround: Boolean,
        val densityBucket: Int,
    )

    private val sprites =
        object : LinkedHashMap<Key, Bitmap>(24, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Key, Bitmap>?): Boolean = size > MAX_SPRITES
        }

    @Synchronized
    fun clear() {
        sprites.clear()
    }

    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val strokePaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
    private val boxRect = RectF()

    private val railBody =
        Path().apply {
            addRoundRect(5.2f, 2.8f, 18.8f, 16.5f, 3.4f, 3.4f, Path.Direction.CW)
            moveTo(5.2f, 10.0f)
            lineTo(18.8f, 10.0f)
            moveTo(8.5f, 16.5f)
            lineTo(6.5f, 20.5f)
            moveTo(15.5f, 16.5f)
            lineTo(17.5f, 20.5f)
            moveTo(4.0f, 20.8f)
            lineTo(20.0f, 20.8f)
        }

    private val tramBody =
        Path().apply {
            addRoundRect(6.0f, 5.5f, 18.0f, 17.0f, 3.0f, 3.0f, Path.Direction.CW)
            moveTo(6.0f, 11.4f)
            lineTo(18.0f, 11.4f)
            moveTo(12.0f, 5.5f)
            lineTo(12.0f, 3.0f)
            moveTo(8.8f, 3.0f)
            lineTo(15.2f, 3.0f)
            moveTo(9.4f, 20.4f)
            lineTo(10.5f, 17.0f)
            moveTo(14.6f, 20.4f)
            lineTo(13.5f, 17.0f)
        }

    private val busBody =
        Path().apply {
            addRoundRect(5.0f, 4.0f, 19.0f, 17.0f, 2.6f, 2.6f, Path.Direction.CW)
            moveTo(5.0f, 10.8f)
            lineTo(19.0f, 10.8f)
            moveTo(3.2f, 6.5f)
            lineTo(3.2f, 9.5f)
            moveTo(20.8f, 6.5f)
            lineTo(20.8f, 9.5f)
        }

    private val boatBody =
        Path().apply {
            moveTo(3.0f, 18.5f)
            rCubicTo(1.5f, 1.4f, 3.0f, 1.4f, 4.5f, 0f)
            rCubicTo(1.5f, -1.4f, 3.0f, -1.4f, 4.5f, 0f)
            rCubicTo(1.5f, 1.4f, 3.0f, 1.4f, 4.5f, 0f)
            rCubicTo(1.5f, -1.4f, 3.0f, -1.4f, 4.5f, 0f)
            moveTo(5.2f, 15.0f)
            lineTo(4.2f, 11.0f)
            lineTo(19.8f, 11.0f)
            lineTo(18.8f, 15.0f)
            moveTo(8.0f, 11.0f)
            lineTo(8.0f, 6.5f)
            lineTo(16.0f, 6.5f)
            lineTo(16.0f, 11.0f)
            moveTo(12.0f, 6.5f)
            lineTo(12.0f, 4.0f)
        }

    private val cableBody =
        Path().apply {
            moveTo(3.0f, 5.5f)
            lineTo(21.0f, 3.0f)
            moveTo(12.0f, 4.3f)
            lineTo(12.0f, 8.0f)
            addRoundRect(7.0f, 8.0f, 17.0f, 18.5f, 2.5f, 2.5f, Path.Direction.CW)
            moveTo(7.0f, 13.0f)
            lineTo(17.0f, 13.0f)
        }

    @Synchronized
    fun get(
        mode: TerrainStopMode,
        major: Boolean,
        interchangePip: Boolean,
        palette: StopLabelPalette,
        dp: Float,
    ): Bitmap {
        val bucket = (dp * 8f).roundToInt().coerceIn(4, 48)
        val key = Key(mode, major, interchangePip, palette.darkGround, bucket)
        sprites[key]
            ?.takeIf { !it.isRecycled }
            ?.let {
                return it
            }

        val effDp = bucket / 8f
        val bodyDp = if (major) 20f else 15.5f
        val totalDp = bodyDp + SPRITE_MARGIN_DP * 2f
        val px = ceil(totalDp * effDp).toInt().coerceAtLeast(16)
        val bmp = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
        val c = AndroidCanvas(bmp)

        val margin = SPRITE_MARGIN_DP * effDp
        val left = margin
        val top = margin
        val right = px - margin
        val bottom = px - margin
        val cx = px * 0.5f
        val cy = px * 0.5f
        val fillArgb = palette.symbolFillArgb(mode)

        if (major) {
            val radius = (right - left) * 0.25f
            // Soft drop shadow / outer keyline
            boxRect.set(left - 0.5f * effDp, top + 0.3f * effDp, right + 0.5f * effDp, bottom + 1.1f * effDp)
            fillPaint.color = palette.symbolOuterArgb
            c.drawRoundRect(boxRect, radius + 0.6f * effDp, radius + 0.6f * effDp, fillPaint)

            // Crisp white Swiss station sign rim
            boxRect.set(left, top, right, bottom)
            fillPaint.color = palette.symbolRimArgb
            c.drawRoundRect(boxRect, radius, radius, fillPaint)

            // Mode-colored interior sign face
            val inset = 1.6f * effDp
            boxRect.set(left + inset, top + inset, right - inset, bottom - inset)
            val innerRadius = max(1f, radius - inset * 0.7f)
            fillPaint.color = fillArgb
            c.drawRoundRect(boxRect, innerRadius, innerRadius, fillPaint)
        } else {
            val r = (right - left) * 0.5f
            fillPaint.color = palette.symbolOuterArgb
            c.drawCircle(cx, cy + 0.55f * effDp, r + 0.6f * effDp, fillPaint)

            fillPaint.color = palette.symbolRimArgb
            c.drawCircle(cx, cy, r, fillPaint)

            fillPaint.color = fillArgb
            c.drawCircle(cx, cy, max(1f, r - 1.35f * effDp), fillPaint)
        }

        // Draw crisp 24x24 white Swiss transit pictogram inside the sign face.
        val glyphSpan = (right - left) * (if (major) 0.66f else 0.64f)
        val save = c.save()
        c.translate(cx - glyphSpan * 0.5f, cy - glyphSpan * 0.5f)
        val scale = glyphSpan / 24f
        c.scale(scale, scale)
        drawGlyph24(c, mode)
        c.restoreToCount(save)

        // Subtle multimodal interchange corner indicator dot on multi-mode hubs.
        if (interchangePip) {
            val pipX = right - 1.2f * effDp
            val pipY = bottom - 1.2f * effDp
            fillPaint.color = palette.symbolRimArgb
            c.drawCircle(pipX, pipY, 2.7f * effDp, fillPaint)
            fillPaint.color = 0xFF131720.toInt()
            c.drawCircle(pipX, pipY, 1.35f * effDp, fillPaint)
        }

        sprites[key] = bmp
        return bmp
    }

    private fun drawGlyph24(canvas: AndroidCanvas, mode: TerrainStopMode) {
        strokePaint.color = 0xFFFFFFFF.toInt()
        strokePaint.strokeWidth = 2.15f
        fillPaint.color = 0xFFFFFFFF.toInt()
        when (mode) {
            TerrainStopMode.RAIL -> {
                canvas.drawPath(railBody, strokePaint)
                canvas.drawCircle(9.0f, 13.4f, 1.25f, fillPaint)
                canvas.drawCircle(15.0f, 13.4f, 1.25f, fillPaint)
            }
            TerrainStopMode.TRAM -> {
                canvas.drawPath(tramBody, strokePaint)
                canvas.drawCircle(9.5f, 14.2f, 1.25f, fillPaint)
                canvas.drawCircle(14.5f, 14.2f, 1.25f, fillPaint)
            }
            TerrainStopMode.BUS -> {
                canvas.drawPath(busBody, strokePaint)
                canvas.drawCircle(8.4f, 18.8f, 1.65f, fillPaint)
                canvas.drawCircle(15.6f, 18.8f, 1.65f, fillPaint)
                canvas.drawCircle(8.7f, 13.9f, 1.25f, fillPaint)
                canvas.drawCircle(15.3f, 13.9f, 1.25f, fillPaint)
            }
            TerrainStopMode.BOAT -> canvas.drawPath(boatBody, strokePaint)
            TerrainStopMode.CABLEWAY -> canvas.drawPath(cableBody, strokePaint)
        }
    }
}

/** Releases terrain stop sprite bitmaps and (when [deep]) the cached stop index when backgrounded. */
internal fun clearTerrainStopCaches(deep: Boolean) {
    TerrainStopSymbolCache.clear()
    if (deep) TerrainStopIndexCache.clear()
}

@Composable
private fun rememberTouchExplorationEnabled(context: Context): Boolean {
    val am = remember(context) { context.getSystemService(AccessibilityManager::class.java) }
    var enabled by
        remember(am) {
            mutableStateOf(am?.let { it.isEnabled && it.isTouchExplorationEnabled } == true)
        }
    DisposableEffect(am) {
        if (am == null) return@DisposableEffect onDispose {}
        val a11yListener = AccessibilityManager.AccessibilityStateChangeListener { isOn ->
            enabled = isOn && am.isTouchExplorationEnabled
        }
        val touchListener = AccessibilityManager.TouchExplorationStateChangeListener { touchOn ->
            enabled = am.isEnabled && touchOn
        }
        am.addAccessibilityStateChangeListener(a11yListener)
        am.addTouchExplorationStateChangeListener(touchListener)
        onDispose {
            am.removeAccessibilityStateChangeListener(a11yListener)
            am.removeTouchExplorationStateChangeListener(touchListener)
        }
    }
    return enabled
}
