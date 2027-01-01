package app.omniroute.santiago.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.util.lerp as lerpFloat
import app.omniroute.santiago.community.GlyphIcon
import kotlin.math.roundToInt

/** Stroked SVG path glyphs from the settings page, saved places and the add-on manifests. */
internal object WebIcons {
    const val Language =
        "M20.5 12a8.5 8.5 0 1 0-17 0a8.5 8.5 0 1 0 17 0M3.5 12h17M12 3.5c2.4 2.4 3.5 5.2 3.5 8.5s-1.1 6.1-3.5 8.5c-2.4-2.4-3.5-5.2-3.5-8.5s1.1-6.1 3.5-8.5z"
    const val Addons =
        "M10 3.5h4v2.5a2 2 0 1 0 4 0V3.5h2.5v6h-2.5a2 2 0 1 0 0 4h2.5v7h-7v-2.5a2 2 0 1 0-4 0v2.5h-6v-7H6a2 2 0 1 0 0-4H3.5v-6H10z"
    const val HalfFare = "M5.5 5h13a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3h-13a3 3 0 0 1-3-3v-8a3 3 0 0 1 3-3zM3 10h18M6 15h4"
    const val Newcomer = "M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8l-4 3.5V17H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z"
    const val History = "M4.5 12a7.5 7.5 0 1 0 2.2-5.3L4.5 9M4.5 4.5V9H9M12 8v4l3 2"
    const val Home = "M4 11.5L12 5l8 6.5M6.5 9.5V19h11V9.5M10 19v-5h4v5"
    const val Work =
        "M5.5 7.5h13a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2zM9 7.5V5.5h6v2M3.5 12.5h17"
    const val Star = "M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"
    const val Stairs = "M3.5 19.5h5v-4.5h4.5v-4.5h4.5V6h3"
    const val Hills = "M2.5 19.5l6.5-11 4 6.5 2.5-3.5 6 8z"
    const val Clock = "M20.5 12a8.5 8.5 0 1 0-17 0a8.5 8.5 0 1 0 17 0M12 7.5V12l3 2"
    const val Walk =
        "M14.8 4a1.8 1.8 0 1 0-3.6 0a1.8 1.8 0 1 0 3.6 0M12.5 8L10 13.5l3.5 3V21M10 13.5L7 21M12.5 8l3 3.5 3 .5M12.5 8L9 9.5 7.5 12.5"
    const val Vibrate =
        "M10 3.5h4a2 2 0 0 1 2 2v13a2 2 0 0 1-2 2h-4a2 2 0 0 1-2-2v-13a2 2 0 0 1 2-2zM4.5 9v6M19.5 9v6M2 10.5v3M22 10.5v3"
    const val LockNotice =
        "M8.5 2.5h7a2.5 2.5 0 0 1 2.5 2.5v14a2.5 2.5 0 0 1-2.5 2.5h-7a2.5 2.5 0 0 1-2.5-2.5v-14a2.5 2.5 0 0 1 2.5-2.5zM9 7.5h6M9 11h6M9 14.5h3"
    const val AutoSpeed = "M4 17l5-5 4 3 7-8M15 7h5v5"
    const val Lock =
        "M7.5 10.5h9a2.5 2.5 0 0 1 2.5 2.5v5a2.5 2.5 0 0 1-2.5 2.5h-9a2.5 2.5 0 0 1-2.5-2.5v-5a2.5 2.5 0 0 1 2.5-2.5zM8 10.5V7.5a4 4 0 0 1 8 0v3"
    const val Train =
        "M8 3h8a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H8a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM5 10h14M8.5 21l2-4M15.5 21l-2-4M8.5 13.5h1M14.5 13.5h1"
    const val Tram =
        "M7.5 6h9a2.5 2.5 0 0 1 2.5 2.5v7a2.5 2.5 0 0 1-2.5 2.5h-9a2.5 2.5 0 0 1-2.5-2.5v-7A2.5 2.5 0 0 1 7.5 6zM5 12h14M12 6V3M8.5 3h7M9 21l1.5-3M15 21l-1.5-3"
    const val Bus =
        "M6.5 4h11a2.5 2.5 0 0 1 2.5 2.5v9a2.5 2.5 0 0 1-2.5 2.5h-11A2.5 2.5 0 0 1 4 15.5v-9A2.5 2.5 0 0 1 6.5 4zM4 11h16M7.5 18v2.5M16.5 18v2.5M7 14.5h1M16 14.5h1"
    const val Boat =
        "M3 18c1.5 1.2 3 1.2 4.5 0s3-1.2 4.5 0 3 1.2 4.5 0 3-1.2 4.5 0M5 14.5L4 10h16l-1 4.5M8 10V6.5h8V10M12 6.5V3.5"
    const val Cableway =
        "M3 4l18 4M12 6v4M7.5 10h9a2.5 2.5 0 0 1 2.5 2.5v5a2.5 2.5 0 0 1-2.5 2.5h-9A2.5 2.5 0 0 1 5 17.5v-5A2.5 2.5 0 0 1 7.5 10zM5 15h14"
    const val Moon = "M11.73 3.51A8.5 8.5 0 1 0 20.49 12.27A6.5 6.5 0 0 1 11.73 3.51Z"
    const val LiveVehicles = "M15 12a3 3 0 1 0-6 0a3 3 0 1 0 6 0M6.3 6.3a8 8 0 0 0 0 11.4M17.7 6.3a8 8 0 0 1 0 11.4"
    const val Stations3d = "M3 18 12 13l9 5M5 17V8l7-4 7 4v9M12 4v9"
    const val Buildings3d = "M3 20h18M5 20V9l5-3v14M10 20V4l9 4v12M13 10h3M13 14h3"
    const val TwoFingerTurn = "M20 12a8 8 0 1 1-2.34-5.66M20 4v4.5h-4.5"
    const val AlternativeBar =
        "M8 6h8a6 6 0 0 1 6 6v0a6 6 0 0 1-6 6H8a6 6 0 0 1-6-6v0a6 6 0 0 1 6-6zM6.5 12h1M11 12h2M16.5 12h1"
    const val MapPin =
        "M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM14.3 10a2.3 2.3 0 1 0-4.6 0a2.3 2.3 0 1 0 4.6 0"
    const val TripTicket = "M3 6h18v4a2 2 0 0 0 0 4v4H3v-4a2 2 0 0 0 0-4zM15 7v2m0 3v1m0 3v1"
    const val Eye =
        "M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM14.5 12a2.5 2.5 0 1 0-5 0a2.5 2.5 0 1 0 5 0"
    const val EventsCalendar = "M3.5 5h17v15.5h-17zM3.5 10h17M8 3v4M16 3v4"
    const val AdaptiveSport =
        "M14.5 4.5a1.5 1.5 0 1 0-3 0a1.5 1.5 0 1 0 3 0M6.5 12l4-2.5 4 1.5 3-2.5M10.5 9.5v4.5l3 3.5M10.5 14l-3 5"
    const val Food = "M8 4v7a2.5 2.5 0 0 0 5 0V4M10.5 4v16M16.5 4v16M16.5 4c2 1.5 2.5 4 2.5 6.5h-2.5"
    const val Women = "M14.5 8a2.5 2.5 0 1 0-5 0a2.5 2.5 0 1 0 5 0M6.5 20a5.5 5.5 0 0 1 11 0"
    const val Terrain = "M3 18l5.5-8.5 4 5.5 2.5-3.5L21 18H3z"
    const val Play = "M20.5 12a8.5 8.5 0 1 0-17 0a8.5 8.5 0 1 0 17 0M10 8.5l6 3.5-6 3.5z"
    const val Info = "M20.5 12a8.5 8.5 0 1 0-17 0a8.5 8.5 0 1 0 17 0M12 11v5M12 8h.01"
    const val Add = "M12 5v14M5 12h14"
    const val Bookmark = "M6 4h12v16l-6-4-6 4z"
    const val LessOutside = "M3 11.5L12 5l9 6.5M5 19h14"

    const val AddonAr =
        "M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M15 12a3 3 0 1 0-6 0a3 3 0 1 0 6 0"
    const val AddonEvents = "M3.5 5h17v15.5h-17zM3.5 10h17M8 3v4M16 3v4"
    const val AddonFares = "M2.5 5h19v14h-19zM3 10h18M6 15h4"
    const val AddonHiking = "M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5"
    const val AddonMtb =
        "M9 16a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M22 16a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5M15.5 8.5l-.8-3h2.3M8 8.5h3"
    const val AddonPlaces =
        "M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM14.3 10a2.3 2.3 0 1 0-4.6 0a2.3 2.3 0 1 0 4.6 0"
    const val AddonSki = "M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4M9 5.7v3M15 4.4v3"
    const val AddonStation3d = "M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9"

    fun forAddon(id: String): String =
        when (id) {
            "ar" -> AddonAr
            "events" -> AddonEvents
            "fares" -> AddonFares
            "hiking" -> AddonHiking
            "mtb" -> AddonMtb
            "places" -> AddonPlaces
            "ski" -> AddonSki
            "station-3d" -> AddonStation3d
            else -> Addons
        }
}

internal enum class SettingsGlyphStyle {
    Tile,
    Tinted,
}

internal data class SettingsGlyphTone(
    val bg: Color,
    val fg: Color,
    val border: Color,
)

/**
 * Curated Swiss tonal badge colors maintaining crisp WCAG AA contrast (>= 4.5:1) in both modes without turning Settings
 * into a heavy wall of solid navy squares.
 */
internal fun settingsGlyphColorFor(accent: Color, colors: SantiagoColors): SettingsGlyphTone {
    val dark = colors.isDark
    return when (accent) {
        colors.navy ->
            if (dark) {
                SettingsGlyphTone(colors.navy.copy(alpha = 0.24f), colors.accentInk, colors.navy.copy(alpha = 0.30f))
            } else {
                SettingsGlyphTone(colors.navy.copy(alpha = 0.11f), Color(0xFF284169), colors.navy.copy(alpha = 0.10f))
            }
        colors.rose ->
            if (dark) {
                SettingsGlyphTone(colors.rose.copy(alpha = 0.22f), Color(0xFFE795B4), colors.rose.copy(alpha = 0.28f))
            } else {
                SettingsGlyphTone(colors.rose.copy(alpha = 0.12f), Color(0xFF963259), colors.rose.copy(alpha = 0.12f))
            }
        colors.tang ->
            if (dark) {
                SettingsGlyphTone(colors.tang.copy(alpha = 0.22f), Color(0xFFFF9B76), colors.tang.copy(alpha = 0.28f))
            } else {
                SettingsGlyphTone(colors.tang.copy(alpha = 0.12f), Color(0xFFB33E14), colors.tang.copy(alpha = 0.12f))
            }
        colors.sun ->
            if (dark) {
                SettingsGlyphTone(colors.sun.copy(alpha = 0.18f), colors.sun, colors.sun.copy(alpha = 0.26f))
            } else {
                SettingsGlyphTone(colors.sun.copy(alpha = 0.20f), Color(0xFF7D5700), colors.sun.copy(alpha = 0.22f))
            }
        colors.you ->
            if (dark) {
                SettingsGlyphTone(colors.you.copy(alpha = 0.22f), Color(0xFF72B9FF), colors.you.copy(alpha = 0.28f))
            } else {
                SettingsGlyphTone(colors.you.copy(alpha = 0.11f), Color(0xFF005BBE), colors.you.copy(alpha = 0.12f))
            }
        colors.barSecondary ->
            if (dark) {
                SettingsGlyphTone(Color(0x2E8E8E93), Color(0xFFC7C7CC), Color(0x22FFFFFF))
            } else {
                SettingsGlyphTone(Color(0x18787880), Color(0xFF525257), Color(0x143C3C43))
            }
        else -> {
            val fg =
                if (dark) {
                    if (accent.luminance() < 0.35f) Color.White else accent
                } else {
                    if (accent.luminance() > 0.50f) Color(0xFF344D77) else accent
                }
            SettingsGlyphTone(
                accent.copy(alpha = if (dark) 0.22f else 0.12f),
                fg,
                accent.copy(alpha = if (dark) 0.26f else 0.12f),
            )
        }
    }
}

/**
 * Stroked SVG path tile. [SettingsGlyphStyle.Tile] preserves the original solid rounded tile across add-ons and
 * subpages; [SettingsGlyphStyle.Tinted] gives Settings a lighter, sharper Swiss icon treatment with curated section
 * colors.
 */
@Composable
internal fun WebGlyph(
    path: String,
    tileColor: Color,
    modifier: Modifier = Modifier,
    style: SettingsGlyphStyle = SettingsGlyphStyle.Tile,
    badgeSize: Dp = 32.dp,
) {
    val colors = santiagoColors
    if (style == SettingsGlyphStyle.Tinted) {
        val tone = settingsGlyphColorFor(tileColor, colors)
        val shape = RoundedCornerShape(8.dp)
        Box(
            modifier = modifier.size(badgeSize).background(tone.bg, shape).border(0.75.dp, tone.border, shape),
            contentAlignment = Alignment.Center,
        ) {
            GlyphIcon(
                path = path,
                tint = tone.fg,
                modifier = Modifier.size(18.dp),
                stroke = 2.0f,
            )
        }
        return
    }
    val tint = colors.iconTintFor(tileColor)
    Box(
        modifier =
            modifier.size(badgeSize).background(tileColor, RoundedCornerShape(if (badgeSize <= 30.dp) 8.dp else 9.dp)),
        contentAlignment = Alignment.Center,
    ) {
        GlyphIcon(
            path = path,
            tint = tint,
            modifier = Modifier.size(if (badgeSize <= 30.dp) 18.dp else 20.dp),
            stroke = 2.1f,
        )
    }
}

/** Refined section label for Settings with an optional restrained Swiss color dot. */
@Composable
internal fun SettingsSectionHeader(
    name: String,
    accentColor: Color? = null,
    actions: @Composable RowScope.() -> Unit = {},
) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .padding(start = hPad + 6.dp, end = hPad, top = 20.dp, bottom = 7.dp)
                .heightIn(min = 22.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (accentColor != null) {
            val dotColor = settingsGlyphColorFor(accentColor, colors).fg.copy(alpha = 0.90f)
            Box(
                modifier = Modifier.size(6.dp).drawBehind { drawCircle(dotColor) },
            )
        }
        Text(
            text = tr(name),
            modifier = Modifier.weight(1f).semantics { heading() },
            style = MaterialTheme.typography.labelMedium,
            color = colors.barSecondary,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 0.2.sp,
        )
        actions()
    }
}

/** Web-style `.set-row` navigation/info row with a stroked SVG tile. */
@Composable
internal fun WebSettingsEntry(
    title: String,
    iconPath: String,
    iconColor: Color = santiagoColors.navy,
    detail: String = "",
    value: String? = null,
    onClick: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    stackEndWhenTight: Boolean = false,
    glyphStyle: SettingsGlyphStyle = SettingsGlyphStyle.Tile,
    end: (@Composable RowScope.() -> Unit)? = null,
) {
    val colors = santiagoColors
    val interaction = if (onClick != null) remember { MutableInteractionSource() } else null
    val pressed = interaction?.collectIsPressedAsState()?.value == true
    val config = LocalConfiguration.current
    val fontScale = LocalDensity.current.fontScale
    val swiss = glyphStyle == SettingsGlyphStyle.Tinted
    val showValue = end == null && onClick != null && !value.isNullOrBlank()
    val stackValue = showValue && (config.screenWidthDp < 360 || fontScale > 1.2f)
    val stackEnd = end != null && stackEndWhenTight && (config.screenWidthDp < 340 || fontScale >= 1.35f)
    val bgState =
        if (onClick != null) {
            animateColorAsState(
                targetValue = if (pressed) colors.settingsFill else Color.Transparent,
                animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
                label = "webEntryBg",
            )
        } else {
            null
        }
    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .then(
                    if (bgState != null) {
                        Modifier.drawBehind {
                            val c = bgState.value
                            if (c.alpha > 0f) drawRect(c)
                        }
                    } else {
                        Modifier
                    },
                )
                .then(
                    if (onClick != null && interaction != null) {
                        Modifier.clickable(
                            role = Role.Button,
                            interactionSource = interaction,
                            indication = null,
                            onClick = onClick,
                        )
                    } else {
                        Modifier
                    },
                )
                .heightIn(min = if (swiss) 54.dp else 60.dp)
                .padding(horizontal = 16.dp, vertical = if (swiss) 9.dp else 10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(if (swiss) 12.dp else 14.dp),
        ) {
            WebGlyph(iconPath, iconColor, style = glyphStyle, badgeSize = if (swiss) 30.dp else 32.dp)
            Column(Modifier.weight(1f)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.bodyLarge,
                    fontSize = if (swiss) 16.sp else 17.sp,
                    lineHeight = 21.sp,
                    letterSpacing = if (swiss) (-0.1).sp else 0.sp,
                    fontWeight = if (swiss) FontWeight.Medium else FontWeight.Normal,
                    color = colors.barText,
                )
                if (stackValue) Muted(value.orEmpty(), Modifier.padding(top = 2.dp))
                if (detail.isNotBlank()) {
                    Muted(detail, Modifier.padding(top = 2.dp))
                }
            }
            if (end != null && !stackEnd) {
                end()
            } else if (end == null && onClick != null) {
                if (showValue && !stackValue) {
                    Text(
                        text = value.orEmpty(),
                        modifier = Modifier.widthIn(max = 150.dp),
                        style = MaterialTheme.typography.bodyMedium,
                        fontSize = if (swiss) 15.sp else 17.sp,
                        color = colors.barSecondary,
                    )
                }
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                    contentDescription = null,
                    tint = colors.barSecondary.copy(alpha = 0.7f),
                    modifier = Modifier.size(18.dp),
                )
            }
        }
        if (end != null && stackEnd) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
                content = end,
            )
        }
    }
}

/** Web-style `.set-row` switch row with a stroked SVG tile and iOS pill switch. */
@Composable
internal fun WebSettingsToggle(
    title: String,
    checked: Boolean,
    iconPath: String,
    iconColor: Color = santiagoColors.navy,
    detail: String = "",
    switchEnabled: Boolean = true,
    modifier: Modifier = Modifier,
    glyphStyle: SettingsGlyphStyle = SettingsGlyphStyle.Tile,
    badgeSize: Dp = if (glyphStyle == SettingsGlyphStyle.Tinted) 30.dp else 32.dp,
    compactTypography: Boolean = glyphStyle == SettingsGlyphStyle.Tinted,
    onCheckedChange: (Boolean) -> Unit,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bgState =
        animateColorAsState(
            targetValue = if (pressed && switchEnabled) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "webToggleBg",
        )
    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .drawBehind {
                    val c = bgState.value
                    if (c.alpha > 0f) drawRect(c)
                }
                .toggleable(
                    value = checked,
                    enabled = switchEnabled,
                    role = Role.Switch,
                    interactionSource = interaction,
                    indication = null,
                    onValueChange = onCheckedChange,
                )
                .heightIn(min = if (compactTypography) 54.dp else 60.dp)
                .padding(horizontal = 16.dp, vertical = if (compactTypography) 9.dp else 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(if (compactTypography) 12.dp else 14.dp),
    ) {
        WebGlyph(iconPath, iconColor, style = glyphStyle, badgeSize = badgeSize)
        Column(Modifier.weight(1f)) {
            Text(
                text = tr(title),
                style = MaterialTheme.typography.bodyLarge,
                fontSize = if (compactTypography) 16.sp else 17.sp,
                lineHeight = 21.sp,
                letterSpacing = if (compactTypography) (-0.1).sp else 0.sp,
                fontWeight = if (compactTypography) FontWeight.Medium else FontWeight.Normal,
                color = colors.barText,
            )
            if (detail.isNotBlank()) {
                Muted(tr(detail), Modifier.padding(top = 2.dp))
            }
        }
        SantiagoSwitch(
            checked = checked,
            onCheckedChange = null,
            enabled = switchEnabled,
            pressed = pressed,
        )
    }
}

/** Web-style `.set-row.set-choice` inline dropdown picker row. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun <T> WebSettingsChoiceRow(
    title: String,
    iconPath: String,
    iconColor: Color,
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    glyphStyle: SettingsGlyphStyle = SettingsGlyphStyle.Tile,
) {
    val colors = santiagoColors
    val config = LocalConfiguration.current
    var expanded by remember { mutableStateOf(false) }
    var menuComposed by remember { mutableStateOf(false) }
    if (expanded) menuComposed = true
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val swiss = glyphStyle == SettingsGlyphStyle.Tinted
    val bgState =
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "choiceBg",
        )
    val translatedTitle = tr(title)
    val selectedLabel = tr(options.firstOrNull { it.first == selected }?.second ?: options.first().second)
    val wrapOnOwnLine =
        LocalDensity.current.fontScale > 1.2f ||
            config.screenWidthDp < 360 ||
            selectedLabel.length > 18 ||
            translatedTitle.length > 22
    val expandState = tr(if (expanded) "Expanded" else "Collapsed")

    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .drawBehind {
                    val c = bgState.value
                    if (c.alpha > 0f) drawRect(c)
                }
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = { expanded = true },
                )
                .semantics { stateDescription = expandState }
                .heightIn(min = if (swiss) 54.dp else 60.dp)
                .padding(horizontal = 16.dp, vertical = if (swiss) 9.dp else 10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(if (swiss) 12.dp else 14.dp),
        ) {
            WebGlyph(iconPath, iconColor, style = glyphStyle, badgeSize = if (swiss) 30.dp else 32.dp)
            Text(
                text = translatedTitle,
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.bodyLarge,
                fontSize = if (swiss) 16.sp else 17.sp,
                letterSpacing = if (swiss) (-0.1).sp else 0.sp,
                fontWeight = if (swiss) FontWeight.Medium else FontWeight.Normal,
                color = colors.barText,
            )
            if (!wrapOnOwnLine) {
                Box {
                    ChoicePill(selectedLabel, constrainWidth = true)
                    if (menuComposed) {
                        ChoiceDropdownMenu(
                            expanded = expanded,
                            options = options,
                            selected = selected,
                            onDismiss = { expanded = false },
                            onSelect = {
                                expanded = false
                                onSelect(it)
                            },
                        )
                    }
                }
            }
        }
        if (wrapOnOwnLine) {
            Spacer(Modifier.height(6.dp))
            Box(Modifier.padding(start = if (swiss) 42.dp else 46.dp)) {
                ChoicePill(selectedLabel, constrainWidth = false)
                if (menuComposed) {
                    ChoiceDropdownMenu(
                        expanded = expanded,
                        options = options,
                        selected = selected,
                        onDismiss = { expanded = false },
                        onSelect = {
                            expanded = false
                            onSelect(it)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun ChoicePill(label: String, constrainWidth: Boolean = true) {
    val colors = santiagoColors
    Row(
        modifier =
            Modifier.then(if (constrainWidth) Modifier.widthIn(max = 210.dp) else Modifier)
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(colors.settingsFill)
                .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            text = label,
            modifier = Modifier.weight(1f, fill = false),
            style = MaterialTheme.typography.bodyMedium,
            fontSize = 15.sp,
            color = colors.barText,
        )
        Icon(
            imageVector = Icons.Rounded.ExpandMore,
            contentDescription = null,
            modifier = Modifier.size(16.dp),
            tint = colors.barSecondary,
        )
    }
}

@Composable
private fun <T> ChoiceDropdownMenu(
    expanded: Boolean,
    options: List<Pair<T, String>>,
    selected: T,
    onDismiss: () -> Unit,
    onSelect: (T) -> Unit,
) {
    val colors = santiagoColors
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        containerColor = colors.settingsCard,
    ) {
        for ((value, label) in options) {
            val isSelected = value == selected
            DropdownMenuItem(
                modifier =
                    Modifier.heightIn(min = 48.dp).semantics {
                        role = Role.RadioButton
                        this.selected = isSelected
                    },
                text = {
                    Text(
                        text = tr(label),
                        color = if (isSelected) colors.accentInk else colors.barText,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                    )
                },
                trailingIcon =
                    if (isSelected) {
                        {
                            Icon(
                                imageVector = Icons.Rounded.Check,
                                contentDescription = null,
                                tint = colors.accentInk,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    } else {
                        null
                    },
                onClick = { onSelect(value) },
            )
        }
    }
}

/** Web-style `<details class="set-foot">` collapsible footnote (e.g. "Walking map credits"). */
@Composable
internal fun SantiagoExpandableFootnote(
    summary: String,
    body: String,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val hPad = settingsHorizontalPadding()
    var open by remember { mutableStateOf(false) }
    val openState = tr(if (open) "Expanded" else "Collapsed")
    val chevAngleState =
        animateFloatAsState(
            targetValue = if (open) 90f else 0f,
            animationSpec = SantiagoMotion.springTween(220, reduced),
            label = "footChev",
        )
    Column(
        modifier = modifier.fillMaxWidth().padding(horizontal = hPad + 4.dp).padding(top = 4.dp),
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 48.dp)
                    .clickable(role = Role.Button) { open = !open }
                    .semantics { stateDescription = openState },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                modifier = Modifier.size(14.dp).graphicsLayer { rotationZ = chevAngleState.value },
                tint = colors.barSecondary,
            )
            Text(
                text = summary,
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
            )
        }
        AnimatedVisibility(
            visible = open,
            enter =
                if (reduced) fadeIn(tween(150))
                else expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(tween(160)),
            exit =
                if (reduced) fadeOut(tween(120))
                else shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(tween(120)),
        ) {
            Text(
                text = body,
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
                modifier = Modifier.padding(bottom = 4.dp),
            )
        }
    }
}

/** Mid grey that clears 3:1 on settings cards, the page and pressed rows in both themes. */
private val SwitchOffOutline = Color(0xFF84848A)

/** Darker than the outline: antialiasing leaves only about three quarters of a 1dp ring's ink on the curved thumb. */
private val SwitchOffThumbEdge = Color(0xFF6C6C70)

@Immutable
internal data class SantiagoSwitchColors(
    val offTrack: Color,
    val onTrack: Color,
    val offOutline: Color,
    val offThumbEdge: Color,
    val thumb: Color,
)

/** The pale off track is too close to a card to mark the control, so off is outlined. */
internal fun santiagoSwitchColors(colors: SantiagoColors): SantiagoSwitchColors =
    SantiagoSwitchColors(
        offTrack = colors.settingsOff,
        onTrack = colors.userBlue,
        offOutline = SwitchOffOutline,
        // A white thumb already stands out on the dark track; on the pale one it needs an edge.
        offThumbEdge = if (colors.isDark) Color.Transparent else SwitchOffThumbEdge,
        thumb = Color.White,
    )

/**
 * Web-faithful iOS-style pill switch (`.switch` in `index.html`): 51x31dp track, 27dp white thumb with 2dp inset,
 * `--spring` slide, and 27->33dp press stretch.
 */
@Composable
internal fun SantiagoSwitch(
    checked: Boolean,
    onCheckedChange: ((Boolean) -> Unit)?,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    pressed: Boolean = false,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val ownInteraction = if (onCheckedChange != null) remember { MutableInteractionSource() } else null
    val ownPressed = ownInteraction?.collectIsPressedAsState()?.value == true
    val activePress = enabled && (pressed || ownPressed)
    val tones = santiagoSwitchColors(colors)

    // All three animations are read only inside drawWithCache so toggling or pressing recomposes
    // and relays out nothing, while keeping the exact track/outline/edge colors and spring travel.
    val checkedProgress =
        animateFloatAsState(
            targetValue = if (checked) 1f else 0f,
            animationSpec = if (reduced) snap() else tween(durationMillis = 250, easing = SantiagoMotion.EaseEasing),
            label = "switchChecked",
        )
    val pressProgress =
        animateFloatAsState(
            targetValue = if (activePress) 1f else 0f,
            animationSpec = if (reduced) snap() else tween(durationMillis = 200, easing = SantiagoMotion.EaseEasing),
            label = "switchPress",
        )
    val thumbOffsetXState =
        animateDpAsState(
            targetValue =
                when {
                    checked && activePress -> 16.dp
                    checked -> 22.dp
                    else -> 2.dp
                },
            animationSpec = SantiagoMotion.springTween(durationMs = 300, reducedMotion = reduced),
            label = "switchThumbOffset",
        )

    val switchCanvasModifier =
        Modifier.size(width = 51.dp, height = 31.dp)
            // (dimmed as one picture: the track must not show through the thumb)
            .then(if (enabled) Modifier else Modifier.alpha(0.5f))
            .drawWithCache {
                val outlineWidth = 1.dp.toPx()
                val outlineHalf = outlineWidth * 0.5f
                val trackRadius = minOf(16.dp.toPx(), size.height * 0.5f)
                val trackCorner = CornerRadius(trackRadius, trackRadius)
                val outlineCorner = CornerRadius((trackRadius - outlineHalf).coerceAtLeast(0f))
                val outlineTopLeft = Offset(outlineHalf, outlineHalf)
                val outlineSize =
                    Size((size.width - outlineWidth).coerceAtLeast(0f), (size.height - outlineWidth).coerceAtLeast(0f))
                val outlineStroke = Stroke(outlineWidth)
                val hasOffThumbEdge = tones.offThumbEdge.alpha > 0f
                val baseThumbOffsetY = 2.dp.toPx()
                val baseThumbSize = 27.dp.toPx()
                val pressedThumbWidth = 33.dp.toPx()
                val maxThumbRadius = 14.dp.toPx()
                val shadowDrop1 = 1.dp.toPx()
                val shadowDrop2 = 1.75.dp.toPx()
                val shadowSpread = 0.5.dp.toPx()

                onDrawBehind {
                    val t = checkedProgress.value.coerceIn(0f, 1f)
                    val p = pressProgress.value.coerceIn(0f, 1f)
                    val trackColor = lerp(tones.offTrack, tones.onTrack, t)
                    drawRoundRect(
                        color = trackColor,
                        cornerRadius = trackCorner,
                    )
                    val offFraction = 1f - t
                    if (offFraction > 0.002f && tones.offOutline.alpha > 0f) {
                        drawRoundRect(
                            color = tones.offOutline,
                            topLeft = outlineTopLeft,
                            size = outlineSize,
                            cornerRadius = outlineCorner,
                            style = outlineStroke,
                            alpha = offFraction,
                        )
                    }

                    // An edged thumb sits 1dp smaller while off, so its edge and the outline do not merge.
                    val insetPx = if (hasOffThumbEdge) outlineWidth * offFraction else 0f
                    val thumbW = lerpFloat(baseThumbSize, pressedThumbWidth, p) - insetPx * 2f
                    val thumbH = baseThumbSize - insetPx * 2f
                    val fromStart = thumbOffsetXState.value.toPx() + insetPx
                    val thumbX =
                        if (layoutDirection == LayoutDirection.Rtl) size.width - fromStart - thumbW else fromStart
                    val thumbY = baseThumbOffsetY + insetPx
                    val thumbR = minOf(maxThumbRadius, thumbH * 0.5f).coerceAtLeast(0f)
                    val thumbCorner = CornerRadius(thumbR, thumbR)

                    // Soft 2dp drop shadow matching the previous thumb elevation.
                    drawRoundRect(
                        color = Color.Black,
                        topLeft = Offset(thumbX - shadowSpread, thumbY + shadowDrop2),
                        size = Size(thumbW + shadowSpread * 2f, thumbH),
                        cornerRadius = thumbCorner,
                        alpha = 0.06f,
                    )
                    drawRoundRect(
                        color = Color.Black,
                        topLeft = Offset(thumbX, thumbY + shadowDrop1),
                        size = Size(thumbW, thumbH),
                        cornerRadius = thumbCorner,
                        alpha = 0.10f,
                    )

                    drawRoundRect(
                        color = tones.thumb,
                        topLeft = Offset(thumbX, thumbY),
                        size = Size(thumbW, thumbH),
                        cornerRadius = thumbCorner,
                    )

                    if (hasOffThumbEdge && offFraction > 0.002f) {
                        val edgeR = (thumbR - outlineHalf).coerceAtLeast(0f)
                        drawRoundRect(
                            color = tones.offThumbEdge,
                            topLeft = Offset(thumbX + outlineHalf, thumbY + outlineHalf),
                            size =
                                Size(
                                    (thumbW - outlineWidth).coerceAtLeast(0f),
                                    (thumbH - outlineWidth).coerceAtLeast(0f),
                                ),
                            cornerRadius = CornerRadius(edgeR, edgeR),
                            style = outlineStroke,
                            alpha = offFraction,
                        )
                    }
                }
            }

    if (onCheckedChange != null && ownInteraction != null) {
        Box(
            modifier =
                modifier
                    .sizeInTouchTarget(minWidth = 51.dp, minHeight = 48.dp)
                    .toggleable(
                        value = checked,
                        enabled = enabled,
                        role = Role.Switch,
                        interactionSource = ownInteraction,
                        indication = null,
                        onValueChange = onCheckedChange,
                    ),
            contentAlignment = Alignment.Center,
        ) {
            Spacer(switchCanvasModifier)
        }
    } else {
        Spacer(modifier.then(switchCanvasModifier))
    }
}

private fun Modifier.sizeInTouchTarget(minWidth: Dp, minHeight: Dp): Modifier =
    this.widthIn(min = minWidth).heightIn(min = minHeight)

/** Hairline divider matching web `.set-line` (`0.5px solid var(--hair)`). */
@Composable
internal fun GroupDivider(
    insetWithIcon: Boolean = true,
    modifier: Modifier = Modifier,
    startInset: Dp = 62.dp,
) {
    HorizontalDivider(
        modifier = modifier.padding(start = if (insetWithIcon) startInset else 16.dp, end = 0.dp),
        thickness = 0.5.dp,
        color = santiagoColors.hair,
    )
}

/** Responsive horizontal padding matching web `.set-page` (`16px`, tighter on `<360dp` displays). */
@Composable
internal fun settingsHorizontalPadding(): Dp {
    val widthDp = LocalConfiguration.current.screenWidthDp
    return if (widthDp < 360) 12.dp else 16.dp
}

/**
 * Large sticky header for Settings / Add-ons / Saved / Language pages, keeping compact height on short landscape
 * screens.
 */
@Composable
internal fun SantiagoPageHeader(
    title: String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    backLabel: String = "Back",
    closeIcon: Boolean = false,
    closeAtEnd: Boolean = false,
    actions: @Composable RowScope.() -> Unit = {},
) {
    val colors = santiagoColors
    val compactHeight = LocalConfiguration.current.screenHeightDp < 520
    val tightHeader = LocalDensity.current.fontScale >= 1.3f || LocalConfiguration.current.screenWidthDp < 360
    val hPad = settingsHorizontalPadding()
    if (closeAtEnd) {
        Row(
            modifier =
                modifier
                    .fillMaxWidth()
                    .background(colors.settingsBg)
                    .padding(start = hPad, end = (hPad - 6.dp).coerceAtLeast(4.dp))
                    .padding(top = if (compactHeight) 6.dp else 10.dp, bottom = if (compactHeight) 6.dp else 8.dp)
                    .heightIn(min = if (compactHeight) 48.dp else 56.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = title,
                modifier = Modifier.weight(1f).padding(end = 8.dp).semantics { heading() },
                style =
                    if (compactHeight || tightHeader) MaterialTheme.typography.titleLarge
                    else MaterialTheme.typography.headlineLarge,
                color = colors.barText,
                maxLines = if (compactHeight) 1 else 2,
                overflow = TextOverflow.Ellipsis,
            )
            actions()
            val closeLabel = tr("Close")
            IconButton(
                onClick = onBack,
                modifier =
                    Modifier.semantics(mergeDescendants = true) {
                        contentDescription = closeLabel
                    },
            ) {
                Box(
                    modifier = Modifier.size(36.dp).drawBehind { drawCircle(colors.settingsFill) },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = colors.barSecondary,
                    )
                }
            }
        }
        return
    }
    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .background(colors.settingsBg)
                .padding(top = if (compactHeight) 2.dp else 4.dp, bottom = if (compactHeight) 6.dp else 10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp).heightIn(min = 48.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val backActionLabel = tr(backLabel)
            IconButton(
                onClick = onBack,
                modifier =
                    Modifier.semantics(mergeDescendants = true) {
                        contentDescription = backActionLabel
                    },
            ) {
                Icon(
                    imageVector = if (closeIcon) Icons.Rounded.Close else Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = null,
                    tint = colors.accentInk,
                )
            }
            if (compactHeight) {
                Text(
                    text = title,
                    modifier = Modifier.weight(1f).padding(end = 8.dp).semantics { heading() },
                    style = MaterialTheme.typography.titleLarge,
                    color = colors.barText,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            actions()
        }
        if (!compactHeight) {
            Text(
                text = title,
                modifier = Modifier.padding(horizontal = hPad).padding(top = 2.dp).semantics { heading() },
                style = MaterialTheme.typography.headlineLarge,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** Web-style `.set-foot` note below a grouped card. */
@Composable
internal fun GroupFootnote(
    text: String,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    leadingIconPath: String? = null,
    strong: Boolean = false,
) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    val tint = if (strong) colors.barText else colors.barSecondary
    Row(
        modifier = modifier.fillMaxWidth().padding(horizontal = hPad + 4.dp).padding(top = 8.dp, bottom = 2.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (leadingIconPath != null) {
            GlyphIcon(
                path = leadingIconPath,
                tint = tint,
                modifier = Modifier.padding(top = 2.dp).size(13.dp),
                stroke = 2.2f,
            )
        } else if (leadingIcon != null) {
            Icon(
                imageVector = leadingIcon,
                contentDescription = null,
                modifier = Modifier.padding(top = 2.dp).size(14.dp),
                tint = tint,
            )
        }
        Text(
            text = text,
            style = MaterialTheme.typography.bodySmall,
            color = tint,
        )
    }
}

/** Full-width grouped button row matching web `.set-reset` inside a `.set-group`. */
@Composable
internal fun GroupActionButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    destructive: Boolean = false,
    enabled: Boolean = true,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val alphaState =
        animateFloatAsState(
            targetValue =
                when {
                    !enabled -> 0.45f
                    pressed -> 0.55f
                    else -> 1f
                },
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "groupActionAlpha",
        )
    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .heightIn(min = 52.dp)
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .graphicsLayer { alpha = alphaState.value },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyLarge,
            fontWeight = FontWeight.Medium,
            color = if (destructive) colors.alert else colors.accentInk,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Unselected label ink of the equal-width form; `barSecondary` is only 4.3:1 on the light fill. */
internal fun segmentInactiveInk(colors: SantiagoColors): Color =
    if (colors.isDark) colors.barSecondary else Color(0xFF5E5E63)

/**
 * Animated 3-option segmented pill bar matching web `.t-seg` while keeping every option visible for direct tap & tests.
 * [equalSegments] keeps equal, centered shares at any text size for as long as the labels fit them.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun <T> SantiagoSegmentedControl(
    options: List<Triple<T, String, ImageVector?>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    equalSegments: Boolean = false,
    availableWidth: Dp = Dp.Unspecified,
) {
    if (equalSegments) {
        EqualSegmentedControl(options, selected, onSelect, modifier, availableWidth)
        return
    }
    val colors = santiagoColors
    val reduced = isReducedMotion
    val density = LocalDensity.current
    val compactOrBigText =
        LocalConfiguration.current.fontScale >= 1.3f || LocalConfiguration.current.screenWidthDp < 340
    val selectedIndex = options.indexOfFirst { it.first == selected }.coerceAtLeast(0)
    val thumbBg = if (colors.isDark) Color(0xFF636366) else Color.White

    if (compactOrBigText) {
        FlowRow(
            modifier =
                modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(colors.settingsFill).padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            for ((value, label, icon) in options) {
                val isSelected = value == selected
                Row(
                    modifier =
                        Modifier.heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(9.5.dp))
                            .background(if (isSelected) thumbBg else Color.Transparent)
                            .clickable(role = Role.RadioButton) { onSelect(value) }
                            .semantics { this.selected = isSelected }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (icon != null) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                            tint = if (isSelected) colors.barText else colors.barSecondary,
                        )
                    }
                    Text(
                        text = label,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (isSelected) colors.barText else colors.barSecondary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        return
    }

    BoxWithConstraints(
        modifier =
            modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(colors.settingsFill).padding(3.dp),
    ) {
        val count = options.size.coerceAtLeast(1)
        val segmentWidth = maxWidth / count
        val animatedIndexState =
            animateFloatAsState(
                targetValue = selectedIndex.toFloat(),
                animationSpec = SantiagoMotion.springTween(durationMs = 300, reducedMotion = reduced),
                label = "segmentThumb",
            )
        Box(
            modifier =
                Modifier.offset { IntOffset((segmentWidth.toPx() * animatedIndexState.value).roundToInt(), 0) }
                    .width(segmentWidth)
                    .height(48.dp)
                    .then(
                        if (colors.isDark) Modifier
                        else Modifier.shadow(elevation = 1.5.dp, shape = RoundedCornerShape(9.5.dp), clip = false),
                    )
                    .clip(RoundedCornerShape(9.5.dp))
                    .background(thumbBg),
        )
        Row(modifier = Modifier.fillMaxWidth()) {
            for ((value, label, icon) in options) {
                val isSelected = value == selected
                Row(
                    modifier =
                        Modifier.weight(1f)
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(9.5.dp))
                            .clickable(
                                role = Role.RadioButton,
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                            ) {
                                onSelect(value)
                            }
                            .semantics { this.selected = isSelected }
                            .padding(horizontal = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                ) {
                    if (icon != null) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                            tint = if (isSelected) colors.barText else colors.barSecondary,
                        )
                        Spacer(Modifier.width(5.dp))
                    }
                    Text(
                        text = label,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (isSelected) colors.barText else colors.barSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

/**
 * Equal shares whenever every label fits on one line in its share, giving up the icons first if they are what does not
 * fit. Otherwise a full-width stack, so no label is cut and no gap trails the last one.
 */
@Composable
private fun <T> EqualSegmentedControl(
    options: List<Triple<T, String, ImageVector?>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier,
    availableWidth: Dp = Dp.Unspecified,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    // Measured at the selected weight, the widest one, so choosing a segment never changes the layout.
    val widestStyle = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold)
    val labelWidths =
        remember(options, widestStyle, measurer) {
            options.map {
                measurer.measure(it.second, widestStyle, softWrap = false, maxLines = 1).size.width
            }
        }
    val thumbBg = if (colors.isDark) Color(0xFF636366) else Color.White
    val containerMod =
        modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(colors.settingsFill).padding(3.dp)

    @Composable
    fun BoxScope.Content(innerWidth: Dp, innerWidthPx: Int) {
        val count = options.size.coerceAtLeast(1)
        val room = innerWidthPx / count - with(density) { 8.dp.roundToPx() }
        val iconRoom = with(density) { 21.dp.roundToPx() }
        val textFits = labelWidths.all { it <= room }
        val iconsFit =
            options.indices.all {
                labelWidths[it] + (if (options[it].third != null) iconRoom else 0) <= room
            }

        if (textFits) {
            val segmentWidth = innerWidth / count
            val animatedIndexState =
                animateFloatAsState(
                    targetValue = options.indexOfFirst { it.first == selected }.coerceAtLeast(0).toFloat(),
                    animationSpec = SantiagoMotion.springTween(durationMs = 300, reducedMotion = reduced),
                    label = "equalSegmentThumb",
                )
            Box(Modifier.matchParentSize()) {
                Box(
                    modifier =
                        Modifier.offset { IntOffset((segmentWidth.toPx() * animatedIndexState.value).roundToInt(), 0) }
                            .width(segmentWidth)
                            .fillMaxHeight()
                            .then(
                                if (colors.isDark) Modifier
                                else
                                    Modifier.shadow(
                                        elevation = 1.5.dp,
                                        shape = RoundedCornerShape(9.5.dp),
                                        clip = false,
                                    ),
                            )
                            .clip(RoundedCornerShape(9.5.dp))
                            .background(thumbBg),
                )
            }
            Row(modifier = Modifier.fillMaxWidth()) {
                for ((value, label, icon) in options) {
                    SegmentChoice(
                        label = label,
                        icon = icon.takeIf { iconsFit },
                        isSelected = value == selected,
                        onClick = { onSelect(value) },
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                for ((value, label, icon) in options) {
                    val isSelected = value == selected
                    SegmentChoice(
                        label = label,
                        icon = icon,
                        isSelected = isSelected,
                        onClick = { onSelect(value) },
                        modifier = Modifier.fillMaxWidth(),
                        fill = if (isSelected) thumbBg else Color.Transparent,
                    )
                }
            }
        }
    }

    if (availableWidth != Dp.Unspecified) {
        val innerWidth = (availableWidth - 6.dp).coerceAtLeast(0.dp)
        val innerWidthPx = with(density) { innerWidth.roundToPx() }
        Box(modifier = containerMod) {
            Content(innerWidth, innerWidthPx)
        }
    } else {
        BoxWithConstraints(modifier = containerMod) {
            Content(maxWidth, constraints.maxWidth)
        }
    }
}

@Composable
private fun SegmentChoice(
    label: String,
    icon: ImageVector?,
    isSelected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier,
    fill: Color = Color.Transparent,
) {
    val colors = santiagoColors
    val ink = if (isSelected) colors.barText else segmentInactiveInk(colors)
    Row(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(9.5.dp))
                .background(fill)
                .clickable(
                    role = Role.RadioButton,
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = onClick,
                )
                .semantics { this.selected = isSelected }
                .padding(horizontal = 4.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        if (icon != null) {
            Icon(imageVector = icon, contentDescription = null, modifier = Modifier.size(16.dp), tint = ink)
            Spacer(Modifier.width(5.dp))
        }
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
            color = ink,
            textAlign = TextAlign.Center,
        )
    }
}

/** Web-style 5-stop walking speed pill slider (`#speedSlider` / `.set-track` in `index.html`). */
@Composable
internal fun SantiagoSpeedSlider(
    presets: List<Pair<String, Double>>,
    selectedIndex: Int,
    onSelectIndex: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val haptic = LocalHapticFeedback.current
    val lastIndex = (presets.size - 1).coerceAtLeast(1)
    val clampedIndex = selectedIndex.coerceIn(0, lastIndex)

    // (the touch handlers below outlive a composition: what they call and write is to be today's)
    val latestSelect by rememberUpdatedState(onSelectIndex)
    val latestIndex by rememberUpdatedState(clampedIndex)
    var dragging by remember { mutableStateOf(false) }
    var dragPos by remember { mutableFloatStateOf(clampedIndex.toFloat()) }
    var lastHapticStop by remember { mutableStateOf(clampedIndex) }

    val targetPos = if (dragging) dragPos else clampedIndex.toFloat()
    val animatedPos by
        animateFloatAsState(
            targetValue = targetPos,
            animationSpec = if (dragging || reduced) snap() else SantiagoMotion.springTween(350, reducedMotion = false),
            label = "speedSliderPos",
        )
    val thumbScale by
        animateFloatAsState(
            targetValue = if (dragging && !reduced) 1.08f else 1f,
            animationSpec = SantiagoMotion.springTween(200, reduced),
            label = "speedThumbScale",
        )

    val displayedPreset = presets[(if (dragging) dragPos.roundToInt() else clampedIndex).coerceIn(0, lastIndex)]
    val localizedName = tr(displayedPreset.first)
    val speedReadout = "${displayedPreset.second} km/h"
    val stackedEnds = LocalConfiguration.current.fontScale >= 1.35f || LocalConfiguration.current.screenWidthDp < 340

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp)) {
        if (stackedEnds) {
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = localizedName,
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.barText,
                )
                Text(
                    text = speedReadout,
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    color = colors.barSecondary,
                )
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = localizedName,
                    modifier = Modifier.weight(1f).semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.barText,
                )
                Text(
                    text = speedReadout,
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    color = colors.barSecondary,
                )
            }
        }
        Spacer(Modifier.height(10.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (!stackedEnds) {
                Text(
                    text = tr("Slow"),
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.barSecondary,
                )
            }
            Box(
                modifier =
                    Modifier.weight(1f)
                        .height(48.dp)
                        .semantics {
                            contentDescription = localizedName
                            stateDescription = speedReadout
                            progressBarRangeInfo =
                                ProgressBarRangeInfo(
                                    current = clampedIndex.toFloat(),
                                    range = 0f..lastIndex.toFloat(),
                                    steps = (lastIndex - 1).coerceAtLeast(0),
                                )
                            setProgress { value ->
                                if (!value.isFinite()) return@setProgress false
                                val next = value.roundToInt().coerceIn(0, lastIndex)
                                onSelectIndex(next)
                                true
                            }
                        }
                        .pointerInput(lastIndex) {
                            val pillPx = with(this) { 31.dp.toPx() }
                            fun posForX(x: Float): Float {
                                val usable = (size.width - pillPx).coerceAtLeast(1f)
                                return (((x - pillPx / 2f) / usable) * lastIndex).coerceIn(0f, lastIndex.toFloat())
                            }
                            detectTapGestures { offset ->
                                val next = posForX(offset.x).roundToInt().coerceIn(0, lastIndex)
                                if (next != latestIndex) {
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                }
                                latestSelect(next)
                            }
                        }
                        .pointerInput(lastIndex) {
                            val pillPx = with(this) { 31.dp.toPx() }
                            fun posForX(x: Float): Float {
                                val usable = (size.width - pillPx).coerceAtLeast(1f)
                                return (((x - pillPx / 2f) / usable) * lastIndex).coerceIn(0f, lastIndex.toFloat())
                            }
                            detectHorizontalDragGestures(
                                onDragStart = { startOffset ->
                                    dragging = true
                                    val next = posForX(startOffset.x)
                                    dragPos = next
                                    lastHapticStop = next.roundToInt()
                                },
                                onDragEnd = {
                                    val snapped = dragPos.roundToInt().coerceIn(0, lastIndex)
                                    dragging = false
                                    latestSelect(snapped)
                                },
                                onDragCancel = {
                                    dragging = false
                                },
                                onHorizontalDrag = { change, _ ->
                                    change.consume()
                                    val next = posForX(change.position.x)
                                    dragPos = next
                                    val stop = next.roundToInt()
                                    if (stop != lastHapticStop) {
                                        lastHapticStop = stop
                                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    }
                                },
                            )
                        },
                contentAlignment = Alignment.CenterStart,
            ) {
                val fraction = (animatedPos / lastIndex.toFloat()).coerceIn(0f, 1f)
                val pillHeight = 31.dp
                val thumbSize = 27.dp * thumbScale
                val dotOutline = if (colors.isDark) Color.Transparent else Color(0x593C3C43)

                Canvas(modifier = Modifier.fillMaxWidth().height(44.dp)) {
                    val hPx = minOf(pillHeight.toPx(), size.width)
                    val r = hPx / 2f
                    val topY = (size.height - hPx) / 2f
                    val trackW = size.width
                    val travelW = (trackW - hPx).coerceAtLeast(0f)

                    // Rail
                    drawRoundRect(
                        color = colors.settingsRail,
                        topLeft = Offset(0f, topY),
                        size = Size(trackW, hPx),
                        cornerRadius = CornerRadius(r, r),
                    )
                    // Active fill
                    val fillW = (hPx + travelW * fraction).coerceIn(hPx, trackW)
                    drawRoundRect(
                        color = colors.userBlue,
                        topLeft = Offset(0f, topY),
                        size = Size(fillW, hPx),
                        cornerRadius = CornerRadius(r, r),
                    )
                    // 5 stop dots
                    val dotRadius = 4.dp.toPx()
                    val ringStroke = 1.5.dp.toPx()
                    val centerY = size.height / 2f
                    for (i in 0..lastIndex) {
                        val d = i.toFloat() / lastIndex.toFloat()
                        val cx = r + travelW * d
                        if (!colors.isDark) {
                            drawCircle(
                                color = dotOutline,
                                radius = dotRadius + ringStroke * 0.7f,
                                center = Offset(cx, centerY),
                            )
                        }
                        drawCircle(
                            color = Color.White,
                            radius = dotRadius,
                            center = Offset(cx, centerY),
                        )
                    }
                    // Thumb
                    val thumbCx = r + travelW * fraction
                    val thumbRadius = thumbSize.toPx() / 2f
                    drawCircle(
                        color = Color(0x26000000),
                        radius = thumbRadius + 1.dp.toPx(),
                        center = Offset(thumbCx, centerY + 1.5.dp.toPx()),
                    )
                    drawCircle(
                        color = Color.White,
                        radius = thumbRadius,
                        center = Offset(thumbCx, centerY),
                    )
                }
            }
            if (!stackedEnds) {
                Text(
                    text = tr("Fast"),
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.barSecondary,
                )
            }
        }
        if (stackedEnds) {
            Spacer(Modifier.height(4.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(
                    tr("Slow"),
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                )
                Text(
                    tr("Fast"),
                    modifier = Modifier.semantics { hideFromAccessibility() },
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                )
            }
        }
    }
}

/** Web-style `−` / `+` pill stepper (`.set-stepper` in `index.html`). */
@Composable
internal fun SantiagoStepper(
    value: Int,
    min: Int,
    max: Int,
    step: Int = 1,
    decreaseLabel: String,
    increaseLabel: String,
    onChange: (Int) -> Unit,
    modifier: Modifier = Modifier,
    valueLabel: String? = null,
) {
    val colors = santiagoColors
    val localizedDecrease = tr(decreaseLabel)
    val localizedIncrease = tr(increaseLabel)
    Row(
        modifier = modifier.clip(RoundedCornerShape(10.dp)).background(colors.settingsFill),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val canDecrease = value > min
        val canIncrease = value < max
        Box(
            modifier =
                Modifier.size(width = 48.dp, height = 48.dp)
                    .clip(RoundedCornerShape(topStart = 10.dp, bottomStart = 10.dp))
                    .clickable(enabled = canDecrease, role = Role.Button) {
                        onChange((value - step).coerceAtLeast(min))
                    }
                    .semantics {
                        contentDescription = localizedDecrease
                        if (!valueLabel.isNullOrBlank()) stateDescription = valueLabel
                    }
                    .graphicsLayer { alpha = if (canDecrease) 1f else 0.3f },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.Remove, contentDescription = null, Modifier.size(18.dp), tint = colors.barText)
        }
        Box(
            modifier =
                Modifier.size(width = 48.dp, height = 48.dp)
                    .clip(RoundedCornerShape(topEnd = 10.dp, bottomEnd = 10.dp))
                    .clickable(enabled = canIncrease, role = Role.Button) {
                        onChange((value + step).coerceAtMost(max))
                    }
                    .semantics {
                        contentDescription = localizedIncrease
                        if (!valueLabel.isNullOrBlank()) stateDescription = valueLabel
                    }
                    .graphicsLayer { alpha = if (canIncrease) 1f else 0.3f },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.Add, contentDescription = null, Modifier.size(18.dp), tint = colors.barText)
        }
    }
}

/** Web-style inline mini text button (`.set-mini` in `index.html`) with 48dp minimum touch target. */
@Composable
internal fun SantiagoMiniButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    destructive: Boolean = false,
    onClickLabel: String? = null,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val alphaState =
        animateFloatAsState(
            targetValue = if (pressed) 0.55f else 1f,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "miniBtnAlpha",
        )
    Box(
        modifier =
            modifier
                .widthIn(min = 48.dp)
                .heightIn(min = 48.dp)
                .clickable(
                    role = Role.Button,
                    onClickLabel = onClickLabel,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 10.dp)
                .graphicsLayer { alpha = alphaState.value },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            fontSize = 15.sp,
            fontWeight = FontWeight.Medium,
            color = if (destructive) colors.alert else colors.accentInk,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
