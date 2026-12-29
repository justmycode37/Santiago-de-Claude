package app.omniroute.santiago.board

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Accessible
import androidx.compose.material.icons.rounded.NotAccessible
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.journeys.badgeEdgeColor
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.showChainModeIcon
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.rememberReducedMotion
import app.omniroute.santiago.ui.tr
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.QuayAccess

/**
 * Web-faithful light/dark board, trip, and formation palette mirrored from `index.html` (`:root`, `.kj`, `.pf-pop`).
 * Preserves the host sheet's [surface] so there is no seam below the sheet handle.
 */
@Immutable
internal data class BoardPalette(
    val isDark: Boolean,
    val surface: Color,
    val card: Color,
    val tonal: Color,
    val tonal2: Color,
    val ink: Color,
    val ink2: Color,
    val ink3: Color,
    val line: Color,
    val hair: Color,
    val dot: Color,
    val brand: Color,
    val onBrand: Color,
    val brandTint: Color,
    val navy: Color,
    val accentInk: Color,
    val you: Color,
    val alert: Color,
    val alertContainer: Color,
    val warn: Color,
    /** Text color on [warnContainer] (lifted in dark mode for >= 5:1 contrast, matching `.pf-pl.changed`). */
    val warnTextOnTint: Color,
    val warnContainer: Color,
    val ok: Color,
    val okContainer: Color,
    val live: Color,
    val firstClassBand: Color,
    val diningBand: Color,
    val crowdLow: Color,
    val crowdMedium: Color,
    val crowdHigh: Color,
    val accessibleOk: Color,
    val platformDotBg: Color,
    val platformDotFg: Color,
    val platformDotBorder: Color,
)

private val LightBoardPalette =
    BoardPalette(
        isDark = false,
        surface = Color(0xFFFFFFFF),
        card = Color(0xFFF3F4F6),
        tonal = Color(0xFFECEEF1),
        tonal2 = Color(0xFFDFE2E7),
        ink = Color(0xFF14161A),
        ink2 = Color(0xFF4A515C),
        ink3 = Color(0xFF68707D),
        line = Color(0xFFE3E5E9),
        hair = Color(0x1F3C3C43),
        dot = Color(0xFFA3A9B4),
        brand = Color(0xFFFFD34B),
        onBrand = Color(0xFF344D77),
        brandTint = Color(0xFFFFF2C9),
        navy = Color(0xFF344D77),
        accentInk = Color(0xFF344D77),
        you = Color(0xFF0A84FF),
        alert = Color(0xFFA8456B),
        alertContainer = Color(0xFFF7EAEF),
        warn = Color(0xFFA64826),
        warnTextOnTint = Color(0xFFA64826),
        warnContainer = Color(0xFFFFEAE3),
        ok = Color(0xFF344D77),
        okContainer = Color(0xFFE9EBF0),
        live = Color(0xFF1B7F4E),
        firstClassBand = Color(0xFF9E7B00),
        diningBand = Color(0xFFC81D25),
        crowdLow = Color(0xFF1B7F4E),
        crowdMedium = Color(0xFFB7791F),
        crowdHigh = Color(0xFFA8456B),
        accessibleOk = Color(0xFF1B7F4E),
        platformDotBg = Color(0xFFFFFFFF),
        platformDotFg = Color(0xFF3A3A3C),
        platformDotBorder = Color(0x2E000000),
    )

private val DarkBoardPalette =
    BoardPalette(
        isDark = true,
        surface = Color(0xFF16191E),
        card = Color(0xFF1F2329),
        tonal = Color(0xFF262A31),
        tonal2 = Color(0xFF333842),
        ink = Color(0xFFF2F3F5),
        ink2 = Color(0xFFBCC2CC),
        ink3 = Color(0xFF9299A5),
        line = Color(0xFF2C3139),
        hair = Color(0x1AFFFFFF),
        dot = Color(0xFF5F6672),
        brand = Color(0xFFFFD34B),
        onBrand = Color(0xFF344D77),
        brandTint = Color(0xFF4E4629),
        navy = Color(0xFF4A6AA3),
        accentInk = Color(0xFF9DB4DD),
        you = Color(0xFF0A84FF),
        alert = Color(0xFFE28CAD),
        alertContainer = Color(0xFF402936),
        warn = Color(0xFFFF7241),
        warnTextOnTint = Color(0xFFFF8E67),
        warnContainer = Color(0xFF452B25),
        ok = Color(0xFF9DB4DD),
        okContainer = Color(0xFF2A3851),
        live = Color(0xFF66D19E),
        firstClassBand = Color(0xFFE8B600),
        diningBand = Color(0xFFE05252),
        crowdLow = Color(0xFF66D19E),
        crowdMedium = Color(0xFFF0B44C),
        crowdHigh = Color(0xFFE28CAD),
        accessibleOk = Color(0xFF66D19E),
        platformDotBg = Color(0xFF2C2C2E),
        platformDotFg = Color(0xFFF2F3F5),
        platformDotBorder = Color(0x29FFFFFF),
    )

internal fun boardPaletteFor(isDark: Boolean, hostSurface: Color? = null): BoardPalette {
    val base = if (isDark) DarkBoardPalette else LightBoardPalette
    return if (hostSurface != null) base.copy(surface = hostSurface) else base
}

@Composable
internal fun rememberBoardPalette(): BoardPalette {
    val hostSurface = MaterialTheme.colorScheme.surface
    val isDark = hostSurface.luminance() < 0.45f
    return remember(isDark, hostSurface) { boardPaletteFor(isDark, hostSurface) }
}

/**
 * Honors both `LocalReducedMotion` (provided by `SantiagoTheme`) and Android's "Remove animations" system setting
 * (`prefers-reduced-motion: reduce`), plus disables infinite transitions in inspection/test previews.
 */
@Composable internal fun rememberBoardReducedMotion(): Boolean = LocalInspectionMode.current || rememberReducedMotion()

@Composable
internal fun BoardExpandVisibility(
    visible: Boolean,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val reduced = rememberBoardReducedMotion()
    AnimatedVisibility(
        visible = visible,
        modifier = modifier,
        enter =
            if (reduced) {
                fadeIn(tween(140))
            } else {
                expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(tween(180))
            },
        exit =
            if (reduced) {
                fadeOut(tween(120))
            } else {
                shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(tween(140))
            },
    ) {
        content()
    }
}

@Immutable
internal data class BadgeStyle(
    val container: Color,
    val content: Color,
    val border: Color? = null,
)

@Composable
internal fun badgeStyleFor(line: Line?, headsign: String = ""): BadgeStyle {
    val isDark = MaterialTheme.colorScheme.surface.luminance() < 0.45f
    val colors = lineColors(line ?: Line.getDefaultInstance(), headsign)
    return remember(colors, isDark) {
        BadgeStyle(
            container = parseHexColor(colors.bg),
            content = parseHexColor(colors.fg),
            border = badgeEdgeColor(colors, isDark),
        )
    }
}

internal fun modeIconVector(mode: Mode?): ImageVector = BoardIcons.forMode(mode)

/**
 * Web-faithful Swiss line badge (`.kj .badge`, `.kj .badge.lg`) with tabular numerals and WCAG contrast-preserving
 * inset outline when the badge color would otherwise merge into the sheet.
 */
@Composable
internal fun LineBadge(
    line: Line?,
    fallbackNumber: String? = null,
    modifier: Modifier = Modifier,
    headsign: String = "",
    large: Boolean = false,
    showModeIcon: Boolean = false,
) {
    val label = formatLineLabel(line, fallbackNumber).ifEmpty { "—" }
    val style = badgeStyleFor(line, headsign)
    val shape = RoundedCornerShape(if (large) 6.dp else 4.dp)
    val drawIcon = showModeIcon && line != null && showChainModeIcon(line, label)
    Row(
        modifier =
            modifier
                .widthIn(min = if (large) 36.dp else 32.dp)
                .heightIn(min = if (large) 28.dp else 21.dp)
                .background(style.container, shape)
                .then(if (style.border != null) Modifier.border(1.dp, style.border, shape) else Modifier)
                .padding(
                    horizontal = if (large) 7.dp else 6.dp,
                    vertical = if (large) 3.dp else 2.dp,
                ),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterHorizontally),
    ) {
        if (drawIcon) {
            Icon(
                imageVector = BoardIcons.forMode(line.mode),
                contentDescription = null,
                tint = style.content,
                modifier = Modifier.size(if (large) 15.dp else 13.dp),
            )
        }
        Text(
            text = label,
            color = style.content,
            fontSize = if (large) 15.sp else 12.5.sp,
            lineHeight = if (large) 20.sp else 16.sp,
            fontWeight = FontWeight.Bold,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
            softWrap = false,
        )
    }
}

/**
 * Web-faithful platform chip (`.pf-pl`, `.pf-pl.changed`) with crisp warning triangle and high-contrast dark-mode
 * tinting when a departure moved to a different platform today.
 */
@Composable
internal fun PlatformChip(
    label: String,
    plannedLabel: String?,
    nounKey: String,
    sectors: String? = null,
    modifier: Modifier = Modifier,
) {
    if (label.isBlank()) return
    val palette = rememberBoardPalette()
    val reduced = rememberBoardReducedMotion()
    val changed = isPlatformChanged(label, plannedLabel)
    val notWord = tr("not")
    val sectorText = sectors?.takeIf { it.isNotBlank() }
    val displayText = if (sectorText != null) "$label $sectorText" else label
    val a11y = platformDescription(rememberBoardWords(), nounKey, label, plannedLabel, sectors).orEmpty()

    val containerColor by
        animateColorAsState(
            targetValue = if (changed) palette.warnContainer else palette.platformDotBg,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "platBg",
        )
    val borderColor by
        animateColorAsState(
            targetValue = if (changed) palette.warn.copy(alpha = 0.65f) else palette.platformDotBorder,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "platBorder",
        )
    val contentColor by
        animateColorAsState(
            targetValue = if (changed) palette.warnTextOnTint else palette.ink,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "platFg",
        )
    val sectorColor by
        animateColorAsState(
            targetValue = if (changed) palette.warnTextOnTint else palette.ink2,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "platSectorFg",
        )

    val chipShape = RoundedCornerShape(6.dp)
    Column(
        // one node: the chip's own texts ("7", "not 8") are not read again after this description
        modifier = modifier.clearAndSetSemantics { contentDescription = a11y },
        horizontalAlignment = Alignment.End,
    ) {
        Row(
            modifier =
                Modifier.defaultMinSize(minWidth = 28.dp, minHeight = 24.dp)
                    .background(containerColor, chipShape)
                    .border(if (changed) 1.5.dp else 1.dp, borderColor, chipShape)
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterHorizontally),
        ) {
            if (changed) {
                Icon(
                    imageVector = BoardIcons.Alert,
                    contentDescription = null,
                    tint = contentColor,
                    modifier = Modifier.size(12.dp),
                )
            }
            Text(
                text = label,
                color = contentColor,
                fontSize = 13.5.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.Bold,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                maxLines = 1,
                softWrap = false,
            )
            if (sectorText != null) {
                Text(
                    text = sectorText,
                    color = sectorColor,
                    fontSize = 11.5.sp,
                    lineHeight = 15.sp,
                    fontWeight = FontWeight.Medium,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                    softWrap = false,
                )
            }
        }
        if (changed && !plannedLabel.isNullOrBlank()) {
            Text(
                text = "$notWord $plannedLabel",
                fontSize = 11.sp,
                lineHeight = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.warnTextOnTint,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                maxLines = 1,
            )
        }
    }
}

@Composable
internal fun WheelchairBadge(
    access: QuayAccess,
    compact: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val labelKey = quayAccessKey(access) ?: return
    val palette = rememberBoardPalette()
    val translated = tr(labelKey)
    val (icon, tint, bg) =
        when (access) {
            QuayAccess.QUAY_ACCESS_AUTONOMOUS ->
                Triple(
                    Icons.Rounded.Accessible,
                    palette.accessibleOk,
                    palette.accessibleOk.copy(alpha = if (palette.isDark) 0.16f else 0.11f),
                )
            QuayAccess.QUAY_ACCESS_ASSISTED,
            QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE ->
                Triple(Icons.Rounded.Accessible, palette.warnTextOnTint, palette.warnContainer)
            QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE ->
                Triple(
                    Icons.Rounded.NotAccessible,
                    palette.alert,
                    palette.alertContainer,
                )
            else -> return
        }
    Row(
        modifier =
            modifier
                .then(
                    if (!compact) {
                        Modifier.background(bg, RoundedCornerShape(6.dp)).padding(horizontal = 7.dp, vertical = 2.dp)
                    } else {
                        Modifier
                    },
                )
                .clearAndSetSemantics { contentDescription = translated },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(if (compact) 14.dp else 15.dp),
        )
        if (!compact) {
            Text(
                text = translated,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.Medium,
                color = tint,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** The heading and the level of each class; what doesn't fit beside it goes on the next line ("1. Klasse mittel"). */
@Composable
internal fun CrowdingForecast(occupancy: Occupancy, modifier: Modifier = Modifier) {
    val palette = rememberBoardPalette()
    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalArrangement = Arrangement.spacedBy(4.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = tr("Expected crowding"),
            fontSize = 12.sp,
            lineHeight = 16.sp,
            color = palette.ink2,
            // the meter's own description starts with this heading
            modifier = Modifier.clearAndSetSemantics {},
        )
        OccupancyMeter(occupancy = occupancy)
    }
}

/** Web-faithful crowding forecast meter (`.kj .crowd-forecast`, `.kj .crowd-bars`). */
@Composable
internal fun OccupancyMeter(
    occupancy: Occupancy,
    compact: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val first = occupancyLevelInt(occupancy.first)
    val second = occupancyLevelInt(occupancy.second)
    if (first == null && second == null) return

    val firstKey = occupancyWordKey(occupancy.first)
    val secondKey = occupancyWordKey(occupancy.second)
    val firstWord = if (firstKey != null) tr(firstKey) else null
    val secondWord = if (secondKey != null) tr(secondKey) else null
    val cls1 = tr("1st")
    val cls2 = tr("2nd")
    val a11y = occupancyDescription(rememberBoardWords(), occupancy).orEmpty()

    FlowRow(
        modifier = modifier.clearAndSetSemantics { contentDescription = a11y },
        horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        if (first != null && firstWord != null) {
            OccupancyClassPill(
                classLabel = cls1,
                level = first,
                word = if (compact) null else firstWord,
            )
        }
        if (second != null && secondWord != null) {
            OccupancyClassPill(
                classLabel = cls2,
                level = second,
                word = if (compact) null else secondWord,
            )
        }
    }
}

@Composable
private fun OccupancyClassPill(
    classLabel: String,
    level: Int,
    word: String?,
) {
    val palette = rememberBoardPalette()
    val activeColor =
        when (level) {
            1 -> palette.crowdLow
            2 -> palette.crowdMedium
            else -> palette.crowdHigh
        }
    val inactiveColor = palette.tonal2

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(1.5.dp),
            verticalAlignment = Alignment.Bottom,
        ) {
            for (bar in 1..3) {
                Box(
                    modifier =
                        Modifier.width(3.dp)
                            .height((1 + bar * 3).dp)
                            .clip(RoundedCornerShape(1.dp))
                            .background(if (bar <= level) activeColor else inactiveColor),
                )
            }
        }
        Text(
            text = if (word != null) "$classLabel $word" else classLabel,
            fontSize = 12.sp,
            lineHeight = 16.sp,
            color = palette.ink2,
            maxLines = 1,
        )
    }
}

/**
 * Live telemetry dot (`.kj .live-dot`). Set [pulse] true only on a single status indicator (never per list row) so
 * scrolling boards stay zero-cost; pulsing uses draw-phase alpha and stops under reduced motion.
 */
@Composable
internal fun LiveDot(
    live: Boolean,
    modifier: Modifier = Modifier,
    pulse: Boolean = false,
) {
    val palette = rememberBoardPalette()
    val reduced = rememberBoardReducedMotion()
    val pulseMod =
        if (live && pulse && !reduced) {
            val transition = rememberInfiniteTransition(label = "liveDotPulse")
            val animatedAlpha =
                transition.animateFloat(
                    initialValue = 1f,
                    targetValue = 0.35f,
                    animationSpec =
                        infiniteRepeatable(
                            animation = tween(durationMillis = 800, easing = FastOutSlowInEasing),
                            repeatMode = RepeatMode.Reverse,
                        ),
                    label = "liveDotAlpha",
                )
            Modifier.graphicsLayer { alpha = animatedAlpha.value }
        } else {
            Modifier
        }
    Box(
        modifier =
            modifier.size(7.dp).then(pulseMod).clip(CircleShape).background(if (live) palette.live else palette.dot),
    )
}

internal enum class BoardTagStyle {
    NEUTRAL,
    LEVEL,
    OK,
    WARN,
    ALERT,
}

/** Matches `.kj .tag` (compact 4dp-radius metadata chip for floor levels and live telemetry notes). */
@Composable
internal fun BoardTag(
    text: String,
    style: BoardTagStyle = BoardTagStyle.NEUTRAL,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    val (bg, fg, weight) =
        when (style) {
            BoardTagStyle.NEUTRAL -> Triple(palette.tonal, palette.ink2, FontWeight.Medium)
            BoardTagStyle.LEVEL -> Triple(palette.tonal, palette.ink, FontWeight.Bold)
            BoardTagStyle.OK -> Triple(palette.okContainer, palette.ok, FontWeight.Medium)
            BoardTagStyle.WARN -> Triple(palette.warnContainer, palette.warnTextOnTint, FontWeight.Medium)
            BoardTagStyle.ALERT -> Triple(palette.alertContainer, palette.alert, FontWeight.Bold)
        }
    Box(
        modifier =
            modifier
                .heightIn(min = 20.dp)
                .background(bg, RoundedCornerShape(4.dp))
                .padding(horizontal = 6.dp, vertical = 1.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = fg,
            fontSize = 12.sp,
            lineHeight = 16.sp,
            fontWeight = weight,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * Matches `.kj .round-btn` and `.pf-widget`: `44dp` accessible touch target wrapping a `34dp` tonal circular button
 * with subtle press scale and reduced-motion respect.
 */
@Composable
internal fun BoardRoundButton(
    onClick: () -> Unit,
    contentDescription: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    visualSize: Dp = 34.dp,
    containerColor: Color = rememberBoardPalette().tonal,
    contentColor: Color = rememberBoardPalette().ink,
    content: @Composable () -> Unit,
) {
    val palette = rememberBoardPalette()
    val reduced = rememberBoardReducedMotion()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed && enabled && !reduced) 0.92f else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "boardRoundScale",
        )
    val bg by
        animateColorAsState(
            targetValue = if (pressed && enabled) palette.tonal2 else containerColor,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "boardRoundBg",
        )
    Box(
        modifier =
            modifier
                .size(maxOf(48.dp, visualSize))
                .clip(CircleShape)
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription }
                .alpha(if (enabled) 1f else 0.38f),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier =
                Modifier.size(visualSize)
                    .graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                    }
                    .background(bg, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            CompositionLocalProvider(LocalContentColor provides contentColor) {
                content()
            }
        }
    }
}

internal enum class BoardPillStyle {
    /** High-contrast ink pill matching `.pf-go`, `.pf-3d`, and `.kj .view3d`. */
    PRIMARY,
    /** Santiago Sun CTA pill matching `.kj .pill-btn.start`. */
    BRAND,
    /** Tonal pill matching `.kj .pill-btn` and `.pf-near-btn`. */
    TONAL,
    /** Active navy pill matching `.chip.toggle[aria-pressed="true"]`. */
    ACTIVE,
}

@Composable
internal fun BoardActionPill(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    style: BoardPillStyle = BoardPillStyle.TONAL,
    icon: ImageVector? = null,
    enabled: Boolean = true,
) {
    val palette = rememberBoardPalette()
    val reduced = rememberBoardReducedMotion()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()

    val targetBg =
        when (style) {
            BoardPillStyle.PRIMARY -> palette.ink
            BoardPillStyle.BRAND -> palette.brand
            BoardPillStyle.TONAL -> if (pressed && enabled) palette.tonal2 else palette.tonal
            BoardPillStyle.ACTIVE -> palette.navy
        }
    val targetFg =
        when (style) {
            BoardPillStyle.PRIMARY -> palette.surface
            BoardPillStyle.BRAND -> palette.onBrand
            BoardPillStyle.TONAL -> palette.ink
            BoardPillStyle.ACTIVE -> Color.White
        }
    val bg by
        animateColorAsState(
            targetValue = targetBg,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "pillBg",
        )
    val fg by
        animateColorAsState(
            targetValue = targetFg,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "pillFg",
        )
    val scale by
        animateFloatAsState(
            targetValue = if (pressed && enabled && !reduced) 0.96f else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "pillScale",
        )

    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .alpha(if (enabled) 1f else 0.4f),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                    }
                    .background(bg, RoundedCornerShape(18.dp))
                    .padding(horizontal = 13.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = fg,
                    modifier = Modifier.size(16.dp),
                )
            }
            Text(
                text = label,
                color = fg,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * Matches `.chip` / `.chip.toggle` (`index.html:775-803`) with `44dp` tap height envelope, smooth navy selection
 * transition, and selected semantics.
 */
@Composable
internal fun BoardFilterPill(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
) {
    val palette = rememberBoardPalette()
    val reduced = rememberBoardReducedMotion()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()

    val bg by
        animateColorAsState(
            targetValue =
                when {
                    selected -> palette.navy
                    pressed -> palette.tonal2
                    else -> palette.tonal
                },
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "filterPillBg",
        )
    val fg by
        animateColorAsState(
            targetValue = if (selected) Color.White else palette.ink,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "filterPillFg",
        )
    val scale by
        animateFloatAsState(
            targetValue = if (pressed && !reduced) 0.96f else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "filterPillScale",
        )

    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics { this.selected = selected },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 32.dp)
                    .graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                    }
                    .background(bg, RoundedCornerShape(16.dp))
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            if (leadingIcon != null) {
                Icon(
                    imageVector = leadingIcon,
                    contentDescription = null,
                    tint = fg,
                    modifier = Modifier.size(14.dp),
                )
            }
            Text(
                text = label,
                color = fg,
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
internal fun CompactSheetHeader(
    title: String,
    subtitle: String?,
    leading: @Composable () -> Unit,
    isRefreshing: Boolean,
    onRefresh: () -> Unit,
    onClose: () -> Unit,
    extraAction: (@Composable () -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    val reduced = rememberBoardReducedMotion()
    Row(
        modifier = modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        leading()
        Spacer(modifier = Modifier.width(10.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                fontSize = 18.sp,
                lineHeight = 23.sp,
                fontWeight = FontWeight.Bold,
                color = palette.ink,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.semantics { heading() },
            )
            if (!subtitle.isNullOrBlank()) {
                Text(
                    text = subtitle,
                    fontSize = 13.sp,
                    lineHeight = 17.sp,
                    color = palette.ink2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (extraAction != null) {
            extraAction()
        }
        val refreshLabel = tr("Refresh")
        BoardRoundButton(
            onClick = onRefresh,
            contentDescription = refreshLabel,
            enabled = !isRefreshing,
        ) {
            Crossfade(
                targetState = isRefreshing,
                animationSpec = if (reduced) snap() else tween(160),
                label = "headerRefreshIcon",
            ) { refreshing ->
                if (refreshing) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp).clearAndSetSemantics {},
                        strokeWidth = 2.dp,
                        color = palette.ink,
                    )
                } else {
                    Icon(
                        imageVector = BoardIcons.Refresh,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
        BoardRoundButton(
            onClick = onClose,
            contentDescription = tr("Close"),
        ) {
            Icon(
                imageVector = BoardIcons.Close,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
            )
        }
    }
}

@Composable
internal fun StaleNoticeBanner(
    message: String,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
    isOffline: Boolean = false,
) {
    val palette = rememberBoardPalette()
    Surface(
        modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
        shape = RoundedCornerShape(12.dp),
        color = palette.warnContainer,
        contentColor = palette.warnTextOnTint,
    ) {
        Row(
            modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = if (isOffline) BoardIcons.Offline else BoardIcons.Alert,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = message,
                fontSize = 13.sp,
                lineHeight = 17.sp,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
            )
            Box(
                modifier =
                    Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .clickable(role = Role.Button, onClick = onRetry)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = tr("Try again"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.warnTextOnTint,
                    textDecoration = TextDecoration.Underline,
                )
            }
        }
    }
}

/**
 * Lightweight draw-phase shimmer matching `.kj .skeleton` (`kshimmer 1.4s linear infinite`). Returns null under reduced
 * motion or test inspection mode so zero per-frame work runs; callers read [State.value] inside [drawBehind] to avoid
 * recomposition per frame.
 */
@Composable
internal fun rememberBoardShimmerProgress(): State<Float>? {
    val reduced = rememberBoardReducedMotion()
    if (reduced) return null
    val transition = rememberInfiniteTransition(label = "boardSkeletonShimmer")
    return transition.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec =
            infiniteRepeatable(
                animation = tween(durationMillis = 1400, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
        label = "boardSkeletonOffset",
    )
}

internal fun Modifier.boardSkeletonFill(
    palette: BoardPalette,
    progressState: State<Float>?,
    cornerRadius: Dp = 12.dp,
): Modifier = drawBehind {
    val radius = CornerRadius(cornerRadius.toPx(), cornerRadius.toPx())
    val progress = progressState?.value ?: -1f
    if (progress < 0f || size.width <= 0f) {
        drawRoundRect(color = palette.tonal, cornerRadius = radius)
        return@drawBehind
    }
    val span = size.width * 1.5f
    val startX = -span + (size.width + span * 2f) * progress
    drawRoundRect(
        brush =
            Brush.linearGradient(
                colors = listOf(palette.tonal, palette.tonal2, palette.tonal),
                start = Offset(startX, 0f),
                end = Offset(startX + span, 0f),
            ),
        cornerRadius = radius,
    )
}

@Composable
internal fun SheetLoadingState(
    message: String,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    val shimmer = rememberBoardShimmerProgress()
    Column(
        modifier =
            modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp).clearAndSetSemantics {
                contentDescription = message
                liveRegion = LiveRegionMode.Polite
            },
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        repeat(4) { index ->
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Box(
                        modifier =
                            Modifier.width(52.dp)
                                .height(16.dp)
                                .boardSkeletonFill(palette, shimmer, cornerRadius = 5.dp),
                    )
                    Box(
                        modifier =
                            Modifier.width(38.dp)
                                .height(12.dp)
                                .boardSkeletonFill(palette, shimmer, cornerRadius = 4.dp),
                    )
                }
                Box(
                    modifier =
                        Modifier.width(36.dp).height(22.dp).boardSkeletonFill(palette, shimmer, cornerRadius = 5.dp),
                )
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Box(
                        modifier =
                            Modifier.fillMaxWidth(if (index % 2 == 0) 0.82f else 0.64f)
                                .height(16.dp)
                                .boardSkeletonFill(palette, shimmer, cornerRadius = 5.dp),
                    )
                    Box(
                        modifier =
                            Modifier.fillMaxWidth(0.45f)
                                .height(12.dp)
                                .boardSkeletonFill(palette, shimmer, cornerRadius = 4.dp),
                    )
                }
                Box(
                    modifier =
                        Modifier.width(30.dp).height(24.dp).boardSkeletonFill(palette, shimmer, cornerRadius = 6.dp),
                )
            }
        }
        Text(
            text = message,
            fontSize = 13.sp,
            lineHeight = 17.sp,
            color = palette.ink2,
            modifier = Modifier.padding(top = 2.dp, start = 2.dp),
        )
    }
}

@Composable
internal fun SheetErrorState(
    message: String,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    isOffline: Boolean = false,
) {
    val palette = rememberBoardPalette()
    val badgeBg = if (isOffline) palette.warnContainer else palette.alertContainer
    val badgeFg = if (isOffline) palette.warnTextOnTint else palette.alert
    Column(
        modifier = modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier.size(44.dp).clip(CircleShape).background(badgeBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = if (isOffline) BoardIcons.Offline else BoardIcons.Alert,
                contentDescription = null,
                tint = badgeFg,
                modifier = Modifier.size(22.dp),
            )
        }
        Text(
            text = message,
            fontSize = 15.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.ink,
        )
        if (!subtitle.isNullOrBlank()) {
            Text(
                text = subtitle,
                fontSize = 13.sp,
                lineHeight = 18.sp,
                color = palette.ink2,
            )
        }
        BoardActionPill(
            label = tr("Try again"),
            onClick = onRetry,
            style = BoardPillStyle.PRIMARY,
            icon = BoardIcons.Refresh,
        )
    }
}
