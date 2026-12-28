package app.omniroute.santiago.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt

/** What a slider changes. Its line is drawn as that change, from none at the start to full at the end. */
internal enum class TuningLine {
    Frost,
    Tint,
    Depth,
}

/** The designed look sits in the middle and holds the thumb slightly. */
private const val REST = 0.5f
private const val REST_REACH = 0.015f

private val ThumbRadius = 12.dp
private val TrackInset = 14.dp

/** A finger this close to the middle of the thumb is on it. */
private val ThumbReach = 24.dp

internal fun tuningPercent(value: Float): Int = (value * 100f).roundToInt()

/** The keys that move a slider. */
internal val TuningKeys =
    setOf(Key.DirectionLeft, Key.DirectionRight, Key.PageUp, Key.PageDown, Key.MoveHome, Key.MoveEnd)

/** The key whose preview is running: what the slider showed when it went down, and what it shows for it. */
private class HeldKey(val key: Key, val from: Float, val to: Float)

/**
 * A 0 to 1 slider drawn as a transit line with an interchange as its thumb.
 *
 * [onPreview] runs for every move of a drag or held key and must not write to disk. Each preview ends with exactly one
 * [onCommit] (finger or key lifted) or [onCancel] (the system took the gesture, for example for Back, the keyboard
 * moved on with the key still down, or the slider left the screen). A key counts only where it went down. Taps and
 * accessibility actions only commit; a tap on the thumb itself changes nothing.
 */
@Composable
internal fun AppearanceTuningSlider(
    label: String,
    line: TuningLine,
    value: Float,
    onPreview: (Float) -> Unit,
    onCommit: (Float) -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val haptic = LocalHapticFeedback.current
    val focus = remember { MutableInteractionSource() }
    val focused by focus.collectIsFocusedAsState()
    val latest by rememberUpdatedState(value)
    val preview by rememberUpdatedState(onPreview)
    val commit by rememberUpdatedState(onCommit)
    val cancel by rememberUpdatedState(onCancel)

    var held by remember { mutableStateOf<HeldKey?>(null) }
    fun dropHeld() {
        if (held == null) return
        held = null
        cancel()
    }
    DisposableEffect(Unit) { onDispose { dropHeld() } }

    var dragging by remember { mutableStateOf(false) }
    val settled =
        animateFloatAsState(
            targetValue = value,
            animationSpec = if (dragging || reduced) snap() else SantiagoMotion.springTween(280),
            label = "tuningPosition",
        )
    val grab by
        animateFloatAsState(
            targetValue = if (dragging) 1f else 0f,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "tuningGrab",
        )
    val percent = "${tuningPercent(value)}%"

    // The 48dp touch strip reaches up under the label row to keep the rows compact.
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy((-12).dp)) {
        Row(
            modifier = Modifier.fillMaxWidth().semantics { hideFromAccessibility() },
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = label,
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                color = colors.barText,
            )
            Text(
                text = percent,
                style = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                fontWeight = FontWeight.SemiBold,
                color = colors.accentInk,
            )
        }
        Canvas(
            Modifier.fillMaxWidth()
                .height(48.dp)
                .semantics {
                    contentDescription = label
                    stateDescription = percent
                    progressBarRangeInfo = ProgressBarRangeInfo(value, 0f..1f)
                    setProgress { target ->
                        if (!target.isFinite()) return@setProgress false
                        commit(target.coerceIn(0f, 1f))
                        true
                    }
                }
                // Elsewhere the release would never arrive, and saving here could write through Back or the switch.
                .onFocusChanged { if (!it.isFocused) dropHeld() }
                .onKeyEvent { event ->
                    val target =
                        when (event.key) {
                            Key.DirectionRight -> latest + if (rtl) -0.01f else 0.01f
                            Key.DirectionLeft -> latest + if (rtl) 0.01f else -0.01f
                            Key.PageUp -> latest + 0.1f
                            Key.PageDown -> latest - 0.1f
                            Key.MoveHome -> 0f
                            Key.MoveEnd -> 1f
                            else -> return@onKeyEvent false
                        }
                    val hold = held
                    if (event.type == KeyEventType.KeyDown) {
                        // Repeats of a key that went down before the focus came here are not a gesture on this slider.
                        if (event.nativeKeyEvent.repeatCount == 0 || hold?.key == event.key) {
                            val next = target.coerceIn(0f, 1f)
                            held = HeldKey(event.key, from = latest, to = next)
                            preview(next)
                        }
                    } else if (event.type == KeyEventType.KeyUp && hold?.key == event.key) {
                        held = null
                        // Up again before the new value has come back, the key saves what it showed.
                        commit(if (latest == hold.from) hold.to else latest)
                    }
                    true
                }
                .focusable(interactionSource = focus)
                .pointerInput(rtl) {
                    val inset = TrackInset.toPx()
                    fun travel() = (size.width - 2 * inset).coerceAtLeast(1f)
                    fun valueAt(x: Float): Float {
                        val along = ((x - inset) / travel()).coerceIn(0f, 1f)
                        val raw = if (rtl) 1f - along else along
                        return if (abs(raw - REST) <= REST_REACH) REST else raw
                    }
                    fun thumbX() = inset + travel() * if (rtl) 1f - latest else latest
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        var past = 0f
                        val slop =
                            awaitHorizontalTouchSlopOrCancellation(down.id) { change, overSlop ->
                                past = overSlop
                                change.consume()
                            }
                        if (slop == null) {
                            // Lifted without moving is a tap; a vertical scroll or a cancel consumed the pointer.
                            val up = currentEvent.changes.firstOrNull { it.id == down.id }
                            if (up != null && !up.pressed && !up.isConsumed) {
                                up.consume()
                                // A finger that only rested on the thumb is not aiming anywhere else.
                                if (abs(up.position.x - thumbX()) > ThumbReach.toPx()) commit(valueAt(up.position.x))
                            }
                            return@awaitEachGesture
                        }
                        // Grabbed at the thumb it keeps its place under the finger, elsewhere it comes to the finger.
                        val hold =
                            if (abs(down.position.x - thumbX()) <= ThumbReach.toPx()) slop.position.x - past - thumbX()
                            else 0f
                        var shown = latest
                        fun moveTo(x: Float) {
                            val next = valueAt(x - hold)
                            if (next == REST && shown != REST)
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            shown = next
                            preview(next)
                        }
                        var lifted = false
                        dragging = true
                        try {
                            moveTo(slop.position.x)
                            lifted =
                                horizontalDrag(slop.id) { change ->
                                    change.consume()
                                    moveTo(change.position.x)
                                }
                        } finally {
                            dragging = false
                            if (lifted) commit(shown) else cancel()
                        }
                    }
                },
        ) {
            val position = if (dragging) value else settled.value
            // Everything drawn is symmetric top to bottom, so right to left is a plain mirror.
            scale(scaleX = if (rtl) -1f else 1f, scaleY = 1f) {
                val start = TrackInset.toPx()
                val end = size.width - start
                val y = center.y
                val x = start + (end - start) * position
                clipRect(right = x) { drawTuningLine(line, start, end, y, colors.accentInk, 1f) }
                clipRect(left = x) { drawTuningLine(line, start, end, y, colors.barSecondary, 0.36f) }
                val rest = start + (end - start) * REST
                drawLine(
                    color = colors.barSecondary,
                    start = Offset(rest, y + 8.dp.toPx()),
                    end = Offset(rest, y + 11.5.dp.toPx()),
                    strokeWidth = 1.5.dp.toPx(),
                )
                val radius = ThumbRadius.toPx() * (1f + 0.14f * grab)
                val ring = 4.dp.toPx()
                drawCircle(Color.Black.copy(alpha = 0.10f), radius + 1.5.dp.toPx(), Offset(x, y + 1.5.dp.toPx()))
                drawCircle(Color.White, radius, Offset(x, y))
                drawCircle(colors.userBlue, radius - ring / 2f, Offset(x, y), style = Stroke(ring))
                if (focused) drawCircle(colors.you, radius + 3.5.dp.toPx(), Offset(x, y), style = Stroke(2.dp.toPx()))
            }
        }
    }
}

/** Frost goes from a sharp to a blurred line, Tint from an empty to a filled one, Depth from thin to thick. */
private fun DrawScope.drawTuningLine(line: TuningLine, start: Float, end: Float, y: Float, color: Color, alpha: Float) {
    when (line) {
        TuningLine.Frost ->
            for (layer in 1..5) {
                drawPath(
                    taper(start, 1.75.dp.toPx(), end, (1f + 1.8f * layer).dp.toPx(), y),
                    color.copy(alpha = 0.3f * alpha),
                )
            }
        TuningLine.Tint -> {
            val half = 4.5.dp.toPx()
            val topLeft = Offset(start - half, y - half)
            val size = Size(end - start + 2 * half, 2 * half)
            drawRoundRect(
                brush =
                    Brush.horizontalGradient(
                        listOf(color.copy(alpha = 0f), color.copy(alpha = alpha)),
                        startX = start,
                        endX = end,
                    ),
                topLeft = topLeft,
                size = size,
                cornerRadius = CornerRadius(half),
            )
            drawRoundRect(color.copy(alpha = alpha), topLeft, size, CornerRadius(half), Stroke(1.5.dp.toPx()))
        }
        TuningLine.Depth -> drawPath(taper(start, 1.dp.toPx(), end, 6.5.dp.toPx(), y), color.copy(alpha = alpha))
    }
}

/** A line with round ends that is [startHalf] thick to each side at [start] and [endHalf] at [end]. */
private fun taper(start: Float, startHalf: Float, end: Float, endHalf: Float, y: Float): Path =
    Path().apply {
        moveTo(start, y - startHalf)
        lineTo(end, y - endHalf)
        arcTo(Rect(Offset(end, y), endHalf), -90f, 180f, forceMoveTo = false)
        lineTo(start, y + startHalf)
        arcTo(Rect(Offset(start, y), startHalf), 90f, 180f, forceMoveTo = false)
        close()
    }
