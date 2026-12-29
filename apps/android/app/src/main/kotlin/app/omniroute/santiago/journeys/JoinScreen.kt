package app.omniroute.santiago.journeys

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.omniroute.santiago.Planner
import app.omniroute.santiago.TIMETABLE_LATER
import app.omniroute.santiago.asPlace
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.NOT_READY
import app.omniroute.santiago.map.findStops
import app.omniroute.santiago.readable
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.search.parseCoordinate
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.PlaceRow as StartRow
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.tr
import java.io.IOException
import kante.v1.Journey
import kante.v1.Place
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/** An ephemeral selection above the original details. Keep it out of the query, history and network retries. */
internal class JoinPreview(val friend: Journey, val option: JoinOption, val from: Place, val to: Place) {
    val journey
        get() = option.journey

    // Two routes can have the same boarding calls and different private walks.
    var startedAtMs by mutableStateOf<Long?>(null)

    fun guiding(follow: FollowState?) = follow != null && startedAtMs == follow.startedAtMs

    fun shown(follow: FollowState?) = follow?.takeIf { guiding(it) }?.engineJourney ?: journey

    fun label(follow: FollowState?): JoinOption? {
        if (follow == null || !guiding(follow)) return option
        val live = follow.engineJourney
        val meeting =
            option.meeting?.let {
                // The solo comparison was calculated for the original departure only.
                val extra = if (live.dep == journey.dep) it.extraS else 0
                it.call.meeting(live, extra) ?: return null
            }
        val checked = follow.liveAtMs != null && !follow.liveStale && !follow.offline
        return option.copy(journey = live, meeting = meeting, checked = checked).takeIf { it.runs }
    }
}

/** Matching ride calls alone would also pick a friend's journey with a different walk to the same train. */
internal fun Journey.sameGuidedRoute(other: Journey?): Boolean {
    if (this === other) return true
    if (other == null || !sameAs(other)) return false
    fun Journey.start() = legsList.firstOrNull()?.takeIf { it.hasWalk() }?.walk?.from?.pos
    fun Journey.end() = legsList.lastOrNull()?.takeIf { it.hasWalk() }?.walk?.to?.pos
    return start() == other.start() && end() == other.end()
}

internal fun Planner.showJoinPreview(preview: JoinPreview) {
    joinPreview = preview
    highlightedLeg = null
    expand()
    move(fit = true)
}

internal fun Planner.closeJoinPreview() {
    joinPreview = null
    highlightedLeg = null
    move(fit = true)
}

@Composable
internal fun rememberJoinTrip(
    model: Planner,
    journey: Journey,
    from: Place?,
    to: Place?,
    enabled: Boolean,
): (() -> Unit)? {
    if (!enabled || journey.viaCount > 0) return null
    val destination =
        to
            ?: journey.legsList.lastOrNull()?.let { leg ->
                when {
                    leg.hasRide() -> leg.ride.to.quay.asPlace()
                    leg.walk.to.hasPos() -> coordinatePlace(leg.walk.to.pos, leg.walk.to.name)
                    else -> null
                }
            }
            ?: return null
    var friend by remember(journey.id, from, destination) { mutableStateOf<Journey?>(null) }
    friend?.let { JoinSheet(model, it, from, destination) { friend = null } }
    return { friend = journey }
}

@Composable
private fun JoinSheet(model: Planner, friend: Journey, from: Place?, to: Place, close: () -> Unit) {
    val kj = kjColors()
    val context = LocalContext.current
    val prefs = model.settings.prefs
    val here =
        model.fix?.takeIf { it.current && context.hasLocation() }?.let { coordinatePlace(it.point, "Your location") }
    var start by remember {
        mutableStateOf(here?.takeIf { from == null || !from.hasPos() || metres(it.pos, from.pos) > 500 })
    }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(
            modifier = Modifier.widthIn(max = 620.dp).fillMaxWidth().fillMaxHeight(.92f).imePadding(),
            color = kj.surface,
            contentColor = kj.ink,
            shape = RoundedCornerShape(24.dp),
        ) {
            val origin = start
            if (origin == null) {
                JoinStart(model, here, close) { start = it }
            } else
                key(origin) {
                    val local = model.client.sides?.local
                    val localState = local?.state?.collectAsStateWithLifecycle()?.value
                    var attempt by remember { mutableIntStateOf(0) }
                    var options by remember(attempt) { mutableStateOf<List<JoinOption>?>(null) }
                    var errorText by remember(attempt) { mutableStateOf<String?>(null) }
                    var loadingTimetable by remember(attempt) { mutableStateOf(false) }
                    val list = rememberLazyListState()
                    var more by remember { mutableStateOf(false) }
                    LaunchedEffect(localState, errorText) {
                        if (errorText == TIMETABLE_LATER && localState == LocalEngine.State.Open) attempt++
                    }
                    LaunchedEffect(attempt) {
                        try {
                            if (local == null) throw IOException()
                            var openWaits = 0
                            var footpathRetries = 0
                            while (true) {
                                if (!local.isReady) {
                                    val reason = local.closedReason.value
                                    if (reason != LocalEngine.ClosedReason.None) {
                                        throw KanteException(14, "", closedReason = reason)
                                    }
                                    loadingTimetable = true
                                    if (openWaits++ >= 1) throw KanteException(NOT_READY, "")
                                    local.again()
                                    val changed =
                                        withTimeoutOrNull(20_000L) {
                                            combine(local.state, local.closedReason) { state, why -> state to why }
                                                .first { (state, why) ->
                                                    state == LocalEngine.State.Open ||
                                                        why != LocalEngine.ClosedReason.None
                                                }
                                        } ?: throw KanteException(NOT_READY, "")
                                    if (changed.second != LocalEngine.ClosedReason.None) {
                                        throw KanteException(14, "", closedReason = changed.second)
                                    }
                                }
                                try {
                                    options =
                                        JoinPlanner(local::ask)
                                            .routes(friend, origin, to, prefs.options(), prefs.lessOutside)
                                    break
                                } catch (e: KanteException) {
                                    if (!e.notReady) throw e
                                    val reason = local.closedReason.value
                                    if (reason != LocalEngine.ClosedReason.None) {
                                        throw KanteException(14, "", closedReason = reason)
                                    }
                                    loadingTimetable = true
                                    if (local.state.value == LocalEngine.State.Open) {
                                        if (footpathRetries++ >= 6) throw e
                                        delay(2_500L)
                                    } else if (openWaits >= 1) {
                                        throw e
                                    }
                                }
                            }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            val kante = e as? KanteException
                            errorText =
                                when {
                                    kante?.notReady == true -> kante.readable()
                                    kante?.closedReason?.readable() != null -> kante.closedReason.readable()
                                    else -> local?.closedReason?.value?.readable() ?: "Journeys unavailable right now."
                                }
                        }
                    }
                    val rows = options
                    val visible = rows.orEmpty().filter { more || it.offered }
                    val first = minOf(friend.dep, visible.minOfOrNull { it.journey.dep } ?: friend.dep)
                    val last = visible.mapNotNull { it.meeting?.until }.maxOrNull() ?: friend.arr
                    LazyColumn(
                        state = list,
                        contentPadding = PaddingValues(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        item {
                            JoinHeader(close)
                            KjPillButton(onClick = { start = null }, modifier = Modifier.fillMaxWidth()) {
                                Text(origin.displayName() + " → " + to.displayName(), Modifier.weight(1f))
                                Icon(Icons.Rounded.Edit, tr("Change"), Modifier.size(18.dp))
                            }
                        }
                        when {
                            errorText != null ->
                                item {
                                    KjNoticeBanner(tr(errorText!!))
                                    KjPillButton(onClick = { attempt++ }, modifier = Modifier.padding(top = 8.dp)) {
                                        Text(tr("Try again"))
                                    }
                                }
                            rows == null ->
                                item {
                                    Text(tr(if (loadingTimetable) "Loading the timetable…" else "Searching…"))
                                    LinearProgressIndicator(
                                        Modifier.fillMaxWidth().padding(top = 8.dp),
                                        color = kj.accentInk,
                                    )
                                }
                            rows.none { it.meeting != null } ->
                                item {
                                    KjNoticeBanner(tr("You can’t catch their trains from here"))
                                    if (rows.isEmpty()) Text(tr("No public transport connection found for this trip."))
                                }
                        }
                        items(visible) { row ->
                            JoinRow(row, friend.dep, first, last) {
                                close()
                                model.showJoinPreview(JoinPreview(friend, row, origin, to))
                            }
                        }
                        if (visible.size < rows.orEmpty().size)
                            item {
                                KjPillButton(onClick = { more = true }, modifier = Modifier.fillMaxWidth()) {
                                    Text(tr("More ways to meet"))
                                }
                            }
                    }
                }
        }
    }
}

@Composable
private fun JoinHeader(close: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            tr("Join this trip"),
            Modifier.weight(1f).semantics { heading() },
            fontWeight = FontWeight.Bold,
            fontSize = 20.sp,
        )
        KjRoundButton(close, tr("Close"), KIcons.Close)
    }
}

/** Search only the packaged stop and place indices. No query or location goes to Search. */
@Composable
private fun JoinStart(model: Planner, here: Place?, close: () -> Unit, choose: (Place) -> Unit) {
    val context = LocalContext.current
    var text by remember { mutableStateOf("") }
    val query = text.trim()
    val center = remember { here?.pos ?: model.center }
    var matches by remember(query) { mutableStateOf<List<Place>?>(null) }
    LaunchedEffect(query) {
        if (query.isBlank()) return@LaunchedEffect
        delay(180)
        matches =
            parseCoordinate(query)?.let { listOf(it) }
                ?: run {
                    val stops = findStops(context, query, center)
                    val places =
                        try {
                            searchCommunity(context, query, center)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            emptyList()
                        }
                    (stops + places).filter { it.hasPos() }
                }
    }
    LazyColumn(contentPadding = PaddingValues(16.dp)) {
        item {
            JoinHeader(close)
            OutlinedTextField(
                value = text,
                onValueChange = { text = it.take(200) },
                modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp),
                label = { Text(tr("Where do you start?")) },
                singleLine = true,
                shape = RoundedCornerShape(16.dp),
            )
        }
        if (query.isBlank()) {
            if (here != null) item { StartRow(here, { choose(here) }) }
            items(model.library.places.filter { it.place.hasPos() }) {
                StartRow(it.place, { choose(it.place) }, alias = it.label)
            }
        } else {
            val found = matches
            if (found.isNullOrEmpty()) item { Text(if (found == null) tr("Searching…") else tr("No results")) }
            items(found.orEmpty()) { place -> StartRow(place, { choose(place) }) }
        }
    }
}

@Composable
private fun JoinRow(row: JoinOption, theirs: Int, first: Int, last: Int, open: () -> Unit) {
    val kj = kjColors()
    val j = row.journey
    Surface(
        onClick = open,
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = kj.card,
        contentColor = kj.ink,
        border = BorderStroke(1.dp, kj.line),
    ) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    swissTime(j.dep) + " – " + swissTime(j.shownArr) + "  ·  " + shownDuration(j.dep, j.shownArr),
                    Modifier.weight(1f),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.Bold,
                )
                Icon(KIcons.Right, null, Modifier.size(18.dp), tint = kj.ink2)
            }
            PartChain(remember(j) { j.parts() })
            row.meeting?.let { meeting ->
                // The same time scale across all visible choices, with their journey above ours.
                Canvas(Modifier.fillMaxWidth().height(22.dp).padding(horizontal = 6.dp)) {
                    fun x(time: Int) = size.width * (time - first) / (last - first).coerceAtLeast(1)
                    val end = x(meeting.until)
                    val at = x(meeting.at)
                    val top = size.height * .25f
                    val bottom = size.height * .75f
                    val width = 3.dp.toPx()
                    drawLine(
                        kj.ink2,
                        Offset(x(theirs), top),
                        Offset(end, top),
                        width,
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(width * 2, width)),
                    )
                    drawLine(kj.accentInk, Offset(x(j.dep), bottom), Offset(end, bottom), width, StrokeCap.Round)
                    drawLine(kj.accentInk, Offset(at, top), Offset(at, bottom), width)
                    drawCircle(kj.accentInk, 5.dp.toPx(), Offset(at, top))
                    drawCircle(kj.brand, 3.dp.toPx(), Offset(at, top))
                }
            }
            JoinMeetingLabel(row)
        }
    }
}

@Composable
internal fun JoinMeetingLabel(row: JoinOption) {
    val kj = kjColors()
    val meeting = row.meeting
    if (meeting == null) Text(tr("Travel alone"), fontWeight = FontWeight.SemiBold)
    else {
        Text(tr("Together from") + " " + meeting.stop + " · " + swissTime(meeting.at), fontWeight = FontWeight.SemiBold)
        val extra = if (meeting.extraS >= 60) " · +" + duration(meeting.extraS) else ""
        Text(duration(meeting.togetherS) + " " + tr("together") + extra, color = kj.ink2, fontSize = 14.sp)
    }
    if (!row.checked) Text(tr("Live times unavailable"), color = kj.warn, fontSize = 14.sp)
}
