package app.omniroute.santiago.sports

import android.location.Location
import android.os.Build
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import kotlin.math.roundToInt

/** A device fix as the speed measuring takes it. */
fun Location.toSportsFix(): SportsFix = SportsFix(
    time, longitude, latitude, if (hasAccuracy()) accuracy.toDouble() else Double.POSITIVE_INFINITY,
    if (hasSpeed()) speed.toDouble() else null,
    if (Build.VERSION.SDK_INT >= 31) isMock else @Suppress("DEPRECATION") isFromMockProvider,
)

/**
 * Settings › Add-ons › Ski areas (or Mountain biking) › Your skiing / riding: measuring your speed (off until switched on), what
 * it measured (the last day and all, by kind), and deleting it. For the settings screen to show.
 */
@Composable
fun SportsSpeedSettings(bike: Boolean, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val sport = if (bike) Sport.BIKE else Sport.SKI
    val sp = remember(sport) { SportsSpeed.of(context, sport) }
    var confirm by remember { mutableStateOf(false) }
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Text(tr(if (bike) "Your riding" else "Your skiing"), style = MaterialTheme.typography.titleSmall)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(tr("Measure my speed"), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                Text(
                    tr(if (bike) "How fast you ride and climb each kind of trail, from this device’s location. Kept on this device as a sum per day, no track."
                    else "How fast you ski each kind of run, from this device’s location. Kept on this device as a sum per day, no track."),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(checked = sp.tracking, onCheckedChange = { sp.setTracking(it) })
        }
        val last = sp.lastDay()
        if (last == null) Text(tr("Nothing measured yet."), Modifier.padding(top = 6.dp), style = MaterialTheme.typography.bodySmall)
        else {
            Text(tr("Last day") + " · " + last.first, Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
            SpeedTable(sport, last.second)
            Text(tr("All days"), Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
            SpeedTable(sport, sp.all())
            sp.kmh?.let { k ->
                Text(
                    tr("Your pace") + ": " + kmhText(k) + (sp.climb?.let { " · ${it.roundToInt()} m/h" } ?: "") + ". " +
                        tr("Pick “Mine” under a route to use it."),
                    Modifier.padding(top = 6.dp), style = MaterialTheme.typography.bodySmall,
                )
            }
            TextButton(onClick = { confirm = true }) { Text(tr("Delete what was measured")) }
        }
        Text(
            tr("Turning it off keeps what was measured."), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text(tr(if (bike) "Delete the riding speeds measured on this device?" else "Delete the skiing speeds measured on this device?")) },
        confirmButton = { TextButton(onClick = { sp.delete(); confirm = false }) { Text(tr("Delete")) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text(tr("Cancel")) } },
    )
}

@Composable
private fun SpeedTable(sport: Sport, sums: Map<String, Tally>) {
    val rows = speedRows(sport, sums)
    for (r in rows) {
        Row(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
            Text(listOfNotNull(r.prefix, tr(r.label)).joinToString(" "), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
            Text(
                kmhText(r.avg) + (if (r.top > 0) " · " + tr("top") + " " + kmhText(r.top) else "") + " · " + SportsText.duration(r.s),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/** A row of what was measured: the kind ("Blue run", "S2 down"), average and top km/h, time. */
internal data class SpeedRowData(val label: String, val avg: Double, val top: Double, val s: Double, val prefix: String? = null)

internal fun speedRows(sport: Sport, sums: Map<String, Tally>): List<SpeedRowData> {
    val out = ArrayList<SpeedRowData>()
    if (sport == Sport.SKI) {
        for ((d, name) in SkiRouter.GRADE_NAMES.withIndex()) {
            val t = sums[name] ?: continue
            out.add(SpeedRowData(SportsText.gradeName(sport, d), t.kmh, t.top, t.s))
        }
    } else {
        for (kind in listOf("down", "flat", "up")) for (d in 0..5) {
            val t = sums["$kind$d"] ?: continue
            out.add(SpeedRowData(when (kind) { "down" -> "down"; "flat" -> "on the flat"; else -> "up" }, t.kmh, t.top, t.s, "S$d"))
        }
    }
    return out
}
