package app.omniroute.santiago.map

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.journeys.LineBadge
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.search.distanceLabel
import app.omniroute.santiago.ui.tr
import java.io.IOException
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Vehicle
import kante.v1.VehiclesRequest
import kotlinx.coroutines.delay

/** The line portion of destination search. Ordinary place queries never start a vehicle request. */
@Composable
fun VehicleLineResults(
    query: String,
    client: KanteClient,
    center: Coord,
    bounds: BBox?,
    onExplore: (Line, List<Vehicle>, BBox, Int) -> Unit,
    modifier: Modifier = Modifier,
    userLocation: Coord? = null,
) {
    val lookup =
        remember(client) {
            VehicleLineLookup { box -> client.cachedVehicles(VehiclesRequest.newBuilder().setBbox(box).build()) }
        }
    val parsed = remember(query) { vehicleLineQuery(query) } ?: return
    val from = userLocation?.takeIf { it.usable() && bounds?.contains(it) == true } ?: center
    if (!from.usable() || LocalInspectionMode.current) return
    val plan = remember(from) { VehicleLinePlan(from) }
    val area = plan.boxes.first()
    val owner = LocalLifecycleOwner.current
    var attempt by remember { mutableIntStateOf(0) }
    var found by remember(parsed, area, client) { mutableStateOf<VehicleLineResult?>(null) }
    var failed by remember(parsed, area, client) { mutableStateOf(false) }
    LaunchedEffect(owner, parsed, area, lookup, attempt) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            failed = false
            delay(plan.delayMs)
            try {
                found = lookup.find(parsed, from, plan)
            } catch (_: IOException) {
                failed = true
            }
        }
    }
    val result = found
    if (result == null && !failed) return
    Column(modifier.fillMaxWidth().testTag("vehicle-lines")) {
        if (result == null || result.rows.isEmpty()) {
            Row(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = 10.dp, top = 5.dp, bottom = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    tr(if (failed) "Live vehicles are unavailable" else "No matching lines nearby"),
                    Modifier.weight(1f),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                )
                if (failed) TextButton({ attempt++ }) { Text(tr("Retry")) }
            }
        } else {
            for ((index, row) in result.rows.withIndex()) key(row.line.explorerKey) {
                Row(
                    Modifier.fillMaxWidth()
                        .testTag("vehicle-line-$index")
                        .clickable(
                            role = Role.Button,
                            onClickLabel = tr("Show line"),
                        ) {
                            onExplore(row.line, row.vehicles, result.box, result.engineTime)
                        }
                        .heightIn(min = 58.dp)
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    LineBadge(row.line, row.headsigns.firstOrNull().orEmpty(), Modifier.widthIn(max = 83.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            row.headsigns.joinToString(" ↔ ").ifBlank { lineLabel(row.line) },
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val many = tr("{1} on the way nearby").replace("{1}", row.vehicles.size.toString())
                        Text(
                            listOf(row.line.operator, many, distanceLabel(row.metres))
                                .filter { it.isNotBlank() }
                                .joinToString(" · "),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Icon(
                        Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        null,
                        Modifier.size(20.dp),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}
