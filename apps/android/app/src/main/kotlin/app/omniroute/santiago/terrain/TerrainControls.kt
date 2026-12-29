package app.omniroute.santiago.terrain

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.RotateLeft
import androidx.compose.material.icons.automirrored.filled.RotateRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.FitScreen
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.R
import app.omniroute.santiago.ui.ChromeFab
import app.omniroute.santiago.ui.ChromePalette
import app.omniroute.santiago.ui.ChromeSpringEasing
import app.omniroute.santiago.ui.ChromeSwitch
import app.omniroute.santiago.ui.NorthNeedleIcon
import app.omniroute.santiago.ui.chromePalette
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.rememberReducedMotion
import app.omniroute.santiago.ui.tr
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Short, fluid camera transitions for 3D terrain button actions with zero overshoot, shortest-angle bearing
 * interpolation, chained tap accumulation, and strict reduced-motion respect (0 ms snap).
 */
internal object TerrainCameraMotion {
    const val MIN_DURATION_MS = 180
    const val MAX_DURATION_MS = 340

    data class Transition(
        val from: TerrainCamera,
        val to: TerrainCamera,
        val durationMs: Int,
        val animatesBearing: Boolean = true,
    ) {
        val isInstant: Boolean
            get() = durationMs <= 0

        /** Camera pose at normalized progress [fraction] in 0..1. */
        fun at(fraction: Double): TerrainCamera {
            if (durationMs <= 0 || fraction >= 1.0) return to
            if (fraction <= 0.0) return from
            val e = ease(fraction.coerceIn(0.0, 1.0))
            val bearingDelta = if (animatesBearing) shortestBearingDelta(from.bearingDeg, to.bearingDeg) else 0.0
            return TerrainCamera(
                targetX = lerp(from.targetX, to.targetX, e),
                targetY = lerp(from.targetY, to.targetY, e),
                targetZ = lerp(from.targetZ, to.targetZ, e),
                zoom = lerp(from.zoom, to.zoom, e).coerceIn(MIN_ZOOM, MAX_ZOOM),
                pitchDeg = lerp(from.pitchDeg, to.pitchDeg, e).coerceIn(MIN_PITCH, MAX_PITCH),
                bearingDeg =
                    if (animatesBearing) {
                        TerrainCamera.normalizeBearing(from.bearingDeg + bearingDelta * e)
                    } else {
                        from.bearingDeg
                    },
            )
        }

        /** Camera pose at [elapsedMs] milliseconds since the transition started. */
        fun atElapsedMs(elapsedMs: Double): TerrainCamera {
            if (durationMs <= 0 || elapsedMs >= durationMs) return to
            if (elapsedMs <= 0.0) return from
            return at(elapsedMs / durationMs)
        }

        fun isDone(elapsedMs: Double): Boolean = durationMs <= 0 || elapsedMs >= durationMs
    }

    /** Monotonic smooth-cubic ease curve (0 -> 1, zero overshoot), matching StationFly. */
    fun ease(t: Double): Double {
        val x = t.coerceIn(0.0, 1.0)
        val smooth = x * x * (3.0 - 2.0 * x)
        val cubicOut = 1.0 - (1.0 - x) * (1.0 - x) * (1.0 - x)
        return 0.35 * smooth + 0.65 * cubicOut
    }

    /** Signed shortest angular delta in (-180, 180] from [fromDeg] to [toDeg]. */
    fun shortestBearingDelta(fromDeg: Double, toDeg: Double): Double {
        val raw = (TerrainCamera.normalizeBearing(toDeg) - TerrainCamera.normalizeBearing(fromDeg)) % 360.0
        return when {
            raw > 180.0 -> raw - 360.0
            raw <= -180.0 -> raw + 360.0
            else -> raw
        }
    }

    /** Plans a short camera glide; snaps in 0 ms when [reducedMotion] is on or the move is tiny. */
    fun plan(
        from: TerrainCamera,
        to: TerrainCamera,
        reducedMotion: Boolean = false,
        animatesBearing: Boolean = true,
    ): Transition {
        val target =
            to.copy(
                zoom = to.zoom.coerceIn(MIN_ZOOM, MAX_ZOOM),
                pitchDeg = to.pitchDeg.coerceIn(MIN_PITCH, MAX_PITCH),
                bearingDeg = TerrainCamera.normalizeBearing(to.bearingDeg),
            )
        if (reducedMotion) return Transition(target, target, durationMs = 0, animatesBearing = animatesBearing)
        val panUnits = hypot(target.targetX - from.targetX, target.targetY - from.targetY)
        val zDelta = abs(target.targetZ - from.targetZ)
        val zoomDelta = abs(target.zoom - from.zoom)
        val pitchDelta = abs(target.pitchDeg - from.pitchDeg)
        val bearingDelta = if (animatesBearing) abs(shortestBearingDelta(from.bearingDeg, target.bearingDeg)) else 0.0
        if (panUnits < 0.05 && zDelta < 0.05 && zoomDelta < 1e-4 && pitchDelta < 0.05 && bearingDelta < 0.05) {
            return Transition(target, target, durationMs = 0, animatesBearing = animatesBearing)
        }
        val refSpan = max(100.0, from.unitsPerDp * 320.0)
        val effort =
            ((panUnits / refSpan).coerceIn(0.0, 1.5) * 0.45 +
                    (zoomDelta / 2.5).coerceIn(0.0, 1.5) * 0.35 +
                    (pitchDelta / 30.0).coerceIn(0.0, 1.5) * 0.25 +
                    (bearingDelta / 90.0).coerceIn(0.0, 1.5) * 0.30)
                .coerceIn(0.0, 1.0)
        val duration =
            (MIN_DURATION_MS + (MAX_DURATION_MS - MIN_DURATION_MS) * effort)
                .roundToInt()
                .coerceIn(MIN_DURATION_MS, MAX_DURATION_MS)
        return Transition(from, target, durationMs = duration, animatesBearing = animatesBearing)
    }

    /** Base camera for chained button presses so rapid taps accumulate cleanly. */
    fun baseCamera(current: TerrainCamera, activeTransition: Transition?): TerrainCamera =
        when {
            activeTransition == null -> current
            activeTransition.animatesBearing -> activeTransition.to
            else -> activeTransition.to.copy(bearingDeg = current.bearingDeg)
        }

    private fun lerp(a: Double, b: Double, t: Double): Double = a + (b - a) * t
}

internal enum class TerrainRailLayout {
    SingleColumn,
    TwoColumn,
}

/** Picks a single vertical rail or compact two-column rail when height is constrained (landscape/split screen). */
internal fun terrainRailLayout(
    availableHeight: Dp,
    hasUserLocation: Boolean,
    hasRoute: Boolean,
    showQuickStopOrbit: Boolean,
): TerrainRailLayout {
    // Compass (44) + gap (10) + Zoom pill (89) + gap (10) + Layers (44) + gap (10) + More (44) = 251 dp
    val optionalCount = (if (hasUserLocation) 1 else 0) + (if (hasRoute) 1 else 0) + (if (showQuickStopOrbit) 1 else 0)
    val neededHeight = (251 + optionalCount * 54).dp
    return if (availableHeight >= neededHeight + 92.dp) {
        TerrainRailLayout.SingleColumn
    } else {
        TerrainRailLayout.TwoColumn
    }
}

@Immutable
internal data class TerrainReadoutState(
    val groundMetres: Double?,
    val userMetres: Double?,
    val scaleBar: ScaleBar?,
    val routeStats: RouteStats?,
    val statusText: String?,
    val canRetry: Boolean,
    val satellite: Boolean,
    val attribution: String,
    val national: Boolean = true,
)

/** Santiago-styled fallback view when OpenGL ES 2 is unavailable or fails to start. */
@Composable
internal fun TerrainErrorFallback(
    message: String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = chromePalette()
    Column(
        modifier = modifier.safeDrawingPadding().verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = tr("The 3D terrain view could not start."),
            style = MaterialTheme.typography.titleMedium,
            color = palette.barText,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = message,
            style = MaterialTheme.typography.bodySmall,
            color = palette.barSecondary,
        )
        Spacer(Modifier.height(16.dp))
        Surface(
            onClick = onBack,
            modifier = Modifier.defaultMinSize(minWidth = 44.dp, minHeight = 44.dp),
            shape = RoundedCornerShape(22.dp),
            color = palette.navy,
            contentColor = Color.White,
            shadowElevation = 4.dp,
        ) {
            Box(
                modifier = Modifier.padding(horizontal = 18.dp, vertical = 10.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = tr("Back to map"),
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

/**
 * Full Santiago-native HUD over the 3D terrain canvas:
 * - Top-start floating back pill matching Santiago's map chrome;
 * - Top-end compact control rail (real rotating compass needle, grouped zoom capsule, map/satellite, location,
 *   fit-route, active stop-orbit, and `•••` expandable 3D camera controls popover);
 * - Bottom-start compact scale/elevation chip expanding to full telemetry, transient status/retry banner, and
 *   always-visible attribution pill.
 */
@Composable
internal fun TerrainControlsOverlay(
    camera: TerrainCamera,
    satellite: Boolean,
    orbit: Boolean,
    hasRoute: Boolean,
    hasUserLocation: Boolean,
    readout: TerrainReadoutState,
    controlsExpanded: Boolean,
    onControlsExpandedChange: (Boolean) -> Unit,
    detailsExpanded: Boolean,
    onDetailsExpandedChange: (Boolean) -> Unit,
    onBack: () -> Unit,
    onResetNorth: () -> Unit,
    onZoomIn: () -> Unit,
    onZoomOut: () -> Unit,
    onTiltMore: () -> Unit,
    onTiltLess: () -> Unit,
    onTurnLeft: () -> Unit,
    onTurnRight: () -> Unit,
    onToggleOrbit: () -> Unit,
    onFitRoute: () -> Unit,
    onCenterOnUser: () -> Unit,
    onToggleSatellite: () -> Unit,
    onRetry: () -> Unit,
    onCardSizeChanged: (IntSize) -> Unit = {},
    modifier: Modifier = Modifier,
    onNationalMapChange: ((Boolean) -> Unit)? = null,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current
    val isRtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val language = currentTranslationSnapshot().language
    val heading = Math.floorMod(camera.bearingDeg.roundToInt(), 360)
    val cardinal = terrainDirection(heading, language)
    val showQuickStopOrbit = orbit && !controlsExpanded

    BoxWithConstraints(
        modifier = modifier.fillMaxSize().safeDrawingPadding().padding(12.dp),
    ) {
        val viewportW = maxWidth
        val viewportH = maxHeight
        val railLayout =
            terrainRailLayout(
                availableHeight = viewportH,
                hasUserLocation = hasUserLocation,
                hasRoute = hasRoute,
                showQuickStopOrbit = showQuickStopOrbit,
            )
        val railWidthDp = if (railLayout == TerrainRailLayout.TwoColumn) 98.dp else 44.dp
        val maxBackWidth = (viewportW - railWidthDp - 12.dp).coerceAtLeast(120.dp)
        var backPillHeightPx by remember { mutableIntStateOf(0) }
        val popoverTopDp = maxOf(54.dp, with(density) { backPillHeightPx.toDp() } + 8.dp)

        // Top-start floating Back pill
        TerrainBackPill(
            label = tr("Back to map"),
            palette = palette,
            isRtl = isRtl,
            onClick = onBack,
            modifier =
                Modifier.align(Alignment.TopStart).widthIn(max = maxBackWidth).onSizeChanged {
                    backPillHeightPx = it.height
                },
        )

        // Bottom-start compact telemetry pill, expandable details card, status banner & attribution
        // Placed before the top-end popover so expanded 3D camera controls always float on top.
        val bottomEndPad = if (railLayout == TerrainRailLayout.TwoColumn) railWidthDp + 10.dp else 56.dp
        val maxReadoutWidth = minOf(312.dp, (viewportW - bottomEndPad).coerceAtLeast(140.dp))
        val maxDetailsHeight = (viewportH * if (viewportW > viewportH) 0.56f else 0.40f).coerceAtLeast(96.dp)

        TerrainBottomChrome(
            camera = camera,
            heading = heading,
            cardinal = cardinal,
            hasUserLocation = hasUserLocation,
            readout = readout,
            detailsExpanded = detailsExpanded,
            onDetailsExpandedChange = onDetailsExpandedChange,
            onRetry = onRetry,
            maxDetailsHeight = maxDetailsHeight,
            palette = palette,
            reducedMotion = reducedMotion,
            modifier =
                Modifier.align(Alignment.BottomStart)
                    .padding(end = bottomEndPad)
                    .widthIn(max = maxReadoutWidth)
                    .onSizeChanged(onCardSizeChanged),
        )

        // Top-end right-hand primary rail + expandable rare 3D camera controls card
        val menuOriginX = if (isRtl) 0f else 1f
        val popoverProgress by
            animateFloatAsState(
                targetValue = if (controlsExpanded) 1f else 0f,
                animationSpec = tween(if (reducedMotion) 0 else 220, easing = ChromeSpringEasing),
                label = "terrainControlsScale",
            )
        val popoverAlpha by
            animateFloatAsState(
                targetValue = if (controlsExpanded) 1f else 0f,
                animationSpec = tween(if (reducedMotion) 0 else 150),
                label = "terrainControlsAlpha",
            )
        val maxPopoverWidth = minOf(268.dp, (viewportW - railWidthDp - 10.dp).coerceAtLeast(120.dp))
        val maxPopoverHeight = (viewportH - popoverTopDp - 8.dp).coerceAtLeast(96.dp)

        Box(
            modifier = Modifier.align(Alignment.TopEnd),
            contentAlignment = Alignment.TopEnd,
        ) {
            if (controlsExpanded || popoverAlpha > 0.01f || popoverProgress > 0.01f) {
                val cardScale = if (reducedMotion) 1f else 0.94f + 0.06f * popoverProgress
                val stackRows = density.fontScale > 1.35f || maxPopoverWidth < 210.dp
                TerrainCameraControlsCard(
                    pitchDeg = camera.pitchDeg.roundToInt(),
                    headingText = "$heading° $cardinal",
                    orbit = orbit,
                    enabled = controlsExpanded,
                    stackRows = stackRows,
                    palette = palette,
                    onTiltLess = onTiltLess,
                    onTiltMore = onTiltMore,
                    onTurnLeft = onTurnLeft,
                    onTurnRight = onTurnRight,
                    onToggleOrbit = {
                        onToggleOrbit()
                        onControlsExpandedChange(false)
                    },
                    national = readout.national,
                    onNationalMapChange = if (satellite) null else onNationalMapChange,
                    modifier =
                        Modifier.padding(top = popoverTopDp, end = railWidthDp + 10.dp)
                            .widthIn(min = minOf(196.dp, maxPopoverWidth), max = maxPopoverWidth)
                            .heightIn(max = maxPopoverHeight)
                            .graphicsLayer {
                                alpha = popoverAlpha.coerceIn(0f, 1f)
                                scaleX = cardScale
                                scaleY = cardScale
                                transformOrigin = TransformOrigin(menuOriginX, 0f)
                            }
                            .then(
                                if (!controlsExpanded) {
                                    Modifier.clearAndSetSemantics { hideFromAccessibility() }
                                } else {
                                    Modifier
                                },
                            ),
                )
            }

            TerrainPrimaryRail(
                bearingDeg = camera.bearingDeg,
                headingState = "$heading° $cardinal",
                satellite = satellite,
                hasUserLocation = hasUserLocation,
                hasRoute = hasRoute,
                showQuickStopOrbit = showQuickStopOrbit,
                controlsExpanded = controlsExpanded,
                layout = railLayout,
                maxHeight = viewportH,
                palette = palette,
                reducedMotion = reducedMotion,
                onResetNorth = onResetNorth,
                onZoomIn = onZoomIn,
                onZoomOut = onZoomOut,
                onToggleSatellite = onToggleSatellite,
                onCenterOnUser = onCenterOnUser,
                onFitRoute = onFitRoute,
                onStopOrbit = onToggleOrbit,
                onToggleMore = { onControlsExpandedChange(!controlsExpanded) },
            )
        }
    }
}

@Composable
private fun TerrainBackPill(
    label: String,
    palette: ChromePalette,
    isRtl: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) palette.pressed else palette.barBg,
            animationSpec = tween(if (pressed) 60 else 220),
            label = "terrainBackBg",
        )
    Surface(
        modifier =
            modifier
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(22.dp))
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                ),
        shape = RoundedCornerShape(22.dp),
        color = bg,
        contentColor = palette.barText,
        border = BorderStroke(0.5.dp, palette.hair),
        shadowElevation = 6.dp,
    ) {
        Row(
            modifier = Modifier.padding(start = 10.dp, end = 14.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                painter = painterResource(R.drawable.chrome_pill_back),
                contentDescription = null,
                modifier = Modifier.size(20.dp).graphicsLayer { scaleX = if (isRtl) -1f else 1f },
                tint = palette.icon,
            )
            Text(
                text = label,
                color = palette.barText,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun TerrainPrimaryRail(
    bearingDeg: Double,
    headingState: String,
    satellite: Boolean,
    hasUserLocation: Boolean,
    hasRoute: Boolean,
    showQuickStopOrbit: Boolean,
    controlsExpanded: Boolean,
    layout: TerrainRailLayout,
    maxHeight: Dp,
    palette: ChromePalette,
    reducedMotion: Boolean,
    onResetNorth: () -> Unit,
    onZoomIn: () -> Unit,
    onZoomOut: () -> Unit,
    onToggleSatellite: () -> Unit,
    onCenterOnUser: () -> Unit,
    onFitRoute: () -> Unit,
    onStopOrbit: () -> Unit,
    onToggleMore: () -> Unit,
) {
    val northFab: @Composable () -> Unit = {
        ChromeFab(
            description = tr("Turn to north"),
            onClick = onResetNorth,
            modifier = Modifier.semantics { stateDescription = headingState },
        ) {
            NorthNeedleIcon(bearing = bearingDeg, palette = palette)
        }
    }
    val zoomPill: @Composable () -> Unit = {
        TerrainZoomPill(
            palette = palette,
            onZoomIn = onZoomIn,
            onZoomOut = onZoomOut,
        )
    }
    val layersFab: @Composable () -> Unit = {
        ChromeFab(
            description = if (satellite) tr("Show the map") else tr("Show satellite images"),
            onClick = onToggleSatellite,
            active = satellite,
            toggleSelected = satellite,
        ) {
            Icon(
                painter = painterResource(R.drawable.chrome_views),
                contentDescription = null,
                modifier = Modifier.size(22.dp),
                tint = LocalContentColor.current,
            )
        }
    }
    val locateFab: @Composable () -> Unit = {
        ChromeFab(
            description = tr("Show my position"),
            onClick = onCenterOnUser,
        ) {
            Icon(
                painter = painterResource(R.drawable.chrome_locate),
                contentDescription = null,
                modifier = Modifier.size(22.dp),
                tint = LocalContentColor.current,
            )
        }
    }
    val fitFab: @Composable () -> Unit = {
        ChromeFab(
            description = tr("Show the whole route"),
            onClick = onFitRoute,
        ) {
            Icon(
                imageVector = Icons.Filled.FitScreen,
                contentDescription = null,
                modifier = Modifier.size(22.dp),
                tint = LocalContentColor.current,
            )
        }
    }
    val stopOrbitFab: @Composable () -> Unit = {
        ChromeFab(
            description = tr("Stop orbiting"),
            onClick = onStopOrbit,
            active = true,
            toggleSelected = true,
        ) {
            Icon(
                imageVector = Icons.Filled.Pause,
                contentDescription = null,
                modifier = Modifier.size(22.dp),
                tint = LocalContentColor.current,
            )
        }
    }
    val moreFab: @Composable () -> Unit = {
        TerrainMoreFab(
            expanded = controlsExpanded,
            reducedMotion = reducedMotion,
            onClick = onToggleMore,
        )
    }

    val scrollMod = Modifier.heightIn(max = maxHeight).verticalScroll(rememberScrollState())

    if (layout == TerrainRailLayout.TwoColumn) {
        Row(
            modifier = scrollMod,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                layersFab()
                if (hasUserLocation) locateFab()
                if (hasRoute) fitFab()
                if (showQuickStopOrbit) stopOrbitFab()
            }
            Column(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                northFab()
                zoomPill()
                moreFab()
            }
        }
    } else {
        Column(
            modifier = scrollMod,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            northFab()
            zoomPill()
            layersFab()
            if (hasUserLocation) locateFab()
            if (hasRoute) fitFab()
            if (showQuickStopOrbit) stopOrbitFab()
            moreFab()
        }
    }
}

@Composable
private fun TerrainZoomPill(
    palette: ChromePalette,
    onZoomIn: () -> Unit,
    onZoomOut: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(22.dp),
        color = palette.barBg,
        contentColor = palette.icon,
        border = BorderStroke(0.5.dp, palette.hair),
        shadowElevation = 6.dp,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            TerrainPillIconSlot(
                icon = Icons.Filled.Add,
                description = tr("Zoom in"),
                palette = palette,
                onClick = onZoomIn,
            )
            HorizontalDivider(
                modifier = Modifier.width(24.dp),
                thickness = 0.5.dp,
                color = palette.hair,
            )
            TerrainPillIconSlot(
                icon = Icons.Filled.Remove,
                description = tr("Zoom out"),
                palette = palette,
                onClick = onZoomOut,
            )
        }
    }
}

@Composable
private fun TerrainPillIconSlot(
    icon: ImageVector,
    description: String,
    palette: ChromePalette,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        modifier =
            Modifier.size(44.dp)
                .background(if (pressed) palette.pressed else Color.Transparent)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            modifier = Modifier.size(20.dp),
            tint = palette.icon,
        )
    }
}

@Composable
private fun TerrainMoreFab(
    expanded: Boolean,
    reducedMotion: Boolean,
    onClick: () -> Unit,
) {
    val dotsAlpha by
        animateFloatAsState(
            targetValue = if (expanded) 0f else 1f,
            animationSpec = tween(if (reducedMotion) 0 else 150),
            label = "terrainMoreDotsAlpha",
        )
    val closeAlpha by
        animateFloatAsState(
            targetValue = if (expanded) 1f else 0f,
            animationSpec = tween(if (reducedMotion) 0 else 150),
            label = "terrainMoreCloseAlpha",
        )
    val dotsRotation by
        animateFloatAsState(
            targetValue = if (expanded && !reducedMotion) 90f else 0f,
            animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
            label = "terrainMoreDotsRot",
        )
    val dotsScale by
        animateFloatAsState(
            targetValue = if (expanded && !reducedMotion) 0.5f else 1f,
            animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
            label = "terrainMoreDotsScale",
        )
    val closeRotation by
        animateFloatAsState(
            targetValue = if (!expanded && !reducedMotion) -90f else 0f,
            animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
            label = "terrainMoreCloseRot",
        )
    val closeScale by
        animateFloatAsState(
            targetValue = if (!expanded && !reducedMotion) 0.5f else 1f,
            animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
            label = "terrainMoreCloseScale",
        )
    val expansionState = if (expanded) tr("Expanded") else tr("Collapsed")
    ChromeFab(
        description = tr("More"),
        onClick = onClick,
        modifier = Modifier.semantics { stateDescription = expansionState },
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(
                painter = painterResource(R.drawable.chrome_menu_dots),
                contentDescription = null,
                modifier =
                    Modifier.size(22.dp).graphicsLayer {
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
                modifier =
                    Modifier.size(22.dp).graphicsLayer {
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

@Composable
private fun TerrainCameraControlsCard(
    pitchDeg: Int,
    headingText: String,
    orbit: Boolean,
    enabled: Boolean,
    stackRows: Boolean,
    palette: ChromePalette,
    onTiltLess: () -> Unit,
    onTiltMore: () -> Unit,
    onTurnLeft: () -> Unit,
    onTurnRight: () -> Unit,
    onToggleOrbit: () -> Unit,
    national: Boolean,
    onNationalMapChange: ((Boolean) -> Unit)?,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier.pointerInput(Unit) { detectTapGestures {} },
        shape = RoundedCornerShape(22.dp),
        color = palette.barBg,
        contentColor = palette.barText,
        border = BorderStroke(0.5.dp, palette.hair),
        shadowElevation = 6.dp,
    ) {
        Column(
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            CameraStepRow(
                label = tr("Tilt"),
                value = "$pitchDeg°",
                firstIcon = Icons.Filled.KeyboardArrowDown,
                firstDescription = tr("Tilt less"),
                onFirstClick = onTiltLess,
                secondIcon = Icons.Filled.KeyboardArrowUp,
                secondDescription = tr("Tilt more"),
                onSecondClick = onTiltMore,
                enabled = enabled,
                stackVertically = stackRows,
                palette = palette,
            )
            CameraStepRow(
                label = tr("Heading"),
                value = headingText,
                firstIcon = Icons.AutoMirrored.Filled.RotateLeft,
                firstDescription = tr("Turn left"),
                onFirstClick = onTurnLeft,
                secondIcon = Icons.AutoMirrored.Filled.RotateRight,
                secondDescription = tr("Turn right"),
                onSecondClick = onTurnRight,
                enabled = enabled,
                stackVertically = stackRows,
                palette = palette,
            )
            HorizontalDivider(color = palette.hair, thickness = 0.5.dp)
            OrbitToggleRow(
                orbit = orbit,
                enabled = enabled,
                palette = palette,
                onClick = onToggleOrbit,
            )
            if (onNationalMapChange != null) {
                HorizontalDivider(color = palette.hair, thickness = 0.5.dp)
                Row(
                    modifier =
                        Modifier.fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .toggleable(
                                value = national,
                                enabled = enabled,
                                role = Role.Switch,
                                onValueChange = onNationalMapChange,
                            )
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        tr("National map"),
                        color = palette.barText,
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.weight(1f),
                    )
                    ChromeSwitch(national, palette, rememberReducedMotion())
                }
            }
        }
    }
}

@Composable
private fun CameraStepRow(
    label: String,
    value: String,
    firstIcon: ImageVector,
    firstDescription: String,
    onFirstClick: () -> Unit,
    secondIcon: ImageVector,
    secondDescription: String,
    onSecondClick: () -> Unit,
    enabled: Boolean,
    stackVertically: Boolean,
    palette: ChromePalette,
) {
    val labelContent: @Composable (Modifier) -> Unit = { mod ->
        Column(mod.padding(horizontal = 4.dp)) {
            Text(
                text = label,
                color = palette.barText,
                fontSize = 13.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = value,
                color = palette.barSecondary,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
    val buttonsContent: @Composable () -> Unit = {
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            StepActionTile(
                icon = firstIcon,
                description = firstDescription,
                enabled = enabled,
                palette = palette,
                onClick = onFirstClick,
            )
            StepActionTile(
                icon = secondIcon,
                description = secondDescription,
                enabled = enabled,
                palette = palette,
                onClick = onSecondClick,
            )
        }
    }
    if (stackVertically) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp, vertical = 2.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            labelContent(Modifier.fillMaxWidth())
            buttonsContent()
        }
    } else {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            labelContent(Modifier.weight(1f))
            buttonsContent()
        }
    }
}

@Composable
private fun StepActionTile(
    icon: ImageVector,
    description: String,
    enabled: Boolean,
    palette: ChromePalette,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        modifier =
            Modifier.size(44.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(if (pressed) palette.pressed else palette.rowBg)
                .clickable(
                    enabled = enabled,
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            modifier = Modifier.size(20.dp),
            tint = palette.icon,
        )
    }
}

@Composable
private fun OrbitToggleRow(
    orbit: Boolean,
    enabled: Boolean,
    palette: ChromePalette,
    onClick: () -> Unit,
) {
    val label = if (orbit) tr("Stop orbiting") else tr("Orbit")
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(16.dp))
                .background(if (orbit) palette.rowBg else Color.Transparent)
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .semantics(mergeDescendants = true) { selected = orbit }
                .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier.size(30.dp).clip(CircleShape).background(if (orbit) palette.navy else palette.rowBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = if (orbit) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = if (orbit) Color.White else palette.icon,
            )
        }
        Text(
            text = label,
            color = palette.barText,
            fontSize = 14.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TerrainBottomChrome(
    camera: TerrainCamera,
    heading: Int,
    cardinal: String,
    hasUserLocation: Boolean,
    readout: TerrainReadoutState,
    detailsExpanded: Boolean,
    onDetailsExpandedChange: (Boolean) -> Unit,
    onRetry: () -> Unit,
    maxDetailsHeight: Dp,
    palette: ChromePalette,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier,
) {
    val chevronRotation by
        animateFloatAsState(
            targetValue = if (detailsExpanded) 180f else 0f,
            animationSpec = tween(if (reducedMotion) 0 else 200, easing = ChromeSpringEasing),
            label = "terrainDetailsChevron",
        )
    val toggleState = if (detailsExpanded) tr("Expanded") else tr("Collapsed")
    val toggleActionLabel = if (detailsExpanded) tr("Show less") else tr("Show more")

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(6.dp),
        horizontalAlignment = Alignment.Start,
    ) {
        if (readout.statusText != null) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = palette.barBg,
                contentColor = palette.barText,
                border = BorderStroke(0.5.dp, palette.hair),
                shadowElevation = 5.dp,
            ) {
                Row(
                    modifier =
                        Modifier.padding(
                            start = 12.dp,
                            end = if (readout.canRetry) 4.dp else 12.dp,
                            top = 6.dp,
                            bottom = 6.dp,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = readout.statusText,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.barText,
                        modifier = Modifier.weight(1f, fill = false).semantics { liveRegion = LiveRegionMode.Polite },
                    )
                    if (readout.canRetry) {
                        TextButton(onClick = onRetry) {
                            Text(tr("Retry"), color = palette.accentInk, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }

        // Compact readout chip that smoothly expands into full terrain & route details
        Surface(
            modifier = Modifier.pointerInput(Unit) { detectTapGestures {} },
            shape = RoundedCornerShape(if (detailsExpanded) 18.dp else 20.dp),
            color = palette.barBg.copy(alpha = if (detailsExpanded) 0.97f else 0.93f),
            contentColor = palette.barText,
            border = BorderStroke(0.5.dp, palette.hair),
            shadowElevation = 5.dp,
        ) {
            Column {
                val groundText = readout.groundMetres?.let(::formatTerrainMetres)
                val routeDistText =
                    readout.routeStats?.let { s ->
                        val approx = if (s.approximate) "≈ " else ""
                        approx + TerrainScale.distanceLabel(s.metres.coerceAtLeast(0.0))
                    }
                Row(
                    modifier =
                        Modifier.heightIn(min = 44.dp)
                            .clickable(
                                role = Role.Button,
                                onClickLabel = toggleActionLabel,
                                onClick = { onDetailsExpandedChange(!detailsExpanded) },
                            )
                            .semantics(mergeDescendants = true) { stateDescription = toggleState }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FlowRow(
                        modifier = Modifier.weight(1f, fill = false),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        readout.scaleBar?.let { bar ->
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                TerrainScaleGraphic(widthDp = bar.widthDp.dp, color = palette.barText)
                                Text(
                                    text = bar.label,
                                    fontSize = 12.5.sp,
                                    lineHeight = 16.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = palette.barText,
                                    maxLines = 1,
                                )
                            }
                        }
                        if (groundText != null) {
                            Text(
                                text = groundText,
                                fontSize = 12.5.sp,
                                lineHeight = 16.sp,
                                fontWeight = FontWeight.Medium,
                                color = palette.barSecondary,
                                maxLines = 1,
                            )
                        }
                        if (routeDistText != null) {
                            Text(
                                text = routeDistText,
                                fontSize = 12.5.sp,
                                lineHeight = 16.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.accentInk,
                                maxLines = 1,
                            )
                        }
                        if (readout.scaleBar == null && groundText == null && routeDistText == null) {
                            Text(
                                text = tr("Details"),
                                fontSize = 13.sp,
                                lineHeight = 17.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.barText,
                                maxLines = 1,
                            )
                        }
                    }
                    Icon(
                        painter = painterResource(R.drawable.chrome_chevron_down),
                        contentDescription = null,
                        modifier = Modifier.size(12.dp).graphicsLayer { rotationZ = chevronRotation },
                        tint = palette.barSecondary,
                    )
                }

                AnimatedVisibility(
                    visible = detailsExpanded,
                    enter =
                        if (reducedMotion) {
                            fadeIn(tween(0))
                        } else {
                            expandVertically(tween(220, easing = ChromeSpringEasing)) + fadeIn(tween(150))
                        },
                    exit =
                        if (reducedMotion) {
                            fadeOut(tween(0))
                        } else {
                            shrinkVertically(tween(180, easing = ChromeSpringEasing)) + fadeOut(tween(120))
                        },
                ) {
                    Column {
                        HorizontalDivider(color = palette.hair, thickness = 0.5.dp)
                        Column(
                            modifier =
                                Modifier.heightIn(max = maxDetailsHeight)
                                    .verticalScroll(rememberScrollState())
                                    .padding(horizontal = 12.dp, vertical = 9.dp),
                            verticalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            val style = MaterialTheme.typography.bodySmall
                            Text(
                                text = "${tr("Ground at centre")}: ${groundText ?: "–"}",
                                style = style,
                                color = palette.barText,
                            )
                            if (hasUserLocation) {
                                Text(
                                    text =
                                        "${tr("Your position")}: ${readout.userMetres?.let(::formatTerrainMetres) ?: "–"}",
                                    style = style,
                                    color = palette.barText,
                                )
                            }
                            Text(
                                text =
                                    "${tr("Tilt")} ${camera.pitchDeg.roundToInt()}° · ${tr("Heading")} $heading° $cardinal",
                                style = style,
                                color = palette.barText,
                            )
                            readout.routeStats?.let { s ->
                                val approx = if (s.approximate) "≈ " else ""
                                Text(
                                    text =
                                        "${tr("Route")}: $approx${TerrainScale.distanceLabel(s.metres.coerceAtLeast(0.0))}",
                                    style = style,
                                    fontWeight = FontWeight.SemiBold,
                                    color = palette.barText,
                                )
                                if (s.ascentM != null && s.descentM != null) {
                                    Text(
                                        text =
                                            "↑ ${formatTerrainMetres(s.ascentM)}  ↓ ${formatTerrainMetres(s.descentM)}",
                                        style = style,
                                        color = palette.barText,
                                    )
                                }
                                if (s.minM != null && s.maxM != null) {
                                    Text(
                                        text =
                                            "${tr("Lowest")} ${formatTerrainMetres(s.minM)} · ${tr("Highest")} ${formatTerrainMetres(s.maxM)}",
                                        style = style,
                                        color = palette.barSecondary,
                                    )
                                }
                            }
                            Text(
                                text =
                                    when {
                                        readout.satellite -> tr("SWISSIMAGE aerial images")
                                        readout.national -> tr("National map")
                                        else -> "swissTLM 3D"
                                    },
                                style = style,
                                color = palette.barSecondary,
                            )
                        }
                    }
                }
            }
        }

        // Always-visible compact attribution badge
        Surface(
            shape = RoundedCornerShape(10.dp),
            color = palette.barBg.copy(alpha = 0.86f),
            contentColor = palette.barSecondary,
            border = BorderStroke(0.5.dp, palette.hair),
        ) {
            Text(
                text = readout.attribution,
                fontSize = 10.sp,
                lineHeight = 13.sp,
                color = palette.barSecondary,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
            )
        }
    }
}

@Composable
private fun TerrainScaleGraphic(widthDp: Dp, color: Color) {
    Canvas(Modifier.width(widthDp).height(6.dp)) {
        val stroke = 1.75.dp.toPx()
        val y = size.height - stroke / 2f
        val leftX = stroke / 2f
        val rightX = (size.width - stroke / 2f).coerceAtLeast(leftX)
        drawLine(color, Offset(leftX, y), Offset(rightX, y), strokeWidth = stroke, cap = StrokeCap.Round)
        drawLine(color, Offset(leftX, 0f), Offset(leftX, y), strokeWidth = stroke, cap = StrokeCap.Round)
        drawLine(color, Offset(rightX, 0f), Offset(rightX, y), strokeWidth = stroke, cap = StrokeCap.Round)
    }
}

internal fun formatTerrainMetres(value: Double): String = "${value.roundToInt()} m"
