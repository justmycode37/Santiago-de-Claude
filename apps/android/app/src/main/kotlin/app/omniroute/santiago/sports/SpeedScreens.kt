package app.omniroute.santiago.sports

import android.location.Location
import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LocalTextStyle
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoSwitch
import app.omniroute.santiago.ui.tr
import kotlin.math.roundToInt

/** A device fix as the speed measuring takes it. */
fun Location.toSportsFix(): SportsFix =
    SportsFix(
        time,
        longitude,
        latitude,
        if (hasAccuracy()) accuracy.toDouble() else Double.POSITIVE_INFINITY,
        if (hasSpeed()) speed.toDouble() else null,
        if (Build.VERSION.SDK_INT >= 31) isMock else @Suppress("DEPRECATION") isFromMockProvider,
    )

/**
 * Settings › Add-ons › Ski areas (or Mountain biking) › Your skiing / riding: measuring your speed (off until switched
 * on), what it measured (the last day and all, by kind), and deleting it. Mirrors web `.ski-stats` / `.mtb-stats`.
 */
@Composable
fun SportsSpeedSettings(bike: Boolean, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val palette = rememberSportsPalette()
    val sport = if (bike) Sport.BIKE else Sport.SKI
    val sp = remember(sport) { SportsSpeed.of(context, sport) }
    var confirm by remember { mutableStateOf(false) }

    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Text(
            text = tr(if (bike) "Your riding" else "Your skiing"),
            fontSize = 13.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.barSecondary,
            modifier = Modifier.padding(bottom = 6.dp),
        )
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .defaultMinSize(minHeight = 52.dp)
                    .toggleable(value = sp.tracking, role = Role.Switch, onValueChange = { sp.setTracking(it) })
                    .padding(vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SportsTileGlyph(SportsGlyphs.Speed, palette.userBlue)
            Column(Modifier.weight(1f)) {
                Text(
                    text = tr("Measure my speed"),
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Normal,
                    color = palette.barText,
                )
                Text(
                    text =
                        tr(
                            if (bike)
                                "How fast you ride and climb each kind of trail, from this device’s location. Kept on this device as a sum per day, no track."
                            else
                                "How fast you ski each kind of run, from this device’s location. Kept on this device as a sum per day, no track.",
                        ),
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = palette.barSecondary,
                )
            }
            SantiagoSwitch(checked = sp.tracking, onCheckedChange = null)
        }
        val last = sp.lastDay()
        if (last == null) {
            Text(
                text = tr("Nothing measured yet."),
                modifier = Modifier.padding(top = 8.dp),
                fontSize = 13.sp,
                lineHeight = 18.sp,
                color = palette.barSecondary,
            )
        } else {
            val allSums = sp.all()
            val allRows = speedRows(sport, allSums)
            val dayRows = speedRows(sport, last.second).associateBy { "${it.prefix.orEmpty()}|${it.label}" }
            SportsHairline(Modifier.padding(top = 8.dp), startIndent = 0.dp)
            Row(
                modifier = Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("", Modifier.weight(1.2f))
                Text(
                    text = tr("Last day"),
                    modifier = Modifier.weight(1f),
                    fontSize = 12.5.sp,
                    color = palette.barSecondary,
                    textAlign = TextAlign.End,
                )
                Text(
                    text = tr("All days"),
                    modifier = Modifier.weight(1f),
                    fontSize = 12.5.sp,
                    color = palette.barSecondary,
                    textAlign = TextAlign.End,
                )
            }
            for (r in allRows) {
                val day = dayRows["${r.prefix.orEmpty()}|${r.label}"]
                SpeedStatsRow(sport, r, day)
            }
            sp.kmh?.let { k ->
                Text(
                    text =
                        tr("Your pace") +
                            ": " +
                            kmhText(k) +
                            (sp.climb?.let { " · ${it.roundToInt()} m/h" } ?: "") +
                            ". " +
                            tr("Pick “Mine” under a route to use it."),
                    modifier = Modifier.padding(top = 8.dp),
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = palette.barSecondary,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                )
            }
            TextButton(
                onClick = { confirm = true },
                modifier = Modifier.padding(top = 2.dp),
            ) {
                Text(tr("Delete what was measured"), color = palette.alert, fontWeight = FontWeight.Medium)
            }
        }
        Text(
            text = tr("Turning it off keeps what was measured."),
            modifier = Modifier.padding(top = 4.dp),
            fontSize = 12.5.sp,
            lineHeight = 17.sp,
            color = palette.barSecondary,
        )
    }
    if (confirm)
        AlertDialog(
            onDismissRequest = { confirm = false },
            containerColor = palette.sheetBg,
            title = {
                Text(
                    text =
                        tr(
                            if (bike) "Delete the riding speeds measured on this device?"
                            else "Delete the skiing speeds measured on this device?",
                        ),
                    color = palette.barText,
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        sp.delete()
                        confirm = false
                    },
                ) {
                    Text(tr("Delete"), color = palette.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirm = false }) {
                    Text(tr("Cancel"), color = palette.accentInk)
                }
            },
        )
}

@Composable
private fun SpeedStatsRow(sport: Sport, all: SpeedRowData, day: SpeedRowData?) {
    val palette = rememberSportsPalette()
    val grade = all.grade
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 5.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.weight(1.2f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            if (grade != null) {
                SportsDot(
                    hex = SportsColors.grade(sport, grade, palette.isDark),
                    style = dotStyleForTrack(sport, grade),
                    size = 9,
                )
            }
            Text(
                text = listOfNotNull(all.prefix, tr(all.label)).joinToString(" "),
                fontSize = 14.sp,
                lineHeight = 18.sp,
                color = palette.barText,
            )
        }
        SpeedStatsCell(day, Modifier.weight(1f))
        SpeedStatsCell(all, Modifier.weight(1f))
    }
}

@Composable
private fun SpeedStatsCell(row: SpeedRowData?, modifier: Modifier = Modifier) {
    val palette = rememberSportsPalette()
    Column(modifier, horizontalAlignment = Alignment.End) {
        if (row == null) {
            Text("–", fontSize = 14.sp, color = palette.barSecondary)
        } else {
            Text(
                text = kmhText(row.avg),
                fontSize = 14.sp,
                lineHeight = 18.sp,
                color = palette.barText,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                maxLines = 1,
            )
            if (row.top > 0) {
                Text(
                    text = tr("top") + " ${row.top.roundToInt()}",
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    color = palette.barSecondary,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
            }
        }
    }
}

/** A row of what was measured: the kind ("Blue run", "S2 down"), average and top km/h, time. */
internal data class SpeedRowData(
    val label: String,
    val avg: Double,
    val top: Double,
    val s: Double,
    val prefix: String? = null,
    val grade: Int? = null,
)

internal fun speedRows(sport: Sport, sums: Map<String, Tally>): List<SpeedRowData> {
    val out = ArrayList<SpeedRowData>()
    if (sport == Sport.SKI) {
        for ((d, name) in SkiRouter.GRADE_NAMES.withIndex()) {
            val t = sums[name] ?: continue
            out.add(SpeedRowData(SportsText.gradeName(sport, d), t.kmh, t.top, t.s, grade = d))
        }
    } else {
        for (kind in listOf("down", "flat", "up")) for (d in 0..5) {
            val t = sums["$kind$d"] ?: continue
            out.add(
                SpeedRowData(
                    when (kind) {
                        "down" -> "down"
                        "flat" -> "on the flat"
                        else -> "up"
                    },
                    t.kmh,
                    t.top,
                    t.s,
                    "S$d",
                    grade = d,
                ),
            )
        }
    }
    return out
}
