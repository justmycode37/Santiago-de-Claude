package app.omniroute.santiago.journeys

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.tr
import kante.v1.*
import kotlin.math.roundToInt

private enum class Node { START, END, STOP, LINE }

/** A single continuous rail runs behind the rows, including expanded stops and larger text.
 * Give the clock its own column so all transfers align, even when a delay wraps to a second line. */
@Composable
private fun RailRow(
    stroke: Color,
    node: Node = Node.LINE,
    call: StopCall? = null,
    boarding: Boolean = false,
    onboard: Boolean = false,
    click: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val ground = MaterialTheme.colorScheme.surface
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val width = with(LocalDensity.current) { 48.sp.toDp().coerceAtMost(90.dp) }
    val gutter = 26.dp
    val decorated = if (click != null) Modifier.clickable(role = Role.Button, onClick = click) else Modifier
    Row(Modifier.fillMaxWidth().then(decorated)
        .padding(start = 12.dp, end = 14.dp)
        .drawBehind {
            val x0 = width.toPx() + gutter.toPx() / 2
            val x = if (layoutDirection == LayoutDirection.Rtl) size.width - x0 else x0
            val y = size.height / 2
            val y0 = if (node == Node.START) y else 0f
            val y1 = if (node == Node.END) y else size.height
            drawLine(stroke, Offset(x, y0), Offset(x, y1), 3.5.dp.toPx())
            if (node != Node.LINE) {
                val radius = if (node == Node.STOP) 3.dp.toPx() else 5.dp.toPx()
                drawCircle(ground, radius, Offset(x, y))
                drawCircle(stroke, radius, Offset(x, y), style = Stroke(2.5.dp.toPx()))
            }
        }, verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.width(width), horizontalAlignment = Alignment.End) {
            if (call != null) {
                val scheduled = when {
                    boarding && call.hasAimedDep() -> call.aimedDep
                    !boarding && call.hasAimedArr() -> call.aimedArr
                    boarding -> call.departure ?: call.arrival
                    else -> call.arrival ?: call.departure
                }
                val delay = call.delay(boarding)
                val primary = node != Node.STOP
                Text(if (onboard) tr("Now") else swissTime(scheduled),
                    style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                    fontWeight = if (primary) FontWeight.Bold else FontWeight.Normal,
                    color = if (primary) MaterialTheme.colorScheme.onSurface else muted,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (delay != null && delay != 0 && !onboard)
                    Text(if (delay > 0) "+$delay min" else "$delay min",
                        style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold,
                        color = if (delay > 0) MaterialTheme.colorScheme.error else liveColor)
            }
        }
        Spacer(Modifier.width(gutter))
        Column(Modifier.weight(1f), content = content)
    }
}

@Composable
private fun StopRow(
    call: StopCall, stroke: Color, node: Node, actions: JourneyActions, onboard: Boolean = false,
) {
    val board = node == Node.START
    val name = call.quay.stationName
    val intermediate = node == Node.STOP
    val changed = call.plannedLabel.isNotEmpty() && call.quay.label != call.plannedLabel
    val action = if (call.hasQuay()) actions.onStation?.let { open -> { open(call.quay) } } else null
    RailRow(stroke, node, call, board, onboard, action) {
        Row(Modifier.fillMaxWidth().heightIn(min = if (intermediate) 44.dp else 50.dp).padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Column(Modifier.weight(1f)) {
                if (node == Node.END || onboard) Text(tr(if (onboard) "On board" else "Get off at"),
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(name.ifBlank { tr("This stop") },
                    style = if (intermediate) MaterialTheme.typography.bodySmall else MaterialTheme.typography.titleSmall,
                    fontWeight = if (intermediate) FontWeight.Normal else FontWeight.SemiBold)
                if (call.onRequest) Text(tr("On request"), style = MaterialTheme.typography.labelSmall, color = warningColor)
                if (changed) Text(tr("Changed today:") + " " + call.plannedLabel + " → " + call.quay.label,
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error)
                if (call.skipped) Notice(tr("Cancelled"), severe = true)
            }
            if (!onboard && (!intermediate || changed)) PlatformBadge(call)
        }
    }
}

@Composable
private fun BoardingFacts(leg: RideLeg, stepFree: Boolean) {
    val quay = leg.from.quay
    val notes = listOfNotNull(
        quay.sectors.takeIf { it.isNotBlank() }?.let { tr("Sectors") + " " + it },
        if (quay.hasLevel() && quay.level != 0f) phrase("Level {1}", formatLevel(quay.level)) else null,
        quay.side.text.takeIf { it.isNotBlank() }?.let { tr(it) },
    )
    if (notes.isNotEmpty()) Text(notes.joinToString(" · "), style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant)
    val direction = remember(leg) { leg.boardingDirection() }
    if (direction != null) {
        Row(Modifier.semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            if (direction.bearing != null) {
                Icon(Icons.Default.Navigation, phrase("Leaves towards the {1}", tr(compassName(direction.bearing))),
                    Modifier.size(15.dp).rotate(direction.bearing), tint = MaterialTheme.colorScheme.primary)
            }
            Text(phrase("Then stops at {1}", direction.stop), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (quay.precision == QuayPrecision.QUAY_PRECISION_STATION && quay.label.isBlank())
        Text(tr("Platform or bay unknown. Map pin shows the stop."), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    if (stepFree) when (quay.access) {
        QuayAccess.QUAY_ACCESS_AUTONOMOUS -> Text(tr("Step-free boarding"), style = MaterialTheme.typography.labelMedium, color = liveColor)
        QuayAccess.QUAY_ACCESS_ASSISTED -> Notice(tr("Boarding with staff help"))
        QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE -> Notice(tr("Boarding help must be booked ahead"))
        QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE -> Notice(tr("Not wheelchair accessible"), severe = true)
        else -> Text(tr("Step-free boarding and paths can’t be guaranteed. Check with the operator."),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun OccupancySummary(value: Occupancy) {
    val first = when (value.first) {
        OccupancyLevel.OCCUPANCY_LEVEL_LOW -> tr("1st low")
        OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM -> tr("1st moderate")
        OccupancyLevel.OCCUPANCY_LEVEL_HIGH -> tr("1st high")
        else -> ""
    }
    val second = when (value.second) {
        OccupancyLevel.OCCUPANCY_LEVEL_LOW -> tr("2nd low")
        OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM -> tr("2nd moderate")
        OccupancyLevel.OCCUPANCY_LEVEL_HIGH -> tr("2nd high")
        else -> ""
    }
    val label = listOf(first, second).filter { it.isNotEmpty() }.joinToString("  ·  ")
    if (label.isEmpty()) return
    Row(Modifier.semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        Icon(Icons.Default.People, tr("Occupancy"), Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun RideLine(leg: RideLeg, index: Int, actions: JourneyActions) {
    val shape = RoundedCornerShape(10.dp)
    val colors = MaterialTheme.colorScheme
    val train = actions.onTrain
    val open = if (train != null) Modifier.clickable(role = Role.Button,
        onClickLabel = tr("Journey details")) { train(leg) } else Modifier
    Row(Modifier.fillMaxWidth().clip(shape).background(colors.surfaceContainerLow),
        verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).then(open).heightIn(min = 46.dp).padding(horizontal = 8.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            LineBadge(leg.line, leg.headsign, Modifier.widthIn(max = 110.dp))
            Text(leg.headsign.ifBlank { leg.to.quay.stationName }, Modifier.weight(1f),
                style = MaterialTheme.typography.labelLarge, maxLines = 3, overflow = TextOverflow.Ellipsis)
            if (train != null && actions.onLeg == null) Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight,
                null, Modifier.size(18.dp), tint = colors.onSurfaceVariant)
        }
        if (actions.onLeg != null) IconButton({ actions.onLeg.invoke(index) }) {
            Icon(Icons.Default.Map, tr("Show on map"), Modifier.size(19.dp), tint = colors.primary)
        }
    }
}

internal data class BoardingDirection(val stop: String, val bearing: Float?)

/** A stop beyond the boarding point helps distinguish opposite platforms.
 * If the next call is skipped, its old compass bearing no longer applies. */
internal fun RideLeg.boardingDirection(): BoardingDirection? {
    if (cancelled || from.skipped || onboard) return null
    val skipped = (intermediateList.firstOrNull() ?: to).skipped
    val name = towards.takeIf { !skipped && it.isNotBlank() }
        ?: intermediateList.firstOrNull { !it.skipped }?.quay?.stationName
        ?: to.takeIf { !it.skipped }?.quay?.stationName ?: return null
    if (name.isBlank()) return null
    val heading = bearing.takeIf { !skipped && hasBearing() && it.isFinite() }?.let { (it % 360f + 360f) % 360f }
    return BoardingDirection(name, heading)
}

private val compass = listOf("north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west")
internal fun compassName(degrees: Float) = compass[(degrees / 45f).roundToInt().mod(8)]

private fun RideLeg.changesLineFrom(previous: RideLeg) =
    lineLabel(line) != lineLabel(previous.line) || headsign != previous.headsign

/** A vehicle can continue under another name. Give each line its own
 * expandable stops without adding a transfer or duplicating the join. */
internal fun Part.Ride.sections(): List<Part.Ride> = buildList {
    var start = 0
    for (n in 1..legs.size) {
        if (n == legs.size || legs[n].changesLineFrom(legs[n - 1])) {
            add(Part.Ride(index + start, legs.subList(start, n)))
            start = n
        }
    }
}

@Composable
internal fun RideBlock(part: Part.Ride, next: Part.Ride?, actions: JourneyActions, stepFree: Boolean) {
    val sections = remember(part) { part.sections() }
    for ((i, section) in sections.withIndex()) {
        RideSection(section, sections.getOrNull(i - 1)?.to, next, actions, stepFree,
            follow = i == 0 && !part.cancelled, showAlternatives = part.legs.size == 1)
    }
    val last = part.legs.last()
    StopRow(part.to, lineColors(last.line, last.headsign).stroke(darkSheet), Node.END, actions)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RideSection(
    part: Part.Ride, previous: StopCall?, next: Part.Ride?, actions: JourneyActions,
    stepFree: Boolean, follow: Boolean, showAlternatives: Boolean,
) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    var expanded by rememberSaveable(part.first.tripId, part.index) { mutableStateOf(false) }
    val legs = part.legs
    val stops = remember(part) { part.intermediate() }
    val paint = lineColors(part.first.line, part.first.headsign).stroke(darkSheet)
    val live = part.from.delay(true) != null || part.to.delay(false) != null
    val onboard = part.first.onboard
    val start = previous?.arrival ?: part.from.departure
    val end = part.to.arrival
    val length = if (start != null && end != null) duration(end - start) else ""
    val stopLabel = if (stops.isEmpty()) phrase("Non-stop · {1}", length) else {
        val seconds = if (start != null && end != null) end - start else 0
        val mins = (seconds / 60.0).roundToInt()
        when {
            mins in 1..59 -> phrase("{1} stops · {2} min", stops.size + 1, mins)
            mins >= 60 && mins % 60 == 0 -> phrase("{1} stops · {2} h", stops.size + 1, mins / 60)
            mins >= 60 -> phrase("{1} stops · {2} h {3} min", stops.size + 1, mins / 60,
                (mins % 60).toString().padStart(2, '0'))
            else -> (stops.size + 1).toString() + " " + tr("stops") + " · " + length
        }
    }

    if (previous == null) StopRow(part.from, paint, Node.START, actions, onboard)
    else {
        val open = actions.onStation?.takeIf { part.from.hasQuay() && !part.from.skipped }
        RailRow(paint, Node.STOP, previous, click = open?.let { { it(part.from.quay) } }) {
            val name = part.from.quay.stationName
            val title = tr("Stay on board") + if (part.from.skipped || name.isBlank()) "" else " · " + name
            Text(title, Modifier.heightIn(min = 48.dp).wrapContentHeight().padding(vertical = 6.dp),
                style = MaterialTheme.typography.labelLarge)
        }
    }
    RailRow(paint) {
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            if (part.cancelled) Notice(tr("Cancelled"), severe = true)
            if (previous == null && !onboard) BoardingFacts(part.first, stepFree)
            RideLine(part.first, part.index, actions)
            // (the strip shows the boarding stop's forecast itself)
            val boardable = remember(part) { part.boardingTrain() != null }
            val strip = previous == null && !onboard && actions.boarding != null && boardable
            if (strip) BoardingStrip(part, actions)
            val crowd = part.from.hasOccupancy() && !strip
            // Through trains can change line or headsign. Offer one follow
            // action for the first leg and keep each line's details and map.
            val onVehicle = actions.onFollowVehicle?.takeIf { follow && part.first.tripId.isNotBlank() }
            if (onVehicle != null || crowd) {
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
                    itemVerticalAlignment = Alignment.CenterVertically) {
                    if (onVehicle != null) {
                        TextButton(onClick = { onVehicle(part.first) }, modifier = Modifier.heightIn(min = 48.dp),
                            contentPadding = PaddingValues(horizontal = 6.dp, vertical = 4.dp)) {
                            Icon(Icons.Default.GpsFixed, null, Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Follow vehicle"), Modifier.weight(1f, fill = false))
                        }
                    }
                    if (crowd) OccupancySummary(part.from.occupancy)
                }
            }
            val headway = legs.firstOrNull { it.headwayS > 0 }?.headwayS
            if (headway != null) {
                Text(phrase("Runs about every {1}; times are approximate", duration(headway)),
                    style = MaterialTheme.typography.bodySmall, color = muted)
            }
            when (part.first.bikes) {
                Bikes.BIKES_RESERVATION -> Text(tr("Bike reservation required"), style = MaterialTheme.typography.bodySmall, color = muted)
                Bikes.BIKES_NONE -> Text(tr("No bikes"), style = MaterialTheme.typography.bodySmall, color = muted)
                else -> Unit
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                if (stops.isNotEmpty()) {
                    Disclosure(expanded, { expanded = !expanded }, Modifier.weight(1f)) {
                        Text(stopLabel, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                    }
                } else {
                    Text(stopLabel, Modifier.weight(1f).padding(vertical = 6.dp), style = MaterialTheme.typography.bodySmall,
                        color = muted)
                }
                Text(tr(if (live) "Live times" else "Timetable"), style = MaterialTheme.typography.labelSmall,
                    color = if (live) liveColor else muted)
            }
            if (showAlternatives && !onboard && part.first.otherWaysCount > 0) {
                OtherWays(part.first, next?.from?.departure)
            }
        }
    }
    if (expanded) for (call in stops) StopRow(call, paint, Node.STOP, actions)
}
