package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Locate
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.R
import app.omniroute.santiago.tracking.FollowState
import kotlin.math.abs

/** Pure rule matching src/app/follow-cam.ts showNorth() (line 177). */
internal fun shouldShowNorthButton(
    bearing: Double,
    tilt: Double,
    followingLocked: Boolean,
): Boolean = (abs(bearing) > 0.5 || tilt > 0.5) && !followingLocked

/** Ordered fan-out items for the top-right `•••` menu (index.html lines 2470-2505). */
internal enum class CornerMenuSlot {
    Events,
    Addons,
    Settings,
    Views,
}

internal fun cornerMenuSlots(eventsEnabled: Boolean, placesEnabled: Boolean): List<CornerMenuSlot> = buildList {
    if (eventsEnabled || placesEnabled) add(CornerMenuSlot.Events)
    add(CornerMenuSlot.Addons)
    add(CornerMenuSlot.Settings)
    add(CornerMenuSlot.Views)
}

internal enum class CornerMenuLayoutMode {
    FanOut,
    CompactBelow,
    CompactBeside,
}

internal enum class CollapsedControlsLayout {
    Vertical,
    TwoRows,
    SingleRow,
}

internal fun effectiveControlsHeight(
    room: Int,
    boundedMaxHeight: Dp,
    availableHeight: Dp,
): Dp? = listOfNotNull(
    availableHeight.takeIf { it != Dp.Unspecified && it.value.isFinite() },
    boundedMaxHeight.takeIf { it != Dp.Unspecified && it.value.isFinite() },
    if (room in 1..3) (room * 62).dp else null,
).minOrNull()

internal fun collapsedControlsLayout(
    availableHeight: Dp?,
    showMenu: Boolean,
    showLocate: Boolean,
    showNorth: Boolean,
): CollapsedControlsLayout {
    val count = (if (showMenu) 1 else 0) + (if (showLocate) 1 else 0) + (if (showNorth) 1 else 0)
    if (count <= 1 || availableHeight == null) return CollapsedControlsLayout.Vertical
    val neededHeight = ((count - 1) * 54 + 44).dp
    return when {
        availableHeight >= neededHeight -> CollapsedControlsLayout.Vertical
        availableHeight >= 98.dp && showMenu && showLocate && showNorth -> CollapsedControlsLayout.TwoRows
        else -> CollapsedControlsLayout.SingleRow
    }
}

internal fun cornerMenuLayoutMode(
    availableHeight: Dp?,
    availableWidth: Dp,
    slotCount: Int,
    fontScale: Float,
): CornerMenuLayoutMode {
    val fanOutHeight = (slotCount * 54 + 44).dp
    val wideEnoughForInlinePicker = availableWidth == Dp.Unspecified ||
        availableWidth >= (220f * fontScale.coerceAtLeast(1f) + 102f).dp
    val fitsFanOut = fontScale <= 1.35f &&
        wideEnoughForInlinePicker &&
        (availableHeight == null || availableHeight >= fanOutHeight)
    if (fitsFanOut) return CornerMenuLayoutMode.FanOut
    return if (availableHeight != null && availableHeight < 152.dp) {
        CornerMenuLayoutMode.CompactBeside
    } else {
        CornerMenuLayoutMode.CompactBelow
    }
}

/**
 * Bottom bar entry point matching the web app:
 * - Standard mode (`alternativeSettings == false`): no bottom bar (exact web parity).
 * - Experimental alternative settings mode (`alternativeSettings == true`): the 3-tab floating
 *   pill (`Satellite` | `Maps` + Map Layers popover | `Settings`) with sliding cursor & gestures.
 */
@Composable
internal fun QuickActions(
    model: Planner,
    follow: FollowState?,
    modifier: Modifier = Modifier,
    settingsOpen: Boolean = model.panel == Panel.Settings,
    satelliteLoading: Boolean = false,
    topicsExpanded: Boolean? = null,
    onTopicsExpandedChange: ((Boolean) -> Unit)? = null,
    onPreviewMapView: ((Boolean?) -> Unit)? = null,
    onSettingsReveal: ((Float) -> Unit)? = null,
    onCloseSettings: (() -> Unit)? = null,
) {
    if (!model.settings.prefs.alternativeSettings) return
    MapBottomBar(
        model = model,
        modifier = modifier,
        settingsOpen = settingsOpen,
        satelliteLoading = satelliteLoading,
        topicsExpanded = topicsExpanded,
        onTopicsExpandedChange = onTopicsExpandedChange,
        onPreviewMapView = onPreviewMapView,
        onSettingsReveal = onSettingsReveal,
        onCloseSettings = onCloseSettings,
    )
}

/**
 * Top-right `•••` fan-out menu (`.menu` in index.html lines 208-261 & 2434-2506, src/app/menu.ts).
 *
 * Used in standard mode (`!alternativeSettings`). Main 44dp FAB morphs between three horizontal
 * dots and close X; on ordinary screens, opening fans out 3 or 4 circular 44dp FABs vertically
 * at 54dp spacing (`Events and places` when add-on enabled, `Add-ons`, `Settings`, `Views` +
 * inline `Normal | Satellite` segmented pill). When vertical room, width, or font scale cannot
 * fit the fan-out without clipping or sheet overlap, opens a scrollable menu card instead.
 */
private data class CornerMenuEntry(
    val slot: CornerMenuSlot,
    val labelText: String,
    val accessibilityLabel: String,
    val iconRes: Int,
    val active: Boolean,
    val toggleSelected: Boolean?,
    val stateDesc: String?,
    val onClick: () -> Unit,
)

@Composable
internal fun MapCornerMenu(
    model: Planner,
    expanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    availableHeight: Dp = Dp.Unspecified,
    availableWidth: Dp = Dp.Unspecified,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current
    val isRtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val menuOriginX = if (isRtl) 0f else 1f
    val settings = model.settings
    val eventsEnabled = settings.addons["events"] == true
    val placesEnabled = settings.addons["places"] == true
    val overlayLabel = chromeOverlayLabel(eventsEnabled, placesEnabled)
    val slots = remember(eventsEnabled, placesEnabled) { cornerMenuSlots(eventsEnabled, placesEnabled) }

    var viewsOpen by remember { mutableStateOf(false) }
    LaunchedEffect(expanded) {
        if (!expanded) viewsOpen = false
    }

    val expandedLabel = tr("Expanded")
    val collapsedLabel = tr("Collapsed")
    val entries = slots.map { slot ->
        when (slot) {
            CornerMenuSlot.Events -> {
                val name = overlayLabel ?: "Events and places"
                CornerMenuEntry(
                    slot = slot,
                    labelText = tr(name),
                    accessibilityLabel = tr("Show ${name.lowercase()}"),
                    iconRes = R.drawable.chrome_events,
                    active = settings.overlays,
                    toggleSelected = settings.overlays,
                    stateDesc = null,
                    onClick = {
                        settings.toggleOverlays(!settings.overlays)
                        onExpandedChange(false)
                    },
                )
            }
            CornerMenuSlot.Addons -> {
                val label = tr("Add-ons")
                CornerMenuEntry(
                    slot = slot,
                    labelText = label,
                    accessibilityLabel = label,
                    iconRes = R.drawable.chrome_addons,
                    active = false,
                    toggleSelected = null,
                    stateDesc = null,
                    onClick = {
                        onExpandedChange(false)
                        model.push(Panel.Addons)
                    },
                )
            }
            CornerMenuSlot.Settings -> {
                val label = tr("Settings")
                CornerMenuEntry(
                    slot = slot,
                    labelText = label,
                    accessibilityLabel = label,
                    iconRes = R.drawable.chrome_settings,
                    active = false,
                    toggleSelected = null,
                    stateDesc = null,
                    onClick = {
                        onExpandedChange(false)
                        model.push(Panel.Settings)
                    },
                )
            }
            CornerMenuSlot.Views -> {
                val label = tr("Views")
                CornerMenuEntry(
                    slot = slot,
                    labelText = label,
                    accessibilityLabel = label,
                    iconRes = R.drawable.chrome_views,
                    active = model.satellite,
                    toggleSelected = null,
                    stateDesc = if (viewsOpen) expandedLabel else collapsedLabel,
                    onClick = { viewsOpen = !viewsOpen },
                )
            }
        }
    }

    // Main icon morph animations (.menu-main .ic-dots & .ic-close)
    val dotsAlpha by animateFloatAsState(
        targetValue = if (expanded) 0f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 150),
        label = "menuDotsAlpha",
    )
    val closeAlpha by animateFloatAsState(
        targetValue = if (expanded) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 150),
        label = "menuCloseAlpha",
    )
    val dotsRotation by animateFloatAsState(
        targetValue = if (expanded && !reducedMotion) 90f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
        label = "menuDotsRot",
    )
    val dotsScale by animateFloatAsState(
        targetValue = if (expanded && !reducedMotion) 0.5f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
        label = "menuDotsScale",
    )
    val closeRotation by animateFloatAsState(
        targetValue = if (!expanded && !reducedMotion) -90f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
        label = "menuCloseRot",
    )
    val closeScale by animateFloatAsState(
        targetValue = if (!expanded && !reducedMotion) 0.5f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
        label = "menuCloseScale",
    )

    // Track staggered progress for each of the up-to-4 slots
    val slotProgress = slots.mapIndexed { idx, _ ->
        val staggerMs = if (expanded && !reducedMotion) idx * 20 else 0
        val anim by animateFloatAsState(
            targetValue = if (expanded) 1f else 0f,
            animationSpec = tween(
                durationMillis = when {
                    reducedMotion -> 0
                    expanded -> 300
                    else -> 220
                },
                delayMillis = staggerMs,
                easing = if (expanded) ChromeBounceEasing else ChromeSpringEasing,
            ),
            label = "menuSlot$idx",
        )
        anim
    }
    val slotAlpha = slots.mapIndexed { idx, _ ->
        val staggerMs = if (expanded && !reducedMotion) idx * 20 else 0
        val anim by animateFloatAsState(
            targetValue = if (expanded) 1f else 0f,
            animationSpec = tween(durationMillis = if (reducedMotion) 0 else 150, delayMillis = staggerMs),
            label = "menuSlotAlpha$idx",
        )
        anim
    }

    val viewPickProgress by animateFloatAsState(
        targetValue = if (expanded && viewsOpen) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 220, easing = ChromeSpringEasing),
        label = "viewPickScale",
    )
    val viewPickAlpha by animateFloatAsState(
        targetValue = if (expanded && viewsOpen) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 150),
        label = "viewPickAlpha",
    )

    val compactProgress by animateFloatAsState(
        targetValue = if (expanded) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 220, easing = ChromeSpringEasing),
        label = "compactMenuScale",
    )
    val compactAlpha by animateFloatAsState(
        targetValue = if (expanded) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 150),
        label = "compactMenuAlpha",
    )

    BoxWithConstraints(modifier = modifier, contentAlignment = Alignment.TopEnd) {
        val resolvedHeight = listOfNotNull(
            availableHeight.takeIf { it != Dp.Unspecified && it.value.isFinite() },
            if (constraints.hasBoundedHeight) maxHeight else null,
        ).minOrNull()
        val resolvedWidth = listOfNotNull(
            availableWidth.takeIf { it != Dp.Unspecified && it.value.isFinite() },
            if (constraints.hasBoundedWidth) maxWidth else null,
        ).minOrNull() ?: Dp.Unspecified

        val layoutMode = cornerMenuLayoutMode(
            availableHeight = resolvedHeight,
            availableWidth = resolvedWidth,
            slotCount = entries.size,
            fontScale = density.fontScale,
        )

        if (layoutMode == CornerMenuLayoutMode.FanOut) {
            val anyVisible = expanded || slotProgress.any { it > 0.01f } || slotAlpha.any { it > 0.01f }
            if (anyVisible) {
                Box(
                    modifier = if (!expanded) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier,
                    contentAlignment = Alignment.TopEnd,
                ) {
                    entries.forEachIndexed { idx, entry ->
                        val slotNumber = idx + 1
                        val progress = slotProgress[idx]
                        val alpha = slotAlpha[idx]
                        val dropDp = (slotNumber * 54).dp
                        val dropPx = with(density) { dropDp.toPx() }
                        val translateY = if (reducedMotion) 0f else -(1f - progress) * dropPx
                        val scale = if (reducedMotion) 1f else 0.4f + 0.6f * progress

                        Row(
                            modifier = Modifier
                                .padding(top = dropDp)
                                .graphicsLayer {
                                    this.alpha = alpha.coerceIn(0f, 1f)
                                    translationY = translateY
                                    scaleX = scale
                                    scaleY = scale
                                    transformOrigin = TransformOrigin(menuOriginX, 0.5f)
                                },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (entry.slot == CornerMenuSlot.Views && (viewsOpen || viewPickAlpha > 0.01f)) {
                                // #viewPick: Normal / Satellite segmented pill beside Views button
                                val pickScale = if (reducedMotion) 1f else 0.9f + 0.1f * viewPickProgress
                                Surface(
                                    modifier = Modifier
                                        .padding(end = 10.dp)
                                        .graphicsLayer {
                                            this.alpha = viewPickAlpha
                                            scaleX = pickScale
                                            scaleY = pickScale
                                            transformOrigin = TransformOrigin(menuOriginX, 0.5f)
                                        }
                                        .then(
                                            if (!(expanded && viewsOpen)) {
                                                Modifier.clearAndSetSemantics { hideFromAccessibility() }
                                            } else {
                                                Modifier
                                            },
                                        ),
                                    shape = RoundedCornerShape(22.dp),
                                    color = palette.barBg,
                                    shadowElevation = 6.dp,
                                ) {
                                    Row(
                                        modifier = Modifier.padding(4.dp),
                                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        ViewPickOption(
                                            label = tr("Normal"),
                                            selected = !model.satellite,
                                            enabled = expanded && viewsOpen,
                                            palette = palette,
                                            onClick = {
                                                model.selectMap(false)
                                                onExpandedChange(false)
                                            },
                                        )
                                        ViewPickOption(
                                            label = tr("Satellite"),
                                            selected = model.satellite,
                                            enabled = expanded && viewsOpen,
                                            palette = palette,
                                            onClick = {
                                                model.selectMap(true)
                                                onExpandedChange(false)
                                            },
                                        )
                                        TerrainViewAction(
                                            palette, enabled = expanded && viewsOpen,
                                        ) {
                                            onExpandedChange(false)
                                            model.openTerrain()
                                        }
                                    }
                                }
                            } else if (!(entry.slot == CornerMenuSlot.Views && viewsOpen)) {
                                // .menu-label pill beside the FAB (decorative for TalkBack; FAB carries label)
                                Surface(
                                    modifier = Modifier
                                        .padding(end = 8.dp)
                                        .clip(RoundedCornerShape(16.dp))
                                        .clickable(enabled = expanded, onClick = entry.onClick)
                                        .semantics { hideFromAccessibility() },
                                    shape = RoundedCornerShape(16.dp),
                                    color = palette.barBg,
                                    shadowElevation = 6.dp,
                                ) {
                                    Text(
                                        text = entry.labelText,
                                        color = palette.icon,
                                        fontSize = 14.sp,
                                        lineHeight = 20.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                                    )
                                }
                            }

                            ChromeFab(
                                description = entry.accessibilityLabel,
                                onClick = entry.onClick,
                                modifier = if (entry.stateDesc != null) {
                                    Modifier.semantics { stateDescription = entry.stateDesc }
                                } else {
                                    Modifier
                                },
                                active = entry.active,
                                enabled = expanded,
                                toggleSelected = entry.toggleSelected,
                            ) {
                                Icon(
                                    painter = painterResource(entry.iconRes),
                                    contentDescription = null,
                                    modifier = Modifier.size(22.dp),
                                    tint = LocalContentColor.current,
                                )
                            }
                        }
                    }
                }
            }
        } else {
            val showCompact = expanded || compactAlpha > 0.01f || compactProgress > 0.01f
            if (showCompact) {
                val beside = layoutMode == CornerMenuLayoutMode.CompactBeside
                val cardMaxHeight = if (beside) {
                    (resolvedHeight ?: 140.dp).coerceAtLeast(48.dp)
                } else {
                    resolvedHeight?.let { (it - 52.dp).coerceAtLeast(64.dp) } ?: 430.dp
                }
                val maxCardWidth = if (resolvedWidth != Dp.Unspecified) {
                    (if (beside) resolvedWidth - 54.dp else resolvedWidth).coerceIn(120.dp, 280.dp)
                } else {
                    280.dp
                }
                val minCardWidth = minOf(180.dp, maxCardWidth)
                val cardScale = if (reducedMotion) 1f else 0.94f + 0.06f * compactProgress
                val scrollState = rememberScrollState()
                LaunchedEffect(expanded, viewsOpen, layoutMode, scrollState.maxValue) {
                    if (expanded && viewsOpen) {
                        if (reducedMotion) scrollState.scrollTo(scrollState.maxValue)
                        else scrollState.animateScrollTo(scrollState.maxValue)
                    }
                }

                Surface(
                    modifier = (if (beside) Modifier.padding(end = 54.dp) else Modifier.padding(top = 52.dp))
                        .widthIn(min = minCardWidth, max = maxCardWidth)
                        .heightIn(max = cardMaxHeight)
                        .graphicsLayer {
                            alpha = compactAlpha.coerceIn(0f, 1f)
                            scaleX = cardScale
                            scaleY = cardScale
                            transformOrigin = TransformOrigin(menuOriginX, 0f)
                        }
                        .then(if (!expanded) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier),
                    shape = RoundedCornerShape(22.dp),
                    color = palette.barBg,
                    border = BorderStroke(0.5.dp, palette.hair),
                    shadowElevation = 6.dp,
                ) {
                    Column(
                        modifier = Modifier
                            .verticalScroll(scrollState)
                            .padding(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        entries.forEach { entry ->
                            CompactMenuRow(
                                entry = entry,
                                enabled = expanded,
                                palette = palette,
                            )
                            if (entry.slot == CornerMenuSlot.Views && viewsOpen) {
                                CompactViewPick(
                                    satellite = model.satellite,
                                    enabled = expanded,
                                    stackVertically = density.fontScale > 1.35f || maxCardWidth < 200.dp,
                                    palette = palette,
                                    onSelect = { isSatellite ->
                                        model.selectMap(isSatellite)
                                        onExpandedChange(false)
                                    },
                                )
                                ViewPickOption(
                                    tr("3D terrain"), false, expanded, palette, Modifier.fillMaxWidth(), maxLines = 2,
                                ) {
                                    onExpandedChange(false)
                                    model.openTerrain()
                                }
                            }
                        }
                    }
                }
            }
        }

        // #menuBtn main trigger FAB (••• <-> ×)
        val expansion = if (expanded) expandedLabel else collapsedLabel
        ChromeFab(
            description = tr("More"),
            onClick = { onExpandedChange(!expanded) },
            modifier = Modifier.semantics {
                stateDescription = expansion
            },
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    painter = painterResource(R.drawable.chrome_menu_dots),
                    contentDescription = null,
                    modifier = Modifier
                        .size(22.dp)
                        .graphicsLayer {
                            alpha = dotsAlpha
                            rotationZ = dotsRotation
                            scaleX = dotsScale
                            scaleY = dotsScale
                        },
                    tint = LocalContentColor.current,
                )
                Icon(
                    painter = painterResource(R.drawable.chrome_menu_close),
                    contentDescription = null,
                    modifier = Modifier
                        .size(22.dp)
                        .graphicsLayer {
                            alpha = closeAlpha
                            rotationZ = closeRotation
                            scaleX = closeScale
                            scaleY = closeScale
                        },
                    tint = LocalContentColor.current,
                )
            }
        }
    }
}

@Composable
private fun CompactMenuRow(
    entry: CornerMenuEntry,
    enabled: Boolean,
    palette: ChromePalette,
) {
    val labelDiffers = entry.accessibilityLabel != entry.labelText
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 44.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(if (entry.active) palette.rowBg else Color.Transparent)
            .clickable(enabled = enabled, role = Role.Button, onClick = entry.onClick)
            .semantics(mergeDescendants = true) {
                if (labelDiffers) contentDescription = entry.accessibilityLabel
                if (entry.toggleSelected != null) selected = entry.toggleSelected
                if (entry.stateDesc != null) stateDescription = entry.stateDesc
            }
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier
                .size(30.dp)
                .clip(CircleShape)
                .background(if (entry.active) palette.navy else palette.rowBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painter = painterResource(entry.iconRes),
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = if (entry.active) Color.White else palette.icon,
            )
        }
        Text(
            text = entry.labelText,
            color = palette.barText,
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier
                .weight(1f)
                .then(if (labelDiffers) Modifier.semantics { hideFromAccessibility() } else Modifier),
        )
    }
}

@Composable
private fun CompactViewPick(
    satellite: Boolean,
    enabled: Boolean,
    stackVertically: Boolean,
    palette: ChromePalette,
    onSelect: (Boolean) -> Unit,
) {
    Surface(
        modifier = Modifier.fillMaxWidth().padding(top = 2.dp),
        shape = RoundedCornerShape(18.dp),
        color = palette.rowBg,
    ) {
        if (stackVertically) {
            Column(
                modifier = Modifier.fillMaxWidth().padding(4.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                ViewPickOption(
                    label = tr("Normal"),
                    selected = !satellite,
                    enabled = enabled,
                    palette = palette,
                    modifier = Modifier.fillMaxWidth(),
                    maxLines = 2,
                    onClick = { onSelect(false) },
                )
                ViewPickOption(
                    label = tr("Satellite"),
                    selected = satellite,
                    enabled = enabled,
                    palette = palette,
                    modifier = Modifier.fillMaxWidth(),
                    maxLines = 2,
                    onClick = { onSelect(true) },
                )
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth().padding(4.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    ViewPickOption(
                        label = tr("Normal"),
                        selected = !satellite,
                        enabled = enabled,
                        palette = palette,
                        modifier = Modifier.fillMaxWidth(),
                        maxLines = 2,
                        onClick = { onSelect(false) },
                    )
                }
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    ViewPickOption(
                        label = tr("Satellite"),
                        selected = satellite,
                        enabled = enabled,
                        palette = palette,
                        modifier = Modifier.fillMaxWidth(),
                        maxLines = 2,
                        onClick = { onSelect(true) },
                    )
                }
            }
        }
    }
}

@Composable
private fun ViewPickOption(
    label: String,
    selected: Boolean,
    enabled: Boolean,
    palette: ChromePalette,
    modifier: Modifier = Modifier,
    maxLines: Int = 1,
    onClick: () -> Unit,
) {
    val bg by animateColorAsState(
        targetValue = if (selected) palette.navy else Color.Transparent,
        animationSpec = tween(180),
        label = "viewPickBg",
    )
    val fg by animateColorAsState(
        targetValue = if (selected) Color.White else palette.icon,
        animationSpec = tween(180),
        label = "viewPickFg",
    )
    Box(
        modifier = modifier
            .heightIn(min = 36.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(bg)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 8.dp)
            .semantics { this.selected = selected },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            color = fg,
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = maxLines,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Open measured terrain from either view picker without adding a permanent map control. */
@Composable
internal fun TerrainViewAction(
    palette: ChromePalette,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val label = tr("3D terrain")
    Box(
        modifier = modifier
            .widthIn(min = 44.dp)
            .heightIn(min = 44.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label }
            .padding(horizontal = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            "3D", color = palette.accentInk, fontWeight = FontWeight.Bold,
            fontSize = 15.sp, maxLines = 1, modifier = Modifier.clearAndSetSemantics {},
        )
    }
}

/** Exact web `#locateBtn` (44dp circle, paper-plane arrow SVG, filled accentInk when centered, pulsing while busy). */
@Composable
internal fun MapLocateButton(
    model: Planner,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val busy = model.waitingFor == Locate.Center
    val busyAlpha = if (busy && !reducedMotion) {
        val infinite = rememberInfiniteTransition(label = "locateWait")
        val a by infinite.animateFloat(
            initialValue = 1f,
            targetValue = 0.35f,
            animationSpec = infiniteRepeatable(tween(1000), RepeatMode.Reverse),
            label = "locateBusyAlpha",
        )
        a
    } else 1f

    val waiting = tr("Waiting for your location")
    ChromeFab(
        description = tr("Show my location"),
        onClick = { model.locate(Locate.Center) },
        modifier = modifier.semantics {
            if (busy) stateDescription = waiting
        },
        enabled = enabled,
        toggleSelected = model.lockPosition,
        contentColorOverride = if (model.lockPosition) palette.accentInk else palette.icon,
    ) {
        Icon(
            painter = painterResource(
                if (model.lockPosition) R.drawable.chrome_locate_on else R.drawable.chrome_locate,
            ),
            contentDescription = null,
            modifier = Modifier
                .size(22.dp)
                .alpha(busyAlpha),
            tint = LocalContentColor.current,
        )
    }
}

/** Exact web `#northBtn` (44dp circle, two-tone red/grey compass needle rotated `-bearing`, resets bearing + pitch). */
@Composable
internal fun MapNorthButton(
    model: Planner,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val palette = chromePalette()
    ChromeFab(
        description = tr("Turn the map north up"),
        onClick = {
            model.faceForward = false
            model.move(direction = 0.0, pitch = 0.0)
        },
        modifier = modifier,
        enabled = enabled,
    ) {
        NorthNeedleIcon(bearing = model.bearing, palette = palette)
    }
}

/**
 * Right-hand map controls matching web `.menu` (standard mode) + `.locate-btn` + `.north-btn`
 * (index.html lines 208-261, 888-905, 2434-2514).
 *
 * All controls are 44dp circular FABs spaced 54dp vertically (10dp gap).
 * - Standard mode (`!alternativeSettings`): `•••` fan-out menu at y=0, `Locate` at y=54dp, `North` at y=108dp.
 *   Opening the `•••` menu fades `Locate` and `North` out while the fan-out items occupy those slots.
 * - Alternative settings mode (`alternativeSettings`): `•••` moves to the bottom bar, leaving `Locate`
 *   at y=0 and `North` at y=54dp.
 */
@Composable
internal fun MapButtons(
    model: Planner,
    modifier: Modifier = Modifier,
    room: Int = 4,
    menuExpanded: Boolean? = null,
    onMenuExpandedChange: ((Boolean) -> Unit)? = null,
    showMenuButton: Boolean = true,
    availableHeight: Dp = Dp.Unspecified,
) {
    if (room <= 0) return
    if (availableHeight != Dp.Unspecified && availableHeight <= 0.dp) return
    val reducedMotion = rememberReducedMotion()
    val altBar = model.settings.prefs.alternativeSettings
    val showCornerMenu = showMenuButton && !altBar
    val following = model.panel == Panel.FollowRide

    var localMenuExpanded by remember { mutableStateOf(false) }
    LaunchedEffect(altBar, model.panel) {
        if (altBar || model.panel != null) {
            localMenuExpanded = false
            onMenuExpandedChange?.invoke(false)
        }
    }
    val expanded = if (showCornerMenu) (menuExpanded ?: localMenuExpanded) else false
    fun setExpanded(next: Boolean) {
        localMenuExpanded = next
        onMenuExpandedChange?.invoke(next)
    }
    BackHandler(enabled = expanded) { setExpanded(false) }

    val controlsAlpha by animateFloatAsState(
        targetValue = if (expanded) 0f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 150),
        label = "mapControlsFade",
    )

    val showLocate = !following
    val showNorth = shouldShowNorthButton(
        bearing = model.bearing,
        tilt = model.tilt,
        followingLocked = following && model.lockPosition,
    )

    BoxWithConstraints(modifier = modifier, contentAlignment = Alignment.TopEnd) {
        val boundedHeight = if (constraints.hasBoundedHeight) maxHeight else Dp.Unspecified
        val boundedWidth = if (constraints.hasBoundedWidth) maxWidth else Dp.Unspecified
        val effectiveHeight = effectiveControlsHeight(room, boundedHeight, availableHeight)
        val collapsedLayout = collapsedControlsLayout(
            availableHeight = effectiveHeight,
            showMenu = showCornerMenu,
            showLocate = showLocate,
            showNorth = showNorth,
        )

        if (controlsAlpha > 0.01f && (showLocate || showNorth)) {
            val controlsModifier = Modifier
                .graphicsLayer { alpha = controlsAlpha }
                .then(if (expanded) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)

            when (collapsedLayout) {
                CollapsedControlsLayout.Vertical -> {
                    val locateTop = if (showCornerMenu) 54.dp else 0.dp
                    val northTop = locateTop + if (showLocate) 54.dp else 0.dp
                    if (showLocate) {
                        Box(Modifier.padding(top = locateTop).then(controlsModifier)) {
                            MapLocateButton(model = model, enabled = !expanded)
                        }
                    }
                    if (showNorth) {
                        Box(Modifier.padding(top = northTop).then(controlsModifier)) {
                            MapNorthButton(model = model, enabled = !expanded)
                        }
                    }
                }
                CollapsedControlsLayout.TwoRows -> {
                    Row(
                        modifier = Modifier.padding(top = 54.dp).then(controlsModifier),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (showNorth) MapNorthButton(model = model, enabled = !expanded)
                        if (showLocate) MapLocateButton(model = model, enabled = !expanded)
                    }
                }
                CollapsedControlsLayout.SingleRow -> {
                    Row(
                        modifier = Modifier
                            .padding(end = if (showCornerMenu) 54.dp else 0.dp)
                            .then(controlsModifier),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (showNorth) MapNorthButton(model = model, enabled = !expanded)
                        if (showLocate) MapLocateButton(model = model, enabled = !expanded)
                    }
                }
            }
        }
        if (showCornerMenu) {
            MapCornerMenu(
                model = model,
                expanded = expanded,
                onExpandedChange = ::setExpanded,
                availableHeight = effectiveHeight ?: Dp.Unspecified,
                availableWidth = boundedWidth,
            )
        }
    }
}

/**
 * Fallback Menu sheet kept for `Panel.Menu` compatibility in `Santiago.kt`.
 * Mirrors the web menu & map layers controls cleanly using the web chrome palette & icons.
 */
@Composable
internal fun Menu(model: Planner, modifier: Modifier = Modifier) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val settings = model.settings
    val prefs = settings.prefs
    val eventsEnabled = settings.addons["events"] == true
    val placesEnabled = settings.addons["places"] == true
    val overlayLabel = chromeOverlayLabel(eventsEnabled, placesEnabled)
    fun open(sheet: Panel) {
        model.back()
        model.push(sheet)
    }

    Column(modifier) {
        TopBar(tr("Map layers"), { model.back() }, true) {
            val settingsTitle = tr("Settings")
            Box(
                modifier = Modifier
                    .size(44.dp)
                    .clip(RoundedCornerShape(22.dp))
                    .clickable(role = Role.Button) { open(Panel.Settings) }
                    .semantics { contentDescription = settingsTitle },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painter = painterResource(R.drawable.chrome_settings),
                    contentDescription = null,
                    modifier = Modifier.size(22.dp),
                    tint = palette.icon,
                )
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp)) {
            // Normal / Satellite view picker
            Surface(
                modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp),
                shape = RoundedCornerShape(22.dp),
                color = palette.rowBg,
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(4.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        ViewPickOption(tr("Normal"), !model.satellite, true, palette, Modifier.fillMaxWidth()) {
                            model.selectMap(false)
                        }
                    }
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        ViewPickOption(tr("Satellite"), model.satellite, true, palette, Modifier.fillMaxWidth()) {
                            model.selectMap(true)
                        }
                    }
                }
            }

            if (overlayLabel != null) {
                MenuToggleRow(
                    label = tr(overlayLabel),
                    checked = settings.overlays,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    iconBg = palette.rose,
                    iconRes = R.drawable.chrome_events,
                    onToggle = { settings.toggleOverlays(!settings.overlays) },
                )
            }
            MenuToggleRow(
                label = tr("Live vehicles"),
                checked = prefs.liveVehicles,
                palette = palette,
                reducedMotion = reducedMotion,
                iconBg = palette.navy,
                iconRes = R.drawable.chrome_topic_vehicles,
                onToggle = { settings.update(prefs.copy(liveVehicles = !prefs.liveVehicles)) },
            )
            if (settings.addons["station-3d"] == true) {
                MenuToggleRow(
                    label = tr("3D stations when tilted"),
                    checked = prefs.stations3dMap,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    iconBg = palette.navy,
                    iconRes = R.drawable.chrome_topic_stations3d,
                    onToggle = { settings.update(prefs.copy(stations3dMap = !prefs.stations3dMap)) },
                )
            }
            MenuToggleRow(
                label = tr("Buildings in 3D"),
                checked = prefs.buildings3d,
                palette = palette,
                reducedMotion = reducedMotion,
                iconBg = palette.navy,
                iconRes = R.drawable.chrome_topic_buildings3d,
                onToggle = { settings.update(prefs.copy(buildings3d = !prefs.buildings3d)) },
            )

            HorizontalDivider(Modifier.padding(vertical = 8.dp), color = palette.hair)

            MenuActionRow(
                label = tr("Add-ons"),
                palette = palette,
                iconBg = palette.rose,
                iconRes = R.drawable.chrome_addons,
                onClick = { open(Panel.Addons) },
            )
            MenuActionRow(
                label = tr("Settings"),
                palette = palette,
                iconBg = palette.navy,
                iconRes = R.drawable.chrome_settings,
                onClick = { open(Panel.Settings) },
            )
            Spacer(Modifier.height(12.dp))
        }
    }
}

@Composable
private fun MenuToggleRow(
    label: String,
    checked: Boolean,
    palette: ChromePalette,
    reducedMotion: Boolean,
    iconBg: Color,
    iconRes: Int,
    onToggle: () -> Unit,
) {
    val status = if (checked) tr("On") else tr("Off")
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 50.dp)
            .clip(RoundedCornerShape(17.dp))
            .toggleable(value = checked, role = Role.Switch, onValueChange = { onToggle() })
            .semantics { stateDescription = status }
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        TopicIconTile(iconBg) {
            Icon(
                painter = painterResource(iconRes),
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = Color.White,
            )
        }
        Text(
            text = label,
            color = palette.barText,
            fontSize = 15.sp,
            modifier = Modifier.weight(1f),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.width(2.dp))
        ChromeSwitch(checked = checked, palette = palette, reducedMotion = reducedMotion)
    }
}

@Composable
private fun MenuActionRow(
    label: String,
    palette: ChromePalette,
    iconBg: Color,
    iconRes: Int,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 50.dp)
            .clip(RoundedCornerShape(17.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        TopicIconTile(iconBg) {
            Icon(
                painter = painterResource(iconRes),
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = Color.White,
            )
        }
        Text(
            text = label,
            color = palette.barText,
            fontSize = 15.sp,
            fontWeight = FontWeight.Medium,
            modifier = Modifier.weight(1f),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
