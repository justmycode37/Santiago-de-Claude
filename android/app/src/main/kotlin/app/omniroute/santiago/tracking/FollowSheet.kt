package app.omniroute.santiago.tracking

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.automirrored.filled.AltRoute
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.DirectionsBoat
import androidx.compose.material.icons.filled.DirectionsBus
import androidx.compose.material.icons.filled.Elevator
import androidx.compose.material.icons.filled.Escalator
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Stairs
import androidx.compose.material.icons.filled.Subway
import androidx.compose.material.icons.filled.Train
import androidx.compose.material.icons.filled.Tram
import androidx.compose.material.icons.filled.ViewInAr
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.ui.tr
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.RideLeg
import kante.v1.WalkStepKind
import kotlinx.coroutines.delay

/** The sheet's translator: every word FollowText uses, looked up once per composition. */
@Composable
private fun words(): (String) -> String {
    val m = FollowText.WORDS.associateWith { tr(it) }
    return { m[it] ?: it }
}

/**
 * The bottom sheet of a journey being followed: what to do now (the walk's next direction, the ride's next stop and
 * where to get off), what needs you (off the route, a ride missed or cancelled: Reroute), the controls, and the legs
 * with their live times. Scrolls vertically; MaterialTheme colours, light and dark.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun FollowSheet(
    state: FollowState,
    onStop: () -> Unit,
    onRecenter: () -> Unit,
    onReroute: () -> Unit,
    onDetails: () -> Unit,
    onAr: () -> Unit,
    modifier: Modifier = Modifier,
    /** "Update route" on the vehicle found (state.rideOffer): Follow.acceptRideOffer(context). */
    onAcceptOffer: () -> Unit = {},
    /** "No": Follow.dismissRideOffer(). */
    onDismissOffer: () -> Unit = {},
    accessNotice: @Composable () -> Unit = {},
) {
    val w = words()
    val offset by EngineClock.offsetMs.collectAsState()
    val now by produceState(EngineClock.nowMs(), offset) {
        while (true) { value = EngineClock.nowMs(); delay(15_000) }
    }
    val legs = state.journey.legsList
    val leg = legs.getOrNull(state.legIndex)
    val needsReroute = state.offRoute || state.missedLeg != null || FollowNotice.CANCELLED in state.notices ||
        FollowNotice.STOP_SKIPPED in state.notices || FollowNotice.CHANGE_TOO_TIGHT in state.notices ||
        FollowNotice.OTHER_VEHICLE in state.notices

    Column(
        modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // what to do now
        Row(verticalAlignment = Alignment.CenterVertically) {
            LegIcon(leg, state.arrived, Modifier.size(40.dp))
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    FollowText.title(state, w),
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
                val body = FollowText.body(state, now, w, language = currentTranslationSnapshot().language, includeStep = false)
                if (body.isNotEmpty()) Text(body, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            FilledTonalIconButton(onClick = onStop, colors = IconButtonDefaults.filledTonalIconButtonColors(
                containerColor = MaterialTheme.colorScheme.errorContainer,
                contentColor = MaterialTheme.colorScheme.onErrorContainer,
            )) {
                Icon(Icons.Filled.Stop, tr("Stop guidance"), Modifier.size(24.dp))
            }
        }
        LinearProgressIndicator(
            progress = { state.tripProgress },
            modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)),
        )
        StatusLine(state, now)
        if (!state.arrived) accessNotice()

        val offer = state.rideOffer
        if (offer != null && !state.arrived) OfferCard(offer, onAcceptOffer, onDismissOffer)
        if (needsReroute && !state.arrived) NoticeCard(state, onReroute) // (not for the other vehicle once an offer is showing)

        state.walk?.takeIf { !state.arrived && leg?.hasWalk() == true }?.let { WalkCard(it) }
        if (leg != null && leg.hasRide() && !state.arrived) RideCard(leg.ride, state, now)

        // the controls
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            FilledTonalButton(onClick = onRecenter) {
                Icon(Icons.Filled.MyLocation, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text(tr("Recenter"))
            }
            if (!needsReroute) OutlinedButton(onClick = onReroute) {
                Icon(Icons.AutoMirrored.Filled.AltRoute, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text(tr("Reroute"))
            }
            OutlinedButton(onClick = onAr) {
                Icon(Icons.Filled.ViewInAr, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text(tr("AR"))
            }
            OutlinedButton(onClick = onDetails) {
                Icon(Icons.Filled.Info, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text(tr("Details"))
            }
        }

        HorizontalDivider()
        legs.forEachIndexed { i, l -> LegRow(l, i, state, now) }
        state.arrivalMs?.let {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Flag, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(12.dp))
                Text(state.to.ifEmpty { tr("Destination") }, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                Text(FollowText.clock(it), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

internal fun FollowState.hasFreshTimes(): Boolean = liveAtMs != null && !offline && !liveStale

@Composable
private fun StatusLine(state: FollowState, now: Long) {
    val parts = ArrayList<String>()
    parts += when {
        state.gps -> tr("Following by GPS")
        state.hasFreshTimes() -> tr("By the live timetable")
        else -> tr("Using planned times")
    }
    if (state.gps) state.accuracyM?.let { parts += "± ${it.toInt()} m" }
    if (state.rerouting) parts += tr("Rerouting…")
    state.liveAtMs?.let { if (state.hasFreshTimes()) parts += "${tr("Live")} ${FollowText.clock(it)}" }
    if (state.upcoming) state.journey.legsList.firstOrNull()?.let { l ->
        val t = if (l.hasRide()) l.ride.from.depMs() else secs(l.walk.dep)
        t?.let { parts += "${tr("Starts")} ${FollowText.clock(it)}" }
    }
    Text(
        parts.joinToString(" · "),
        style = MaterialTheme.typography.labelMedium,
        color = if (state.liveStale || state.offline) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun NoticeCard(state: FollowState, onReroute: () -> Unit) {
    val text = when {
        state.offRoute -> tr("You are off the route.")
        state.missedLeg != null -> tr("Your ride has left without you.")
        FollowNotice.CANCELLED in state.notices -> tr("A ride on this journey is cancelled.")
        FollowNotice.STOP_SKIPPED in state.notices -> tr("This stop or journey is no longer available.")
        FollowNotice.CHANGE_TOO_TIGHT in state.notices -> tr("Not enough time to change.")
        else -> tr("Looks like you are on another vehicle.")
    }
    Surface(color = MaterialTheme.colorScheme.errorContainer, shape = RoundedCornerShape(12.dp)) {
        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Warning, null, tint = MaterialTheme.colorScheme.onErrorContainer)
            Spacer(Modifier.width(12.dp))
            Text(text, Modifier.weight(1f), color = MaterialTheme.colorScheme.onErrorContainer, style = MaterialTheme.typography.bodyMedium)
            Spacer(Modifier.width(8.dp))
            Button(onClick = onReroute) { Text(tr("Replan")) }
        }
    }
}

/** "Looks like you are on the 10 to Ostring": the journey from on board it is planned, one tap follows it. */
@Composable
private fun OfferCard(o: RideOffer, onAccept: () -> Unit, onDismiss: () -> Unit) {
    val on = MaterialTheme.colorScheme.onTertiaryContainer
    Surface(color = MaterialTheme.colorScheme.tertiaryContainer, shape = RoundedCornerShape(12.dp)) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Filled.AltRoute, null, tint = on)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text("${tr("Looks like you are on")} ${o.line} ${tr("to")} ${o.headsign}", color = on, style = MaterialTheme.typography.bodyMedium)
                    if (o.journey.arr != 0) Text("${tr("Arrival")} ${FollowText.clock(secs(o.journey.arr))}", color = on, style = MaterialTheme.typography.bodySmall)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = onAccept) { Text(tr("Update route")) }
                OutlinedButton(onClick = onDismiss) { Text(tr("No")) }
            }
        }
    }
}

@Composable
private fun WalkCard(g: WalkGuidance) {
    Surface(color = MaterialTheme.colorScheme.secondaryContainer, shape = RoundedCornerShape(12.dp)) {
        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(stepIcon(g.kind), null, Modifier.size(32.dp), tint = MaterialTheme.colorScheme.onSecondaryContainer)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                if (g.distanceM in 1 until g.leftM) Text(
                    FollowText.distance(g.distanceM),
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSecondaryContainer,
                )
                Text(instructionText(g.text), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSecondaryContainer)
                g.then?.let {
                    Text("${tr("Then")}: ${instructionText(it)}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSecondaryContainer)
                }
            }
            Text(FollowText.distance(g.leftM), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSecondaryContainer)
        }
    }
}

@Composable
private fun RideCard(r: RideLeg, state: FollowState, now: Long) {
    val w = words()
    Surface(color = MaterialTheme.colorScheme.surfaceContainerHigh, shape = RoundedCornerShape(12.dp)) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LineBadge(r)
                Spacer(Modifier.width(8.dp))
                Text(r.headsign, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (!state.journey.availableRide(state.legIndex)) {
                Text(tr("This stop or journey is no longer available."), color = MaterialTheme.colorScheme.error)
            } else if (state.onBoard) {
                state.nextStop?.let { n ->
                    Text(
                        "${tr("Next stop")}: $n" + (state.nextStopAtMs?.let { " · ${FollowText.clock(it)}" } ?: ""),
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = if (state.getOffNext) FontWeight.Bold else FontWeight.Normal,
                    )
                }
                val togo = state.stopsToGo
                val exit = state.journey.getLegs(state.journey.exitIndex(state.legIndex)).ride
                Text(
                    if (state.getOffNext) tr("Get off at the next stop")
                    else "${tr("Get off at")} ${exit.to.quay.stationName}" + (togo?.let { " · $it ${tr("stops")}" } ?: ""),
                    style = MaterialTheme.typography.bodyMedium,
                    color = if (state.getOffNext) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                val q = FollowText.quay(r.from.quay, w)
                Text(
                    listOfNotNull(r.from.quay.stationName, q.ifEmpty { null }).joinToString(" · "),
                    style = MaterialTheme.typography.bodyLarge,
                )
                if (r.from.hasPlannedLabel() && r.from.plannedLabel != r.from.quay.label) Text(
                    "${tr("Platform changed")} (${tr("was")} ${r.from.plannedLabel})",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                )
                r.from.depMs()?.let { Text("${tr("Leaves")} ${FollowText.clock(it)} · ${FollowText.inMinutes(it, now, w)}", style = MaterialTheme.typography.bodyMedium) }
            }
        }
    }
}

@Composable
private fun LegRow(l: Leg, i: Int, state: FollowState, @Suppress("UNUSED_PARAMETER") now: Long) {
    val w = words()
    val current = i == state.legIndex && !state.arrived
    val done = i < state.legIndex || state.arrived
    val alpha = if (done) 0.5f else 1f
    val c = MaterialTheme.colorScheme
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(if (current) c.primaryContainer else Color.Transparent)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (l.hasRide()) {
            val r = l.ride
            Box(Modifier.width(56.dp)) { LineBadge(r) }
            Column(Modifier.weight(1f)) {
                Text("${r.from.quay.stationName} → ${r.to.quay.stationName}", style = MaterialTheme.typography.bodyMedium,
                    color = (if (current) c.onPrimaryContainer else c.onSurface).copy(alpha = alpha), maxLines = 2, overflow = TextOverflow.Ellipsis)
                val q = FollowText.quay(r.from.quay, w)
                val late = lateMin(r.from.depMs(), r.from.aimedDepMs())
                Text(
                    listOfNotNull(
                        r.from.depMs()?.let { FollowText.clock(it) + (if (late > 0) " +$late" else "") },
                        q.ifEmpty { null },
                        if (r.cancelled) tr("Cancelled") else null,
                    ).joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall,
                    color = if (r.cancelled || late >= 3) c.error else c.onSurfaceVariant.copy(alpha = alpha),
                )
            }
            r.to.arrMs()?.let { Text(FollowText.clock(it), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant.copy(alpha = alpha)) }
        } else {
            val wk = l.walk
            Box(Modifier.width(56.dp)) {
                Icon(Icons.AutoMirrored.Filled.DirectionsWalk, null, tint = c.onSurfaceVariant.copy(alpha = alpha))
            }
            val mins = (wk.durationS + 59) / 60
            Text(
                if (wk.directionsUnavailable) tr("Walking directions unavailable")
                else "${tr("Walk")} $mins ${tr("min")}" + (if (wk.distanceM > 0) " · ${FollowText.distance(wk.distanceM)}" else ""),
                Modifier.weight(1f),
                style = MaterialTheme.typography.bodyMedium,
                color = (if (current) c.onPrimaryContainer else c.onSurfaceVariant).copy(alpha = alpha),
            )
        }
    }
}

private fun lateMin(live: Long?, aimed: Long?): Int = if (live != null && aimed != null) ((live - aimed) / 60_000).toInt() else 0

@Composable
private fun LineBadge(r: RideLeg) {
    val colors = lineColors(r.line, r.headsign)
    val label = FollowText.line(r)
    Text(
        label,
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .background(parse(colors.bg, MaterialTheme.colorScheme.primary))
            .padding(horizontal = 6.dp, vertical = 2.dp)
            .semantics { contentDescription = label },
        color = parse(colors.fg, MaterialTheme.colorScheme.onPrimary),
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.Bold,
        maxLines = 1,
    )
}

private fun parse(hex: String, fallback: Color): Color =
    runCatching { Color(android.graphics.Color.parseColor(hex)) }.getOrDefault(fallback)

@Composable
private fun LegIcon(leg: Leg?, arrived: Boolean, modifier: Modifier) {
    val icon = when {
        arrived -> Icons.Filled.Flag
        leg == null || leg.hasWalk() -> Icons.AutoMirrored.Filled.DirectionsWalk
        else -> modeIcon(leg.ride.line.mode)
    }
    Surface(modifier, shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.primaryContainer) {
        Box(contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = MaterialTheme.colorScheme.onPrimaryContainer)
        }
    }
}

private fun modeIcon(m: Mode): ImageVector = when (m) {
    Mode.MODE_RAIL, Mode.MODE_RACK -> Icons.Filled.Train
    Mode.MODE_TRAM -> Icons.Filled.Tram
    Mode.MODE_METRO, Mode.MODE_FUNICULAR -> Icons.Filled.Subway
    Mode.MODE_BOAT -> Icons.Filled.DirectionsBoat
    else -> Icons.Filled.DirectionsBus
}

private fun stepIcon(k: WalkStepKind): ImageVector = when (k) {
    WalkStepKind.WALK_STEP_KIND_STAIRS_UP, WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN -> Icons.Filled.Stairs
    WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP, WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN -> Icons.Filled.Escalator
    WalkStepKind.WALK_STEP_KIND_LIFT -> Icons.Filled.Elevator
    WalkStepKind.WALK_STEP_KIND_ARRIVE -> Icons.Filled.Flag
    else -> Icons.AutoMirrored.Filled.DirectionsWalk
}
