package app.omniroute.santiago.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.KIcons
import app.omniroute.santiago.journeys.KjRoundButton
import app.omniroute.santiago.journeys.MAX_VIAS
import app.omniroute.santiago.journeys.VIA_ROLE
import app.omniroute.santiago.journeys.exactDuration
import app.omniroute.santiago.journeys.kjColors
import app.omniroute.santiago.journeys.moved
import app.omniroute.santiago.journeys.staying
import app.omniroute.santiago.journeys.stays
import app.omniroute.santiago.tracking.shownName
import kante.v1.Via

@Composable internal fun Via.shownName(): String = shownName(place.name, currentTranslator()).ifBlank { tr("Via stop") }

/** Put away without an answer, nothing is planned and an offer stays. */
@Composable
internal fun ViaQuestionDialog(via: Via, onAnswer: (Boolean) -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        text = { Text(tr("Have you been to {1}?").replace("{1}", via.shownName())) },
        confirmButton = { TextButton(onClick = { onAnswer(true) }) { Text(tr("Yes")) } },
        dismissButton = { TextButton(onClick = { onAnswer(false) }) { Text(tr("No")) } },
    )
}

/** The places on the way of the trip being planned. Each change plans again at once. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ViaStopsSheet(model: Planner, onDismiss: () -> Unit) {
    val kj = kjColors()
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = kj.surface,
        contentColor = kj.ink,
    ) {
        ViaStops(
            model.askedVias,
            onChange = {
                if (it.isEmpty()) onDismiss()
                model.setVias(it)
            },
            onAdd = {
                onDismiss()
                model.search(false, role = VIA_ROLE)
            },
            Modifier.navigationBarsPadding(),
        )
    }
}

@Composable
internal fun ViaStops(
    vias: List<Via>,
    onChange: (List<Via>) -> Unit,
    onAdd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val kj = kjColors()
    Column(
        modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(start = 20.dp, end = 12.dp, bottom = 12.dp),
    ) {
        Text(
            tr("Via stops"),
            Modifier.padding(bottom = 4.dp).semantics { heading() },
            fontSize = 18.sp,
            lineHeight = 23.sp,
            fontWeight = FontWeight.Bold,
        )
        vias.forEachIndexed { i, via ->
            val name = via.shownName()
            Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        name,
                        fontSize = 16.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    StayChoice(name, via.stayS, vias.stays(i)) { onChange(vias.staying(i, it)) }
                }
                if (i > 0)
                    KjRoundButton({ onChange(vias.moved(i, i - 1)) }, "${tr("Move the via stop up")}: $name", KIcons.Up)
                if (i < vias.lastIndex)
                    KjRoundButton(
                        { onChange(vias.moved(i, i + 1)) },
                        "${tr("Move the via stop down")}: $name",
                        KIcons.Down,
                    )
                KjRoundButton(
                    { onChange(vias.filterIndexed { n, _ -> n != i }) },
                    "${tr("Remove the via stop")}: $name",
                    KIcons.Close,
                )
            }
        }
        if (vias.size < MAX_VIAS)
            TextButton(onClick = onAdd, modifier = Modifier.heightIn(min = 48.dp)) {
                Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(18.dp), tint = kj.accentInk)
                Text(tr("Add a via stop"), Modifier.padding(start = 6.dp), color = kj.accentInk)
            }
    }
}

@Composable private fun stayText(seconds: Int) = if (seconds <= 0) tr("No stay") else exactDuration(seconds)

@Composable
private fun StayChoice(name: String, stay: Int, stays: List<Int>, onChoose: (Int) -> Unit) {
    val kj = kjColors()
    var open by remember { mutableStateOf(false) }
    val shown = stayText(stay)
    val label = "${tr("Minimum stay at the via stop")}: $name, $shown"
    Box {
        Row(
            Modifier.heightIn(min = 48.dp)
                .clickable(role = Role.DropdownList) { open = true }
                .semantics(mergeDescendants = true) { contentDescription = label },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Text(shown, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
            Icon(Icons.Rounded.ExpandMore, contentDescription = null, modifier = Modifier.size(16.dp), tint = kj.ink2)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = kj.card) {
            for (s in stays) DropdownMenuItem(
                modifier =
                    Modifier.heightIn(min = 48.dp).semantics {
                        role = Role.RadioButton
                        selected = s == stay
                    },
                text = {
                    Text(
                        stayText(s),
                        color = kj.ink,
                        fontWeight = if (s == stay) FontWeight.SemiBold else FontWeight.Normal,
                    )
                },
                onClick = {
                    open = false
                    if (s != stay) onChoose(s)
                },
            )
        }
    }
}
