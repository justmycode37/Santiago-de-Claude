package app.omniroute.santiago.tracking

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.board.isPlatformChanged
import app.omniroute.santiago.i18n.instructionTranslation
import app.omniroute.santiago.journeys.delay
import app.omniroute.santiago.journeys.formatArriveStepText
import app.omniroute.santiago.journeys.formatQuaySide
import app.omniroute.santiago.journeys.minutesFromSchedule
import app.omniroute.santiago.journeys.plan
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.shownMinutes
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.WalkStepKind
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt

/** Resting height band of [FollowSheet] inside `MapSheet` (low peek, mid half/third, full/tablet). */
internal enum class FollowDetentMode {
    PEEK,
    MID,
    FULL,
}

internal data class FollowLayoutPolicy(
    val detent: FollowDetentMode,
    /** Pin `.kj.sheet-foot` at the bottom only when header + body remain clear (mirrors web `.sheet-scroll-all`). */
    val pinFooter: Boolean,
    /** Keep a 1-tap primary action right in the peek header when the footer is below the fold. */
    val showPeekAction: Boolean,
    /** Readable max column width on wide/tablet surfaces (`null` fills 100%, e.g. 425dp side sheet). */
    val maxContentWidth: Dp?,
    /**
     * Scroll the top guidance block together with the body above the pinned footer on compact heights (mid detent,
     * short landscape, or tall fonts) so next-step context and onward route are never trapped in a tiny clipped
     * viewport.
     */
    val scrollHeaderWithBody: Boolean = false,
)

internal fun computeFollowLayoutPolicy(
    maxWidthDp: Float,
    maxHeightDp: Float,
    fontScale: Float,
    hasUrgentHeaderAction: Boolean,
    boundedHeight: Boolean = maxHeightDp.isFinite(),
): FollowLayoutPolicy {
    val scale = fontScale.coerceAtLeast(1f)
    val detent =
        when {
            !boundedHeight -> FollowDetentMode.FULL
            maxHeightDp < 156f -> FollowDetentMode.PEEK
            maxHeightDp <= 340f -> FollowDetentMode.MID
            else -> FollowDetentMode.FULL
        }
    val pinFooter =
        when {
            !boundedHeight -> false
            detent == FollowDetentMode.PEEK -> false
            detent == FollowDetentMode.MID -> maxHeightDp >= 205f && scale < 1.3f
            else -> !(scale >= 1.3f && maxHeightDp < 460f)
        }
    val scrollHeaderWithBody =
        pinFooter && (detent == FollowDetentMode.MID || maxHeightDp < 460f || (scale >= 1.3f && maxHeightDp < 620f))
    val showPeekAction = detent == FollowDetentMode.PEEK && (hasUrgentHeaderAction || scale < 1.35f)
    val maxContentWidth = if (maxWidthDp.isFinite() && maxWidthDp >= 640f) 560.dp else null
    return FollowLayoutPolicy(
        detent = detent,
        pinFooter = pinFooter,
        showPeekAction = showPeekAction,
        maxContentWidth = maxContentWidth,
        scrollHeaderWithBody = scrollHeaderWithBody,
    )
}

/**
 * Run-or-wait spare indicator matching `apps/web/src/live.ts` `runOrWait()` & `apps/web/src/app/live-line.ts`
 * `hurry()`.
 */
internal enum class HurryLevel {
    OK,
    TIGHT,
    LATE,
}

internal data class HurryCue(val text: String, val level: HurryLevel)

/**
 * The name of a start or destination as it is read: one the app gave itself stays English where it is kept
 * (Place.displayName).
 */
internal fun shownName(name: String, tr: (String) -> String): String =
    if (name in setOf("Your location", "Dropped pin", "Map centre", "Start of hike", "End of hike")) tr(name) else name

/**
 * Offline-safe word & template resolver for web dictionary keys (`shared/i18n/{de,fr,it}.json`) that may also be
 * queried before asset bundles mount in cold-start or JVM tests.
 */
internal fun followWord(english: String, language: String, tr: (String) -> String): String {
    val resolved = tr(english)
    if (resolved != english) return resolved
    val code = language.lowercase().substringBefore('-').substringBefore('_')
    if (code !in setOf("de", "fr", "it")) return english
    return when (english) {
        "Replan" ->
            when (code) {
                "de" -> "Neu planen"
                "fr" -> "Replanifier"
                else -> "Ripianifica"
            }
        "Get off at" ->
            when (code) {
                "de" -> "Aussteigen in"
                "fr" -> "Descendre à"
                else -> "Scendere a"
            }
        "Stay on board" ->
            when (code) {
                "de" -> "Im Fahrzeug bleiben"
                "fr" -> "Rester à bord"
                else -> "Restare a bordo"
            }
        "Live times" ->
            when (code) {
                "de" -> "Echtzeit"
                "fr" -> "Horaires en temps réel"
                else -> "Orari in tempo reale"
            }
        "Timetable" ->
            when (code) {
                "de" -> "Fahrplan"
                "fr" -> "Horaire"
                else -> "Orario"
            }
        "AR" ->
            when (code) {
                "fr" -> "RA"
                else -> "AR"
            }
        "AR camera" ->
            when (code) {
                "de" -> "AR-Kamera"
                "fr" -> "Caméra RA"
                else -> "Fotocamera AR"
            }
        "Sector" ->
            when (code) {
                "de" -> "Sektor"
                "fr" -> "Secteur"
                else -> "Settore"
            }
        "Sectors" ->
            when (code) {
                "de" -> "Sektoren"
                "fr" -> "Secteurs"
                else -> "Settori"
            }
        "stop" ->
            when (code) {
                "de" -> "Halt"
                "fr" -> "arrêt"
                else -> "fermata"
            }
        "stops" ->
            when (code) {
                "de" -> "Halte"
                "fr" -> "arrêts"
                else -> "fermate"
            }
        "Destination" ->
            when (code) {
                "de" -> "Ziel"
                "fr" -> "Destination"
                else -> "Destinazione"
            }
        "Stop guidance" ->
            when (code) {
                "de" -> "Navigation beenden"
                "fr" -> "Arrêter le guidage"
                else -> "Termina la navigazione"
            }
        "Recenter" ->
            when (code) {
                "de" -> "Zentrieren"
                "fr" -> "Recentrer"
                else -> "Centra"
            }
        "Reroute" ->
            when (code) {
                "de" -> "Neu routen"
                "fr" -> "Recalculer"
                else -> "Ricalcola"
            }
        "Details" ->
            when (code) {
                "de" -> "Details"
                "fr" -> "Détails"
                else -> "Dettagli"
            }
        "Then" ->
            when (code) {
                "de" -> "Dann"
                "fr" -> "Ensuite"
                else -> "Poi"
            }
        "Starts" ->
            when (code) {
                "de" -> "Beginnt"
                "fr" -> "Commence"
                else -> "Inizia"
            }
        "Live" ->
            when (code) {
                "de" -> "Live"
                "fr" -> "En direct"
                else -> "In tempo reale"
            }
        "Estimated position" ->
            when (code) {
                "de" -> "Geschätzte Position"
                "fr" -> "Position estimée"
                else -> "Posizione stimata"
            }
        "Following by GPS" ->
            when (code) {
                "de" -> "Begleitung per GPS"
                "fr" -> "Suivi par GPS"
                else -> "Seguito tramite GPS"
            }
        "Using planned times" ->
            when (code) {
                "de" -> "Nach Fahrplan"
                "fr" -> "D’après les horaires prévus"
                else -> "In base all’orario previsto"
            }
        "Cancelled" ->
            when (code) {
                "de" -> "Fällt aus"
                "fr" -> "Supprimé"
                else -> "Soppresso"
            }
        "Step-free" ->
            when (code) {
                "de" -> "Stufenlos"
                "fr" -> "Sans marches"
                else -> "Senza gradini"
            }
        "Hide directions" ->
            when (code) {
                "de" -> "Anweisungen ausblenden"
                "fr" -> "Masquer l’itinéraire"
                else -> "Nascondi indicazioni"
            }
        "Walking directions ({1})" ->
            when (code) {
                "de" -> "Wegbeschreibung ({1})"
                "fr" -> "Itinéraire à pied ({1})"
                else -> "Indicazioni a piedi ({1})"
            }
        "Hurry: about {1} min short" ->
            when (code) {
                "de" -> "Beeilung: rund {1} min zu knapp"
                "fr" -> "Dépêchez-vous : il manque environ {1} min"
                else -> "Sbrigati: mancano circa {1} min"
            }
        "Hurry: {1} to spare" ->
            when (code) {
                "de" -> "Beeilung: {1} Reserve"
                "fr" -> "Se dépêcher : {1} de marge"
                else -> "Fretta: {1} di margine"
            }
        "less than {1} min" ->
            when (code) {
                "de" -> "weniger als {1} min"
                "fr" -> "moins de {1} min"
                else -> "meno di {1} min"
            }
        "{1} min to spare" ->
            when (code) {
                "de" -> "{1} min Reserve"
                "fr" -> "{1} min de marge"
                else -> "{1} min di margine"
            }
        "({1} min later)" ->
            when (code) {
                "de" -> "({1} min später)"
                "fr" -> "({1} min plus tard)"
                else -> "({1} min più tardi)"
            }
        "({1} min earlier)" ->
            when (code) {
                "de" -> "({1} min früher)"
                "fr" -> "({1} min plus tôt)"
                else -> "({1} min prima)"
            }
        else -> english
    }
}

internal fun followPhrase(
    pattern: String,
    language: String,
    tr: (String) -> String,
    vararg args: Any,
): String {
    var out = followWord(pattern, language, tr)
    args.forEachIndexed { idx, arg -> out = out.replace("{${idx + 1}}", arg.toString()) }
    return out
}

/**
 * Short visual label for the Stop guidance pill button, avoiding the web dictionary's transit-stop noun `"Stop"`
 * ("Haltestelle" / "Arrêt" / "Fermata"), matching `vehicle-follow.ts`.
 */
internal fun followStopLabel(language: String, tr: (String) -> String): String =
    when (language.lowercase().substringBefore('-').substringBefore('_')) {
        "de" -> "Beenden"
        "fr" -> "Arrêter"
        "it" -> "Termina"
        else -> tr("Stop")
    }

internal fun followColon(language: String): String =
    if (language.lowercase().substringBefore('-').substringBefore('_') == "fr") " : " else ": "

/** Translates dynamic street/station/arrival walking instructions offline in de, fr, it, and via `tr`. */
internal fun localizeWalkInstruction(
    raw: String,
    language: String,
    tr: (String) -> String,
): String {
    if (raw.isBlank()) return ""
    instructionTranslation(raw, language)?.let {
        return it
    }
    val arrive = formatArriveStepText(raw, language, tr)
    if (arrive != raw) return arrive
    return tr(raw)
}

internal fun FollowState.needsRerouteAction(): Boolean {
    if (arrived) return false
    val currentUnavailable =
        journey.legsList.getOrNull(legIndex)?.let {
            it.hasRide() && !journey.availableRide(legIndex)
        } == true
    return offRoute ||
        missedLeg != null ||
        currentUnavailable ||
        FollowNotice.CANCELLED in notices ||
        FollowNotice.STOP_SKIPPED in notices ||
        FollowNotice.CHANGE_TOO_TIGHT in notices ||
        FollowNotice.OTHER_VEHICLE in notices
}

internal fun computeHurryCue(
    state: FollowState,
    nowMs: Long,
    language: String,
    tr: (String) -> String,
): HurryCue? {
    // Matches web `apps/web/src/app/live-line.ts`: live hurry pace is GPS-only (never shown from timetable
    // estimates or before an upcoming trip starts, where `legEndMs` includes future pre-departure wait).
    if (!state.gps || state.upcoming || state.arrived || state.needsRerouteAction()) return null
    val leg = state.journey.legsList.getOrNull(state.legIndex) ?: return null
    if (!leg.hasWalk() || leg.walk.directionsUnavailable) return null
    val nextDepMs = state.nextDepMs ?: return null
    val leftM = state.walk?.leftM ?: leg.walk.distanceM
    if (leftM < 30) return null
    val leftS = (nextDepMs - nowMs) / 1000.0
    if (leftS <= -30.0 || leftS > 20 * 60.0) return null
    val walkS = state.legEndMs?.takeIf { it > nowMs }?.let { (it - nowMs) / 1000.0 } ?: (leftM / (4.7 / 3.6))
    val spareS = leftS - walkS
    return when {
        spareS < 0.0 -> {
            val shortMin = max(1, (-spareS / 60.0).roundToInt())
            HurryCue(
                text = followPhrase("Hurry: about {1} min short", language, tr, shortMin),
                level = HurryLevel.LATE,
            )
        }
        spareS < 180.0 -> {
            val m = floor(spareS / 60.0).toInt()
            val amount =
                if (m < 1) {
                    followPhrase("less than {1} min", language, tr, 1)
                } else {
                    "$m ${tr("min")}"
                }
            HurryCue(
                text = followPhrase("Hurry: {1} to spare", language, tr, amount),
                level = HurryLevel.TIGHT,
            )
        }
        else -> {
            val m = floor(spareS / 60.0).toInt()
            HurryCue(
                text = followPhrase("{1} min to spare", language, tr, m),
                level = HurryLevel.OK,
            )
        }
    }
}

/** Single unified model for the top live cue, eliminating duplicate header + body instruction cards. */
internal sealed interface GuidanceHeadline {
    val transitionKey: String

    data class Arrived(
        val destination: String,
        val arrivalClock: String?,
        val delayMin: Int,
    ) : GuidanceHeadline {
        override val transitionKey: String = "arrived"
    }

    data class Disruption(
        val title: String,
        val detail: String?,
        val ride: RideLeg?,
        val kindKey: String,
    ) : GuidanceHeadline {
        override val transitionKey: String = "disruption:$kindKey"
    }

    data class Walking(
        val legIndex: Int,
        val title: String,
        val stepDistance: String?,
        val instruction: String,
        val thenInstruction: String?,
        val remainingDistance: String?,
        val kind: WalkStepKind,
        val rawStepText: String,
        val stepIndex: Int,
        val nextRide: RideLeg?,
        val nextCall: StopCall?,
        val nextDepClock: String?,
        val nextInMinutes: String?,
        val nextDelayMin: Int,
        val hurry: HurryCue?,
        val directionsUnavailable: Boolean,
        val platformChangedAlert: Boolean,
    ) : GuidanceHeadline {
        override val transitionKey: String = "walk:$legIndex:${if (directionsUnavailable) "unavail" else "ok"}"
    }

    data class WaitingForRide(
        val legIndex: Int,
        val ride: RideLeg,
        val stationName: String,
        val depClock: String?,
        val inMinutes: String?,
        val delayMin: Int,
        val platformChangedFrom: String?,
        val sectorsLabel: String?,
        val sideText: String?,
        val thenStop: String?,
    ) : GuidanceHeadline {
        override val transitionKey: String = "wait:$legIndex"
    }

    data class OnBoardRide(
        val legIndex: Int,
        val ride: RideLeg,
        val exitRide: RideLeg,
        val getOffNext: Boolean,
        val exitStation: String,
        val exitClock: String?,
        val exitDelayMin: Int,
        val stopsToGo: Int?,
        val nextStop: String?,
        val nextStopClock: String?,
        val staysOnBoard: Boolean,
        val getOffNow: Boolean = false,
    ) : GuidanceHeadline {
        override val transitionKey: String = "board:$legIndex:$getOffNext:$getOffNow"
    }
}

/**
 * How many minutes later (or earlier) than scheduled it arrives: by the last ride's forecast, else against the plan.
 */
internal val FollowState.arrivalDelayMin: Int
    get() {
        journey.legsList
            .lastOrNull { it.hasRide() }
            ?.ride
            ?.to
            ?.delay(boarding = false)
            ?.let {
                return it
            }
        return if (arrivalMs != null && journey.arr > 0) shownMinutes(journey.plan.shownArr, (arrivalMs / 1000).toInt())
        else 0
    }

internal fun buildGuidanceHeadline(
    state: FollowState,
    nowMs: Long,
    language: String,
    tr: (String) -> String,
): GuidanceHeadline {
    val legs = state.journey.legsList
    val leg = legs.getOrNull(state.legIndex)

    if (state.arrived) {
        val dest = shownName(state.to, tr).ifBlank { followWord("Destination", language, tr) }
        val arrClock = state.arrivalMs?.let(FollowText::clock)
        return GuidanceHeadline.Arrived(dest, arrClock, state.arrivalDelayMin)
    }

    // Disruption / replan-needed cue (when no RideOffer has superseded OTHER_VEHICLE).
    if (state.offRoute) {
        return GuidanceHeadline.Disruption(
            title = tr("Off the route"),
            detail = if (state.rerouting) tr("Rerouting…") else tr("You are off the route."),
            ride = null,
            kindKey = "off",
        )
    }
    if (state.missedLeg != null) {
        val missedRide = legs.getOrNull(state.missedLeg)?.takeIf { it.hasRide() }?.ride
        val depSuffix = missedRide?.from?.depMs()?.let { " · ${FollowText.clock(it)}" }.orEmpty()
        return GuidanceHeadline.Disruption(
            title = if (missedRide != null) "${tr("Missed")} ${FollowText.line(missedRide)}" else tr("Missed"),
            detail = tr("Your ride has left without you.") + depSuffix,
            ride = missedRide,
            kindKey = "missed:${state.missedLeg}",
        )
    }
    if (FollowNotice.CANCELLED in state.notices) {
        val cancelledRide =
            legs.drop(state.legIndex.coerceAtLeast(0)).firstOrNull { it.hasRide() && it.ride.cancelled }?.ride
        return GuidanceHeadline.Disruption(
            title = tr("A ride on this journey is cancelled."),
            detail = cancelledRide?.headsign?.takeIf { it.isNotBlank() },
            ride = cancelledRide,
            kindKey = "cancelled",
        )
    }
    val currentRideUnavailable = leg != null && leg.hasRide() && !state.journey.availableRide(state.legIndex)
    if (currentRideUnavailable || FollowNotice.STOP_SKIPPED in state.notices) {
        val skippedRide =
            leg?.takeIf { it.hasRide() }?.ride
                ?: legs.drop(state.legIndex.coerceAtLeast(0)).firstOrNull { it.hasRide() }?.ride
        return GuidanceHeadline.Disruption(
            title = tr("This stop or journey is no longer available."),
            detail = null,
            ride = skippedRide,
            kindKey = "skipped",
        )
    }
    if (FollowNotice.CHANGE_TOO_TIGHT in state.notices) {
        val tightRide = legs.drop((state.legIndex + 1).coerceAtLeast(0)).firstOrNull { it.hasRide() }?.ride
        val depClock = tightRide?.from?.depMs()?.let { "${tr("Leaves")} ${FollowText.clock(it)}" }
        return GuidanceHeadline.Disruption(
            title = tr("Not enough time to change."),
            detail = depClock,
            ride = tightRide,
            kindKey = "tight",
        )
    }
    if (FollowNotice.OTHER_VEHICLE in state.notices && state.rideOffer == null) {
        return GuidanceHeadline.Disruption(
            title = tr("Looks like you are on another vehicle."),
            detail = tr("Replan from here?"),
            ride = null,
            kindKey = "other",
        )
    }

    if (leg != null && leg.hasRide()) {
        val r = leg.ride
        if (state.onBoard) {
            val exitIdx = state.journey.exitIndex(state.legIndex)
            val exitRide = state.journey.getLegs(exitIdx).ride
            val exitArrMs =
                if (exitIdx == state.legIndex) {
                    state.legEndMs ?: exitRide.to.arrMs()
                } else {
                    exitRide.to.arrMs()
                }
            return GuidanceHeadline.OnBoardRide(
                legIndex = state.legIndex,
                ride = r,
                exitRide = exitRide,
                getOffNext = state.getOffNext,
                exitStation = exitRide.to.quay.stationName,
                exitClock = exitArrMs?.let(FollowText::clock),
                exitDelayMin = exitRide.to.minutesFromSchedule(boarding = false) ?: 0,
                stopsToGo = state.stopsToGo,
                nextStop = state.nextStop,
                nextStopClock = state.nextStopAtMs?.let(FollowText::clock),
                staysOnBoard = exitIdx > state.legIndex,
                getOffNow = state.getOffNow,
            )
        } else {
            val depMs = state.nextDepMs ?: r.from.depMs()
            val quay = r.from.quay
            val changedFrom = r.from.plannedLabel.takeIf { isPlatformChanged(quay.label, it) }
            val sectors =
                quay.sectors
                    .trim()
                    .takeIf { it.isNotEmpty() }
                    ?.let { raw ->
                        val single = raw.count { it.isLetterOrDigit() } == 1
                        "${followWord(if (single) "Sector" else "Sectors", language, tr)} $raw"
                    }
            val side =
                if (quay.hasSide()) {
                    formatQuaySide(quay.side, language, tr).takeIf { it.isNotBlank() }
                } else null
            val firstStopSkipped = (r.intermediateList.firstOrNull() ?: r.to).skipped
            val thenStop =
                r.towards.takeIf { !firstStopSkipped && it.isNotBlank() }
                    ?: r.intermediateList.firstOrNull { !it.skipped }?.quay?.stationName
            return GuidanceHeadline.WaitingForRide(
                legIndex = state.legIndex,
                ride = r,
                stationName = quay.stationName,
                depClock = depMs?.let(FollowText::clock),
                inMinutes = depMs?.let { FollowText.inMinutes(it, nowMs, tr) },
                delayMin = r.from.minutesFromSchedule(boarding = true) ?: 0,
                platformChangedFrom = changedFrom,
                sectorsLabel = sectors,
                sideText = side,
                thenStop = thenStop?.takeIf { it.isNotBlank() },
            )
        }
    }

    // Walking / changing on foot (or empty leg list fallback)
    val walk = leg?.takeIf { it.hasWalk() }?.walk
    val unavail = walk?.directionsUnavailable == true
    val platAlert =
        unavail &&
            state.journey.alertsList.any {
                it.hasLeg() && it.leg == state.legIndex && it.text == PLATFORM_CHANGED
            }
    val nextRide = legs.drop(state.legIndex + 1).firstOrNull { it.hasRide() }?.ride
    val isChange = nextRide != null && state.legIndex > 0 && legs[state.legIndex - 1].hasRide()
    val targetName =
        when {
            nextRide != null -> nextRide.from.quay.stationName
            else ->
                shownName(state.to, tr)
                    .ifBlank { walk?.to?.name.orEmpty() }
                    .ifBlank { followWord("Destination", language, tr) }
        }
    val walkTitle =
        when {
            unavail -> tr("Walking directions unavailable")
            isChange -> "${tr("Change at")} $targetName"
            else -> "${tr("Walk to")} $targetName"
        }
    val g = state.walk?.takeUnless { unavail }
    val stepDist = g?.takeIf { it.distanceM in 1 until it.leftM }?.let { FollowText.distance(it.distanceM) }
    val instruction =
        when {
            unavail -> if (platAlert) tr(PLATFORM_CHANGED) else tr("Walking directions unavailable")
            g != null -> localizeWalkInstruction(g.text, language, tr)
            else -> walkTitle
        }
    val thenText = g?.then?.takeIf { it.isNotBlank() }?.let { localizeWalkInstruction(it, language, tr) }
    val leftDist =
        when {
            g != null && g.leftM > 0 -> FollowText.distance(g.leftM)
            !unavail && walk != null && walk.distanceM > 0 -> FollowText.distance(walk.distanceM)
            else -> null
        }
    val nextDepMs = state.nextDepMs ?: nextRide?.from?.depMs()
    return GuidanceHeadline.Walking(
        legIndex = state.legIndex,
        title = walkTitle,
        stepDistance = stepDist,
        instruction = instruction,
        thenInstruction = thenText,
        remainingDistance = leftDist,
        kind = g?.kind ?: WalkStepKind.WALK_STEP_KIND_WALK,
        rawStepText = g?.text.orEmpty(),
        stepIndex = g?.stepIndex ?: -1,
        nextRide = nextRide,
        nextCall = nextRide?.from,
        nextDepClock = nextDepMs?.let(FollowText::clock),
        nextInMinutes = nextDepMs?.let { FollowText.inMinutes(it, nowMs, tr) },
        nextDelayMin = nextRide?.from?.minutesFromSchedule(boarding = true) ?: 0,
        hurry = computeHurryCue(state, nowMs, language, tr),
        directionsUnavailable = unavail,
        platformChangedAlert = platAlert,
    )
}

/** Honest positioning & freshness summary line. */
internal data class StatusSummary(
    val text: String,
    val isGps: Boolean,
    val isLive: Boolean,
    val isWarning: Boolean,
)

internal fun buildStatusSummary(
    state: FollowState,
    tr: (String) -> String,
    language: String = "en",
): StatusSummary {
    val fresh = state.hasFreshTimes()
    val parts = ArrayList<String>(5)
    parts +=
        when {
            state.gps -> followWord("Following by GPS", language, tr)
            fresh -> followWord("Estimated position", language, tr)
            else -> followWord("Using planned times", language, tr)
        }
    if (state.gps) state.accuracyM?.let { parts += "± ${it.toInt()} m" }
    if (state.rerouting) parts += tr("Rerouting…")
    when {
        state.offline -> parts += tr("No connection")
        state.liveStale && state.liveAtMs != null ->
            parts += "${tr("Last live update")} ${FollowText.clock(state.liveAtMs)}"
        fresh && state.liveAtMs != null ->
            parts += "${followWord("Live times", language, tr)} ${FollowText.clock(state.liveAtMs)}"
    }
    if (state.upcoming) {
        state.journey.legsList.firstOrNull()?.let { first ->
            val startMs = if (first.hasRide()) first.ride.from.depMs() else secs(first.walk.dep)
            startMs?.let { parts += "${followWord("Starts", language, tr)} ${FollowText.clock(it)}" }
        }
    }
    return StatusSummary(
        text = parts.filter { it.isNotBlank() }.joinToString(" · "),
        isGps = state.gps && !state.offline,
        isLive = fresh,
        isWarning = state.offline || state.liveStale,
    )
}

/** When they arrive by the offer, and how much that is later or earlier. */
internal fun formatOfferArrivalText(offer: RideOffer, language: String, tr: (String) -> String): String {
    val later = offer.says.later.toInt()
    val delta =
        when {
            later >= 1 -> " " + followPhrase("({1} min later)", language, tr, later)
            later <= -1 -> " " + followPhrase("({1} min earlier)", language, tr, -later)
            else -> ""
        }
    return "${tr("Arrival")} ${FollowText.clock(offer.says.arrival.toLong())}$delta"
}

/**
 * Key for discrete TalkBack polite announcements on guidance transitions. Never changes on clock ticks or continuous
 * metre updates so TalkBack is never spammed.
 */
internal fun discreteAnnouncementKey(state: FollowState): String =
    when {
        state.arrived -> "arrived"
        state.offRoute -> "off_route"
        state.missedLeg != null -> "missed:${state.missedLeg}"
        state.getOffNow -> "alight_now:${state.legIndex}"
        state.getOffNext -> "alight_next:${state.legIndex}"
        state.walk != null && state.journey.legsList.getOrNull(state.legIndex)?.hasWalk() == true ->
            "walk:${state.legIndex}:${state.walk.stepIndex}"
        state.onBoard -> "onboard:${state.legIndex}"
        else -> "leg:${state.legIndex}"
    }

internal fun discreteAnnouncementText(
    state: FollowState,
    language: String,
    tr: (String) -> String,
): String? =
    when {
        state.arrived -> listOf(tr("Arrived"), shownName(state.to, tr)).filter { it.isNotBlank() }.joinToString(" · ")
        state.offRoute -> tr("You are off the route.")
        state.missedLeg != null -> tr("Your ride has left without you.")
        state.getOffNow || state.getOffNext -> {
            val exitIdx = state.journey.exitIndex(state.legIndex.coerceIn(0, max(0, state.journey.legsCount - 1)))
            val exitStation =
                state.journey.legsList
                    .getOrNull(exitIdx)
                    ?.takeIf { it.hasRide() }
                    ?.ride
                    ?.to
                    ?.quay
                    ?.stationName
                    .orEmpty()
            val word = if (state.getOffNow) tr("Get off now") else tr("Get off at the next stop")
            listOf(word, exitStation).filter { it.isNotBlank() }.joinToString(" · ")
        }
        state.walk != null && state.journey.legsList.getOrNull(state.legIndex)?.hasWalk() == true -> {
            val g = state.walk
            val dir = localizeWalkInstruction(g.text, language, tr)
            if (g.distanceM in 1 until g.leftM) "${FollowText.distance(g.distanceM)}: $dir" else dir
        }
        else -> null
    }

/** Keep the destination and any upcoming manoeuvre, including its distance. */
internal fun GuidanceHeadline.withHill(hill: String?): GuidanceHeadline =
    when {
        hill == null || this !is GuidanceHeadline.Walking || directionsUnavailable -> this
        instruction == title || (kind == WalkStepKind.WALK_STEP_KIND_ARRIVE && stepDistance == null) ->
            copy(instruction = hill)
        else -> copy(title = "$hill · $title")
    }
