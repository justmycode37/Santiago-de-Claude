package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.isPrimaryPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Locate
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.R
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.tracking.FollowState
import java.time.Instant
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.delay

/** Pure helper matching src/app/time-picker.ts updateWhenChip(). */
internal fun formatWhenChipText(
    timeSeconds: Int?,
    arriveBy: Boolean,
    nowEpochSeconds: Long,
    timeFormatted: String,
    dayFormatted: String,
    leaveNowLabel: String,
    leavePrefix: String,
    arriveByPrefix: String,
    tomorrowLabel: String,
    yesterdayLabel: String,
): String {
    if (timeSeconds == null) return leaveNowLabel
    val targetDate = Instant.ofEpochSecond(timeSeconds.toLong()).atZone(swissZone).toLocalDate()
    val today = Instant.ofEpochSecond(nowEpochSeconds).atZone(swissZone).toLocalDate()
    val daySuffix = when (targetDate) {
        today -> ""
        today.plusDays(1) -> " $tomorrowLabel"
        today.minusDays(1) -> " $yesterdayLabel"
        else -> if (dayFormatted.isNotBlank()) " $dayFormatted" else ""
    }
    val prefix = if (arriveBy) arriveByPrefix else leavePrefix
    return "$prefix $timeFormatted$daySuffix".trim()
}

private class OffsetHolder(var value: Offset = Offset.Zero)

@Composable
private fun PinToken(
    start: Boolean,
    armed: Boolean,
    draggedOut: Boolean,
    pinDrag: PinDragController?,
    palette: ChromePalette,
    reducedMotion: Boolean,
    onTap: () -> Unit,
    onDragBegin: () -> Unit,
) {
    val density = LocalDensity.current.density
    val slopPx = PIN_DRAG_SLOP_DP * density
    val haptics = LocalHapticFeedback.current
    val latestOnTap by rememberUpdatedState(onTap)
    val latestOnDragBegin by rememberUpdatedState(onDragBegin)
    val latestPinDrag by rememberUpdatedState(pinDrag)
    val tokenOrigin = remember { OffsetHolder() }
    var pressed by remember { mutableStateOf(false) }

    val showArmed = armed && !draggedOut
    val scale by animateFloatAsState(
        targetValue = if (pressed && !draggedOut && !reducedMotion) 0.92f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
        label = "pinTokScale",
    )
    val pulseAlpha = if (showArmed && !reducedMotion) {
        val infinite = rememberInfiniteTransition(label = "pinArmed")
        val a by infinite.animateFloat(
            initialValue = 1f,
            targetValue = 0.35f,
            animationSpec = infiniteRepeatable(tween(600), RepeatMode.Reverse),
            label = "pinRingAlpha",
        )
        a
    } else 1f
    val pulseWidth = if (showArmed && !reducedMotion) {
        val infinite = rememberInfiniteTransition(label = "pinArmedWidth")
        val w by infinite.animateFloat(
            initialValue = 2.5f,
            targetValue = 5f,
            animationSpec = infiniteRepeatable(tween(600), RepeatMode.Reverse),
            label = "pinRingWidth",
        )
        w
    } else 2.5f

    val label = tr(
        if (start) "Start pin: drag it onto the map, or tap it and then tap the map"
        else "Destination pin: drag it onto the map, or tap it and then tap the map",
    )

    Box(
        modifier = Modifier
            .size(44.dp)
            .clip(CircleShape)
            .onGloballyPositioned { tokenOrigin.value = it.positionInRoot() }
            .pointerInput(start, density) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    if (down.type == PointerType.Mouse && !currentEvent.buttons.isPrimaryPressed) {
                        return@awaitEachGesture
                    }
                    val controller = latestPinDrag
                    val liftPx = pinDragLiftPx(down.type, density)
                    val startRoot = tokenOrigin.value + down.position
                    var sessionId = 0L
                    var dragging = false
                    var completed = false
                    pressed = true

                    try {
                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            val currentRoot = tokenOrigin.value + change.position

                            if (event.type == PointerEventType.Move) {
                                if (!dragging && controller != null &&
                                    exceedsPinDragSlop(startRoot, currentRoot, slopPx)
                                ) {
                                    dragging = true
                                    pressed = false
                                    if (liftPx > 0f) {
                                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                    }
                                    latestOnDragBegin()
                                    sessionId = controller.begin(
                                        start = start,
                                        pointerInRoot = currentRoot,
                                        liftPx = liftPx,
                                    )
                                    change.consume()
                                } else if (dragging && controller != null) {
                                    if (controller.isSessionActive(sessionId)) {
                                        controller.move(sessionId, currentRoot)
                                        change.consume()
                                    } else {
                                        completed = true
                                        break
                                    }
                                }
                            }

                            if (!change.pressed) {
                                pressed = false
                                if (dragging && controller != null) {
                                    // Compose sends a consumed release for ACTION_CANCEL.
                                    val cancelled = event.type != PointerEventType.Release || change.isConsumed
                                    if (!cancelled) controller.move(sessionId, currentRoot)
                                    change.consume()
                                    controller.finish(sessionId, cancelled = cancelled)
                                    completed = true
                                } else if (event.type == PointerEventType.Release && !change.isConsumed) {
                                    change.consume()
                                    if (controller != null || !exceedsPinDragSlop(startRoot, currentRoot, slopPx)) {
                                        latestOnTap()
                                    }
                                    completed = true
                                }
                                break
                            }
                        }
                    } finally {
                        pressed = false
                        if (dragging && !completed && controller != null && controller.isSessionActive(sessionId)) {
                            controller.finish(sessionId, cancelled = true)
                        }
                    }
                }
            }
            .semantics {
                role = Role.Button
                contentDescription = label
                selected = armed
                onClick(label = label) {
                    if (latestPinDrag?.isDragging != true) {
                        latestOnTap()
                    }
                    true
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier
                .size(32.dp)
                .graphicsLayer {
                    scaleX = scale
                    scaleY = scale
                }
                .then(
                    when {
                        draggedOut -> Modifier.border(1.5.dp, palette.barSecondary, CircleShape)
                        showArmed -> Modifier.border(pulseWidth.dp, palette.you.copy(alpha = pulseAlpha), CircleShape)
                        else -> Modifier
                    },
                )
                .clip(CircleShape)
                .background(if (draggedOut) Color.Transparent else palette.pressed),
            contentAlignment = Alignment.Center,
        ) {
            if (!draggedOut) {
                PinArtIcon(start = start, palette = palette)
            }
        }
    }
}

@Composable
private fun FieldClearButton(
    description: String,
    palette: ChromePalette,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(44.dp)
            .clip(CircleShape)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier
                .size(18.dp)
                .clip(CircleShape)
                .background(palette.clearBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painter = painterResource(R.drawable.chrome_clear),
                contentDescription = null,
                modifier = Modifier.size(8.dp),
                tint = palette.barBg,
            )
        }
    }
}

@Composable
private fun TripRow(
    start: Boolean,
    value: String?,
    placeholder: String,
    placeholderAsValue: Boolean,
    armed: Boolean,
    draggedOut: Boolean,
    pinDrag: PinDragController?,
    clearDescription: String,
    palette: ChromePalette,
    reducedMotion: Boolean,
    onPinClick: () -> Unit,
    onPinDragBegin: () -> Unit,
    onFieldClick: () -> Unit,
    onClear: (() -> Unit)?,
) {
    val displayText = value ?: placeholder
    val textColor = when {
        !value.isNullOrBlank() || placeholderAsValue -> palette.barText
        else -> palette.barSecondary
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 46.dp)
            .padding(start = 1.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PinToken(
            start = start,
            armed = armed,
            draggedOut = draggedOut,
            pinDrag = pinDrag,
            palette = palette,
            reducedMotion = reducedMotion,
            onTap = onPinClick,
            onDragBegin = onPinDragBegin,
        )
        Box(
            modifier = Modifier
                .weight(1f)
                .heightIn(min = 46.dp)
                .clickable(role = Role.Button, onClick = onFieldClick)
                .padding(start = 1.dp, end = if (onClear == null) 4.dp else 0.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            Text(
                text = displayText,
                color = textColor,
                fontSize = 17.sp,
                fontWeight = FontWeight.Normal,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (onClear != null) {
            FieldClearButton(description = clearDescription, palette = palette, onClick = onClear)
        }
    }
}

/**
 * Top search / trip-ends pill matching web `.trip` (index.html lines 690-809, 2394-2423).
 *
 * Idle state is a single 46dp pill ("Search places") with the destination pin token on the left
 * and the turn-right plan button on the right. Tapping the plan button (or setting a start,
 * destination, time or start pin) expands the card to show the start row, swap button, and
 * "Leave now" / "Less outside" / "Close" chips.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PlannerBar(
    model: Planner,
    modifier: Modifier = Modifier,
    planExpanded: Boolean? = null,
    onPlanExpandedChange: ((Boolean) -> Unit)? = null,
    onArmPin: ((Boolean) -> Unit)? = null,
    pinDrag: PinDragController? = null,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current.density
    val start = model.onboard?.let { model.onLine.ifEmpty { tr("On board") } } ?: model.origin?.displayName()
    val end = model.destination?.displayName()
    val inJourneyMode = model.panel == Panel.Results || model.panel == Panel.Details
    val hasTripState = start != null || end != null || model.time != null || model.pinTarget == true || inJourneyMode

    if (pinDrag != null) {
        SideEffect { pinDrag.updateDensity(density) }
        DisposableEffect(pinDrag) {
            onDispose {
                pinDrag.cancel()
                pinDrag.updateCardBounds(null)
            }
        }
        BackHandler(enabled = pinDrag.isDragging) { pinDrag.cancel() }
        LaunchedEffect(pinDrag, pinDrag.needsEdgePan) {
            if (!pinDrag.needsEdgePan) return@LaunchedEffect
            var lastFrameNanos = 0L
            while (pinDrag.needsEdgePan) {
                withFrameNanos { frameNanos ->
                    if (lastFrameNanos != 0L) {
                        val frameScale = ((frameNanos - lastFrameNanos) / 16_666_667f).coerceIn(0f, 3f)
                        if (frameScale > 0f) pinDrag.stepEdgePan(frameScale)
                    }
                    lastFrameNanos = frameNanos
                }
            }
        }
    }

    var localExpanded by rememberSaveable { mutableStateOf(false) }
    var wasInJourney by remember { mutableStateOf(inJourneyMode) }
    LaunchedEffect(hasTripState, inJourneyMode) {
        if (hasTripState && !localExpanded) {
            localExpanded = true
            onPlanExpandedChange?.invoke(true)
        } else if (wasInJourney && !inJourneyMode && !hasTripState) {
            localExpanded = false
            onPlanExpandedChange?.invoke(false)
        }
        wasInJourney = inJourneyMode
    }
    val planOpen = planExpanded ?: (localExpanded || hasTripState)

    val barBg by animateColorAsState(
        targetValue = palette.barBg,
        animationSpec = tween(if (reducedMotion) 0 else 300),
        label = "tripCardBg",
    )
    val isDraggingPin = pinDrag?.isDragging == true
    val cardAlpha by animateFloatAsState(
        targetValue = if (isDraggingPin) PIN_DRAG_CARD_ALPHA else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 150),
        label = "tripCardDragAlpha",
    )

    fun armPin(forStart: Boolean) {
        if (forStart) {
            localExpanded = true
            onPlanExpandedChange?.invoke(true)
        }
        if (onArmPin != null) {
            onArmPin(forStart)
        } else {
            model.pinTarget = if (model.pinTarget == forStart) null else forStart
        }
    }

    fun beginPinDrag(forStart: Boolean) {
        model.pinTarget = null
        model.pinRole = null
        if (forStart) {
            localExpanded = true
            onPlanExpandedChange?.invoke(true)
        }
        if (inJourneyMode && model.sheetFraction > 0.18f) {
            model.collapse()
        }
    }

    Surface(
        modifier = modifier
            .onGloballyPositioned { coords ->
                pinDrag?.updateCardBounds(coords.boundsInRoot())
                val rootSize = coords.findRootCoordinates().size
                if (rootSize.width > 0 && rootSize.height > 0) {
                    pinDrag?.updateFallbackViewport(
                        Rect(0f, 0f, rootSize.width.toFloat(), rootSize.height.toFloat()),
                    )
                }
            }
            .graphicsLayer { alpha = cardAlpha },
        shape = RoundedCornerShape(23.dp),
        color = barBg,
        shadowElevation = 6.dp,
    ) {
        Column(Modifier.fillMaxWidth()) {
            // .trip-rows: fields column + centered 44dp plan/swap action column on the right
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(end = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    AnimatedVisibility(
                        visible = planOpen,
                        enter = expandVertically(
                            animationSpec = tween(if (reducedMotion) 0 else 240, easing = ChromeSpringEasing),
                        ) + fadeIn(tween(if (reducedMotion) 0 else 150)),
                        exit = shrinkVertically(
                            animationSpec = tween(if (reducedMotion) 0 else 200, easing = ChromeSpringEasing),
                        ) + fadeOut(tween(if (reducedMotion) 0 else 120)),
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            TripRow(
                                start = true,
                                value = start,
                                placeholder = tr("Your location"),
                                placeholderAsValue = true,
                                armed = model.pinTarget == true,
                                draggedOut = pinDrag?.draggingStart == true,
                                pinDrag = pinDrag,
                                clearDescription = tr("Start from where you are"),
                                palette = palette,
                                reducedMotion = reducedMotion,
                                onPinClick = { armPin(true) },
                                onPinDragBegin = { beginPinDrag(true) },
                                onFieldClick = { model.search(true) },
                                onClear = if (start != null) {
                                    {
                                        model.onboard = null
                                        model.origin = null
                                        if (model.destination != null) model.locate(Locate.Start)
                                    }
                                } else null,
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(start = 46.dp)
                                    .height(1.dp)
                                    .background(palette.hair),
                            )
                        }
                    }

                    TripRow(
                        start = false,
                        value = end,
                        placeholder = tr(if (planOpen) "Where to?" else "Search places"),
                        placeholderAsValue = false,
                        armed = model.pinTarget == false,
                        draggedOut = pinDrag?.draggingStart == false,
                        pinDrag = pinDrag,
                        clearDescription = tr("Clear the destination"),
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onPinClick = { armPin(false) },
                        onPinDragBegin = { beginPinDrag(false) },
                        onFieldClick = { model.search(false) },
                        onClear = if (end != null) {
                            {
                                model.home()
                                model.destination = null
                            }
                        } else null,
                    )
                }

                // .trip-btn: 44dp hit target with 36dp inner circle (filled in plan-open)
                val tripBtnInteraction = remember { MutableInteractionSource() }
                val tripBtnPressed by tripBtnInteraction.collectIsPressedAsState()
                val tripBtnBg by animateColorAsState(
                    targetValue = if (planOpen || tripBtnPressed) palette.pressed else Color.Transparent,
                    animationSpec = tween(if (reducedMotion) 0 else 180),
                    label = "tripBtnBg",
                )
                val tripBtnDesc = tr(if (planOpen) "Swap start and destination" else "Choose where the trip starts")
                Box(
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(
                            interactionSource = tripBtnInteraction,
                            indication = null,
                            role = Role.Button,
                            onClick = {
                                if (planOpen) {
                                    model.swap()
                                } else {
                                    localExpanded = true
                                    onPlanExpandedChange?.invoke(true)
                                }
                            },
                        )
                        .semantics { contentDescription = tripBtnDesc },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        modifier = Modifier
                            .size(36.dp)
                            .clip(CircleShape)
                            .background(tripBtnBg),
                        contentAlignment = Alignment.Center,
                    ) {
                        AnimatedContent(
                            targetState = planOpen,
                            transitionSpec = {
                                if (reducedMotion) {
                                    fadeIn(tween(0)) togetherWith fadeOut(tween(0))
                                } else {
                                    (fadeIn(tween(150)) + scaleIn(tween(200, easing = ChromeSpringEasing), 0.7f))
                                        .togetherWith(fadeOut(tween(120)) + scaleOut(tween(150), 0.7f))
                                }
                            },
                            label = "tripBtnIcon",
                        ) { expanded ->
                            Icon(
                                painter = painterResource(
                                    if (expanded) R.drawable.chrome_trip_swap else R.drawable.chrome_trip_plan,
                                ),
                                contentDescription = null,
                                modifier = Modifier.size(20.dp),
                                tint = palette.icon,
                            )
                        }
                    }
                }
            }

            // .trip-chips: When chip, Less outside toggle, and Close (hidden in journey mode)
            val showChips = planOpen && (end != null || !inJourneyMode)
            AnimatedVisibility(
                visible = showChips,
                enter = expandVertically(
                    animationSpec = tween(if (reducedMotion) 0 else 220, easing = ChromeSpringEasing),
                ) + fadeIn(tween(if (reducedMotion) 0 else 150)),
                exit = shrinkVertically(
                    animationSpec = tween(if (reducedMotion) 0 else 180, easing = ChromeSpringEasing),
                ) + fadeOut(tween(if (reducedMotion) 0 else 100)),
            ) {
                Column(Modifier.fillMaxWidth()) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(1.dp)
                            .background(palette.hair),
                    )
                    if (end == null && !inJourneyMode) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                            horizontalArrangement = Arrangement.End,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            QuietChip(
                                label = tr("Close"),
                                palette = palette,
                                onClick = {
                                    localExpanded = false
                                    onPlanExpandedChange?.invoke(false)
                                    model.resetRoute()
                                },
                            )
                        }
                    } else {
                        val prefs = model.settings.prefs
                        val nowMs = EngineClock.nowMs()
                        val timeSeconds = model.time
                        val timeFormatted = if (timeSeconds != null) formatted(timeSeconds, "HH:mm") else ""
                        val dayFormatted = if (timeSeconds != null) formatted(timeSeconds, "EEE d MMM") else ""
                        val whenText = formatWhenChipText(
                            timeSeconds = timeSeconds,
                            arriveBy = model.arriveBy,
                            nowEpochSeconds = nowMs / 1000L,
                            timeFormatted = timeFormatted,
                            dayFormatted = dayFormatted,
                            leaveNowLabel = tr("Leave now"),
                            leavePrefix = tr("Leave"),
                            arriveByPrefix = tr("Arrive by"),
                            tomorrowLabel = tr("Tomorrow"),
                            yesterdayLabel = tr("Yesterday"),
                        )
                        FlowRow(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 8.dp, end = 8.dp, top = 4.dp, bottom = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            if (end != null) {
                                // #whenChip
                                val whenEnabled = model.onboard == null
                                Box(
                                    modifier = Modifier
                                        .heightIn(min = 40.dp)
                                        .clip(RoundedCornerShape(15.dp))
                                        .clickable(
                                            enabled = whenEnabled,
                                            role = Role.Button,
                                            onClick = { model.push(Panel.Time) },
                                        )
                                        .alpha(if (whenEnabled) 1f else 0.45f),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Row(
                                        modifier = Modifier
                                            .heightIn(min = 30.dp)
                                            .clip(RoundedCornerShape(15.dp))
                                            .background(palette.pressed)
                                            .padding(horizontal = 12.dp, vertical = 4.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        Text(
                                            text = whenText,
                                            color = palette.barText,
                                            fontSize = 14.sp,
                                            lineHeight = 18.sp,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Icon(
                                            painter = painterResource(R.drawable.chrome_chevron_down),
                                            contentDescription = null,
                                            modifier = Modifier.size(12.dp),
                                            tint = palette.barText,
                                        )
                                    }
                                }

                                // #outsideChip
                                val lessOutside = prefs.lessOutside
                                val outsideBg by animateColorAsState(
                                    targetValue = if (lessOutside) palette.navy else palette.pressed,
                                    animationSpec = tween(if (reducedMotion) 0 else 200),
                                    label = "outsideBg",
                                )
                                val outsideFg by animateColorAsState(
                                    targetValue = if (lessOutside) Color.White else palette.barText,
                                    animationSpec = tween(if (reducedMotion) 0 else 200),
                                    label = "outsideFg",
                                )
                                val outsideStatus = if (lessOutside) tr("On") else tr("Off")
                                Box(
                                    modifier = Modifier
                                        .heightIn(min = 40.dp)
                                        .clip(RoundedCornerShape(15.dp))
                                        .clickable(
                                            role = Role.Switch,
                                            onClick = {
                                                model.settings.update(prefs.copy(lessOutside = !lessOutside))
                                                if (model.destination != null) model.route()
                                            },
                                        )
                                        .semantics {
                                            selected = lessOutside
                                            stateDescription = outsideStatus
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Row(
                                        modifier = Modifier
                                            .heightIn(min = 30.dp)
                                            .clip(RoundedCornerShape(15.dp))
                                            .background(outsideBg)
                                            .padding(start = 9.dp, end = 12.dp, top = 4.dp, bottom = 4.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        Icon(
                                            painter = painterResource(R.drawable.chrome_less_outside),
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                            tint = outsideFg,
                                        )
                                        Text(
                                            text = tr("Less outside"),
                                            color = outsideFg,
                                            fontSize = 14.sp,
                                            lineHeight = 18.sp,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                }
                            }

                            if (!inJourneyMode) {
                                QuietChip(
                                    label = tr("Close"),
                                    palette = palette,
                                    onClick = {
                                        localExpanded = false
                                        onPlanExpandedChange?.invoke(false)
                                        model.resetRoute()
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun QuietChip(
    label: String,
    palette: ChromePalette,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .heightIn(min = 40.dp)
            .clip(RoundedCornerShape(15.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 4.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            color = palette.barSecondary,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
        )
    }
}

// ---------- Under-way progress pill (web .j-pill / src/app/pill.ts) ----------

internal data class PillBarSegment(
    val isRide: Boolean,
    val startSec: Long,
    val endSec: Long,
    val label: String,
    val legIndex: Int,
    val x0: Float,
    val x1: Float,
)

private class Draft(
    val isRide: Boolean,
    val a: Long,
    val b: Long,
    val label: String,
    val legIndex: Int,
    var minW: Float,
    var w: Float = 0f,
)

/** Proportional segment layout matching src/app/pill.ts barLayout(). */
internal fun layoutProgressBar(
    follow: FollowState,
    widthPx: Float,
    density: Float,
): Pair<List<PillBarSegment>, Pair<Long, Long>> {
    val journey = follow.journey
    val t0 = journey.dep.toLong()
    val t1 = max(journey.arr.toLong(), (follow.arrivalMs ?: (journey.arr * 1000L)) / 1000L)
    if (widthPx <= 0f) return emptyList<PillBarSegment>() to (t0 to t1)

    val pad = 6f * density
    val usable = (widthPx - 2f * pad).coerceAtLeast(1f)

    val drafts = mutableListOf<Draft>()
    var cursor = t0
    var rides = 0
    journey.legsList.forEachIndexed { idx, leg ->
        if (!leg.hasRide()) return@forEachIndexed
        val dep = (leg.ride.from.departure ?: journey.dep).toLong()
        val arr = (leg.ride.to.arrival ?: journey.arr).toLong()
        val a = max(cursor, dep)
        val b = max(a, arr)
        if (a > cursor || rides > 0) {
            drafts += Draft(
                isRide = false,
                a = cursor,
                b = a,
                label = "",
                legIndex = (idx - 1).coerceAtLeast(0),
                minW = (if (rides > 0) 16f else 17f) * density,
            )
        }
        drafts += Draft(
            isRide = true,
            a = a,
            b = b,
            label = lineLabel(leg.ride.line),
            legIndex = idx,
            minW = 26f * density,
        )
        cursor = b
        rides++
    }
    if (t1 > cursor || rides == 0) {
        drafts += Draft(
            isRide = false,
            a = cursor,
            b = max(cursor, t1),
            label = "",
            legIndex = (journey.legsCount - 1).coerceAtLeast(0),
            minW = 17f * density,
        )
    }

    val sumMin = drafts.sumOf { it.minW.toDouble() }.toFloat()
    if (sumMin >= usable) {
        val factor = usable / sumMin
        drafts.forEach { it.minW *= factor }
    }
    val fixed = HashSet<Draft>()
    if (sumMin >= usable) fixed.addAll(drafts)
    repeat(4) {
        val freeSec = drafts.sumOf { if (it in fixed) 0L else (it.b - it.a).coerceAtLeast(0L) }
        val freePx = usable - drafts.sumOf { if (it in fixed) it.minW.toDouble() else 0.0 }.toFloat()
        drafts.forEach { d ->
            d.w = when {
                d in fixed -> d.minW
                freeSec > 0L -> ((d.b - d.a).toFloat() / freeSec.toFloat()) * freePx
                else -> freePx / drafts.size
            }
        }
        val tooSmall = drafts.filter { it !in fixed && it.w < it.minW }
        if (tooSmall.isEmpty()) return@repeat
        fixed.addAll(tooSmall)
    }

    var px = pad
    val out = drafts.map { d ->
        val x0 = px
        px += max(0f, d.w)
        PillBarSegment(d.isRide, d.a, d.b, d.label, d.legIndex, x0, px)
    }
    return out to (t0 to t1)
}

/**
 * Under-way progress pill matching web `.j-pill.glass` (index.html lines 869-885, 960-990, 2424-2429).
 * Parent (`Santiago.kt`) can render this at the top of the screen while `Panel.FollowRide` is active.
 */
@Composable
internal fun JourneyProgressPill(
    follow: FollowState,
    onEdit: () -> Unit,
    onTimeClick: (arrive: Boolean) -> Unit = {},
    onLegClick: (legIndex: Int) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current.density
    val textMeasurer = rememberTextMeasurer()

    val offset by EngineClock.offsetMs.collectAsState()
    val nowMs by produceState(EngineClock.nowMs(), offset) {
        while (true) {
            value = EngineClock.nowMs()
            delay(5_000)
        }
    }

    val journey = follow.journey
    val depSec = journey.dep
    val liveArrSec = ((follow.arrivalMs ?: (journey.arr * 1000L)) / 1000L).toInt()
    val isLate = liveArrSec - journey.arr >= 60

    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { shown = true }
    val enterOffset by animateFloatAsState(
        targetValue = if (shown || reducedMotion) 0f else -1.3f,
        animationSpec = tween(if (reducedMotion) 0 else 320, easing = ChromeSpringEasing),
        label = "jPillIn",
    )

    val depText = swissTime(depSec)
    val arrText = swissTime(liveArrSec)
    val editLabel = tr("Change the start or the destination")
    val depDesc = "${tr("Departure")} $depText"
    val arrDesc = "${tr("Arrival")} $arrText"

    Surface(
        modifier = modifier
            .height(54.dp)
            .graphicsLayer { translationY = enterOffset * size.height },
        shape = RoundedCornerShape(27.dp),
        color = palette.glass,
        border = BorderStroke(0.5.dp, palette.hair),
        shadowElevation = 8.dp,
    ) {
        Row(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // #jEdit
            Box(
                modifier = Modifier
                    .size(44.dp)
                    .clip(CircleShape)
                    .clickable(role = Role.Button, onClick = onEdit)
                    .semantics { contentDescription = editLabel },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painter = painterResource(R.drawable.chrome_pill_back),
                    contentDescription = null,
                    modifier = Modifier.size(19.dp),
                    tint = palette.barText,
                )
            }

            // #jDepBtn
            Box(
                modifier = Modifier
                    .fillMaxHeight()
                    .widthIn(min = 44.dp)
                    .clip(RoundedCornerShape(15.dp))
                    .clickable(role = Role.Button) { onTimeClick(false) }
                    .padding(horizontal = 4.dp)
                    .clearAndSetSemantics { contentDescription = depDesc },
                contentAlignment = Alignment.CenterStart,
            ) {
                Text(
                    text = depText,
                    color = palette.barText,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = (-0.17).sp,
                    maxLines = 1,
                )
            }

            // #jBar
            val lineLabelStyle = remember(palette.barText) {
                TextStyle(
                    color = palette.barText,
                    fontSize = 10.5.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 0.1.sp,
                )
            }
            var cachedSegments by remember { mutableStateOf<List<PillBarSegment>>(emptyList()) }

            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .pointerInput(follow.journey, follow.legIndex) {
                        detectTapGestures { pos ->
                            val hit = cachedSegments.firstOrNull { pos.x in it.x0..it.x1 }
                                ?: cachedSegments.lastOrNull()
                            if (hit != null) onLegClick(hit.legIndex)
                        }
                    },
            ) {
                val (segs, range) = layoutProgressBar(follow, size.width, density)
                cachedSegments = segs
                if (segs.isEmpty()) return@Canvas

                val (t0, t1) = range
                val nowSec = if (follow.gps && t1 > t0) {
                    t0 + ((t1 - t0) * follow.tripProgress.coerceIn(0f, 1f)).toLong()
                } else {
                    nowMs / 1000L
                }
                val live = if (follow.gps) !follow.arrived else nowSec in (t0 + 1) until t1
                val nx = when {
                    nowSec <= t0 -> 0f
                    nowSec >= t1 -> size.width
                    else -> {
                        val g = segs.firstOrNull { nowSec <= it.endSec } ?: segs.last()
                        val frac = if (g.endSec > g.startSec) {
                            ((nowSec - g.startSec).toFloat() / (g.endSec - g.startSec).toFloat()).coerceIn(0f, 1f)
                        } else 1f
                        g.x0 + (g.x1 - g.x0) * frac
                    }
                }

                val lineY = 33f * density
                val textY = 12f * density
                val dotStep = 8f * density
                val ballR = 2.5f * density
                val nodeR = 4.2f * density
                val inset = 4f * density

                fun drawBarArt(color: Color) {
                    val first = segs.first()
                    val last = segs.last()
                    segs.forEach { s ->
                        if (s.isRide) {
                            val xa = if (s === first) s.x0 else s.x0 + inset
                            val xb = max(xa, if (s === last) s.x1 else s.x1 - inset)
                            val strokeW = (if (s.legIndex == follow.legIndex) 7f else 4f) * density
                            drawLine(
                                color = color,
                                start = Offset(xa, lineY),
                                end = Offset(xb, lineY),
                                strokeWidth = strokeW,
                                cap = StrokeCap.Round,
                            )
                            if (s !== first) drawCircle(color, nodeR, Offset(xa, lineY))
                            if (s !== last) drawCircle(color, nodeR, Offset(xb, lineY))
                        } else {
                            val xa = s.x0 + (if (s === first) 10f else 6f) * density
                            val xb = s.x1 - (if (s === last) 10f else 6f) * density
                            val n = max(1, floor(max(0f, xb - xa) / dotStep).toInt() + 1)
                            val startX = (xa + xb) / 2f - ((n - 1) * dotStep) / 2f
                            for (k in 0 until n) {
                                drawCircle(color, ballR, Offset(startX + k * dotStep, lineY))
                            }
                        }
                    }
                    drawCircle(
                        color = color,
                        radius = 3.6f * density,
                        center = Offset(first.x0, lineY),
                        style = Stroke(width = 2f * density),
                    )
                    drawCircle(color, nodeR, Offset(last.x1, lineY))
                }

                clipRect(left = 0f, right = min(size.width, nx)) {
                    drawBarArt(palette.barText.copy(alpha = 0.32f))
                }
                clipRect(left = max(0f, nx), right = size.width) {
                    drawBarArt(palette.barText)
                }

                segs.forEach { s ->
                    if (!s.isRide || s.label.isBlank()) return@forEach
                    val measured = textMeasurer.measure(s.label, lineLabelStyle, maxLines = 1)
                    if (measured.size.width <= (s.x1 - s.x0) + 8f * density) {
                        val alpha = if (nowSec >= s.endSec) 0.32f else 1f
                        drawText(
                            textLayoutResult = measured,
                            color = palette.barText.copy(alpha = alpha),
                            topLeft = Offset((s.x0 + s.x1 - measured.size.width) / 2f, textY),
                        )
                    }
                }

                if (live) {
                    drawCircle(palette.you.copy(alpha = 0.18f), 9f * density, Offset(nx, lineY))
                    drawCircle(palette.barBg, 6.25f * density, Offset(nx, lineY))
                    drawCircle(palette.you, 4.5f * density, Offset(nx, lineY))
                }
            }

            // #jArrBtn
            Box(
                modifier = Modifier
                    .fillMaxHeight()
                    .widthIn(min = 44.dp)
                    .clip(RoundedCornerShape(15.dp))
                    .clickable(role = Role.Button) { onTimeClick(true) }
                    .padding(horizontal = 4.dp)
                    .clearAndSetSemantics { contentDescription = arrDesc },
                contentAlignment = Alignment.CenterEnd,
            ) {
                Text(
                    text = arrText,
                    color = if (isLate) palette.alert else palette.barText,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = (-0.17).sp,
                    maxLines = 1,
                )
            }
        }
    }
}
