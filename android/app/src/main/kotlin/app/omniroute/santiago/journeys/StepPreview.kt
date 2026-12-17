package app.omniroute.santiago.journeys

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kante.v1.WalkStep

/** Select the visible legs for preview without losing the raw indices used by the map. */
internal fun previewLegs(parts: List<Part>): List<Int> = buildList {
    for (part in parts) when (part) {
        is Part.Foot -> if (!part.walk.directionsUnavailable) add(part.index)
        is Part.Ride -> for (i in part.legs.indices) add(part.index + i)
    }
}

/** A delay can keep the current direction selected. A new path or a withdrawn
 * transfer must not reuse an index into the old set of directions. */
internal fun previewPaths(parts: List<Part>): List<Pair<Int, String?>> =
    parts.mapNotNull { part ->
        if (part is Part.Foot) part.index to part.walk.geometry.takeUnless { part.walk.directionsUnavailable }
        else null
    }

/** Matches `.kj .stepnav` (`stepNav()` in src/app/sheet-content.ts). */
@Composable
internal fun StepPreview(
    journey: Journey,
    parts: List<Part>,
    legIndex: Int,
    stepIndex: Int,
    actions: JourneyActions,
    onOverview: () -> Unit,
    onExpand: (() -> Unit)?,
) {
    val kj = kjColors()
    val leg = journey.getLegs(legIndex)
    val indices = remember(parts) { previewLegs(parts) }
    val step = if (leg.hasWalk()) leg.walk.stepsList.getOrNull(stepIndex) else null
    val index = if (step != null) stepIndex else indices.indexOf(legIndex)
    val count = if (step != null) leg.walk.stepsCount else indices.size
    fun select(next: Int) {
        if (next !in 0 until count) return
        if (step != null) actions.onStep?.invoke(legIndex, next)
        else actions.onLeg?.invoke(indices[next])
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .padding(start = 10.dp, end = 10.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        KjRoundButton(
            onClick = { select(index - 1) },
            contentDescription = tr(if (step == null) "Previous step" else "Previous direction"),
            icon = KIcons.Back,
            enabled = index > 0,
        )
        val summary = phrase("{1} of {2}", index + 1, count)
        val extra = when {
            step != null -> if (step.distM > 0) distance(step.distM) else ""
            leg.hasWalk() -> duration(leg.walk.durationS)
            else -> lineLabel(leg.ride.line) + " · " + swissTime(leg.ride.from.departure)
        }
        val text = when {
            step != null -> stepLabel(step)
            leg.hasWalk() -> leg.walk.to.name.takeIf { it.isNotBlank() }?.let { tr("Walk to") + " " + it }
                ?: tr("Walking directions")
            else -> leg.ride.from.quay.stationName + " → " + leg.ride.to.quay.stationName
        }
        Column(
            Modifier
                .weight(1f)
                .expandOnTap(true, onExpand)
                .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        ) {
            Text(
                text = if (extra.isBlank()) summary else "$summary · $extra",
                color = kj.ink2,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = text,
                color = kj.ink,
                fontSize = 16.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
            )
        }
        KjRoundButton(
            onClick = { select(index + 1) },
            contentDescription = tr(if (step == null) "Next" else "Next direction"),
            icon = KIcons.Go,
            enabled = index >= 0 && index + 1 < count,
        )
        Spacer(Modifier.width(4.dp))
        KjRoundButton(
            onClick = onOverview,
            contentDescription = tr("Show full journey"),
            icon = KIcons.Close,
        )
    }
}

@Composable
internal fun stepLabel(step: WalkStep): String =
    if (step.text.isBlank()) step.name.ifBlank { distance(step.distM) } else instructionText(step.text)
