package app.omniroute.santiago.now

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.compose.currentStateAsState
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.board.RefreshFlow
import app.omniroute.santiago.inSwitzerland
import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.readable
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.storage.SavedCard
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.ui.ActionIcon
import app.omniroute.santiago.ui.Entry
import app.omniroute.santiago.ui.Group
import app.omniroute.santiago.ui.Notice
import app.omniroute.santiago.ui.Section
import app.omniroute.santiago.ui.TopBar
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.guidanceSettings
import app.omniroute.santiago.ui.placeIcon
import app.omniroute.santiago.ui.tr
import kante.v1.ChangeLevel
import kante.v1.Journey
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import org.json.JSONArray

/** Only an explicit tap opens the shared journey, including from a written bookmark. */
@Composable
internal fun NowScreen(
    model: Planner,
    modifier: Modifier = Modifier,
    openShared: (SharedTrip) -> Unit = model::openShared,
    onBack: () -> Unit = { model.back() },
) {
    val context = LocalContext.current
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val now = journeyNow().toInt()
    val prefs = model.settings.prefs
    val library = model.library
    val following by Follow.state.collectAsStateWithLifecycle()
    val fix = model.fix
    val precise =
        context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
    val here = fix?.takeIf { precise && it.current && it.accuracy in 0f..<500f && it.point.inSwitzerland() }?.point
    val riding = following != null || (fix?.speed ?: 0f) > 5f
    val storage = remember(context) { context.getSharedPreferences("santiago.now", Context.MODE_PRIVATE) }
    var pins by
        remember(storage) {
            val list = runCatching { JSONArray(storage.getString("pins", "[]") ?: "[]") }.getOrDefault(JSONArray())
            mutableStateOf(List(list.length()) { list.optString(it) })
        }
    var all by rememberSaveable { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    var selected by remember { mutableStateOf<NowSelection?>(null) }
    var written by rememberSaveable { mutableStateOf<String?>(null) }
    val stored = library.trips.firstOrNull { it.id == written }
    val visible = lifecycle == Lifecycle.State.RESUMED && selected == null && stored == null
    val local = model.client.local
    val ready = local?.opened?.collectAsStateWithLifecycle()?.value
    val localState = local?.state?.collectAsStateWithLifecycle()?.value
    val closedReason = local?.closedReason?.collectAsStateWithLifecycle()?.value ?: LocalEngine.ClosedReason.None
    val recents = if (prefs.searchHistory) library.recents else emptyList()
    val page =
        remember(now, here, riding, library.places, recents, library.trips, pins, all) {
            nowPage(now, here, riding, library.places, recents, library.trips, pins, all)
        }
    var previous by remember(visible) { mutableStateOf(emptyList<String>()) }
    fun toggle(key: String) {
        if (key in pins && key in previous) previous = emptyList()
        pins = if (key in pins) pins - key else listOf(key) + pins
        storage.edit().putString("pins", JSONArray(pins).toString()).apply()
    }
    val targets = remember(page.targets, previous, pins) { page.targets.keepingOrder(previous, pins) }
    SideEffect { if (visible) previous = targets.map { it.key } }
    val options = remember(prefs) { prefs.options() }
    val home = library.places.firstOrNull { it.role == "home" }
    val work = library.places.firstOrNull { it.role == "work" }
    val origin = here?.let { coordinatePlace(it, "Your location") }
    val cache = remember(context) { NowCache.of(context) }
    val keepCache = prefs.searchHistory && context.hasLocation() && precise
    LaunchedEffect(keepCache) {
        if (!keepCache) cache.clear() else cache.dropExpired(now)
    }
    val online by remember(context) { networkAvailability(context) }.collectAsStateWithLifecycle(initialValue = true)
    val session = NowSession(local, ready, closedReason, revision, now, visible, online, cache, keepCache)
    @Composable
    fun Pin(key: String) {
        val pinned = key in pins
        ActionIcon(Icons.Rounded.PushPin, if (pinned) "Unpin" else "Pin", pinned) { toggle(key) }
    }
    @Composable
    fun Saved(card: Bookmark) {
        val saved = card.trip
        val trip = saved.trip
        val query = NowQuery(trip.from, trip.to, options, prefs.lessOutside, saved = trip)
        // Extending the arrival changes the polling interval, not the request or its last answer.
        val request = saved.id to query
        var result by remember(request) { mutableStateOf<SavedResult?>(null) }
        var restored by remember(request, ready, revision) { mutableStateOf(false) }
        // Show the last confirmed calls before asking the engine, even when it is still starting up.
        LaunchedEffect(request, ready, revision) {
            if (result?.card == null) result = SavedResult(library.card(saved), stale = true)
        }
        val current = result?.card
        if (current != null) {
            session.refresh(
                request,
                card.refresh,
                kind = "saved",
                load = {
                    query.refreshSaved(current, now, model.client::cachedRefresh, restored) {
                        query.loadCached(local, now)?.also { restored = true }
                    }
                },
                success = { !it.stale || it.card != current },
            ) { next, decision ->
                if (decision.store) next.persist(library, saved, current)
                result = next
            }
        }
        val whenText =
            when {
                card.arrived -> tr("Arrived")
                card.left -> phrase("Left at {1}", swissTime(saved.dep))
                card.minutes == null -> tr("Leaves at") + " " + dated(saved.dep, now)
                card.minutes == 0 -> tr("Leaves now")
                else -> phrase("Leaves in {1} min", card.minutes)
            }
        val via =
            if (trip.vias.isEmpty()) "" else " · " + tr("Via") + " " + trip.vias.joinToString(" → ") { it.place.name }
        val title = trip.from.displayName() + " → " + trip.to.displayName()
        val detail =
            if (current == null) {
                val times = swissTime(saved.dep) + " – " + swissTime(saved.arr)
                val written = trip.description?.takeIf { it.isNotBlank() } ?: times + via
                if (result == null) written else whenText + " · " + tr("Timetable") + "\n" + written
            } else {
                savedText(current, now) + via
            }
        Group {
            Entry(
                title,
                Icons.Rounded.Bookmark,
                withFreshness(detail, current?.at?.takeIf { !online || result?.stale == true }),
                onClick = { if (result == null || current != null) openShared(trip) else written = saved.id },
            ) {
                Pin(card.key)
            }
        }
    }

    Column(modifier.fillMaxSize().testTag("now")) {
        TopBar(tr("Now"), onBack) {
            ActionIcon(Icons.Rounded.Refresh, "Reload") { revision++ }
            ActionIcon(Icons.Rounded.Search, "Search places") { model.search(false) }
        }
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(bottom = 24.dp)) {
            if (page.above.isNotEmpty()) item { Section("Saved journeys") }
            items(page.above, key = { it.key }) { Saved(it) }
            item { Section("From here") }
            if (here == null) {
                item {
                    val message =
                        when {
                            context.hasLocation() && !precise -> "Your location is only approximate"
                            fix == null || !fix.current -> "No location found"
                            else -> "Waiting for a precise location…"
                        }
                    if (!context.hasLocation()) {
                        Notice(message, "Your location") { model.send(Effect.AskLocation) }
                    } else if (!precise) {
                        Notice(message, "Settings") { context.startActivity(guidanceSettings(context, false)) }
                    } else Notice(message, "Search places") { model.search(false) }
                }
            }
            items(targets, key = { it.key }) { target ->
                val to = target.place
                val label =
                    when (target.key) {
                        "home" -> tr("Home")
                        "work" -> tr("Work")
                        else -> to.displayName()
                    }
                val name = if (target.recent == null) to.displayName() else ""
                val query = origin?.let { NowQuery(it, to, options, prefs.lessOutside) }
                val cacheKey = "target:${target.key}"
                val result =
                    if (query != null) {
                        session.plan(cacheKey, query)
                    } else {
                        session.keptOnly(cacheKey, to, options, prefs.lessOutside, evening = null)
                    }
                val pick = result?.reading?.selected
                val status =
                    when {
                        query == null && pick == null -> ""
                        !online && pick == null -> tr("No connection")
                        result == null ->
                            tr(
                                if (
                                    local != null &&
                                        localState != LocalEngine.State.Open &&
                                        closedReason == LocalEngine.ClosedReason.None
                                ) {
                                    "Loading the timetable…"
                                } else {
                                    "Finding a connection…"
                                },
                            )
                        result.reading == null && result.notReady -> tr("Loading the timetable…")
                        result.reading == null ->
                            tr(result.closedReason.readable() ?: "Journeys unavailable right now.")
                        pick == null -> tr("No connection found right now")
                        else -> journeyText(pick, result, now)
                    }
                Group {
                    Entry(
                        label,
                        when (target.key) {
                            "home" -> Icons.Rounded.Home
                            "work" -> Icons.Rounded.Work
                            else -> placeIcon(to)
                        },
                        withFreshness(
                            listOf(name, status).filter { it.isNotEmpty() }.joinToString("\n"),
                            result?.staleAt,
                        ),
                        onClick = pick?.let { { selected = it } },
                    ) {
                        Pin(target.key)
                    }
                }
            }
            if (home != null && page.evening != null) {
                item(key = "last") {
                    val evening = remember(page.evening) { Evening.of(page.evening, home = true) } ?: return@item
                    val result =
                        if (origin != null) {
                            session.plan("last", NowQuery(origin, home.place, options, prefs.lessOutside, evening))
                        } else {
                            session.keptOnly("last", home.place, options, prefs.lessOutside, evening)
                        }
                    val reading = result?.reading
                    val pick = reading?.selected
                    if (pick != null) {
                        val j = pick.journey
                        val ride = j.legsList.firstOrNull { it.hasRide() }?.ride?.from?.departure ?: j.dep
                        val whenText =
                            when {
                                reading.gone -> phrase("Left at {1}", swissTime(ride))
                                reading.minutes == null -> phrase("Leave by {1}", dated(j.dep, now))
                                reading.minutes == 0 -> tr("Time to leave")
                                else -> phrase("Leave in {1} min", reading.minutes)
                            }
                        Group {
                            Entry(
                                tr("Last way home"),
                                Icons.Rounded.NightsStay,
                                withFreshness(whenText + "\n" + rideText(j, result.live), result.staleAt),
                                onClick = { selected = pick },
                            )
                        }
                    }
                }
            }
            item {
                Group {
                    if (home == null)
                        Entry(
                            tr("Set home"),
                            Icons.Rounded.Home,
                            onClick = {
                                model.search(false, role = "home")
                            },
                        )
                    if (work == null)
                        Entry(
                            tr("Set work"),
                            Icons.Rounded.Work,
                            onClick = {
                                model.search(false, role = "work")
                            },
                        )
                    Entry(tr("Departures"), Icons.Rounded.Schedule, onClick = { model.push(Panel.Nearby) })
                }
            }
            if (page.below.isNotEmpty() || page.more > 0 || all) {
                item {
                    Section("Saved journeys") {
                        if (page.more > 0 || all)
                            TextButton(onClick = { all = !all }) {
                                Text(tr(if (all) "Show fewer" else "Show all"))
                            }
                    }
                }
                items(page.below, key = { it.key }) { Saved(it) }
            }
        }
    }
    selected?.let { NowDetails(model, it) { selected = null } }
    if (stored != null) WrittenDetails(stored, openShared) { written = null }
}

internal data class NowSnapshot(val answer: NowAnswer, val at: Int, val stale: Boolean = false)

internal fun RefreshFlow.Reading.applyTo(previous: NowSnapshot?, answer: NowAnswer?, now: Int): NowSnapshot? =
    if (replace) NowSnapshot(requireNotNull(answer), now) else previous?.copy(stale = stale)

private data class Result(
    val reading: Reading?,
    val live: Boolean,
    val staleAt: Int?,
    val notReady: Boolean = false,
    val closedReason: LocalEngine.ClosedReason = LocalEngine.ClosedReason.None,
)

@Composable
private fun withFreshness(detail: String, at: Int?): String {
    if (at == null) return detail
    return phrase("Not updated · as of {1}", swissTime(at)) + "\n" + detail
}

/** A visible card owns its request. A changed address, options or evening discards its answer immediately. */
private class NowSession(
    val local: LocalEngine?,
    val opened: Int?,
    val closedReason: LocalEngine.ClosedReason,
    val revision: Int,
    val now: Int,
    val visible: Boolean,
    val online: Boolean,
    val cache: NowCache,
    val keepCache: Boolean,
) {
    @Composable
    fun <T> refresh(
        request: Any,
        interval: Int?,
        kind: String,
        kept: Boolean = false,
        load: suspend () -> T,
        success: (T) -> Boolean,
        refused: (T) -> Boolean = { false },
        publish: (T, RefreshFlow.Reading) -> Unit,
    ): Boolean {
        val flow = remember(request, revision, opened, local, keepCache) { RefreshFlow(kind) }
        var shown by remember(flow) { mutableStateOf(false) }
        // Capture the page clock and target at dispatch. A recompose can change them during a wait.
        val latestKept by rememberUpdatedState(kept)
        val latestLoad by rememberUpdatedState(load)
        val latestSuccess by rememberUpdatedState(success)
        val latestRefused by rememberUpdatedState(refused)
        val latestPublish by rememberUpdatedState(publish)
        if (visible)
            LaunchedEffect(flow, interval, online) {
                var reconnect = online
                while (true) {
                    val wait =
                        flow.view(interval, offline = !online, reconnect = reconnect)?.waitMs ?: return@LaunchedEffect
                    reconnect = false
                    delay(wait)
                    val id = flow.start() ?: return@LaunchedEffect
                    val apply = latestPublish
                    val accepted = latestSuccess
                    val terminal = latestRefused
                    try {
                        val value = latestLoad()
                        currentCoroutineContext().ensureActive()
                        val result =
                            flow.finish(
                                id,
                                success = accepted(value),
                                kept = latestKept,
                                refused = terminal(value),
                                allowStore = kind == "saved" || keepCache,
                            ) ?: return@LaunchedEffect
                        apply(value, result)
                        shown = result.replace || result.said
                    } finally {
                        flow.cancel(id)
                    }
                }
            }
        return shown
    }

    @Composable
    fun keptOnly(
        cacheKey: String,
        to: kante.v1.Place,
        options: kante.v1.PlanOptions,
        lessOutside: Boolean,
        evening: Evening?,
    ): Result? {
        if (!keepCache) return null
        val kept =
            remember(cacheKey, to, options, lessOutside, evening, keepCache) {
                cache.read(cacheKey, to, null, options, lessOutside, evening, now, keepCache)
            } ?: return null
        val reading = remember(kept.answer, now) { kept.answer.read(now) } ?: return null
        return Result(reading, kept.answer.live, kept.at)
    }

    @Composable
    fun plan(cacheKey: String, query: NowQuery): Result? {
        var anchor by remember(revision) { mutableStateOf(query.from) }
        val distance = metres(anchor.pos, query.from.pos)
        val moved = remember(distance, query.evening) { RefreshFlow("now").moved(distance, query.evening != null) }
        val from = if (moved) query.from else anchor
        SideEffect { anchor = from }
        val request = query.copy(from = from)
        var snapshot by
            remember(request, keepCache) {
                mutableStateOf(
                    cache.read(
                        cacheKey,
                        request.to,
                        request.from,
                        request.options,
                        request.lessOutside,
                        request.evening,
                        now,
                        keepCache,
                    ),
                )
            }
        var notReady by remember(request, opened, revision) { mutableStateOf(false) }
        var reason by remember(request, opened, revision) { mutableStateOf(closedReason) }
        val answer = snapshot?.answer
        val reading = remember(answer, now) { answer?.read(now) }
        val tried =
            refresh(
                request,
                reading?.refresh,
                kind = "now",
                kept = snapshot != null,
                load = { request.loadCachedOutcome(local, now) },
                success = { it is NowLoad.Ready },
                refused = { it is NowLoad.Unavailable && it.reason != LocalEngine.ClosedReason.None },
            ) { outcome, decision ->
                notReady = outcome is NowLoad.NotReady
                reason = (outcome as? NowLoad.Unavailable)?.reason ?: LocalEngine.ClosedReason.None
                val next = (outcome as? NowLoad.Ready)?.answer
                if (decision.store && next != null) cache.write(cacheKey, request, next, now, keep = true)
                snapshot = decision.applyTo(snapshot, next, now)
            }
        if (!tried && snapshot == null) return null
        val effectiveReason = if (reason != LocalEngine.ClosedReason.None) reason else closedReason
        val waiting = notReady && effectiveReason == LocalEngine.ClosedReason.None
        return Result(
            reading,
            answer?.live == true,
            snapshot?.takeIf { it.stale || !online }?.at,
            waiting,
            effectiveReason,
        )
    }
}

@Composable
private fun dated(time: Int, now: Int): String {
    val day = swissDate(time)
    val today = swissDate(now)
    return if (day == today) swissTime(time) else dayLabel(day, today) + " " + swissTime(time)
}

@Composable
private fun rideText(journey: Journey, live: Boolean): String {
    val first = journey.legsList.firstOrNull { it.hasRide() }?.ride ?: return tr("On foot")
    val delay = journey.startDelay() ?: 0
    return listOf(
            lineLabel(first.line),
            first.from.quay.stationName,
            platformName(first.from.quay),
            if (!live) tr("Timetable") else if (delay > 0) "+$delay" else "",
        )
        .filter { it.isNotEmpty() }
        .joinToString(" · ")
}

/** The countdown and clock start at boarding for a GPS bookmark. Refresh still needs the original leg indices. */
internal fun SavedCard.departureJourney(): Journey {
    if (!fromBoarding) return journey
    val first = journey.legsList.firstOrNull { it.hasRide() } ?: return journey
    return Journey.newBuilder().addLegs(first).setDep(first.ride.from.departure ?: journey.dep).build()
}

@Composable
private fun savedText(card: SavedCard, now: Int): String {
    val j = card.journey
    val start = remember(card) { card.departureJourney() }
    val said = j.said
    val skipped = said.ridesList.firstOrNull { it.board.leftOut || it.alight.leftOut }
    val arrival = said.arrive.takeIf { it > 0 } ?: j.shownArr
    val status =
        when {
            said.ridesList.any { it.cancelled } -> tr("Cancelled")
            skipped != null -> {
                val stop =
                    if (skipped.board.leftOut) j.legsList.getOrNull(skipped.firstLeg)?.ride?.from
                    else j.legsList.getOrNull(skipped.lastLeg)?.ride?.to
                tr("No longer stops at") + " " + stop?.quay?.stationName.orEmpty()
            }
            (!card.fromBoarding && said.first.level == ChangeLevel.CHANGE_LEVEL_MISSED) ||
                said.changesList.any { it.level == ChangeLevel.CHANGE_LEVEL_MISSED } -> tr("Missed connection")
            (!card.fromBoarding && said.first.level == ChangeLevel.CHANGE_LEVEL_TIGHT) ||
                said.changesList.any { it.level == ChangeLevel.CHANGE_LEVEL_TIGHT } -> tr("Tight connection")
            arrival <= now -> tr("Arrived")
            else -> departureMessage(start, now.toLong())
        }
    val times = dated(start.said.leave.takeIf { it > 0 } ?: start.dep, now) + " → " + dated(arrival, now)
    return listOf(status, times).filter { it.isNotEmpty() }.joinToString(" · ") + "\n" + rideText(j, card.live)
}

@Composable
private fun journeyText(pick: NowSelection, result: Result, now: Int): String {
    val j = pick.journey
    val minutes = result.reading?.minutes
    val text =
        when {
            j.cancelled || j.leftOut != null || j.missed -> tr("This connection is no longer available")
            minutes == null -> dated(j.dep, now)
            minutes == 0 -> tr("Leave now")
            else -> phrase("Leave in {1} min", minutes)
        }
    return text + " → " + dated(result.reading?.arrival ?: j.arr, now) + "\n" + rideText(j, result.live)
}
