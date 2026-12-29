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
import app.omniroute.santiago.inSwitzerland
import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.sharing.SharedTrip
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
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray

/** Reading cards never runs the planner. Only a tap on a restored bookmark opens its shared journey. */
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
    fun toggle(key: String) {
        pins = if (key in pins) pins - key else listOf(key) + pins
        storage.edit().putString("pins", JSONArray(pins).toString()).apply()
    }
    var all by rememberSaveable { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    var selected by remember { mutableStateOf<NowSelection?>(null) }
    var written by rememberSaveable { mutableStateOf<String?>(null) }
    val stored = library.trips.firstOrNull { it.id == written }
    val visible = lifecycle == Lifecycle.State.RESUMED && selected == null && stored == null
    val local = model.client.sides?.local
    val ready = local?.opened?.collectAsStateWithLifecycle()?.value
    val timetable = remember(local) { local?.let { NowTimetable(it.state, it::prepare) } }
    val recents = if (prefs.searchHistory) library.recents else emptyList()
    val page =
        remember(now, here, riding, library.places, recents, library.trips, pins, all) {
            nowPage(now, here, riding, library.places, recents, library.trips, pins, all)
        }
    val options = remember(prefs) { prefs.options() }
    val home = library.places.firstOrNull { it.role == "home" }
    val work = library.places.firstOrNull { it.role == "work" }
    val origin = here?.let { coordinatePlace(it, "Your location") }
    val session = NowSession(local, timetable, ready, revision, now, visible)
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
        val result = session.plan(query, card.refresh)
        val pick = result?.reading?.selected
        val whenText =
            when {
                card.arrived -> tr("Arrived")
                card.left -> phrase("Left at {1}", swissTime(saved.dep))
                card.minutes == null -> tr("Leaves at") + " " + dated(saved.dep, now)
                card.minutes == 0 -> tr("Leaves now")
                else -> phrase("Leaves in {1} min", card.minutes)
            }
        val via =
            if (trip.vias.isEmpty()) ""
            else " · " + tr("Via") + " " + trip.vias.joinToString(" → ") { it.place.name }
        val title = trip.from.displayName() + " → " + trip.to.displayName()
        val detail =
            if (pick == null) {
                val times = swissTime(saved.dep) + " – " + swissTime(saved.arr)
                whenText + " · " + times + via + "\n" + tr("Timetable")
            } else {
                journeyText(pick, result, now) + via
            }
        Group {
            Entry(
                title,
                Icons.Rounded.Bookmark,
                result.withFreshness(detail),
                onClick = { if (pick != null) openShared(pick.trip) else written = saved.id },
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
            items(page.targets, key = { it.key }) { target ->
                val to = target.place
                val label =
                    when (target.key) {
                        "home" -> tr("Home")
                        "work" -> tr("Work")
                        else -> to.displayName()
                    }
                val name = if (target.recent == null) to.displayName() else ""
                val query = origin?.let { NowQuery(it, to, options, prefs.lessOutside) }
                val result = query?.let { session.plan(it) }
                val pick = result?.reading?.selected
                val status =
                    when {
                        query == null -> ""
                        result == null -> tr("Finding a connection…")
                        result.reading == null -> tr("Journeys unavailable right now.")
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
                        result.withFreshness(listOf(name, status).filter { it.isNotEmpty() }.joinToString("\n")),
                        onClick = pick?.let { { selected = it } },
                    ) {
                        Pin(target.key)
                    }
                }
            }
            if (home != null && origin != null && page.evening != null) {
                item(key = "last") {
                    val evening = remember(page.evening) { Evening.of(page.evening, home = true) } ?: return@item
                    val query = NowQuery(origin, home.place, options, prefs.lessOutside, evening)
                    val result = session.plan(query)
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
                                result.withFreshness(whenText + "\n" + rideText(j, result.live)),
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
    if (stored != null) WrittenDetails(stored) { written = null }
}

/** An empty Prepare can reopen the retained timetable without asking for any files or revealing a place. */
internal class NowTimetable(
    private val state: StateFlow<LocalEngine.State>,
    private val prepare: (ByteArray, Boolean) -> Unit,
) {
    private val waking = Mutex()

    suspend fun ready(): Boolean {
        if (state.value != LocalEngine.State.Asleep) return state.value == LocalEngine.State.Open
        // Several visible cards can be due together. If the timetable is gone, the engine stays asleep.
        return withTimeoutOrNull(8_000) {
            waking.withLock {
                if (state.value == LocalEngine.State.Asleep) prepare(byteArrayOf(), true)
                state.first { it != LocalEngine.State.Asleep }
            }
        } == LocalEngine.State.Open
    }
}

internal data class NowSnapshot(val answer: NowAnswer, val at: Int, val stale: Boolean = false)

/** A successful empty plan supersedes the previous one. Only a failed request keeps it. */
internal fun NowQuery.refreshed(previous: NowSnapshot?, answer: NowAnswer?, now: Int): NowSnapshot? =
    if (answer != null) NowSnapshot(answer, now)
    else previous?.takeIf { it.answer.query == this }?.copy(stale = true)

private data class Result(val reading: Reading?, val live: Boolean, val staleAt: Int?)

@Composable
private fun Result?.withFreshness(detail: String): String {
    val at = this?.staleAt ?: return detail
    return phrase("Not updated · as of {1}", swissTime(at)) + "\n" + detail
}

/** A visible card owns its request. A changed address, options or evening discards its answer immediately. */
private class NowSession(
    val local: LocalEngine?,
    val timetable: NowTimetable?,
    val opened: Int?,
    val revision: Int,
    val now: Int,
    val visible: Boolean,
) {
    @Composable
    fun plan(query: NowQuery, savedRefresh: Int? = null): Result? {
        var anchor by remember(revision, query.saved) { mutableStateOf(query.from) }
        val distance = metres(anchor.pos, query.from.pos)
        val threshold = if (query.evening == null) 200 else 500
        val from = if (distance >= threshold) query.from else anchor
        SideEffect { anchor = from }
        val request = query.copy(from = from)
        var snapshot by remember(request) { mutableStateOf<NowSnapshot?>(null) }
        var tried by remember(request, revision, opened) { mutableStateOf<Int?>(null) }
        val answer = snapshot?.answer
        val reading = remember(answer, now) { answer?.read(now) }
        val interval = savedRefresh ?: reading?.refresh ?: 60
        val due = tried?.let { interval > 0 && kotlin.math.abs(now - it) >= interval } ?: true
        if (visible && due) {
            LaunchedEffect(local, opened, request, revision) {
                val next = if (timetable?.ready() == true) request.loadCached(local, now) else null
                snapshot = request.refreshed(snapshot, next, now)
                tried = now
            }
        }
        if (tried == null && snapshot == null) return null
        return Result(reading, answer?.live == true, snapshot?.takeIf { it.stale }?.at)
    }
}

@Composable
private fun dated(time: Int, now: Int): String {
    val day = swissDate(time)
    val today = swissDate(now)
    return if (day == today) swissTime(time) else dayLabel(day, today) + " " + swissTime(time)
}

@Composable
private fun rideText(journey: kante.v1.Journey, live: Boolean): String {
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

@Composable
private fun journeyText(pick: NowSelection, result: Result, now: Int): String {
    val j = pick.journey
    val minutes = result.reading?.minutes
    val text =
        when {
            j.cancelled || j.leftOut != null || j.missed -> tr("This connection is no longer available")
            pick.query.saved != null && j.arr <= now -> tr("Arrived")
            pick.query.saved != null -> {
                val status = departureMessage(j, now.toLong())
                listOf(status, dated(j.dep, now)).filter { it.isNotEmpty() }.joinToString(" · ")
            }
            minutes == null -> dated(j.dep, now)
            minutes == 0 -> tr("Leave now")
            else -> phrase("Leave in {1} min", minutes)
        }
    return text + " → " + dated(result.reading?.arrival ?: j.arr, now) + "\n" + rideText(j, result.live)
}
