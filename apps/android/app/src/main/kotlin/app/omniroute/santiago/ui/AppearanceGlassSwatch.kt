package app.omniroute.santiago.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import app.omniroute.santiago.storage.GlassAppearance

private const val BLUR_LAYERS = 6

/**
 * A scrap of line map under a piece of glass, drawn with the tuning from [look]. It only hints at the result; the real
 * glass is on the map behind the editor. [look] is read while drawing, so a slider being dragged redraws the swatch
 * without recomposing it. With [glass] off the pill is solid.
 */
@Composable
internal fun AppearanceGlassSwatch(
    look: () -> GlassAppearance,
    light: Boolean,
    modifier: Modifier = Modifier,
    glass: Boolean = true,
) {
    val colors = santiagoColors
    val land = if (colors.isDark) Color(0xFF2B3038) else Color(0xFFE6EBE1)
    val lineColors = listOf(colors.sun, colors.tang, colors.you)
    val lightness by
        animateFloatAsState(
            targetValue = if (light) 1f else 0f,
            animationSpec = SantiagoMotion.easeTween(220, isReducedMotion),
            label = "swatchTone",
        )
    Spacer(
        modifier.drawWithCache {
            val lines = transitLines(size)
            val lineWidth = 3.5.dp.toPx()
            val crisp = Stroke(lineWidth, cap = StrokeCap.Round, join = StrokeJoin.Round)
            val pillSize = Size(size.width * 0.74f, size.height * 0.54f)
            val pill = Rect(Offset((size.width - pillSize.width) / 2f, (size.height - pillSize.height) / 2f), pillSize)
            val radius = CornerRadius(pill.height / 2f)
            val pillPath = Path().apply { addRoundRect(RoundRect(pill, radius)) }
            onDrawBehind {
                val tuning = look()
                val body = lerp(Color(0xFF1B1D22), Color.White, lightness)
                drawRect(land)
                lines.forEachIndexed { index, path -> drawPath(path, lineColors[index], style = crisp) }
                drawPillShadow(pill, radius, if (glass) tuning.depth else 0.5f)
                if (!glass) {
                    drawPath(pillPath, colors.barBg)
                    return@onDrawBehind
                }
                clipPath(pillPath) {
                    drawRect(land)
                    // Deeper edges bend the map more, so the lines step sideways where they enter the glass.
                    scale(1f + 0.35f * tuning.depth, pivot = pill.center) {
                        lines.forEachIndexed { index, path ->
                            drawFrostedLine(path, lineColors[index], lineWidth, tuning.frost)
                        }
                    }
                    drawRect(body.copy(alpha = lerp(0.10f, 0.78f, tuning.tint)))
                    drawRect(
                        Brush.verticalGradient(
                            listOf(Color.White.copy(alpha = 0.26f), Color.Transparent),
                            startY = pill.top,
                            endY = pill.center.y,
                        ),
                    )
                }
                val rim = lerp(0.6f, 2.4f, tuning.depth).dp.toPx()
                drawRoundRect(
                    brush =
                        Brush.linearGradient(
                            0f to Color.White.copy(alpha = lerp(0.45f, 1f, tuning.depth)),
                            0.5f to Color.White.copy(alpha = 0.18f),
                            1f to Color.White.copy(alpha = lerp(0.25f, 0.8f, tuning.depth)),
                            start = pill.topLeft,
                            end = pill.bottomRight,
                        ),
                    topLeft = pill.topLeft + Offset(rim / 2f, rim / 2f),
                    size = Size(pill.width - rim, pill.height - rim),
                    cornerRadius = CornerRadius((pill.height - rim) / 2f),
                    style = Stroke(rim),
                )
            }
        },
    )
}

/** Three lines on the 45 degree grid of a transit map. */
private fun transitLines(size: Size): List<Path> {
    val w = size.width
    val h = size.height
    fun line(vararg turns: Pair<Float, Float>) =
        Path().apply {
            moveTo(turns[0].first, turns[0].second)
            for ((x, y) in turns.drop(1)) lineTo(x, y)
        }
    return listOf(
        line(-h * 0.1f to h * 0.30f, w * 0.30f to h * 0.30f, w * 0.30f + h * 0.5f to h * 0.80f, w * 1.1f to h * 0.80f),
        line(w * 0.5f - h * 0.75f to h * 1.1f, w * 0.5f + h * 0.45f to -h * 0.1f),
        line(-h * 0.1f to h * 0.66f, w * 0.52f to h * 0.66f, w * 0.52f + h * 0.44f to h * 0.22f, w * 1.1f to h * 0.22f),
    )
}

/** Blur without RenderEffect (Android 12+): the same line drawn wider and fainter a few times. */
private fun DrawScope.drawFrostedLine(path: Path, color: Color, width: Float, frost: Float) {
    val spread = 13.dp.toPx() * frost
    val alpha = lerp(0.42f, 0.13f, frost)
    for (layer in 1..BLUR_LAYERS) {
        drawPath(
            path = path,
            color = color.copy(alpha = alpha),
            style = Stroke(width + spread * layer / BLUR_LAYERS, cap = StrokeCap.Round, join = StrokeJoin.Round),
        )
    }
}

private fun DrawScope.drawPillShadow(pill: Rect, radius: CornerRadius, depth: Float) {
    val alpha = lerp(0.03f, 0.10f, depth)
    for (layer in 1..3) {
        val grow = layer * 1.dp.toPx()
        drawRoundRect(
            color = Color.Black.copy(alpha = alpha),
            topLeft = Offset(pill.left - grow, pill.top - grow + 1.5.dp.toPx()),
            size = Size(pill.width + 2 * grow, pill.height + 2 * grow),
            cornerRadius = CornerRadius(radius.x + grow),
        )
    }
}
