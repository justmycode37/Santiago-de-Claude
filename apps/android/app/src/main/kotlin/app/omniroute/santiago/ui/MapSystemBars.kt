package app.omniroute.santiago.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsBottomHeight
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

/** Dense coverage at the outer screen edge so light/dark system icons stay legible with subtle translucency. */
internal const val MAP_SYSTEM_BAR_EDGE_ALPHA = 0.94f
/** Protective coverage held through the inset boundary so even low-luminance gesture handles stay readable. */
internal const val MAP_SYSTEM_BAR_INSET_ALPHA = 0.90f
/** Extra height past the inset over which the fade finishes smoothly to zero without mounding over the map. */
internal val MAP_SYSTEM_BAR_FADE_TAIL = 18.dp
private const val MAP_SYSTEM_BAR_TAIL_SEGMENTS = 5

/**
 * Alpha of the main-map glass system-bar fade at [distanceFromEdgePx] inward from the outer screen edge. Returns `0f`
 * when [insetPx] is non-positive or once past `insetPx + tailPx`.
 */
internal fun mapSystemBarFadeAlpha(
    distanceFromEdgePx: Float,
    insetPx: Float,
    tailPx: Float,
): Float {
    if (insetPx <= 0f) return 0f
    if (distanceFromEdgePx <= 0f) return MAP_SYSTEM_BAR_EDGE_ALPHA
    if (distanceFromEdgePx <= insetPx) {
        val t = distanceFromEdgePx / insetPx
        return MAP_SYSTEM_BAR_EDGE_ALPHA + (MAP_SYSTEM_BAR_INSET_ALPHA - MAP_SYSTEM_BAR_EDGE_ALPHA) * t
    }
    if (tailPx <= 0f || distanceFromEdgePx >= insetPx + tailPx) return 0f
    val u = (distanceFromEdgePx - insetPx) / tailPx
    val smooth = 1f - u * u * (3f - 2f * u)
    return MAP_SYSTEM_BAR_INSET_ALPHA * smooth
}

internal fun mapSystemBarFadeBrush(
    color: Color,
    insetPx: Float,
    totalHeightPx: Float,
    top: Boolean,
): Brush {
    val safeTotal = totalHeightPx.coerceAtLeast(1f)
    val clampedInset = insetPx.coerceIn(0f, safeTotal)
    val tailPx = (safeTotal - clampedInset).coerceAtLeast(0f)
    val stopCount = if (tailPx > 0f) 2 + MAP_SYSTEM_BAR_TAIL_SEGMENTS else 2
    val stops =
        Array(stopCount) { i ->
            val distance =
                when (i) {
                    0 -> 0f
                    1 -> clampedInset
                    else -> clampedInset + tailPx * (i - 1) / MAP_SYSTEM_BAR_TAIL_SEGMENTS
                }
            val fraction = (distance / safeTotal).coerceIn(0f, 1f)
            val alpha =
                if (i == stopCount - 1 && tailPx > 0f) {
                    0f
                } else {
                    mapSystemBarFadeAlpha(distance, clampedInset, tailPx)
                }
            (if (top) fraction else 1f - fraction) to color.copy(alpha = alpha)
        }
    if (!top) stops.reverse()
    return Brush.verticalGradient(*stops, startY = 0f, endY = safeTotal)
}

private fun Modifier.mapSystemBarFade(
    color: Color,
    insets: WindowInsets,
    top: Boolean,
): Modifier =
    this.layout { measurable, constraints ->
            val insetPx = if (top) insets.getTop(this) else insets.getBottom(this)
            val totalPx = if (insetPx > 0) insetPx + MAP_SYSTEM_BAR_FADE_TAIL.roundToPx() else 0
            val height = totalPx.coerceIn(constraints.minHeight, constraints.maxHeight)
            val placeable = measurable.measure(constraints.copy(minHeight = height, maxHeight = height))
            layout(placeable.width, height) { placeable.place(0, 0) }
        }
        .drawWithCache {
            val insetPx = (if (top) insets.getTop(this) else insets.getBottom(this)).toFloat()
            if (insetPx <= 0f || size.width <= 0f || size.height <= 0f) {
                return@drawWithCache onDrawBehind {}
            }
            val brush =
                mapSystemBarFadeBrush(
                    color = color,
                    insetPx = insetPx,
                    totalHeightPx = size.height,
                    top = top,
                )
            onDrawBehind { drawRect(brush) }
        }

/** Keep the clock and gesture handle legible without changing the renderer's projection or tap origin. */
@Composable
internal fun BoxScope.MapSystemBars() {
    val barColor = santiagoColors.pageBg
    // The full-screen terrain and station dialogs have their own window. Their
    // system icons otherwise follow Android's theme even when the app overrides it.
    val window = (LocalView.current.parent as? DialogWindowProvider)?.window
    val dark = santiagoColors.isDark
    if (window != null)
        LaunchedEffect(window, dark) {
            WindowCompat.getInsetsController(window, window.decorView).apply {
                isAppearanceLightStatusBars = !dark
                isAppearanceLightNavigationBars = !dark
            }
        }
    // Only the main map under effective Liquid Glass uses the tonal fade; off,
    // high-contrast, and full-screen dialogs keep the solid bars unchanged.
    val tonalFade = window == null && LocalLiquidGlassEnabled.current
    if (tonalFade) {
        Spacer(
            Modifier.align(Alignment.TopCenter)
                .fillMaxWidth()
                .mapSystemBarFade(barColor, WindowInsets.statusBars, top = true),
        )
        Spacer(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .mapSystemBarFade(barColor, WindowInsets.navigationBars, top = false),
        )
    } else {
        Spacer(
            Modifier.align(Alignment.TopCenter)
                .fillMaxWidth()
                .windowInsetsTopHeight(WindowInsets.statusBars)
                .background(barColor),
        )
        Spacer(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .windowInsetsBottomHeight(WindowInsets.navigationBars)
                .background(barColor),
        )
    }
}
