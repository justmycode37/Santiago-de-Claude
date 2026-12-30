package app.omniroute.santiago.now

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Planner
import app.omniroute.santiago.canNotify
import app.omniroute.santiago.isReminderSet
import app.omniroute.santiago.journeys.JourneyActions
import app.omniroute.santiago.journeys.JourneyDetails
import app.omniroute.santiago.journeys.distinct
import app.omniroute.santiago.journeys.duration
import app.omniroute.santiago.journeys.phrase
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.bookmarkFor
import app.omniroute.santiago.storage.SavedTrip
import app.omniroute.santiago.toggleReminder
import app.omniroute.santiago.ui.TopBar
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.tr

/** A private preview from here or the time picker uses the cached answer without planning again. */
@Composable
internal fun NowDetails(model: Planner, selection: NowSelection, close: () -> Unit) {
    val context = LocalContext.current
    val journey = selection.journey
    val query = selection.query
    val trip = remember(selection) { selection.trip }
    val bookmark = remember(selection) { bookmarkFor(trip, journey) }
    val existing = bookmark?.let { model.library.findTrip(it.trip) }
    val reminded = remember(selection, model.reminderRevision) { context.isReminderSet(trip, journey) }
    fun bell() {
        model.tell(context.toggleReminder(Effect.Reminder(trip, journey)))
        model.reminderRevision++
    }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            if (!granted) model.tell("Allow notifications to receive a reminder")
            else if (!context.isReminderSet(trip, journey)) bell()
        }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            JourneyDetails(
                journey = journey,
                onBack = close,
                from = query.from.displayName(),
                to = query.to.displayName(),
                saved = existing != null,
                reminded = reminded,
                lessOutside = query.lessOutside,
                stepFree = model.settings.prefs.needsStepFree,
                maxWalkMin = query.options.maxWalkMin.toInt(),
                fewerStairs = model.settings.prefs.fewerStairs,
                transferMarginS = query.options.transferMarginS,
                actions =
                    JourneyActions(
                        onReminder = {
                            if (!reminded && Build.VERSION.SDK_INT >= 33 && !context.canNotify()) {
                                permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                            } else bell()
                        },
                        onSave =
                            bookmark?.let { item ->
                                {
                                    if (existing != null) {
                                        model.library.removeTrip(existing.id)
                                        model.tell("Journey removed")
                                    } else if (model.library.saveTrip(item.trip, item.dep, item.arr, journey)) {
                                        model.tell("Journey saved")
                                    } else model.tell("Could not save this journey. You can keep up to 20 at a time.")
                                }
                            },
                    ),
            )
        }
    }
}

/** The names of a trip's places in order, none that comes right after itself. */
@Composable
internal fun SharedTrip.placeNames(): String {
    val ends = listOf(from, to).map { it.asRef().toBuilder().setName(it.displayName()).build() }
    val places = listOf(ends[0]) + vias.map { it.place } + ends[1]
    return distinct(places).joinToString(" → ") { places[it].name }
}

@Composable
internal fun WrittenDetails(saved: SavedTrip, openShared: (SharedTrip) -> Unit, close: () -> Unit) {
    val trip = saved.trip
    Dialog(onDismissRequest = close) {
        Surface {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp)) {
                TopBar(tr("Saved journeys"), close)
                Text(trip.placeNames())
                for (via in trip.vias.filter { it.stayS > 0 }) {
                    Text(tr("Via") + " " + via.place.name + " · " + phrase("Stay {1}", duration(via.stayS)))
                }
                Text(trip.description.orEmpty().ifBlank { swissTime(saved.dep) + " – " + swissTime(saved.arr) })
                Text(tr("No live data for this trip"), Modifier.padding(top = 12.dp))
                Button(
                    onClick = {
                        close()
                        openShared(trip)
                    },
                    modifier = Modifier.fillMaxWidth().padding(top = 12.dp),
                ) {
                    Text(tr("Show journey"))
                }
            }
        }
    }
}
