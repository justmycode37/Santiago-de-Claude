package app.omniroute.santiago.sports

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.map.findStops
import app.omniroute.santiago.map.nearestStops
import app.omniroute.santiago.ui.tr
import java.io.IOException
import java.time.LocalDate
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

@Composable
internal fun SkiDayScreen(
    c: SportsController,
    info: AreaInfo,
    area: Area,
    host: SkiDayHost,
    draft: SkiDayDraft,
    nearby: Coord?,
    onWeb: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier,
) {
    val context = LocalContext.current.applicationContext
    val palette = rememberSportsPalette()
    var editing by remember(area) { mutableStateOf(false) }
    BackHandler(editing) { editing = false }
    var retry by remember(area) { mutableIntStateOf(0) }
    var valleys by remember(area) { mutableStateOf<SkiValleys?>(null) }
    LaunchedEffect(area) { valleys = measureValleys(context, area) }

    // Selecting another result or asking about lifts doesn't repeat the journey queries.
    val query = draft.copy(selected = null, checkLifts = false)
    var comparison by
        remember(valleys, query, host.options, host.lessOutside, retry) {
            mutableStateOf<DayComparison?>(null)
        }
    LaunchedEffect(valleys, query, host.options, host.lessOutside, retry) {
        val measured = valleys ?: return@LaunchedEffect
        if (query.from == null || measured.reach.length() == 0) return@LaunchedEffect
        comparison = withContext(Dispatchers.Default) { compareValleys(context, host, area, measured, query) }
    }
    var status by remember(area) { mutableStateOf<LiftStatus?>(null) }
    var checked by remember(area) { mutableStateOf(false) }
    LaunchedEffect(area, draft.checkLifts) {
        if (!draft.checkLifts || c.liftStatusOn) return@LaunchedEffect
        try {
            status = c.checkDayLifts(info, area)
        } catch (_: IOException) {
            status = null
        }
        checked = true
    }
    val reports = c.status ?: status
    val open = remember(reports, draft.day) { reports?.today(draft.day, skiNow()).orEmpty() }
    val choices = remember(comparison, open) { comparison?.rank(open).orEmpty() }
    val chosen = choices.firstOrNull { it.lift == draft.selected } ?: choices.firstOrNull()

    Column(modifier) {
        SportsHeaderBar(
            title = tr("Ski day"),
            subtitle = info.shortName,
            onBack = { if (editing) editing = false else c.back() },
            onWeb = onWeb,
            onClose = onClose,
        )
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) content@{
            if (editing || draft.from == null) {
                DayStart(nearby) {
                    c.skiDay = draft.startAtStation(it, c.privateArea)
                    editing = false
                }
                return@content
            }
            TextButton(onClick = { editing = true }) { Text(tr("From") + " · " + draft.from.name) }
            DayTime(draft) { c.skiDay = it }
            HorizontalDivider(color = palette.hair)
            when {
                valleys?.reach?.length() == 0 || comparison?.noValley == true ->
                    Text(tr("No valley station is known here."))
                comparison == null -> Text(tr("Comparing the valley stations…"))
                chosen == null -> {
                    if (comparison?.partial == true) {
                        Text(tr("Could not be looked up right now."))
                        TextButton(onClick = { retry++ }) { Text(tr("Try again")) }
                    } else if (draft.soonest) {
                        Text(tr("No way there by public transport today."))
                    } else {
                        Text(tr("You cannot be there by then. Try a later time."))
                        if (draft.day == skiNow().toLocalDate()) {
                            TextButton(onClick = { c.skiDay = draft.copy(soonest = true, selected = null) }) {
                                Text(tr("Plan from now"))
                            }
                        }
                    }
                }
                else -> {
                    Text(
                        tr(if (chosen == choices.first()) "Best station to go to" else "Go to"),
                        color = palette.barSecondary,
                    )
                    StationSummary(chosen, reports)
                    SportsActionPill(
                        label = tr("Show the journey"),
                        glyphPath = SportsGlyphs.Train,
                        onClick = { host.open(chosen.trip) },
                        primary = true,
                    )
                    HomeRow(host, draft.day, chosen)
                    if (comparison?.partial == true)
                        Text(tr("Not every station could be compared."), color = palette.warn)
                }
            }
            HorizontalDivider(color = palette.hair)
            when {
                c.privateArea -> Unit
                draft.day != skiNow().toLocalDate() -> Text(tr("Which lifts will be open is not known yet"))
                !c.liftStatusOn && !draft.checkLifts -> {
                    TextButton(onClick = { c.skiDay = draft.copy(checkLifts = true) }) {
                        Text(tr("Check which lifts are open"))
                    }
                    Text(tr("Asks liftradar.eu."), color = palette.barSecondary)
                }
                c.statusLoading || (!c.liftStatusOn && !checked) -> Text(tr("Looking it up…"))
                open.none { it != null } -> Text(tr("Which lifts are open is not known here"))
                else -> LiftReports(area, open, reports)
            }
            if (choices.size > 1) {
                HorizontalDivider(color = palette.hair)
                Text(tr("Other stations"), fontWeight = FontWeight.SemiBold)
                for (choice in choices) {
                    if (chosen == choice) continue
                    TextButton(onClick = { c.skiDay = draft.copy(selected = choice.lift) }) {
                        Column(Modifier.fillMaxWidth()) { StationSummary(choice, reports) }
                    }
                }
            }
        }
    }
}

@Composable
private fun DayStart(nearby: Coord?, choose: (Place) -> Unit) {
    val context = LocalContext.current.applicationContext
    var query by remember { mutableStateOf("") }
    // A map fix is only a hint for the bundled stop index. A trip starts at the station the user selects.
    val near = remember(nearby != null) { nearby }
    var stops by remember(query, near) { mutableStateOf<List<Place>?>(null) }
    LaunchedEffect(query, near) {
        stops =
            when {
                query.isNotBlank() -> {
                    delay(180)
                    findStops(context, query.trim(), near)
                }
                near != null -> nearestStops(context, near)
                else -> emptyList()
            }
    }
    Text(tr("Enter where you start from."))
    SearchField(value = query, onChange = { query = it }, placeholder = tr("Where from?"))
    if (query.isNotBlank() && stops?.isEmpty() == true) Text(tr("No place by that name."))
    for (stop in stops.orEmpty()) {
        TextButton(onClick = { choose(stop) }) { Text(stop.name) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DayTime(draft: SkiDayDraft, update: (SkiDayDraft) -> Unit) {
    val context = LocalContext.current
    var dialog by remember { mutableStateOf<android.app.Dialog?>(null) }
    DisposableEffect(context) { onDispose { dialog?.dismiss() } }
    val day = draft.day
    val time = draft.time
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        TextButton(
            onClick = {
                dialog =
                    DatePickerDialog(
                            context,
                            { _, y, m, d ->
                                update(draft.copy(day = LocalDate.of(y, m + 1, d), selected = null, soonest = false))
                            },
                            day.year,
                            day.monthValue - 1,
                            day.dayOfMonth,
                        )
                        .also { it.show() }
            },
        ) {
            Text(tr("Day") + " · " + day.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)))
        }
        TextButton(
            onClick = {
                dialog =
                    TimePickerDialog(
                            context,
                            { _, h, m ->
                                update(draft.copy(time = LocalTime.of(h, m), selected = null, soonest = false))
                            },
                            time.hour,
                            time.minute,
                            true,
                        )
                        .also { it.show() }
            },
        ) {
            Text(if (draft.soonest) tr("Plan from now") else tr("At the lift by") + " · " + time)
        }
    }
}

@Composable
private fun StationSummary(choice: DayChoice, reports: LiftStatus?) {
    val changes = choice.trip.journey.transfers
    val template =
        when {
            choice.walk -> "Leave {1} · at the lift {2} · on foot"
            changes == 0 -> "Leave {1} · at the lift {2} · direct"
            changes == 1 -> "Leave {1} · at the lift {2} · {3} change"
            else -> "Leave {1} · at the lift {2} · {3} changes"
        }
    Text(
        choice.trip.to.name + " · " + SportsText.distance(choice.km * 1000) + " " + tr("of runs"),
        fontWeight = FontWeight.SemiBold,
    )
    Text(
        tr(template)
            .replace("{1}", swissTime(choice.leave))
            .replace("{2}", swissTime(choice.arrive))
            .replace("{3}", changes.toString()),
    )
    if (choice.shut) {
        val time = parseInstant(reports?.reports?.getOrNull(choice.lift))
        Text(
            tr("Closed as of {1}.").replace("{1}", swissTime(time?.let { (it / 1000).toInt() })),
            color = rememberSportsPalette().warn,
        )
    }
}

@Composable
private fun HomeRow(host: SkiDayHost, day: LocalDate, choice: DayChoice) {
    val context = LocalContext.current.applicationContext
    var retry by remember { mutableIntStateOf(0) }
    val trip = choice.trip
    var home by remember(trip.journey, trip.request, trip.publicTrip, retry) { mutableStateOf<SkiHome?>(null) }
    var failed by remember(trip.journey, trip.request, trip.publicTrip, retry) { mutableStateOf(false) }
    LaunchedEffect(trip.journey, trip.request, trip.publicTrip, retry) {
        try {
            home = withContext(Dispatchers.Default) { skiHome(context, host, day, choice) }
        } catch (_: IOException) {
            failed = true
        }
    }
    val last = home?.last
    when {
        failed ->
            TextButton(onClick = { retry++ }) {
                Text(tr("Could not be looked up right now.") + " · " + tr("Try again"))
            }
        home == null -> Text(tr("Last way home") + " · " + tr("Looking it up…"))
        last != null ->
            TextButton(onClick = { host.open(last) }) {
                Text(tr("Last way home: leave {1}").replace("{1}", swissTime(last.journey.dep)))
            }
        home?.walk == true -> Text(tr("You can walk home."))
        else -> Text(tr("Last way home") + " · " + tr("None found that evening."))
    }
}

@Composable
private fun LiftReports(area: Area, open: List<Boolean?>, reports: LiftStatus?) {
    var expanded by remember(area) { mutableStateOf(false) }
    TextButton(onClick = { expanded = !expanded }) {
        Text(
            tr("{1} of {2} lifts open today")
                .replace("{1}", open.count { it == true }.toString())
                .replace("{2}", open.count { it != null }.toString()),
        )
    }
    if (expanded) {
        for (state in listOf(true, false)) {
            val names =
                open.indices
                    .filter { open[it] == state }
                    .map { i ->
                        area.lifts[i].let { it.name.ifBlank { tr(SportsText.liftKind(it.kind)) } }
                    }
            if (names.isNotEmpty()) Text(tr(if (state) "Open:" else "Closed:") + " " + names.joinToString(", "))
        }
    }
    parseInstant(reports?.updated)?.let {
        Text(tr("infosnow via LiftRadar · {1}").replace("{1}", swissTime((it / 1000).toInt())))
    }
}
