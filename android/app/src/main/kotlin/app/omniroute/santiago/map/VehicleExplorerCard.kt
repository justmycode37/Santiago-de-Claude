package app.omniroute.santiago.map

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DepartureBoard
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Route
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.board.formatSwissTime
import app.omniroute.santiago.journeys.LineBadge
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.search.distanceLabel
import app.omniroute.santiago.ui.tr
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.TripRequest
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import java.io.IOException
import kotlin.math.roundToInt

/**
 * Place above the map, with its measured height included in SantiagoMap's top inset.
 * The host owns the existing vehicle stream. Only a selected trip needs an extra lookup.
 */
@Composable
fun VehicleExplorerCard(
    state: VehicleExplorer,
    client: KanteClient,
    live: VehiclesResponse?,
    center: Coord,
    bounds: BBox?,
    userLocation: Coord?,
    onTrip: (String, String) -> Unit,
    onBoard: (Place) -> Unit,
    modifier: Modifier = Modifier,
) {
    if (!state.active) return
    val owner = LocalLifecycleOwner.current
    val preview = LocalInspectionMode.current
    val session = state.session
    val line = state.line
    val selection = state.selection
    val following = state.following
    var tick by remember { mutableLongStateOf(EngineClock.elapsedMs()) }
    LaunchedEffect(owner, session, preview) {
        if (!preview) owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                tick = EngineClock.elapsedMs()
                delay(if (selection == null) 3_000L else 1_000L)
            }
        }
    }
    val now = remember(tick) { EngineClock.engineNow().toLong() }
    val target = selection?.activeAt(now)
    val source = remember(state, live) { live?.let { TimedFleet(it.vehiclesList, it.t, state.timeOf(it)) } }
    val peers = remember(line, source, tick) { line?.let { lineReport(it, source, tick) } }
    var answer by remember(target?.key) { mutableStateOf(target?.trip) }
    var failed by remember(target?.key) { mutableStateOf(false) }
    var attempt by remember(target?.key) { mutableIntStateOf(0) }
    LaunchedEffect(owner, target?.key, client, attempt, preview) {
        if (target == null || preview || target.cancelled) return@LaunchedEffect
        val request = TripRequest.newBuilder().setId(target.key.tripId).setDate(target.key.serviceDate).build()
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            // Resuming or tapping Follow on an already inspected trip reuses a recent answer.
            val age = answer?.let { EngineClock.elapsedMs() - it.received }
            if (!failed && age != null && age in 0L until 30_000L) delay(30_000L - age)
            while (isActive) {
                try {
                    val fresh = client.getTrip(request)
                    if (fresh.key == target.key) {
                        answer = TimedTrip(fresh, vehicleReceipt(fresh.position.t))
                        failed = false
                    } else failed = true
                } catch (_: IOException) {
                    failed = true
                }
                delay(30_000L)
            }
        }
    }
    val report = remember(target, answer, failed, source, tick) {
        target?.let { vehicleReport(it, source, answer, failed, tick, now) }
    }
    val overlay = VehicleOverlay(peers, report?.position, target?.key, following,
        report?.still.orEmpty(), session)
    SideEffect { state.publish(overlay) }

    Surface(modifier.testTag("vehicle-card"), shape = RoundedCornerShape(24.dp), shadowElevation = 6.dp) {
        BoxWithConstraints {
            val limit = if (maxHeight < 400.dp) maxHeight * 0.5f else 292.dp
            Column(Modifier.fillMaxWidth().heightIn(max = limit).verticalScroll(rememberScrollState())) {
                if (target != null && report != null) {
                    FocusHeader(target, report, following, onFollow = state::beginFollowing, onClose = { state.back() })
                    val stop = report.stop ?: report.board
                    if (stop != null) {
                        FocusStop(stop, report.status, now, onClick = {
                            if (stop.station != null) {
                                state.close()
                                onBoard(stop.station)
                            }
                        })
                    }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceEvenly) {
                        TextButton({
                            if (line != null) state.back()
                            else {
                                val v = report.position?.vehicle
                                val list = source?.vehicles.orEmpty()
                                val all = if (v == null || list.any { it.key == target.key }) list else list + v
                                // After following at street zoom, also ask for the rest of the town.
                                val area = lineSearchBox(v?.location ?: target.station?.pos?.takeIf { it.usable() } ?: center)
                                state.explore(target.line, all, area, source?.time ?: report.position?.time)
                            }
                        }, Modifier.weight(1f).testTag("vehicle-line")) {
                            Icon(Icons.Rounded.Route, null, Modifier.size(17.dp))
                            Spacer(Modifier.size(6.dp))
                            Label(tr("Show line"))
                        }
                        TextButton({
                            state.close()
                            onTrip(target.key.tripId, target.key.serviceDate)
                        }, Modifier.weight(1f).testTag("vehicle-trip")) {
                            Icon(Icons.Rounded.Info, null, Modifier.size(17.dp))
                            Spacer(Modifier.size(6.dp))
                            Label(tr("Trip details"))
                        }
                        if (failed) TextButton({ attempt++ }, Modifier.testTag("vehicle-retry")) { Label(tr("Retry")) }
                    }
                } else if (line != null && peers != null) {
                    val picks = remember(peers, center, bounds, userLocation) {
                        vehicleChoices(peers.vehicles, center, bounds, userLocation)
                    }
                    LinePicker(line, peers, picks, { state.follow(it, peers.time) }, state::close)
                }
            }
        }
    }
}

@Composable
private fun Label(text: String) {
    Text(text, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

@Composable
private fun Small(text: String, modifier: Modifier = Modifier, lines: Int = 1) {
    Text(text, modifier, style = MaterialTheme.typography.bodySmall, maxLines = lines,
        color = MaterialTheme.colorScheme.onSurfaceVariant, overflow = TextOverflow.Ellipsis)
}

@Composable
private fun Close(onClose: () -> Unit) {
    IconButton(onClose, Modifier.testTag("vehicle-close")) { Icon(Icons.Rounded.Close, tr("Close")) }
}

@Composable
private fun FocusHeader(
    target: VehicleSelection, report: VehicleReport, following: Boolean,
    onFollow: () -> Unit, onClose: () -> Unit,
) {
    val status = tr(when (report.status) {
        VehicleStatus.SEARCHING -> "Looking for it…"
        VehicleStatus.UNAVAILABLE -> "Live updates unavailable"
        VehicleStatus.MISSING -> "No position for it in the live data"
        VehicleStatus.CANCELLED -> "Cancelled today"
        VehicleStatus.BEFORE -> "Not on its way yet"
        VehicleStatus.ENDED -> "This trip has ended"
        VehicleStatus.PAUSED -> "Live updates paused"
        VehicleStatus.TIMETABLE -> "Timetable only"
        VehicleStatus.OBSERVED -> "Last stop observed"
        VehicleStatus.PREDICTED -> "Estimated position"
        VehicleStatus.APPROXIMATE -> "Approximate position"
    })
    val notes = listOfNotNull(status, if (report.uncertain) tr("Times may vary") else null,
        if (report.congestion) tr("Congestion") else null).joinToString(" · ")
    Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = if (following) 12.dp else 3.dp, top = 8.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        LineBadge(target.line, target.headsign, Modifier.widthIn(max = 88.dp))
        Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
            Text(target.headsign.ifBlank { lineLabel(target.line) }, Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold, maxLines = 2,
                overflow = TextOverflow.Ellipsis)
            Small(notes, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, 2)
        }
        if (following) {
            FilledTonalButton(onClose, Modifier.testTag("vehicle-end"), contentPadding = PaddingValues(horizontal = 14.dp)) {
                Label(tr("End"))
            }
        } else {
            FilledTonalButton(onFollow, Modifier.testTag("vehicle-follow"), contentPadding = PaddingValues(horizontal = 12.dp)) {
                Label(tr("Follow"))
            }
            Close(onClose)
        }
    }
}

@Composable
private fun FocusStop(stop: VehicleStop, status: VehicleStatus, now: Long, onClick: () -> Unit) {
    val open = stop.station != null
    val label = when {
        status == VehicleStatus.ENDED -> tr("Last stop")
        status == VehicleStatus.BEFORE -> tr("First stop")
        stop.departure -> tr("Departure")
        else -> tr("Next stop")
    }
    Row(Modifier.fillMaxWidth().testTag("vehicle-board").clickable(enabled = open, role = Role.Button,
        onClickLabel = tr("Departures"), onClick = onClick).heightIn(min = 48.dp)
        .padding(horizontal = 15.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (open) Icon(Icons.Rounded.DepartureBoard, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
        Column(Modifier.weight(1f)) {
            Small(if (stop.platform.isBlank()) label else label + " · " + tr("Platform") + " " + stop.platform)
            Text(stop.name, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold,
                color = if (open) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (stop.time != null && status != VehicleStatus.CANCELLED) {
            val time = stop.time.toUInt().toLong()
            val minutes = (time - now + 59) / 60
            val delay = stop.aimed?.let { ((time - it.toUInt().toLong()) / 60.0).roundToInt() }
            Column(horizontalAlignment = Alignment.End) {
                val clock = formatSwissTime(time)
                Text(if (delay != null && delay > 0) "$clock +$delay" else clock,
                    color = if (delay != null && delay > 0) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
                    style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                if (time >= now && minutes in 0..120 && status != VehicleStatus.PAUSED) {
                    Small(if (minutes == 0L) tr("Now") else "$minutes " + tr("min"))
                }
            }
        }
    }
}

@Composable
private fun LinePicker(
    line: LineSelection, peers: TimedFleet, picks: VehicleChoices, follow: (Vehicle) -> Unit, close: () -> Unit,
) {
    Row(Modifier.fillMaxWidth().padding(start = 15.dp, end = 3.dp, top = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        LineBadge(line.line, peers.vehicles.firstOrNull()?.headsign.orEmpty())
        Column(Modifier.weight(1f)) {
            Text(line.line.operator.ifBlank { lineLabel(line.line) }, Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
            Small(if (peers.vehicles.isEmpty()) tr("None on the way nearby right now")
                else tr("{1} on the way nearby").replace("{1}", peers.vehicles.size.toString()), lines = 2)
        }
        Close(close)
    }
    if (picks.recommended != null) key(picks.recommended.key) {
        FilledTonalButton({ follow(picks.recommended) },
            Modifier.fillMaxWidth().padding(horizontal = 12.dp).testTag("vehicle-nearest"),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp)) {
            Text(tr(when {
                picks.approaching -> "Follow the nearest coming your way"
                picks.byLocation -> "Follow the nearest"
                else -> "Follow the nearest to the map centre"
            }), maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
    for ((i, choice) in picks.nearest.withIndex()) key(choice.vehicle.key) {
        val v = choice.vehicle
        Row(Modifier.fillMaxWidth().testTag("vehicle-peer-$i").clickable(role = Role.Button,
            onClickLabel = tr("Follow")) { follow(v) }.heightIn(min = 49.dp).padding(horizontal = 17.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(v.headsign.ifBlank { lineLabel(v.line) }, style = MaterialTheme.typography.bodyMedium,
                    maxLines = 1, fontWeight = FontWeight.SemiBold, overflow = TextOverflow.Ellipsis)
                if (v.nextStop.isNotBlank()) Small(tr("Next stop") + " · " + v.nextStop)
            }
            Small(distanceLabel(choice.distance.roundToInt()))
        }
    }
    Spacer(Modifier.size(6.dp))
}
