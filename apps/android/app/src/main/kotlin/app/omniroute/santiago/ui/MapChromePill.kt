package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.VisibilityThreshold
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.rememberTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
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
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.InteractionSource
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
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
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
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.isPrimaryPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.util.lerp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.Locate
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.R
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import java.time.Instant
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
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
    val daySuffix =
        when (targetDate) {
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
    val scaleState =
        animateFloatAsState(
            targetValue = if (pressed && !draggedOut && !reducedMotion) 0.92f else 1f,
            animationSpec = tween(if (reducedMotion) 0 else 250, easing = ChromeSpringEasing),
            label = "pinTokScale",
        )
    // One transition drives the armed ring's alpha and width. It is read only while drawing, so the
    // pulse never recomposes the token; reduced motion keeps a steady, slightly heavier ring.
    val pulse: State<Float> =
        if (showArmed && !reducedMotion) {
            rememberInfiniteTransition(label = "pinArmed")
                .animateFloat(
                    initialValue = 0f,
                    targetValue = 1f,
                    animationSpec = infiniteRepeatable(tween(600), RepeatMode.Reverse),
                    label = "pinRingPulse",
                )
        } else {
            remember { mutableFloatStateOf(0f) }
        }

    val label =
        tr(
            if (start) "Start pin: drag it onto the map, or tap it and then tap the map"
            else "Destination pin: drag it onto the map, or tap it and then tap the map",
        )

    Box(
        modifier =
            Modifier.size(44.dp)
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
                                    if (
                                        !dragging &&
                                            controller != null &&
                                            exceedsPinDragSlop(startRoot, currentRoot, slopPx)
                                    ) {
                                        dragging = true
                                        pressed = false
                                        if (liftPx > 0f) {
                                            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                        }
                                        latestOnDragBegin()
                                        sessionId =
                                            controller.begin(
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
            modifier =
                Modifier.size(32.dp)
                    .graphicsLayer {
                        val s = scaleState.value
                        scaleX = s
                        scaleY = s
                    }
                    .then(
                        when {
                            draggedOut -> Modifier.border(1.5.dp, palette.barSecondary, CircleShape)
                            showArmed ->
                                Modifier.drawWithContent {
                                    drawContent()
                                    val p = pulse.value
                                    val ringWidth = (if (reducedMotion) 3.5f else lerp(2.5f, 5f, p)).dp.toPx()
                                    val ringAlpha = if (reducedMotion) 1f else lerp(1f, 0.35f, p)
                                    drawCircle(
                                        color = palette.you.copy(alpha = ringAlpha),
                                        radius = (size.minDimension - ringWidth) / 2f,
                                        style = Stroke(width = ringWidth),
                                    )
                                }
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
        modifier =
            Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onClick).semantics {
                contentDescription = description
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(18.dp).clip(CircleShape).background(palette.clearBg),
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
    fieldPress: MutableInteractionSource? = null,
    fieldModifier: Modifier = Modifier,
) {
    val displayText = value ?: placeholder
    val textColor =
        when {
            !value.isNullOrBlank() || placeholderAsValue -> palette.barText
            else -> palette.barSecondary
        }
    Row(
        modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp).padding(start = 1.dp),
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
            modifier =
                Modifier.weight(1f)
                    .heightIn(min = 46.dp)
                    .then(fieldModifier)
                    .clickable(
                        interactionSource = fieldPress,
                        // On the shared plate the whole bar answers the finger instead of a rectangle in it.
                        indication = if (fieldPress == null) LocalIndication.current else null,
                        role = Role.Button,
                        onClick = onFieldClick,
                    )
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

/** Collapsed 46dp search capsule shares the cheap pill/bar lane; expanded trip card uses the card lane. */
internal fun plannerBarGlassKind(planOpen: Boolean): GlassKind = if (planOpen) GlassKind.CARD else GlassKind.PILL

/**
 * Planner surface claims live GL only when not dragging a pin, its opacity has fully returned to 1f, and
 * expand/collapse geometry animations have settled, so GL never snaps in behind a fading, resizing, or kind-switching
 * surface.
 */
internal fun plannerBarLiveBackdrop(
    isDraggingPin: Boolean,
    cardAlpha: Float,
    geometrySettled: Boolean = true,
): Boolean = !isDraggingPin && cardAlpha >= 0.999f && geometrySettled

/** Journey progress pill claims live GL only once its entry slide has settled at rest. */
internal fun journeyPillLiveBackdrop(
    settled: Boolean,
    enterOffset: Float,
): Boolean = settled && abs(enterOffset) <= 0.001f

/**
 * Top search / trip-ends pill matching web `.trip` (index.html lines 690-809, 2394-2423).
 *
 * Idle state is a single 46dp pill ("Search places") with the destination pin token on the left and the turn-right plan
 * button on the right. Tapping the plan button (or setting a start, destination, time or start pin) expands the card to
 * show the start row, swap button, and "Leave now" / "Less outside" / "Close" chips.
 *
 * With a [shell] it draws no surface: it stands on the plate that the shell also carries into Search. [journeyMode] is
 * whether it heads a journey's sheet; the workspace holds on to it while Search covers the map.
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
    shell: SearchShellState? = null,
    journeyMode: Boolean = model.panel == Panel.Results || model.panel == Panel.Details,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current.density
    val start = model.onboard?.let { model.onLine.ifEmpty { tr("On board") } } ?: model.origin?.displayName()
    val end = model.destination?.displayName()
    val inJourneyMode = journeyMode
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

    var localExpanded by rememberSaveable(inJourneyMode) { mutableStateOf(false) }
    val planOpen = planExpanded ?: (localExpanded || hasTripState)
    val showChips = planOpen && (end != null || !inJourneyMode)
    // Skip creating expand/collapse transition subtrees on the collapsed home-map pill until first open.
    val initiallyOpen = remember { planOpen }
    val initiallyChips = remember { showChips }
    var expandMounted by remember { mutableStateOf(planOpen || showChips) }
    if ((planOpen || showChips) && !expandMounted) expandMounted = true
    val startRowVisibleState =
        if (expandMounted) {
            remember { MutableTransitionState(initiallyOpen) }
                .also {
                    if (it.targetState != planOpen) it.targetState = planOpen
                }
        } else null
    val chipsVisibleState =
        if (expandMounted) {
            remember { MutableTransitionState(initiallyChips) }
                .also {
                    if (it.targetState != showChips) it.targetState = showChips
                }
        } else null
    if (shell != null) SideEffect { shell.plannerTall = planOpen }
    // Only the fields: a pin keeps its finger to itself.
    val fieldTouch = if (shell != null) Modifier.searchShellTouch(shell) else Modifier

    val isDraggingPin = pinDrag?.isDragging == true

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

    val content: @Composable () -> Unit = {
        Column(Modifier.fillMaxWidth()) {
            // .trip-rows: fields column + centered 44dp plan/swap action column on the right
            Row(
                modifier = Modifier.fillMaxWidth().padding(end = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    if (startRowVisibleState != null)
                        AnimatedVisibility(
                            visibleState = startRowVisibleState,
                            enter =
                                expandVertically(plannerRowSize(reducedMotion)) + fadeIn(plannerRowFade(reducedMotion)),
                            exit =
                                shrinkVertically(plannerRowSize(reducedMotion)) +
                                    fadeOut(plannerRowFade(reducedMotion)),
                        ) {
                            if (shell != null) DisposableEffect(shell) { onDispose { shell.startRow = 0f } }
                            Column(Modifier.fillMaxWidth().onSizeChanged { shell?.startRow = it.height.toFloat() }) {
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
                                    onClear =
                                        if (start != null) {
                                            {
                                                model.onboard = null
                                                model.origin = null
                                                if (model.destination != null) model.locate(Locate.Start)
                                            }
                                        } else null,
                                    fieldPress = shell?.fieldPress,
                                    fieldModifier = fieldTouch,
                                )
                                Box(
                                    modifier =
                                        Modifier.fillMaxWidth()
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
                        onClear =
                            if (end != null) {
                                {
                                    model.home()
                                    model.destination = null
                                }
                            } else null,
                        fieldPress = shell?.fieldPress,
                        fieldModifier = fieldTouch,
                    )
                }

                // .trip-btn: 44dp hit target with 36dp inner circle (filled in plan-open)
                val tripBtnInteraction = remember { MutableInteractionSource() }
                val tripBtnPressed by tripBtnInteraction.collectIsPressedAsState()
                val tripBtnBgState =
                    animateColorAsState(
                        targetValue = if (planOpen || tripBtnPressed) palette.pressed else Color.Transparent,
                        animationSpec = tween(if (reducedMotion) 0 else 180),
                        label = "tripBtnBg",
                    )
                val tripBtnDesc = tr(if (planOpen) "Swap start and destination" else "Choose where the trip starts")
                Box(
                    modifier =
                        Modifier.size(44.dp)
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
                        modifier =
                            Modifier.size(36.dp).clip(CircleShape).drawBehind { drawCircle(tripBtnBgState.value) },
                        contentAlignment = Alignment.Center,
                    ) {
                        if (!expandMounted) {
                            Icon(
                                painter = painterResource(R.drawable.chrome_trip_plan),
                                contentDescription = null,
                                modifier = Modifier.size(20.dp),
                                tint = palette.icon,
                            )
                        } else {
                            val iconState = remember { MutableTransitionState(initiallyOpen) }
                            iconState.targetState = planOpen
                            val iconTransition = rememberTransition(iconState, label = "tripBtnIcon")
                            iconTransition.AnimatedContent(
                                transitionSpec = {
                                    if (reducedMotion) {
                                        fadeIn(tween(0)) togetherWith fadeOut(tween(0))
                                    } else {
                                        (fadeIn(tween(150)) + scaleIn(tween(200, easing = ChromeSpringEasing), 0.7f))
                                            .togetherWith(fadeOut(tween(120)) + scaleOut(tween(150), 0.7f))
                                    }
                                },
                            ) { expanded ->
                                Icon(
                                    painter =
                                        painterResource(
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
            }

            // .trip-chips: When chip, Less outside toggle, and Close (hidden in journey mode)
            if (chipsVisibleState != null)
                AnimatedVisibility(
                    visibleState = chipsVisibleState,
                    enter = expandVertically(plannerRowSize(reducedMotion)) + fadeIn(plannerRowFade(reducedMotion)),
                    exit = shrinkVertically(plannerRowSize(reducedMotion)) + fadeOut(plannerRowFade(reducedMotion)),
                ) {
                    Column(Modifier.fillMaxWidth()) {
                        Box(
                            modifier = Modifier.fillMaxWidth().height(1.dp).background(palette.hair),
                        )
                        if (end == null && !inJourneyMode) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp),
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
                            val whenClickLabel = tr("Choose when to leave or arrive")
                            val nowMs = EngineClock.nowMs()
                            val timeSeconds = model.time
                            val timeFormatted = if (timeSeconds != null) formatted(timeSeconds, "HH:mm") else ""
                            val dayFormatted = if (timeSeconds != null) formatted(timeSeconds, "EEE d MMM") else ""
                            val whenText =
                                formatWhenChipText(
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
                                modifier = Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(0.dp),
                            ) {
                                if (end != null) {
                                    // #whenChip
                                    val whenEnabled = model.onboard == null
                                    val whenPress = remember { MutableInteractionSource() }
                                    Box(
                                        modifier =
                                            Modifier.heightIn(min = 48.dp)
                                                .clickable(
                                                    interactionSource = whenPress,
                                                    indication = null,
                                                    enabled = whenEnabled,
                                                    onClickLabel = whenClickLabel,
                                                    role = Role.Button,
                                                    onClick = { model.push(Panel.Time) },
                                                )
                                                .alpha(if (whenEnabled) 1f else 0.45f),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Row(
                                            modifier =
                                                Modifier.chipPress(whenPress, reducedMotion)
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
                                    val outsideBgState =
                                        animateColorAsState(
                                            targetValue = if (lessOutside) palette.navy else palette.pressed,
                                            animationSpec = tween(if (reducedMotion) 0 else 200),
                                            label = "outsideBg",
                                        )
                                    val outsideFgState =
                                        animateColorAsState(
                                            targetValue = if (lessOutside) Color.White else palette.barText,
                                            animationSpec = tween(if (reducedMotion) 0 else 200),
                                            label = "outsideFg",
                                        )
                                    val outsideStatus = if (lessOutside) tr("On") else tr("Off")
                                    val outsidePress = remember { MutableInteractionSource() }
                                    Box(
                                        modifier =
                                            Modifier.heightIn(min = 48.dp)
                                                .clickable(
                                                    interactionSource = outsidePress,
                                                    indication = null,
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
                                            modifier =
                                                Modifier.chipPress(outsidePress, reducedMotion)
                                                    .heightIn(min = 30.dp)
                                                    .clip(RoundedCornerShape(15.dp))
                                                    .drawBehind { drawRect(outsideBgState.value) }
                                                    .padding(start = 9.dp, end = 12.dp, top = 4.dp, bottom = 4.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                                        ) {
                                            LessOutsideChipContent(outsideFgState)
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

    val placed = modifier.onGloballyPositioned { coords ->
        pinDrag?.updateCardBounds(coords.boundsInRoot())
        val rootSize = coords.findRootCoordinates().size
        if (rootSize.width > 0 && rootSize.height > 0) {
            pinDrag?.updateFallbackViewport(
                Rect(0f, 0f, rootSize.width.toFloat(), rootSize.height.toFloat()),
            )
        }
    }
    if (shell != null) {
        Box(placed) { content() }
    } else {
        PlannerCard(
            modifier = placed,
            planOpen = planOpen,
            isDraggingPin = isDraggingPin,
            geometrySettled = {
                (startRowVisibleState == null || startRowVisibleState.isIdle) &&
                    (chipsVisibleState == null || chipsVisibleState.isIdle)
            },
            content = content,
        )
    }
}

@Composable
private fun LessOutsideChipContent(colorState: State<Color>) {
    val fg = colorState.value
    Icon(
        painter = painterResource(R.drawable.chrome_less_outside),
        contentDescription = null,
        modifier = Modifier.size(16.dp),
        tint = fg,
    )
    Text(
        text = tr("Less outside"),
        color = fg,
        fontSize = 14.sp,
        lineHeight = 18.sp,
        fontWeight = FontWeight.SemiBold,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

/** The planner's own surface, for a planner without the shell it shares with Search. */
@Composable
private fun PlannerCard(
    modifier: Modifier,
    planOpen: Boolean,
    isDraggingPin: Boolean,
    geometrySettled: () -> Boolean,
    content: @Composable () -> Unit,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
    val reducedMotion = rememberReducedMotion()
    val barBg by
        animateColorAsState(
            targetValue = palette.barBg,
            animationSpec = tween(if (reducedMotion) 0 else 300),
            label = "tripCardBg",
        )
    val cardAlphaState =
        animateFloatAsState(
            targetValue = if (isDraggingPin) PIN_DRAG_CARD_ALPHA else 1f,
            animationSpec = tween(if (reducedMotion) 0 else 150),
            label = "tripCardDragAlpha",
        )
    val latestSettled by rememberUpdatedState(geometrySettled)
    val plannerLiveBackdrop by
        remember(isDraggingPin, cardAlphaState) {
            derivedStateOf {
                plannerBarLiveBackdrop(
                    isDraggingPin = isDraggingPin,
                    cardAlpha = if (isDraggingPin) PIN_DRAG_CARD_ALPHA else cardAlphaState.value,
                    geometrySettled = latestSettled(),
                )
            }
        }
    Surface(
        modifier =
            modifier
                .graphicsLayer { alpha = cardAlphaState.value }
                .then(
                    if (glass) {
                        // Collapsed 46dp capsule uses the lightweight pill lane; expanded card uses the card lane.
                        // Stay on frosted fallback during pin drag, fade-back, or animated expand/collapse geometry.
                        Modifier.liquidGlassSurface(
                            plannerBarGlassKind(planOpen),
                            23.dp,
                            liveBackdrop = plannerLiveBackdrop,
                        )
                    } else Modifier,
                ),
        shape = RoundedCornerShape(23.dp),
        color = if (glass) Color.Transparent else barBg,
        shadowElevation = if (glass) 0.dp else 6.dp,
        content = content,
    )
}

/** Rows that come and go. A spring keeps its speed when it is turned round halfway; a tween starts over. */
private fun plannerRowSize(reduced: Boolean): FiniteAnimationSpec<IntSize> =
    if (reduced) snap()
    else spring(dampingRatio = 1f, stiffness = 620f, visibilityThreshold = IntSize.VisibilityThreshold)

private fun plannerRowFade(reduced: Boolean): FiniteAnimationSpec<Float> =
    if (reduced) snap() else spring(dampingRatio = 1f, stiffness = 900f)

/** The visible part of a chip gives way under the finger; its touch target stays where it is. */
@Composable
private fun Modifier.chipPress(source: InteractionSource, reducedMotion: Boolean): Modifier {
    val pressed by source.collectIsPressedAsState()
    val scale =
        animateFloatAsState(
            targetValue = if (pressed && !reducedMotion) 0.95f else 1f,
            animationSpec = if (reducedMotion) snap() else spring(dampingRatio = 0.72f, stiffness = 900f),
            label = "plannerChipPress",
        )
    return graphicsLayer {
        scaleX = scale.value
        scaleY = scale.value
    }
}

@Composable
private fun QuietChip(
    label: String,
    palette: ChromePalette,
    onClick: () -> Unit,
) {
    val reducedMotion = rememberReducedMotion()
    val press = remember { MutableInteractionSource() }
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .clickable(interactionSource = press, indication = null, role = Role.Button, onClick = onClick)
                .padding(horizontal = 12.dp, vertical = 4.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            modifier = Modifier.chipPress(press, reducedMotion),
            color = palette.barSecondary,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
        )
    }
}

// ---------- Under-way progress pill (web .j-pill / apps/web/src/app/pill.ts) ----------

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

/** Proportional segment layout matching apps/web/src/app/pill.ts barLayout(). */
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
            drafts +=
                Draft(
                    isRide = false,
                    a = cursor,
                    b = a,
                    label = "",
                    legIndex = (idx - 1).coerceAtLeast(0),
                    minW = (if (rides > 0) 16f else 17f) * density,
                )
        }
        drafts +=
            Draft(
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
        drafts +=
            Draft(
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
            d.w =
                when {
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
 * Seconds "now" along the journey, as progressTime() in apps/web/src/app/tracking.ts: with GPS as far into the times of
 * the walk or ride one is on as one is along its way (the bar goes by time: a short walk can be a third of it),
 * otherwise the (engine) wall clock.
 */
internal fun pillNowSeconds(follow: FollowState, nowMs: Long, t0: Long, t1: Long): Long {
    val leg = follow.journey.legsList.getOrNull(follow.legIndex)
    if (!follow.gps || leg == null || t1 <= t0) return nowMs / 1000L
    if (follow.arrived) return t1
    val start = (if (leg.hasRide()) leg.ride.from.departure else leg.walk.dep)?.toLong() ?: return nowMs / 1000L
    val end = (if (leg.hasRide()) leg.ride.to.arrival else leg.walk.arr)?.toLong() ?: return nowMs / 1000L
    return (start + ((end - start) * follow.legProgress.coerceIn(0f, 1f)).toLong()).coerceIn(t0, t1)
}

/** 0..1 share of the journey that is behind [nowSec]. */
internal fun pillProgressFraction(nowSec: Long, t0: Long, t1: Long): Float =
    if (t1 <= t0) 0f else ((nowSec - t0).toFloat() / (t1 - t0).toFloat()).coerceIn(0f, 1f)

/** X of the "you are here" marker inside the laid-out bar (left-to-right coordinates). */
internal fun pillMarkerX(segs: List<PillBarSegment>, nowSec: Long, t0: Long, t1: Long, width: Float): Float =
    when {
        segs.isEmpty() || nowSec <= t0 -> 0f
        nowSec >= t1 -> width
        else -> {
            val g = segs.firstOrNull { nowSec <= it.endSec } ?: segs.last()
            val frac =
                if (g.endSec > g.startSec) {
                    ((nowSec - g.startSec).toFloat() / (g.endSec - g.startSec).toFloat()).coerceIn(0f, 1f)
                } else 1f
            g.x0 + (g.x1 - g.x0) * frac
        }
    }

/** The bar is laid out left-to-right; in RTL it is drawn and hit-tested mirrored. */
internal fun mirrorPillX(x: Float, width: Float, rtl: Boolean): Float = if (rtl) width - x else x

/** Whole minutes the live arrival is behind the plan; 0 below the one-minute threshold. */
internal fun pillLateMinutes(plannedArrSec: Int, liveArrSec: Int): Int {
    val delta = liveArrSec - plannedArrSec
    return if (delta >= 60) delta / 60 else 0
}

/** Spoken time for the arrival button, e.g. "Arrival 12:40, 5 min late". */
internal fun pillArrivalDescription(label: String, time: String, lateMinutes: Int, lateTemplate: String): String =
    if (lateMinutes > 0) "$label $time, ${lateTemplate.replace("{1}", lateMinutes.toString())}" else "$label $time"

/** A ride label that fits its segment, measured once per layout instead of on every draw. */
private class PillLabel(val seg: PillBarSegment, val layout: TextLayoutResult)

private fun DrawScope.drawProgressBarArt(
    segs: List<PillBarSegment>,
    color: Color,
    activeLeg: Int,
    density: Float,
) {
    val lineY = 33f * density
    val dotStep = 8f * density
    val ballR = 2.5f * density
    val nodeR = 4.2f * density
    val inset = 4f * density
    val first = segs.first()
    val last = segs.last()
    segs.forEach { s ->
        if (s.isRide) {
            val xa = if (s === first) s.x0 else s.x0 + inset
            val xb = max(xa, if (s === last) s.x1 else s.x1 - inset)
            val strokeW = (if (s.legIndex == activeLeg) 7f else 4f) * density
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

/** Polls [now] every [intervalMs] only while the host lifecycle is at least [Lifecycle.State.STARTED]. */
@Composable
internal fun rememberStartedClockMs(
    intervalMs: Long,
    key: Any? = Unit,
    now: () -> Long,
): State<Long> {
    val lifecycleOwner = LocalLifecycleOwner.current
    val latestNow by rememberUpdatedState(now)
    return produceState(latestNow(), key, intervalMs, lifecycleOwner) {
        lifecycleOwner.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                value = latestNow()
                delay(intervalMs)
            }
        }
    }
}

/**
 * Under-way progress pill matching web `.j-pill.glass` (index.html lines 869-885, 960-990, 2424-2429). Parent
 * (`Santiago.kt`) can render this at the top of the screen while `Panel.FollowRide` is active.
 *
 * Accessibility: the bar is a progress element (range + "N percent complete") with a "show the current leg" action and
 * one custom action per ride; the times announce their labels, an "edit" click label and the delay. Nothing is
 * announced on its own (no live region), so TalkBack focus stays with the user. Draw-phase work: the layout and the
 * label measurements are cached per width/journey, so neither the canvas nor the 5 s clock tick writes state or
 * measures text.
 */
@Composable
internal fun JourneyProgressPill(
    follow: FollowState,
    onEdit: () -> Unit,
    onTimeClick: (arrive: Boolean) -> Unit = {},
    onLegClick: (legIndex: Int) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
    val reducedMotion = rememberReducedMotion()
    val density = LocalDensity.current.density
    val fontScale = LocalDensity.current.fontScale
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val textMeasurer = rememberTextMeasurer()
    val latestLegClick by rememberUpdatedState(onLegClick)

    val offset by EngineClock.offsetMs.collectAsState()
    val nowState = rememberStartedClockMs(intervalMs = 5_000L, key = offset) { EngineClock.nowMs() }

    val journey = follow.journey
    val depSec = journey.dep
    val liveArrSec = ((follow.arrivalMs ?: (journey.shownArr * 1000L)) / 1000L).toInt()
    val lateMinutes = pillLateMinutes(journey.shownArr, liveArrSec)
    val isLate = lateMinutes > 0

    // The map draws glass under the pill from the frame its entry has really ended, however long that took.
    val enter = remember { Animatable(if (reducedMotion) 0f else -1.3f) }
    LaunchedEffect(reducedMotion) {
        if (reducedMotion) enter.snapTo(0f) else enter.animateTo(0f, tween(320, easing = ChromeSpringEasing))
    }
    val pillLiveBackdrop by
        remember(enter) {
            derivedStateOf { journeyPillLiveBackdrop(settled = !enter.isRunning, enterOffset = enter.value) }
        }

    val depText = swissTime(depSec)
    val arrText = swissTime(liveArrSec)
    val editLabel = tr("Change the start or the destination")
    val depDesc = "${tr("Departure")} $depText"
    val arrDesc = pillArrivalDescription(tr("Arrival"), arrText, lateMinutes, tr("{1} min late"))
    val editDepLabel = tr("Edit the departure time")
    val editArrLabel = tr("Edit the arrival time")
    val progressLabel = tr("Journey progress")
    val percentTemplate = tr("{1} percent complete")
    val showCurrentLabel = tr("Show the current leg")
    val showLineTemplate = tr("Show line {1}")

    // Layout depends only on the journey, the live arrival and the measured width.
    var barWidthPx by remember { mutableFloatStateOf(0f) }
    val barLayout =
        remember(journey, follow.arrivalMs, barWidthPx, density) {
            layoutProgressBar(follow, barWidthPx, density)
        }
    val segs = barLayout.first
    val t0 = barLayout.second.first
    val t1 = barLayout.second.second

    val lineLabelStyle =
        remember(palette.barText) {
            TextStyle(
                color = palette.barText,
                fontSize = 10.5.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.1.sp,
            )
        }
    val labels =
        remember(segs, lineLabelStyle, textMeasurer, density, fontScale) {
            segs.mapNotNull { s ->
                if (!s.isRide || s.label.isBlank()) return@mapNotNull null
                val measured = textMeasurer.measure(s.label, lineLabelStyle, maxLines = 1)
                if (measured.size.width <= (s.x1 - s.x0) + 8f * density) PillLabel(s, measured) else null
            }
        }
    val rideActions =
        remember(segs, showLineTemplate) {
            segs
                .filter { it.isRide && it.label.isNotBlank() }
                .map { s ->
                    CustomAccessibilityAction(showLineTemplate.replace("{1}", s.label)) {
                        latestLegClick(s.legIndex)
                        true
                    }
                }
        }

    Surface(
        modifier =
            modifier
                .height(54.dp)
                .graphicsLayer { translationY = enter.value * size.height }
                .then(
                    if (glass) Modifier.liquidGlassSurface(GlassKind.PILL, 27.dp, liveBackdrop = pillLiveBackdrop)
                    else Modifier,
                ),
        shape = RoundedCornerShape(27.dp),
        color = if (glass) Color.Transparent else palette.glass,
        border = if (glass) null else BorderStroke(0.5.dp, palette.hair),
        shadowElevation = if (glass) 0.dp else 8.dp,
    ) {
        Row(
            modifier = Modifier.fillMaxSize().padding(horizontal = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // #jEdit
            Box(
                modifier =
                    Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onEdit).semantics {
                        contentDescription = editLabel
                    },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painter = painterResource(R.drawable.chrome_pill_back),
                    contentDescription = null,
                    modifier =
                        Modifier.size(19.dp).then(if (rtl) Modifier.graphicsLayer { scaleX = -1f } else Modifier),
                    tint = palette.barText,
                )
            }

            // #jDepBtn
            Box(
                modifier =
                    Modifier.fillMaxHeight()
                        .widthIn(min = 48.dp)
                        .clip(RoundedCornerShape(15.dp))
                        .clickable(onClickLabel = editDepLabel, role = Role.Button) { onTimeClick(false) }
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
            Canvas(
                modifier =
                    Modifier.weight(1f)
                        .fillMaxHeight()
                        .onSizeChanged { barWidthPx = it.width.toFloat() }
                        .pointerInput(segs, rtl) {
                            detectTapGestures { pos ->
                                val x = mirrorPillX(pos.x, size.width.toFloat(), rtl)
                                val hit = segs.firstOrNull { x in it.x0..it.x1 } ?: segs.lastOrNull()
                                if (hit != null) latestLegClick(hit.legIndex)
                            }
                        }
                        .semantics {
                            val nowSec = pillNowSeconds(follow, nowState.value, t0, t1)
                            val fraction = if (follow.arrived) 1f else pillProgressFraction(nowSec, t0, t1)
                            contentDescription = progressLabel
                            progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f)
                            stateDescription = percentTemplate.replace("{1}", (fraction * 100f).roundToInt().toString())
                            onClick(label = showCurrentLabel) {
                                latestLegClick(follow.legIndex)
                                true
                            }
                            customActions = rideActions
                        },
            ) {
                if (segs.isEmpty()) return@Canvas
                val width = size.width
                val nowSec = pillNowSeconds(follow, nowState.value, t0, t1)
                val live = if (follow.gps) !follow.arrived else nowSec in (t0 + 1) until t1
                val nx = pillMarkerX(segs, nowSec, t0, t1, width)
                val lineY = 33f * density
                val textY = 12f * density

                withTransform({ if (rtl) scale(-1f, 1f, pivot = Offset(width / 2f, 0f)) }) {
                    clipRect(left = 0f, right = min(width, nx)) {
                        drawProgressBarArt(segs, palette.barText.copy(alpha = 0.32f), follow.legIndex, density)
                    }
                    clipRect(left = max(0f, nx), right = width) {
                        drawProgressBarArt(segs, palette.barText, follow.legIndex, density)
                    }
                    if (live) {
                        drawCircle(palette.you.copy(alpha = 0.18f), 9f * density, Offset(nx, lineY))
                        drawCircle(palette.barBg, 6.25f * density, Offset(nx, lineY))
                        drawCircle(palette.you, 4.5f * density, Offset(nx, lineY))
                    }
                }

                // Text is never mirrored: only its centre follows the layout direction.
                labels.forEach { label ->
                    val s = label.seg
                    val centre = mirrorPillX((s.x0 + s.x1) / 2f, width, rtl)
                    val alpha = if (nowSec >= s.endSec) 0.32f else 1f
                    drawText(
                        textLayoutResult = label.layout,
                        color = palette.barText.copy(alpha = alpha),
                        topLeft = Offset(centre - label.layout.size.width / 2f, textY),
                    )
                }
            }

            // #jArrBtn
            Box(
                modifier =
                    Modifier.fillMaxHeight()
                        .widthIn(min = 48.dp)
                        .clip(RoundedCornerShape(15.dp))
                        .clickable(onClickLabel = editArrLabel, role = Role.Button) { onTimeClick(true) }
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
