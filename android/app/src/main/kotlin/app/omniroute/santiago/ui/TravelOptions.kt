package app.omniroute.santiago.ui

import app.omniroute.santiago.kante.EngineClock
import android.app.DatePickerDialog
import android.app.TimePickerDialog
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.storage.*
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZonedDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import kotlin.math.roundToInt

@Composable
internal fun coverageText(coverage: TimetableWindow): String = when {
    coverage.first != null && coverage.last != null ->
        tr("The timetable covers trips from {1} to {2}.").replace("{1}", coverage.first.toString())
            .replace("{2}", coverage.last.toString())
    coverage.last != null -> tr("The timetable ends on {1}.").replace("{1}", coverage.last.toString())
    coverage.first != null -> tr("The timetable starts on {1}.").replace("{1}", coverage.first.toString())
    else -> ""
}

@Composable
internal fun TimeScreen(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val coverage = model.coverage
    if (!androidx.compose.ui.platform.LocalInspectionMode.current) LaunchedEffect(model) { model.refreshCoverage() }
    val initial = remember { model.time?.let { Instant.ofEpochSecond(it.toLong()).atZone(swissZone) }
        ?: Instant.ofEpochMilli(EngineClock.nowMs()).atZone(swissZone) }
    var date by remember { mutableStateOf(initial.toLocalDate()) }
    var time by remember { mutableStateOf(initial.toLocalTime().withNano(0).withSecond(0)) }
    var arrival by remember { mutableStateOf(if (model.time != null) model.arriveBy else model.settings.lastArriveBy) }
    val today = Instant.ofEpochMilli(EngineClock.nowMs()).atZone(swissZone).toLocalDate()
    val selection = ZonedDateTime.of(date, time, swissZone)
    val timeString = time.format(DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT))

    Column(modifier.verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
        TopBar(tr("Date and time"), { model.back() }, true) {
            TextButton({ model.updateTime(null, false) }) { Text(tr("Now")) }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            for (arrive in listOf(false, true)) {
                FilterChip(selected = arrive == arrival, onClick = { arrival = arrive }, modifier = Modifier.weight(1f),
                    label = { Text(tr(if (arrive) "Arrive by" else "Depart at")) },
                    leadingIcon = if (arrive == arrival) {{ Icon(Icons.Rounded.Check, null, Modifier.size(17.dp)) }} else null)
            }
        }
        Entry(date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL)), Icons.Rounded.CalendarMonth, onClick = {
            DatePickerDialog(context, { _, y, m, d -> date = LocalDate.of(y, m + 1, d) },
                date.year, date.monthValue - 1, date.dayOfMonth).apply {
                // DatePicker uses the device's local midnight for each displayed calendar day.
                val zone = ZoneId.systemDefault()
                coverage.first?.let { datePicker.minDate = it.atStartOfDay(zone).toInstant().toEpochMilli() }
                coverage.last?.let { datePicker.maxDate = it.atStartOfDay(zone).toInstant().toEpochMilli() }
            }.show()
        })
        Entry(timeString, Icons.Rounded.Schedule, tr("Swiss time"), {
            TimePickerDialog(context, { _, h, m -> time = LocalTime.of(h, m) }, time.hour, time.minute, true).show()
        }) {
            for (change in listOf(-15, 15)) {
                val changed = selection.plusMinutes(change.toLong())
                OutlinedButton(enabled = changed.toLocalDate() in coverage, onClick = {
                    date = changed.toLocalDate()
                    time = changed.toLocalTime()
                }, contentPadding = PaddingValues(10.dp, 4.dp)) { Text(if (change > 0) "+15" else "−15") }
            }
        }
        Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (i in 0..1) {
                val day = today.plusDays(i.toLong())
                FilterChip(selected = date == day, enabled = day in coverage, onClick = { date = day },
                    label = { Text(tr(if (i == 0) "Today" else "Tomorrow")) })
            }
        }
        if (date !in coverage) Notice(coverageText(coverage))
        Button(onClick = { model.updateTime(selection.toEpochSecond().toInt(), arrival) },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            enabled = date in coverage && selection.toEpochSecond() in 1..Int.MAX_VALUE.toLong()) {
            Text(tr(if (model.destination != null) "Show journey" else "Done"))
        }
    }
}

private val modeTitles = linkedMapOf(
    "train" to ("Train" to Icons.Rounded.Train), "tram" to ("Tram" to Icons.Rounded.Tram),
    "bus" to ("Bus" to Icons.Rounded.DirectionsBus), "ship" to ("Boat" to Icons.Rounded.DirectionsBoat),
    "cableway" to ("Cableway" to Icons.Rounded.Landscape),
)

@Composable
private fun RangeOption(title: String, description: String, value: Int, low: Int, high: Int,
                        step: Int = 1, onChange: (Int) -> Unit) {
    Column(Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(tr(title), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
            Text(description, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
        }
        Slider(value.toFloat(), { onChange(((it / step).roundToInt() * step).coerceIn(low, high)) },
            valueRange = low.toFloat()..high.toFloat(), steps = (high - low) / step - 1)
    }
}

@Composable
internal fun OptionsScreen(model: Planner, modifier: Modifier = Modifier) {
    val settings = model.settings
    var draft by remember { mutableStateOf(settings.prefs) }
    val original = settings.prefs
    val select = paces.indexOf(draft.walkKmh).let { if (it < 0) 2 else it }
    Column(modifier.fillMaxSize()) {
        TopBar(tr("Travel options"), { model.back() }) {
            TextButton(onClick = {
                draft = draft.copy(walkKmh = 4.7, wheelchair = false, stepFree = false, noEscalators = false,
                    fewerStairs = false, autoSpeed = false, lessOutside = false, ignoreHills = false,
                    avoidHills = false, flatterChanges = true, extraChangeMin = 0, maxWalkMin = 20, modes = transportModes.keys)
            }) { Text(tr("Reset")) }
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            Section("Transport")
            Group {
                for ((mode, labels) in modeTitles) {
                    Toggle(labels.first, mode in draft.modes, icon = labels.second) { check ->
                        val next = if (check) draft.modes + mode else draft.modes - mode
                        if (next.isEmpty()) model.tell("Choose at least one mode of transport")
                        else draft = draft.copy(modes = next)
                    }
                }
            }
            Section("Walking and changes")
            Group {
                RangeOption("Walking speed", "${draft.walkKmh} km/h", select, 0, paces.lastIndex) {
                    draft = draft.copy(walkKmh = paces[it], autoSpeed = false)
                }
                Toggle("Learn my walking speed", draft.autoSpeed, "Adjust from walks during navigation.") {
                    draft = draft.copy(autoSpeed = it)
                }
                RangeOption("Maximum walk", "${draft.maxWalkMin} min", draft.maxWalkMin, 5, 60, 5) {
                    draft = draft.copy(maxWalkMin = it)
                }
                RangeOption("Extra time to change", "+${draft.extraChangeMin} min", draft.extraChangeMin, 0, 15) {
                    draft = draft.copy(extraChangeMin = it)
                }
                Toggle("Less outside", draft.lessOutside, "Prefer journeys with less time in the open.") {
                    draft = draft.copy(lessOutside = it)
                }
            }
            Section("Accessibility")
            Group {
                Toggle("Wheelchair", draft.wheelchair, "Use step-free paths and accessible boarding.", Icons.Rounded.Accessible) {
                    draft = draft.copy(wheelchair = it)
                }
                if (!draft.wheelchair) {
                    Toggle("Step-free", draft.stepFree, "Avoid stairs and escalators.") { draft = draft.copy(stepFree = it) }
                }
                if (!draft.needsStepFree) {
                    Toggle("Fewer stairs", draft.fewerStairs) { draft = draft.copy(fewerStairs = it) }
                    Toggle("No escalators", draft.noEscalators) { draft = draft.copy(noEscalators = it) }
                }
                Toggle("Avoid hills", draft.avoidHills) { draft = draft.copy(avoidHills = it, ignoreHills = false) }
                Toggle("Ignore hills", draft.ignoreHills) { draft = draft.copy(ignoreHills = it, avoidHills = false) }
                if (!draft.avoidHills && !draft.ignoreHills) {
                    Toggle("Flatter changes", draft.flatterChanges) { draft = draft.copy(flatterChanges = it) }
                }
            }
            Spacer(Modifier.height(16.dp))
        }
        Surface(shadowElevation = 3.dp) {
            Button(onClick = { model.applyTravelPreferences(draft) },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 9.dp)) {
                Text(tr(if (model.destination != null && !model.editingGuidance && draft != original) "Show journey" else "Done"))
            }
        }
    }
}
