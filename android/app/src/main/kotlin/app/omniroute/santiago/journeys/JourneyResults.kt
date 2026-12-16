package app.omniroute.santiago.journeys

import app.omniroute.santiago.i18n.instructionText

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import kotlinx.coroutines.delay
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.ui.currentTranslationSnapshot
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.stationWarning
import app.omniroute.santiago.ui.tr
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.PlanResponse
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import kotlin.math.roundToInt

/** The sheet owns its only scrolling container. Paging callbacks receive the cursor unchanged. */
@Composable
fun JourneyResults(
    plan: PlanResponse,
    onSelect: (Journey) -> Unit,
    modifier: Modifier = Modifier,
    selected: Journey? = null,
    onPage: ((String) -> Unit)? = null,
    loading: Boolean = false,
    lessOutside: Boolean = false,
    onLessOutside: ((Boolean) -> Unit)? = null,
    arriveBy: Boolean = false,
    onClose: (() -> Unit)? = null,
    onOnboard: (() -> Unit)? = null,
    from: String = "",
    to: String = "",
    onFilters: (() -> Unit)? = null,
    onCollapse: (() -> Unit)? = null,
    collapsed: Boolean = false,
    onExpand: (() -> Unit)? = null,
    transferMarginS: Int = 0,
    stepFree: Boolean = false,
) {
    val shelters = rememberShelters(lessOutside)
    val chosen = selected ?: remember(plan, arriveBy, lessOutside, shelters) { preferredJourney(plan, arriveBy, lessOutside) }
    val walk = if (plan.hasWalkOnly()) plan.walkOnly else null
    val rides = plan.journeysList
    val options = remember(plan, chosen) {
        when {
            walk == null -> rides
            walk.sameAs(chosen) -> listOf(walk) + rides
            else -> rides + walk
        }
    }
    val start = from.ifBlank { plan.from.name }
    val destination = to.ifBlank { plan.to.name }
    val title = listOf(start, destination).filter { it.isNotBlank() }.joinToString(" → ")
    val showTools = onLessOutside != null || onOnboard != null || walk != null && rides.isNotEmpty()
    val earlier = onPage != null && plan.earlier.isNotEmpty()
    val later = onPage != null && plan.later.isNotEmpty()
    val now = journeyNow()
    val today = swissDate(now.toInt())
    val colors = MaterialTheme.colorScheme

    // Start at a later chosen connection for an "arrive by" search. LazyColumn keeps the visible
    // option anchored by id when earlier connections are prepended, so a refresh doesn't jump.
    val index = options.indexOfFirst { it.sameAs(chosen) }
    val state = rememberLazyListState(initialFirstVisibleItemIndex = if (index > 1)
        index + (if (showTools) 1 else 0) + (if (earlier) 1 else 0) else 0)
    Column(modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = 18.dp, end = 6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).expandOnTap(collapsed, onExpand)
                .semantics(mergeDescendants = true) { heading() }) {
                Text(title.ifBlank { tr("All journeys") },
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (collapsed && chosen != null) {
                    Text(swissTime(chosen.dep) + " – " + swissTime(chosen.arr) + " · " + duration(chosen.durationS),
                        style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            if (!collapsed && onFilters != null) IconButton(onFilters) { Icon(Icons.Default.Tune, tr("How to travel")) }
            if (collapsed && onExpand != null) IconButton(onExpand) { Icon(Icons.Default.ExpandLess, tr("All journeys")) }
            if (!collapsed && onCollapse != null) IconButton(onCollapse) { Icon(Icons.Default.Map, tr("Show on map")) }
            if (onClose != null) IconButton(onClose) { Icon(Icons.Default.Close, tr("Close journey")) }
        }
        if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
        LazyColumn(state = state, modifier = Modifier.fillMaxWidth().weight(1f, fill = false).listWhenExpanded(collapsed),
            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, bottom = 22.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (showTools) item(key = "tools") {
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (onLessOutside != null) FilterChip(
                        selected = lessOutside, enabled = !loading, onClick = { onLessOutside(!lessOutside) },
                        label = { Text(tr("Less outside")) },
                        leadingIcon = { Icon(if (lessOutside) Icons.Default.Check else Icons.Default.Umbrella,
                            null, Modifier.size(17.dp)) })
                    if (walk != null && rides.isNotEmpty()) AssistChip(
                        onClick = { onSelect(walk) },
                        label = { Text(tr("On foot") + " · " + duration(walk.durationS)) },
                        leadingIcon = { Icon(Icons.AutoMirrored.Filled.DirectionsWalk, null, Modifier.size(18.dp)) })
                    if (onOnboard != null) AssistChip(onClick = onOnboard,
                        label = { Text(tr("Already on board?")) },
                        leadingIcon = { Icon(Icons.Default.Tram, null, Modifier.size(17.dp)) })
                }
            }
            if (earlier) item(key = "earlier") {
                PageButton(earlier = true, loading = loading) { onPage.invoke(plan.earlier) }
            }
            if (options.isEmpty() && !loading) item {
                Text(tr("No public transport connection found for this trip."), Modifier.padding(12.dp), color = colors.onSurfaceVariant)
            }
            itemsIndexed(options, key = { i, item ->
                if (item === walk) "walk" else "ride:" + item.id.ifBlank { item.rideKey().ifBlank { i.toString() } }
            }) { i, item ->
                val day = swissDate(item.dep)
                if (i == 0 || swissDate(options[i - 1].dep) != day) {
                    if (day != today || i > 0) {
                        Text(dayLabel(day, today), Modifier.padding(start = 6.dp, top = 6.dp, bottom = 8.dp).semantics { heading() },
                            style = MaterialTheme.typography.labelLarge, color = colors.onSurfaceVariant)
                    }
                }
                JourneyOption(item, item.sameAs(chosen), lessOutside, shelters, now, transferMarginS, stepFree) { onSelect(item) }
            }
            if (later) item(key = "later") {
                PageButton(earlier = false, loading = loading) { onPage.invoke(plan.later) }
            }
        }
    }
}

@Composable
internal fun dayLabel(day: LocalDate, today: LocalDate): String {
    return when (day) {
        today -> tr("Today")
        today.plusDays(1) -> tr("Tomorrow")
        else -> day.format(DateTimeFormatter.ofPattern(if (day.year == today.year) "EEE d MMM" else "EEE d MMM yyyy",
            java.util.Locale.forLanguageTag(languageTagOf(currentTranslationSnapshot().language))))
    }
}

@Composable
private fun PageButton(earlier: Boolean, loading: Boolean, onClick: () -> Unit) {
    TextButton(onClick, modifier = Modifier.fillMaxWidth(), enabled = !loading) {
        Icon(if (earlier) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown, null)
        Spacer(Modifier.width(4.dp))
        Text(tr(if (earlier) "Earlier" else "Later"))
    }
}

@Composable
internal fun departureMessage(journey: Journey, now: Long): String {
    val leg = journey.legsList.firstOrNull() ?: return ""
    if (journey.cancelled) return tr("Cancelled")
    if (leg.hasRide() && leg.ride.onboard) return tr("On board")
    if (leg.hasWalk() && leg.walk.directionsUnavailable) return ""
    val walk = leg.hasWalk()
    val departure = if (leg.hasRide()) leg.ride.from.departure ?: journey.dep else journey.dep
    val seconds = departure - now
    return when {
        seconds < -45 -> phrase("Left {1} ago", duration((-seconds).toInt()))
        seconds < 60 -> tr(if (walk) "Leave now" else "Leaves now")
        seconds < 3600 -> phrase(if (walk) "Leave in {1} min" else "Leaves in {1} min", seconds / 60)
        else -> ""
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun JourneyOption(
    journey: Journey, shown: Boolean, lessOutside: Boolean, shelters: Map<String, Shelter>?, now: Long,
    transferMarginS: Int, stepFree: Boolean, onClick: () -> Unit,
) {
    val parts = remember(journey) { journey.parts() }
    val rides = remember(parts) { parts.filterIsInstance<Part.Ride>() }
    val first = rides.firstOrNull()
    val changes = remember(parts) { transfers(parts) }
    val outside = remember(journey, lessOutside, shelters) { journeyExposure(journey, lessOutside, shelters) }
    val colors = MaterialTheme.colorScheme
    val active = departureMessage(journey, now)
    val delay = first?.from?.delay(true)
    val warning = when {
        journey.missed || changes.any { it.missed } -> tr("Missed")
        changes.any { !it.missingPath && it.spare < maxOf(120, transferMarginS) } ||
            journey.alertsList.any { it.kind == AlertKind.ALERT_KIND_TIGHT_CHANGE } -> tr("Tight")
        else -> ""
    }
    val alert = remember(journey) { journey.rowAlert(first?.index) }
    val access = remember(parts, stepFree) { if (stepFree) parts.accessNotice() else null }

    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = if (shown) colors.surface else colors.surfaceContainerLow,
        border = if (shown) BorderStroke(2.dp, colors.primary) else BorderStroke(1.dp, colors.outlineVariant),
        modifier = Modifier.fillMaxWidth().semantics { selected = shown },
    ) {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PartChain(parts, Modifier.weight(1f))
                Text(duration(journey.arr - journey.dep), fontWeight = FontWeight.Bold,
                    style = MaterialTheme.typography.bodyMedium, color = colors.onSurface)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                val time = MaterialTheme.typography.titleMedium.copy(
                    fontSize = 20.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")
                Text(swissTime(journey.dep), style = time, maxLines = 1)
                RouteBar(journey, rides, outside, Modifier.weight(1f))
                Text(swissTime(journey.arr), style = time, maxLines = 1)
                val nights = swissDate(journey.arr).toEpochDay() - swissDate(journey.dep).toEpochDay()
                if (nights > 0) Text("+$nights", style = MaterialTheme.typography.labelMedium)
            }
            FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(9.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (first != null) PlatformBadge(first.from)
                val style = MaterialTheme.typography.bodySmall
                if (active.isNotEmpty()) {
                    val late = delay != null && delay > 0 && now <= journey.dep + 45 && !journey.cancelled
                    val color = when {
                        journey.cancelled || late -> colors.error
                        now > journey.dep + 45 -> colors.onSurfaceVariant
                        delay != null -> liveColor
                        else -> colors.onSurface
                    }
                    Text(if (late) "$active +$delay min" else active, style = style, color = color, fontWeight = FontWeight.SemiBold)
                }
                if (first == null) {
                    Text(distance(journey.walkM) + " · " + tr("Walking directions"), style = style,
                        color = colors.onSurfaceVariant)
                } else {
                    val status = if (warning.isEmpty()) "" else "$warning · "
                    val gap = changes.minOfOrNull { it.gap }?.let {
                        if (it <= 0 || changes.any { c -> c.spare < 0 }) "" else
                            " · " + (if (changes.size > 1) "≥ " else "") + exactDuration(it)
                    }.orEmpty()
                    Text(status + changeLabel(rides.size - 1) + gap, style = style,
                        color = if (warning.isEmpty()) colors.onSurfaceVariant else warningColor,
                        fontWeight = if (warning.isEmpty()) FontWeight.Normal else FontWeight.Bold)
                }
            }
            if (journey.longWalk) Notice(tr("Longer than your maximum walk"))
            if (alert != null) Notice(instructionText(alert.text), alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE)
            if (access != null && !(access.issue.uncertain && alert?.stationWarning == true)) {
                val message = listOf(tr(access.issue.message), access.stop).filter { it.isNotBlank() }.joinToString(" · ")
                Notice(message, severe = access.issue.severe)
            }
            if (outside != null) Row(verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Icon(Icons.Default.Umbrella, null, Modifier.size(15.dp), tint = colors.primary)
                Text(phrase("{1} min outside", (outside.seconds / 60).roundToInt()),
                    color = colors.primary, style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

/** The shelter table while less outside is on, or null until it is read. Asks for it, and after a failed
 * read asks again once the cooldown is over, so a cold restored journey gets its roofs once they come. */
@Composable
internal fun rememberShelters(lessOutside: Boolean): Map<String, Shelter>? {
    val load by JourneyData.shelterLoad.collectAsState()
    LaunchedEffect(lessOutside, load) {
        if (!lessOutside) return@LaunchedEffect
        (load as? ShelterLoad.Failed)?.let { delay(maxOf(0L, it.retryAt - JourneyData.clock())) }
        JourneyData.ensureShelters()
    }
    return if (lessOutside) (load as? ShelterLoad.Ready)?.shelters else null
}

/** Minutes outside to show, or null when they are not known: never every minute counted as open. */
internal fun journeyExposure(journey: Journey, lessOutside: Boolean, shelters: Map<String, Shelter>?): Exposure? =
    if (lessOutside && shelters != null && !journey.unknownWalk) exposure(journey, shelters) else null
