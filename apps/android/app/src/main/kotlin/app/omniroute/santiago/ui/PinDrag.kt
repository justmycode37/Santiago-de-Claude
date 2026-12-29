package app.omniroute.santiago.ui

import android.graphics.Matrix
import android.graphics.Paint as AndroidPaint
import android.graphics.Path as AndroidPath
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.hypot
import kotlin.math.roundToInt

/** Exact web pin drag constants from apps/web/src/app/pins.ts and index.html. */
internal const val PIN_DRAG_SLOP_DP = 8f
internal const val PIN_DRAG_TOUCH_LIFT_DP = 52f
internal const val PIN_DRAG_CARD_MARGIN_DP = 6f
internal const val PIN_DRAG_EDGE_MARGIN_DP = 56f
internal const val PIN_DRAG_EDGE_MAX_STEP_DP = 9f
internal const val PIN_DRAG_CARD_ALPHA = 0.55f
internal const val PIN_DRAG_OFF_ALPHA = 0.35f

private const val GHOST_PIN_BODY_PATH = "M13,34 C10,25 0,20 0,13 A13,13 0 0,1 26,13 C26,20 16,25 13,34 Z"

/** Active drag snapshot exposed to [PinDragOverlay] and [PlannerBar]. */
@Immutable
internal data class PinDragState(
    val sessionId: Long,
    val start: Boolean,
    val pointerInRoot: Offset,
    val liftPx: Float,
    val dropPointInRoot: Offset?,
) {
    val tipInRoot: Offset
        get() = Offset(pointerInRoot.x, pointerInRoot.y - liftPx)

    val canDrop: Boolean
        get() = dropPointInRoot != null
}

/** Matches apps/web/src/app/pins.ts: finger/stylus lifts 52dp above pointer; mouse stays at 0dp. */
internal fun pinDragLiftPx(pointerType: PointerType, density: Float): Float =
    if (pointerType == PointerType.Mouse) 0f else PIN_DRAG_TOUCH_LIFT_DP * density

/** Matches apps/web/src/app/pins.ts: Math.hypot(x - x0, y - y0) >= 8. */
internal fun exceedsPinDragSlop(start: Offset, current: Offset, slopPx: Float): Boolean =
    hypot(current.x - start.x, current.y - start.y) >= slopPx

/**
 * Matches apps/web/src/app/pins.ts pinDropPoint(). Returns the tip coordinate in root space when valid, or null when
 * outside the map viewport, over/above the planner card (with 6dp margin), or over/below an open sheet.
 */
internal fun computePinDropPoint(
    pointerInRoot: Offset,
    liftPx: Float,
    viewportBounds: Rect,
    cardBounds: Rect?,
    sheetBounds: Rect?,
    cardMarginPx: Float,
): Offset? {
    if (viewportBounds.isEmpty) return null
    val x = pointerInRoot.x
    val y = pointerInRoot.y - liftPx
    if (x < viewportBounds.left || y < viewportBounds.top || x > viewportBounds.right || y > viewportBounds.bottom) {
        return null
    }
    if (cardBounds != null && !cardBounds.isEmpty) {
        if (
            x >= cardBounds.left - cardMarginPx &&
                x <= cardBounds.right + cardMarginPx &&
                y <= cardBounds.bottom + cardMarginPx
        ) {
            return null
        }
    }
    if (sheetBounds != null && !sheetBounds.isEmpty) {
        if (x >= sheetBounds.left && x <= sheetBounds.right && y >= sheetBounds.top) {
            return null
        }
    }
    return Offset(x, y)
}

/**
 * Matches apps/web/src/app/pins.ts panAtEdge(). Returns the per-60Hz-frame camera pan delta in pixels (+x pans
 * right/east, +y pans down/south), or [Offset.Zero] when the pin cannot drop or is away from the 56dp edge zones.
 * Bottom edge tracks raw finger Y while top edge tracks lifted tip Y, matching web feel.
 */
internal fun computePinEdgePan(
    pointerInRoot: Offset,
    liftPx: Float,
    viewportBounds: Rect,
    cardBounds: Rect?,
    sheetBounds: Rect?,
    cardMarginPx: Float,
    edgeMarginPx: Float,
    maxStepPx: Float,
): Offset {
    if (edgeMarginPx <= 0f || maxStepPx <= 0f) return Offset.Zero
    val drop =
        computePinDropPoint(
            pointerInRoot = pointerInRoot,
            liftPx = liftPx,
            viewportBounds = viewportBounds,
            cardBounds = cardBounds,
            sheetBounds = sheetBounds,
            cardMarginPx = cardMarginPx,
        ) ?: return Offset.Zero

    val bottom =
        if (
            sheetBounds != null &&
                !sheetBounds.isEmpty &&
                pointerInRoot.x >= sheetBounds.left &&
                pointerInRoot.x <= sheetBounds.right
        ) {
            minOf(viewportBounds.bottom, sheetBounds.top)
        } else {
            viewportBounds.bottom
        }
    fun over(v: Float): Float = (v / edgeMarginPx).coerceIn(0f, 1f) * maxStepPx
    val dx =
        over(pointerInRoot.x - (viewportBounds.right - edgeMarginPx)) -
            over((viewportBounds.left + edgeMarginPx) - pointerInRoot.x)
    val dy = over(pointerInRoot.y - (bottom - edgeMarginPx)) - over((viewportBounds.top + edgeMarginPx) - drop.y)
    return if (dx == 0f && dy == 0f) Offset.Zero else Offset(dx, dy)
}

/** Converts a root-space drop point into map-surface-local pixel coordinates for unprojection. */
internal fun toMapLocalOffset(pointInRoot: Offset, mapBoundsInRoot: Rect): Offset =
    Offset(pointInRoot.x - mapBoundsInRoot.left, pointInRoot.y - mapBoundsInRoot.top)

/**
 * Stable controller coordinating pin dragging between [PlannerBar], [PinDragOverlay], and the map.
 *
 * Host wiring (e.g. `Santiago.kt`):
 * - Call [updateMapBounds] from `SantiagoMap`'s `onGloballyPositioned { it.boundsInRoot() }`.
 * - Call [updateSheetBounds] from the active sheet's `onGloballyPositioned { it.boundsInRoot() }` (and `null` when no
 *   sheet is visible).
 * - Render [PinDragOverlay] in the full-screen root `Box` above map chrome and sheets.
 * - Supply [onEdgePan] (`+x` right / `+y` down; negate for MapLibre Android `scrollBy`) and [onDrop] (receives `start`
 *   and map-local pixel [Offset] to unproject into `Planner.dropped`).
 */
@Stable
internal class PinDragController(
    var onDragStart: (start: Boolean) -> Unit = {},
    var onEdgePan: (deltaPx: Offset) -> Unit = {},
    var onDrop: (start: Boolean, mapLocalOffset: Offset) -> Unit = { _, _ -> },
    var onDragEnd: (start: Boolean, dropped: Boolean) -> Unit = { _, _ -> },
) {
    var active by mutableStateOf<PinDragState?>(null)
        private set

    var needsEdgePan by mutableStateOf(false)
        private set

    val isDragging: Boolean
        get() = active != null

    val draggingStart: Boolean?
        get() = active?.start

    private var nextSessionId = 0L
    private var currentSessionId = 0L
    private var mapBounds: Rect? = null
    private var fallbackViewportBounds: Rect = Rect.Zero
    private var cardBounds: Rect? = null
    private var sheetBounds: Rect? = null
    private var density: Float = 1f

    internal val effectiveViewport: Rect
        get() = mapBounds?.takeUnless { it.isEmpty } ?: fallbackViewportBounds

    fun updateMapBounds(boundsInRoot: Rect?) {
        val normalized = boundsInRoot?.takeUnless { it.isEmpty }
        if (mapBounds == normalized) return
        mapBounds = normalized
        refreshDropPoint()
    }

    fun updateCardBounds(boundsInRoot: Rect?) {
        val normalized = boundsInRoot?.takeUnless { it.isEmpty }
        if (cardBounds == normalized) return
        cardBounds = normalized
        refreshDropPoint()
    }

    fun updateSheetBounds(boundsInRoot: Rect?) {
        val normalized = boundsInRoot?.takeUnless { it.isEmpty }
        if (sheetBounds == normalized) return
        sheetBounds = normalized
        refreshDropPoint()
    }

    internal fun updateFallbackViewport(boundsInRoot: Rect) {
        if (boundsInRoot.isEmpty || fallbackViewportBounds == boundsInRoot) return
        fallbackViewportBounds = boundsInRoot
        if (mapBounds == null) refreshDropPoint()
    }

    internal fun updateDensity(value: Float) {
        if (value <= 0f || density == value) return
        density = value
        refreshDropPoint()
    }

    internal fun isSessionActive(sessionId: Long): Boolean =
        sessionId != 0L && sessionId == currentSessionId && active != null

    internal fun begin(start: Boolean, pointerInRoot: Offset, liftPx: Float): Long {
        if (currentSessionId != 0L) cancel()
        val id = ++nextSessionId
        currentSessionId = id
        val drop = evaluateDropPoint(pointerInRoot, liftPx)
        active =
            PinDragState(
                sessionId = id,
                start = start,
                pointerInRoot = pointerInRoot,
                liftPx = liftPx,
                dropPointInRoot = drop,
            )
        needsEdgePan = evaluateEdgePan(pointerInRoot, liftPx) != Offset.Zero
        onDragStart(start)
        return id
    }

    internal fun move(sessionId: Long, pointerInRoot: Offset) {
        val current = active ?: return
        if (sessionId != currentSessionId) return
        val drop = evaluateDropPoint(pointerInRoot, current.liftPx)
        if (current.pointerInRoot != pointerInRoot || current.dropPointInRoot != drop) {
            active = current.copy(pointerInRoot = pointerInRoot, dropPointInRoot = drop)
        }
        needsEdgePan = evaluateEdgePan(pointerInRoot, current.liftPx) != Offset.Zero
    }

    internal fun finish(sessionId: Long, cancelled: Boolean): Boolean {
        if (sessionId == 0L || sessionId != currentSessionId) return false
        val current = active
        currentSessionId = 0L
        active = null
        needsEdgePan = false
        if (current == null) return false
        val dropInRoot = if (cancelled) null else evaluateDropPoint(current.pointerInRoot, current.liftPx)
        if (dropInRoot != null) {
            val mapLocal = toMapLocalOffset(dropInRoot, effectiveViewport)
            onDrop(current.start, mapLocal)
            onDragEnd(current.start, true)
            return true
        }
        onDragEnd(current.start, false)
        return false
    }

    fun cancel() {
        val id = currentSessionId
        if (id != 0L) finish(id, cancelled = true)
    }

    internal fun stepEdgePan(frameScale: Float) {
        val current = active ?: return
        if (frameScale <= 0f) return
        val step = evaluateEdgePan(current.pointerInRoot, current.liftPx)
        needsEdgePan = step != Offset.Zero
        if (step != Offset.Zero) {
            onEdgePan(Offset(step.x * frameScale, step.y * frameScale))
        }
    }

    private fun evaluateEdgePan(pointerInRoot: Offset, liftPx: Float): Offset =
        computePinEdgePan(
            pointerInRoot = pointerInRoot,
            liftPx = liftPx,
            viewportBounds = effectiveViewport,
            cardBounds = cardBounds,
            sheetBounds = sheetBounds,
            cardMarginPx = PIN_DRAG_CARD_MARGIN_DP * density,
            edgeMarginPx = PIN_DRAG_EDGE_MARGIN_DP * density,
            maxStepPx = PIN_DRAG_EDGE_MAX_STEP_DP * density,
        )

    private fun evaluateDropPoint(pointerInRoot: Offset, liftPx: Float): Offset? =
        computePinDropPoint(
            pointerInRoot = pointerInRoot,
            liftPx = liftPx,
            viewportBounds = effectiveViewport,
            cardBounds = cardBounds,
            sheetBounds = sheetBounds,
            cardMarginPx = PIN_DRAG_CARD_MARGIN_DP * density,
        )

    private fun refreshDropPoint() {
        val current =
            active
                ?: run {
                    needsEdgePan = false
                    return
                }
        val drop = evaluateDropPoint(current.pointerInRoot, current.liftPx)
        if (drop != current.dropPointInRoot) {
            active = current.copy(dropPointInRoot = drop)
        }
        needsEdgePan = evaluateEdgePan(current.pointerInRoot, current.liftPx) != Offset.Zero
    }
}

@Composable
internal fun rememberPinDragController(
    onDragStart: (start: Boolean) -> Unit = {},
    onEdgePan: (deltaPx: Offset) -> Unit = {},
    onDrop: (start: Boolean, mapLocalOffset: Offset) -> Unit = { _, _ -> },
    onDragEnd: (start: Boolean, dropped: Boolean) -> Unit = { _, _ -> },
): PinDragController {
    val controller = remember { PinDragController() }
    val density = LocalDensity.current.density
    SideEffect {
        controller.onDragStart = onDragStart
        controller.onEdgePan = onEdgePan
        controller.onDrop = onDrop
        controller.onDragEnd = onDragEnd
        controller.updateDensity(density)
    }
    return controller
}

/**
 * Full-screen non-interactive overlay rendering the lifted ghost pin, landing shadow oval, and "Start here" / "Go here"
 * pill matching web `.pin-ghost` (index.html lines 842-849).
 */
@Composable
internal fun PinDragOverlay(
    controller: PinDragController,
    modifier: Modifier = Modifier,
) {
    val active = controller.active ?: return
    val densityObj = LocalDensity.current
    val density = densityObj.density
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    var overlayOriginInRoot by remember { mutableStateOf(Offset.Zero) }

    SideEffect {
        controller.updateDensity(density)
    }

    Box(
        modifier =
            modifier.fillMaxSize().onGloballyPositioned { coords ->
                overlayOriginInRoot = coords.positionInRoot()
                controller.updateFallbackViewport(coords.boundsInRoot())
            },
    ) {
        val tip = active.tipInRoot - overlayOriginInRoot

        val entryScale =
            remember(active.sessionId, reducedMotion) {
                Animatable(if (reducedMotion) 1f else 0.4f)
            }
        LaunchedEffect(active.sessionId, reducedMotion) {
            if (reducedMotion) {
                entryScale.snapTo(1f)
            } else {
                entryScale.animateTo(
                    targetValue = 1f,
                    animationSpec = tween(durationMillis = 200, easing = ChromeBounceEasing),
                )
            }
        }

        val labelText = tr(if (active.start) "Start here" else "Go here")
        val shadowOffset =
            IntOffset(
                x = (tip.x - 7f * density).roundToInt(),
                y = (tip.y - 3f * density).roundToInt(),
            )
        val pinBoxOffset =
            IntOffset(
                x = (tip.x - 33f * density).roundToInt(),
                y = (tip.y - 53f * density).roundToInt(),
            )
        val labelBottomOffsetPx = 58f * density
        val labelEdgePadPx = 8f * density

        Layout(
            modifier = Modifier.fillMaxSize().testTag("pin-drag-ghost"),
            content = {
                // 0: Landing shadow oval (.pin-ghost i), hidden when off-zone
                if (active.canDrop) {
                    Canvas(
                        modifier = Modifier.size(width = 14.dp, height = 6.dp).testTag("pin-drag-shadow"),
                    ) {
                        drawOval(color = Color.Black.copy(alpha = 0.35f))
                    }
                }

                // 1: Lifted pin artwork (.pin-ghost svg), dimmed to 0.35 when off-zone
                GhostPinArt(
                    start = active.start,
                    palette = palette,
                    modifier =
                        Modifier.size(width = 66.dp, height = 76.dp).testTag("pin-drag-pin").graphicsLayer {
                            alpha = if (active.canDrop) 1f else PIN_DRAG_OFF_ALPHA
                            scaleX = entryScale.value
                            scaleY = entryScale.value
                            transformOrigin = TransformOrigin(0.5f, 56f / 76f)
                            if (!active.canDrop) {
                                compositingStrategy = CompositingStrategy.Offscreen
                            }
                        },
                )

                // 2: Action pill (.pin-ghost b), hidden when off-zone
                if (active.canDrop) {
                    Surface(
                        modifier = Modifier.testTag("pin-drag-label"),
                        shape = RoundedCornerShape(11.dp),
                        color = palette.barText,
                        shadowElevation = 2.dp,
                    ) {
                        Text(
                            text = labelText,
                            color = palette.barBg,
                            fontSize = 12.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            softWrap = false,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                        )
                    }
                }
            },
        ) { measurables, constraints ->
            val loose = constraints.copy(minWidth = 0, minHeight = 0)
            val width = constraints.maxWidth
            val height = constraints.maxHeight
            if (active.canDrop) {
                val shadowPlaceable = measurables[0].measure(loose)
                val pinPlaceable = measurables[1].measure(loose)
                val labelPlaceable = measurables[2].measure(loose)
                val pad = labelEdgePadPx.roundToInt()
                val centeredX = (tip.x - labelPlaceable.width / 2f).roundToInt()
                val labelX =
                    if (width > labelPlaceable.width + 2 * pad) {
                        centeredX.coerceIn(pad, width - labelPlaceable.width - pad)
                    } else {
                        centeredX
                    }
                val labelY = (tip.y - labelBottomOffsetPx - labelPlaceable.height).roundToInt()
                layout(width, height) {
                    shadowPlaceable.place(shadowOffset.x, shadowOffset.y)
                    pinPlaceable.place(pinBoxOffset.x, pinBoxOffset.y)
                    labelPlaceable.place(labelX, labelY)
                }
            } else {
                val pinPlaceable = measurables[0].measure(loose)
                layout(width, height) {
                    pinPlaceable.place(pinBoxOffset.x, pinBoxOffset.y)
                }
            }
        }
    }
}

@Composable
private fun GhostPinArt(
    start: Boolean,
    palette: ChromePalette,
    modifier: Modifier = Modifier,
) {
    val rawPath = remember { PathParser().parsePathString(GHOST_PIN_BODY_PATH).toPath().asAndroidPath() }
    val scaledPath = remember { AndroidPath() }
    val matrix = remember { Matrix() }
    val paint = remember {
        AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG).apply {
            strokeCap = AndroidPaint.Cap.ROUND
            strokeJoin = AndroidPaint.Join.ROUND
        }
    }

    Canvas(modifier) {
        val density = this.density
        val padLeft = 14f * density
        val padTop = 8f * density
        val artW = 38f * density
        val artH = 48f * density
        val sx = artW / 30f
        val sy = artH / 38f
        val avgScale = (sx + sy) * 0.5f

        matrix.reset()
        matrix.postTranslate(2f, 2f)
        matrix.postScale(sx, sy)
        matrix.postTranslate(padLeft, padTop)
        rawPath.transform(matrix, scaledPath)

        val dotX = padLeft + 15f * sx
        val dotY = padTop + 15f * sy
        val dotR = 5f * avgScale

        drawIntoCanvas { canvas ->
            val native = canvas.nativeCanvas
            paint.style = AndroidPaint.Style.FILL
            paint.color = (if (start) palette.pinFromFill else palette.pinToFill).toArgb()
            paint.setShadowLayer(7f * density, 0f, 9f * density, 0x4D000000)
            native.drawPath(scaledPath, paint)
            paint.clearShadowLayer()

            if (start) {
                paint.style = AndroidPaint.Style.STROKE
                paint.strokeWidth = 3.5f * avgScale
                paint.color = palette.pinFromStroke.toArgb()
                native.drawPath(scaledPath, paint)
            }

            paint.style = AndroidPaint.Style.FILL
            paint.color = (if (start) palette.pinFromDot else palette.pinToDot).toArgb()
            native.drawCircle(dotX, dotY, dotR, paint)
        }
    }
}
