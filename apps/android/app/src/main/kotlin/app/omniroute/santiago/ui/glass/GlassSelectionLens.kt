package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.node.CompositionLocalConsumerModifierNode
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.GlobalPositionAwareModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.currentValueOf
import androidx.compose.ui.node.requireDensity
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.LocalGlassAppearance
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalReducedMotion
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.sin
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * The travelling selection lens (`SPEC.md` Section 5). At rest a tinted pill framed by a restrained 1dp directional rim
 * (slate with a top-left glint on light glass, soft white on dark glass) so the selected tab reads clearly without
 * competing with the lifted droplet. [openProvider] (0..1) lifts it into a droplet of clear glass: a soft shadow under
 * it, light pooling at the far edge, a sliding highlight, a dispersion rim and the 135° specular rim.
 *
 * The droplet has inertia: it takes the speed of its own layout position, trails a narrower tail behind the finger and
 * settles with one small wobble once it stops ([DropletFlow]). Frames are asked for only while it moves or settles; one
 * held still under a finger costs none, and with reduced motion it never deforms.
 */
internal fun Modifier.liquidSelectionLens(
    radius: Dp,
    openProvider: () -> Float,
    isSheet: Boolean = false,
): Modifier = this then SelectionLensElement(radius, openProvider, isSheet)

private data class SelectionLensElement(
    val radius: Dp,
    val open: () -> Float,
    val sheet: Boolean,
) : ModifierNodeElement<SelectionLensNode>() {
    override fun create() = SelectionLensNode(this)

    override fun update(node: SelectionLensNode) {
        node.lens = this
    }

    override fun InspectorInfo.inspectableProperties() {
        name = "liquidSelectionLens"
        properties["radius"] = radius
        properties["isSheet"] = sheet
    }
}

/** Loose enough for one visible wobble, fast enough to be round again within half a second. */
private val FlowSpring = SpringSpecConfig(omega = 24f, zeta = 0.5f)

/** How strongly a droplet at [dpPerSecond] stretches, -1..1: about two thirds of it at a brisk swipe across the bar. */
internal fun dropletPull(dpPerSecond: Float): Float =
    if (dpPerSecond.isFinite()) dpPerSecond / (abs(dpPerSecond) + 330f) else 0f

/**
 * The stretch of a droplet that is dragged along, -1..1, positive while it travels right. A soft spring follows the
 * pull of its speed, so it stretches with the finger, flips over when the finger turns and wobbles once at the end.
 */
internal class DropletFlow {
    var value by mutableFloatStateOf(0f)
        private set

    private var velocity = 0f

    /** It moved [dp] in [seconds]. False once it lies still and round again: no further step is needed. */
    fun step(dp: Float, seconds: Float): Boolean {
        val dt = seconds.coerceAtLeast(0.001f)
        val pull = dropletPull(dp / dt)
        val next = sampleAnalyticalSpring(value - pull, velocity, pull, dt, FlowSpring)
        if (pull == 0f && abs(next.value) < 0.005f && abs(next.velocity) < 0.12f) {
            rest()
            return false
        }
        value = next.value.coerceIn(-1f, 1f)
        velocity = next.velocity
        return true
    }

    fun rest() {
        value = 0f
        velocity = 0f
    }
}

private class SelectionLensNode(var lens: SelectionLensElement) :
    Modifier.Node(), DrawModifierNode, GlobalPositionAwareModifierNode, CompositionLocalConsumerModifierNode {

    private val flow = DropletFlow()
    private var x = Float.NaN
    private var chase: Job? = null
    private var painter: DropletPainter? = null

    override fun onDetach() {
        chase = null
        flow.rest()
        x = Float.NaN
        painter = null
    }

    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (!coordinates.isAttached) return
        // The middle, which stays put while the bar scales the lens up around it.
        val now = coordinates.localToRoot(Offset(coordinates.size.width * 0.5f, 0f)).x
        val moved = !x.isNaN() && now != x
        x = now
        // At rest the lens is a plain pill, wherever the bar carries it.
        if (moved && chase?.isActive != true && lens.open() > LENS_AT_REST && !currentValueOf(LocalReducedMotion)) {
            follow()
        }
    }

    /** Runs from the first move until the droplet has settled. Positions come from the layout of the frame before. */
    private fun follow() {
        val dp = requireDensity().density
        chase =
            coroutineScope.launch(start = CoroutineStart.UNDISPATCHED) {
                var last = withFrameNanos { it }
                var seen = x
                do {
                    val now = withFrameNanos { it }
                    val here = x
                    val going = flow.step((here - seen) / dp, (now - last) / 1e9f)
                    last = now
                    seen = here
                } while (going)
            }
    }

    override fun ContentDrawScope.draw() {
        if (size.width > 0f && size.height > 0f) {
            val light = currentValueOf(LocalGlassLight)
            val depth = currentValueOf(LocalGlassAppearance).depth
            val paint =
                painter?.takeIf { it.fits(size, density, lens.radius, light, lens.sheet, depth) }
                    ?: DropletPainter(size, density, lens.radius, light, lens.sheet, depth).also { painter = it }
            val open = lens.open().coerceIn(0f, 1f)
            if (open > LENS_AT_REST) {
                paint.droplet(this, open, if (currentValueOf(LocalReducedMotion)) 0f else flow.value * open)
            } else {
                paint.pill(this)
            }
        }
        drawContent()
    }
}

/** Below this the lens is its plain resting pill. */
private const val LENS_AT_REST = 0.001f
/** At full flow the tail reaches this much of the width further back, never more than [TAIL_MAX]. */
private const val TAIL_REACH = 0.18f
private val TAIL_MAX = 14.dp
/** At full flow the tail is narrower by this much of the height on each side, and the whole droplet flatter. */
private const val TAIL_TAPER = 0.12f
private const val FLATTEN = 0.07f

private class DropletPainter(
    private val size: Size,
    private val density: Float,
    private val radius: Dp,
    private val light: Boolean,
    private val sheet: Boolean,
    private val depth: Float,
) {
    private val px = Density(density)
    private val w = size.width
    private val h = size.height
    private val corner = with(px) { min(radius.toPx(), min(w, h) * 0.5f).coerceAtLeast(0f) }
    private val strength = slider(depth, 0.6f, 1f, 1.35f)

    private val rest = selectionRestFill(light)
    private val clear = selectionLiftedFill(light, sheet)

    private val outline = Path()
    private val rimLine = Path()
    private val dispersionLine = Path()
    private val restGlintLine = if (light) Path() else null
    private var shaped = Float.NaN

    private val diagonal = specularDiagonalEnd(w, h)
    /** Light that entered at the top left gathers at the far edge; in light glass that edge shades instead. */
    private val pool =
        (if (light) LiquidGlassTokens.LightShade else Color.White).let { ink ->
            val alpha = (if (light) 0.10f else 0.17f) * strength
            Brush.linearGradient(
                0f to ink.copy(alpha = 0f),
                0.56f to ink.copy(alpha = 0f),
                0.80f to ink.copy(alpha = (alpha * 0.45f).coerceAtMost(1f)),
                1f to ink.copy(alpha = alpha.coerceAtMost(1f)),
                start = Offset.Zero,
                end = diagonal,
            )
        }
    private val dispersion =
        Brush.linearGradient(
            0f to
                (if (light) LiquidGlassTokens.LightDispersionCool else LiquidGlassTokens.DispersionCool).copy(
                    alpha = if (light) 0.32f else 0.26f,
                ),
            0.5f to Color.Transparent,
            1f to
                (if (light) LiquidGlassTokens.LightDispersionWarm else LiquidGlassTokens.DispersionWarm).copy(
                    alpha = if (light) 0.32f else 0.26f,
                ),
            start = Offset.Zero,
            end = diagonal,
        )
    private val rim = specularRimBrush(if (light) 1f else 0.78f, diagonal)
    private val rimStroke = Stroke(with(px) { 1.dp.toPx() })
    private val dispersionStroke = Stroke(with(px) { 2.5.dp.toPx() })
    /** White light alone draws no edge on light glass: a thin shade around the droplet does. */
    private val edge = LiquidGlassTokens.LightShade.copy(alpha = if (light) 0.20f else 0f)
    private val edgeStroke = Stroke(with(px) { 0.75.dp.toPx() })

    private val restCorner = CornerRadius(corner)
    private val restRim = selectionRestRimBrush(light, diagonal)
    private val restRimHalf = rimStroke.width * 0.5f
    private val restRimTopLeft = Offset(restRimHalf, restRimHalf)
    private val restRimSize = Size((w - rimStroke.width).coerceAtLeast(0f), (h - rimStroke.width).coerceAtLeast(0f))
    private val restRimCorner = CornerRadius((corner - restRimHalf).coerceAtLeast(0f))
    private val restGlint = if (light) selectionRestGlintBrush(diagonal) else null
    private val restGlintInset = rimStroke.width * 1.5f
    private val restGlintTopLeft = Offset(restGlintInset, restGlintInset)
    private val restGlintSize =
        Size(
            (w - 2f * restGlintInset).coerceAtLeast(0f),
            (h - 2f * restGlintInset).coerceAtLeast(0f),
        )
    private val restGlintCorner = CornerRadius((corner - restGlintInset).coerceAtLeast(0f))

    private val glintRadius = w * 0.30f
    private val glint =
        Brush.radialGradient(
            0f to Color.White.copy(alpha = if (light) 0.85f else 0.20f),
            0.55f to Color.White.copy(alpha = if (light) 0.34f else 0.08f),
            1f to Color.White.copy(alpha = 0f),
            center = Offset.Zero,
            radius = glintRadius.coerceAtLeast(0.5f),
        )
    private val shadow =
        with(px) {
            buildAnalyticalShadow(w, h, corner, (if (light) 0.20f else 0.34f) * strength, 9.dp.toPx(), 3.dp.toPx())
        }

    fun fits(size: Size, density: Float, radius: Dp, light: Boolean, sheet: Boolean, depth: Float) =
        this.size == size &&
            this.density == density &&
            this.radius == radius &&
            this.light == light &&
            this.sheet == sheet &&
            this.depth == depth

    fun pill(scope: DrawScope) =
        with(scope) {
            drawRoundRect(color = rest, cornerRadius = restCorner)
            if (restRimSize.width > 0f && restRimSize.height > 0f) {
                drawRoundRect(
                    brush = restRim,
                    topLeft = restRimTopLeft,
                    size = restRimSize,
                    cornerRadius = restRimCorner,
                    style = rimStroke,
                )
            }
            if (restGlint != null && restGlintSize.width > 0f && restGlintSize.height > 0f) {
                drawRoundRect(
                    brush = restGlint,
                    topLeft = restGlintTopLeft,
                    size = restGlintSize,
                    cornerRadius = restGlintCorner,
                    style = rimStroke,
                )
            }
        }

    /** [flow] is the signed stretch: the tail grows out of the side it leaves behind. */
    fun droplet(scope: DrawScope, open: Float, flow: Float) =
        with(scope) {
            val pull = abs(flow)
            val taper = TAIL_TAPER * flow
            if (taper != shaped) {
                shaped = taper
                outline.droplet(w, h, corner, taper, inset = 0f)
                rimLine.droplet(w, h, corner, taper, inset = rimStroke.width * 0.5f)
                dispersionLine.droplet(w, h, corner, taper, inset = dispersionStroke.width * 0.5f)
                if (restGlintLine != null && restGlintSize.width > 0f && restGlintSize.height > 0f) {
                    restGlintLine.droplet(w, h, corner, taper, inset = restGlintInset)
                }
            }
            val tail = min(TAIL_REACH, with(px) { TAIL_MAX.toPx() } / w) * pull
            val lead = Offset(if (flow >= 0f) w else 0f, h * 0.5f)
            val restAlpha = 1f - open
            scale(1f + tail, 1f - FLATTEN * pull, lead) {
                clipPath(outline, ClipOp.Difference) { drawAnalyticalShadow(shadow, open) }
                drawPath(outline, lerp(rest, clear, open))
                if (restAlpha > 0.002f) {
                    if (restRimSize.width > 0f && restRimSize.height > 0f) {
                        drawPath(rimLine, restRim, alpha = restAlpha, style = rimStroke)
                    }
                    if (
                        restGlint != null &&
                            restGlintLine != null &&
                            restGlintSize.width > 0f &&
                            restGlintSize.height > 0f
                    ) {
                        drawPath(restGlintLine, restGlint, alpha = restAlpha, style = rimStroke)
                    }
                }
                drawPath(outline, pool, alpha = open)
                // The highlight lags behind like the liquid it lies on.
                withTransform({
                    translate(w * (0.5f - 0.17f * flow), h * 0.24f)
                    scale(1f, h * 0.17f / glintRadius, Offset.Zero)
                }) {
                    drawCircle(glint, glintRadius, Offset.Zero, alpha = open)
                }
                drawPath(dispersionLine, dispersion, alpha = open, style = dispersionStroke)
                drawPath(rimLine, rim, alpha = open, style = rimStroke)
                if (edge.alpha > 0f) drawPath(outline, edge, alpha = open, style = edgeStroke)
            }
        }
}

/** The resting selection: a clear lift on dark glass (~22% white), a grounded shade on light glass (~18% ink). */
internal fun selectionRestFill(light: Boolean): Color = if (light) Color(0x2E1A1D21) else Color(0x38FFFFFF)

/**
 * Restrained 1dp directional resting rim along the 135° specular diagonal: cool slate shading by day (paired with
 * [selectionRestGlintBrush]), and soft directional white by night.
 */
internal fun selectionRestRimBrush(light: Boolean, end: Offset): Brush =
    if (light) {
        Brush.linearGradient(
            0f to LiquidGlassTokens.LightShade.copy(alpha = 0.16f),
            0.50f to LiquidGlassTokens.LightShade.copy(alpha = 0.22f),
            1f to LiquidGlassTokens.LightShade.copy(alpha = 0.34f),
            start = Offset.Zero,
            end = end,
        )
    } else {
        Brush.linearGradient(
            0f to Color.White.copy(alpha = 0.36f),
            0.26f to Color.White.copy(alpha = 0.16f),
            0.54f to Color.White.copy(alpha = 0.10f),
            0.78f to Color.White.copy(alpha = 0.16f),
            1f to Color.White.copy(alpha = 0.34f),
            start = Offset.Zero,
            end = end,
        )
    }

/** Subtle inner 135° white specular glint inside the daylight resting slate rim. */
internal fun selectionRestGlintBrush(end: Offset): Brush =
    Brush.linearGradient(
        0f to Color.White.copy(alpha = 0.62f),
        0.28f to Color.White.copy(alpha = 0.24f),
        0.52f to Color.White.copy(alpha = 0f),
        0.80f to Color.White.copy(alpha = 0f),
        1f to Color.White.copy(alpha = 0.18f),
        start = Offset.Zero,
        end = end,
    )

/** The body of the lifted droplet. Over a sheet ([sheet]) it needs more of its own, as nothing shines through. */
internal fun selectionLiftedFill(light: Boolean, sheet: Boolean): Color =
    when {
        light -> if (sheet) Color(0xC7FFFFFF) else Color(0x9EFFFFFF)
        sheet -> Color(0x3DFFFFFF)
        else -> Color(0x1FFFFFFF)
    }

/**
 * A rounded box whose tail is narrower: by |[taper]| of the height above and below, on the left for a positive taper
 * (travelling right) and on the right for a negative one. Four corner circles joined by their outer tangents, so the
 * outline stays smooth at any taper and is the plain rounded box at zero.
 */
internal fun Path.droplet(w: Float, h: Float, corner: Float, taper: Float, inset: Float) {
    rewind()
    val left = (if (taper > 0f) taper else 0f) * h + inset
    val right = (if (taper < 0f) -taper else 0f) * h + inset
    val rl = min(corner - inset, h * 0.5f - left).coerceAtLeast(0f)
    val rr = min(corner - inset, h * 0.5f - right).coerceAtLeast(0f)
    val lx = inset + rl
    val rx = w - inset - rr
    val ly = left + rl
    val ry = right + rr
    val dx = rx - lx
    val dy = ry - ly
    val gap = hypot(dx, dy)
    if (gap <= abs(rl - rr) || gap < 0.01f) {
        addRoundRect(
            RoundRect(inset, inset, w - inset, h - inset, CornerRadius((corner - inset).coerceAtLeast(0f))),
        )
        return
    }
    // The upper tangent touches both circles where their common normal points: n · (right - left) = rl - rr.
    val normal = atan2(dy, dx) - acos(((rl - rr) / gap).coerceIn(-1f, 1f))
    val nx = cos(normal)
    val ny = sin(normal)
    val up = Math.toDegrees(normal.toDouble()).toFloat()
    moveTo(lx + rl * nx, ly + rl * ny)
    lineTo(rx + rr * nx, ry + rr * ny)
    arcTo(circle(rx, ry, rr), up, -up, false)
    arcTo(circle(rx, h - ry, rr), 0f, -up, false)
    lineTo(lx + rl * nx, h - (ly + rl * ny))
    arcTo(circle(lx, h - ly, rl), -up, 180f + up, false)
    arcTo(circle(lx, ly, rl), 180f, 180f + up, false)
    close()
}

private fun circle(x: Float, y: Float, r: Float) = Rect(x - r, y - r, x + r, y + r)
