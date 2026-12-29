package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.DirectionsTransit
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.rounded.StarOutline
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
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
import app.omniroute.santiago.map.levels.LevelPickerState
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.glass.AnalyticalSpring
import app.omniroute.santiago.ui.glass.GlassSprings
import app.omniroute.santiago.ui.glass.glassPressScale
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import app.omniroute.santiago.ui.glass.pressContactEnvelope
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** Pure rule matching apps/web/src/app/follow-cam.ts showNorth() (line 177). */
internal fun shouldShowNorthButton(
    bearing: Double,
    tilt: Double,
    followingLocked: Boolean,
): Boolean = (abs(bearing) > 0.5 || tilt > 0.5) && !followingLocked

/** Ordered fan-out items for the top-right `•••` menu (index.html lines 2470-2505). */
internal enum class CornerMenuSlot {
    Nearby,
    Saved,
    Now,
    Explore,
    Events,
    Addons,
    Settings,
    Views,
}

/**
 * Saved places and nearby departures sit closest to the trigger so they are two taps from the home map (`•••` then the
 * entry). The count of favourites never changes the menu's height.
 */
internal fun cornerMenuSlots(eventsEnabled: Boolean, placesEnabled: Boolean): List<CornerMenuSlot> = buildList {
    add(CornerMenuSlot.Nearby)
    add(CornerMenuSlot.Saved)
    add(CornerMenuSlot.Now)
    add(CornerMenuSlot.Explore)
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
): Dp? =
    listOfNotNull(
            availableHeight.takeIf { it != Dp.Unspecified && it.value.isFinite() },
            boundedMaxHeight.takeIf { it != Dp.Unspecified && it.value.isFinite() },
            if (room in 1..3) (room * 62).dp else null,
        )
        .minOrNull()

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

/** Saved count shown beside the Saved entry: hidden at 0, capped so it never widens the menu. */
internal fun savedCountBadge(count: Int): String? =
    when {
        count <= 0 -> null
        count > 99 -> "99+"
        else -> count.toString()
    }

/**
 * With liquid glass on, every fan-out FAB and label would be its own GL region (up to 12). Use the single-card layout
 * instead so the open menu costs one region.
 */
internal fun cornerMenuLayoutMode(
    availableHeight: Dp?,
    availableWidth: Dp,
    slotCount: Int,
    fontScale: Float,
    glass: Boolean = false,
): CornerMenuLayoutMode {
    val fanOutHeight = (slotCount * 54 + 44).dp
    val wideEnoughForInlinePicker =
        availableWidth == Dp.Unspecified || availableWidth >= (220f * fontScale.coerceAtLeast(1f) + 102f).dp
    val fitsFanOut =
        !glass &&
            fontScale <= 1.35f &&
            wideEnoughForInlinePicker &&
            (availableHeight == null || availableHeight >= fanOutHeight)
    if (fitsFanOut) return CornerMenuLayoutMode.FanOut
    return if (availableHeight != null && availableHeight < 152.dp) {
        CornerMenuLayoutMode.CompactBeside
    } else {
        CornerMenuLayoutMode.CompactBelow
    }
}

/** Opening lifts a touch past the slot, closing does not. A spring keeps its velocity when a tap turns it round. */
private val CornerMenuOpenSpring = spring<Float>(dampingRatio = 0.8f, stiffness = 500f, visibilityThreshold = 0.001f)
private val CornerMenuCloseSpring = spring<Float>(dampingRatio = 1f, stiffness = 800f, visibilityThreshold = 0.001f)

/** At or below this the menu has left and is taken out of composition. */
private const val CORNER_MENU_GONE = 0.01f

/** From here the menu counts as open: the controls under it are gone and its glass may go live. */
private const val CORNER_MENU_SETTLED = 0.99f

/** The Views picker never starts or ends invisible, so trading places with the label leaves no blank frame. */
private const val CORNER_VIEW_PICK_MIN_ALPHA = 0.35f

/**
 * The one progression of the corner menu, 0 closed to 1 open. Entries, card, trigger icon and the controls it covers
 * all follow it, so a tap mid-way turns the whole picture round from where it stands. Read it while drawing.
 */
@Composable
internal fun rememberCornerMenuProgress(expanded: Boolean, reducedMotion: Boolean): State<Float> =
    animateFloatAsState(
        targetValue = if (expanded) 1f else 0f,
        animationSpec =
            when {
                reducedMotion -> snap()
                expanded -> CornerMenuOpenSpring
                else -> CornerMenuCloseSpring
            },
        label = "cornerMenu",
    )

/**
 * Progression of fan-out slot [index]. Farther slots trail by a curve instead of a delay, so every slot moves on the
 * same frame as the menu in both directions. Above 1 (the opening lift) all slots share the raw value.
 */
internal fun cornerMenuItemProgress(menu: Float, index: Int): Float =
    when {
        menu <= 0f -> 0f
        menu >= 1f -> menu
        else -> menu.pow(1f + index * 0.12f)
    }

/** Entries are solid well before they arrive, so their ink stays readable for most of the way. */
internal fun cornerMenuItemAlpha(item: Float): Float = (item / 0.6f).coerceIn(0f, 1f)

/**
 * Bottom bar entry point matching the web app:
 * - Standard mode (`alternativeSettings == false`): no bottom bar (exact web parity).
 * - Experimental alternative settings mode (`alternativeSettings == true`): the 3-tab floating pill (`Satellite` |
 *   `Maps` + Map Layers popover | `Settings`) with sliding cursor & gestures.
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
 * Used in standard mode (`!alternativeSettings`). Main 44dp FAB morphs between three horizontal dots and close X; on
 * ordinary screens, opening fans out 3 or 4 circular 44dp FABs vertically at 54dp spacing (`Events and places` when
 * add-on enabled, `Add-ons`, `Settings`, `Views` + inline `Normal | Satellite` segmented pill). When vertical room,
 * width, or font scale cannot fit the fan-out without clipping or sheet overlap, opens a scrollable menu card instead.
 */
private data class CornerMenuEntry(
    val slot: CornerMenuSlot,
    val labelText: String,
    val accessibilityLabel: String,
    val iconRes: Int = 0,
    val active: Boolean,
    val toggleSelected: Boolean?,
    val stateDesc: String?,
    val onClick: () -> Unit,
    val vector: ImageVector? = null,
    val badge: String? = null,
)

@Composable
private fun EntryIcon(entry: CornerMenuEntry, size: Dp, tint: Color) {
    val vector = entry.vector
    if (vector != null) {
        Icon(imageVector = vector, contentDescription = null, modifier = Modifier.size(size), tint = tint)
    } else {
        Icon(
            painter = painterResource(entry.iconRes),
            contentDescription = null,
            modifier = Modifier.size(size),
            tint = tint,
        )
    }
}

@Composable
internal fun MapCornerMenu(
    model: Planner,
    expanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    availableHeight: Dp = Dp.Unspecified,
    availableWidth: Dp = Dp.Unspecified,
    progress: State<Float> = rememberCornerMenuProgress(expanded, rememberReducedMotion()),
    liveBackdrop: Boolean = true,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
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
    // Threshold crossings are all that composition hears of the progression.
    val menuPresent by remember(progress) { derivedStateOf { progress.value > CORNER_MENU_GONE } }
    val menuSettled by remember(progress) { derivedStateOf { progress.value >= CORNER_MENU_SETTLED } }
    // Views folds away only once the menu has left: folding it earlier would pop the fading menu.
    val menuGone = !expanded && !menuPresent
    LaunchedEffect(menuGone) {
        if (menuGone) viewsOpen = false
    }

    val expandedLabel = tr("Expanded")
    val collapsedLabel = tr("Collapsed")
    val savedCount = model.library.places.size
    val entries = slots.map { slot ->
        fun page(label: String, icon: ImageVector? = null, res: Int = 0, panel: () -> Panel) =
            CornerMenuEntry(
                slot = slot,
                labelText = label,
                accessibilityLabel = label,
                iconRes = res,
                vector = icon,
                active = false,
                toggleSelected = null,
                stateDesc = null,
                onClick = {
                    onExpandedChange(false)
                    model.push(panel())
                },
            )

        when (slot) {
            CornerMenuSlot.Nearby -> {
                val label = tr("Nearby departures")
                CornerMenuEntry(
                    slot = slot,
                    labelText = label,
                    accessibilityLabel = label,
                    vector = Icons.Outlined.DirectionsTransit,
                    active = false,
                    toggleSelected = null,
                    stateDesc = null,
                    onClick = {
                        onExpandedChange(false)
                        model.launchDepartures()
                    },
                )
            }
            CornerMenuSlot.Saved -> {
                val label = tr("Saved")
                CornerMenuEntry(
                    slot = slot,
                    labelText = label,
                    accessibilityLabel = label,
                    vector = Icons.Rounded.StarOutline,
                    active = false,
                    toggleSelected = null,
                    stateDesc = savedStateDescription(savedCount, tr("Saved places: {1}")),
                    badge = savedCountBadge(savedCount),
                    onClick = {
                        onExpandedChange(false)
                        model.push(Panel.Saved)
                    },
                )
            }
            CornerMenuSlot.Now -> page(tr("Now"), Icons.Outlined.Schedule) { Panel.Now }
            CornerMenuSlot.Explore -> page(tr("Explore"), Icons.Outlined.Explore) { Panel.Explore() }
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
            CornerMenuSlot.Addons -> page(tr("Add-ons"), res = R.drawable.chrome_addons) { Panel.Addons }
            CornerMenuSlot.Settings -> page(tr("Settings"), res = R.drawable.chrome_settings) { Panel.Settings }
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

    // The Views picker has a short progression of its own, reset without motion once the menu has left.
    val pick =
        animateFloatAsState(
            targetValue = if (viewsOpen) 1f else 0f,
            animationSpec = if (reducedMotion || !expanded) snap() else CornerMenuCloseSpring,
            label = "viewPick",
        )
    // The folding picker hands back to its label early: at its alpha floor a long tail would read as a ghost.
    val pickPresent by remember(pick) { derivedStateOf { pick.value > 0.1f } }
    fun GraphicsLayerScope.viewPickLayer() {
        alpha = CORNER_VIEW_PICK_MIN_ALPHA + (1f - CORNER_VIEW_PICK_MIN_ALPHA) * pick.value.coerceIn(0f, 1f)
        compositingStrategy = CompositingStrategy.ModulateAlpha
    }

    BoxWithConstraints(modifier = modifier, contentAlignment = Alignment.TopEnd) {
        val resolvedHeight =
            listOfNotNull(
                    availableHeight.takeIf { it != Dp.Unspecified && it.value.isFinite() },
                    if (constraints.hasBoundedHeight) maxHeight else null,
                )
                .minOrNull()
        val resolvedWidth =
            listOfNotNull(
                    availableWidth.takeIf { it != Dp.Unspecified && it.value.isFinite() },
                    if (constraints.hasBoundedWidth) maxWidth else null,
                )
                .minOrNull() ?: Dp.Unspecified

        val layoutMode =
            cornerMenuLayoutMode(
                availableHeight = resolvedHeight,
                availableWidth = resolvedWidth,
                slotCount = entries.size,
                fontScale = density.fontScale,
                glass = glass,
            )

        if (layoutMode == CornerMenuLayoutMode.FanOut) {
            if (expanded || menuPresent) {
                Box(
                    modifier = if (!expanded) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier,
                    contentAlignment = Alignment.TopEnd,
                ) {
                    entries.forEachIndexed { idx, entry ->
                        val dropDp = ((idx + 1) * 54).dp

                        Row(
                            modifier =
                                Modifier.padding(top = dropDp).graphicsLayer {
                                    val item = cornerMenuItemProgress(progress.value, idx)
                                    alpha = cornerMenuItemAlpha(item)
                                    if (!reducedMotion) {
                                        translationY = -(1f - item) * dropDp.toPx()
                                        scaleX = 0.4f + 0.6f * item
                                        scaleY = scaleX
                                    }
                                    transformOrigin = TransformOrigin(menuOriginX, 0.5f)
                                    compositingStrategy = CompositingStrategy.ModulateAlpha
                                },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (entry.slot == CornerMenuSlot.Views && (viewsOpen || pickPresent)) {
                                // #viewPick: Normal / Satellite segmented pill beside Views button
                                Surface(
                                    modifier =
                                        Modifier.padding(end = 10.dp)
                                            .graphicsLayer {
                                                viewPickLayer()
                                                if (!reducedMotion) {
                                                    scaleX = 0.9f + 0.1f * pick.value.coerceIn(0f, 1f)
                                                    scaleY = scaleX
                                                }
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
                                    border = BorderStroke(0.5.dp, palette.hair),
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
                                            palette,
                                            enabled = expanded && viewsOpen,
                                        ) {
                                            onExpandedChange(false)
                                            model.openTerrain()
                                        }
                                        Stations3dViewAction(
                                            palette,
                                            enabled = expanded && viewsOpen,
                                        ) {
                                            onExpandedChange(false)
                                            model.push(Panel.Stations3d)
                                        }
                                    }
                                }
                            } else {
                                // .menu-label pill beside the FAB (decorative for TalkBack; FAB carries label)
                                Surface(
                                    modifier =
                                        Modifier.padding(end = 8.dp)
                                            .then(
                                                if (resolvedWidth != Dp.Unspecified) {
                                                    Modifier.widthIn(
                                                        max = (resolvedWidth - 52.dp).coerceAtLeast(100.dp),
                                                    )
                                                } else {
                                                    Modifier
                                                },
                                            ),
                                    shape = RoundedCornerShape(16.dp),
                                    color = palette.barBg,
                                    border = BorderStroke(0.5.dp, palette.hair),
                                    shadowElevation = 6.dp,
                                ) {
                                    Text(
                                        text =
                                            if (entry.badge != null) "${entry.labelText} · ${entry.badge}"
                                            else entry.labelText,
                                        color = palette.barText,
                                        fontSize = 14.sp,
                                        lineHeight = 20.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier =
                                            Modifier.clickable(enabled = expanded, onClick = entry.onClick)
                                                .semantics { hideFromAccessibility() }
                                                .padding(horizontal = 12.dp, vertical = 6.dp),
                                    )
                                }
                            }

                            MapFab(
                                description = entry.accessibilityLabel,
                                onClick = entry.onClick,
                                modifier =
                                    if (entry.stateDesc != null) {
                                        Modifier.semantics { stateDescription = entry.stateDesc }
                                    } else {
                                        Modifier
                                    },
                                active = entry.active,
                                enabled = expanded,
                                toggleSelected = entry.toggleSelected,
                            ) {
                                EntryIcon(entry, 22.dp, LocalContentColor.current)
                            }
                        }
                    }
                }
            }
        } else {
            if (expanded || menuPresent) {
                val beside = layoutMode == CornerMenuLayoutMode.CompactBeside
                val cardMaxHeight =
                    if (beside) {
                        (resolvedHeight ?: 140.dp).coerceAtLeast(48.dp)
                    } else {
                        resolvedHeight?.let { (it - 52.dp).coerceAtLeast(64.dp) } ?: 430.dp
                    }
                val maxCardWidth =
                    if (resolvedWidth != Dp.Unspecified) {
                        (if (beside) resolvedWidth - 54.dp else resolvedWidth).coerceIn(120.dp, 280.dp)
                    } else {
                        280.dp
                    }
                val minCardWidth = minOf(180.dp, maxCardWidth)
                val scrollState = rememberScrollState()
                LaunchedEffect(expanded, viewsOpen, layoutMode, scrollState.maxValue) {
                    if (expanded && viewsOpen) {
                        if (reducedMotion) scrollState.scrollTo(scrollState.maxValue)
                        else scrollState.animateScrollTo(scrollState.maxValue)
                    }
                }

                Surface(
                    modifier =
                        (if (beside) Modifier.padding(end = 54.dp) else Modifier.padding(top = 52.dp))
                            .widthIn(min = minCardWidth, max = maxCardWidth)
                            .heightIn(max = cardMaxHeight)
                            .graphicsLayer {
                                val menu = progress.value
                                alpha = (menu / 0.7f).coerceIn(0f, 1f)
                                if (!reducedMotion) {
                                    scaleX = 0.94f + 0.06f * menu.coerceIn(0f, 1f)
                                    scaleY = scaleX
                                }
                                transformOrigin = TransformOrigin(menuOriginX, 0f)
                                compositingStrategy = CompositingStrategy.ModulateAlpha
                            }
                            .then(
                                if (glass) {
                                    // A snapshot backdrop while the card scales or fades; live only once settled.
                                    Modifier.liquidGlassSurface(
                                        GlassKind.CARD,
                                        22.dp,
                                        liveBackdrop = expanded && menuSettled,
                                    )
                                } else Modifier,
                            )
                            .then(
                                if (!expanded) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier,
                            ),
                    shape = RoundedCornerShape(22.dp),
                    color = if (glass) Color.Transparent else palette.barBg,
                    contentColor = palette.barText,
                    border = if (glass) null else BorderStroke(0.5.dp, palette.hair),
                    shadowElevation = if (glass) 0.dp else 6.dp,
                ) {
                    Column(
                        modifier = Modifier.verticalScroll(scrollState).padding(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        entries.forEach { entry ->
                            CompactMenuRow(
                                entry = entry,
                                enabled = expanded,
                                palette = palette,
                            )
                            if (entry.slot == CornerMenuSlot.Views && viewsOpen) {
                                val pickFade = Modifier.graphicsLayer { viewPickLayer() }
                                CompactViewPick(
                                    modifier = pickFade,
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
                                    tr("3D terrain"),
                                    false,
                                    expanded,
                                    palette,
                                    pickFade.fillMaxWidth(),
                                    maxLines = 2,
                                    minHeight = 48.dp,
                                ) {
                                    onExpandedChange(false)
                                    model.openTerrain()
                                }
                                ViewPickOption(
                                    tr("Stations in 3D"),
                                    false,
                                    expanded,
                                    palette,
                                    pickFade.fillMaxWidth(),
                                    maxLines = 2,
                                    minHeight = 48.dp,
                                ) {
                                    onExpandedChange(false)
                                    model.push(Panel.Stations3d)
                                }
                            }
                        }
                    }
                }
            }
        }

        // #menuBtn main trigger FAB (••• <-> ×)
        val expansion = if (expanded) expandedLabel else collapsedLabel
        MapFab(
            description = tr("More"),
            onClick = { onExpandedChange(!expanded) },
            modifier =
                Modifier.semantics {
                    stateDescription = expansion
                },
            liveBackdrop = liveBackdrop,
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    painter = painterResource(R.drawable.chrome_menu_dots),
                    contentDescription = null,
                    modifier =
                        Modifier.size(22.dp).graphicsLayer {
                            val menu = progress.value.coerceIn(0f, 1f)
                            alpha = 1f - menu
                            if (!reducedMotion) {
                                rotationZ = 90f * menu
                                scaleX = 1f - 0.5f * menu
                                scaleY = scaleX
                            }
                        },
                    tint = LocalContentColor.current,
                )
                Icon(
                    painter = painterResource(R.drawable.chrome_menu_close),
                    contentDescription = null,
                    modifier =
                        Modifier.size(22.dp).graphicsLayer {
                            val menu = progress.value.coerceIn(0f, 1f)
                            alpha = menu
                            if (!reducedMotion) {
                                rotationZ = -90f * (1f - menu)
                                scaleX = 0.5f + 0.5f * menu
                                scaleY = scaleX
                            }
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
        modifier =
            Modifier.fillMaxWidth()
                .heightIn(min = 48.dp)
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
            modifier =
                Modifier.size(30.dp).clip(CircleShape).background(if (entry.active) palette.navy else palette.rowBg),
            contentAlignment = Alignment.Center,
        ) {
            EntryIcon(entry, 18.dp, if (entry.active) Color.White else palette.icon)
        }
        Text(
            text = entry.labelText,
            color = palette.barText,
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
            modifier =
                Modifier.weight(1f)
                    .then(if (labelDiffers) Modifier.semantics { hideFromAccessibility() } else Modifier),
        )
        if (entry.badge != null) {
            // The count is already in the row's state description; keep TalkBack from reading it twice.
            Text(
                text = entry.badge,
                color = palette.barSecondary,
                fontSize = 13.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                modifier = Modifier.clearAndSetSemantics {},
            )
        }
    }
}

@Composable
private fun CompactViewPick(
    satellite: Boolean,
    enabled: Boolean,
    stackVertically: Boolean,
    palette: ChromePalette,
    onSelect: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier.fillMaxWidth().padding(top = 2.dp),
        shape = RoundedCornerShape(18.dp),
        color = palette.rowBg,
        contentColor = palette.barText,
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
                    minHeight = 48.dp,
                    onClick = { onSelect(false) },
                )
                ViewPickOption(
                    label = tr("Satellite"),
                    selected = satellite,
                    enabled = enabled,
                    palette = palette,
                    modifier = Modifier.fillMaxWidth(),
                    maxLines = 2,
                    minHeight = 48.dp,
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
                        minHeight = 48.dp,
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
                        minHeight = 48.dp,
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
    minHeight: Dp = 36.dp,
    onClick: () -> Unit,
) {
    val bg by
        animateColorAsState(
            targetValue = if (selected) palette.navy else Color.Transparent,
            animationSpec = tween(180),
            label = "viewPickBg",
        )
    val fg by
        animateColorAsState(
            targetValue = if (selected) Color.White else palette.icon,
            animationSpec = tween(180),
            label = "viewPickFg",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = minHeight)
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
        modifier =
            modifier
                .widthIn(min = 44.dp)
                .heightIn(min = 44.dp)
                .clip(CircleShape)
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .semantics { contentDescription = label }
                .padding(horizontal = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            "3D",
            color = palette.accentInk,
            fontWeight = FontWeight.Bold,
            fontSize = 15.sp,
            maxLines = 1,
            modifier = Modifier.clearAndSetSemantics {},
        )
    }
}

/** Open the searchable list of 3D stations from the Views pill without adding a permanent map button. */
@Composable
internal fun Stations3dViewAction(
    palette: ChromePalette,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val label = tr("Stations in 3D")
    Box(
        modifier =
            modifier
                .widthIn(min = 44.dp)
                .heightIn(min = 44.dp)
                .clip(CircleShape)
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .semantics { contentDescription = label }
                .padding(horizontal = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painter = painterResource(R.drawable.chrome_topic_stations3d),
            contentDescription = null,
            modifier = Modifier.size(18.dp),
            tint = palette.accentInk,
        )
    }
}

/** Exact web `#locateBtn` (44dp circle, paper-plane arrow SVG, filled accentInk when centered, pulsing while busy). */
@Composable
internal fun MapLocateButton(
    model: Planner,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    liveBackdrop: Boolean = true,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
    val reducedMotion = rememberReducedMotion()
    val busy = model.waitingFor == Locate.Center
    // A State, read only inside graphicsLayer: the pulse never recomposes the button. Reduced motion
    // keeps a steady dim so the waiting state is still visible without any movement.
    val busyAlpha: State<Float> =
        if (busy && !reducedMotion) {
            rememberInfiniteTransition(label = "locateWait")
                .animateFloat(
                    initialValue = 1f,
                    targetValue = 0.35f,
                    animationSpec = infiniteRepeatable(tween(1000), RepeatMode.Reverse),
                    label = "locateBusyAlpha",
                )
        } else {
            remember(busy) { mutableFloatStateOf(if (busy) LOCATE_BUSY_STILL_ALPHA else 1f) }
        }

    val waiting = tr("Waiting for your location")
    MapFab(
        description = tr("Show my location"),
        onClick = { model.locate(Locate.Center) },
        modifier =
            modifier.semantics {
                if (busy) stateDescription = waiting
            },
        enabled = enabled,
        toggleSelected = model.lockPosition,
        contentColorOverride = if (model.lockPosition) palette.accentInk else palette.icon,
        liveBackdrop = liveBackdrop,
    ) {
        Icon(
            painter =
                painterResource(
                    if (model.lockPosition) R.drawable.chrome_locate_on else R.drawable.chrome_locate,
                ),
            contentDescription = null,
            modifier = Modifier.size(22.dp).graphicsLayer { alpha = busyAlpha.value },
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
    liveBackdrop: Boolean = true,
) {
    val palette = rememberChromePalette(LocalLiquidGlassEnabled.current)
    MapFab(
        description = tr("Turn the map north up"),
        onClick = {
            model.faceForward = false
            model.move(direction = 0.0, pitch = 0.0)
        },
        modifier = modifier,
        enabled = enabled,
        liveBackdrop = liveBackdrop,
    ) {
        // Turned as a layer, so a rotating map does not recompose the needle every frame.
        NorthNeedleIcon(
            bearing = 0.0,
            palette = palette,
            modifier = Modifier.size(26.dp).graphicsLayer { rotationZ = -model.bearing.toFloat() },
        )
    }
}

/**
 * Right-hand map controls matching web `.menu` (standard mode) + `.locate-btn` + `.north-btn` (index.html lines
 * 208-261, 888-905, 2434-2514).
 *
 * All controls are 44dp circular FABs spaced 54dp vertically (10dp gap).
 * - Standard mode (`!alternativeSettings`): `•••` fan-out menu at y=0, `Locate` at y=54dp, `North` at y=108dp. Opening
 *   the `•••` menu fades `Locate` and `North` out while the fan-out items occupy those slots.
 * - Alternative settings mode (`alternativeSettings`): `•••` moves to the bottom bar, leaving `Locate` at y=0 and
 *   `North` at y=54dp.
 *
 * [liveBackdrop] false: the host fades them as a whole, so they stay frosted and ask the map for no glass.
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
    liveBackdrop: Boolean = true,
    levelsProvider: (() -> LevelPickerState?)? = null,
    onToggleLevels: () -> Unit = {},
    onChooseLevel: (Double?) -> Unit = {},
    onCloseLevels: () -> Unit = {},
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
        if (next) onCloseLevels()
        localMenuExpanded = next
        onMenuExpandedChange?.invoke(next)
    }
    if (showCornerMenu) BackHandler(enabled = expanded) { setExpanded(false) }

    val progress: State<Float> =
        if (showCornerMenu) {
            rememberCornerMenuProgress(expanded, reducedMotion)
        } else {
            remember { mutableFloatStateOf(0f) }
        }
    // The controls fade as a layer update; composition only hears when they come, go or come to rest.
    val controlsPresent by remember(progress) { derivedStateOf { progress.value < CORNER_MENU_SETTLED } }
    val controlsAtRest by remember(progress) { derivedStateOf { progress.value <= CORNER_MENU_GONE } }
    // Fading controls are moving/occluded: glass uses a snapshot backdrop until they settle.
    val controlsSettled = controlsAtRest && !expanded && liveBackdrop

    val showLocate = !following
    // Bearing and tilt change with every camera frame; only the button coming or going is news here.
    val showNorth by
        remember(model, following) {
            derivedStateOf {
                shouldShowNorthButton(model.bearing, model.tilt, followingLocked = following && model.lockPosition)
            }
        }

    BoxWithConstraints(modifier = modifier, contentAlignment = Alignment.TopEnd) {
        val boundedHeight = if (constraints.hasBoundedHeight) maxHeight else Dp.Unspecified
        val boundedWidth = if (constraints.hasBoundedWidth) maxWidth else Dp.Unspecified
        val effectiveHeight = effectiveControlsHeight(room, boundedHeight, availableHeight)
        val collapsedLayout =
            collapsedControlsLayout(
                availableHeight = effectiveHeight,
                showMenu = showCornerMenu,
                showLocate = showLocate,
                showNorth = showNorth,
            )

        if (controlsPresent && (showLocate || showNorth)) {
            val controlsModifier =
                Modifier.graphicsLayer {
                        alpha = 1f - progress.value.coerceIn(0f, 1f)
                        compositingStrategy = CompositingStrategy.ModulateAlpha
                    }
                    .then(if (expanded) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)

            when (collapsedLayout) {
                CollapsedControlsLayout.Vertical -> {
                    val locateTop = if (showCornerMenu) 54.dp else 0.dp
                    val northTop = locateTop + if (showLocate) 54.dp else 0.dp
                    val levelsTop = northTop + if (showNorth) 54.dp else 0.dp
                    if (showLocate) {
                        Box(Modifier.padding(top = locateTop).then(controlsModifier)) {
                            MapLocateButton(model = model, enabled = !expanded, liveBackdrop = controlsSettled)
                        }
                    }
                    if (showNorth) {
                        Box(Modifier.padding(top = northTop).then(controlsModifier)) {
                            MapNorthButton(model = model, enabled = !expanded, liveBackdrop = controlsSettled)
                        }
                    }
                    if (levelsProvider != null) {
                        MapLevelsSlot(
                            levelsProvider = levelsProvider,
                            onToggle = {
                                if (expanded) setExpanded(false)
                                onToggleLevels()
                            },
                            onChoose = onChooseLevel,
                            onClose = onCloseLevels,
                            availableHeight =
                                effectiveHeight?.let { (it - levelsTop).coerceAtLeast(110.dp) } ?: Dp.Unspecified,
                            availableWidth = boundedWidth,
                            enabled = !expanded,
                            liveBackdrop = controlsSettled,
                            modifier = Modifier.padding(top = levelsTop).then(controlsModifier),
                        )
                    }
                }
                CollapsedControlsLayout.TwoRows -> {
                    Row(
                        modifier = Modifier.padding(top = 54.dp).then(controlsModifier),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (showNorth)
                            MapNorthButton(model = model, enabled = !expanded, liveBackdrop = controlsSettled)
                        if (showLocate)
                            MapLocateButton(model = model, enabled = !expanded, liveBackdrop = controlsSettled)
                    }
                    if (levelsProvider != null) {
                        MapLevelsSlot(
                            levelsProvider = levelsProvider,
                            onToggle = {
                                if (expanded) setExpanded(false)
                                onToggleLevels()
                            },
                            onChoose = onChooseLevel,
                            onClose = onCloseLevels,
                            availableHeight =
                                effectiveHeight?.let { (it - 108.dp).coerceAtLeast(96.dp) } ?: Dp.Unspecified,
                            availableWidth = boundedWidth,
                            enabled = !expanded,
                            liveBackdrop = controlsSettled,
                            modifier = Modifier.padding(top = 108.dp).then(controlsModifier),
                        )
                    }
                }
                CollapsedControlsLayout.SingleRow -> {
                    Row(
                        modifier = Modifier.padding(end = if (showCornerMenu) 54.dp else 0.dp).then(controlsModifier),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (showNorth)
                            MapNorthButton(model = model, enabled = !expanded, liveBackdrop = controlsSettled)
                        if (showLocate)
                            MapLocateButton(model = model, enabled = !expanded, liveBackdrop = controlsSettled)
                    }
                    if (levelsProvider != null) {
                        MapLevelsSlot(
                            levelsProvider = levelsProvider,
                            onToggle = {
                                if (expanded) setExpanded(false)
                                onToggleLevels()
                            },
                            onChoose = onChooseLevel,
                            onClose = onCloseLevels,
                            availableHeight =
                                effectiveHeight?.let { (it - 54.dp).coerceAtLeast(96.dp) } ?: Dp.Unspecified,
                            availableWidth = boundedWidth,
                            enabled = !expanded,
                            liveBackdrop = controlsSettled,
                            modifier = Modifier.padding(top = 54.dp).then(controlsModifier),
                        )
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
                progress = progress,
                liveBackdrop = liveBackdrop,
            )
        }
    }
}

/**
 * Fallback Menu sheet kept for `Panel.Menu` compatibility in `Santiago.kt`. Mirrors the web menu & map layers controls
 * cleanly using the web chrome palette & icons.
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
    fun openNearby() {
        model.back()
        model.launchDepartures()
    }
    val savedCount = model.library.places.size

    Column(modifier) {
        TopBar(tr("Map layers"), { model.back() }, true) {
            val settingsTitle = tr("Settings")
            Box(
                modifier =
                    Modifier.size(44.dp)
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
            // The two most-used shortcuts lead the sheet, so they are one tap away from here.
            MenuActionRow(
                label = tr("Nearby departures"),
                palette = palette,
                iconBg = palette.navy,
                iconVector = Icons.Outlined.DirectionsTransit,
                onClick = ::openNearby,
            )
            MenuActionRow(
                label = tr("Saved"),
                palette = palette,
                iconBg = palette.rose,
                iconVector = Icons.Rounded.StarOutline,
                badge = savedCountBadge(savedCount),
                stateText = savedStateDescription(savedCount, tr("Saved places: {1}")),
                onClick = { open(Panel.Saved) },
            )
            MenuActionRow(
                label = tr("Now"),
                palette = palette,
                iconBg = palette.navy,
                iconVector = Icons.Outlined.Schedule,
                onClick = { open(Panel.Now) },
            )
            MenuActionRow(
                label = tr("Explore"),
                palette = palette,
                iconBg = palette.navy,
                iconVector = Icons.Outlined.Explore,
                onClick = { open(Panel.Explore()) },
            )
            HorizontalDivider(Modifier.padding(vertical = 8.dp), color = palette.hair)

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
            MenuActionRow(
                label = tr("Stations in 3D"),
                palette = palette,
                iconBg = palette.navy,
                iconRes = R.drawable.chrome_topic_stations3d,
                onClick = { open(Panel.Stations3d) },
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
        modifier =
            Modifier.fillMaxWidth()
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
    onClick: () -> Unit,
    iconRes: Int = 0,
    iconVector: ImageVector? = null,
    badge: String? = null,
    stateText: String? = null,
) {
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .heightIn(min = 50.dp)
                .clip(RoundedCornerShape(17.dp))
                .clickable(role = Role.Button, onClick = onClick)
                .semantics { if (stateText != null) stateDescription = stateText }
                .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        TopicIconTile(iconBg) {
            if (iconVector != null) {
                Icon(
                    imageVector = iconVector,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                    tint = Color.White,
                )
            } else {
                Icon(
                    painter = painterResource(iconRes),
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                    tint = Color.White,
                )
            }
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
        if (badge != null) {
            Text(
                text = badge,
                color = palette.barSecondary,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                modifier = Modifier.clearAndSetSemantics {},
            )
        }
    }
}

// ---------- Liquid glass (opt-in optical material over the map) ----------

/** Steady dim while the locate fix is pending and animations are off (no pulsing). */
internal const val LOCATE_BUSY_STILL_ALPHA = 0.55f

/** TalkBack state for the Saved entry, e.g. "Saved places: 12"; null when empty. */
internal fun savedStateDescription(count: Int, template: String): String? =
    if (count <= 0) null else template.replace("{1}", count.toString())

/**
 * WCAG contrast ratio of [a] over an opaque [backdrop]. Translucent ink (the glass secondary text is 78% white) is
 * flattened onto the backdrop first, so the number is what the eye actually gets.
 */
internal fun chromeContrastRatio(a: Color, backdrop: Color): Float {
    val la = a.compositeOver(backdrop).luminance()
    val lb = backdrop.luminance()
    return (max(la, lb) + 0.05f) / (min(la, lb) + 0.05f)
}

/**
 * The chrome palette, switched to the opt-in Liquid Glass palette matching [LocalGlassLight] when the optical material
 * is on. When Liquid Glass is off, returns [chromePalette] untouched without reading [LocalGlassLight].
 */
@Composable
internal fun rememberChromePalette(glass: Boolean): ChromePalette {
    val base = chromePalette()
    if (!glass) return base
    return liquidGlassChromePalette(light = LocalGlassLight.current)
}

internal const val MAP_FAB_SIZE_DP = 44f
internal const val MAP_FAB_MIN_LIFT_MS = 85L
internal const val MAP_FAB_CONTACT_HOLD_SEC = 0.2f
internal const val MAP_FAB_CONTACT_RADIUS_RATIO = 0.92f
internal const val MAP_FAB_CONTACT_MAX_OFFSET_RATIO = 0.65f

/** Clamps a FAB touch origin inside the optical disc, defaulting unspecified/zero presses to center. */
internal fun mapFabContactCenter(origin: Offset, size: Size): Offset {
    val cx = size.width * 0.5f
    val cy = size.height * 0.5f
    if (!origin.isSpecified || !origin.x.isFinite() || !origin.y.isFinite() || (origin.x == 0f && origin.y == 0f)) {
        return Offset(cx, cy)
    }
    val dx = origin.x - cx
    val dy = origin.y - cy
    val maxOffset = size.minDimension * 0.5f * MAP_FAB_CONTACT_MAX_OFFSET_RATIO
    val dist = hypot(dx, dy)
    if (dist <= maxOffset || dist <= 1e-4f) {
        return Offset(origin.x, origin.y)
    }
    val scale = maxOffset / dist
    return Offset(cx + dx * scale, cy + dy * scale)
}

/**
 * Draw/layer-only tactile press/lift spring and localized white contact light state for glass [MapFab] controls. Reuses
 * [AnalyticalSpring] (`BarPressScale`) and [pressContactEnvelope], sleeping completely at 0 Hz both at rest and while
 * steadily held.
 */
@Stable
internal class MapFabGlassFeedbackState {
    val pressSpring = AnalyticalSpring(0f, GlassSprings.BarPressScale)
    var contactLight by mutableFloatStateOf(0f)
        private set

    var contactOrigin by mutableStateOf(Offset.Unspecified)
        private set

    var contactRunning by mutableStateOf(false)
        private set

    private var pressed = false
    private var pressDownNanos = Long.MIN_VALUE
    private var releaseJob: Job? = null
    private var contactJob: Job? = null

    fun reset() {
        pressed = false
        pressDownNanos = Long.MIN_VALUE
        releaseJob?.cancel()
        releaseJob = null
        contactJob?.cancel()
        contactJob = null
        contactRunning = false
        contactLight = 0f
        pressSpring.snap(0f)
    }

    fun onPress(origin: Offset, reducedMotion: Boolean, scope: CoroutineScope) {
        if (reducedMotion || !scope.isActive) {
            reset()
            return
        }
        pressed = true
        pressDownNanos = Long.MIN_VALUE
        contactOrigin = origin
        releaseJob?.cancel()
        releaseJob = null
        pressSpring.retarget(1f, reducedMotion = false, scope = scope)
        contactLight = pressContactEnvelope(0.016f, holdSec = MAP_FAB_CONTACT_HOLD_SEC)
        contactJob?.cancel()
        contactRunning = true
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                var completed = false
                try {
                    var startNanos = Long.MIN_VALUE
                    while (isActive) {
                        val frameNanos = withFrameNanos { it }
                        if (startNanos == Long.MIN_VALUE) {
                            startNanos = frameNanos - 16_000_000L
                            pressDownNanos = frameNanos
                        }
                        val elapsedSec = ((frameNanos - startNanos).coerceAtLeast(0L)) / 1_000_000_000f
                        if (pressed) {
                            val attack =
                                pressContactEnvelope(
                                    elapsedSec.coerceAtMost(MAP_FAB_CONTACT_HOLD_SEC),
                                    holdSec = MAP_FAB_CONTACT_HOLD_SEC,
                                )
                            if (attack >= 0.995f) {
                                contactLight = 1f
                                completed = true
                                break
                            }
                            contactLight = attack
                        } else {
                            val env = pressContactEnvelope(elapsedSec, holdSec = MAP_FAB_CONTACT_HOLD_SEC)
                            if (
                                elapsedSec >= GlassSprings.MAX_LIFETIME_SEC ||
                                    (elapsedSec > MAP_FAB_CONTACT_HOLD_SEC && env <= 0.003f)
                            ) {
                                contactLight = 0f
                                completed = true
                                break
                            }
                            contactLight = env
                        }
                    }
                } finally {
                    if (contactJob === launched) {
                        contactJob = null
                        contactRunning = false
                        if (completed && !pressed) contactLight = 0f
                    }
                }
            }
        contactJob = launched
        launched.start()
    }

    fun onRelease(reducedMotion: Boolean, scope: CoroutineScope) {
        if (reducedMotion || !scope.isActive) {
            reset()
            return
        }
        val wasPressed = pressed
        pressed = false
        if (!wasPressed) return
        if (contactJob == null) {
            pressSpring.retarget(0f, reducedMotion = false, scope = scope)
            if (contactLight > 0.003f) startContactDecay(scope)
            return
        }
        releaseJob?.cancel()
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                try {
                    val nowNanos = withFrameNanos { it }
                    val anchorNanos = if (pressDownNanos != Long.MIN_VALUE) pressDownNanos else nowNanos
                    val targetNanos = anchorNanos + MAP_FAB_MIN_LIFT_MS * 1_000_000L
                    var currentNanos = nowNanos
                    while (isActive && !pressed && currentNanos < targetNanos) {
                        currentNanos = withFrameNanos { it }
                    }
                    if (!pressed) {
                        pressSpring.retarget(0f, reducedMotion = false, scope = scope)
                    }
                } finally {
                    if (releaseJob === launched) releaseJob = null
                }
            }
        releaseJob = launched
        launched.start()
    }

    private fun startContactDecay(scope: CoroutineScope) {
        contactJob?.cancel()
        contactRunning = true
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                var completed = false
                try {
                    var startNanos = Long.MIN_VALUE
                    while (isActive) {
                        val frameNanos = withFrameNanos { it }
                        if (startNanos == Long.MIN_VALUE) {
                            startNanos = frameNanos
                            continue
                        }
                        val elapsedSec = ((frameNanos - startNanos).coerceAtLeast(0L)) / 1_000_000_000f
                        val env =
                            pressContactEnvelope(
                                MAP_FAB_CONTACT_HOLD_SEC + elapsedSec,
                                holdSec = MAP_FAB_CONTACT_HOLD_SEC,
                            )
                        if (elapsedSec >= GlassSprings.MAX_LIFETIME_SEC || env <= 0.003f) {
                            contactLight = 0f
                            completed = true
                            break
                        }
                        contactLight = env
                    }
                } finally {
                    if (contactJob === launched) {
                        contactJob = null
                        contactRunning = false
                        if (completed && !pressed) contactLight = 0f
                    }
                }
            }
        contactJob = launched
        launched.start()
    }
}

internal fun mapFabActiveBackground(palette: ChromePalette, lightGlass: Boolean): Color =
    palette.navy.copy(alpha = if (lightGlass) 0.88f else 0.80f)

/**
 * Press contact tint for glass [MapFab]: localized white light catch on dark glass or navy active pills, and a
 * restrained cool-navy contact shade on luminous light glass where white would vanish.
 */
internal fun mapFabContactTint(lightGlass: Boolean, active: Boolean): Color =
    if (lightGlass && !active) Color(0xFF1A1D21) else Color.White

/**
 * Peak of that press light. Active navy pills take a brighter catch than bare glass, capped at 0.25 so white icons
 * keep >= 3.2:1 contrast at press peak on bright backdrops in both tones; bare glass stays at 0.18 so night glass never
 * washes out the locked locate arrow's 3:1 accent ink.
 */
internal fun mapFabContactPeakAlpha(active: Boolean): Float = if (active) 0.25f else 0.18f

/**
 * Floating 44dp circular control. With glass off this is exactly [ChromeFab]; with glass on it gets the optical PILL
 * material (no fill, no elevation) and theme-matched ink from [LocalGlassLight]. `liveBackdrop = false` while the
 * control fades or moves keeps that GL region on a cheap snapshot backdrop.
 */
@Composable
internal fun MapFab(
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    enabled: Boolean = true,
    toggleSelected: Boolean? = null,
    contentColorOverride: Color? = null,
    liveBackdrop: Boolean = true,
    content: @Composable BoxScope.() -> Unit,
) {
    if (!LocalLiquidGlassEnabled.current) {
        ChromeFab(
            description = description,
            onClick = onClick,
            modifier = modifier,
            active = active,
            enabled = enabled,
            toggleSelected = toggleSelected,
            contentColorOverride = contentColorOverride,
            content = content,
        )
        return
    }
    val glassLight = LocalGlassLight.current
    val palette = rememberChromePalette(true)
    val reducedMotion = rememberReducedMotion()
    val scope = rememberCoroutineScope()
    val interaction = remember { MutableInteractionSource() }
    val feedback = remember { MapFabGlassFeedbackState() }

    LaunchedEffect(reducedMotion) {
        if (reducedMotion) feedback.reset()
    }
    LaunchedEffect(enabled, reducedMotion) {
        if (!enabled) feedback.onRelease(reducedMotion = reducedMotion, scope = scope)
    }
    LaunchedEffect(interaction, reducedMotion) {
        interaction.interactions.collect { event ->
            when (event) {
                is PressInteraction.Press -> feedback.onPress(event.pressPosition, reducedMotion, scope)
                is PressInteraction.Release,
                is PressInteraction.Cancel -> feedback.onRelease(reducedMotion, scope)
            }
        }
    }

    val ink = contentColorOverride ?: palette.icon
    Box(
        modifier =
            modifier
                .size(MAP_FAB_SIZE_DP.dp)
                // Keep GL press at 0 so the optical disc never flashes a uniform wash or churns GL bounds;
                // localized contact feedback and inner icon lift run strictly in Compose draw/layer phases.
                .liquidGlassSurface(GlassKind.PILL, 22.dp, liveBackdrop = liveBackdrop)
                .clip(CircleShape)
                .then(if (active) Modifier.background(mapFabActiveBackground(palette, glassLight)) else Modifier)
                .drawBehind {
                    val intensity = if (reducedMotion) 0f else feedback.contactLight
                    if (intensity <= 0.002f) return@drawBehind
                    val center = mapFabContactCenter(feedback.contactOrigin, size)
                    val baseRadius = size.minDimension * 0.5f * MAP_FAB_CONTACT_RADIUS_RATIO
                    val radius = baseRadius * glassPressScale(feedback.pressSpring.value, widthDp = MAP_FAB_SIZE_DP)
                    if (radius <= 0.5f) return@drawBehind
                    val contactTint = mapFabContactTint(lightGlass = glassLight, active = active)
                    val peakAlpha = mapFabContactPeakAlpha(active = active)
                    drawCircle(
                        brush =
                            Brush.radialGradient(
                                0f to contactTint.copy(alpha = (peakAlpha * intensity).coerceIn(0f, 1f)),
                                0.38f to contactTint.copy(alpha = (peakAlpha * 0.47f * intensity).coerceIn(0f, 1f)),
                                0.72f to contactTint.copy(alpha = (peakAlpha * 0.12f * intensity).coerceIn(0f, 1f)),
                                1f to Color.Transparent,
                                center = center,
                                radius = radius,
                            ),
                        radius = radius,
                        center = center,
                    )
                    if (glassLight && !active) {
                        val rimStrokePx = 1.dp.toPx()
                        val rimRadius = (size.minDimension * 0.5f - rimStrokePx * 0.5f).coerceAtLeast(0f)
                        drawCircle(
                            brush =
                                Brush.linearGradient(
                                    0f to Color.White.copy(alpha = (0.34f * intensity).coerceIn(0f, 1f)),
                                    0.45f to Color.Transparent,
                                    1f to Color.White.copy(alpha = (0.14f * intensity).coerceIn(0f, 1f)),
                                    start = Offset.Zero,
                                    end = Offset(size.width, size.height),
                                ),
                            radius = rimRadius,
                            style = Stroke(width = rimStrokePx),
                        )
                    }
                }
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
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier =
                Modifier.graphicsLayer {
                    val scale =
                        if (reducedMotion) 1f
                        else glassPressScale(feedback.pressSpring.value, widthDp = MAP_FAB_SIZE_DP)
                    scaleX = scale
                    scaleY = scale
                },
            contentAlignment = Alignment.Center,
        ) {
            CompositionLocalProvider(LocalContentColor provides if (active) Color.White else ink) {
                content()
            }
        }
    }
}
