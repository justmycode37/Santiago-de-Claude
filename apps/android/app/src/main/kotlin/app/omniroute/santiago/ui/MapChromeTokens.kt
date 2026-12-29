package app.omniroute.santiago.ui

import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.glass.AnalyticalSpring
import app.omniroute.santiago.ui.glass.GlassDayColors
import app.omniroute.santiago.ui.glass.GlassSprings
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import java.util.WeakHashMap
import kotlin.math.abs
import kotlin.math.roundToInt

/** Exact web CSS motion curves from index.html (:root). */
internal val ChromeSpringEasing = CubicBezierEasing(0.32f, 0.72f, 0f, 1f)
internal val ChromeBounceEasing = CubicBezierEasing(0.34f, 1.45f, 0.64f, 1f)

/** Exact web CSS chrome color tokens from index.html (:root and :root[data-theme="dark"]). */
@Immutable
internal data class ChromePalette(
    val dark: Boolean,
    val barBg: Color,
    val barText: Color,
    val barSecondary: Color,
    val icon: Color,
    val pressed: Color,
    val clearBg: Color,
    val rowBg: Color,
    val hair: Color,
    val navy: Color,
    val accentInk: Color,
    val you: Color,
    val rose: Color,
    val sun: Color,
    val sunInk: Color,
    val tang: Color,
    val alert: Color,
    val glass: Color,
    val spOff: Color,
    val northRed: Color,
    val pinToFill: Color,
    val pinToDot: Color,
    val pinFromFill: Color,
    val pinFromStroke: Color,
    val pinFromDot: Color,
)

private val LightChromePalette =
    ChromePalette(
        dark = false,
        barBg = Color(0xFFFFFFFF),
        barText = Color(0xFF1C1C1E),
        barSecondary = Color(0xFF6C6C70),
        icon = Color(0xFF000000),
        pressed = Color(0xFFF2F2F7),
        clearBg = Color(0xFFC7C7CC),
        rowBg = Color(0xFFF2F2F7),
        hair = Color(0x1F3C3C43),
        navy = Color(0xFF344D77),
        accentInk = Color(0xFF344D77),
        you = Color(0xFF0A84FF),
        rose = Color(0xFFC55A82),
        sun = Color(0xFFFFD34B),
        sunInk = Color(0xFF344D77),
        tang = Color(0xFFFF7241),
        alert = Color(0xFFA8456B),
        glass = Color(0xD1F6F6F8),
        spOff = Color(0x2E1C1C1E),
        northRed = Color(0xFFE5484D),
        pinToFill = Color(0xFF14161A),
        pinToDot = Color(0xFFFFD34B),
        pinFromFill = Color(0xFFFFFFFF),
        pinFromStroke = Color(0xFF14161A),
        pinFromDot = Color(0xFF14161A),
    )

private val DarkChromePalette =
    ChromePalette(
        dark = true,
        barBg = Color(0xFF2C2C2E),
        barText = Color(0xFFFFFFFF),
        barSecondary = Color(0xFFAEAEB2),
        icon = Color(0xFFFFFFFF),
        pressed = Color(0xFF3A3A3C),
        clearBg = Color(0xFF636366),
        rowBg = Color(0xFF3A3A3C),
        hair = Color(0x1AFFFFFF),
        navy = Color(0xFF4A6AA3),
        accentInk = Color(0xFF9DB4DD),
        you = Color(0xFF0A84FF),
        rose = Color(0xFFC55A82),
        sun = Color(0xFFFFD34B),
        sunInk = Color(0xFF344D77),
        tang = Color(0xFFFF7241),
        alert = Color(0xFFE28CAD),
        glass = Color(0xC71C1C1E),
        spOff = Color(0x2EFFFFFF),
        northRed = Color(0xFFE5484D),
        pinToFill = Color(0xFFF2F3F5),
        pinToDot = Color(0xFF14161A),
        pinFromFill = Color(0xFF14161A),
        pinFromStroke = Color(0xFFF2F3F5),
        pinFromDot = Color(0xFFF2F3F5),
    )

/**
 * Dedicated text tokens for opt-in dark Liquid Glass surfaces, lifted so colored inks stay above WCAG 4.5:1 with margin
 * across all slider extremes, fallback veils, and [CONTACT_LIGHT_NIGHT] while remaining distinct from white primary
 * ink, secondary text, and each other.
 */
internal object GlassNightColors {
    val AccentText = Color(0xFFA1E5FF)
    val AlertText = Color(0xFFFFCCD0)
    val WarnText = Color(0xFFFFD699)
    val GoodText = Color(0xFF96EA8C)
    val LiveText = Color(0xFF90EABC)
}

private val LiquidDarkChromePalette =
    ChromePalette(
        dark = true,
        barBg = LiquidGlassTokens.BarSolid,
        barText = LiquidGlassTokens.TextPrimary,
        barSecondary = LiquidGlassTokens.TextSecondary,
        icon = LiquidGlassTokens.TextPrimary,
        pressed = LiquidGlassTokens.Pressed,
        clearBg = Color(0x8CFFFFFF),
        rowBg = LiquidGlassTokens.Selected,
        hair = LiquidGlassTokens.Separator,
        navy = Color(0xFF4A6AA3),
        accentInk = GlassNightColors.AccentText,
        you = Color(0xFF4DA6FF),
        rose = Color(0xFFC55A82),
        sun = Color(0xFFFFD34B),
        sunInk = Color(0xFF344D77),
        tang = Color(0xFFFF7241),
        alert = GlassNightColors.AlertText,
        glass = LiquidGlassTokens.TintBase.copy(alpha = LiquidGlassTokens.SheetTintAlpha),
        spOff = LiquidGlassTokens.Track,
        northRed = Color(0xFFFF696E),
        pinToFill = Color(0xFFF2F3F5),
        pinToDot = Color(0xFF14161A),
        pinFromFill = Color(0xFF14161A),
        pinFromStroke = Color(0xFFF2F3F5),
        pinFromDot = Color(0xFFF2F3F5),
    )

private val LiquidLightChromePalette =
    ChromePalette(
        dark = false,
        barBg = GlassDayColors.Surface,
        barText = GlassDayColors.Ink,
        barSecondary = GlassDayColors.InkSecondary,
        icon = GlassDayColors.Ink,
        pressed = GlassDayColors.Pressed,
        clearBg = GlassDayColors.ControlMuted,
        rowBg = GlassDayColors.Ink.copy(alpha = 0x1C / 255f),
        hair = GlassDayColors.Hairline,
        navy = GlassDayColors.Navy,
        accentInk = GlassDayColors.AccentInk,
        you = GlassDayColors.You,
        rose = Color(0xFFC55A82),
        sun = Color(0xFFFFD34B),
        sunInk = Color(0xFF344D77),
        tang = Color(0xFFFF7241),
        alert = GlassDayColors.Alert,
        glass = Color(0x5CF8FAFC),
        spOff = GlassDayColors.Ink.copy(alpha = 0x8C / 255f),
        northRed = Color(0xFFC4272F),
        pinToFill = GlassDayColors.Ink,
        pinToDot = Color(0xFFFFD34B),
        pinFromFill = Color(0xFFFFFFFF),
        pinFromStroke = GlassDayColors.Ink,
        pinFromDot = GlassDayColors.Ink,
    )

/**
 * High-contrast palette for opt-in Liquid Glass surfaces. Defaults to dark glass (`light = false`) for white ink;
 * `light = true` supplies crisp navy ink (`#1A1D21`), legible accents, light-surface pin assets, and accessible
 * controls for luminous light glass over dark, busy, or bright maps.
 */
internal fun liquidGlassChromePalette(light: Boolean = false): ChromePalette =
    if (light) LiquidLightChromePalette else LiquidDarkChromePalette

@Immutable
internal data class MapBarSurfaceStyle(
    val containerColor: Color,
    val cursorColor: Color,
    val borderColor: Color,
    val borderWidth: Dp,
    val shadowElevation: Dp,
)

/**
 * Floating bottom-bar surface tokens. When floating over an extended mobile bottom sheet (`overSheet == true`), lift
 * the pill with a distinct contrasting surface, crisp 1dp edge, and stronger shadow so it never blends into the sheet
 * filler in either light or dark theme.
 */
internal fun mapBarSurfaceStyle(palette: ChromePalette, overSheet: Boolean): MapBarSurfaceStyle =
    when {
        !overSheet ->
            MapBarSurfaceStyle(
                containerColor = palette.barBg,
                cursorColor = palette.rowBg,
                borderColor = palette.hair,
                borderWidth = 0.5.dp,
                shadowElevation = 6.dp,
            )
        palette.dark ->
            MapBarSurfaceStyle(
                containerColor = Color(0xFF303238),
                cursorColor = Color(0xFF454852),
                borderColor = Color(0x33FFFFFF),
                borderWidth = 1.dp,
                shadowElevation = 12.dp,
            )
        else ->
            MapBarSurfaceStyle(
                containerColor = Color(0xFFF3F4F8),
                cursorColor = Color(0xFFE2E5EC),
                borderColor = Color(0x2E1C1C1E),
                borderWidth = 1.dp,
                shadowElevation = 10.dp,
            )
    }

@Composable
internal fun chromePalette(): ChromePalette {
    val isDark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    return if (isDark) DarkChromePalette else LightChromePalette
}

/** Shared process-wide observer so every control in the window shares one ContentObserver + Binder read. */
private class SharedReducedMotion(private val appContext: Context) {
    var reduced by mutableStateOf(readScale())
        private set

    private var refs = 0
    private var observer: ContentObserver? = null

    private fun readScale(): Boolean = runCatching {
        Settings.Global.getFloat(
            appContext.contentResolver,
            Settings.Global.ANIMATOR_DURATION_SCALE,
            1f,
        ) == 0f
    }
        .getOrDefault(false)

    fun retain() {
        if (refs++ > 0) return
        reduced = readScale()
        val uri =
            runCatching {
                Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE)
            }
                .getOrNull() ?: return
        val obs =
            object : ContentObserver(Handler(Looper.getMainLooper())) {
                override fun onChange(selfChange: Boolean) {
                    reduced = readScale()
                }
            }
        val registered = runCatching {
            appContext.contentResolver.registerContentObserver(uri, false, obs)
            true
        }
            .getOrDefault(false)
        if (registered) observer = obs
    }

    fun release(): Boolean {
        if (--refs > 0) return false
        refs = 0
        observer?.let { obs ->
            runCatching { appContext.contentResolver.unregisterContentObserver(obs) }
        }
        observer = null
        return true
    }
}

private val sharedReducedMotion = WeakHashMap<Context, SharedReducedMotion>()

/** Matches Android's "Remove animations" (web prefers-reduced-motion: reduce) or the app's own wish for less. */
@Composable internal fun rememberReducedMotion(): Boolean = isReducedMotion || rememberSystemReducedMotion()

/**
 * Android's "Remove animations" alone. It can be switched while the app runs: `ANIMATOR_DURATION_SCALE` is observed
 * live, with one shared observer per app context.
 */
@Composable
internal fun rememberSystemReducedMotion(): Boolean {
    if (LocalInspectionMode.current) return false
    val rawContext = LocalContext.current
    val appContext = remember(rawContext) { rawContext.applicationContext ?: rawContext }
    val holder =
        remember(appContext) {
            sharedReducedMotion.getOrPut(appContext) { SharedReducedMotion(appContext) }
        }
    DisposableEffect(appContext, holder) {
        holder.retain()
        onDispose {
            if (holder.release() && sharedReducedMotion[appContext] === holder) {
                sharedReducedMotion.remove(appContext)
            }
        }
    }
    return holder.reduced
}

/** Overlay button name from apps/web/src/app/overlays.ts syncButton(). */
internal fun chromeOverlayLabel(eventsEnabled: Boolean, placesEnabled: Boolean): String? =
    when {
        eventsEnabled && placesEnabled -> "Events and places"
        eventsEnabled -> "Events"
        placesEnabled -> "Places"
        else -> null
    }

/** Shared 44dp circular floating action button matching web `.fab` and `.fab.active`. */
@Composable
internal fun ChromeFab(
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    enabled: Boolean = true,
    toggleSelected: Boolean? = null,
    contentColorOverride: Color? = null,
    content: @Composable BoxScope.() -> Unit,
) {
    val palette = chromePalette()
    val interaction = remember { MutableInteractionSource() }
    val isPressed by interaction.collectIsPressedAsState()
    val activePressed = remember(palette.navy) { lerp(palette.navy, Color.Black, 0.18f) }
    val targetBg =
        when {
            active && isPressed -> activePressed
            active -> palette.navy
            isPressed -> palette.pressed
            else -> palette.barBg
        }
    val targetFg = contentColorOverride ?: if (active) Color.White else palette.icon
    val bg by animateColorAsState(targetBg, tween(if (isPressed) 60 else 300), label = "fabBg")
    val fg by animateColorAsState(targetFg, tween(300), label = "fabFg")

    Surface(
        modifier =
            modifier
                .size(44.dp)
                .clickable(
                    enabled = enabled,
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics {
                    contentDescription = description
                    if (toggleSelected != null) selected = toggleSelected
                },
        shape = CircleShape,
        color = bg,
        shadowElevation = 6.dp,
    ) {
        Box(
            modifier = Modifier.size(44.dp),
            contentAlignment = Alignment.Center,
        ) {
            CompositionLocalProvider(LocalContentColor provides fg) {
                content()
            }
        }
    }
}

/** Compact iOS-style switch matching `.topic-row .switch` (51x31 scaled by 0.8 => 41x25dp). */
@Composable
internal fun ChromeSwitch(
    checked: Boolean,
    palette: ChromePalette,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier,
    liquidGlass: Boolean = false,
) {
    if (liquidGlass) {
        LiquidGlassSwitch(
            checked = checked,
            palette = palette,
            reducedMotion = reducedMotion,
            lightGlass = LocalGlassLight.current,
            modifier = modifier,
        )
        return
    }
    val trackColorState =
        animateColorAsState(
            targetValue = if (checked) palette.navy else palette.spOff,
            animationSpec = tween(if (reducedMotion) 0 else 250),
            label = "switchTrack",
        )
    val thumbOffsetState =
        animateDpAsState(
            targetValue = if (checked) 16.dp else 0.dp,
            animationSpec = tween(if (reducedMotion) 0 else 300, easing = ChromeSpringEasing),
            label = "switchThumb",
        )
    Box(
        modifier =
            modifier.size(width = 41.dp, height = 25.dp).clip(RoundedCornerShape(13.dp)).drawBehind {
                drawRect(trackColorState.value)
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            modifier =
                Modifier.offset { IntOffset((1.7.dp + thumbOffsetState.value).roundToPx(), 0) }
                    .size(21.6.dp)
                    .shadow(2.dp, CircleShape)
                    .clip(CircleShape)
                    .background(Color.White),
        )
    }
}

@Immutable
internal data class LiquidGlassSwitchColors(
    val offTrack: Color,
    val offShade: Color,
    val onTrack: Color,
    val offHairline: Color,
    val onHairline: Color,
    val thumb: Color,
    val thumbShadow: Color,
    val thumbBorder: Color,
    /** Edge of the thumb while off; it fades into [thumbBorder] as the thumb travels. */
    val offThumbBorder: Color,
    val dispersionCool: Color,
    val dispersionWarm: Color,
)

/**
 * Accessible switch tokens for opt-in Liquid Glass in dark (`light = false`) and luminous light (`light = true`) tones.
 */
internal fun liquidGlassSwitchColors(
    palette: ChromePalette,
    light: Boolean = false,
): LiquidGlassSwitchColors =
    if (light) {
        // Off is a pale neutral: a dark fill read as a second active state beside navy. The outline
        // carries the 3:1 boundary on every light glass surface, the thumb's edge marks the thumb.
        LiquidGlassSwitchColors(
            offTrack = Color(0xFFE2E5EA),
            offShade = Color.Transparent,
            onTrack = palette.navy,
            offHairline = Color(0xFF656A73),
            onHairline = GlassDayColors.Ink.copy(alpha = 0x38 / 255f),
            thumb = Color.White,
            thumbShadow = GlassDayColors.Ink.copy(alpha = 0x33 / 255f),
            thumbBorder = GlassDayColors.Ink.copy(alpha = 0x33 / 255f),
            offThumbBorder = Color(0xFF767B84),
            dispersionCool = Color(0xFF42A8E0),
            dispersionWarm = Color(0xFFE0824E),
        )
    } else {
        LiquidGlassSwitchColors(
            offTrack = LiquidGlassTokens.Track,
            offShade = LiquidGlassTokens.TrackShade,
            onTrack = palette.navy,
            offHairline = Color(0x80FFFFFF),
            onHairline = Color(0x40FFFFFF),
            thumb = Color.White,
            thumbShadow = Color(0x3D000000),
            thumbBorder = Color.Transparent,
            offThumbBorder = Color.Transparent,
            dispersionCool = LiquidGlassTokens.DispersionCool,
            dispersionWarm = LiquidGlassTokens.DispersionWarm,
        )
    }

@Composable
private fun LiquidGlassSwitch(
    checked: Boolean,
    palette: ChromePalette,
    reducedMotion: Boolean,
    lightGlass: Boolean,
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val progress = remember {
        AnalyticalSpring(if (checked) 1f else 0f, GlassSprings.PopupRowLensBounds)
    }
    LaunchedEffect(checked, reducedMotion) {
        progress.retarget(
            newTarget = if (checked) 1f else 0f,
            reducedMotion = reducedMotion,
            scope = scope,
        )
    }
    val colors =
        remember(palette.navy, lightGlass) {
            liquidGlassSwitchColors(palette = palette, light = lightGlass)
        }
    Box(
        modifier =
            modifier.size(width = 41.dp, height = 25.dp).drawWithCache {
                val r = CornerRadius(size.height * 0.5f, size.height * 0.5f)
                val strokePx = 1.dp.toPx()
                val inset = strokePx * 0.5f
                val borderTopLeft = Offset(inset, inset)
                val borderSize = Size(size.width - strokePx, size.height - strokePx)
                val borderCorner = CornerRadius((size.height * 0.5f - inset).coerceAtLeast(0f))
                val borderStroke = Stroke(width = strokePx)
                onDrawBehind {
                    val t = progress.value.coerceIn(0f, 1f)
                    drawRoundRect(color = lerp(colors.offTrack, colors.onTrack, t), cornerRadius = r)
                    if (t < 0.99f && colors.offShade.alpha > 0f) {
                        drawRoundRect(
                            color = colors.offShade.copy(alpha = colors.offShade.alpha * (1f - t)),
                            cornerRadius = r,
                        )
                    }
                    drawRoundRect(
                        color = lerp(colors.offHairline, colors.onHairline, t),
                        topLeft = borderTopLeft,
                        size = borderSize,
                        cornerRadius = borderCorner,
                        style = borderStroke,
                    )
                }
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            modifier =
                Modifier.offset { IntOffset((1.7.dp.toPx() + 16.dp.toPx() * progress.value).roundToInt(), 0) }
                    .size(21.6.dp)
                    .graphicsLayer {
                        val travel = if (reducedMotion) 0f else (abs(progress.velocity) / 10f).coerceIn(0f, 1f)
                        scaleX = 1f + 0.16f * travel
                        scaleY = 1f + 0.10f * travel
                    }
                    .drawWithCache {
                        val offInset = if (lightGlass) 1.2.dp.toPx() else 0f
                        val shadowCenter = Offset(size.width * 0.5f, size.height * 0.5f + 1.dp.toPx())
                        val dispPx = 1.1.dp.toPx()
                        val dispStroke = Stroke(width = dispPx)
                        val dispBrush =
                            Brush.linearGradient(
                                0f to colors.dispersionCool.copy(alpha = 0.28f),
                                0.5f to Color.Transparent,
                                1f to colors.dispersionWarm.copy(alpha = 0.28f),
                                start = Offset.Zero,
                                end = Offset(size.width, size.height),
                            )
                        val offBorderStroke = Stroke(width = 1.dp.toPx())
                        val onBorderStroke = Stroke(width = 0.75.dp.toPx())
                        onDrawBehind {
                            val travel = if (reducedMotion) 0f else (abs(progress.velocity) / 10f).coerceIn(0f, 1f)
                            val t = progress.value.coerceIn(0f, 1f)
                            // Day glass draws the off thumb a little smaller, so its edge and the track's
                            // outline read as two things rather than one heavy rim.
                            val r = size.minDimension * 0.5f - offInset * (1f - t)
                            drawCircle(
                                color = colors.thumbShadow,
                                radius = r,
                                center = shadowCenter,
                            )
                            drawCircle(color = colors.thumb.copy(alpha = 1f - 0.12f * travel), radius = r)
                            val edge = lerp(colors.offThumbBorder, colors.thumbBorder, t)
                            if (edge.alpha > 0f) {
                                val stroke = if (t < 0.5f) offBorderStroke else onBorderStroke
                                drawCircle(
                                    color = edge,
                                    radius = (r - stroke.width * 0.5f).coerceAtLeast(0f),
                                    style = stroke,
                                )
                            }
                            if (travel > 0.02f) {
                                drawCircle(
                                    brush = dispBrush,
                                    radius = (r - dispPx * 0.5f).coerceAtLeast(0f),
                                    alpha = travel,
                                    style = dispStroke,
                                )
                            }
                        }
                    },
        )
    }
}

/** Rounded 29dp square icon tile matching `.topic-row .set-ic`. */
@Composable
internal fun TopicIconTile(
    background: Color,
    modifier: Modifier = Modifier,
    size: Dp = 29.dp,
    content: @Composable BoxScope.() -> Unit,
) {
    Box(
        modifier = modifier.size(size).clip(RoundedCornerShape(9.dp)).background(background),
        contentAlignment = Alignment.Center,
        content = content,
    )
}

private const val PIN_ART_BODY_PATH = "M13,34 C10,25 0,20 0,13 A13,13 0 0,1 26,13 C26,20 16,25 13,34 Z"

private val PinFromStroke = Stroke(width = 3.5f, cap = StrokeCap.Round, join = StrokeJoin.Round)
private val MapChevronStroke = Stroke(width = 2.1f, cap = StrokeCap.Round, join = StrokeJoin.Round)
private val MapPinStroke = Stroke(width = 1.8f, cap = StrokeCap.Round, join = StrokeJoin.Round)
private val MapPinHoleStroke = Stroke(width = 1.8f)

/** Exact web `.pin-art.from` / `.pin-art.to` SVG (viewBox="-2 -2 30 38", 15x19dp). */
@Composable
internal fun PinArtIcon(
    start: Boolean,
    palette: ChromePalette,
    modifier: Modifier = Modifier.size(width = 15.dp, height = 19.dp),
) {
    val body = remember { PathParser().parsePathString(PIN_ART_BODY_PATH).toPath() }
    Canvas(modifier) {
        val sx = size.width / 30f
        val sy = size.height / 38f
        withTransform({
            scale(sx, sy, pivot = Offset.Zero)
            translate(left = 2f, top = 2f)
        }) {
            if (start) {
                drawPath(body, color = palette.pinFromFill, style = Fill)
                drawPath(body, color = palette.pinFromStroke, style = PinFromStroke)
                drawCircle(color = palette.pinFromDot, radius = 5f, center = Offset(13f, 13f))
            } else {
                drawPath(body, color = palette.pinToFill, style = Fill)
                drawCircle(color = palette.pinToDot, radius = 5f, center = Offset(13f, 13f))
            }
        }
    }
}

private const val MAP_TAB_CHEVRON_PATH = "M7,6 L12,2.5 L17,6"
private const val MAP_TAB_PIN_PATH = "M20,18 c0,5.5 -8,13 -8,13 s-8,-7.5 -8,-13 a8,8 0 1,1 16,0 Z"

/** Exact web `.ic-map` SVG (viewBox="0 0 24 34", 25x34dp) with 180deg rotating chevron. */
@Composable
internal fun MapsPinIcon(
    selected: Boolean,
    chevronFlipped: Boolean,
    tint: Color,
    palette: ChromePalette,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier.size(width = 25.dp, height = 34.dp),
    cutoutHole: Boolean = false,
) =
    MapsPinIcon(
        selected = selected,
        chevronFlipped = chevronFlipped,
        tintProvider = { tint },
        palette = palette,
        reducedMotion = reducedMotion,
        modifier = modifier,
        cutoutHole = cutoutHole,
    )

/** Draw-phase tint variant so tab color crossfades never recompose the icon. */
@Composable
internal fun MapsPinIcon(
    selected: Boolean,
    chevronFlipped: Boolean,
    tintProvider: () -> Color,
    palette: ChromePalette,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier.size(width = 25.dp, height = 34.dp),
    cutoutHole: Boolean = false,
) {
    val chevronPath = remember { PathParser().parsePathString(MAP_TAB_CHEVRON_PATH).toPath() }
    val pinPath = remember { PathParser().parsePathString(MAP_TAB_PIN_PATH).toPath() }
    val pinCutoutPath =
        remember(pinPath) {
            Path().apply {
                fillType = PathFillType.EvenOdd
                addPath(pinPath)
                addOval(Rect(center = Offset(12f, 18f), radius = 3f))
            }
        }
    val chevronRotationState =
        animateFloatAsState(
            targetValue = if (chevronFlipped) 180f else 0f,
            animationSpec = tween(if (reducedMotion) 0 else 200, easing = ChromeSpringEasing),
            label = "pinChevronRotate",
        )
    Canvas(modifier) {
        val tint = tintProvider()
        val sx = size.width / 24f
        val sy = size.height / 34f
        withTransform({ scale(sx, sy, pivot = Offset.Zero) }) {
            withTransform({ rotate(degrees = chevronRotationState.value, pivot = Offset(12f, 4f)) }) {
                drawPath(path = chevronPath, color = tint, style = MapChevronStroke)
            }
            if (selected) {
                drawPath(
                    path = if (cutoutHole) pinCutoutPath else pinPath,
                    color = tint,
                    style = Fill,
                )
            }
            drawPath(path = pinPath, color = tint, style = MapPinStroke)
            if (!selected) {
                drawCircle(
                    color = tint,
                    radius = 3f,
                    center = Offset(12f, 18f),
                    style = MapPinHoleStroke,
                )
            } else if (!cutoutHole) {
                drawCircle(color = palette.rowBg, radius = 3f, center = Offset(12f, 18f))
            }
        }
    }
}

private const val NORTH_TOP_PATH = "M12,2.5 L16,12 H8 Z"
private const val NORTH_BOTTOM_PATH = "M12,21.5 L8,12 H16 Z"

/** Exact web `#northBtn` two-tone compass needle SVG (viewBox="0 0 24 24", 26dp). */
@Composable
internal fun NorthNeedleIcon(
    bearing: Double,
    palette: ChromePalette,
    modifier: Modifier = Modifier.size(26.dp),
) {
    val northPath = remember { PathParser().parsePathString(NORTH_TOP_PATH).toPath() }
    val southPath = remember { PathParser().parsePathString(NORTH_BOTTOM_PATH).toPath() }
    Canvas(modifier) {
        val scale = size.minDimension / 24f
        withTransform({
            scale(scale, scale, pivot = Offset.Zero)
            rotate(degrees = -bearing.toFloat(), pivot = Offset(12f, 12f))
        }) {
            drawPath(northPath, color = palette.northRed, style = Fill)
            drawPath(southPath, color = palette.icon.copy(alpha = 0.45f), style = Fill)
        }
    }
}
