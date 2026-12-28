package app.omniroute.santiago.sports

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberPressScale
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.roundToInt

/**
 * Exact 24×24 stroked SVG glyphs from `apps/web/src/extensions/ski/`, `apps/web/src/extensions/mtb/`, `manifest.ts`,
 * and `.kj` sheets.
 */
internal object SportsGlyphs {
    const val Ski = "M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4M9 5.7v3M15 4.4v3"
    const val SkiMark = "M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4"
    const val Bike =
        "M9 16a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M22 16a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5M15.5 8.5l-.8-3h2.3M8 8.5h3"
    const val BikeMark =
        "M9 16a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M22 16a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5"
    const val Map = "M3 6.5l6-2.5 6 2.5 6-2.5v13.5l-6 2.5-6-2.5-6 2.5zM9 4v13.5M15 6.5V20"
    const val Close = "M6.5 6.5l11 11M17.5 6.5l-11 11"
    const val Back = "M15 5l-7 7 7 7"
    const val Right = "M9 5l7 7-7 7"
    const val Search = "M11 18a7 7 0 1 0 0-14a7 7 0 1 0 0 14zM20 20l-4.2-4.2"
    const val ExternalLink = "M14 4h6v6M10 14L20 4M19 13v6a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h6"
    const val Train =
        "M8 3h8a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H8a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM5 10h14M8.5 21l2-4M15.5 21l-2-4M8.5 13.5h1M14.5 13.5h1"
    const val RouteGo = "M12 3l8 8-8 8M20 11H4"
    const val Pin =
        "M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM14.3 10a2.3 2.3 0 1 0-4.6 0a2.3 2.3 0 1 0 4.6 0"
    const val Locate = "M12 3v3M12 18v3M3 12h3M18 12h3M12 17a5 5 0 1 0 0-10a5 5 0 1 0 0 10z"
    const val Swap = "M7 4v16M4 7l3-3 3 3M17 20V4M14 17l3 3 3-3"
    const val Clock = "M20.5 12a8.5 8.5 0 1 0-17 0a8.5 8.5 0 1 0 17 0M12 7.5V12l3 2"
    const val Speed = "M4 17a8 8 0 1 1 16 0M12 17l4-5"
    const val Plus = "M12 5v14M5 12h14"
    const val Minus = "M5 12h14"
    const val Fit = "M4 9V5h4M20 9V5h-4M4 15v4h4M20 15v4h-4"

    val allPaths: List<String> =
        listOf(
            Ski,
            SkiMark,
            Bike,
            BikeMark,
            Map,
            Close,
            Back,
            Right,
            Search,
            ExternalLink,
            Train,
            RouteGo,
            Pin,
            Locate,
            Swap,
            Clock,
            Speed,
            Plus,
            Minus,
            Fit,
        )
}

private val glyphPathCache = ConcurrentHashMap<String, Path>()

internal fun cachedSportsGlyphPath(path: String): Path =
    glyphPathCache.getOrPut(path) { PathParser().parsePathString(path).toPath() }

/** Stroked 24×24 SVG path glyph drawn with rounded caps and joins as on the web sheet. */
@Composable
internal fun SportsGlyphIcon(
    path: String,
    tint: Color,
    modifier: Modifier = Modifier.size(20.dp),
    stroke: Float = 2f,
    mirrorInRtl: Boolean = false,
) {
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val parsed = remember(path) { cachedSportsGlyphPath(path) }
    Canvas(
        modifier =
            modifier.graphicsLayer {
                if (mirrorInRtl && rtl) scaleX = -1f
            },
    ) {
        val scaleFactor = size.minDimension / 24f
        withTransform({ scale(scaleFactor, scaleFactor, pivot = Offset.Zero) }) {
            drawPath(
                path = parsed,
                color = tint,
                style = Stroke(width = stroke, cap = StrokeCap.Round, join = StrokeJoin.Round),
            )
        }
    }
}

/** Palette tokens mirroring `ski.css`, `mtb.css`, `SantiagoStyle`, and `.kj` across light and dark themes. */
@Immutable
internal data class SportsPalette(
    val isDark: Boolean,
    val sheetBg: Color,
    val cardBg: Color,
    val rowBg: Color,
    val tonal: Color,
    val tonal2: Color,
    val barText: Color,
    val barSecondary: Color,
    val hair: Color,
    val userBlue: Color,
    val primaryPressedBg: Color,
    val accentInk: Color,
    val clearBg: Color,
    val segThumb: Color,
    val grip: Color,
    val optionSelectedBg: Color,
    val bannerBg: Color,
    val alert: Color,
    val warn: Color,
    val ok: Color,
)

@Composable
internal fun rememberSportsPalette(): SportsPalette {
    val colors = santiagoColors
    val hostSurface = MaterialTheme.colorScheme.surface
    val isDark = colors.isDark || hostSurface.luminance() < 0.45f
    return remember(isDark, hostSurface) {
        if (isDark) {
            SportsPalette(
                isDark = true,
                sheetBg = Color(0xFF1C1C1E),
                cardBg = Color(0xFF262A31),
                rowBg = Color(0xFF3A3A3C),
                tonal = Color(0xFF2C2C2E),
                tonal2 = Color(0xFF3A3A3C),
                barText = Color(0xFFFFFFFF),
                barSecondary = Color(0xFFAEAEB2),
                hair = Color(0x1AFFFFFF),
                userBlue = Color(0xFF4A6AA3),
                primaryPressedBg = Color(0xFF3D5786),
                accentInk = Color(0xFF9DB4DD),
                clearBg = Color(0xFF636366),
                segThumb = Color(0xFF636366),
                grip = Color(0xFF666D78),
                optionSelectedBg = Color(0xFF4A6AA3).copy(alpha = 0.22f),
                bannerBg = Color(0xFF4A6AA3).copy(alpha = 0.20f),
                alert = Color(0xFFE28CAD),
                warn = Color(0xFFFF7241),
                ok = Color(0xFF9DB4DD),
            )
        } else {
            SportsPalette(
                isDark = false,
                sheetBg = Color(0xFFFFFFFF),
                cardBg = Color(0xFFF3F4F6),
                rowBg = Color(0xFFF2F2F7),
                tonal = Color(0xFFECEEF1),
                tonal2 = Color(0xFFDFE2E7),
                barText = Color(0xFF1C1C1E),
                barSecondary = Color(0xFF6C6C70),
                hair = Color(0x1F3C3C43),
                userBlue = Color(0xFF344D77),
                primaryPressedBg = Color(0xFF2A3F61),
                accentInk = Color(0xFF344D77),
                clearBg = Color(0xFFC7C7CC),
                segThumb = Color(0xFFFFFFFF),
                grip = Color(0xFF8B919C),
                optionSelectedBg = Color(0xFF344D77).copy(alpha = 0.10f),
                bannerBg = Color(0xFF344D77).copy(alpha = 0.10f),
                alert = Color(0xFFA8456B),
                warn = Color(0xFFA64826),
                ok = Color(0xFF344D77),
            )
        }
    }
}

/** `#rrggbb` as a colour; grey for anything else. */
internal fun hexColor(hex: String): Color {
    val v = hex.removePrefix("#").toLongOrNull(16) ?: return Color.Gray
    return Color(0xFF000000L or v)
}

/** Whether the app is drawn dark now. */
@Composable internal fun isDark(): Boolean = rememberSportsPalette().isDark

/** Translates `"under a minute"` while leaving formatted numeric durations untouched. */
@Composable
internal fun trDuration(seconds: Double): String {
    val raw = SportsText.duration(seconds)
    return if (raw == "under a minute") tr(raw) else raw
}

/**
 * Web `.ski-dot` / `.mtb-dot`: circle for normal grades, 45° diamond for S4/S5, 2dp square for lifts, hollow ring for
 * walks.
 */
@Composable
internal fun SportsDot(
    hex: String,
    style: SportsDotStyle = SportsDotStyle.CIRCLE,
    modifier: Modifier = Modifier,
    size: Int = 10,
) {
    val color = hexColor(hex)
    when (style) {
        SportsDotStyle.CIRCLE -> Box(modifier.size(size.dp).background(color, CircleShape))
        SportsDotStyle.DIAMOND ->
            Box(
                modifier.size(size.dp).scale(0.85f).rotate(45f).background(color, RoundedCornerShape(2.dp)),
            )
        SportsDotStyle.LIFT ->
            Box(
                modifier.size(size.dp).background(color, RoundedCornerShape(2.dp)),
            )
        SportsDotStyle.WALK ->
            Box(
                modifier.size(size.dp).border(2.dp, color, CircleShape),
            )
    }
}

@Composable
internal fun Dot(hex: String, modifier: Modifier = Modifier, size: Int = 12) {
    SportsDot(hex, SportsDotStyle.CIRCLE, modifier, size)
}

/** Origin hollow ring / destination solid dot matching `.kj .od-ring` and `.ski-route-end`. */
@Composable
internal fun SportsEndpointMarker(isStart: Boolean, modifier: Modifier = Modifier) {
    val palette = rememberSportsPalette()
    if (isStart) {
        Box(
            modifier = modifier.size(12.dp).border(3.dp, palette.barText, CircleShape),
        )
    } else {
        Box(
            modifier = modifier.size(12.dp).background(palette.barText, CircleShape),
        )
    }
}

/** Rounded 32×32dp tile with a stroked sport glyph (matching `WebGlyph` / `.set-ic`). */
@Composable
internal fun SportsTileGlyph(
    path: String,
    tileColor: Color,
    modifier: Modifier = Modifier,
) {
    val tint = if (tileColor.luminance() > 0.55f) Color(0xFF344D77) else Color.White
    Box(
        modifier = modifier.size(32.dp).background(tileColor, RoundedCornerShape(9.dp)),
        contentAlignment = Alignment.Center,
    ) {
        SportsGlyphIcon(
            path = path,
            tint = tint,
            modifier = Modifier.size(19.dp),
            stroke = 2.1f,
        )
    }
}

/**
 * Web `.ski-close` / `.mtb-close` / `.kj .ps-btn`: 36×36dp circular tonal button with 44dp touch target and press
 * scale.
 */
@Composable
internal fun SportsCircleButton(
    glyphPath: String,
    contentDescriptionText: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    mirrorInRtl: Boolean = false,
    iconSize: Dp = 18.dp,
    stroke: Float = 2.4f,
    visualSize: Dp = 36.dp,
    containerColor: Color? = null,
    contentColor: Color? = null,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.92f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "sportsCircleScale",
        )
    val baseBg = containerColor ?: palette.tonal
    val bg by
        animateColorAsState(
            targetValue = if (pressed) palette.tonal2 else baseBg,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "sportsCircleBg",
        )
    val fg = contentColor ?: palette.barText

    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = 44.dp, minHeight = 44.dp)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics { contentDescription = contentDescriptionText },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(visualSize).scale(scale).clip(CircleShape).background(bg),
            contentAlignment = Alignment.Center,
        ) {
            SportsGlyphIcon(
                path = glyphPath,
                tint = fg,
                modifier = Modifier.size(iconSize),
                stroke = stroke,
                mirrorInRtl = mirrorInRtl,
            )
        }
    }
}

/**
 * Web `.pl-go` / `.pl-go.ski-alt` / `.ps-action` compact pill button with 44dp touch height and reduced-motion press
 * scale.
 */
@Composable
internal fun SportsActionPill(
    label: String,
    glyphPath: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    primary: Boolean = false,
    enabled: Boolean = true,
    mirrorGlyphInRtl: Boolean = false,
    contentDescriptionOverride: String? = null,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (enabled) rememberPressScale(interaction, 0.97f) else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "sportsPillScale",
        )
    val bg by
        animateColorAsState(
            targetValue =
                when {
                    primary && pressed -> palette.primaryPressedBg
                    primary -> palette.userBlue
                    pressed -> palette.tonal2
                    else -> palette.tonal
                },
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "sportsPillBg",
        )
    val fg = if (primary) Color.White else palette.barText

    Box(
        modifier =
            modifier
                .defaultMinSize(minHeight = 44.dp)
                .alpha(if (enabled) 1f else 0.45f)
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .then(
                    if (contentDescriptionOverride != null)
                        Modifier.semantics { contentDescription = contentDescriptionOverride }
                    else Modifier,
                ),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.scale(scale)
                    .defaultMinSize(minHeight = 36.dp)
                    .clip(RoundedCornerShape(percent = 50))
                    .background(bg)
                    .padding(horizontal = 13.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            SportsGlyphIcon(
                path = glyphPath,
                tint = fg,
                modifier = Modifier.size(16.dp),
                stroke = 2.1f,
                mirrorInRtl = mirrorGlyphInRtl,
            )
            Text(
                text = label,
                color = fg,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** Compact web-style toggleable filter pill with animated selection border & fill and 44dp touch height. */
@Composable
internal fun SportsFilterPill(
    label: String,
    isSelected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    dotHex: String? = null,
    dotStyle: SportsDotStyle = SportsDotStyle.CIRCLE,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val bg by
        animateColorAsState(
            targetValue = if (isSelected) palette.optionSelectedBg else palette.tonal,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "filterPillBg",
        )
    val border by
        animateColorAsState(
            targetValue = if (isSelected) palette.userBlue else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "filterPillBorder",
        )
    val fg by
        animateColorAsState(
            targetValue = if (isSelected) palette.accentInk else palette.barText,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "filterPillFg",
        )
    Box(
        modifier =
            modifier.defaultMinSize(minHeight = 44.dp).clickable(role = Role.Checkbox, onClick = onClick).semantics {
                selected = isSelected
            },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.defaultMinSize(minHeight = 32.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .background(bg)
                    .then(
                        if (border.alpha > 0.01f) Modifier.border(1.5.dp, border, RoundedCornerShape(999.dp))
                        else Modifier,
                    )
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (dotHex != null) SportsDot(dotHex, dotStyle, size = 10)
            Text(
                text = label,
                color = fg,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

internal data class SportsSegment<T>(
    val value: T,
    val label: String,
    val spoken: String = label,
)

/**
 * Web `.t-seg.ski-speed` / `.t-seg.mtb-speed` segmented control with sliding spring thumb (`#636366` in dark mode) and
 * automatic `FlowRow` fallback at large font scales or narrow widths.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun <T> SportsSegmentedBar(
    segments: List<SportsSegment<T>>,
    selectedValue: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    groupLabel: String? = null,
) {
    if (segments.isEmpty()) return
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val config = LocalConfiguration.current
    val fontScale = maxOf(config.fontScale, LocalDensity.current.fontScale)
    val wrap = fontScale >= 1.35f || config.screenWidthDp < 320 || (segments.size >= 4 && config.screenWidthDp < 340)
    val selectedIndex = segments.indexOfFirst { it.value == selectedValue }.coerceAtLeast(0)

    if (wrap) {
        FlowRow(
            modifier =
                modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(palette.rowBg)
                    .padding(3.dp)
                    .then(if (groupLabel != null) Modifier.semantics { contentDescription = groupLabel } else Modifier),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            for (seg in segments) {
                val isSelected = seg.value == selectedValue
                Box(
                    modifier =
                        Modifier.heightIn(min = 42.dp)
                            .then(
                                if (isSelected && !palette.isDark)
                                    Modifier.shadow(1.5.dp, RoundedCornerShape(9.5.dp), clip = false)
                                else Modifier,
                            )
                            .clip(RoundedCornerShape(9.5.dp))
                            .background(if (isSelected) palette.segThumb else Color.Transparent)
                            .clickable(role = Role.RadioButton) { onSelect(seg.value) }
                            .semantics {
                                selected = isSelected
                                if (seg.spoken != seg.label) contentDescription = seg.spoken
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = seg.label,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (isSelected) palette.barText else palette.barSecondary,
                        textAlign = TextAlign.Center,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        return
    }

    BoxWithConstraints(
        modifier =
            modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(palette.rowBg)
                .padding(3.dp)
                .then(if (groupLabel != null) Modifier.semantics { contentDescription = groupLabel } else Modifier),
    ) {
        val count = segments.size.coerceAtLeast(1)
        val segmentWidth = maxWidth / count
        val animatedIndex by
            animateFloatAsState(
                targetValue = selectedIndex.toFloat(),
                animationSpec = SantiagoMotion.springTween(300, reduced),
                label = "sportsSegThumb",
            )
        Box(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
            Box(
                modifier =
                    Modifier.offset { IntOffset((segmentWidth.toPx() * animatedIndex).roundToInt(), 0) }
                        .width(segmentWidth)
                        .fillMaxHeight()
                        .then(
                            if (palette.isDark) Modifier
                            else Modifier.shadow(1.5.dp, RoundedCornerShape(9.5.dp), clip = false),
                        )
                        .clip(RoundedCornerShape(9.5.dp))
                        .background(palette.segThumb),
            )
            Row(modifier = Modifier.fillMaxWidth()) {
                for (seg in segments) {
                    val isSelected = seg.value == selectedValue
                    val textColor by
                        animateColorAsState(
                            targetValue = if (isSelected) palette.barText else palette.barSecondary,
                            animationSpec = SantiagoMotion.easeTween(160, reduced),
                            label = "sportsSegText",
                        )
                    Box(
                        modifier =
                            Modifier.weight(1f)
                                .heightIn(min = 40.dp)
                                .clip(RoundedCornerShape(9.5.dp))
                                .clickable(
                                    role = Role.RadioButton,
                                    interactionSource = remember { MutableInteractionSource() },
                                    indication = null,
                                ) {
                                    onSelect(seg.value)
                                }
                                .semantics {
                                    selected = isSelected
                                    if (seg.spoken != seg.label) contentDescription = seg.spoken
                                }
                                .padding(horizontal = 6.dp, vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = seg.label,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                            color = textColor,
                            textAlign = TextAlign.Center,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

/** The grip a sheet is dragged by, with accessible Expand/Collapse actions matching `MapSheet`. */
@Composable
internal fun Grip(
    onDelta: (Float) -> Unit,
    onStop: (Float) -> Unit,
    onTap: () -> Unit,
    canExpand: Boolean = true,
    canCollapse: Boolean = true,
    onExpand: (() -> Unit)? = null,
    onCollapse: (() -> Unit)? = null,
) {
    val palette = rememberSportsPalette()
    val label = tr("Resize")
    Box(
        Modifier.fillMaxWidth()
            .height(28.dp)
            .draggable(rememberDraggableState(onDelta), Orientation.Vertical, onDragStopped = { v -> onStop(v) })
            .clickable(role = Role.Button, onClick = onTap)
            .semantics {
                contentDescription = label
                if (canExpand && onExpand != null)
                    expand {
                        onExpand()
                        true
                    }
                if (canCollapse && onCollapse != null)
                    collapse {
                        onCollapse()
                        true
                    }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.width(40.dp).height(4.dp).background(palette.grip, CircleShape))
    }
}

/** Borderless 12dp tonal search input matching `.kj .hk-search` (expands cleanly at 200% font scale). */
@Composable
internal fun SearchField(
    value: String,
    onChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
) {
    val palette = rememberSportsPalette()
    val clearLabel = tr("Clear")
    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 44.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(palette.tonal)
                .padding(start = 12.dp, end = if (value.isNotEmpty()) 4.dp else 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        SportsGlyphIcon(
            path = SportsGlyphs.Search,
            tint = palette.barSecondary,
            modifier = Modifier.size(18.dp),
            stroke = 2f,
        )
        Box(
            modifier = Modifier.weight(1f).padding(vertical = 10.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            if (value.isEmpty()) {
                Text(
                    text = placeholder,
                    color = palette.barSecondary,
                    fontSize = 15.sp,
                    lineHeight = 20.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            BasicTextField(
                value = value,
                onValueChange = onChange,
                singleLine = true,
                textStyle =
                    TextStyle(
                        color = palette.barText,
                        fontSize = 15.sp,
                        lineHeight = 20.sp,
                    ),
                cursorBrush = SolidColor(palette.userBlue),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = placeholder },
            )
        }
        if (value.isNotEmpty()) {
            Box(
                modifier =
                    Modifier.size(40.dp).clickable(role = Role.Button, onClick = { onChange("") }).semantics {
                        contentDescription = clearLabel
                    },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier = Modifier.size(20.dp).clip(CircleShape).background(palette.clearBg),
                    contentAlignment = Alignment.Center,
                ) {
                    SportsGlyphIcon(
                        path = SportsGlyphs.Close,
                        tint = Color.White,
                        modifier = Modifier.size(11.dp),
                        stroke = 2.6f,
                    )
                }
            }
        }
    }
}

/** Uppercase section caption matching web `.kj .hk-h` and `SettingsControls` headers. */
@Composable
internal fun SportsSectionHeader(title: String, modifier: Modifier = Modifier) {
    val palette = rememberSportsPalette()
    val locale = LocalConfiguration.current.locales[0]
    Text(
        text = title.uppercase(locale),
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.24.sp,
        color = palette.barSecondary,
        modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).semantics { heading() },
    )
}

@Composable
internal fun SportsHairline(modifier: Modifier = Modifier, startIndent: Dp = 16.dp) {
    HorizontalDivider(
        modifier = modifier.padding(start = startIndent),
        thickness = 0.5.dp,
        color = rememberSportsPalette().hair,
    )
}

/** A row of chips: scrolls sideways, never wraps, so the sheet keeps its height. */
@Composable
internal fun <T> ChipRow(items: List<T>, modifier: Modifier = Modifier, chip: @Composable (T) -> Unit) {
    LazyRow(
        modifier,
        contentPadding = PaddingValues(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        items(items) { chip(it) }
    }
}

@Composable
internal fun Loading(label: String) {
    val palette = rememberSportsPalette()
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 20.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = palette.userBlue)
        Text(
            text = label,
            modifier = Modifier.padding(start = 12.dp),
            fontSize = 14.sp,
            lineHeight = 19.sp,
            color = palette.barSecondary,
        )
    }
}

@Composable
internal fun Failure(message: String, retry: (() -> Unit)? = null) {
    val palette = rememberSportsPalette()
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = message,
            fontSize = 14.sp,
            lineHeight = 19.sp,
            color = palette.barSecondary,
            textAlign = TextAlign.Center,
        )
        if (retry != null) {
            SportsActionPill(
                label = tr("Try again"),
                glyphPath = SportsGlyphs.RouteGo,
                onClick = retry,
                primary = true,
                mirrorGlyphInRtl = true,
            )
        }
    }
}

/** Two lines of text, the second smaller and muted, expanding cleanly for large fonts. */
@Composable
internal fun TwoLines(
    title: String,
    subtitle: String,
    modifier: Modifier = Modifier,
    titleMaxLines: Int = 1,
    subtitleMaxLines: Int = 2,
) {
    val palette = rememberSportsPalette()
    val bigText = LocalDensity.current.fontScale >= 1.35f
    Column(modifier) {
        Text(
            text = title,
            fontSize = 16.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.barText,
            maxLines = if (bigText) maxOf(titleMaxLines, 2) else titleMaxLines,
            overflow = TextOverflow.Ellipsis,
        )
        if (subtitle.isNotEmpty()) {
            Text(
                text = subtitle,
                modifier = Modifier.padding(top = 1.dp),
                fontSize = 13.sp,
                lineHeight = 17.sp,
                color = palette.barSecondary,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                maxLines = if (bigText) maxOf(subtitleMaxLines, 3) else subtitleMaxLines,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
