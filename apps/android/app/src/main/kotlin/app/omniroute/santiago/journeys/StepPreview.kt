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
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.currentTranslator
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kante.v1.QuaySide
import kante.v1.WalkStep

/** Select the visible legs for preview without losing the raw indices used by the map. */
internal fun previewLegs(parts: List<Part>): List<Int> = buildList {
    for (part in parts) when (part) {
        is Part.Foot -> if (!part.walk.directionsUnavailable) add(part.index)
        is Part.Ride -> for (i in part.legs.indices) add(part.index + i)
    }
}

/**
 * A delay can keep the current direction selected. A new path or a withdrawn transfer must not reuse an index into the
 * old set of directions.
 */
internal fun previewPaths(parts: List<Part>): List<Pair<Int, String?>> = parts.mapNotNull { part ->
    if (part is Part.Foot) part.index to part.walk.geometry.takeUnless { part.walk.directionsUnavailable } else null
}

/** Matches `.kj .stepnav` (`stepNav()` in apps/web/src/app/sheet-content.ts). */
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
        if (step != null) actions.onStep?.invoke(legIndex, next) else actions.onLeg?.invoke(indices[next])
    }

    Row(
        modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = 8.dp, end = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        KjRoundButton(
            onClick = { select(index - 1) },
            contentDescription = tr(if (step == null) "Previous step" else "Previous direction"),
            icon = KIcons.Back,
            enabled = index > 0,
        )
        val summary = phrase("{1} of {2}", index + 1, count)
        val extra =
            when {
                step != null -> if (step.distM > 0) distance(step.distM) else ""
                leg.hasWalk() -> duration(leg.walk.durationS)
                else -> swissTime(leg.ride.from.departure)
            }
        val text =
            when {
                step != null -> stepLabel(step)
                leg.hasWalk() ->
                    leg.walk.to.name.takeIf { it.isNotBlank() }?.let { phrase("Walk to {1}", it) }
                        ?: tr("Walking directions")
                else -> leg.ride.from.quay.stationName + " → " + leg.ride.to.quay.stationName
            }
        Column(
            Modifier.weight(1f).expandOnTap(true, onExpand).semantics(mergeDescendants = true) {
                liveRegion = LiveRegionMode.Polite
            },
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (step == null && leg.hasRide()) {
                    KjLineBadge(leg.ride.line, leg.ride.headsign)
                }
                Text(
                    text = if (extra.isBlank()) summary else "$summary · $extra",
                    color = kj.ink2,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = text,
                color = kj.ink,
                fontSize = 15.5.sp,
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
        KjRoundButton(
            onClick = onOverview,
            contentDescription = tr("Show full journey"),
            icon = KIcons.Close,
        )
    }
}

private val arriveBaseRe = Regex("^(?:the stop (.+)|(platform|bay|pier) (.+))$", RegexOption.IGNORE_CASE)
private val arriveLevelSuffixRe = Regex("^(.*) \\(level ([−-]?[0-9]+(?:\\.5)?)\\)$")
private val arriveSectorSuffixRe = Regex("^(.*), sector (.+)$")

internal fun formatArriveStepText(
    english: String,
    language: String,
    translate: (String) -> String = { it },
): String {
    val code = language.lowercase().substringBefore('-').substringBefore('_')
    if (code !in setOf("de", "fr", "it") || !english.startsWith("Arrive at ")) return english
    if (english == "Arrive at the main entrance") {
        return when (code) {
            "de" -> "Ankunft beim Haupteingang"
            "fr" -> "Arrivée à l’entrée principale"
            else -> "Arrivo all’ingresso principale"
        }
    }
    if (english == "Arrive at the entrance" || english.startsWith("Arrive at the entrance, ")) {
        val addr = english.removePrefix("Arrive at the entrance").removePrefix(", ")
        val head =
            when (code) {
                "de" -> "Ankunft beim Eingang"
                "fr" -> "Arrivée à l’entrée"
                else -> "Arrivo all’ingresso"
            }
        return if (addr.isBlank()) head else "$head, $addr"
    }
    var rest = english.removePrefix("Arrive at ")
    var level: String? = null
    arriveLevelSuffixRe.matchEntire(rest)?.let {
        rest = it.groupValues[1]
        level = it.groupValues[2]
    }
    var sidePart: String? = null
    val dash = rest.indexOf(" — ")
    if (dash >= 0) {
        sidePart = rest.substring(dash + 3)
        rest = rest.substring(0, dash)
    }
    var sector: String? = null
    arriveSectorSuffixRe.matchEntire(rest)?.let {
        rest = it.groupValues[1]
        sector = it.groupValues[2]
    }
    val baseMatch = arriveBaseRe.matchEntire(rest) ?: return english
    val base =
        if (baseMatch.groupValues[1].isNotBlank()) {
            val stopName = baseMatch.groupValues[1]
            when (code) {
                "de" -> "Ankunft an der Haltestelle $stopName"
                "fr" -> "Arrivée à l’arrêt $stopName"
                else -> "Arrivo alla fermata $stopName"
            }
        } else {
            val noun =
                when (baseMatch.groupValues[2].lowercase()) {
                    "pier" -> translate("Pier")
                    "bay" -> translate("Bay")
                    else -> translate("Platform")
                }
            val label = baseMatch.groupValues[3]
            val pattern =
                translate("Arrive at {1}").let {
                    if (it == "Arrive at {1}")
                        when (code) {
                            "de" -> "Ankunft in {1}"
                            "fr" -> "Arrivée à {1}"
                            else -> "Arrivo a {1}"
                        }
                    else it
                }
            pattern.replace("{1}", "$noun $label")
        }
    val secSuffix =
        sector
            ?.let {
                val word =
                    translate("sector").let { w ->
                        if (w == "sector")
                            when (code) {
                                "de" -> "Sektor"
                                "fr" -> "secteur"
                                else -> "settore"
                            }
                        else w
                    }
                ", $word $it"
            }
            .orEmpty()
    val sideSuffix =
        sidePart
            ?.let {
                " — " + formatQuaySide(QuaySide.newBuilder().setText(it).build(), language, translate)
            }
            .orEmpty()
    val lvlSuffix =
        level
            ?.let {
                val lvlPattern =
                    translate("Level {1}").let { p ->
                        if (p == "Level {1}")
                            when (code) {
                                "de" -> "Ebene {1}"
                                "fr" -> "Niveau {1}"
                                else -> "Livello {1}"
                            }
                        else p
                    }
                " (" + lvlPattern.replace("{1}", it).lowercase() + ")"
            }
            .orEmpty()
    return base + secSuffix + sideSuffix + lvlSuffix
}

@Composable
internal fun stepLabel(step: WalkStep): String {
    if (step.text.isBlank()) return step.name.ifBlank { distance(step.distM) }
    val translated = instructionText(step.text)
    if (translated != step.text) return translated
    return formatArriveStepText(step.text, currentTranslationSnapshot().language, currentTranslator())
}
