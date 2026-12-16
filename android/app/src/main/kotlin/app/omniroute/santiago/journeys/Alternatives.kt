package app.omniroute.santiago.journeys

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import kante.v1.ChangeStop
import kante.v1.OtherWay
import kante.v1.RideLeg

/** The same line can offer a different boarding or alighting stop. Only combine departures
 * whose two stops match, in the order the planner chose. */
internal fun groupOtherWays(ways: List<OtherWay>): List<List<OtherWay>> =
    ways.filter { it.hasRide() || it.hasWalk() || it.hasStay() }.groupBy { way ->
        if (way.hasRide()) with(way.ride) {
            listOf("ride", line.category, line.name, board.quay.stationName, alight.quay.stationName)
        } else listOf(if (way.hasWalk()) "walk" else "stay")
    }.values.toList()

/** Don't draw the two lines in parallel for an ordinary one-stop change with a walk. */
internal fun sharedStops(ride: RideLeg): List<ChangeStop> {
    val shared = ride.changeStopsList.filter { it.hasAlight() && it.hasBoard() }
    return if (shared.count { it.planned || it.spareS >= 0 } >= 2 ||
        shared.any { it.planned && it.walkS == 0 }) shared else emptyList()
}

@Composable
private fun spareLabel(seconds: Int): String = when {
    seconds < 0 -> tr("too late")
    seconds < 60 -> tr("tight")
    else -> phrase("{1} to spare", exactDuration(seconds))
}

@Composable
private fun wayResult(way: OtherWay, nextDeparture: Int?) =
    if (nextDeparture == null) phrase("there {1}", swissTime(way.arr))
    else spareLabel(nextDeparture - way.arr)

@Composable
private fun WayRow(group: List<OtherWay>, nextDeparture: Int?) {
    val way = group.first()
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val primary = MaterialTheme.typography.labelLarge
    val secondary = MaterialTheme.typography.bodySmall
    Column(Modifier.fillMaxWidth().padding(vertical = 7.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            when {
                way.hasRide() -> {
                    LineBadge(way.ride.line, way.ride.headsign)
                    Text(swissTime(way.dep), fontWeight = FontWeight.Bold, style = primary)
                }
                way.hasStay() -> {
                    LineBadge(way.stay.line, way.stay.headsign)
                    Text(phrase("Stay on to {1}", way.stay.alight.quay.stationName), style = primary)
                }
                else -> {
                    Icon(Icons.AutoMirrored.Filled.DirectionsWalk, null, Modifier.size(17.dp))
                    Text(phrase("Walk {1}", duration(way.walkS)), style = primary)
                }
            }
        }
        if (way.hasRide()) {
            val ride = way.ride
            Text(ride.board.quay.stationName + " → " + ride.alight.quay.stationName, style = secondary)
        }
        val walk = if (!way.hasWalk() && way.walkS >= 60) phrase("{1} on foot", duration(way.walkS)) + " · " else ""
        Text(walk + wayResult(way, nextDeparture), style = secondary,
            color = if (nextDeparture != null && nextDeparture - way.arr < 60) warningColor else muted)
        if (group.size > 1) {
            val times = mutableListOf<String>()
            for (later in group.drop(1)) times.add(swissTime(later.dep) + " (" + wayResult(later, nextDeparture) + ")")
            Text(phrase("also {1}", times.joinToString(", ")), style = secondary, color = muted)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun OtherWays(ride: RideLeg, nextDeparture: Int?) {
    val groups = remember(ride) { groupOtherWays(ride.otherWaysList) }
    if (groups.isEmpty()) return
    var open by rememberSaveable(ride.tripId) { mutableStateOf(false) }
    val badges = remember(groups) {
        groups.mapNotNull {
            val way = it.first()
            when {
                way.hasRide() -> way.ride.line to way.ride.headsign
                way.hasStay() -> way.stay.line to way.stay.headsign
                else -> null
            }
        }.distinctBy { it.first.category to it.first.name }.take(4)
    }
    Disclosure(open, { open = !open }, Modifier.fillMaxWidth()) {
        Text(tr("Or"), style = MaterialTheme.typography.labelLarge)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(3.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            for ((line, headsign) in badges) LineBadge(line, headsign)
            if (groups.any { it.first().hasWalk() }) {
                Icon(Icons.AutoMirrored.Filled.DirectionsWalk, tr("On foot"), Modifier.size(20.dp))
            }
        }
    }
    if (open) {
        val allMakeIt = nextDeparture == null || groups.all { group -> group.all { it.arr <= nextDeparture } }
        if (allMakeIt) {
            val label = if (nextDeparture == null) "Each gets you there about as soon"
                else "Each still makes the next connection"
            Text(tr(label), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        for (group in groups) {
            HorizontalDivider()
            WayRow(group, nextDeparture)
        }
    }
}

@Composable
internal fun ChangeStops(change: Transfer, actions: JourneyActions) {
    val incoming = change.before.legs.last()
    val outgoing = change.after.first
    val stops = remember(incoming) { sharedStops(incoming) }
    if (stops.isEmpty()) return
    val choices = stops.filter { it.planned || it.spareS >= 0 }
    val chosen = choices.firstOrNull { it.planned } ?: choices.first()
    var expanded by rememberSaveable(incoming.tripId, outgoing.tripId) { mutableStateOf(false) }
    val visible = if (!expanded && choices.size > 2) listOf(chosen) else stops
    val firstTrack = lineColors(incoming.line, incoming.headsign).stroke(darkSheet)
    val secondTrack = lineColors(outgoing.line, outgoing.headsign).stroke(darkSheet)
    val colors = MaterialTheme.colorScheme
    val muted = colors.onSurfaceVariant

    for (stop in visible) {
        val valid = stop.spareS >= 0
        val arrive = stop.alight.arrival
        val depart = stop.board.departure
        val name = stop.alight.quay.stationName
        val destination = stop.board.quay.stationName.takeIf { it.isNotBlank() && it != name }
        val link = if (stop.planned) colors.onSurface else colors.outline
        val open = actions.onStation
        val action = if (open != null) Modifier.clickable(
            role = Role.Button, onClickLabel = tr("Station"), onClick = { open(stop.alight.quay) }
        ) else Modifier
        Row(Modifier.fillMaxWidth().then(action).heightIn(min = 48.dp).drawBehind {
            val a = 6.dp.toPx()
            val b = 29.dp.toPx()
            val y = size.height / 2
            drawLine(firstTrack, Offset(a, 0f), Offset(a, size.height), 3.dp.toPx())
            drawLine(secondTrack, Offset(b, 0f), Offset(b, size.height), 3.dp.toPx())
            if (valid || stop.planned) {
                val dash = if (stop.walkS == 0) null else PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx()))
                drawLine(link, Offset(a, y), Offset(b, y), (if (stop.planned) 3 else 2).dp.toPx(), pathEffect = dash)
            }
            drawCircle(firstTrack, 4.5.dp.toPx(), Offset(a, y))
            drawCircle(secondTrack, 4.5.dp.toPx(), Offset(b, y))
            drawCircle(colors.surface, 2.dp.toPx(), Offset(a, y))
            drawCircle(colors.surface, 2.dp.toPx(), Offset(b, y))
        }.padding(start = 43.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                val stopName = if (destination == null) name else "$name → $destination"
                Text(stopName + if (stop.planned) " · " + tr("Planned") else "",
                    color = if (valid || stop.planned) colors.onSurface else muted,
                    fontWeight = if (stop.planned) FontWeight.Bold else FontWeight.Medium,
                    style = MaterialTheme.typography.bodyMedium)
                val line = lineLabel(outgoing.line)
                val walk = if (stop.walkS > 0) phrase("{1} on foot", duration(stop.walkS)) + " · " else ""
                val detail = if (depart != null && arrive != null && depart < arrive)
                    phrase("{1} leaves first", line) else "$line " + swissTime(depart) + " · " + walk + spareLabel(stop.spareS)
                Text(swissTime(arrive) + " → " + detail, style = MaterialTheme.typography.bodySmall,
                    color = if (stop.spareS < 60) warningColor else muted)
            }
        }
    }
    if (choices.size > 2) {
        Disclosure(expanded, { expanded = !expanded }, Modifier.fillMaxWidth()) {
            val others = choices.filter { it != chosen }.joinToString(", ") { it.alight.quay.stationName }
            Text(if (expanded) tr("Fewer stops") else phrase("Also at {1}", others),
                style = MaterialTheme.typography.labelMedium, color = colors.primary)
        }
    }
}
