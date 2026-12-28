package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.GlobalPositionAwareModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.ObserverModifierNode
import androidx.compose.ui.node.invalidateDraw
import androidx.compose.ui.node.observeReads
import androidx.compose.ui.node.requireLayoutCoordinates
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.rendering.glass.GlassTuning
import app.omniroute.santiago.ui.LocalGlassAppearance
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.rememberReducedMotion
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Liquid Glass tokens from `SPEC.md`, `tokens.json` and `tokens.css`. The named colours are for white ink on dark
 * glass; [specFor] has the frosted look of a surface for both dark glass and light glass with dark ink.
 */
internal object LiquidGlassTokens {
    val TintBase = Color(0xFF30333A)
    const val BarTintAlpha = 0.24f
    const val SheetTintAlpha = 0.34f

    val BarSolid = Color(0xFF17181B)
    val CardSolid = Color(0xFF202226)
    val PillSolid = Color(0xFF17181B)

    val TextPrimary = Color(0xFFFFFFFF)
    // 78% white. 0xC8, not 0xC7: keeps 4.75:1 on the worst red pixel the map's glass renders (#B10404).
    val TextSecondary = Color(0xC8FFFFFF)
    val TextDisabled = Color(0x66FFFFFF) // 40% white

    val Hover = Color(0x14FFFFFF) // 8% white
    val Selected = Color(0x29FFFFFF) // 16% white
    val Pressed = Color(0x40FFFFFF) // 25% white
    val Attention = Color(0x21FF7B86) // #FF7B86 @ 13%
    val Separator = Color(0x29FFFFFF) // 16% white

    val Field = Color(0x29000000) // 16% black
    val FieldFocus = Color(0x38000000) // 22% black
    val FieldLine = Color(0x1FFFFFFF) // 12% white
    val Track = Color(0x24FFFFFF) // 14% white
    val TrackShade = Color(0x33000000) // 20% black
    val EdgeHairline = Color(0x38000000) // 22% black

    val DispersionCool = Color(0xFF84E0FF)
    val DispersionWarm = Color(0xFFFFB28A)

    val Good = Color(0xFF6CCB5F)
    val Warn = Color(0xFFF0B835)
    val Critical = Color(0xFFFF7B86)
    val Accent = Color(0xFF60CDFF)
    // Lightened from #60CDFF so small text clears WCAG 4.5:1 even on worst-case #555555 glass.
    val AccentText = Color(0xFF82D8FF)

    val ContentInset = 11.dp
    const val FallbackStrength = 0.5f

    /** 135° 5-stop specular rim stops & alphas verbatim from `tokens.css` / `liquid_controls.rs`. */
    val RimStops = floatArrayOf(0f, 0.26f, 0.54f, 0.78f, 1f)
    val RimAlphas = floatArrayOf(0.92f, 0.19f, 0.06f, 0.23f, 0.58f)

    const val ShadowLayerCount = 6

    /**
     * The frosted look of [kind] where the map draws no glass. It stands in for the glass the map draws in [style], so
     * tint, light and shadow come from that very material, and the body is close to what it shows over a map of its
     * theme. [opaqueBackdrop] is the denser one for chrome over opaque UI (a sheet, Settings), where sharp text scrolls
     * underneath.
     */
    fun specFor(
        kind: GlassKind,
        opaqueBackdrop: Boolean = false,
        style: GlassStyle = GlassStyle.LIVE,
    ): LiquidGlassSurfaceSpec {
        val glass = GlassMaterial.of(kind, style)
        val light = style.light
        val frost = (style.tuning ?: GlassTuning()).frost
        val depth = slider((style.tuning ?: GlassTuning()).depth, 0.45f, 1f, 1.5f)
        val shade = if (light) LightShade else Color.Black
        return LiquidGlassSurfaceSpec(
            light = light,
            baseColor = if (light) lerp(LightClear, LightMilk, frost) else lerp(DarkClear, DarkMilk, frost),
            fallbackAlpha =
                when {
                    opaqueBackdrop -> slider(frost, 0.972f, 0.98f, 0.99f)
                    light -> slider(frost, 0.87f, 0.90f, 0.97f)
                    else -> slider(frost, 0.78f, 0.88f, 0.96f)
                },
            tintColor = Color(0xFF000000.toInt() or glass.tint),
            // The colour gathers towards the bottom by day and towards the light at night.
            tintTopAlpha = (glass.tintAlpha * if (light) 0.8f else 1.25f).coerceAtMost(1f),
            tintBottomAlpha = (glass.tintAlpha * if (light) 1.2f else 0.8f).coerceAtMost(1f),
            sheenAlpha = (if (light) 0.40f else 0.055f) * depth,
            sheenHeight = glass.sheenHeight.dp,
            shadeColor = shade,
            glass = glass,
            pressColor = if (light) LightShade.copy(alpha = 0.07f) else Color.White.copy(alpha = 0.10f),
            // Over opaque UI little but the shadow lifts the surface off a page of nearly its own colour.
            shadowAlpha = max(glass.shadowAlpha, if (!opaqueBackdrop) 0f else (if (light) 0.22f else 0.32f) * depth),
            shadowBlur = glass.shadowBlur.dp,
            shadowOffsetY = glass.shadowOffset.dp,
            contactAlpha = max(glass.contactAlpha, if (!opaqueBackdrop) 0f else (if (light) 0.12f else 0.20f) * depth),
            contactBlur = glass.contactBlur.dp,
            contactOffsetY = glass.contactOffset.dp,
        )
    }

    /** Edge, shade and shadow of a thing on light glass: a cool slate instead of black. */
    val LightShade = Color(0xFF1C2430)
    val LightDispersionCool = Color(0xFF5BC8F5)
    val LightDispersionWarm = Color(0xFFF59E6C)

    private val DarkClear = Color(0xFF17191D)
    private val DarkMilk = Color(0xFF21242B)
    private val LightClear = Color(0xFFDCDFE5)
    private val LightMilk = Color(0xFFE6E8EC)
}

/** [low] at 0, [designed] at 0.5, [high] at 1. */
internal fun slider(value: Float, low: Float, designed: Float, high: Float): Float =
    if (value <= 0.5f) mix(low, designed, value.coerceAtLeast(0f) * 2f)
    else mix(designed, high, (value.coerceAtMost(1f) - 0.5f) * 2f)

/**
 * The frosted look of one surface: body and analytical shadows, with the edge light of the [glass] it stands in for.
 */
@Immutable
internal data class LiquidGlassSurfaceSpec(
    val light: Boolean,
    val baseColor: Color,
    val fallbackAlpha: Float,
    val tintColor: Color,
    val tintTopAlpha: Float,
    val tintBottomAlpha: Float,
    val sheenAlpha: Float,
    val sheenHeight: Dp,
    val shadeColor: Color,
    /** The map's material: the veil draws its edge exactly as the map's glass does ([GlassEdgeLight]). */
    val glass: GlassMaterial,
    val pressColor: Color,
    val shadowAlpha: Float,
    val shadowBlur: Dp,
    val shadowOffsetY: Dp,
    val contactAlpha: Float,
    val contactBlur: Dp,
    val contactOffsetY: Dp,
)

/**
 * Makes a surface of the map's chrome liquid glass. Without [LocalLiquidGlassEnabled] it returns `this`: nothing is
 * registered and nothing is drawn.
 *
 * The map draws the real glass under a registered surface; this draws the matched frosted veil. The veil stands whole
 * wherever there is no glass, clears once the map's glass is on screen, and rises again when the map is about to
 * withdraw it ([GlassRegistration.veiling]). Glass that is gone without notice gets the whole veil in the same frame.
 * All of it runs in the draw phase: going live or frosted recomposes nothing, and a settled surface asks for no frame.
 *
 * - [liveBackdrop] false: no glass from the map, the veil only.
 * - [opaqueBackdrop]: over opaque UI. No glass, and the denser veil.
 * - [cover]: the part of the window (root pixels) that opaque UI covers now, such as a Settings page following a
 *   finger. There the surface shows the denser veil with its own shadow; outside it nothing changes, so the map's side
 *   keeps its live glass. Read while drawing: back it with state and it moves without recomposing. Null: no cover.
 * - [minBody]: how much of the veil (0..1) stays over live glass, for surfaces full of text.
 * - [body]: how much of the veil stays, in place of [minBody]; back it with state, it is read while drawing only. Null:
 *   [minBody].
 * - [focus]: where a finger bends the map's glass, as a point of the surface as drawn: 0..1 from its physical left and
 *   top, so callers mirror for RTL themselves. Null: the middle. Not read while there is no strength.
 * - [pressure]: how strongly (0..1), in place of [press], which then only shades the veil. Null: [press]. Back both
 *   with state: they are read outside composition and layout, only while the surface claims glass, and only when they
 *   change. Neither touches the veil.
 *
 * Callers opting a `Surface` in should set `color = Color.Transparent`, no elevation and `border = null`.
 */
@Composable
internal fun Modifier.liquidGlassSurface(
    kind: GlassKind,
    radius: Dp,
    liveBackdrop: Boolean = true,
    press: Float = 0f,
    opaqueBackdrop: Boolean = false,
    cover: (() -> Rect?)? = null,
    minBody: Float = 0f,
    body: (() -> Float)? = null,
    focus: (() -> Offset)? = null,
    pressure: (() -> Float)? = null,
): Modifier {
    if (!LocalLiquidGlassEnabled.current) return this
    val pressed = unit(press)
    val registration =
        rememberGlassRegistration(
            kind = kind,
            radius = radius,
            active = liveBackdrop && !opaqueBackdrop,
            press = pressed,
            focus = focus,
            pressure = pressure,
        )
    val appearance = LocalGlassAppearance.current
    return this.then(registration.modifier)
        .then(
            GlassVeilElement(
                registration = registration,
                kind = kind,
                radius = radius,
                // The style the map draws its glass in, so both sides of a fade agree.
                style =
                    GlassStyle.adjusted(LocalGlassLight.current, appearance.frost, appearance.tint, appearance.depth),
                opaque = opaqueBackdrop,
                press = pressed,
                cover = cover,
                minBody = unit(minBody),
                body = body,
                reduced = rememberReducedMotion(),
            ),
        )
}

internal fun unit(value: Float) = if (value.isNaN()) 0f else value.coerceIn(0f, 1f)

private data class GlassVeilElement(
    val registration: GlassRegistration,
    val kind: GlassKind,
    val radius: Dp,
    val style: GlassStyle,
    val opaque: Boolean,
    val press: Float,
    val cover: (() -> Rect?)?,
    val minBody: Float,
    val body: (() -> Float)?,
    val reduced: Boolean,
) : ModifierNodeElement<GlassVeilNode>() {
    override fun create() = GlassVeilNode(this)

    override fun update(node: GlassVeilNode) = node.update(this)

    override fun InspectorInfo.inspectableProperties() {
        name = "liquidGlassSurface"
        properties["kind"] = kind
        properties["radius"] = radius
        properties["opaqueBackdrop"] = opaque
        properties["minBody"] = minBody
    }
}

private class GlassVeilNode(private var surface: GlassVeilElement) :
    Modifier.Node(), DrawModifierNode, ObserverModifierNode, GlobalPositionAwareModifierNode {

    /** How much of the veil stands over the map's glass. Only counts while there is glass ([draw]). */
    private val veil = GlassFade(1f)
    /** How far the veil is the denser one for opaque UI. */
    private val thickness = GlassFade(0f)
    private var painter: GlassVeilPainter? = null
    private var spec: LiquidGlassSurfaceSpec? = null
    private var dense: LiquidGlassSurfaceSpec? = null
    private var position = Offset.Unspecified

    /** A press or a move under live glass changes nothing here, so [update] and [onGloballyPositioned] decide. */
    override val shouldAutoInvalidate
        get() = false

    override fun onAttach() {
        veil.snap(1f)
        thickness.snap(if (surface.opaque) 1f else 0f)
        follow()
    }

    override fun onDetach() {
        // The node's scope ends here, and with it any fade: the next attach starts from the whole veil.
        veil.snap(1f)
        painter = null
        spec = null
        dense = null
        position = Offset.Unspecified
    }

    fun update(next: GlassVeilElement) {
        val old = surface
        surface = next
        if (next.kind != old.kind || next.style != old.style) {
            spec = null
            dense = null
            painter = null
        } else if (next.radius != old.radius) {
            painter = null
        }
        if (next.opaque != old.opaque || next.reduced != old.reduced) {
            // Denser at once: a cover that has reached the far side hands over without a step, and no text shows
            // through meanwhile. Back to the map's look gently.
            if (next.opaque || next.reduced) thickness.snap(if (next.opaque) 1f else 0f)
            else thickness.ease(0f, VEIL_CLEAR_MS, coroutineScope)
        }
        if (next.registration !== old.registration || next.reduced != old.reduced) follow()
        val minBody = next.body?.let { unit(it()) } ?: next.minBody
        val bare = next.registration.live && veil.value <= VEIL_GONE && minBody <= 0f && next.cover == null
        if (next.copy(press = old.press) != old || !bare) invalidateDraw()
    }

    override fun onObservedReadsChanged() = follow()

    /** Follows the map's glass without composing: whole veil without glass, none over it, rising before it leaves. */
    private fun follow() {
        var glass = false
        var leaving = false
        observeReads {
            glass = surface.registration.live
            leaving = surface.registration.veiling
        }
        when {
            !glass -> veil.snap(1f)
            surface.reduced -> veil.snap(if (leaving) 1f else 0f)
            leaving -> veil.ease(1f, VEIL_RISE_MS, coroutineScope)
            else -> veil.ease(0f, VEIL_CLEAR_MS, coroutineScope)
        }
    }

    /** A cover is fixed in the window: when the surface moves under it, its covered part changes. */
    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (surface.cover == null || !coordinates.isAttached) return
        val now = coordinates.positionInRoot()
        if (now == position) return
        position = now
        invalidateDraw()
    }

    private fun spec(): LiquidGlassSurfaceSpec =
        spec ?: LiquidGlassTokens.specFor(surface.kind, opaqueBackdrop = false, surface.style).also { spec = it }

    private fun dense(): LiquidGlassSurfaceSpec =
        dense ?: LiquidGlassTokens.specFor(surface.kind, opaqueBackdrop = true, surface.style).also { dense = it }

    override fun ContentDrawScope.draw() {
        // Read here, not only in follow(): the frame that loses its glass must already have the whole veil.
        val glass = surface.registration.live
        val minBody = if (glass) surface.body?.let { unit(it()) } ?: surface.minBody else 0f
        val level = if (glass) mix(minBody, 1f, veil.value) else 1f
        val showOpen = !glass || level > VEIL_GONE
        val cover = if (surface.opaque) null else coveredPart()
        val cached = painter?.takeIf { it.size == size && it.density == density }
        val reach = if (cover != null) cached?.reach ?: veilReach(size, density, spec()) else null
        val part =
            if (cover != null && reach != null) {
                cover.intersect(reach).takeIf { it.width > 0f && it.height > 0f }
            } else null
        if (size.width > 0f && size.height > 0f && (showOpen || part != null)) {
            val paint =
                cached
                    ?: GlassVeilPainter(
                            size = size,
                            density = density,
                            radius = surface.radius,
                            spec = spec(),
                            dense = dense(),
                        )
                        .also { painter = it }
            val open = { paint.draw(this, level, thickness.value, shadow = !glass, surface.press) }
            val covered = { paint.draw(this, level = 1f, thickness = 1f, shadow = true, surface.press) }
            when (part) {
                null -> open()
                paint.reach -> covered()
                else -> {
                    // Snap the split to whole surface pixels so both sides partition pixels without an AA seam.
                    val l =
                        if (part.left <= paint.reach.left) floor(paint.reach.left) else part.left.roundToInt().toFloat()
                    val t = if (part.top <= paint.reach.top) floor(paint.reach.top) else part.top.roundToInt().toFloat()
                    val r =
                        if (part.right >= paint.reach.right) ceil(paint.reach.right)
                        else part.right.roundToInt().toFloat()
                    val b =
                        if (part.bottom >= paint.reach.bottom) ceil(paint.reach.bottom)
                        else part.bottom.roundToInt().toFloat()
                    if (r > l && b > t) {
                        if (showOpen) {
                            clipRect(l, t, r, b, ClipOp.Difference) { open() }
                        }
                        clipRect(l, t, r, b) { covered() }
                    } else if (showOpen) {
                        open()
                    }
                }
            }
        }
        drawContent()
    }

    /** The cover in this surface's own pixels, transforms included; null when there is none now. */
    private fun coveredPart(): Rect? {
        val inRoot = surface.cover?.invoke() ?: return null
        val here = requireLayoutCoordinates()
        if (!here.isAttached) return null
        val root = here.findRootCoordinates()
        // An edge "at infinity" is as good as one far outside the window, and survives the transform.
        val farX = root.size.width + FAR
        val farY = root.size.height + FAR
        val from =
            here.localPositionOf(
                root,
                Offset(inRoot.left.coerceIn(-FAR, farX), inRoot.top.coerceIn(-FAR, farY)),
            )
        val to =
            here.localPositionOf(
                root,
                Offset(inRoot.right.coerceIn(-FAR, farX), inRoot.bottom.coerceIn(-FAR, farY)),
            )
        val part = Rect(min(from.x, to.x), min(from.y, to.y), max(from.x, to.x), max(from.y, to.y))
        // (false for NaN, too)
        val real = inRoot.right > inRoot.left && inRoot.bottom > inRoot.top && part.width > 0f && part.height > 0f
        return if (real) part else null
    }
}

private const val FAR = 10_000f
