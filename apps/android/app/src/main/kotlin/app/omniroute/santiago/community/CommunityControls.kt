package app.omniroute.santiago.community

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.SantiagoSwitch
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberPressScale
import app.omniroute.santiago.ui.santiagoColors
import kante.v1.Place

/**
 * Stroked 24×24 SVG glyphs mirrored from `index.html`, `apps/web/src/extensions/events/index.ts`, and
 * `apps/web/src/app/place-sheet.ts`.
 */
internal object CommunityGlyphs {
    const val BackChevron = "M15 5l-7 7 7 7"
    const val Close = "M6 6l12 12M18 6L6 18"
    const val Search = "M17 10.5a6.5 6.5 0 1 0-13 0a6.5 6.5 0 1 0 13 0M15.5 15.5l5 5"
    const val Calendar =
        "M6.5 5h11a3 3 0 0 1 3 3v9.5a3 3 0 0 1-3 3h-11a3 3 0 0 1-3-3V8a3 3 0 0 1 3-3zM3.5 10h17M8 3v4M16 3v4"
    const val Pin =
        "M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM14.3 10a2.3 2.3 0 1 0-4.6 0a2.3 2.3 0 1 0 4.6 0"
    const val Ticket =
        "M4 7a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v2.5a2.5 2.5 0 0 0 0 5V17a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-2.5a2.5 2.5 0 0 0 0-5zM14 6.5v1.5M14 11.25v1.5M14 16v1.5"
    const val DirectionsArrow = "M12 3l8 8-8 8M20 11H4"
    const val Phone = "M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"
    const val Web =
        "M21 12a9 9 0 1 0-18 0a9 9 0 1 0 18 0M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"
    const val ExternalLink = "M14 4h6v6M10 14L20 4M19 13v6a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h6"
    const val LowVision =
        "M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM15 12a3 3 0 1 0-6 0a3 3 0 1 0 6 0"
    const val Women = "M15.5 7.5a3.5 3.5 0 1 0-7 0a3.5 3.5 0 1 0 7 0M5 20.5a7 7 0 0 1 14 0"
    const val Check = "M5 12.5l4.5 4.5L19 7"

    val allPaths: List<String> =
        listOf(
            BackChevron,
            Close,
            Search,
            Calendar,
            Pin,
            Ticket,
            DirectionsArrow,
            Phone,
            Web,
            ExternalLink,
            LowVision,
            Women,
            Check,
        )
}

/** Dark-mode-aware palette fill matching `index.html` `--navy: #4A6AA3` lift. */
internal fun communityAccent(fill: Long, isDark: Boolean): Color = Color(pinColor(fill, isDark))

/** Mirrors web `.ev-cat`: `color-mix(in srgb, var(--c) 45%, var(--bar-text))`. */
internal fun eventCategoryInk(accent: Color, barText: Color): Color = lerp(barText, accent, 0.45f)

/** Mirrors web `.ev-hero` gradient end: `color-mix(in srgb, var(--c) 72%, #000)`. */
internal fun eventHeroEndColor(accent: Color): Color = lerp(Color.Black, accent, 0.72f)

/** Mirrors web `.ev-map-btn:active` / `.pl-go:active`: `color-mix(in srgb, var(--user-blue) 82%, #000)`. */
internal fun pressedPrimaryColor(base: Color): Color = lerp(Color.Black, base, 0.82f)

internal enum class CommunityTransitionKind {
    NONE,
    EVENT_OPEN,
    EVENT_BACK,
    EVENT_SWITCH,
    PLACE_OPEN,
    PLACE_BACK,
    CROSSFADE,
}

internal sealed interface CommunitySheetView {
    val contentKey: String

    data object Loading : CommunitySheetView {
        override val contentKey: String = "loading"
    }

    data object ListView : CommunitySheetView {
        override val contentKey: String = "list"
    }

    data class EventView(val event: CommunityEvent) : CommunitySheetView {
        override val contentKey: String = "event:${event.id}"
    }

    data class PlaceView(val result: Pins.PlaceResult) : CommunitySheetView {
        constructor(pin: Place) : this(Pins.PlaceResult(pin))

        override val contentKey: String = "place:${result.pin.id}"
    }
}

internal fun communityTransitionKind(
    from: CommunitySheetView,
    to: CommunitySheetView,
    reducedMotion: Boolean,
): CommunityTransitionKind {
    if (reducedMotion || from.contentKey == to.contentKey) return CommunityTransitionKind.NONE
    return when {
        from is CommunitySheetView.EventView && to is CommunitySheetView.EventView ->
            CommunityTransitionKind.EVENT_SWITCH
        to is CommunitySheetView.EventView -> CommunityTransitionKind.EVENT_OPEN
        from is CommunitySheetView.EventView -> CommunityTransitionKind.EVENT_BACK
        to is CommunitySheetView.PlaceView -> CommunityTransitionKind.PLACE_OPEN
        from is CommunitySheetView.PlaceView -> CommunityTransitionKind.PLACE_BACK
        else -> CommunityTransitionKind.CROSSFADE
    }
}

/** Dark-mode-aware circular kind badge. */
@Composable
internal fun CommunityKindBadge(kind: EventKind, size: Dp, modifier: Modifier = Modifier) {
    val dark = santiagoColors.isDark
    GlyphBadge(kind.glyph, pinColor(kind.fill, dark), kind.ink, size, modifier)
}

/** Web `.pl-dot` badge using the place's own glyph (falling back to its group's glyph). */
@Composable
internal fun CommunityPlaceDot(
    groupKey: String,
    glyphKey: String,
    size: Dp,
    modifier: Modifier = Modifier,
) {
    val dark = santiagoColors.isDark
    val group = PlaceCatalog.groups.firstOrNull { it.key == groupKey }
    val (fill, ink) = PlaceCatalog.colors[group?.color] ?: (0xFF344D77L to 0xFFFFFFFFL)
    val path = PlaceCatalog.glyphs[glyphKey] ?: group?.let { PlaceCatalog.glyphs[it.glyph] } ?: CommunityGlyphs.Pin
    GlyphBadge(path, pinColor(fill, dark), ink, size, modifier)
}

/** Web `.set-ic` 32×32dp rounded tile with a stroked 20dp SVG glyph. */
@Composable
internal fun CommunityTileBadge(
    glyphPath: String,
    fill: Long,
    ink: Long,
    modifier: Modifier = Modifier,
) {
    val dark = santiagoColors.isDark
    Box(
        modifier = modifier.size(32.dp).clip(RoundedCornerShape(9.dp)).background(communityAccent(fill, dark)),
        contentAlignment = Alignment.Center,
    ) {
        GlyphIcon(
            path = glyphPath,
            tint = Color(ink),
            modifier = Modifier.size(20.dp),
            stroke = 2.1f,
        )
    }
}

/** Web `.ps-btn` / `.set-close` / `.fab.ev-back` circular button with 48dp touch target and press feedback. */
@Composable
internal fun CommunityCircleButton(
    glyphPath: String,
    contentDescriptionText: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    circleSize: Dp = 36.dp,
    iconSize: Dp = 18.dp,
    stroke: Float = 2.4f,
    elevated: Boolean = false,
    mirrorInRtl: Boolean = false,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.92f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "communityCircleScale",
        )
    val restingBg = if (elevated) colors.barBg else colors.settingsFill
    val pressedBg = if (elevated) colors.pressed else colors.rowBg
    val bg by
        animateColorAsState(
            targetValue = if (pressed) pressedBg else restingBg,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "communityCircleBg",
        )
    val iconTint = if (elevated) colors.barText else colors.barSecondary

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
                .semantics { contentDescription = contentDescriptionText },
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            modifier = Modifier.size(circleSize).scale(scale),
            shape = CircleShape,
            color = bg,
            shadowElevation = if (elevated) 6.dp else 0.dp,
        ) {
            Box(contentAlignment = Alignment.Center) {
                GlyphIcon(
                    path = glyphPath,
                    tint = iconTint,
                    modifier = Modifier.size(iconSize).graphicsLayer { if (mirrorInRtl && rtl) scaleX = -1f },
                    stroke = stroke,
                )
            }
        }
    }
}

/** Web `.ev-map-btn` / `.pl-go` full-width primary action button with web `:active` press darkening. */
@Composable
internal fun CommunityPrimaryButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    minHeight: Dp = 50.dp,
    cornerRadius: Dp = 14.dp,
    leadingGlyph: String? = CommunityGlyphs.DirectionsArrow,
    mirrorLeadingInRtl: Boolean = true,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.98f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "communityPrimaryScale",
        )
    val bg by
        animateColorAsState(
            targetValue = if (pressed) pressedPrimaryColor(colors.userBlue) else colors.userBlue,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "communityPrimaryBg",
        )

    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .scale(scale)
                .heightIn(min = minHeight)
                .clip(RoundedCornerShape(cornerRadius))
                .background(bg)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (leadingGlyph != null) {
            GlyphIcon(
                path = leadingGlyph,
                tint = Color.White,
                modifier = Modifier.size(18.dp).graphicsLayer { if (mirrorLeadingInRtl && rtl) scaleX = -1f },
                stroke = 2.2f,
            )
        }
        Text(
            text = label,
            color = Color.White,
            fontSize = 16.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
        )
    }
}

/** Web `.set-link` / `#evOrganizer` plain accent-ink action link with press opacity feedback. */
@Composable
internal fun CommunityTextLink(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    trailingGlyph: String? = null,
    fontSizeSp: Float = 15f,
    fontWeight: FontWeight = FontWeight.SemiBold,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val alpha by
        animateFloatAsState(
            targetValue =
                when {
                    !enabled -> 0.4f
                    pressed -> 0.55f
                    else -> 1f
                },
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "communityLinkAlpha",
        )

    Row(
        modifier =
            modifier
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(10.dp))
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .alpha(alpha)
                .padding(horizontal = 10.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            color = colors.accentInk,
            fontSize = fontSizeSp.sp,
            lineHeight = (fontSizeSp + 4f).sp,
            fontWeight = fontWeight,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
        )
        if (trailingGlyph != null) {
            GlyphIcon(
                path = trailingGlyph,
                tint = colors.accentInk,
                modifier = Modifier.size(16.dp),
                stroke = 2.1f,
            )
        }
    }
}

/** Web-style pill filter chip with stroked glyph badge, press scale, and single-reading semantics. */
@Composable
internal fun CommunityFilterPill(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    leading: (@Composable () -> Unit)? = null,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (enabled) rememberPressScale(interaction, 0.96f) else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "communityPillScale",
        )
    val bg by
        animateColorAsState(
            targetValue =
                when {
                    selected && pressed -> pressedPrimaryColor(colors.userBlue)
                    selected -> colors.userBlue
                    pressed -> colors.settingsFill
                    else -> colors.rowBg
                },
            animationSpec = SantiagoMotion.easeTween(140, reduced),
            label = "communityPillBg",
        )
    val fg = if (selected) Color.White else colors.barText

    Row(
        modifier =
            modifier
                .scale(scale)
                .alpha(if (enabled) 1f else 0.45f)
                .heightIn(min = 40.dp)
                .clip(RoundedCornerShape(20.dp))
                .background(bg)
                .toggleable(
                    value = selected,
                    enabled = enabled,
                    role = Role.Checkbox,
                    interactionSource = interaction,
                    indication = null,
                    onValueChange = { onClick() },
                )
                .semantics { this.selected = selected }
                .padding(start = if (leading != null) 8.dp else 14.dp, end = 14.dp, top = 7.dp, bottom = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        leading?.invoke()
        Text(
            text = label,
            color = fg,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Web `.set-row` switch row with `.set-ic` tile, `SantiagoSwitch`, press highlight, and single TalkBack reading. */
@Composable
internal fun CommunitySwitchRow(
    title: String,
    checked: Boolean,
    glyphPath: String,
    tileFill: Long,
    tileInk: Long,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    note: String? = null,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "communitySwitchRowBg",
        )

    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .background(bg)
                .toggleable(
                    value = checked,
                    role = Role.Switch,
                    interactionSource = interaction,
                    indication = null,
                    onValueChange = onCheckedChange,
                )
                .heightIn(min = 58.dp)
                .padding(horizontal = 16.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        CommunityTileBadge(glyphPath, tileFill, tileInk)
        Column(Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge,
                fontSize = 16.5.sp,
                lineHeight = 21.sp,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (!note.isNullOrBlank()) {
                Text(
                    text = note,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 2.dp),
                )
            }
        }
        SantiagoSwitch(
            checked = checked,
            onCheckedChange = null,
            pressed = pressed,
        )
    }
}

/** Web `.set-head` section heading with `heading()` semantics. */
@Composable
internal fun CommunitySectionHeader(
    text: String,
    modifier: Modifier = Modifier,
) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelLarge,
        fontSize = 13.sp,
        lineHeight = 17.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.25.sp,
        color = santiagoColors.barSecondary,
        modifier = modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 6.dp).semantics { heading() },
    )
}
