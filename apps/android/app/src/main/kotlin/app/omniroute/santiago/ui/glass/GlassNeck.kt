package app.omniroute.santiago.ui.glass

import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.LocalGlassAppearance
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import kotlin.math.pow

/** Where the neck between the bar and its rising panel lets go, and where the last of it is drawn in. */
internal const val NECK_PINCH = 0.90f
internal const val NECK_GONE = 0.98f

private const val NECK_WAIST_DP = 36f
/** How far a foot spreads past the waist, per pixel of gap. */
private const val NECK_FLARE = 1.5f
/** The bar's round end, which the feet stay clear of. */
private const val NECK_END_DP = 30f

/**
 * The neck's outline, in pixels: a pure function of the panel's progress, so a finger that turns back retraces it. Two
 * mirrored halves, one hanging from the panel and one standing on the bar, each [tip] high. They are one body [waist]
 * wide on either side of the middle until the pinch, then two points that sink back into their glass.
 */
internal class NeckShape {
    var gap = 0f
        private set

    var waist = 0f
        private set

    var foot = 0f
        private set

    var tip = 0f
        private set

    /**
     * False: there is nothing to draw. The panel's lower edge is [rest] above the bar when open, [travel] lower at 0.
     */
    fun update(progress: Float, rest: Float, travel: Float, width: Float, density: Float): Boolean {
        gap = rest - travel * (1f - progress)
        waist = 0f
        foot = 0f
        tip = 0f
        val room = width * 0.5f - NECK_END_DP * density
        if (!(gap > 0f) || !(progress < NECK_GONE) || room <= 0f) return false
        if (progress < NECK_PINCH) {
            val start = (1f - rest / travel).coerceAtLeast(0f)
            val left = ((NECK_PINCH - progress) / (NECK_PINCH - start)).coerceIn(0f, 1f)
            waist = NECK_WAIST_DP * density * left.pow(1.15f)
            foot = waist + NECK_FLARE * gap
            tip = gap * 0.5f
        } else {
            val left = (NECK_GONE - progress) / (NECK_GONE - NECK_PINCH)
            val pinched = rest - travel * (1f - NECK_PINCH)
            foot = NECK_FLARE * pinched * mix(0.5f, 1f, left)
            tip = pinched * 0.5f * glassSmoothstep(0f, 1f, left)
        }
        foot = foot.coerceAtMost(room)
        waist = waist.coerceAtMost(foot)
        return true
    }
}

/**
 * The glass that still joins the Map layers panel to the Maps tab while the panel lifts off the bar. It fills only the
 * open gap between the two, thins as the gap grows and parts before the panel is open.
 *
 * Place it bottom-centred on the bar's top edge. [progress] is read while drawing, in a layer of its own: a moving
 * panel redraws this strip and nothing else. It has no clock, no input, no semantics, and draws nothing at rest.
 * Without liquid glass (off, or high contrast) or with [reducedMotion] (calm glass included) it does not exist.
 */
@Composable
internal fun LayersPanelNeck(
    progress: () -> Float,
    restGap: Dp,
    travel: Dp,
    reducedMotion: Boolean,
    opaqueBackdrop: Boolean,
    modifier: Modifier = Modifier,
) {
    if (!LocalLiquidGlassEnabled.current || reducedMotion) return
    val light = LocalGlassLight.current
    val appearance = LocalGlassAppearance.current
    Spacer(
        modifier
            .fillMaxWidth()
            .height(restGap)
            .graphicsLayer { clip = true }
            .drawWithCache {
                val style = GlassStyle.adjusted(light, appearance.frost, appearance.tint, appearance.depth)
                val spec = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop, style)
                // The panel's own body. At night a little light gathers in it, or it would be lost on a dark map.
                val body = Color.White.copy(alpha = if (light) 0f else 0.12f).compositeOver(spec.bodyAt(1f, 1f))
                // Towards the bar it clears, as the bar's own glass is the clearer one.
                val fill =
                    Brush.verticalGradient(
                        0f to body,
                        1f to if (opaqueBackdrop) body else body.copy(alpha = body.alpha * 0.7f),
                        startY = size.height - 7.dp.toPx(),
                        endY = size.height,
                    )
                val rim = if (light) spec.shadeColor.copy(alpha = 0.20f) else Color.White.copy(alpha = 0.22f)
                val stroke = Stroke(1.dp.toPx())
                val travelPx = travel.toPx()
                val rimFull = 4.dp.toPx()
                val shape = NeckShape()
                val outline = Path()
                val sides = Path()
                onDrawBehind {
                    val p = progress()
                    if (!shape.update(p, size.height, travelPx, size.width, density)) return@onDrawBehind
                    val middle = size.width * 0.5f
                    val panel = size.height - shape.gap
                    val bar = size.height
                    outline.rewind()
                    if (shape.waist > 0f) {
                        outline.moveTo(middle - shape.foot, panel)
                        outline.side(shape, middle, panel, bar, -1f)
                        outline.lineTo(middle + shape.foot, bar)
                        outline.sideUp(shape, middle, panel, bar, 1f)
                        outline.close()
                    } else {
                        outline.point(shape, middle, panel, 1f)
                        outline.point(shape, middle, bar, -1f)
                    }
                    drawPath(outline, fill, alpha = p)

                    // The rims of both surfaces run on along the neck, and are gone before its sides would cross.
                    val lit = p * unit(shape.waist / rimFull) * unit(shape.gap / (rimFull * 0.5f))
                    if (lit <= VEIL_GONE) return@onDrawBehind
                    sides.rewind()
                    sides.moveTo(middle - shape.foot, panel)
                    sides.side(shape, middle, panel, bar, -1f)
                    sides.moveTo(middle + shape.foot, panel)
                    sides.side(shape, middle, panel, bar, 1f)
                    clipRect(top = panel) { drawPath(sides, rim, alpha = lit, style = stroke) }
                }
            },
    )
}

/** One side of the joined neck, from the panel down to the bar: level at both ends, upright at the waist. */
private fun Path.side(shape: NeckShape, middle: Float, panel: Float, bar: Float, sign: Float) {
    val foot = middle + sign * shape.foot
    val waist = middle + sign * shape.waist
    val bend = foot + (waist - foot) * NECK_BEND
    val rise = shape.tip * NECK_RISE
    cubicTo(bend, panel, waist, panel + rise, waist, panel + shape.tip)
    cubicTo(waist, bar - rise, bend, bar, foot, bar)
}

/** [side], from the bar up to the panel. */
private fun Path.sideUp(shape: NeckShape, middle: Float, panel: Float, bar: Float, sign: Float) {
    val foot = middle + sign * shape.foot
    val waist = middle + sign * shape.waist
    val bend = foot + (waist - foot) * NECK_BEND
    val rise = shape.tip * NECK_RISE
    cubicTo(bend, bar, waist, bar - rise, waist, bar - shape.tip)
    cubicTo(waist, panel + rise, bend, panel, foot, panel)
}

/** What is left on one surface after the pinch: a point on [edge], growing [down] (1) or up (-1). */
private fun Path.point(shape: NeckShape, middle: Float, edge: Float, down: Float) {
    val bend = shape.foot * (1f - NECK_BEND)
    val rise = edge + down * shape.tip * NECK_RISE
    moveTo(middle - shape.foot, edge)
    cubicTo(middle - bend, edge, middle, rise, middle, edge + down * shape.tip)
    cubicTo(middle, rise, middle + bend, edge, middle + shape.foot, edge)
    close()
}

private const val NECK_BEND = 0.6f
private const val NECK_RISE = 0.45f
