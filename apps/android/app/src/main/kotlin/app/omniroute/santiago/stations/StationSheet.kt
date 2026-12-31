package app.omniroute.santiago.stations

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.gestures.snapping.SnapPosition
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Accessible
import androidx.compose.material.icons.automirrored.filled.DirectionsBike
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.automirrored.filled.FormatListBulleted
import androidx.compose.material.icons.automirrored.filled.NavigateBefore
import androidx.compose.material.icons.automirrored.filled.NavigateNext
import androidx.compose.material.icons.automirrored.filled.TrendingUp
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Apartment
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.CenterFocusStrong
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Elevator
import androidx.compose.material.icons.filled.Escalator
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Height
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.Stairs
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material.icons.filled.Train
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.board.BoardingCoach
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.indoor.IndoorSession
import app.omniroute.santiago.indoor.IndoorStation
import app.omniroute.santiago.indoor.SignMatch
import app.omniroute.santiago.ui.SantiagoColors
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val RouteGold = Color(0xFFFFC928)
private val RouteInk = Color(0xFF14161A)
private val EscalatorUpTileLight = Color(0xFFDFF3EF)
private val EscalatorUpInkLight = Color(0xFF0B6E61)
private val EscalatorUpInkDark = Color(0xFF7FD9C9)
private val EscalatorDownTileLight = Color(0xFFFFF0DC)
private val EscalatorDownInkLight = Color(0xFF8C4A00)
private val EscalatorDownInkDark = Color(0xFFFFBC6B)
private val StairsTileLight = Color(0xFFEFE9DD)
private val StairsInkLight = Color(0xFF5D5446)
private val StairsInkDark = Color(0xFFD9CCB4)
private val LiftTileLight = Color(0xFFE0EDFB)
private val LiftInkLight = Color(0xFF1D5EA8)
private val LiftInkDark = Color(0xFF9CC6F5)
private val ArriveTileLight = Color(0xFFFDE6E9)
private val ArriveInkLight = Color(0xFFB01B30)
private val ArriveInkDark = Color(0xFFFF9AA8)
private val NoticeBgLight = Color(0xFFFFF4E0)
private val NoticeInkLight = Color(0xFF6B3A00)
private val NoticeBgDark = Color(0xFF3A2A14)
private val NoticeInkDark = Color(0xFFFFDFAA)

internal fun stationStepIcon(k: StationRouter.StepKind?): ImageVector =
    when (k) {
        StationRouter.StepKind.STAIRS -> Icons.Filled.Stairs
        StationRouter.StepKind.ESCALATOR -> Icons.Filled.Escalator
        StationRouter.StepKind.ELEVATOR -> Icons.Filled.Elevator
        StationRouter.StepKind.RAMP -> Icons.AutoMirrored.Filled.TrendingUp
        StationRouter.StepKind.ARRIVE -> Icons.Filled.Flag
        else -> Icons.AutoMirrored.Filled.DirectionsWalk
    }

private fun stepKindPalette(kind: StationRouter.StepKind?, dir: String?, colors: SantiagoColors): Pair<Color, Color> {
    if (colors.isDark) {
        return when (kind) {
            StationRouter.StepKind.ESCALATOR ->
                if (dir == "down") Color(0xFF3B2814) to EscalatorDownInkDark
                else Color(0xFF143530) to EscalatorUpInkDark
            StationRouter.StepKind.STAIRS,
            StationRouter.StepKind.RAMP -> Color(0xFF343028) to StairsInkDark
            StationRouter.StepKind.ELEVATOR -> Color(0xFF182C44) to LiftInkDark
            StationRouter.StepKind.ARRIVE -> Color(0xFF3F1C24) to ArriveInkDark
            else -> colors.pressed to colors.barText
        }
    }
    return when (kind) {
        StationRouter.StepKind.ESCALATOR ->
            if (dir == "down") EscalatorDownTileLight to EscalatorDownInkLight
            else EscalatorUpTileLight to EscalatorUpInkLight
        StationRouter.StepKind.STAIRS,
        StationRouter.StepKind.RAMP -> StairsTileLight to StairsInkLight
        StationRouter.StepKind.ELEVATOR -> LiftTileLight to LiftInkLight
        StationRouter.StepKind.ARRIVE -> ArriveTileLight to ArriveInkLight
        else -> colors.pressed to colors.barText
    }
}

/** 44dp circular floating icon button styled after `.stv-close` / `.fab` in `station-view.css` & `index.html`. */
@Composable
internal fun StationCircleButton(
    icon: ImageVector,
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
) {
    val colors = santiagoColors
    val bg = if (active) colors.barText else colors.barBg
    val fg = if (active) colors.barBg else colors.barText
    Surface(
        onClick = onClick,
        modifier =
            modifier.size(44.dp).semantics {
                contentDescription = description
                if (active) selected = true
            },
        shape = CircleShape,
        color = bg,
        contentColor = fg,
        border = BorderStroke(0.5.dp, colors.hair),
        shadowElevation = 4.dp,
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp))
        }
    }
}

/** 44dp pill button matching `.stv-btn` and `.stv-btn.stv-primary` in `station-view.css`. */
@Composable
internal fun StationPillButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    primary: Boolean = false,
    active: Boolean = false,
    enabled: Boolean = true,
    description: String? = null,
    content: @Composable () -> Unit,
) {
    val colors = santiagoColors
    val bg =
        when {
            primary -> colors.barText
            active -> colors.pressed
            else -> colors.sheetBg
        }
    val fg =
        when {
            primary -> colors.sheetBg
            !enabled -> colors.barSecondary.copy(alpha = 0.5f)
            else -> colors.barText
        }
    val borderColor =
        when {
            primary -> colors.barText
            active -> colors.barText
            else -> colors.hair
        }
    Surface(
        onClick = onClick,
        enabled = enabled,
        modifier =
            modifier
                .defaultMinSize(minWidth = 44.dp, minHeight = 44.dp)
                .then(
                    if (description != null) {
                        Modifier.semantics {
                            contentDescription = description
                            if (active) selected = true
                        }
                    } else if (active) {
                        Modifier.semantics { selected = true }
                    } else Modifier,
                ),
        shape = RoundedCornerShape(22.dp),
        color = bg,
        contentColor = fg,
        border = BorderStroke(if (active && !primary) 1.5.dp else 1.dp, borderColor),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            content()
        }
    }
}

@Composable
internal fun StationIconPillButton(
    icon: ImageVector,
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    enabled: Boolean = true,
) {
    val colors = santiagoColors
    val fg = if (!enabled) colors.barSecondary.copy(alpha = 0.4f) else colors.barText
    Surface(
        onClick = onClick,
        enabled = enabled,
        modifier =
            modifier.size(44.dp).semantics {
                contentDescription = description
                if (active) selected = true
            },
        shape = CircleShape,
        color = if (active) colors.pressed else colors.sheetBg,
        contentColor = fg,
        border = BorderStroke(if (active) 1.5.dp else 1.dp, if (active) colors.barText else colors.hair),
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp))
        }
    }
}

/**
 * Floating top header mirroring `.stv-top` in `apps/web/src/station-view.ts` and `station-view.css`:
 * - 44dp close circle on the left;
 * - floating station card with title, single authoritative route summary (`190 m · 2 min · 1 changement d'étage`), and
 *   compact indoor position indicator (`.stv-you`);
 * - steps aside cleanly during play-through or first-person mode (keeping Close accessible).
 */
@Composable
internal fun StationTopHeader(
    state: StationViewState,
    titleFallback: String?,
    indoorShown: IndoorSession.Shown?,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val language = currentTranslationSnapshot().language
    val model = state.loaded?.model
    val r = state.route
    val busy = state.playing || state.pov
    val levelWord = trStation("Level {1}")

    Row(
        modifier = modifier,
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        StationCircleButton(
            icon = Icons.Filled.Close,
            description = trStation("Close the 3D view"),
            onClick = onBack,
        )
        if (!busy) {
            val stationTitle = model?.name ?: titleFallback ?: trStation("Station")
            val focusLv = state.focusLevel?.let { fid -> model?.levels?.firstOrNull { abs(it.id - fid) < 0.05 } }
            val subText: String? =
                when {
                    focusLv != null -> formatFloorChipLabel(focusLv, language, levelWord)
                    r != null && state.step == null -> {
                        val changes = routeFloorChanges(r).size
                        val floorsText = formatFloorChangeSummary(changes, language, trStation("all on one floor"))
                        // The route length is already rounded to metres. Instruction
                        // wording rounds to tens, which overstates short platform walks.
                        "${r.length} m · ${fmtDuration(r.seconds)} · $floorsText"
                    }
                    r != null && state.step != null -> null
                    else -> trStation("In the station")
                }
            val indoorLine: Pair<String, Boolean>? = indoorShown?.let { shown ->
                fun lvLabel(id: Double): String {
                    val raw = model?.levelInfo(id)?.name?.takeIf { it.isNotEmpty() }
                    return if (raw != null) translateStationLevelName(raw, language) ?: raw
                    else levelWord.replace("{1}", model?.levels.orEmpty().tag(id))
                }
                if (shown.levelSure && shown.level != null) {
                    "${lvLabel(shown.level)} · ±${shown.accuracy.roundToInt()} m" to true
                } else {
                    val top =
                        shown.levelProbs.take(2).joinToString(" " + trStation("or") + " ") { (id, p) ->
                            "${model?.levels.orEmpty().tag(id)} (${(p * 100).roundToInt()} %)"
                        }
                    (trStation("Floor unsure") + if (top.isNotEmpty()) ": $top" else "") to false
                }
            }

            Surface(
                shape = RoundedCornerShape(14.dp),
                color = colors.barBg,
                contentColor = colors.barText,
                border = BorderStroke(0.5.dp, colors.hair),
                shadowElevation = 4.dp,
            ) {
                Column(Modifier.padding(horizontal = 12.dp, vertical = 7.dp)) {
                    Text(
                        text = stationTitle,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.semantics { heading() },
                    )
                    if (subText != null) {
                        Text(
                            text = subText,
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.barSecondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (indoorLine != null) {
                        Row(
                            modifier = Modifier.padding(top = 2.dp).semantics { liveRegion = LiveRegionMode.Polite },
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(
                                Modifier.size(9.dp)
                                    .clip(CircleShape)
                                    .background(if (indoorLine.second) colors.you else colors.barSecondary)
                                    .border(1.5.dp, colors.barBg, CircleShape),
                            )
                            Text(
                                text = indoorLine.first,
                                style = MaterialTheme.typography.labelMedium,
                                color = if (indoorLine.second) colors.barText else colors.barSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * Web-faithful vertical floor rail (`.stv-floors`) showing tabular floor numbers (`+1`, `0`, `−1`), route-used gold
 * dot, indoor-position blue ring and probability bar, plus whole-way / whole-station reset button.
 */
@Composable
internal fun StationFloorRail(
    state: StationViewState,
    floors: List<RailFloorItem>,
    maxHeight: Dp = Dp.Unspecified,
    modifier: Modifier = Modifier,
) {
    if (floors.isEmpty() || state.pov || state.playing) return
    val colors = santiagoColors
    val density = LocalDensity.current
    val hasRoute = state.route != null
    val wholeSelected =
        state.focusLevel == null && state.step == null && !state.frameOnTrain && state.trainFloor == null

    val targetIndex =
        remember(floors) {
            floors.indexOfFirst { it.isFocused }.takeIf { it >= 0 }
                ?: floors.indexOfFirst { it.isActiveContext }.takeIf { it >= 0 }
                ?: floors.indexOfFirst { it.usedByRoute }.takeIf { it >= 0 }
                ?: floors.indexOfFirst { it.isHere }.takeIf { it >= 0 }
                ?: floors.indexOfFirst { abs(it.level.id) < 0.05 }.takeIf { it >= 0 }
                ?: 0
        }
    // Round the viewport to whole rows in physical pixels. The remaining height varies
    // with the station sheet and camera buttons, and 44 dp is not always an integer pixel count.
    val lineHeight = MaterialTheme.typography.labelLarge.lineHeight
    val rowHeight = maxOf(44.dp, with(density) { lineHeight.toDp() } + 12.dp)
    BoxWithConstraints(
        modifier = modifier.then(if (maxHeight != Dp.Unspecified) Modifier.heightIn(max = maxHeight) else Modifier),
    ) {
        val total = floors.size + 1
        val rowPx = with(density) { rowHeight.roundToPx() }.coerceAtLeast(1)
        val padPx = with(density) { 4.dp.roundToPx() }
        val count = ((constraints.maxHeight - 2 * padPx) / rowPx).coerceIn(1, total)
        val first = (targetIndex - (count - 1) / 2).coerceIn(0, total - count)
        val scroll = rememberLazyListState(initialFirstVisibleItemIndex = first)
        LaunchedEffect(targetIndex, total, count) { scroll.scrollToItem(first) }

        Surface(
            shape = RoundedCornerShape(16.dp),
            color = colors.barBg,
            contentColor = colors.barText,
            border = BorderStroke(0.5.dp, colors.hair),
            shadowElevation = 4.dp,
        ) {
            LazyColumn(
                state = scroll,
                modifier = Modifier.padding(4.dp).height(with(density) { (count * rowPx).toDp() }),
                horizontalAlignment = Alignment.CenterHorizontally,
                flingBehavior = rememberSnapFlingBehavior(scroll, SnapPosition.Start),
            ) {
                items(floors, key = { it.level.id }) { item ->
                    val bg =
                        when {
                            item.isFocused -> colors.barText
                            item.isActiveContext -> colors.pressed
                            else -> Color.Transparent
                        }
                    val fg = if (item.isFocused) colors.barBg else colors.barText
                    val youColor = colors.you
                    val pillShape = RoundedCornerShape(12.dp)
                    Box(
                        modifier =
                            Modifier.height(rowHeight)
                                .widthIn(min = 44.dp)
                                .clip(pillShape)
                                .background(bg)
                                .then(
                                    when {
                                        item.isHere -> Modifier.border(2.dp, youColor, pillShape)
                                        item.isActiveContext ->
                                            Modifier.border(1.dp, colors.barText.copy(alpha = 0.5f), pillShape)
                                        else -> Modifier
                                    },
                                )
                                .drawBehind {
                                    if (item.probability >= 0.05f) {
                                        val barH = 24.dp.toPx() * item.probability
                                        drawRect(
                                            color = youColor,
                                            topLeft = Offset(3.dp.toPx(), size.height - 6.dp.toPx() - barH),
                                            size = Size(3.5.dp.toPx(), barH),
                                        )
                                    }
                                    if (item.usedByRoute || item.isActiveContext) {
                                        drawCircle(
                                            color = RouteGold,
                                            radius = 3.5.dp.toPx(),
                                            center = Offset(size.width - 7.dp.toPx(), 8.dp.toPx()),
                                        )
                                    }
                                }
                                .clickable(role = Role.Button) {
                                    state.chooseFloor(if (item.isFocused) null else item.level.id)
                                }
                                .semantics {
                                    contentDescription = item.displayName
                                    selected = item.isFocused
                                }
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = item.tag,
                            modifier = Modifier.clearAndSetSemantics {},
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                            color = fg,
                            maxLines = 1,
                        )
                    }
                }
                item(key = "whole") {
                    val wholeDesc = trStation(if (hasRoute) "The whole way" else "The whole station")
                    Box(
                        modifier =
                            Modifier.size(width = 44.dp, height = rowHeight)
                                .clip(RoundedCornerShape(12.dp))
                                .background(if (wholeSelected) colors.barText else Color.Transparent)
                                .clickable(role = Role.Button) {
                                    state.chooseFloor(null)
                                    if (hasRoute) state.wholeWay() else state.showWholeStation()
                                }
                                .semantics {
                                    contentDescription = wholeDesc
                                    selected = wholeSelected
                                },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.Filled.CenterFocusStrong,
                            contentDescription = null,
                            tint = if (wholeSelected) colors.barBg else colors.barText,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
            }
        }
    }
}

/** Grouped Santiago camera pill controls (zoom, whole station, show train; or first-person strides). */
@Composable
internal fun StationCameraControls(
    state: StationViewState,
    reduceMotion: Boolean,
    modifier: Modifier = Modifier,
    viewportAspect: Double = 1.0,
    viewportInsets: StationViewportInsets = StationViewportInsets.NONE,
    maxHeight: Dp = Dp.Unspecified,
) {
    val colors = santiagoColors
    Surface(
        modifier = modifier.then(if (maxHeight != Dp.Unspecified) Modifier.heightIn(max = maxHeight) else Modifier),
        shape = RoundedCornerShape(16.dp),
        color = colors.barBg,
        contentColor = colors.barText,
        border = BorderStroke(0.5.dp, colors.hair),
        shadowElevation = 4.dp,
    ) {
        Column(
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(3.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            if (state.pov) {
                val m = StationFirstPerson.STRIDE.toInt()
                CameraControlSlot(Icons.Filled.KeyboardArrowUp, trf("Walk on {1} m", m)) {
                    state.stride(StationFirstPerson.STRIDE)
                }
                HorizontalDivider(Modifier.width(28.dp), color = colors.hair)
                CameraControlSlot(Icons.Filled.KeyboardArrowDown, trf("Walk back {1} m", m)) {
                    state.stride(-StationFirstPerson.STRIDE)
                }
            } else {
                CameraControlSlot(Icons.Filled.Add, trStation("Zoom in")) {
                    val base = state.fly?.to ?: state.camera
                    state.beginFly(
                        base.zoomed(1.0 / 1.4, viewportAspect, viewportInsets.centerNdcX, viewportInsets.centerNdcY),
                        reduceMotion,
                    )
                }
                HorizontalDivider(Modifier.width(28.dp), color = colors.hair)
                CameraControlSlot(Icons.Filled.Remove, trStation("Zoom out")) {
                    val base = state.fly?.to ?: state.camera
                    state.beginFly(
                        base.zoomed(1.4, viewportAspect, viewportInsets.centerNdcX, viewportInsets.centerNdcY),
                        reduceMotion,
                    )
                }
                HorizontalDivider(Modifier.width(28.dp), color = colors.hair)
                CameraControlSlot(
                    Icons.Filled.Apartment,
                    trStation("Show the whole station"),
                    active = state.frameWhole,
                ) {
                    state.showWholeStation()
                }
                if (state.train?.cars?.isNotEmpty() == true) {
                    HorizontalDivider(Modifier.width(28.dp), color = colors.hair)
                    CameraControlSlot(Icons.Filled.Train, trStation("Show the train"), active = state.frameOnTrain) {
                        state.showTrain()
                    }
                }
            }
        }
    }
}

@Composable
private fun CameraControlSlot(
    icon: ImageVector,
    description: String,
    active: Boolean = false,
    onClick: () -> Unit,
) {
    val colors = santiagoColors
    Box(
        modifier =
            Modifier.size(width = 44.dp, height = 40.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (active) colors.pressed else Color.Transparent)
                .clickable(role = Role.Button, onClick = onClick)
                .semantics {
                    contentDescription = description
                    if (active) selected = true
                },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = null, tint = colors.barText, modifier = Modifier.size(20.dp))
    }
}

/**
 * Rounded 36dp step-kind badge with optional `↑` / `↓` corner pip, mirroring `.stv-kind` and `.stv-dir` in
 * `station-view.css`.
 */
@Composable
internal fun StepKindBadge(
    kind: StationRouter.StepKind?,
    dir: String? = null,
    tileSize: Dp = 36.dp,
    iconSize: Dp = 20.dp,
) {
    val colors = santiagoColors
    val (bg, fg) = stepKindPalette(kind, dir, colors)
    Box(Modifier.size(tileSize)) {
        Box(
            modifier = Modifier.matchParentSize().clip(RoundedCornerShape(10.dp)).background(bg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(stationStepIcon(kind), contentDescription = null, tint = fg, modifier = Modifier.size(iconSize))
        }
        if (dir == "up" || dir == "down") {
            Box(
                modifier =
                    Modifier.align(Alignment.BottomEnd)
                        .size(if (tileSize >= 34.dp) 16.dp else 13.dp)
                        .clip(CircleShape)
                        .background(colors.barText),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (dir == "up") Icons.Filled.ArrowUpward else Icons.Filled.ArrowDownward,
                    contentDescription = null,
                    tint = colors.sheetBg,
                    modifier = Modifier.size(if (tileSize >= 34.dp) 10.dp else 8.dp),
                )
            }
        }
    }
}

/**
 * Web-faithful bottom/side guidance sheet (`.stv-sheet`) with `PEEK` / `HALF` / `FULL` detents, clear primary route and
 * step focal hierarchy, wrapping 44dp controls, boarding formation strip, compact From/To selector, and scrollable full
 * details/steps so nothing is lost at large font scales or on horizontal screens.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun StationGuidanceSheet(
    state: StationViewState,
    snap: StationSheetSnap,
    onSnapChange: (StationSheetSnap) -> Unit,
    maxHeight: Dp,
    isHorizontal: Boolean,
    onStepFreeChange: ((Boolean) -> Unit)?,
    boarding: BoardingCoaches?,
    uic: String?,
    indoor: IndoorStation?,
    onScanSign: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reducedMotion = isReducedMotion
    val language = currentTranslationSnapshot().language
    val model = state.loaded?.model
    val solid = state.loaded?.solid
    val r = state.route
    var dragAccumPx by remember { mutableFloatStateOf(0f) }

    val shape = if (isHorizontal) RoundedCornerShape(20.dp) else RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp)
    val signWords =
        remember(language) {
            listOf(
                "On platform",
                "On one of the platforms",
                "sector",
                "Sign to platforms",
                "Sign to platform",
                "near the way there",
                "Sign to exit",
                "Exit",
                "Passage",
                "Departure board",
                "platform",
                "Shop or service",
                "places",
                "Nothing on this sign matches this station.",
            )
        }
    val translatedSignWords = signWords.associateWith { trStation(it) }
    val signFeedback =
        indoor?.lastSign?.let { sr ->
            if (sr.repeated) trStation("This sign was already counted.")
            else SignMatch.explain(sr.match) { w -> translatedSignWords[w] ?: w }
        }

    Surface(
        modifier = modifier.heightIn(max = maxHeight).animateContentSize(SantiagoMotion.sizeSpring(reducedMotion)),
        shape = shape,
        color = colors.sheetBg,
        contentColor = colors.barText,
        border = BorderStroke(0.5.dp, colors.hair),
        shadowElevation = 10.dp,
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().then(if (!isHorizontal) Modifier.navigationBarsPadding() else Modifier),
        ) {
            // Drag/tap grip handle (.stv-grip: 44dp touch target, 40x5dp pill)
            val gripDesc =
                trStation(if (snap == StationSheetSnap.FULL) "Show less of the card" else "Show more of the card")
            Box(
                modifier =
                    Modifier.fillMaxWidth()
                        .height(32.dp)
                        .draggable(
                            orientation = Orientation.Vertical,
                            state = rememberDraggableState { delta -> dragAccumPx += delta },
                            onDragStarted = { dragAccumPx = 0f },
                            onDragStopped = { velocity ->
                                when {
                                    dragAccumPx < -48f || velocity < -600f -> {
                                        val up =
                                            if (snap == StationSheetSnap.PEEK) StationSheetSnap.HALF
                                            else StationSheetSnap.FULL
                                        onSnapChange(up)
                                        if (up == StationSheetSnap.FULL && r != null) state.showAllSteps = true
                                    }
                                    dragAccumPx > 48f || velocity > 600f -> {
                                        val down =
                                            if (snap == StationSheetSnap.FULL) StationSheetSnap.HALF
                                            else StationSheetSnap.PEEK
                                        if (snap == StationSheetSnap.FULL) state.showAllSteps = false
                                        onSnapChange(down)
                                    }
                                }
                                dragAccumPx = 0f
                            },
                        )
                        .clickable(role = Role.Button) {
                            val next = snap.next()
                            state.showAllSteps = (next == StationSheetSnap.FULL && r != null)
                            onSnapChange(next)
                        }
                        .semantics { contentDescription = gripDesc },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    Modifier.size(width = 40.dp, height = 5.dp)
                        .clip(RoundedCornerShape(3.dp))
                        .background(colors.barSecondary.copy(alpha = 0.55f)),
                )
            }

            // Scrollable sheet body so large font scales and horizontal screens never clip details or steps
            Column(
                modifier =
                    Modifier.fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(start = 14.dp, end = 14.dp, bottom = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // 1. Route-specific warning banner ONLY (closures/accessibility compromises on THIS route, never
                // generic station clutter)
                r?.notice?.let { routeNotice ->
                    Row(
                        modifier =
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(if (colors.isDark) NoticeBgDark else NoticeBgLight)
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            Icons.Filled.Warning,
                            contentDescription = null,
                            tint = if (colors.isDark) NoticeInkDark else NoticeInkLight,
                            modifier = Modifier.size(18.dp),
                        )
                        Text(
                            text = trStep(routeNotice),
                            style = MaterialTheme.typography.bodySmall,
                            color = if (colors.isDark) NoticeInkDark else NoticeInkLight,
                            maxLines = if (snap == StationSheetSnap.PEEK) 1 else 4,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }

                // 2. Primary Focal Guidance Block (Overview, Active Step, Focused Floor, or Empty/Loading)
                PrimaryGuidanceBlock(
                    state = state,
                    snap = snap,
                    onExpandSteps = {
                        val opening = !state.showAllSteps
                        state.showAllSteps = opening
                        onSnapChange(if (opening) StationSheetSnap.FULL else StationSheetSnap.HALF)
                    },
                )

                // 3. Boarding / Your Train Formation Section
                if (boarding != null && !state.pov) {
                    if (snap == StationSheetSnap.PEEK) {
                        BoardingPeekLine(state, boarding)
                    } else if (state.step == null || snap == StationSheetSnap.FULL) {
                        HorizontalDivider(color = colors.hair)
                        BoardingSection(state, boarding, uic)
                    }
                }

                // 4. Compact Route Ends & Options (shown in HALF and FULL, or when no route is chosen yet)
                if (model?.layoutNote == null && (snap != StationSheetSnap.PEEK || r == null)) {
                    HorizontalDivider(color = colors.hair)
                    CompactRouteEndsBar(state)
                    OptionsAndSignRow(
                        state = state,
                        showExtendedControls = snap == StationSheetSnap.FULL,
                        onStepFreeChange = onStepFreeChange,
                        onScanSign = onScanSign,
                    )
                    if (signFeedback != null) {
                        Text(
                            text = signFeedback,
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.barSecondary,
                            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        )
                    }
                }

                // 5. Full Step List & Quiet Translated Station Details (when All steps / FULL is open)
                if (r != null && (state.showAllSteps || snap == StationSheetSnap.FULL)) {
                    HorizontalDivider(color = colors.hair)
                    StepListSection(state, r)
                    val evalDay = state.prefs.day ?: StationRouter.today()
                    val stationNotices by
                        produceState(emptyList<String>(), model, evalDay) {
                            value = withContext(Dispatchers.Default) { model?.rules?.notices(evalDay).orEmpty() }
                        }
                    val layoutNote = layoutText(model)
                    if (layoutNote != null || stationNotices.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            if (layoutNote != null) {
                                Text(
                                    text = layoutNote,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.barSecondary,
                                )
                            }
                            stationNotices.forEach { n ->
                                Text(
                                    text = trStep(n),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.barSecondary,
                                )
                            }
                        }
                    }
                    val sources =
                        remember(model, solid) {
                            (model?.attribution.orEmpty() + solid?.attribution.orEmpty()).distinct().joinToString(" · ")
                        }
                    if (sources.isNotEmpty()) {
                        Text(
                            text = sources,
                            style = MaterialTheme.typography.labelSmall,
                            color = colors.barSecondary,
                        )
                    }
                }
            }
        }
    }
}

/** How the layout of a station without a model is drawn; null: the station has a model. */
@Composable
private fun layoutText(model: Station3D.Model?): String? =
    model?.layoutNote?.lines()?.map { trStation(it) }?.joinToString(" · ")

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PrimaryGuidanceBlock(
    state: StationViewState,
    snap: StationSheetSnap,
    onExpandSteps: () -> Unit,
) {
    val colors = santiagoColors
    val language = currentTranslationSnapshot().language
    val model = state.loaded?.model
    val r = state.route
    val levelWord = trStation("Level {1}")

    when {
        state.routing -> {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                androidx.compose.material3.CircularProgressIndicator(
                    Modifier.size(18.dp),
                    strokeWidth = 2.dp,
                    color = colors.userBlue,
                )
                Text(
                    trStation("Finding your way…"),
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.barText,
                )
            }
        }
        state.routeError != null -> {
            Text(
                text = trStation(state.routeError ?: ""),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.alert,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
        }
        r == null -> {
            val focusLv = state.focusLevel?.let { fid -> model?.levels?.firstOrNull { abs(it.id - fid) < 0.05 } }
            if (focusLv != null) {
                Text(
                    text = formatFloorChipLabel(focusLv, language, levelWord),
                    style = MaterialTheme.typography.titleMedium,
                    color = colors.barText,
                    modifier = Modifier.semantics { heading() },
                )
                Text(
                    trStation("The floors above are lifted away."),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                )
            } else {
                val layoutNote = layoutText(model)
                if (layoutNote != null) {
                    // (no ways are mapped here: there is no walk to choose)
                    Text(
                        text = layoutNote,
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.barText,
                    )
                    return
                }
                Text(
                    text =
                        if (state.from == null && state.to == null) {
                            trStation("Find your way: choose where you start and where you go, or tap a platform.")
                        } else {
                            trStation("Choose the other end of your walk.")
                        },
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.barSecondary,
                )
            }
        }
        else -> {
            val cur = state.currentStep
            val focusLv = state.focusLevel?.let { fid -> model?.levels?.firstOrNull { abs(it.id - fid) < 0.05 } }

            if (focusLv != null && cur == null) {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = formatFloorChipLabel(focusLv, language, levelWord),
                        style = MaterialTheme.typography.titleMedium,
                        color = colors.barText,
                        modifier = Modifier.semantics { heading() },
                    )
                    Text(
                        trStation("The floors above are lifted away."),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.barSecondary,
                    )
                }
            } else if (cur == null) {
                // Route overview: clear destination headline + floor-change chips (no duplicate 2 min · 190 m!)
                val headline =
                    when {
                        r.same -> trStation("You are already there.")
                        state.to != null -> trf("The way to {1}", pointLabel(state.to))
                        else -> trf("The whole way · {1} steps", r.steps.size)
                    }
                Column(
                    modifier = Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = headline,
                        style = MaterialTheme.typography.titleMedium,
                        color = colors.barText,
                        maxLines = if (snap == StationSheetSnap.PEEK) 2 else 3,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.semantics { heading() },
                    )
                    if (snap != StationSheetSnap.PEEK) {
                        val changes = remember(r) { routeFloorChanges(r) }
                        if (changes.isNotEmpty()) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                changes.forEach { ch ->
                                    FloorChangeChip(ch)
                                }
                            }
                        }
                        r.fromAssumed?.let { assumed ->
                            Text(
                                text = trStation("Starts") + " " + trStep(assumed.text),
                                style = MaterialTheme.typography.bodySmall,
                                color = colors.barSecondary,
                            )
                        }
                    }
                }
                if (snap != StationSheetSnap.PEEK) {
                    StartSectorPickerRow(state)
                }
            } else {
                // Active step view: kind-tinted 36dp badge + bold instruction + concise step meta + "Then:" preview
                val stepIdx = state.step ?: 0
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    StepKindBadge(cur.kind, cur.dir)
                    Column(
                        modifier =
                            Modifier.weight(1f).semantics(mergeDescendants = true) {
                                liveRegion = LiveRegionMode.Polite
                            },
                    ) {
                        Text(
                            text = trStep(cur.text) + if (cur.warn) " ⚠" else "",
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.Bold,
                            color = if (cur.warn) colors.warn else colors.barText,
                            maxLines = if (snap == StationSheetSnap.PEEK) 2 else 5,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (snap != StationSheetSnap.PEEK) {
                            val floors = r.markers[stepIdx]
                            val lvPart =
                                if (cur.level.roundToInt() != cur.toLevel.roundToInt()) {
                                    "${levelWord.replace("{1}", formatLevelTag(floors.number))} → ${formatLevelTag(floors.toNumber)}"
                                } else {
                                    levelWord.replace("{1}", formatLevelTag(floors.number))
                                }
                            val meta = buildList {
                                add(trf("Step {1} of {2}", stepIdx + 1, r.steps.size))
                                add(lvPart)
                                if (cur.showSeparateDistance) add("${cur.len} m")
                            }
                                .joinToString(" · ")
                            Text(meta, style = MaterialTheme.typography.bodySmall, color = colors.barSecondary)
                        }
                    }
                }
                val nextStep = r.steps.getOrNull(stepIdx + 1)
                if (snap != StationSheetSnap.PEEK && nextStep != null) {
                    Text(
                        text = trStation("Then:") + " " + trStep(nextStep.text),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.barSecondary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            // Wrapping 44dp action bar (.stv-bar)
            GuidanceActionBar(state, r, onExpandSteps)
        }
    }
}

@Composable
private fun FloorChangeChip(ch: FloorChangeChipData) {
    val colors = santiagoColors
    val (_, ink) = stepKindPalette(ch.kind, ch.dir, colors)
    val kindWord =
        when (ch.kind) {
            StationRouter.StepKind.ESCALATOR -> trStation("Escalator")
            StationRouter.StepKind.ELEVATOR -> trStation("Lift")
            StationRouter.StepKind.STAIRS -> trStation("Stairs")
            else -> trStation("Ramp")
        }
    val arrow = if (ch.dir == "down") "↓" else "↑"
    Row(
        modifier =
            Modifier.clip(RoundedCornerShape(12.dp))
                .background(colors.pressed)
                .padding(start = 3.dp, end = 10.dp, top = 3.dp, bottom = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        StepKindBadge(ch.kind, ch.dir, tileSize = 26.dp, iconSize = 15.dp)
        Text(
            text = "$kindWord $arrow ${ch.toLevelTag}",
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            color = if (colors.isDark) ink else colors.barText,
            maxLines = 1,
        )
    }
}

@Composable
private fun StartSectorPickerRow(state: StationViewState) {
    val st = state.sectorTimes ?: return
    val from = state.from as? StationPoint.Platform ?: return
    if (state.step != null || state.pov) return
    val colors = santiagoColors
    val sectorWord = trStation("Sector")
    val fastest = trStation("the fastest")
    Row(
        modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(trStation("Start from"), style = MaterialTheme.typography.labelMedium, color = colors.barSecondary)
        st.sectors.forEach { s ->
            val isChosen = from.sector != null && StationTrain.sectorKey(from.sector) == StationTrain.sectorKey(s.name)
            val pick = { state.setEnds(from.inSector(s.name).copy(chosen = true), state.to) }
            Surface(
                onClick = pick,
                shape = RoundedCornerShape(14.dp),
                color = if (isChosen) colors.barText else colors.pressed,
                contentColor = if (isChosen) colors.sheetBg else colors.barText,
                modifier =
                    Modifier.defaultMinSize(minHeight = 36.dp).clearAndSetSemantics {
                        contentDescription =
                            "$sectorWord ${s.name}, ${fmtDuration(s.seconds)}" +
                                if (s.name == st.best) ", $fastest" else ""
                        role = Role.Button
                        if (isChosen) selected = true
                        onClick {
                            pick()
                            true
                        }
                    },
            ) {
                Box(Modifier.padding(horizontal = 10.dp, vertical = 6.dp), contentAlignment = Alignment.Center) {
                    Text(
                        text = "${s.name} · ${fmtDuration(s.seconds)}" + if (s.name == st.best) " ★" else "",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GuidanceActionBar(
    state: StationViewState,
    r: StationRouter.Route,
    onExpandSteps: () -> Unit,
) {
    val stepIdx = state.step
    val n = r.steps.size
    FlowRow(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (stepIdx == null) {
            if (!r.same) {
                StationPillButton(
                    onClick = {
                        state.chooseFloor(null)
                        state.goToStep(0)
                    },
                    primary = true,
                ) {
                    Text(trStation("Start"), style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold)
                    Text(
                        " ›",
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                }
            }
            if (state.focusLevel != null) {
                StationPillButton(onClick = { state.chooseFloor(null) }) {
                    Text(trStation("Whole way"), style = MaterialTheme.typography.labelLarge)
                }
            }
        } else {
            StationIconPillButton(
                icon = Icons.AutoMirrored.Filled.NavigateBefore,
                description = trStation("Previous step"),
                onClick = { if (stepIdx > 0) state.previous() else state.wholeWay() },
            )
            if (stepIdx < n - 1) {
                StationPillButton(
                    onClick = { state.next() },
                    primary = true,
                    description = trStation("Next step"),
                ) {
                    Text(trStation("Next"), style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold)
                    Text(
                        " ›",
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                }
            } else if (!state.pov) {
                StationPillButton(
                    onClick = { state.wholeWay() },
                    primary = true,
                ) {
                    Text(
                        trStation("Whole way"),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
            if (!state.pov && stepIdx < n - 1) {
                StationPillButton(onClick = { state.wholeWay() }) {
                    Text(trStation("Whole way"), style = MaterialTheme.typography.labelLarge)
                }
            }
        }

        if (!r.same) {
            StationIconPillButton(
                icon = if (state.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                description = trStation(if (state.playing) "Pause the play-through" else "Play the way through"),
                active = state.playing,
                onClick = { state.togglePlay() },
            )
        }

        if (state.firstPersonOffered && !r.same) {
            StationIconPillButton(
                icon = if (state.pov) Icons.Filled.VisibilityOff else Icons.Filled.Visibility,
                description = trStation(if (state.pov) "Leave first person" else "Walk it in first person"),
                active = state.pov,
                onClick = { state.setFirstPerson(!state.pov) },
            )
        }

        val listLabel = trStation(if (state.showAllSteps) "Hide all steps" else "All steps")
        StationIconPillButton(
            icon = Icons.AutoMirrored.Filled.FormatListBulleted,
            description = listLabel,
            active = state.showAllSteps,
            onClick = onExpandSteps,
        )
    }
}

@Composable
private fun CompactRouteEndsBar(state: StationViewState) {
    val colors = santiagoColors
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(colors.rowBg)
                .padding(start = 10.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            CompactEndRow(label = trStation("From"), isStart = true, value = state.from, state = state) {
                state.setEnds(it, state.to)
            }
            HorizontalDivider(color = colors.hair)
            CompactEndRow(label = trStation("To"), isStart = false, value = state.to, state = state) {
                state.setEnds(state.from, it)
            }
        }
        StationIconPillButton(
            icon = Icons.Filled.SwapVert,
            description = trStation("Other way"),
            enabled = state.from != null || state.to != null,
            onClick = { state.swap() },
        )
    }
}

@Composable
private fun CompactEndRow(
    label: String,
    isStart: Boolean,
    value: StationPoint?,
    state: StationViewState,
    onPick: (StationPoint?) -> Unit,
) {
    val colors = santiagoColors
    var open by remember { mutableStateOf(false) }
    val shown = pointLabel(value)
    val change = trStation("Change")
    Box {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .heightIn(min = 42.dp)
                    .clickable { open = true }
                    .clearAndSetSemantics {
                        contentDescription = "$label: $shown"
                        role = Role.Button
                        onClick(label = change) {
                            open = true
                            true
                        }
                    }
                    .padding(vertical = 6.dp, horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                Modifier.size(9.dp)
                    .clip(CircleShape)
                    .background(if (isStart) Color.Transparent else colors.tang)
                    .then(if (isStart) Modifier.border(2.dp, colors.barText, CircleShape) else Modifier),
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                color = colors.barSecondary,
            )
            Text(
                text = shown,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                color = colors.barText,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Icon(
                Icons.Filled.ExpandMore,
                contentDescription = null,
                tint = colors.barSecondary,
                modifier = Modifier.size(18.dp),
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            state.choices.forEach { (_, p) ->
                DropdownMenuItem(
                    text = { Text(pointLabel(p)) },
                    onClick = {
                        open = false
                        onPick(p)
                    },
                )
            }
            if (value != null) {
                DropdownMenuItem(
                    text = { Text(trStation("Clear")) },
                    onClick = {
                        open = false
                        onPick(null)
                    },
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OptionsAndSignRow(
    state: StationViewState,
    showExtendedControls: Boolean,
    onStepFreeChange: ((Boolean) -> Unit)?,
    onScanSign: (() -> Unit)?,
) {
    val language = currentTranslationSnapshot().language
    val model = state.loaded?.model
    val levelWord = trStation("Level {1}")
    val hasBuildings = state.loaded?.solid?.shell?.any { it.kind == "building" && it.ring.size >= 3 } == true

    FlowRow(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        StationOptionChip(
            label = trStation("Step-free"),
            icon = Icons.AutoMirrored.Filled.Accessible,
            selected = state.prefs.stepFree,
            onClick = {
                val v = !state.prefs.stepFree
                state.updatePrefs(state.prefs.copy(stepFree = v))
                onStepFreeChange?.invoke(v)
            },
        )
        if (onScanSign != null) {
            StationOptionChip(
                label = trStation("Read a sign"),
                icon = Icons.Filled.CameraAlt,
                selected = false,
                onClick = onScanSign,
            )
        }
        if (showExtendedControls && !state.pov) {
            StationOptionChip(
                label = trStation("Taller floors"),
                icon = Icons.Filled.Height,
                selected = state.stretched,
                onClick = { state.stretched = !state.stretched },
            )
            if (hasBuildings) {
                StationOptionChip(
                    label = trStation("Buildings"),
                    icon = Icons.Filled.Apartment,
                    selected = state.buildings,
                    onClick = { state.buildings = !state.buildings },
                )
            }
        }
    }

    if (showExtendedControls && model != null && model.levels.isNotEmpty()) {
        val sortedLevels = remember(model.levels) { model.levels.sortedByDescending { it.id } }
        val floorChipScroll = rememberScrollState()
        val density = LocalDensity.current
        val activeLv = state.focusLevel ?: state.trainFloor ?: state.currentStep?.level
        val targetChipIdx =
            remember(sortedLevels, activeLv) {
                if (activeLv == null) 0
                else (sortedLevels.indexOfFirst { abs(it.id - activeLv) < 0.05 } + 1).coerceAtLeast(0)
            }
        LaunchedEffect(targetChipIdx, floorChipScroll.maxValue) {
            if (floorChipScroll.maxValue <= 0 || targetChipIdx <= 0) return@LaunchedEffect
            val approxChipPx = with(density) { 128.dp.toPx() }
            floorChipScroll.scrollTo(
                ((targetChipIdx - 1) * approxChipPx).roundToInt().coerceIn(0, floorChipScroll.maxValue),
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(floorChipScroll),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            StationOptionChip(
                label = trStation("All floors"),
                selected = state.focusLevel == null && state.trainFloor == null,
                onClick = { state.chooseFloor(null) },
            )
            sortedLevels.forEach { lv ->
                val isSel = state.focusLevel != null && abs((state.focusLevel ?: 0.0) - lv.id) < 0.05
                StationOptionChip(
                    label = formatFloorChipLabel(lv, language, levelWord),
                    selected = isSel,
                    onClick = { state.chooseFloor(if (isSel) null else lv.id) },
                )
            }
        }
    }
}

@Composable
private fun StationOptionChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    icon: ImageVector? = null,
) {
    val colors = santiagoColors
    val bg = if (selected) colors.userBlue else colors.pressed
    val fg = if (selected) Color.White else colors.barText
    Surface(
        onClick = onClick,
        modifier =
            Modifier.defaultMinSize(minHeight = 40.dp).semantics {
                if (selected) this.selected = true
            },
        shape = RoundedCornerShape(20.dp),
        color = bg,
        contentColor = fg,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (icon != null) Icon(icon, contentDescription = null, modifier = Modifier.size(17.dp))
            Text(label, style = MaterialTheme.typography.labelLarge, maxLines = 1)
        }
    }
}

// Walk directions include the distance in the sentence in every language.
private val StationRouter.Step.showSeparateDistance: Boolean
    get() = len > 0 && kind != StationRouter.StepKind.WALK

@Composable
private fun StepListSection(state: StationViewState, r: StationRouter.Route) {
    val colors = santiagoColors
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        r.steps.forEachIndexed { i, s ->
            val isSelected = state.step == i
            val stepWord = trf("Step {1}", i + 1)
            val stepText = trStep(s.text)
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .heightIn(min = 44.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(if (isSelected) colors.pressed else Color.Transparent)
                        .clickable(role = Role.Button) { state.goToStep(i) }
                        .clearAndSetSemantics {
                            contentDescription =
                                "$stepWord: $stepText" + if (s.showSeparateDistance) ", ${s.len} m" else ""
                            if (isSelected) selected = true
                        }
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                StepKindBadge(s.kind, s.dir, tileSize = 28.dp, iconSize = 16.dp)
                Text(
                    text = stepText,
                    modifier = Modifier.weight(1f),
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                    color = if (s.warn) colors.warn else colors.barText,
                )
                if (s.showSeparateDistance) {
                    Text("${s.len} m", style = MaterialTheme.typography.bodySmall, color = colors.barSecondary)
                }
            }
        }
    }
}

@Composable
private fun BoardingPeekLine(state: StationViewState, b: BoardingCoaches) {
    val colors = santiagoColors
    val model = state.loaded?.model ?: return
    val ref = boardingRef(model, b)
    val order = ref?.let { StationTrain.sectorNames(model, it) }.orEmpty()
    val picks = b.pickSectors
    val summary =
        if (picks.isNotEmpty()) {
            trf("Board in sector {1}", StationTrain.sectorList(order, picks)) +
                " · " +
                trf("Platform {1}", ref ?: b.platformLabel)
        } else {
            trf("Your train · platform {1}", ref ?: b.platformLabel)
        }
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(Icons.Filled.Train, contentDescription = null, tint = colors.userBlue, modifier = Modifier.size(16.dp))
        Text(
            text = summary,
            style = MaterialTheme.typography.bodySmall,
            fontWeight = FontWeight.SemiBold,
            color = colors.barText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun BoardingSection(state: StationViewState, b: BoardingCoaches, uic: String?) {
    val colors = santiagoColors
    val model = state.loaded?.model ?: return
    val ref = boardingRef(model, b)
    val train = state.train
    val order = ref?.let { StationTrain.sectorNames(model, it) }.orEmpty()
    val picks = b.pickSectors

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(
                modifier =
                    Modifier.size(32.dp)
                        .clip(RoundedCornerShape(9.dp))
                        .background(if (colors.isDark) Color(0xFF0F3446) else Color(0xFFE2F6FF)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Filled.Train,
                    contentDescription = null,
                    tint = if (colors.isDark) Color(0xFF9FE3FF) else Color(0xFF0A6C99),
                    modifier = Modifier.size(18.dp),
                )
            }
            Text(
                text =
                    if (picks.isNotEmpty()) {
                        trf("Board in sector {1}", StationTrain.sectorList(order, picks)) +
                            " · " +
                            trf("Platform {1}", ref ?: b.platformLabel)
                    } else {
                        trf("Your train · platform {1}", ref ?: b.platformLabel)
                    },
                style = MaterialTheme.typography.titleSmall,
                color = colors.barText,
                modifier = Modifier.weight(1f).semantics { heading() },
            )
            if (train != null && train.cars.isNotEmpty()) {
                TextButton(onClick = { state.showTrain() }) {
                    Text(trStation("Show the train"), color = colors.accentInk, fontWeight = FontWeight.SemiBold)
                }
            }
        }
        if (b.coaches.isNotEmpty()) {
            Row(
                modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                b.coaches.forEachIndexed { i, c ->
                    val placed = train?.cars?.any { it.index == i } == true
                    StationCoachChip(
                        c = c,
                        order = order,
                        selected = state.selectedCoach == i,
                        onClick = if (placed) ({ state.showCoach(i) }) else null,
                    )
                }
            }
        }
        val target = ref?.let { StationTrain.walkOffer(model, it, b.pickSectors, state.to) }
        if (ref != null && target != null && state.selectedCoach == null) {
            StationPillButton(onClick = { state.setEnds(state.from, StationPoint.Platform(ref, uic, target)) }) {
                Icon(
                    Icons.AutoMirrored.Filled.DirectionsWalk,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(Modifier.width(6.dp))
                Text(trf("Walk to sector {1}", target), style = MaterialTheme.typography.labelLarge)
            }
        }
        val note =
            when {
                ref == null -> trStation("This platform is not in the station's model: the train is not drawn.")
                b.unplaced -> trStation("The coach order is known, not where the train stops on the platform.")
                train == null ->
                    trStation(
                        "The station's model has no sectors for this platform: where the train stands is approximate.",
                    )
                train.cars.isEmpty() -> trStation("Where the train stops on the platform is not known.")
                train.offTrack -> trStation("Drawn along the sectors: the track is not in the model here.")
                else ->
                    listOfNotNull(
                            trStation("Placed by the sectors; coach lengths are typical."),
                            trStation("Tap a coach to see it in 3D.").takeIf { b.coaches.isNotEmpty() },
                        )
                        .joinToString(" ")
            }
        Text(note, style = MaterialTheme.typography.bodySmall, color = colors.barSecondary)
    }
}

@Composable
private fun StationCoachChip(
    c: BoardingCoach,
    order: List<String>,
    selected: Boolean,
    onClick: (() -> Unit)?,
) {
    val colors = santiagoColors
    val showWord = trStation("Show in 3D")
    val back =
        when {
            c.closed -> colors.pressed.copy(alpha = 0.6f)
            c.recommended -> RouteGold
            colors.isDark -> Color(0xFF0F3446)
            else -> Color(0xFFE2F6FF)
        }
    val fore =
        when {
            c.closed -> colors.barSecondary
            c.recommended -> RouteInk
            colors.isDark -> Color(0xFF9FE3FF)
            else -> Color(0xFF0A6C99)
        }
    val cls =
        when (c.travelClass) {
            1 -> "1"
            2 -> "2"
            12 -> "1/2"
            else -> null
        }
    val hasFirstClassStripe = !c.recommended && (c.travelClass == 1 || c.travelClass == 12)
    val desc = buildList {
        add(c.number?.let { trf("Coach {1}", it) } ?: trStation("Coach"))
        cls?.let { add(trf("Class {1}", it)) }
        if (c.sectors.isNotEmpty()) add(trf("Sector {1}", StationTrain.sectorList(order, c.sectors)))
        if (c.wheelchair) add(trStation("Wheelchair space"))
        if (c.bike) add(trStation("Bikes"))
        if (c.closed) add(trStation("Closed"))
        if (c.recommended) add(trStation("Recommended"))
    }
        .joinToString(", ")

    val shape = RoundedCornerShape(8.dp)
    val tap = onClick
    Column(
        modifier =
            Modifier.clip(shape)
                .background(back)
                .then(
                    when {
                        selected -> Modifier.border(2.dp, colors.barText, shape)
                        c.recommended -> Modifier.border(1.5.dp, RouteInk, shape)
                        else ->
                            Modifier.border(1.dp, if (colors.isDark) Color(0xFF28607C) else Color(0xFF52B6E0), shape)
                    },
                )
                .drawBehind {
                    if (hasFirstClassStripe) {
                        drawRect(color = Color(0xFFFFD400), topLeft = Offset.Zero, size = Size(size.width, 3.dp.toPx()))
                    }
                }
                .clearAndSetSemantics {
                    contentDescription = desc
                    if (selected) this.selected = true
                    if (tap != null) {
                        role = Role.Button
                        this.onClick(label = showWord) {
                            tap()
                            true
                        }
                    }
                }
                .then(
                    if (onClick != null)
                        Modifier.clickable(onClickLabel = showWord, role = Role.Button, onClick = onClick)
                    else Modifier,
                )
                .defaultMinSize(minWidth = 44.dp, minHeight = 44.dp)
                .padding(horizontal = 8.dp, vertical = 5.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                c.number?.toString() ?: "·",
                color = fore,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.Bold,
            )
            if (cls != null) {
                Spacer(Modifier.width(4.dp))
                Text(
                    text = cls,
                    color = fore,
                    style = MaterialTheme.typography.labelSmall,
                    maxLines = 1,
                    modifier =
                        Modifier.border(1.dp, fore.copy(alpha = 0.7f), RoundedCornerShape(3.dp))
                            .padding(horizontal = 3.dp),
                )
            }
            if (c.wheelchair)
                Icon(
                    Icons.AutoMirrored.Filled.Accessible,
                    contentDescription = null,
                    tint = fore,
                    modifier = Modifier.size(13.dp),
                )
            if (c.bike)
                Icon(
                    Icons.AutoMirrored.Filled.DirectionsBike,
                    contentDescription = null,
                    tint = fore,
                    modifier = Modifier.size(13.dp),
                )
        }
        Text(
            text = StationTrain.sectorList(order, c.sectors).ifEmpty { "–" },
            color = fore,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
        )
    }
}

/** Foreground card when a platform or walkable floor is tapped in the 3D scene. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TappedPlatformCard(
    state: StationViewState,
    refs: List<String>,
    uic: String?,
    onPlacedHere: (StationPick.Hit) -> Unit,
    modifier: Modifier = Modifier,
    maxHeight: Dp = Dp.Unspecified,
) {
    val colors = santiagoColors
    Surface(
        modifier =
            modifier
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .then(if (maxHeight != Dp.Unspecified) Modifier.heightIn(max = maxHeight) else Modifier)
                .navigationBarsPadding()
                .padding(10.dp),
        shape = RoundedCornerShape(18.dp),
        color = colors.sheetBg,
        contentColor = colors.barText,
        border = BorderStroke(0.5.dp, colors.hair),
        shadowElevation = 10.dp,
    ) {
        Column(
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            refs.forEach { ref ->
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = trf("Platform {1}", ref),
                        style = MaterialTheme.typography.titleMedium,
                        color = colors.barText,
                        modifier =
                            Modifier.padding(end = 8.dp).align(Alignment.CenterVertically).semantics { heading() },
                    )
                    if (state.loaded?.model?.layoutNote == null)
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            StationPillButton(
                                onClick = {
                                    state.clearTap()
                                    state.setEnds(StationPoint.Platform(ref, uic), state.to)
                                },
                            ) {
                                Text(trStation("Start here"), style = MaterialTheme.typography.labelLarge)
                            }
                            StationPillButton(
                                onClick = {
                                    state.clearTap()
                                    state.setEnds(state.from, StationPoint.Platform(ref, uic))
                                },
                                primary = true,
                            ) {
                                Text(
                                    trStation("Go here"),
                                    style = MaterialTheme.typography.labelLarge,
                                    fontWeight = FontWeight.Bold,
                                )
                            }
                        }
                }
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val at = state.tappedAt
                if (at != null) {
                    val levelName =
                        state.loaded
                            ?.model
                            ?.levelInfo(at.level)
                            ?.name
                            ?.takeIf { it.isNotEmpty() }
                            ?.let { trLevelName(it) }
                            ?: trf("Level {1}", state.loaded?.model?.levels.orEmpty().tag(at.level))
                    Text(
                        text = levelName,
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.barSecondary,
                        modifier = Modifier.weight(1f),
                    )
                    StationPillButton(
                        onClick = {
                            val p = state.placeHereAtTap()
                            if (p != null) {
                                onPlacedHere(at)
                                if (state.from == null || state.from is StationPoint.Coordinate)
                                    state.setEnds(p, state.to)
                            }
                        },
                    ) {
                        Icon(Icons.Filled.MyLocation, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(trStation("I am here"), style = MaterialTheme.typography.labelLarge)
                    }
                    Spacer(Modifier.width(6.dp))
                }
                StationIconPillButton(
                    icon = Icons.Filled.Close,
                    description = trStation("Close"),
                    onClick = { state.clearTap() },
                )
            }
        }
    }
}

/** Foreground card when a coach is selected in 3D or from the formation strip, with smooth platform-order stepping. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun SelectedCoachOverlayCard(
    state: StationViewState,
    t: StationTrain.Layout,
    car: StationTrain.Car,
    uic: String?,
    modifier: Modifier = Modifier,
    maxHeight: Dp = Dp.Unspecified,
) {
    val c = car.coach ?: return
    val colors = santiagoColors
    val model = state.loaded?.model
    val secs = c.sectors
    val cls =
        when (c.travelClass) {
            1 -> trf("Class {1}", "1")
            2 -> trf("Class {1}", "2")
            12 -> trf("Class {1}", "1/2")
            else -> null
        }
    val facts =
        listOfNotNull(
            cls,
            if (secs.isNotEmpty()) trf("Sector {1}", StationTrain.sectorRange(t, secs)) else null,
            if (c.wheelchair) trStation("Wheelchair space") else null,
            if (c.bike) trStation("Bikes") else null,
            if (c.closed) trStation("Closed") else null,
            if (c.recommended) trStation("Recommended") else null,
        )
    val target = model?.let { m -> StationTrain.targetSector(m, t.ref, secs) }
    val to = state.to
    val there =
        to is StationPoint.Platform &&
            StationTrain.samePlatform(to.ref, t.ref) &&
            to.sector != null &&
            StationTrain.sectorKey(to.sector) == target?.let { StationTrain.sectorKey(it) }
    val placed = state.placedCoaches
    val curPos = placed.indexOfFirst { it.index == car.index }

    Surface(
        modifier =
            modifier
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .then(if (maxHeight != Dp.Unspecified) Modifier.heightIn(max = maxHeight) else Modifier)
                .navigationBarsPadding()
                .padding(10.dp),
        shape = RoundedCornerShape(18.dp),
        color = colors.sheetBg,
        contentColor = colors.barText,
        border = BorderStroke(0.5.dp, colors.hair),
        shadowElevation = 10.dp,
    ) {
        Column(
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(
                    Modifier.size(28.dp).clip(RoundedCornerShape(8.dp)).background(RouteGold),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.Filled.Train,
                        contentDescription = null,
                        tint = RouteInk,
                        modifier = Modifier.size(17.dp),
                    )
                }
                Text(
                    text = c.number?.let { trf("Coach {1}", it) } ?: trStation("Coach"),
                    style = MaterialTheme.typography.titleMedium,
                    color = colors.barText,
                    modifier = Modifier.weight(1f).semantics { heading() },
                )
                if (placed.size > 1) {
                    val prevNum = placed.getOrNull(curPos - 1)?.coach?.number
                    val nextNum = placed.getOrNull(curPos + 1)?.coach?.number
                    StationIconPillButton(
                        icon = Icons.AutoMirrored.Filled.NavigateBefore,
                        description = prevNum?.let { trf("Coach {1}", it) } ?: trStation("Coach"),
                        enabled = curPos > 0,
                        onClick = { state.stepCoach(-1) },
                    )
                    StationIconPillButton(
                        icon = Icons.AutoMirrored.Filled.NavigateNext,
                        description = nextNum?.let { trf("Coach {1}", it) } ?: trStation("Coach"),
                        enabled = curPos in 0 until placed.size - 1,
                        onClick = { state.stepCoach(1) },
                    )
                }
                StationIconPillButton(
                    icon = Icons.Filled.Close,
                    description = trStation("Close"),
                    onClick = { state.clearCoach() },
                )
            }
            if (facts.isNotEmpty()) {
                Text(facts.joinToString(" · "), style = MaterialTheme.typography.bodyMedium, color = colors.barText)
            }
            Text(
                text = trStation("Board in this sector. Exact door locations are unknown."),
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
            )
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (target != null && !there) {
                    StationPillButton(
                        onClick = {
                            state.setEnds(state.from, StationPoint.Platform(t.ref, uic, target, chosen = true))
                        },
                        primary = true,
                    ) {
                        Icon(
                            Icons.AutoMirrored.Filled.DirectionsWalk,
                            contentDescription = null,
                            modifier = Modifier.size(17.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(
                            trf("Walk to sector {1}", target),
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
                StationPillButton(onClick = { state.selectedCoach?.let { state.showCoach(it) } }) {
                    Text(trStation("Recenter"), style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }
}
