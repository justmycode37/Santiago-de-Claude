package app.omniroute.santiago.journeys

import app.omniroute.santiago.i18n.instructionText

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.transfers.canViewTransfer
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.StationSection
import app.omniroute.santiago.transfers.stationSection
import app.omniroute.santiago.transfers.stationWarning
import app.omniroute.santiago.ui.tr
import kante.v1.AlertSeverity
import kante.v1.JourneyAlert
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlinx.coroutines.CancellationException
import kotlin.math.roundToInt

internal fun formatLevel(level: Float): String =
    if (level % 1f == 0f) level.toInt().toString() else level.toString()

internal val Walk.uncertain: Boolean get() = approximate || hasApproxStart() || hasApproxEnd() ||
    unmappedLevelChanges > 0 || noStepFreeDoor || distanceM > 0 && geometry.isEmpty() && stepsCount == 0
internal val Walk.hasStairs: Boolean get() = stairsUp > 0 || stairsDown > 0 || stepsList.any {
    it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_UP || it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN
}
internal val Walk.hasEscalators: Boolean get() = escalators > 0 || stepsList.any {
    it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP || it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN
}
internal val Walk.confirmedStepFree: Boolean get() =
    stepFree && !uncertain && !hasStairs && !hasEscalators && closedM == 0 && doorAccessIssue == null

@Composable
private fun walkFeatures(walk: Walk, stepFree: Boolean, stationWarning: Boolean): String {
    val items = mutableListOf<String>()
    if (walk.distanceM > 0) items.add(distance(walk.distanceM))
    if (walk.climbM > 0) items.add("↑ " + walk.climbM + " m")
    if (walk.descentM > 0) items.add("↓ " + walk.descentM + " m")
    if (walk.stairsUp > 0) items.add(phrase(if (walk.stairsUp == 1) "{1} step up" else "{1} steps up", walk.stairsUp))
    if (walk.stairsDown > 0) items.add(phrase(if (walk.stairsDown == 1) "{1} step down" else "{1} steps down", walk.stairsDown))
    if (walk.stairsUp == 0 && walk.stairsDown == 0 && walk.hasStairs) items.add(tr("Stairs"))
    if (walk.hasEscalators) items.add(if (walk.escalators <= 1) tr("an escalator") else phrase("{1} escalators", walk.escalators))
    if (walk.lifts > 0) items.add(if (walk.lifts == 1) tr("Lift") else phrase("{1} lifts", walk.lifts))
    if (!stationWarning && walk.confirmedStepFree && (stepFree || walk.lifts > 0)) items.add(tr("Step-free"))
    return items.joinToString(" · ")
}

private fun directionIcon(step: WalkStep) = when (step.kind) {
    WalkStepKind.WALK_STEP_KIND_LIFT -> Icons.Default.Elevator
    WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP, WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN -> Icons.Default.Escalator
    WalkStepKind.WALK_STEP_KIND_STAIRS_UP, WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN -> Icons.Default.Stairs
    WalkStepKind.WALK_STEP_KIND_RAMP_UP -> Icons.Default.ArrowUpward
    WalkStepKind.WALK_STEP_KIND_RAMP_DOWN -> Icons.Default.ArrowDownward
    WalkStepKind.WALK_STEP_KIND_ARRIVE -> Icons.Default.Flag
    WalkStepKind.WALK_STEP_KIND_PLATFORM -> Icons.Default.Train
    else -> when {
        step.text.startsWith("Turn left", true) -> Icons.Default.TurnLeft
        step.text.startsWith("Turn right", true) -> Icons.Default.TurnRight
        step.text.startsWith("Bear left", true) -> Icons.Default.TurnSlightLeft
        step.text.startsWith("Bear right", true) -> Icons.Default.TurnSlightRight
        step.text.startsWith("Turn sharp left", true) -> Icons.Default.TurnSharpLeft
        step.text.startsWith("Turn sharp right", true) -> Icons.Default.TurnSharpRight
        step.text.startsWith("Turn around", true) -> Icons.Default.UTurnLeft
        step.kind == WalkStepKind.WALK_STEP_KIND_CROSS -> Icons.Default.Traffic
        else -> Icons.AutoMirrored.Filled.DirectionsWalk
    }
}

@Composable
private fun WalkingDirection(step: WalkStep, index: Int, active: Boolean, onClick: (() -> Unit)?) {
    val colors = MaterialTheme.colorScheme
    val enabled = if (onClick == null) Modifier else Modifier
        .clickable(role = Role.Button, onClickLabel = tr("Show on map"), onClick = onClick)
        .semantics { selected = active }
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
        .then(if (active) Modifier.background(colors.primaryContainer) else Modifier)
        .then(enabled).heightIn(min = 48.dp).padding(horizontal = 6.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text((index + 1).toString(), style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        Icon(directionIcon(step), null, Modifier.size(18.dp), tint = colors.primary)
        Text(stepLabel(step), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        if (step.hasLevel() && step.hasToLevel() && step.level != step.toLevel) {
            Row(Modifier.background(colors.secondaryContainer, RoundedCornerShape(6.dp))
                .padding(horizontal = 5.dp, vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(formatLevel(step.level), style = MaterialTheme.typography.labelSmall, color = colors.onSecondaryContainer)
                Icon(Icons.AutoMirrored.Filled.ArrowForward, null, Modifier.size(14.dp), tint = colors.onSecondaryContainer)
                Text(formatLevel(step.toLevel), style = MaterialTheme.typography.labelSmall, color = colors.onSecondaryContainer)
            }
        }
    }
}

@Composable
internal fun WalkBlock(
    part: Part.Foot, actions: JourneyActions, start: String, end: String, next: Part.Ride?,
    long: Boolean, stepFree: Boolean, transfer: Boolean,
    warnings: List<JourneyAlert>, activeStep: Int, wait: StopWait?,
) {
    val walk = part.walk
    val direct = walk.kind == WalkKind.WALK_KIND_DIRECT
    val colors = MaterialTheme.colorScheme
    val muted = colors.onSurfaceVariant
    if (walk.directionsUnavailable) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp)) {
            Notice(tr("Walking directions unavailable"))
            for (alert in warnings) Notice(instructionText(alert.text), severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE)
        }
        return
    }
    val target = end.ifBlank {
        val name = next?.from?.quay?.stationName ?: walk.to.name
        val platform = next?.from?.let { platformName(it.quay) }.orEmpty()
        listOf(name, platform).filter { it.isNotBlank() }.joinToString(" · ")
    }.ifBlank { tr("Destination") }
    val title = if (transfer) tr("On foot") else tr("Walk to") + " " + target
    val walkAction = actions.onLeg?.let { onLeg ->
        Modifier.clickable(role = Role.Button, onClickLabel = tr("Show on map")) { onLeg(part.index) }
    } ?: Modifier
    val features = walkFeatures(walk, stepFree, warnings.any { it.stationWarning })
    var expanded by rememberSaveable(part.index, walk.geometry) { mutableStateOf(direct) }
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = if (transfer) 0.dp else 5.dp)
        .background(colors.surfaceContainerLow, RoundedCornerShape(12.dp)).padding(horizontal = 10.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (start.isNotBlank()) {
            Text(swissTime(walk.dep) + "  " + start, style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold)
        }
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).then(walkAction).heightIn(min = 48.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.AutoMirrored.Filled.DirectionsWalk, null, Modifier.size(20.dp), tint = colors.primary)
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                if (features.isNotBlank()) Text(features, style = MaterialTheme.typography.bodySmall, color = muted)
            }
            Text(duration(walk.durationS), style = MaterialTheme.typography.labelLarge)
            if (actions.onLeg != null) Icon(Icons.Default.Map, null, Modifier.size(17.dp), tint = colors.primary)
        }
        if (long) Notice(tr("Longer than your maximum walk"))
        if (walk.approximate) Notice(tr("— the walk is estimated").removePrefix("— "))
        if (walk.closedM > 0) Notice(tr("Closed") + " · " + distance(walk.closedM), severe = true)
        val doorIssue = walk.doorAccessIssue
        if (stepFree && doorIssue != null) Notice(tr(doorIssue.message), severe = doorIssue.severe)
        if (stepFree && (walk.hasStairs || walk.hasEscalators)) {
            Notice(tr("This walk includes stairs or escalators"), severe = true)
        } else if (stepFree && walk.uncertain && doorIssue == null) {
            Notice(tr(if (walk.noStepFreeDoor) "No step-free entrance is mapped for this building"
                else "Step-free access not checked: part of this walk is not mapped"))
        } else if (stepFree && !walk.stepFree && doorIssue == null && warnings.none { it.stationWarning }) {
            Notice(tr("Step-free access could not be confirmed"))
        }
        for (alert in warnings) {
            if (alert.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE) {
                Notice(instructionText(alert.text), severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE)
            } else Text(instructionText(alert.text), style = MaterialTheme.typography.bodySmall, color = muted)
        }
        if (walk.hasFlatter() && walk.flatter.lessClimbM > 0) Text(
            tr("There is time for a flatter way:") + " −" + walk.flatter.lessClimbM + " m · +" + duration(walk.flatter.extraS),
            style = MaterialTheme.typography.bodySmall, color = muted)
        if (!transfer && next != null) {
            val early = (next.from.departure ?: walk.arr) - walk.arr
            if (early >= 60) Text(phrase("Leave by {1} {2}", swissTime(walk.dep),
                phrase("to be there {1} early", duration(early / 60 * 60))),
                style = MaterialTheme.typography.bodySmall, color = muted)
        }
        if (!transfer && !direct && actions.onStationRoute != null) {
            val context = LocalContext.current.applicationContext
            var section by remember(walk) { mutableStateOf<StationSection?>(null) }
            LaunchedEffect(context, walk) {
                section = try {
                    stationSection(context, walk)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    null
                }
            }
            section?.let { route ->
                AssistChip(
                    onClick = { actions.onStationRoute.invoke(route.id, route.from, route.to) },
                    label = { Text(tr("3D view")) },
                    leadingIcon = { Icon(Icons.Default.ViewInAr, null, Modifier.size(17.dp)) },
                )
            }
        }
        if (walk.stepsCount > 0) {
            Disclosure(expanded, { expanded = !expanded }, Modifier.fillMaxWidth()) {
                Text(if (expanded) tr("Hide directions") else phrase("Walking directions ({1})", walk.stepsCount),
                    style = MaterialTheme.typography.labelLarge, color = colors.primary)
            }
            if (expanded) walk.stepsList.forEachIndexed { index, step ->
                val action = actions.onStep?.let { focus -> { focus(part.index, index) } }
                WalkingDirection(step, index, activeStep == index, action)
            }
        }
        if (wait != null && wait.seconds >= 120) Text(waitMessage(wait),
            style = MaterialTheme.typography.bodySmall, color = muted)
        if (walk.hasDoor() && walk.door.addr.isNotBlank() && walk.door.addr != end) {
            Text(walk.door.addr, style = MaterialTheme.typography.bodySmall, color = muted)
        }
        if (end.isNotBlank()) Text(swissTime(walk.arr) + "  " + end,
            style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun waitMessage(wait: StopWait): String = when {
    wait.indoorWalk != null -> phrase("Wait indoors, {1} min away", maxOf(1, (wait.indoorWalk / 60.0).roundToInt()))
    wait.cover == Cover.ROOF -> tr("Roof at the stop")
    wait.cover == Cover.UNDER -> tr("Stop underground")
    wait.cover == Cover.INDOOR -> tr("Stop indoors")
    else -> tr("No roof known at the stop")
}

@Composable
internal fun TransferBlock(change: Transfer, actions: JourneyActions, wait: StopWait?, transferMarginS: Int) {
    val before = change.before.to.quay
    val after = change.after.from.quay
    val sameStation = before.stationId.isNotEmpty() && before.stationId == after.stationId
    val samePlatform = sameStation && before.label.isNotBlank() && before.label == after.label
    val sectorChange = samePlatform && before.sectors.isNotBlank() && after.sectors.isNotBlank() &&
        before.sectors != after.sectors
    val samePoint = !change.missingPath && samePlatform && before.id.isNotEmpty() && before.id == after.id && !sectorChange
    val title = when {
        sectorChange -> platformName(before) + " · " + tr("Sectors") + " " + before.sectors + " → " + after.sectors
        samePoint -> tr("Change at the same platform")
        sameStation && before.label.isNotEmpty() && after.label.isNotEmpty() ->
            platformName(before) + " → " + platformName(after)
        else -> {
            val target = listOf(after.stationName, platformName(after, compact = true))
                .filter { it.isNotBlank() }.joinToString(" · ")
            tr("Change") + if (target.isBlank()) "" else " → " + target
        }
    }
    val slack = change.spare
    val estimate = change.walks.any { it.walk.approximate }
    val colors = MaterialTheme.colorScheme
    val spare = when {
        slack < 0 && estimate -> phrase("Change may be missed — about {1} min short", maxOf(1, (-slack / 60.0).roundToInt()))
        slack < 0 -> phrase("Missed change — {1} too late", exactDuration(-slack))
        estimate && slack < 60 -> tr("Less than a minute to spare")
        estimate -> phrase("About {1} to spare", duration(slack / 60 * 60))
        else -> phrase("{1} to spare", exactDuration(slack))
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Icon(Icons.Default.SwapHoriz, null, Modifier.size(18.dp), tint = colors.primary)
            Text(title, Modifier.weight(1f), fontWeight = FontWeight.Bold, style = MaterialTheme.typography.bodyMedium)
            if (change.gap >= 0) Text(exactDuration(change.gap), style = MaterialTheme.typography.labelLarge)
        }
        if (change.gap < 0 && change.missingPath) Notice(tr("Missed"), severe = true)
        if (!change.missingPath) {
            if (slack < 0) Notice(spare, severe = true)
            else if (slack < maxOf(120, transferMarginS)) {
                val short = if (slack < transferMarginS)
                    " " + phrase("— less than your {1} min extra change time", (transferMarginS + 59) / 60) else ""
                Notice(tr("Tight") + " · " + spare + short)
            } else Text(spare, style = MaterialTheme.typography.bodySmall, color = liveColor)
        }
        if (change.officialSeconds != null && change.gap < change.officialSeconds) {
            Notice(phrase("Shorter than the official {1} min change time here", (change.officialSeconds + 59) / 60))
        }
        if (!change.missingPath && wait != null && wait.seconds >= 120) Text(waitMessage(wait),
            style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
        val walkBoarding = actions.onStationWalkBoarding
        val boardingCoaches = LocalBoardingStrips.current?.coaches
        if (!change.missingPath && !samePoint && (actions.onStationWalk != null || walkBoarding != null)) {
            val context = LocalContext.current.applicationContext
            var supported by remember(before, after) { mutableStateOf(false) }
            LaunchedEffect(context, before, after) {
                supported = try {
                    canViewTransfer(context, before, after)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    false
                }
            }
            if (supported) AssistChip(onClick = {
                    if (walkBoarding != null) walkBoarding(before, after, boardingCoaches?.get(change.after.index))
                    else actions.onStationWalk?.invoke(before, after)
                },
                label = { Text(tr("3D view")) },
                leadingIcon = { Icon(Icons.Default.ViewInAr, null, Modifier.size(17.dp)) })
        }
        ChangeStops(change, actions)
    }
}
