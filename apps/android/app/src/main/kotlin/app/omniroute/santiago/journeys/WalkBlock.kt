package app.omniroute.santiago.journeys

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.transfers.LayoutWalk
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.StationSection
import app.omniroute.santiago.transfers.canViewTransfer
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.layoutWalk
import app.omniroute.santiago.transfers.stationSection
import app.omniroute.santiago.transfers.stationWarning
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.Quay
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException

internal fun formatLevel(level: Float): String = if (level % 1f == 0f) level.toInt().toString() else level.toString()

internal val Walk.estimatedDuration: Boolean
    get() = approximate && !directionsUnavailable && kind != WalkKind.WALK_KIND_TRANSFER

internal val Journey.hasEstimatedWalk: Boolean
    get() = legsList.any { it.hasWalk() && it.walk.estimatedDuration }

internal val Journey.hasUncheckedStairs: Boolean
    get() = legsList.any { it.hasWalk() && it.walk.approximate && !it.walk.directionsUnavailable }

/** "Fewer stairs" is chosen in the settings: a walk that was not looked at for stairs says so. */
internal val LocalFewerStairs = compositionLocalOf { false }

internal val Walk.uncertain: Boolean
    get() =
        approximate ||
            hasApproxStart() ||
            hasApproxEnd() ||
            unmappedLevelChanges > 0 ||
            noStepFreeDoor ||
            distanceM > 0 && geometry.isEmpty() && stepsCount == 0
internal val Walk.hasStairs: Boolean
    get() =
        stairsUp > 0 ||
            stairsDown > 0 ||
            stepsList.any {
                it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_UP || it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN
            }
internal val Walk.hasEscalators: Boolean
    get() =
        escalators > 0 ||
            stepsList.any {
                it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP ||
                    it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN
            }
internal val Walk.confirmedStepFree: Boolean
    get() = stepFree && !uncertain && !hasStairs && !hasEscalators && closedM == 0 && doorAccessIssue == null

@Composable
internal fun walkMetaSummary(
    walk: Walk,
    stepFree: Boolean,
    stationWarning: Boolean,
    level: String? = null,
): Pair<String, Boolean> {
    val items = mutableListOf<String>()
    if (walk.distanceM > 0) items.add(distance(walk.distanceM))
    if (walk.climbM >= 10) items.add("↑ " + (walk.climbM / 5.0).roundToInt() * 5 + " m")
    level?.let(items::add)
    if (walk.stairsUp > 0) items.add(phrase(if (walk.stairsUp == 1) "{1} step up" else "{1} steps up", walk.stairsUp))
    if (walk.stairsDown > 0)
        items.add(phrase(if (walk.stairsDown == 1) "{1} step down" else "{1} steps down", walk.stairsDown))
    if (walk.stairsUp == 0 && walk.stairsDown == 0 && walk.hasStairs) items.add(tr("Stairs"))
    if (walk.hasEscalators)
        items.add(if (walk.escalators <= 1) tr("escalator") else phrase("{1} escalators", walk.escalators))
    if (walk.lifts > 0) items.add(if (walk.lifts == 1) tr("Lift") else phrase("{1} lifts", walk.lifts))
    val stepFreeBadge = !stationWarning && walk.confirmedStepFree && (stepFree || walk.lifts > 0 || walk.hasEscalators)
    return items.joinToString(" · ") to stepFreeBadge
}

/**
 * "down to level −3", where a walk ends on another floor than it begins: at a platform by what the engine knows of it,
 * else on the street.
 */
@Composable
private fun levelWords(before: Quay?, after: Quay?): String? {
    val from = before?.level ?: 0f
    val to = after?.level ?: 0f
    val floor = formatLevel(to).replace('-', '−')
    return when {
        from == to -> null
        to == 0f -> tr(if (to < from) "down to street level" else "up to street level")
        else -> phrase(if (to < from) "down to level {1}" else "up to level {1}", floor)
    }
}

private fun directionIcon(step: WalkStep): ImageVector =
    when (step.kind) {
        WalkStepKind.WALK_STEP_KIND_LIFT -> Icons.Default.Elevator
        WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP,
        WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN -> Icons.Default.Escalator
        WalkStepKind.WALK_STEP_KIND_STAIRS_UP -> KIcons.StairsUp
        WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN -> KIcons.StairsDown
        WalkStepKind.WALK_STEP_KIND_RAMP_UP -> Icons.Default.ArrowUpward
        WalkStepKind.WALK_STEP_KIND_RAMP_DOWN -> Icons.Default.ArrowDownward
        WalkStepKind.WALK_STEP_KIND_ARRIVE -> KIcons.Flag
        WalkStepKind.WALK_STEP_KIND_PLATFORM -> KIcons.Rail
        else ->
            when {
                step.text.startsWith("Turn left", true) -> Icons.Default.TurnLeft
                step.text.startsWith("Turn right", true) -> Icons.Default.TurnRight
                step.text.startsWith("Bear left", true) -> Icons.Default.TurnSlightLeft
                step.text.startsWith("Bear right", true) -> Icons.Default.TurnSlightRight
                step.text.startsWith("Turn sharp left", true) -> Icons.Default.TurnSharpLeft
                step.text.startsWith("Turn sharp right", true) -> Icons.Default.TurnSharpRight
                step.text.startsWith("Turn around", true) -> Icons.Default.UTurnLeft
                step.kind == WalkStepKind.WALK_STEP_KIND_CROSS -> Icons.Default.Traffic
                else -> KIcons.Walk
            }
    }

/** Matches `.kj .steps .step` (`stepRow()` in apps/web/src/app/sheet-content.ts). */
@Composable
private fun WalkingDirection(step: WalkStep, active: Boolean, onClick: (() -> Unit)?) {
    val kj = kjColors()
    val arrive = step.kind == WalkStepKind.WALK_STEP_KIND_ARRIVE
    val enabled =
        if (onClick == null) Modifier
        else
            Modifier.clickable(role = Role.Button, onClickLabel = tr("Show on map"), onClick = onClick).semantics {
                selected = active
            }
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .then(
                    if (active) Modifier.background(kj.brandTint).border(1.dp, kj.brand, RoundedCornerShape(8.dp))
                    else Modifier,
                )
                .then(enabled)
                .heightIn(min = 44.dp)
                .padding(horizontal = 8.dp, vertical = 10.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = directionIcon(step),
            contentDescription = null,
            modifier = Modifier.padding(top = 1.dp).size(18.dp),
            tint = if (active) kj.ink else kj.ink2,
        )
        Text(
            text = stepLabel(step),
            modifier = Modifier.weight(1f),
            color = kj.ink,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = if (active || arrive) FontWeight.Bold else FontWeight.Normal,
        )
        if (step.hasLevel() && step.hasToLevel() && step.level != step.toLevel) {
            Row(
                modifier =
                    Modifier.heightIn(min = 20.dp)
                        .background(kj.tonal, RoundedCornerShape(4.dp))
                        .border(1.dp, kj.line, RoundedCornerShape(4.dp))
                        .padding(horizontal = 6.dp, vertical = 1.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = formatLevel(step.level),
                    color = kj.ink,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                )
                Icon(KIcons.Go, contentDescription = null, modifier = Modifier.size(11.dp), tint = kj.ink)
                Text(
                    text = formatLevel(step.toLevel),
                    color = kj.ink,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                )
            }
        }
    }
}

/** Animated walking directions expander + step list (shared by WalkBlock and TransferLadder). */
@Composable
internal fun WalkDirectionsExpander(
    part: Part.Foot,
    actions: JourneyActions,
    activeStep: Int,
    defaultExpanded: Boolean = false,
) {
    val walk = part.walk
    if (walk.stepsCount <= 0) return
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    var expanded by rememberSaveable(part.index, walk.geometry) { mutableStateOf(defaultExpanded) }
    LaunchedEffect(activeStep) {
        if (activeStep >= 0) expanded = true
    }

    Disclosure(expanded, { expanded = !expanded }, Modifier.fillMaxWidth(), iconTint = kj.ink) {
        Text(
            text = if (expanded) tr("Hide directions") else phrase("Walking directions ({1})", walk.stepsCount),
            color = kj.ink,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.Bold,
        )
    }
    AnimatedVisibility(
        visible = expanded,
        enter = if (reduced) fadeIn(tween(1)) else expandVertically(tween(240, easing = KjEase)) + fadeIn(tween(180)),
        exit = if (reduced) fadeOut(tween(1)) else shrinkVertically(tween(200, easing = KjEase)) + fadeOut(tween(140)),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(top = 2.dp, bottom = 4.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            walk.stepsList.forEachIndexed { index, step ->
                val action = actions.onStep?.let { focus -> { focus(part.index, index) } }
                WalkingDirection(step, activeStep == index, action)
            }
        }
    }
}

/** Unified dotted-rail timeline row (`.kj .tl-row.tl-walk`). */
@Composable
private fun TlWalkRow(
    timeLabel: String,
    showIcon: Boolean,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    val kj = kjColors()
    val timeW = timelineTimeWidth()
    val railW = TIMELINE_RAIL_WIDTH

    Row(
        modifier =
            modifier.fillMaxWidth().padding(horizontal = 16.dp).drawBehind {
                val isRtl = layoutDirection == LayoutDirection.Rtl
                val railPx = railW.toPx()
                val railLeft = if (isRtl) size.width - timeW.toPx() - railPx else timeW.toPx()
                val railCenter = railLeft + railPx / 2f
                val dotRadius = 4.dp.toPx()
                val dotStep = 18.dp.toPx()
                var y = 4.dp.toPx() + dotRadius
                while (y < size.height - dotRadius) {
                    drawCircle(kj.dot, dotRadius, Offset(railCenter, y))
                    y += dotStep
                }
            },
        verticalAlignment = Alignment.Top,
    ) {
        Box(
            modifier = Modifier.width(timeW).padding(top = 8.dp, bottom = 6.dp, end = 6.dp),
        ) {
            if (timeLabel.isNotBlank()) {
                Text(
                    text = timeLabel,
                    color = kj.ink2,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 2,
                )
            }
        }
        Box(
            modifier = Modifier.width(railW),
            contentAlignment = Alignment.TopCenter,
        ) {
            if (showIcon) {
                Box(
                    modifier = Modifier.padding(top = 5.dp).requiredSize(22.dp).background(kj.surface, CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(KIcons.Walk, contentDescription = null, modifier = Modifier.size(18.dp), tint = kj.ink)
                }
            }
        }
        Column(
            modifier = Modifier.weight(1f).padding(start = TIMELINE_NAME_GAP, top = 4.dp, bottom = 4.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
            content = content,
        )
    }
}

@Composable
internal fun waitMessage(wait: StopWait): String =
    when {
        wait.indoorWalk != null -> phrase("Wait indoors, {1} min away", maxOf(1, (wait.indoorWalk / 60.0).roundToInt()))
        wait.cover == Cover.ROOF -> tr("Roof at the stop")
        wait.cover == Cover.UNDER -> tr("Stop underground")
        wait.cover == Cover.INDOOR -> tr("Stop indoors")
        else -> tr("No roof known at the stop")
    }

@Composable
internal fun WaitShelterLine(wait: StopWait?) {
    if (wait == null || wait.seconds < 120) return
    val kj = kjColors()
    val sheltered = wait.indoorWalk != null || wait.cover != Cover.OPEN
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(
            imageVector = if (sheltered) KIcons.Shelter else KIcons.Temp,
            contentDescription = null,
            modifier = Modifier.size(14.dp),
            tint = kj.ink2,
        )
        Text(waitMessage(wait), color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
    }
}

/** Of a change whose way is not known: only what the engine says. */
@Composable
private fun UnknownWayChip(change: Transfer) {
    when (val level = change.level()) {
        SpareLevel.MISSED -> KjSpareChip(tr("Missed connection"), level)
        SpareLevel.TIGHT -> KjSpareChip(tr("Tight connection"), level)
        SpareLevel.OK -> {}
    }
}

internal data class TransferSpareUi(
    val level: SpareLevel,
    val primary: String,
    val secondary: String,
    val easy: Boolean,
)

@Composable
internal fun rememberTransferSpare(change: Transfer, transferMarginS: Int): TransferSpareUi {
    val slack = change.spare
    val estimate =
        change.walks.any {
            it.walk.approximate && (it.walk.kind != WalkKind.WALK_KIND_TRANSFER || it.walk.directionsUnavailable)
        }
    val short = transferMarginS > 0 && slack in 0 until transferMarginS
    val level = change.level(transferMarginS)
    val primary =
        when {
            // (it still fits the engine's own walk: only ours takes some seconds longer)
            slack < 0 && !change.missed -> tr("Tight connection")
            slack < 0 && estimate ->
                phrase("Change may be missed — about {1} min short", maxOf(1, (-slack / 60.0).roundToInt()))
            slack < 0 -> phrase("Missed change — {1} too late", exactDuration(-slack))
            estimate && slack < 60 -> tr("Less than a minute to spare")
            estimate -> phrase("About {1} to spare", duration(slack / 60 * 60))
            else -> phrase("{1} to spare", exactDuration(slack))
        }
    val secondary =
        when {
            slack < 0 -> ""
            short -> " " + phrase("— less than your {1} min extra change time", (transferMarginS + 59) / 60)
            estimate -> " " + tr("— the walk is estimated")
            else -> ""
        }
    val easy = level == SpareLevel.OK && !short && !estimate
    return TransferSpareUi(level, primary, secondary, easy)
}

@Composable
internal fun rememberTransfer3DAction(change: Transfer, actions: JourneyActions): (() -> Unit)? {
    val before = change.before.to.quay
    val after = change.after.from.quay
    val boardingCoaches = LocalBoardingStrips.current?.coaches
    val open = actions.onStationWalk
    if (change.missingPath || open == null) return null
    val context = LocalContext.current.applicationContext
    var supported by remember(before, after) { mutableStateOf(false) }
    var layout by remember(change) { mutableStateOf<LayoutWalk?>(null) }
    LaunchedEffect(context, change) {
        supported = station3D { canViewTransfer(context, before, after) } == true
        if (!supported)
            layout = station3D { layoutWalk(context, change.before, change.after, change.walks.map { it.walk }) }
    }
    if (!supported) return layoutAction(layout, change.after, actions)
    return {
        val rides = listOfNotNull(change.after.inStation(false), change.before.inStation(true))
        open(before, after, boardingCoaches?.get(change.after.index), rides)
    }
}

/** The 3D view is optional: without its files the walk is shown as it is. */
private suspend fun <T> station3D(find: suspend () -> T): T? =
    try {
        find()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

/** The journey's walk in the layout of a station, with the coaches of the train that leaves there. */
@Composable
private fun layoutAction(layout: LayoutWalk?, next: Part.Ride?, actions: JourneyActions): (() -> Unit)? {
    val boardingCoaches = LocalBoardingStrips.current?.coaches
    val open = actions.onLayoutWalk
    if (layout == null || open == null) return null
    return { open(layout, next?.takeIf { layout.walk.boarding }?.let { boardingCoaches?.get(it.index) }) }
}

@Composable
private fun rememberWalk3DAction(
    walk: Walk,
    previous: Part.Ride?,
    next: Part.Ride?,
    actions: JourneyActions,
): (() -> Unit)? {
    val onRoute = actions.onStationRoute ?: return null
    val context = LocalContext.current.applicationContext
    val prefs = actions.stationWalkPrefs
    var section by remember(walk, prefs) { mutableStateOf<StationSection?>(null) }
    var layout by remember(walk, previous, next) { mutableStateOf<LayoutWalk?>(null) }
    LaunchedEffect(context, walk, prefs, previous, next) {
        section = station3D { stationSection(context, walk, prefs) }
        if (section == null) layout = station3D { layoutWalk(context, previous, next, listOf(walk)) }
    }
    val route = section ?: return layoutAction(layout, next, actions)
    return {
        val ride = if (walk.kind == WalkKind.WALK_KIND_EGRESS) previous?.inStation(true) else next?.inStation(false)
        onRoute(route.id, route.from, route.to, listOfNotNull(ride))
    }
}

@Composable
internal fun StationTransfer3DButton(change: Transfer, actions: JourneyActions) {
    val onView3D = rememberTransfer3DAction(change, actions) ?: return
    KjView3DButton(
        label = tr("3D view"),
        onClick = onView3D,
        compact = true,
    )
}

/**
 * Places the compact 3D view chip with zero overlapping touch targets:
 * 1. Side-by-side beside title + meta when both fit cleanly (saves a full row on 411dp).
 * 2. Full-width title above, meta + 3D chip inline on row 2 when title is wide (360dp, 1.3x, DE/FR/IT).
 * 3. Stacked below when even meta + 3D chip cannot share a line without squeezing.
 */
@Composable
internal fun WalkSummaryWith3D(
    hasPlatformPair: Boolean,
    hasMeta: Boolean,
    titleContent: @Composable () -> Unit,
    metaContent: @Composable () -> Unit,
    chipContent: @Composable () -> Unit,
) {
    Layout(
        content = {
            Box { titleContent() }
            Box { metaContent() }
            Box { chipContent() }
        },
        modifier = Modifier.fillMaxWidth(),
    ) { measurables, constraints ->
        val bounded = constraints.hasBoundedWidth
        val gapPx = 8.dp.roundToPx()
        val rowGapPx = 2.dp.roundToPx()
        val titleMeasurable = measurables[0]
        val metaMeasurable = measurables[1]
        val chipMeasurable = measurables[2]

        val chip = chipMeasurable.measure(constraints.copy(minWidth = 0, minHeight = 0))
        val sideRemainingW = if (bounded) constraints.maxWidth - chip.width - gapPx else 0
        val titleIntrinsic =
            if (!hasPlatformPair && sideRemainingW > 0) {
                titleMeasurable.maxIntrinsicWidth(Constraints.Infinity)
            } else {
                Int.MAX_VALUE
            }
        val metaIntrinsic =
            if (hasMeta && sideRemainingW > 0) {
                metaMeasurable.maxIntrinsicWidth(Constraints.Infinity)
            } else {
                0
            }
        val fitsAlongsideTitle =
            bounded && !hasPlatformPair && sideRemainingW > 0 && maxOf(titleIntrinsic, metaIntrinsic) <= sideRemainingW
        val fitsAlongsideMeta =
            bounded && !fitsAlongsideTitle && hasMeta && sideRemainingW > 0 && metaIntrinsic <= sideRemainingW

        if (fitsAlongsideTitle) {
            val maxW = constraints.maxWidth
            val title = titleMeasurable.measure(Constraints(minWidth = sideRemainingW, maxWidth = sideRemainingW))
            val meta =
                if (hasMeta) metaMeasurable.measure(Constraints(minWidth = sideRemainingW, maxWidth = sideRemainingW))
                else null
            val leftH = title.height + if (meta != null) meta.height + rowGapPx else 0
            val totalH = maxOf(leftH, chip.height)
            val leftTop = (totalH - leftH) / 2
            layout(maxW, totalH) {
                title.placeRelative(0, leftTop)
                meta?.placeRelative(0, leftTop + title.height + rowGapPx)
                chip.placeRelative((maxW - chip.width).coerceAtLeast(0), (totalH - chip.height) / 2)
            }
        } else if (fitsAlongsideMeta) {
            val maxW = constraints.maxWidth
            val title = titleMeasurable.measure(Constraints(minWidth = 0, maxWidth = maxW))
            val meta = metaMeasurable.measure(Constraints(minWidth = sideRemainingW, maxWidth = sideRemainingW))
            val row2H = maxOf(meta.height, chip.height)
            val row2Top = title.height + rowGapPx
            layout(maxW, row2Top + row2H) {
                title.placeRelative(0, 0)
                meta.placeRelative(0, row2Top + (row2H - meta.height) / 2)
                chip.placeRelative((maxW - chip.width).coerceAtLeast(0), row2Top + (row2H - chip.height) / 2)
            }
        } else {
            val textMaxW = if (bounded) constraints.maxWidth else Constraints.Infinity
            val title = titleMeasurable.measure(Constraints(minWidth = 0, maxWidth = textMaxW))
            val meta = if (hasMeta) metaMeasurable.measure(Constraints(minWidth = 0, maxWidth = textMaxW)) else null
            var y = title.height
            val metaY =
                if (meta != null) {
                    y += rowGapPx
                    y.also { y += meta.height }
                } else 0
            val chipY = y + rowGapPx
            val layoutW = if (bounded) constraints.maxWidth else maxOf(title.width, meta?.width ?: 0, chip.width)
            layout(layoutW, chipY + chip.height) {
                title.placeRelative(0, 0)
                meta?.placeRelative(0, metaY)
                chip.placeRelative(0, chipY)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun WalkBlock(
    part: Part.Foot,
    actions: JourneyActions,
    start: String,
    end: String,
    previous: Part.Ride?,
    next: Part.Ride?,
    long: Boolean,
    stepFree: Boolean,
    transfer: Boolean,
    warnings: List<JourneyAlert>,
    activeStep: Int,
    wait: StopWait?,
    change: Transfer? = null,
    transferMarginS: Int = 0,
    focused: Boolean = false,
    maxWalkMin: Int? = null,
) {
    val kj = kjColors()
    val walk = part.walk
    val direct = walk.kind == WalkKind.WALK_KIND_DIRECT

    val target =
        end.ifBlank {
                val nextQuay = change?.after?.from?.quay ?: next?.from?.quay
                val platform = nextQuay?.let { platformName(it) }.orEmpty()
                if (platform.isNotBlank()) platform
                else nextQuay?.stationName?.takeIf { it.isNotBlank() } ?: walk.to.name
            }
            .ifBlank { tr("Destination") }

    val isTransfer = change != null || transfer
    val title = if (isTransfer) tr("Change to") + " " + target else phrase("Walk to {1}", target)

    if (walk.directionsUnavailable) {
        // Where to, and how much time there is by the way it was, if the engine says too that it is enough; not how to
        // go there.
        TlWalkRow(timeLabel = duration(walk.durationS), showIcon = true) {
            Text(text = title, color = kj.ink, fontSize = 16.sp, lineHeight = 20.sp, fontWeight = FontWeight.Bold)
            if (change != null && change.level(transferMarginS) == SpareLevel.OK && change.spare >= 120) {
                val spare = rememberTransferSpare(change, transferMarginS)
                KjSpareChip(spare.primary, spare.level, secondary = spare.secondary)
            } else if (change != null) UnknownWayChip(change)
            if (warnings.none { it.text == PLATFORM_CHANGED }) Notice(tr("Walking directions unavailable"))
            for (alert in warnings) {
                Notice(instructionText(alert.text), severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE)
            }
        }
        return
    }

    val spareUi = if (change != null && !change.missingPath) rememberTransferSpare(change, transferMarginS) else null
    // (one of several walks of a change: where it ends is not known)
    val level =
        if (transfer && change == null) null
        else levelWords((change?.before ?: previous)?.to?.quay, (change?.after ?: next)?.from?.quay)
    val (featuresText, stepFreeTag) = walkMetaSummary(walk, stepFree, warnings.any { it.stationWarning }, level)
    val metaLine =
        listOfNotNull(
                featuresText.takeIf { it.isNotBlank() },
                spareUi?.takeIf { it.easy }?.primary,
            )
            .joinToString(" · ")

    val walkAction =
        actions.onLeg?.let { onLeg ->
            Modifier.clickable(role = Role.Button, onClickLabel = tr("Show on map")) { onLeg(part.index) }
        } ?: Modifier
    val activeHighlight = focused || activeStep >= 0
    val onView3D =
        if (change != null) {
            rememberTransfer3DAction(change, actions)
        } else if (!transfer && !direct) {
            rememberWalk3DAction(walk, previous, next, actions)
        } else {
            null
        }
    val hasMeta = metaLine.isNotBlank() || stepFreeTag
    val hasPlatformPair =
        change?.let {
            val fromQ = it.before.to.quay
            val toQ = it.after.from.quay
            fromQ.stationId.isNotEmpty() &&
                fromQ.stationId == toQ.stationId &&
                StationIdentity.changed(fromQ.label, toQ.label)
        } == true

    TlWalkRow(timeLabel = duration(walk.durationS), showIcon = true) {
        // Optional start/end lines when WalkBlock is invoked standalone
        if (start.isNotBlank()) {
            Text(
                text = swissTime(walk.dep) + "  " + start,
                color = kj.ink,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
            )
        }

        // .walk-sum (with inline compact 3D view chip when available and width permits)
        if (onView3D != null) {
            WalkSummaryWith3D(
                hasPlatformPair = hasPlatformPair,
                hasMeta = hasMeta,
                titleContent = {
                    Column(
                        modifier = Modifier.clip(RoundedCornerShape(6.dp)).then(walkAction),
                    ) {
                        Text(
                            text = title,
                            color = kj.ink,
                            fontSize = 16.sp,
                            lineHeight = 20.sp,
                            fontWeight = FontWeight.Bold,
                            textDecoration = if (activeHighlight) TextDecoration.Underline else TextDecoration.None,
                        )
                        if (hasPlatformPair && change != null) {
                            FlowRow(
                                modifier = Modifier.padding(top = 4.dp),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                PlatformBadge(change.before.to, long = false, fontSize = 13.sp)
                                Icon(
                                    KIcons.Go,
                                    contentDescription = null,
                                    modifier = Modifier.size(13.dp),
                                    tint = kj.ink2,
                                )
                                PlatformBadge(change.after.from, long = false, bold = true, fontSize = 13.sp)
                            }
                        }
                    }
                },
                metaContent = {
                    if (hasMeta) {
                        val metaMod = Modifier.clip(RoundedCornerShape(6.dp)).then(walkAction)
                        if (stepFreeTag) {
                            FlowRow(
                                modifier = metaMod,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (metaLine.isNotBlank()) {
                                    Text(metaLine, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                                }
                                KjTag(tr("Step-free"), KjTagStyle.OK)
                            }
                        } else {
                            Text(
                                text = metaLine,
                                modifier = metaMod,
                                color = kj.ink2,
                                fontSize = 14.sp,
                                lineHeight = 18.sp,
                            )
                        }
                    }
                },
                chipContent = {
                    KjView3DButton(
                        label = tr("3D view"),
                        onClick = onView3D,
                        compact = true,
                    )
                },
            )
        } else {
            Column(
                modifier =
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).then(walkAction).heightIn(min = 44.dp),
                verticalArrangement = Arrangement.Center,
            ) {
                Text(
                    text = title,
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    textDecoration = if (activeHighlight) TextDecoration.Underline else TextDecoration.None,
                )
                if (hasPlatformPair && change != null) {
                    FlowRow(
                        modifier = Modifier.padding(top = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        PlatformBadge(change.before.to, long = false, fontSize = 13.sp)
                        Icon(KIcons.Go, contentDescription = null, modifier = Modifier.size(13.dp), tint = kj.ink2)
                        PlatformBadge(change.after.from, long = false, bold = true, fontSize = 13.sp)
                    }
                }
                if (hasMeta) {
                    FlowRow(
                        modifier = Modifier.padding(top = 2.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (metaLine.isNotBlank()) {
                            Text(metaLine, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                        }
                        if (stepFreeTag) {
                            KjTag(tr("Step-free"), KjTagStyle.OK)
                        }
                    }
                }
            }
        }

        // Non-easy transfer spare chip (.spare tight/missed)
        if (spareUi != null && !spareUi.easy) {
            KjSpareChip(spareUi.primary, spareUi.level, secondary = spareUi.secondary)
        }
        if (change != null && change.officialSeconds != null && change.gap < change.officialSeconds) {
            val officialMsg =
                phrase("Shorter than the official {1} min change time here", (change.officialSeconds + 59) / 60)
            if (spareUi != null && !spareUi.easy) {
                Text(officialMsg, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
            } else {
                Notice(officialMsg)
            }
        }

        if (long) {
            val limit = maxWalkMin?.takeIf { it > 0 }?.let { " — $it min" }.orEmpty()
            KjSpareChip(tr("Longer than your maximum walk") + limit, SpareLevel.TIGHT)
        }
        if (walk.estimatedDuration && spareUi == null) {
            Notice(tr("Walk estimated"))
        }
        if (walk.closedM > 0) {
            Notice(tr("Closed") + " · " + distance(walk.closedM), severe = true)
        }
        val doorIssue = walk.doorAccessIssue
        if (stepFree && doorIssue != null) {
            Notice(tr(doorIssue.message), severe = doorIssue.severe)
        }
        if (stepFree && (walk.hasStairs || walk.hasEscalators)) {
            Notice(tr("This walk includes stairs or escalators"), severe = true)
        } else if (stepFree && walk.uncertain && doorIssue == null) {
            Notice(
                tr(
                    if (walk.noStepFreeDoor) "No step-free entrance is mapped for this building"
                    else "Step-free access not checked: part of this walk is not mapped",
                ),
            )
        } else if (stepFree && !walk.stepFree && doorIssue == null && warnings.none { it.stationWarning }) {
            Notice(tr("Step-free access could not be confirmed"))
        } else if (!stepFree && LocalFewerStairs.current && walk.uncertain) {
            Notice(tr("Stairs not checked: part of this walk is not mapped"))
        }
        for (alert in warnings) {
            if (alert.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE) {
                Notice(instructionText(alert.text), severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE)
            } else {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(KIcons.Info, contentDescription = null, modifier = Modifier.size(14.dp), tint = kj.ink2)
                    Text(instructionText(alert.text), color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                }
            }
        }
        if (walk.hasFlatter() && walk.flatter.lessClimbM > 0) {
            Text(
                text =
                    tr("There is time for a flatter way:") +
                        " −" +
                        walk.flatter.lessClimbM +
                        " m · +" +
                        duration(walk.flatter.extraS),
                color = kj.ink2,
                fontSize = 14.sp,
                lineHeight = 18.sp,
            )
        }
        if (!isTransfer && next != null && !next.cancelled) {
            val early = (next.from.departure ?: walk.arr) - walk.arr
            if (early >= 60) {
                Text(
                    text =
                        phrase(
                            "Leave by {1} {2}",
                            swissTime(walk.dep),
                            phrase("to be there {1} early", duration(early / 60 * 60)),
                        ),
                    color = kj.ink2,
                    fontSize = 14.sp,
                    lineHeight = 18.sp,
                )
            }
        }
        WaitShelterLine(wait)

        WalkDirectionsExpander(part, actions, activeStep, defaultExpanded = direct)

        if (walk.hasDoor() && walk.door.addr.isNotBlank() && walk.door.addr != end) {
            Text(walk.door.addr, color = kj.ink2, fontSize = 13.sp, lineHeight = 17.sp)
        }
    }
}

/** Matches `.kj .tl-row.tl-walk.same` (same-platform transfer) and zero-walk / multi-walk transfers. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TransferBlock(change: Transfer, actions: JourneyActions, wait: StopWait?, transferMarginS: Int) {
    val kj = kjColors()
    val before = change.before.to.quay
    val after = change.after.from.quay
    val sameStation = before.stationId.isNotEmpty() && before.stationId == after.stationId
    val samePlatform = sameStation && StationIdentity.same(before.label, after.label)
    val fromSectors = StationIdentity.sectors(before.label, before.sectors)
    val toSectors = StationIdentity.sectors(after.label, after.sectors)
    val sectorChange = samePlatform && fromSectors.isNotBlank() && toSectors.isNotBlank() && fromSectors != toSectors
    val samePoint =
        !change.missingPath && samePlatform && before.id.isNotEmpty() && before.id == after.id && !sectorChange
    val spareUi = if (!change.missingPath) rememberTransferSpare(change, transferMarginS) else null

    if (samePoint) {
        TlWalkRow(timeLabel = if (change.gap > 0) exactDuration(change.gap) else "", showIcon = false) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(KIcons.Stay, contentDescription = null, modifier = Modifier.size(15.dp), tint = kj.ink2)
                Text(
                    text = tr("Change at the same platform"),
                    color = kj.ink,
                    fontSize = 14.5.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
            if (spareUi != null) {
                KjSpareChip(spareUi.primary, spareUi.level, secondary = spareUi.secondary)
            }
            if (change.officialSeconds != null && change.gap < change.officialSeconds) {
                val msg =
                    phrase("Shorter than the official {1} min change time here", (change.officialSeconds + 59) / 60)
                if (spareUi != null && !spareUi.easy) Text(msg, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                else Notice(msg)
            }
            WaitShelterLine(wait)
            ChangeStops(change, actions)
        }
        return
    }

    val title =
        when {
            sectorChange -> platformName(before) + " · " + tr("Sectors") + " " + fromSectors + " → " + toSectors
            sameStation && before.label.isNotEmpty() && after.label.isNotEmpty() ->
                tr("Change to") + " " + platformName(after)
            else -> {
                val target =
                    listOf(after.stationName, platformName(after, compact = true))
                        .filter { it.isNotBlank() }
                        .joinToString(" · ")
                if (target.isBlank()) {
                    when (currentTranslationSnapshot().language.lowercase().substringBefore('-').substringBefore('_')) {
                        "de" -> "Umsteigen"
                        "fr" -> "Correspondance"
                        "it" -> "Cambio"
                        else -> "Change"
                    }
                } else {
                    tr("Change to") + " " + target
                }
            }
        }
    val showPlatformPair = sameStation && StationIdentity.changed(before.label, after.label)
    val subMeta =
        listOfNotNull(
                if (!showPlatformPair && sameStation && before.label.isNotEmpty() && after.label.isNotEmpty()) {
                    platformName(before) + " → " + platformName(after)
                } else null,
                spareUi?.takeIf { it.easy }?.primary,
            )
            .joinToString(" · ")

    val transfer3D = rememberTransfer3DAction(change, actions)
    val inline3D = transfer3D != null && subMeta.isNotBlank() && (spareUi == null || spareUi.easy)

    TlWalkRow(
        timeLabel = if (change.gap > 0) exactDuration(change.gap) else "",
        showIcon = true,
    ) {
        Text(
            text = title,
            color = kj.ink,
            fontSize = 16.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Bold,
        )
        if (showPlatformPair) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                PlatformBadge(change.before.to, long = false, fontSize = 13.sp)
                Icon(KIcons.Go, contentDescription = null, modifier = Modifier.size(13.dp), tint = kj.ink2)
                PlatformBadge(change.after.from, long = false, bold = true, fontSize = 13.sp)
            }
        }
        if (inline3D && transfer3D != null) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                Text(subMeta, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                KjView3DButton(label = tr("3D view"), onClick = transfer3D, compact = true)
            }
        } else if (subMeta.isNotBlank()) {
            Text(subMeta, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
        }
        if (change.missingPath) UnknownWayChip(change)
        if (spareUi != null && !spareUi.easy) {
            KjSpareChip(spareUi.primary, spareUi.level, secondary = spareUi.secondary)
        }
        if (change.officialSeconds != null && change.gap < change.officialSeconds) {
            val msg = phrase("Shorter than the official {1} min change time here", (change.officialSeconds + 59) / 60)
            if (spareUi != null && !spareUi.easy) Text(msg, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
            else Notice(msg)
        }
        if (!change.missingPath) WaitShelterLine(wait)
        if (!inline3D && transfer3D != null) {
            KjView3DButton(label = tr("3D view"), onClick = transfer3D, compact = true)
        }
        ChangeStops(change, actions)
    }
}
