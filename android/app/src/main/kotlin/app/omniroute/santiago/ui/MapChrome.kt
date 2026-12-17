package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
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
 * dots and close X; opening fans out 3 or 4 circular 44dp FABs vertically at 54dp spacing with
 * staggered bounce animation (`Events and places` when add-on enabled, `Add-ons`, `Settings`,
 * `Views` + inline `Normal | Satellite` segmented pill).
 */
@Composable
internal fun MapCornerMenu(
    model: Planner,
    expanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current
    val settings = model.settings
    val eventsEnabled = settings.addons["events"] == true
    val placesEnabled = settings.addons["places"] == true
    val overlayLabel = chromeOverlayLabel(eventsEnabled, placesEnabled)
    val slots = remember(eventsEnabled, placesEnabled) { cornerMenuSlots(eventsEnabled, placesEnabled) }

    var viewsOpen by remember { mutableStateOf(false) }
    LaunchedEffect(expanded) {
        if (!expanded) viewsOpen = false
    }

    // Main icon morph animations (.menu-main .ic-dots & .ic-close)
    val dotsAlpha by animateFloatAsState(
        targetValue = if (expanded) 0f else 1f,
        animationSpec = tween(150),
        label = "menuDotsAlpha",
    )
    val closeAlpha by animateFloatAsState(
        targetValue = if (expanded) 1f else 0f,
        animationSpec = tween(150),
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
                    reducedMotion -> 150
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
            animationSpec = tween(durationMillis = 150, delayMillis = staggerMs),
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
        animationSpec = tween(150),
        label = "viewPickAlpha",
    )

    val anyVisible = expanded || slotProgress.any { it > 0.01f } || slotAlpha.any { it > 0.01f }

    Box(modifier = modifier, contentAlignment = Alignment.TopEnd) {
        if (anyVisible) {
            slots.forEachIndexed { idx, slot ->
                val slotNumber = idx + 1
                val progress = slotProgress[idx]
                val alpha = slotAlpha[idx]
                val dropDp = (slotNumber * 54).dp
                val dropPx = with(density) { dropDp.toPx() }
                val translateY = if (reducedMotion) 0f else -(1f - progress) * dropPx
                val scale = if (reducedMotion) 1f else 0.4f + 0.6f * progress

                val labelText: String
                val accessibilityLabel: String
                val iconRes: Int
                val active: Boolean
                val toggleSelected: Boolean?
                val onClick: () -> Unit

                when (slot) {
                    CornerMenuSlot.Events -> {
                        val name = overlayLabel ?: "Events and places"
                        labelText = tr(name)
                        accessibilityLabel = tr("Show ${name.lowercase()}")
                        iconRes = R.drawable.chrome_events
                        active = settings.overlays
                        toggleSelected = settings.overlays
                        onClick = {
                            settings.toggleOverlays(!settings.overlays)
                            onExpandedChange(false)
                        }
                    }
                    CornerMenuSlot.Addons -> {
                        labelText = tr("Add-ons")
                        accessibilityLabel = labelText
                        iconRes = R.drawable.chrome_addons
                        active = false
                        toggleSelected = null
                        onClick = {
                            onExpandedChange(false)
                            model.push(Panel.Addons)
                        }
                    }
                    CornerMenuSlot.Settings -> {
                        labelText = tr("Settings")
                        accessibilityLabel = labelText
                        iconRes = R.drawable.chrome_settings
                        active = false
                        toggleSelected = null
                        onClick = {
                            onExpandedChange(false)
                            model.push(Panel.Settings)
                        }
                    }
                    CornerMenuSlot.Views -> {
                        labelText = tr("Views")
                        accessibilityLabel = labelText
                        iconRes = R.drawable.chrome_views
                        active = model.satellite
                        toggleSelected = null
                        onClick = { viewsOpen = !viewsOpen }
                    }
                }

                Row(
                    modifier = Modifier
                        .padding(top = dropDp)
                        .graphicsLayer {
                            this.alpha = alpha.coerceIn(0f, 1f)
                            translationY = translateY
                            scaleX = scale
                            scaleY = scale
                            transformOrigin = TransformOrigin(1f, 0.5f)
                        },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (slot == CornerMenuSlot.Views && (viewsOpen || viewPickAlpha > 0.01f)) {
                        // #viewPick: Normal / Satellite segmented pill beside Views button
                        val pickScale = if (reducedMotion) 1f else 0.9f + 0.1f * viewPickProgress
                        Surface(
                            modifier = Modifier
                                .padding(end = 10.dp)
                                .graphicsLayer {
                                    this.alpha = viewPickAlpha
                                    scaleX = pickScale
                                    scaleY = pickScale
                                    transformOrigin = TransformOrigin(1f, 0.5f)
                                },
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
                            }
                        }
                    } else if (!(slot == CornerMenuSlot.Views && viewsOpen)) {
                        // .menu-label pill to the left of the FAB
                        Surface(
                            modifier = Modifier
                                .padding(end = 8.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .clickable(enabled = expanded, role = Role.Button, onClick = onClick),
                            shape = RoundedCornerShape(16.dp),
                            color = palette.barBg,
                            shadowElevation = 6.dp,
                        ) {
                            Text(
                                text = labelText,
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
                        description = accessibilityLabel,
                        onClick = onClick,
                        active = active,
                        enabled = expanded,
                        toggleSelected = toggleSelected,
                    ) {
                        Icon(
                            painter = painterResource(iconRes),
                            contentDescription = null,
                            modifier = Modifier.size(22.dp),
                            tint = LocalContentColor.current,
                        )
                    }
                }
            }
        }

        // #menuBtn main trigger FAB (••• <-> ×)
        val expansion = if (expanded) tr("Expanded") else tr("Collapsed")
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
private fun ViewPickOption(
    label: String,
    selected: Boolean,
    enabled: Boolean,
    palette: ChromePalette,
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
        modifier = Modifier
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
            maxLines = 1,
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
) {
    if (room <= 0) return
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
        animationSpec = tween(150),
        label = "mapControlsFade",
    )

    val showLocate = !following
    val showNorth = shouldShowNorthButton(
        bearing = model.bearing,
        tilt = model.tilt,
        followingLocked = following && model.lockPosition,
    )

    val locateTop = if (showCornerMenu) 54.dp else 0.dp
    val northTop = locateTop + if (showLocate) 54.dp else 0.dp

    Box(modifier = modifier, contentAlignment = Alignment.TopEnd) {
        if (showLocate && controlsAlpha > 0.01f) {
            MapLocateButton(
                model = model,
                enabled = !expanded,
                modifier = Modifier
                    .padding(top = locateTop)
                    .graphicsLayer { alpha = controlsAlpha },
            )
        }
        if (showNorth && controlsAlpha > 0.01f) {
            MapNorthButton(
                model = model,
                enabled = !expanded,
                modifier = Modifier
                    .padding(top = northTop)
                    .graphicsLayer { alpha = controlsAlpha },
            )
        }
        if (showCornerMenu) {
            MapCornerMenu(
                model = model,
                expanded = expanded,
                onExpandedChange = ::setExpanded,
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
                        ViewPickOption(tr("Normal"), !model.satellite, true, palette) { model.selectMap(false) }
                    }
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        ViewPickOption(tr("Satellite"), model.satellite, true, palette) { model.selectMap(true) }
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
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 50.dp)
            .clip(RoundedCornerShape(17.dp))
            .clickable(role = Role.Switch, onClick = onToggle)
            .semantics(mergeDescendants = true) { selected = checked }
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
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
