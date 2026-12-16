package app.omniroute.santiago.journeys

import app.omniroute.santiago.i18n.instructionText

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.ui.tr
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.Quay
import kante.v1.RideLeg
import kotlin.math.roundToInt

/** Unavailable actions stay out of the sheet. Leg and walking step indices always correspond
 * to the underlying protocol message, even when through-service rides are grouped. */
data class JourneyActions(
    val onFollow: (() -> Unit)? = null,
    val onShare: (() -> Unit)? = null,
    val onSave: (() -> Unit)? = null,
    val onReminder: (() -> Unit)? = null,
    val onTickets: (() -> Unit)? = null,
    val onStation: ((Quay) -> Unit)? = null,
    val onTrain: ((RideLeg) -> Unit)? = null,
    val onLeg: ((Int) -> Unit)? = null,
    val onStep: ((Int, Int) -> Unit)? = null,
    val onAr: (() -> Unit)? = null,
    val onMore: (() -> Unit)? = null,
    val onStationWalk: ((Quay, Quay) -> Unit)? = null,
    val onOverview: (() -> Unit)? = null,
    val onFollowVehicle: ((RideLeg) -> Unit)? = null,
    val onStationRoute: ((String, StationPoint, StationPoint) -> Unit)? = null,
    /** Coach order and crowding at each train's boarding stop, inline in the ride. Null: not shown. */
    val boarding: BoardingFormationSource? = null,
    /** Opens the station 3D view at a boarding platform with the coaches the ride's strip shows (null: none known). */
    val onPlatform3D: ((Quay, BoardingCoaches?) -> Unit)? = null,
    /** Like [onStationWalk], with the coaches of the train boarded after the change (null: none known); used in
     *  place of it when set. */
    val onStationWalkBoarding: ((Quay, Quay, BoardingCoaches?) -> Unit)? = null,
)

@Composable
fun JourneyDetails(
    journey: Journey,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    actions: JourneyActions = JourneyActions(),
    saved: Boolean = false,
    reminded: Boolean = false,
    lessOutside: Boolean = false,
    from: String = "",
    to: String = "",
    onCollapse: (() -> Unit)? = null,
    following: Boolean = false,
    stepFree: Boolean = false,
    collapsed: Boolean = false,
    onExpand: (() -> Unit)? = null,
    transferMarginS: Int = 0,
    fare: (@Composable () -> Unit)? = null,
    onOwnTiming: (() -> Unit)? = null,
) {
    val parts = remember(journey) { journey.parts() }
    val changes = remember(parts) { transfers(parts) }
    val transferAt = remember(changes) { changes.associateBy { it.key } }
    val rides = remember(parts) { parts.filterIsInstance<Part.Ride>() }
    val shelters = rememberShelters(lessOutside)
    val outdoor = remember(journey, lessOutside, shelters) { journeyExposure(journey, lessOutside, shelters) }
    val now = journeyNow()
    val ended = now > journey.arr + 120
    val canStart = !ended && !journey.cancelled && !journey.missed && changes.none { it.missed }
    val showBell = actions.onReminder != null && (reminded || now < journey.dep && !journey.cancelled)
    val durationText = duration(journey.arr - journey.dep)
    val summary = durationText + " · " +
        (if (rides.isEmpty()) tr("On foot") else changeLabel(rides.size - 1))
    val colors = MaterialTheme.colorScheme
    val alerts = remember(journey, transferMarginS) { journey.detailAlerts(parts, changes, transferMarginS) }
    val paths = remember(parts) { previewPaths(parts) }
    var focusedLeg by rememberSaveable(journey.id, journey.legsCount, paths) { mutableIntStateOf(-1) }
    var focusedStep by rememberSaveable(journey.id, journey.legsCount, paths) { mutableIntStateOf(-1) }
    val preview = actions.copy(
        onLeg = actions.onLeg?.let { show -> { index ->
            focusedLeg = index
            focusedStep = -1
            show(index)
        } },
        onStep = actions.onStep?.let { show -> { index, step ->
            focusedLeg = index
            focusedStep = step
            show(index, step)
        } },
    )
    val overview: () -> Unit = {
        focusedLeg = -1
        focusedStep = -1
        actions.onOverview?.invoke()
        onExpand?.invoke()
    }

    val coachMap = rememberBoardingCoachMap(journey.id)
    val strips = remember(collapsed, coachMap) { BoardingStrips(active = !collapsed, coaches = coachMap) }

    CompositionLocalProvider(LocalBoardingStrips provides strips) {
    Column(modifier.fillMaxWidth()) {
        if (collapsed && focusedLeg >= 0 && focusedLeg in previewLegs(parts)) {
            StepPreview(journey, parts, focusedLeg, focusedStep, preview, overview, onExpand)
        } else Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically) {
            IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("All journeys")) }
            Column(Modifier.weight(1f).expandOnTap(collapsed, onExpand).semantics(mergeDescendants = true) { heading() }) {
                Text(swissTime(journey.dep) + " – " + swissTime(journey.arr),
                    style = MaterialTheme.typography.titleMedium.copy(fontFeatureSettings = "tnum"),
                    fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(summary, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (actions.onSave != null && (saved || !ended)) IconButton(actions.onSave) {
                Icon(if (saved) Icons.Default.Bookmark else Icons.Default.BookmarkBorder,
                    tr(if (saved) "Remove from saved journeys" else "Save journey"), tint = colors.primary)
            }
            if (collapsed && onExpand != null) IconButton(onExpand) { Icon(Icons.Default.ExpandLess, tr("Journey details")) }
            if (!collapsed && focusedLeg >= 0 && actions.onOverview != null) {
                IconButton(overview) { Icon(Icons.Default.ZoomOutMap, tr("Show full journey")) }
            } else if (!collapsed && onCollapse != null) {
                IconButton(onCollapse) { Icon(Icons.Default.Map, tr("Show on map")) }
            }
        }

        LazyColumn(Modifier.fillMaxWidth().weight(1f, fill = false).listWhenExpanded(collapsed),
            contentPadding = PaddingValues(bottom = 22.dp)) {
            item(key = "actions") {
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                    .padding(start = 14.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    if (actions.onFollow != null) Button(onClick = actions.onFollow, enabled = following || canStart,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 9.dp)) {
                        Icon(if (following) Icons.Default.Stop else Icons.Default.Navigation, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(tr(if (following) "Stop guidance" else "Start"))
                    }
                    if (showBell) IconButton(actions.onReminder) {
                        Icon(if (reminded) Icons.Default.NotificationsActive else Icons.Default.NotificationsNone,
                            tr(if (reminded) "Reminder set: cancel it" else "Remind me when to leave"),
                            tint = if (reminded) colors.primary else colors.onSurface)
                    }
                    if (actions.onShare != null) IconButton(actions.onShare) {
                        Icon(Icons.Default.Share, tr("Share journey"))
                    }
                    if (actions.onAr != null) IconButton(actions.onAr) {
                        Icon(Icons.Default.ViewInAr, tr("AR camera"))
                    }
                    if (actions.onTickets != null && rides.isNotEmpty()) IconButton(actions.onTickets) {
                        Icon(Icons.Default.ConfirmationNumber, tr("Tickets"))
                    }
                    if (actions.onMore != null) IconButton(actions.onMore) {
                        Icon(Icons.Default.MoreHoriz, tr("More"))
                    }
                }
            }
            if (onOwnTiming != null) item(key = "sender-timing") {
                app.omniroute.santiago.ui.Notice(
                    "Timed with the sender’s settings. Your walks and changes may take longer.",
                    "Plan with my settings", onOwnTiming)
            }
            item(key = "summary") {
                Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    val endPoints = listOf(from, to).filter { it.isNotBlank() }.joinToString(" → ")
                    if (endPoints.isNotEmpty()) Text(endPoints, style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold)
                    PartChain(parts)
                    val startDay = swissDate(journey.dep)
                    val endDay = swissDate(journey.arr)
                    val today = swissDate(now.toInt())
                    val date = if (startDay == endDay) dayLabel(startDay, today)
                        else dayLabel(startDay, today) + " → " + dayLabel(endDay, today)
                    val status = when {
                        ended -> tr("This journey has ended")
                        now > journey.dep && !journey.cancelled -> ""
                        else -> departureMessage(journey, now)
                    }
                    val timeOutside = if (outdoor != null) phrase("{1} min outside", (outdoor.seconds / 60).roundToInt()) else ""
                    Text(listOf(date, status, timeOutside).filter { it.isNotBlank() }.joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                    alerts.top.forEach {
                        if (it.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE) {
                            Notice(instructionText(it.text), it.severity == AlertSeverity.ALERT_SEVERITY_SEVERE)
                        } else Text(instructionText(it.text), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                    }
                }
                HorizontalDivider(color = colors.outlineVariant)
            }
            parts.forEachIndexed { i, part ->
                val transfer = transferAt[part.index]
                if (transfer != null) item(key = "change:" + part.index) {
                    TransferBlock(transfer, actions, outdoor?.beforeLeg?.get(transfer.after.index), transferMarginS)
                }
                when (part) {
                    is Part.Ride -> item(key = "ride:" + part.index) {
                        val next = rides.firstOrNull { it.index > part.index }
                        RideBlock(part, next, preview, stepFree)
                    }
                    is Part.Foot -> item(key = "walk:" + part.index) {
                        WalkBlock(part, preview,
                            start = if (i == 0) from else "",
                            end = if (i == parts.lastIndex) to else "",
                            next = parts.getOrNull(i + 1) as? Part.Ride,
                            long = journey.alertsList.any {
                                it.kind == AlertKind.ALERT_KIND_LONG_WALK && it.hasLeg() && it.leg == part.index
                            },
                            stepFree = stepFree,
                            transfer = transfer != null,
                            warnings = alerts.byWalk[part.index].orEmpty(),
                            activeStep = if (focusedLeg == part.index) focusedStep else -1,
                            wait = if (transfer == null) outdoor?.beforeLeg?.get(parts.getOrNull(i + 1)?.index) else null,
                        )
                    }
                }
            }
            if (fare != null && rides.isNotEmpty()) item(key = "fare") {
                fare()
            }
            if (journey.walkS > 0 && rides.isNotEmpty() && !journey.unknownWalk) item(key = "walking") {
                HorizontalDivider(color = colors.outlineVariant)
                Row(Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(Icons.AutoMirrored.Filled.DirectionsWalk, null, Modifier.size(18.dp), tint = colors.onSurfaceVariant)
                    val amount = duration(journey.walkS) + if (journey.walkM > 0) " (" + distance(journey.walkM) + ")" else ""
                    Text(phrase("Total walking: {1}", amount), style = MaterialTheme.typography.bodySmall,
                        color = colors.onSurfaceVariant)
                }
            }
        }
    }
    }
}
