package app.omniroute.santiago.journeys

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.rounded.ConfirmationNumber
import androidx.compose.material.icons.rounded.People
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.tracking.followStopLabel
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.Quay
import kante.v1.RideLeg
import kotlin.math.roundToInt

/**
 * Unavailable actions stay out of the sheet. Leg and walking step indices always correspond to the underlying protocol
 * message, even when through-service rides are grouped.
 */
data class JourneyActions(
    val onFollow: (() -> Unit)? = null,
    val onShare: (() -> Unit)? = null,
    val onSave: (() -> Unit)? = null,
    val onReminder: (() -> Unit)? = null,
    val onTickets: (() -> Unit)? = null,
    val onStation: ((Quay) -> Unit)? = null,
    val onTrain: ((RideLeg) -> Unit)? = null,
    val onLeg: ((Int) -> Unit)? = null,
    val onStep: ((Int, Int) -> Unit)? = null,
    val onAr: (() -> Unit)? = null,
    val onMore: (() -> Unit)? = null,
    val onStationWalk: ((Quay, Quay) -> Unit)? = null,
    val onOverview: (() -> Unit)? = null,
    val onFollowVehicle: ((RideLeg) -> Unit)? = null,
    val onStationRoute: ((String, StationPoint, StationPoint) -> Unit)? = null,
    /** Coach order and crowding at each train's boarding stop, inline in the ride. Null: not shown. */
    val boarding: BoardingFormationSource? = null,
    /** Opens the station 3D view at a boarding platform with the coaches the ride's strip shows (null: none known). */
    val onPlatform3D: ((Quay, BoardingCoaches?) -> Unit)? = null,
    /**
     * Like [onStationWalk], with the coaches of the train boarded after the change (null: none known); used in place of
     * it when set.
     */
    val onStationWalkBoarding: ((Quay, Quay, BoardingCoaches?) -> Unit)? = null,
    val stationWalkPrefs: StationRouter.Prefs? = null,
    /** Viable startable alternative already in the current plan when this journey cannot start. */
    val alternative: Journey? = null,
    /** Switch directly to a viable alternative journey from the current plan. */
    val onSelectAlternative: ((Journey) -> Unit)? = null,
    /** Replan this trip while preserving the user's accessibility, walk, mode and shelter constraints. */
    val onReplan: (() -> Unit)? = null,
)

/**
 * Chrome pinning decisions for [JourneyDetails]. Mirrors mobile web `.kj` and `.sheet-scroll-all`
 * (`index.html:1108-1120`, `apps/web/src/app/sheet.ts:202-209`), while keeping compact action buttons pinned on short
 * sheets (e.g. 360x640 MID) when they leave ample vertical scrolling room.
 */
internal data class DetailsChromeLayout(
    val pinHeader: Boolean,
    val pinActions: Boolean,
    val pinFare: Boolean,
)

internal fun decideDetailsChromeLayout(
    collapsed: Boolean,
    boundedHeight: Boolean,
    availableHeightPx: Int,
    headerHeightPx: Int,
    actionsHeightPx: Int,
    fareHeightPx: Int,
    hasActions: Boolean,
    hasFare: Boolean,
    minTimelineHeightPx: Int,
    minScrollViewportPx: Int,
): DetailsChromeLayout {
    if (collapsed) {
        return DetailsChromeLayout(pinHeader = true, pinActions = false, pinFare = false)
    }
    if (!boundedHeight || availableHeightPx <= 0) {
        return DetailsChromeLayout(pinHeader = false, pinActions = false, pinFare = false)
    }
    val maxPinnedWithHeaderPx = (availableHeightPx * 0.55f).roundToInt()
    fun fitsWithPinnedHeader(pinnedPx: Int): Boolean =
        pinnedPx <= maxPinnedWithHeaderPx && availableHeightPx - pinnedPx >= minTimelineHeightPx

    val effectiveActionsPx = if (hasActions) actionsHeightPx else 0
    val effectiveFarePx = if (hasFare) fareHeightPx else 0
    val fullFooterPx = effectiveActionsPx + effectiveFarePx

    // 1. Tall / ample sheet: pin header at top and actions + fare at bottom (full web layout).
    if (fitsWithPinnedHeader(headerHeightPx + fullFooterPx)) {
        return DetailsChromeLayout(
            pinHeader = true,
            pinActions = hasActions,
            pinFare = hasFare,
        )
    }
    // 2. Expanded fare form or tall fare pushes chrome over 55%, while header + action buttons still leave
    //    ample timeline height: keep header + actions pinned and let fare scroll cleanly without nested traps.
    if (hasFare && effectiveFarePx > 0 && fitsWithPinnedHeader(headerHeightPx + effectiveActionsPx)) {
        return DetailsChromeLayout(
            pinHeader = true,
            pinActions = hasActions,
            pinFare = false,
        )
    }
    // 3. Compact height (e.g. 360x640 rest MID) or large font scale: scroll header + timeline + fare together
    //    (like web .sheet-scroll-all) while keeping Start & basic actions pinned at the bottom if compact.
    val maxPinnedActionsOnlyPx = (availableHeightPx * 0.36f).roundToInt()
    if (
        hasActions &&
            effectiveActionsPx <= maxPinnedActionsOnlyPx &&
            availableHeightPx - effectiveActionsPx >= minScrollViewportPx
    ) {
        return DetailsChromeLayout(
            pinHeader = false,
            pinActions = true,
            pinFare = false,
        )
    }
    // 4. Ultra-compact height + large wrapped action bar: scroll everything in one unified container.
    return DetailsChromeLayout(
        pinHeader = false,
        pinActions = false,
        pinFare = false,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun JourneyDetails(
    journey: Journey,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    actions: JourneyActions = JourneyActions(),
    saved: Boolean = false,
    reminded: Boolean = false,
    lessOutside: Boolean = false,
    from: String = "",
    to: String = "",
    onClose: (() -> Unit)? = null,
    following: Boolean = false,
    stepFree: Boolean = false,
    collapsed: Boolean = false,
    onExpand: (() -> Unit)? = null,
    transferMarginS: Int = 0,
    fare: (@Composable () -> Unit)? = null,
    onOwnTiming: (() -> Unit)? = null,
    onJoin: (() -> Unit)? = null,
    sharedJourney: Boolean = false,
) {
    val kj = kjColors()
    val reducedMotion = reduceJourneyMotion()
    val parts = remember(journey) { journey.parts() }
    val changes = remember(parts) { transfers(parts) }
    val transferAt = remember(changes) { changes.associateBy { it.key } }
    val rides = remember(parts) { parts.filterIsInstance<Part.Ride>() }
    val ridesEmpty = rides.isEmpty()
    val firstRide = rides.firstOrNull()
    val outdoor = remember(journey, lessOutside) { journeyExposure(journey, lessOutside) }
    val now = journeyNow()
    val cannotStart = remember(journey, changes, now) { journeyCannotStartReason(journey, changes, now) }
    val ended = cannotStart == JourneyCannotStartReason.ENDED
    val canStart = cannotStart == JourneyCannotStartReason.NONE
    val hasMissed = cannotStart == JourneyCannotStartReason.MISSED
    val showBell = !following && actions.onReminder != null && (reminded || now < journey.dep && canStart)
    val aboard = journey.legsList.firstOrNull()?.let { it.hasRide() && it.ride.onboard } == true
    val longWalkLegs =
        remember(journey) {
            journey.alertsList
                .filter { it.kind == AlertKind.ALERT_KIND_LONG_WALK && it.hasLeg() }
                .mapTo(hashSetOf()) { it.leg }
        }
    val alerts = remember(journey, transferMarginS) { journey.detailAlerts(parts, changes, transferMarginS) }
    val paths = remember(parts) { previewPaths(parts) }
    var focusedLeg by rememberSaveable(journey.id, journey.legsCount, paths) { mutableIntStateOf(-1) }
    var focusedStep by rememberSaveable(journey.id, journey.legsCount, paths) { mutableIntStateOf(-1) }
    val preview =
        actions.copy(
            onLeg =
                actions.onLeg?.let { show ->
                    { index ->
                        focusedLeg = index
                        focusedStep = -1
                        show(index)
                    }
                },
            onStep =
                actions.onStep?.let { show ->
                    { index, step ->
                        focusedLeg = index
                        focusedStep = step
                        show(index, step)
                    }
                },
        )
    val overview: () -> Unit = {
        focusedLeg = -1
        focusedStep = -1
        actions.onOverview?.invoke()
        onExpand?.invoke()
    }

    // Identify which transfers render as parallel ladders and which walk indices they absorb.
    val ladderByTransferKey =
        remember(changes) {
            changes
                .mapNotNull { change ->
                    val stops = sharedStops(change.before.legs.last())
                    if (stops.isNotEmpty()) change.key to stops else null
                }
                .toMap()
        }
    val ladderBeforeRide =
        remember(changes, ladderByTransferKey) {
            changes
                .mapNotNull { change ->
                    ladderByTransferKey[change.key]?.let { change.after.index to it }
                }
                .toMap()
        }
    val ladderAfterRide =
        remember(changes, ladderByTransferKey) {
            changes
                .mapNotNull { change ->
                    ladderByTransferKey[change.key]?.let { change.before.index to it }
                }
                .toMap()
        }
    val absorbedWalks =
        remember(changes, ladderByTransferKey) {
            buildSet {
                for (change in changes) {
                    if (change.key in ladderByTransferKey) {
                        change.walks.forEach { add(it.index) }
                    }
                }
            }
        }
    val singleWalkTransfer =
        remember(changes, ladderByTransferKey) {
            changes
                .filter { it.key !in ladderByTransferKey && it.walks.size == 1 }
                .associateBy { it.walks.single().index }
        }

    val coachMap = rememberBoardingCoachMap(journey.id)
    val strips = remember(collapsed, coachMap) { BoardingStrips(active = !collapsed, coaches = coachMap) }

    val durationText = shownDuration(journey.dep, journey.shownArr)
    val modeSummary =
        if (ridesEmpty) {
            if (journey.walkM > 0) distance(journey.walkM) + " " + tr("on foot") else tr("On foot")
        } else {
            changeLabel(rides.size - 1)
        }
    val outsideSummary =
        if (outdoor != null) {
            " · " + phrase("{1} min outside", (outdoor.seconds / 60).roundToInt())
        } else ""
    val nights = swissDate(journey.shownArr).toEpochDay() - swissDate(journey.dep).toEpochDay()

    val firstDep = journey.firstDepartureEpoch()
    val gone = !aboard && (firstDep - now) < -45
    val delay = journey.startDelay()
    val leftOut = journey.leftOut
    val disruptedHeader = journey.cancelled || hasMissed || leftOut != null
    val headerActText =
        when {
            ended -> tr("This journey has ended")
            journey.cancelled -> tr("Cancelled")
            hasMissed ->
                changes
                    .firstOrNull { it.missed }
                    ?.after
                    ?.let { late ->
                        phrase("Not enough time to change at {1}", late.from.quay.stationName) +
                            " · " +
                            phrase("{1} leaves {2}", lineLabel(late.first.line), swissTime(late.from.departure))
                    } ?: tr("Missed connection")
            leftOut != null -> phrase("{1} no longer stops at {2}", lineLabel(leftOut.first.line), leftOut.second)
            aboard && firstRide != null -> phrase("On board · get off at {1}", firstRide.to.quay.stationName)
            else -> departureMessage(journey, now)
        }
    val headerActColor =
        when {
            ended -> kj.ink3
            disruptedHeader -> kj.alarm
            gone -> kj.ink3
            aboard -> kj.ok
            delay != null && delay > 0 -> kj.alarm
            delay != null -> kj.ok
            else -> kj.ink
        }
    val headerActWeight = if (ended || gone) FontWeight.Normal else FontWeight.Bold

    val resolvedActions = rememberFooterActions(actions, ridesEmpty, saved, ended, following, canStart)
    val activeFare = fare?.takeIf { !ridesEmpty }
    val currentFare by rememberUpdatedState(activeFare)
    val movableFare =
        remember(activeFare != null) {
            if (activeFare == null) null else movableContentOf { currentFare?.invoke() }
        }

    val scrollState = rememberSaveable(journey.id, saver = ScrollState.Saver) { ScrollState(0) }
    var rawHeaderPx by remember(journey.id) { mutableIntStateOf(0) }
    var rawActionsPx by remember(journey.id) { mutableIntStateOf(0) }
    var rawFarePx by remember(journey.id) { mutableIntStateOf(0) }
    if (activeFare == null && rawFarePx != 0) {
        SideEffect { rawFarePx = 0 }
    }

    CompositionLocalProvider(LocalBoardingStrips provides strips) {
        BoxWithConstraints(modifier.fillMaxWidth()) {
            val density = LocalDensity.current
            val fontScale = density.fontScale.coerceAtLeast(1f)
            val sheetWidth = maxWidth
            val boundedHeight = constraints.hasBoundedHeight
            val availableHeightPx = if (boundedHeight) constraints.maxHeight else 0

            val tightFooter = sheetWidth < 383.dp && (resolvedActions.count >= 5 || fontScale >= 1.15f)
            val footerHPad = if (tightFooter) 12.dp else 16.dp
            val footerVPad = 6.dp
            val footerDivider = 1.dp
            val fareGap = 6.dp
            val footerFramePx = with(density) { (footerDivider + footerVPad * 2).roundToPx() }
            val fareGapPx = with(density) { fareGap.roundToPx() }

            val useCompactHeader = !collapsed && !following && sheetWidth >= 384.dp && fontScale < 1.2f
            val estHeaderPx =
                with(density) {
                    val baseDp =
                        when {
                            collapsed -> 76f
                            following -> 80f
                            useCompactHeader -> 90f
                            else -> 108f
                        }
                    (baseDp * fontScale).dp.roundToPx()
                }
            val estActionsRowPx =
                with(density) {
                    (if (fontScale >= 1.35f && resolvedActions.count >= 4) 96.dp else 44.dp).roundToPx()
                }
            val headerHeightPx = if (rawHeaderPx > 0) rawHeaderPx else estHeaderPx
            val actionsHeightPx =
                if (!resolvedActions.hasButtons) 0
                else {
                    (if (rawActionsPx > 0) rawActionsPx else estActionsRowPx) + footerFramePx
                }
            val fareHeightPx =
                if (activeFare == null || rawFarePx <= 0) 0
                else {
                    rawFarePx + (if (resolvedActions.hasButtons) fareGapPx else footerFramePx)
                }
            val minTimelineHeightPx =
                with(density) {
                    (196f * fontScale.coerceIn(1f, 1.35f)).dp.roundToPx()
                }
            val minScrollViewportPx = with(density) { 144.dp.roundToPx() }

            val chrome =
                decideDetailsChromeLayout(
                    collapsed = collapsed,
                    boundedHeight = boundedHeight,
                    availableHeightPx = availableHeightPx,
                    headerHeightPx = headerHeightPx,
                    actionsHeightPx = actionsHeightPx,
                    fareHeightPx = fareHeightPx,
                    hasActions = resolvedActions.hasButtons,
                    hasFare = activeFare != null,
                    minTimelineHeightPx = minTimelineHeightPx,
                    minScrollViewportPx = minScrollViewportPx,
                )

            var lastHeaderPinned by remember(journey.id) { mutableStateOf(chrome.pinHeader) }
            LaunchedEffect(chrome.pinHeader) {
                if (lastHeaderPinned != chrome.pinHeader) {
                    val delta = rawHeaderPx
                    lastHeaderPinned = chrome.pinHeader
                    if (delta > 0) {
                        if (chrome.pinHeader) {
                            scrollState.scrollTo((scrollState.value - delta).coerceAtLeast(0))
                        } else if (scrollState.value > 0) {
                            scrollState.scrollTo(scrollState.value + delta)
                        }
                    }
                }
            }

            var lastFarePinned by remember(journey.id) { mutableStateOf(chrome.pinFare) }
            var prevRawFarePx by remember(journey.id) { mutableIntStateOf(0) }
            LaunchedEffect(chrome.pinFare, rawFarePx) {
                val fareExpandedOutOfFooter =
                    lastFarePinned && !chrome.pinFare && rawFarePx > prevRawFarePx && prevRawFarePx > 0
                lastFarePinned = chrome.pinFare
                prevRawFarePx = rawFarePx
                if (fareExpandedOutOfFooter) {
                    withFrameNanos {}
                    if (reducedMotion) scrollState.scrollTo(scrollState.maxValue)
                    else scrollState.animateScrollTo(scrollState.maxValue)
                }
            }

            @Composable
            fun HeaderSection() {
                Box(
                    modifier =
                        Modifier.fillMaxWidth().onSizeChanged { if (rawHeaderPx != it.height) rawHeaderPx = it.height },
                ) {
                    if (collapsed && focusedLeg >= 0 && focusedLeg in previewLegs(parts)) {
                        StepPreview(journey, parts, focusedLeg, focusedStep, preview, overview, onExpand)
                    } else {
                        val platCall =
                            firstRide?.from?.takeIf {
                                !aboard && !gone && !disruptedHeader && it.quay.label.isNotBlank()
                            }
                        val onReminder = actions.onReminder?.takeIf { showBell }
                        val headerDelay =
                            if (!ended && !gone && !aboard && !disruptedHeader && delay != null && delay != 0) delay
                            else null
                        val showActRow =
                            (!collapsed || following) &&
                                (headerActText.isNotEmpty() ||
                                    headerDelay != null ||
                                    platCall != null ||
                                    onReminder != null)
                        Column(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .padding(
                                        start = 10.dp,
                                        end = 10.dp,
                                        bottom =
                                            when {
                                                useCompactHeader -> 2.dp
                                                showActRow && onReminder != null -> 4.dp
                                                else -> 8.dp
                                            },
                                    ),
                        ) {
                            if (useCompactHeader) {
                                // Compact 2-row header on >= 384dp at normal font scale so mid-sheet shows the boarding
                                // step.
                                Row(
                                    modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    KjRoundButton(
                                        onClick = onBack,
                                        contentDescription = tr("All journeys"),
                                        icon = KIcons.Back,
                                    )
                                    FlowRow(
                                        modifier = Modifier.weight(1f).semantics(mergeDescendants = true) { heading() },
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        verticalArrangement = Arrangement.spacedBy(2.dp),
                                        itemVerticalAlignment = Alignment.Bottom,
                                    ) {
                                        Row(verticalAlignment = Alignment.Bottom) {
                                            val cancelledHeader = journey.cancelled && !aboard
                                            Text(
                                                text = swissTime(journey.dep) + " – " + swissTime(journey.shownArr),
                                                color = if (cancelledHeader) kj.ink3 else kj.ink,
                                                fontSize = 19.sp,
                                                lineHeight = 24.sp,
                                                fontWeight = FontWeight.Bold,
                                                letterSpacing = (-0.2).sp,
                                                textDecoration =
                                                    if (cancelledHeader) TextDecoration.LineThrough
                                                    else TextDecoration.None,
                                                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                                maxLines = 1,
                                            )
                                            if (nights > 0) {
                                                Text(
                                                    text = " +$nights",
                                                    color = kj.ink2,
                                                    fontSize = 12.sp,
                                                    fontWeight = FontWeight.SemiBold,
                                                )
                                            }
                                        }
                                        Text(
                                            text = "$durationText · $modeSummary$outsideSummary",
                                            color = kj.ink2,
                                            fontSize = 14.sp,
                                            lineHeight = 20.sp,
                                            fontWeight = FontWeight.Medium,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    if (onClose != null) {
                                        KjRoundButton(
                                            onClick = onClose,
                                            contentDescription = tr("Close journey"),
                                            icon = KIcons.Close,
                                        )
                                    }
                                }
                                Row(
                                    modifier =
                                        Modifier.fillMaxWidth()
                                            .padding(start = 6.dp)
                                            .heightIn(min = if (onReminder != null) 44.dp else 28.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    FlowRow(
                                        modifier =
                                            Modifier.weight(1f).padding(end = if (onReminder != null) 2.dp else 6.dp),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalArrangement = Arrangement.spacedBy(4.dp),
                                        itemVerticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        PartChain(
                                            parts = parts,
                                            longWalkLegs = longWalkLegs,
                                            fadeWidth = 20.dp,
                                            allowWrap = true,
                                        )
                                        if (headerActText.isNotEmpty() || headerDelay != null) {
                                            FlowRow(
                                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                                itemVerticalAlignment = Alignment.CenterVertically,
                                            ) {
                                                if (headerActText.isNotEmpty()) {
                                                    if (disruptedHeader || aboard) {
                                                        val pillBg = if (disruptedHeader) kj.alarmBg else kj.okBg
                                                        Box(
                                                            modifier =
                                                                Modifier.background(pillBg, RoundedCornerShape(6.dp))
                                                                    .padding(horizontal = 7.dp, vertical = 2.dp),
                                                        ) {
                                                            Text(
                                                                text = headerActText,
                                                                color = headerActColor,
                                                                fontSize = 14.sp,
                                                                lineHeight = 18.sp,
                                                                fontWeight = FontWeight.Bold,
                                                            )
                                                        }
                                                    } else {
                                                        Text(
                                                            text = headerActText,
                                                            color = headerActColor,
                                                            fontSize = 15.sp,
                                                            lineHeight = 19.sp,
                                                            fontWeight = headerActWeight,
                                                        )
                                                    }
                                                }
                                                if (headerDelay != null) {
                                                    DelayBadge(headerDelay, fontSize = 13.5.sp)
                                                }
                                            }
                                        }
                                        if (platCall != null) {
                                            PlatformBadge(
                                                call = platCall,
                                                long = false,
                                                bold = false,
                                                fontSize = 14.sp,
                                                maxWidth = (160f * fontScale).dp.coerceAtMost(260.dp),
                                            )
                                        }
                                    }
                                    if (onReminder != null) {
                                        KjRoundButton(
                                            onClick = onReminder,
                                            contentDescription =
                                                tr(
                                                    if (reminded) "Reminder set: cancel it"
                                                    else "Remind me when to leave",
                                                ),
                                            icon = KIcons.Bell,
                                            containerColor = if (reminded) kj.accentInk else kj.tonal,
                                            contentColor = if (reminded) kj.surface else kj.ink,
                                            selected = reminded,
                                        )
                                    }
                                }
                            } else {
                                // Row 1 (.sheet-title): Back · leg chain · Map/Expand
                                Row(
                                    modifier = Modifier.fillMaxWidth().heightIn(min = 40.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    KjRoundButton(
                                        onClick = onBack,
                                        contentDescription = tr("All journeys"),
                                        icon = KIcons.Back,
                                    )
                                    PartChain(
                                        parts = parts,
                                        modifier =
                                            Modifier.weight(1f).expandOnTap(collapsed, onExpand).semantics(
                                                mergeDescendants = true,
                                            ) {
                                                heading()
                                            },
                                        longWalkLegs = longWalkLegs,
                                        fadeWidth = 28.dp,
                                        allowWrap = !collapsed,
                                    )
                                    if (collapsed && onExpand != null) {
                                        KjRoundButton(
                                            onClick = onExpand,
                                            contentDescription = tr("Journey details"),
                                            icon = KIcons.Up,
                                        )
                                    } else if (!collapsed && onClose != null) {
                                        KjRoundButton(
                                            onClick = onClose,
                                            contentDescription = tr("Close journey"),
                                            icon = KIcons.Close,
                                        )
                                    }
                                }

                                // Row 2 (.jhead-times): departure – arrival · duration · changes · outside
                                if (!following) {
                                    FlowRow(
                                        modifier =
                                            Modifier.fillMaxWidth()
                                                .padding(start = 6.dp, end = 6.dp, top = 2.dp)
                                                .expandOnTap(collapsed, onExpand),
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        verticalArrangement = Arrangement.spacedBy(2.dp),
                                        itemVerticalAlignment = Alignment.Bottom,
                                    ) {
                                        Row(verticalAlignment = Alignment.Bottom) {
                                            val cancelledHeader = journey.cancelled && !aboard
                                            Text(
                                                text = swissTime(journey.dep) + " – " + swissTime(journey.shownArr),
                                                color = if (cancelledHeader) kj.ink3 else kj.ink,
                                                fontSize = 19.sp,
                                                lineHeight = 24.sp,
                                                fontWeight = FontWeight.Bold,
                                                letterSpacing = (-0.2).sp,
                                                textDecoration =
                                                    if (cancelledHeader) TextDecoration.LineThrough
                                                    else TextDecoration.None,
                                                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                                maxLines = 1,
                                            )
                                            if (nights > 0) {
                                                Text(
                                                    text = " +$nights",
                                                    color = kj.ink2,
                                                    fontSize = 12.sp,
                                                    fontWeight = FontWeight.SemiBold,
                                                )
                                            }
                                        }
                                        Text(
                                            text = "$durationText · $modeSummary$outsideSummary",
                                            color = kj.ink2,
                                            fontSize = 14.sp,
                                            lineHeight = 20.sp,
                                            fontWeight = FontWeight.Medium,
                                            maxLines = if (collapsed) 1 else 3,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                }

                                // Row 3 (.jhead-act): countdown/status + delay + platform + reminder bell
                                if (showActRow) {
                                    FlowRow(
                                        modifier =
                                            Modifier.fillMaxWidth()
                                                .padding(
                                                    start = 6.dp,
                                                    end = 0.dp,
                                                    top = if (onReminder != null) 0.dp else 2.dp,
                                                ),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalArrangement = Arrangement.spacedBy(4.dp),
                                        itemVerticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        if (headerActText.isNotEmpty() || headerDelay != null) {
                                            FlowRow(
                                                modifier = Modifier.padding(end = 8.dp),
                                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                                itemVerticalAlignment = Alignment.CenterVertically,
                                            ) {
                                                if (headerActText.isNotEmpty()) {
                                                    if (disruptedHeader || aboard) {
                                                        val pillBg = if (disruptedHeader) kj.alarmBg else kj.okBg
                                                        Box(
                                                            modifier =
                                                                Modifier.background(pillBg, RoundedCornerShape(6.dp))
                                                                    .padding(horizontal = 7.dp, vertical = 2.dp),
                                                        ) {
                                                            Text(
                                                                text = headerActText,
                                                                color = headerActColor,
                                                                fontSize = 14.sp,
                                                                lineHeight = 18.sp,
                                                                fontWeight = FontWeight.Bold,
                                                            )
                                                        }
                                                    } else {
                                                        Text(
                                                            text = headerActText,
                                                            color = headerActColor,
                                                            fontSize = 16.sp,
                                                            lineHeight = 20.sp,
                                                            fontWeight = headerActWeight,
                                                        )
                                                    }
                                                }
                                                if (headerDelay != null) {
                                                    DelayBadge(headerDelay, fontSize = 14.sp)
                                                }
                                            }
                                        } else {
                                            Spacer(Modifier.width(1.dp))
                                        }
                                        if (platCall != null || onReminder != null) {
                                            val maxPlatWidth = (160f * fontScale).dp.coerceAtMost(260.dp)
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                            ) {
                                                if (platCall != null) {
                                                    PlatformBadge(
                                                        call = platCall,
                                                        long = true,
                                                        bold = false,
                                                        fontSize = 15.sp,
                                                        maxWidth = maxPlatWidth,
                                                        modifier =
                                                            Modifier.padding(
                                                                end = if (onReminder != null) 0.dp else 6.dp,
                                                            ),
                                                    )
                                                }
                                                if (onReminder != null) {
                                                    KjRoundButton(
                                                        onClick = onReminder,
                                                        contentDescription =
                                                            tr(
                                                                if (reminded) "Reminder set: cancel it"
                                                                else "Remind me when to leave",
                                                            ),
                                                        icon = KIcons.Bell,
                                                        containerColor = if (reminded) kj.accentInk else kj.tonal,
                                                        contentColor = if (reminded) kj.surface else kj.ink,
                                                        selected = reminded,
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Column(Modifier.fillMaxWidth()) {
                // ---- Pinned .sheet-head (when ample vertical space or collapsed peek) ----
                if (chrome.pinHeader) {
                    HeaderSection()
                }

                // ---- .sheet-body (unified .tl timeline, plus header/fare/footer when compact or large text) ----
                val scrollMod =
                    if (boundedHeight) {
                        Modifier.fillMaxWidth()
                            .weight(1f, fill = !collapsed && (chrome.pinActions || chrome.pinFare))
                            .verticalScroll(scrollState)
                            .listWhenExpanded(collapsed)
                    } else {
                        Modifier.fillMaxWidth().listWhenExpanded(collapsed)
                    }
                Column(modifier = scrollMod) {
                    if (!chrome.pinHeader) {
                        HeaderSection()
                    } else {
                        Spacer(Modifier.height(4.dp))
                    }

                    if (!collapsed && focusedLeg >= 0 && actions.onOverview != null) {
                        key("overview") {
                            KjPillButton(
                                onClick = overview,
                                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 2.dp, bottom = 8.dp),
                            ) {
                                Icon(KIcons.Map, contentDescription = null, modifier = Modifier.size(16.dp))
                                Text(tr("Show full journey"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                            }
                        }
                    }
                    if (!collapsed && !following && !canStart) {
                        key("recovery") {
                            JourneyRecoveryCard(
                                reason = cannotStart,
                                alternative = actions.alternative,
                                onSelectAlternative = actions.onSelectAlternative,
                                onReplan = actions.onReplan,
                                onAllJourneys = onBack,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                            )
                        }
                    }
                    if (
                        (sharedJourney || onOwnTiming != null) && onJoin != null && !ended && !following && !ridesEmpty
                    ) {
                        KjPillButton(
                            onClick = onJoin,
                            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                            containerColor = kj.brand,
                            contentColor = kj.onBrand,
                        ) {
                            Icon(Icons.Rounded.People, null, Modifier.size(18.dp))
                            Text(tr("Join this trip"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                    if (onOwnTiming != null) {
                        key("sender-timing") {
                            Surface(
                                shape = RoundedCornerShape(14.dp),
                                color = kj.card,
                                border = BorderStroke(1.dp, kj.line),
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                            ) {
                                Column(
                                    Modifier.fillMaxWidth().padding(12.dp),
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.Top,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Icon(
                                            KIcons.Info,
                                            contentDescription = null,
                                            modifier = Modifier.padding(top = 1.dp).size(16.dp),
                                            tint = kj.ink2,
                                        )
                                        Text(
                                            text =
                                                tr(
                                                    "Timed with the sender's settings: your walks and changes may take longer.",
                                                ),
                                            color = kj.ink2,
                                            fontSize = 13.5.sp,
                                            lineHeight = 18.sp,
                                        )
                                    }
                                    KjPillButton(onClick = onOwnTiming, minHeight = 38.dp, horizontalPadding = 14.dp) {
                                        Text(
                                            tr("Plan with my settings"),
                                            fontSize = 14.sp,
                                            fontWeight = FontWeight.Bold,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    if (alerts.top.isNotEmpty()) {
                        key("top-alerts") {
                            Column(
                                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                alerts.top.forEach { alert ->
                                    if (alert.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE) {
                                        KjNoticeBanner(
                                            message = instructionText(alert.text),
                                            severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE,
                                        )
                                    } else {
                                        Text(
                                            text = instructionText(alert.text),
                                            color = kj.ink2,
                                            fontSize = 14.sp,
                                            lineHeight = 18.sp,
                                        )
                                    }
                                }
                            }
                        }
                    }

                    // Origin place row (.tl-place.from) when trip starts on foot
                    val firstPart = parts.firstOrNull()
                    if (firstPart is Part.Foot && from.isNotBlank()) {
                        key("origin") {
                            PlaceRow(time = firstPart.walk.dep, name = from, isOrigin = true)
                        }
                    }

                    parts.forEachIndexed { i, part ->
                        val transfer = transferAt[part.index]
                        val ladderStops = transfer?.let { ladderByTransferKey[it.key] }
                        if (transfer != null && ladderStops != null) {
                            key("ladder:" + transfer.key) {
                                TransferLadder(
                                    change = transfer,
                                    stops = ladderStops,
                                    actions = preview,
                                    wait = outdoor?.beforeLeg?.get(transfer.after.index),
                                    transferMarginS = transferMarginS,
                                    stepFree = stepFree,
                                    walkWarnings = transfer.walks.flatMap { alerts.byWalk[it.index].orEmpty() },
                                    activeLeg = focusedLeg,
                                    activeStep = focusedStep,
                                )
                            }
                        } else if (transfer != null && transfer.walks.size != 1) {
                            key("change:" + part.index) {
                                TransferBlock(
                                    transfer,
                                    preview,
                                    outdoor?.beforeLeg?.get(transfer.after.index),
                                    transferMarginS,
                                )
                            }
                        }

                        when (part) {
                            is Part.Ride ->
                                key("ride:" + part.index) {
                                    val next = rides.firstOrNull { it.index > part.index }
                                    RideBlock(
                                        part = part,
                                        next = next,
                                        actions = preview,
                                        stepFree = stepFree,
                                        beforeLadder = ladderBeforeRide[part.index],
                                        afterLadder = ladderAfterRide[part.index],
                                    )
                                }
                            is Part.Foot ->
                                if (part.index !in absorbedWalks) {
                                    val inlineTransfer = singleWalkTransfer[part.index]
                                    key("walk:" + part.index) {
                                        WalkBlock(
                                            part = part,
                                            actions = preview,
                                            start = "",
                                            end = if (i == parts.lastIndex) to else "",
                                            previous = parts.getOrNull(i - 1) as? Part.Ride,
                                            next = parts.getOrNull(i + 1) as? Part.Ride,
                                            long = part.index in longWalkLegs,
                                            stepFree = stepFree,
                                            transfer = inlineTransfer != null || transfer != null,
                                            warnings = alerts.byWalk[part.index].orEmpty(),
                                            activeStep = if (focusedLeg == part.index) focusedStep else -1,
                                            wait =
                                                (inlineTransfer?.after?.index ?: parts.getOrNull(i + 1)?.index)?.let {
                                                    outdoor?.beforeLeg?.get(it)
                                                },
                                            change = inlineTransfer,
                                            transferMarginS = transferMarginS,
                                            focused = focusedLeg == part.index,
                                        )
                                    }
                                }
                        }
                    }

                    // Destination place row (.tl-place.to) when trip ends on foot
                    val lastPart = parts.lastOrNull()
                    if (lastPart is Part.Foot && to.isNotBlank()) {
                        key("destination") {
                            PlaceRow(time = journey.shownArr, name = to, isOrigin = false)
                        }
                    }

                    // .foot-note: Total walking
                    if (journey.walkS > 0 && !ridesEmpty && !journey.unknownWalk) {
                        key("walking") {
                            val amount =
                                duration(journey.walkS) +
                                    if (journey.walkM > 0) " (" + distance(journey.walkM) + ")" else ""
                            Text(
                                text = phrase("Total walking: {1}", amount),
                                modifier = Modifier.padding(start = 24.dp, end = 24.dp, top = 16.dp, bottom = 4.dp),
                                color = kj.ink3,
                                fontSize = 12.sp,
                                lineHeight = 16.sp,
                            )
                        }
                    }

                    // Scrollable fare / footer when vertical budget cannot keep them pinned
                    if (!collapsed) {
                        if (!chrome.pinActions && (resolvedActions.hasButtons || movableFare != null)) {
                            Spacer(Modifier.height(12.dp))
                            JourneySheetFooter(
                                resolved = resolvedActions,
                                following = following,
                                canStart = canStart,
                                saved = saved,
                                sheetWidth = sheetWidth,
                                horizontalPadding = footerHPad,
                                verticalPadding = footerVPad,
                                fareGap = fareGap,
                                onActionsHeightChanged = { if (rawActionsPx != it) rawActionsPx = it },
                                onFareHeightChanged = { if (rawFarePx != it) rawFarePx = it },
                                fare = movableFare,
                            )
                        } else if (!chrome.pinFare && movableFare != null) {
                            CollapsibleFareSlot(
                                topSpacing = 12.dp,
                                bottomSpacing = 4.dp,
                                horizontalPadding = footerHPad,
                                showTopDivider = true,
                                dividerColor = kj.line,
                                onRawHeightChanged = { if (rawFarePx != it) rawFarePx = it },
                                content = movableFare,
                            )
                            Spacer(Modifier.height(12.dp))
                        } else {
                            Spacer(Modifier.height(16.dp))
                        }
                    } else {
                        Spacer(Modifier.height(16.dp))
                    }
                }

                // ---- Pinned .kj.sheet-foot (action bar + optional pinned fare row) ----
                if (!collapsed && (chrome.pinActions || chrome.pinFare)) {
                    JourneySheetFooter(
                        resolved = if (chrome.pinActions) resolvedActions else EmptyFooterActions,
                        following = following,
                        canStart = canStart,
                        saved = saved,
                        sheetWidth = sheetWidth,
                        horizontalPadding = footerHPad,
                        verticalPadding = footerVPad,
                        fareGap = fareGap,
                        onActionsHeightChanged = { if (rawActionsPx != it) rawActionsPx = it },
                        onFareHeightChanged = { if (rawFarePx != it) rawFarePx = it },
                        fare = if (chrome.pinFare) movableFare else null,
                    )
                }
            }
        }
    }
}

private data class ResolvedFooterActions(
    val onFollow: (() -> Unit)? = null,
    val onReplan: (() -> Unit)? = null,
    val onAr: (() -> Unit)? = null,
    val onTickets: (() -> Unit)? = null,
    val onShare: (() -> Unit)? = null,
    val onSave: (() -> Unit)? = null,
    val onMore: (() -> Unit)? = null,
) {
    val showAr: Boolean
        get() = onAr != null

    val showSave: Boolean
        get() = onSave != null

    val showTicket: Boolean
        get() = onTickets != null

    val hasPrimary: Boolean
        get() = onFollow != null || onReplan != null

    val count: Int = (if (hasPrimary) 1 else 0) + listOfNotNull(onAr, onTickets, onShare, onSave, onMore).size
    val hasButtons: Boolean
        get() = count > 0
}

private val EmptyFooterActions = ResolvedFooterActions()

@Composable
private fun rememberFooterActions(
    actions: JourneyActions,
    ridesEmpty: Boolean,
    saved: Boolean,
    ended: Boolean,
    following: Boolean,
    canStart: Boolean,
): ResolvedFooterActions =
    remember(actions, ridesEmpty, saved, ended, following, canStart) {
        ResolvedFooterActions(
            onFollow = actions.onFollow,
            onReplan = actions.onReplan?.takeIf { !following && !canStart },
            onAr = actions.onAr,
            onTickets = actions.onTickets?.takeIf { !ridesEmpty },
            onShare = actions.onShare,
            onSave = actions.onSave?.takeIf { saved || !ended },
            onMore = actions.onMore,
        )
    }

/**
 * Measures [content] at its true height without a nested scroll trap; collapses to 0x0 when [content] emits nothing.
 */
@Composable
private fun CollapsibleFareSlot(
    topSpacing: Dp,
    bottomSpacing: Dp = 0.dp,
    horizontalPadding: Dp = 0.dp,
    showTopDivider: Boolean = false,
    dividerColor: Color = Color.Transparent,
    onRawHeightChanged: (Int) -> Unit,
    content: @Composable () -> Unit,
) {
    val dividerGap = if (showTopDivider) 8.dp else 0.dp
    val dividerThickness = 1.dp
    Layout(
        content = {
            Box(
                modifier = Modifier.fillMaxWidth().onSizeChanged { onRawHeightChanged(it.height) },
            ) {
                content()
            }
        },
        modifier =
            Modifier.fillMaxWidth().drawBehind {
                if (showTopDivider && size.height > 0f) {
                    val strokePx = dividerThickness.toPx()
                    val padX = horizontalPadding.toPx()
                    val y = (topSpacing.toPx() - strokePx / 2f).coerceAtLeast(0f)
                    drawLine(
                        color = dividerColor,
                        start = Offset(padX, y),
                        end = Offset((size.width - padX).coerceAtLeast(padX), y),
                        strokeWidth = strokePx,
                    )
                }
            },
    ) { measurables, constraints ->
        val padX = (horizontalPadding.roundToPx() * 2).coerceAtMost(constraints.maxWidth)
        val childWidth = (constraints.maxWidth - padX).coerceAtLeast(0)
        val childConstraints =
            constraints.copy(
                minWidth = childWidth,
                maxWidth = childWidth,
                minHeight = 0,
            )
        val placeables = measurables.map { it.measure(childConstraints) }
        val contentHeight = placeables.sumOf { it.height }
        if (contentHeight == 0) {
            layout(0, 0) {
                for (p in placeables) {
                    p.placeRelative(0, 0)
                }
            }
        } else {
            val topPx = topSpacing.roundToPx() + dividerGap.roundToPx()
            val bottomPx = bottomSpacing.roundToPx()
            val totalHeight = (contentHeight + topPx + bottomPx).coerceAtMost(constraints.maxHeight)
            val xOffset = horizontalPadding.roundToPx()
            layout(constraints.maxWidth, totalHeight) {
                var y = topPx
                for (p in placeables) {
                    p.placeRelative(xOffset, y)
                    y += p.height
                }
            }
        }
    }
}

/** Matches `.kj.sheet-foot` + `.actionbar` (index.html:1117-1325, sheet-content.ts:1153-1186). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun JourneySheetFooter(
    resolved: ResolvedFooterActions,
    following: Boolean,
    canStart: Boolean,
    saved: Boolean,
    sheetWidth: Dp,
    horizontalPadding: Dp,
    verticalPadding: Dp,
    fareGap: Dp,
    onActionsHeightChanged: (Int) -> Unit,
    onFareHeightChanged: (Int) -> Unit,
    fare: (@Composable () -> Unit)?,
) {
    val kj = kjColors()
    val hasButtons = resolved.hasButtons
    if (!hasButtons && fare == null) return

    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val innerWidth = (sheetWidth - horizontalPadding * 2).coerceAtLeast(0.dp)
    val compact = innerWidth < 430.dp
    val narrow = innerWidth < 383.dp
    val tight = sheetWidth < 383.dp && (resolved.count >= 5 || fontScale >= 1.15f)
    val ticketIconOnly =
        (compact && resolved.showAr) ||
            (narrow && resolved.showSave) ||
            (compact && fontScale >= 1.25f && (resolved.showSave || resolved.onMore != null))
    val ticketShort = resolved.showSave || innerWidth < 410.dp
    val startHPad =
        when {
            tight || (narrow && resolved.showAr) -> 12.dp
            compact -> 16.dp
            else -> 20.dp
        }
    val colGap =
        when {
            tight -> 6.dp
            compact -> 8.dp
            else -> 12.dp
        }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = kj.surface,
    ) {
        Column(Modifier.fillMaxWidth()) {
            HorizontalDivider(thickness = 1.dp, color = kj.line)
            Column(
                modifier = Modifier.fillMaxWidth().padding(horizontal = horizontalPadding, vertical = verticalPadding),
            ) {
                if (hasButtons) {
                    FlowRow(
                        modifier =
                            Modifier.fillMaxWidth().heightIn(min = 44.dp).onSizeChanged {
                                onActionsHeightChanged(it.height)
                            },
                        horizontalArrangement = Arrangement.spacedBy(colGap),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        val onFollow = resolved.onFollow
                        val onReplan = resolved.onReplan
                        if (following && onFollow != null) {
                            val stop = tr("Stop")
                            KjPillButton(
                                onClick = onFollow,
                                containerColor = kj.tonal,
                                contentColor = kj.ink,
                                horizontalPadding = 16.dp,
                                contentDescription = tr("Stop following the trip"),
                            ) {
                                Text(
                                    text = followStopLabel(currentTranslationSnapshot().language) { stop },
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        } else if (!canStart && onReplan != null) {
                            KjPillButton(
                                onClick = onReplan,
                                containerColor = kj.navy,
                                contentColor = Color.White,
                                horizontalPadding = startHPad,
                            ) {
                                Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(18.dp))
                                Text(
                                    text = tr("Replan"),
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        } else if (onFollow != null) {
                            KjPillButton(
                                onClick = onFollow,
                                enabled = canStart,
                                containerColor = kj.brand,
                                contentColor = kj.onBrand,
                                horizontalPadding = startHPad,
                            ) {
                                Icon(KIcons.Nav, contentDescription = null, modifier = Modifier.size(18.dp))
                                Text(
                                    text = tr("Start"),
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        val onAr = resolved.onAr
                        if (onAr != null) {
                            KjPillButton(
                                onClick = onAr,
                                containerColor = kj.tonal,
                                contentColor = kj.ink,
                                horizontalPadding = 14.dp,
                                contentDescription = tr("AR camera"),
                            ) {
                                Text(
                                    text = if (currentTranslationSnapshot().language.startsWith("fr")) "RA" else "AR",
                                    modifier = Modifier.clearAndSetSemantics {},
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Bold,
                                    letterSpacing = 0.25.sp,
                                )
                            }
                        }
                        val onTickets = resolved.onTickets
                        if (onTickets != null) {
                            if (ticketIconOnly) {
                                KjRoundButton(
                                    onClick = onTickets,
                                    contentDescription = tr("Get a ticket for this journey on sbb.ch"),
                                    icon = KIcons.Ticket,
                                    visualSize = 44.dp,
                                )
                            } else {
                                KjPillButton(
                                    onClick = onTickets,
                                    containerColor = kj.tonal,
                                    contentColor = kj.ink,
                                    horizontalPadding = if (compact) 14.dp else 16.dp,
                                    contentDescription = tr("Get a ticket for this journey on sbb.ch"),
                                ) {
                                    Icon(KIcons.Ticket, contentDescription = null, modifier = Modifier.size(18.dp))
                                    Text(
                                        text = tr(if (ticketShort) "Ticket" else "Get ticket"),
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Bold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                        val onShare = resolved.onShare
                        if (onShare != null) {
                            KjRoundButton(
                                onClick = onShare,
                                contentDescription = tr("Share journey"),
                                icon = KIcons.Share,
                                visualSize = 44.dp,
                            )
                        }
                        val onSave = resolved.onSave
                        if (onSave != null) {
                            KjRoundButton(
                                onClick = onSave,
                                contentDescription = tr(if (saved) "Remove from saved journeys" else "Save journey"),
                                icon = if (saved) KIcons.BookmarkFilled else KIcons.Bookmark,
                                visualSize = 44.dp,
                                containerColor = if (saved) kj.okBg else kj.tonal,
                                contentColor = if (saved) kj.accentInk else kj.ink,
                                selected = saved,
                            )
                        }
                        val onMore = resolved.onMore
                        if (onMore != null) {
                            KjRoundButton(
                                onClick = onMore,
                                contentDescription = tr("More"),
                                icon = Icons.Default.MoreHoriz,
                                visualSize = 44.dp,
                            )
                        }
                    }
                }
                if (fare != null) {
                    CollapsibleFareSlot(
                        topSpacing = if (hasButtons) fareGap else 0.dp,
                        onRawHeightChanged = onFareHeightChanged,
                        content = fare,
                    )
                }
            }
        }
    }
}

/**
 * What to do instead of a journey that cannot start (cancelled, missed connection, a stop left out, or ended): the top
 * of the page says why. Offers a 1-tap switch to a viable alternative already in the current plan when available, and a
 * constraint-preserving Replan action so the traveller is never stranded at a dead Start button.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun JourneyRecoveryCard(
    reason: JourneyCannotStartReason,
    alternative: Journey?,
    onSelectAlternative: ((Journey) -> Unit)?,
    onReplan: (() -> Unit)?,
    onAllJourneys: () -> Unit,
    modifier: Modifier = Modifier,
) {
    if (reason == JourneyCannotStartReason.NONE) return
    val kj = kjColors()
    val severe = reason != JourneyCannotStartReason.ENDED
    val bg = if (severe) kj.alarmBg else kj.card
    val borderColor = if (severe) kj.alarm.copy(alpha = 0.45f) else kj.line

    Surface(
        shape = RoundedCornerShape(16.dp),
        color = bg,
        border = BorderStroke(1.dp, borderColor),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (alternative != null && onSelectAlternative != null) {
                val altParts = remember(alternative) { alternative.parts() }
                val altRides = remember(altParts) { altParts.filterIsInstance<Part.Ride>() }
                val altPlat = altRides.firstOrNull()?.from?.takeIf { it.quay.label.isNotBlank() }
                val altSummary =
                    if (altRides.isEmpty()) {
                        if (alternative.walkM > 0) distance(alternative.walkM) + " " + tr("on foot") else tr("On foot")
                    } else {
                        changeLabel(altRides.size - 1)
                    }
                val altTimes = swissTime(alternative.dep) + " – " + swissTime(alternative.shownArr)
                val altDuration = shownDuration(alternative.dep, alternative.shownArr)

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = tr("Next available connection"),
                        color = kj.ink2,
                        fontSize = 12.5.sp,
                        lineHeight = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Surface(
                        onClick = { onSelectAlternative(alternative) },
                        shape = RoundedCornerShape(12.dp),
                        color = kj.surface,
                        border = BorderStroke(1.dp, kj.line),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .heightIn(min = 56.dp)
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Column(
                                modifier = Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    PartChain(altParts, Modifier.weight(1f), fadeWidth = 12.dp)
                                    Text(
                                        text = altDuration,
                                        color = kj.ink2,
                                        fontSize = 13.5.sp,
                                        lineHeight = 18.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                        maxLines = 1,
                                    )
                                }
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                    itemVerticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = altTimes,
                                        color = kj.ink,
                                        fontSize = 16.sp,
                                        lineHeight = 20.sp,
                                        fontWeight = FontWeight.Bold,
                                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                        maxLines = 1,
                                    )
                                    if (altPlat != null) {
                                        PlatformBadge(altPlat, long = false, bold = false, fontSize = 13.sp)
                                    }
                                    Text(
                                        text = altSummary,
                                        color = kj.ink2,
                                        fontSize = 13.5.sp,
                                        lineHeight = 18.sp,
                                    )
                                }
                            }
                            Icon(
                                imageVector = KIcons.Right,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp),
                                tint = kj.ink2,
                            )
                        }
                    }
                }
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                if (onReplan != null) {
                    val primary = alternative == null || onSelectAlternative == null
                    KjPillButton(
                        onClick = onReplan,
                        containerColor = if (primary) kj.navy else kj.surface,
                        contentColor = if (primary) Color.White else kj.ink,
                        border = if (primary) null else BorderStroke(1.dp, kj.line),
                        minHeight = 40.dp,
                        horizontalPadding = 14.dp,
                    ) {
                        Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                        Text(tr("Replan"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                    }
                }
                KjPillButton(
                    onClick = onAllJourneys,
                    containerColor = kj.surface,
                    contentColor = kj.ink,
                    border = BorderStroke(1.dp, kj.line),
                    minHeight = 40.dp,
                    horizontalPadding = 14.dp,
                ) {
                    Icon(KIcons.Back, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text(tr("All journeys"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

/**
 * Tactile Swiss action sheet replacing the raw AlertDialog behind "More". Gives clear labels for trip actions (helpful
 * when narrow screens collapse footer controls to icons) and surfaces active travel constraints alongside planning and
 * map options.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun JourneyMoreSheet(
    journey: Journey,
    from: String,
    to: String,
    saved: Boolean,
    reminded: Boolean,
    following: Boolean,
    cannotStart: JourneyCannotStartReason,
    constraintsSummary: String,
    onDismiss: () -> Unit,
    onReplan: (() -> Unit)? = null,
    onReminder: (() -> Unit)? = null,
    onSave: (() -> Unit)? = null,
    onShare: (() -> Unit)? = null,
    onTickets: (() -> Unit)? = null,
    onFares: (() -> Unit)? = null,
    onJoin: (() -> Unit)? = null,
    onOptions: () -> Unit,
    onTime: () -> Unit,
) {
    val kj = kjColors()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = kj.surface,
        contentColor = kj.ink,
    ) {
        JourneyMoreSheetContent(
            journey = journey,
            from = from,
            to = to,
            saved = saved,
            reminded = reminded,
            following = following,
            cannotStart = cannotStart,
            constraintsSummary = constraintsSummary,
            onDismiss = onDismiss,
            onReplan = onReplan,
            onReminder = onReminder,
            onSave = onSave,
            onShare = onShare,
            onTickets = onTickets,
            onFares = onFares,
            onJoin = onJoin,
            onOptions = onOptions,
            onTime = onTime,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun JourneyMoreSheetContent(
    journey: Journey,
    from: String,
    to: String,
    saved: Boolean,
    reminded: Boolean,
    following: Boolean,
    cannotStart: JourneyCannotStartReason,
    constraintsSummary: String,
    onDismiss: () -> Unit,
    onReplan: (() -> Unit)? = null,
    onReminder: (() -> Unit)? = null,
    onSave: (() -> Unit)? = null,
    onShare: (() -> Unit)? = null,
    onTickets: (() -> Unit)? = null,
    onFares: (() -> Unit)? = null,
    onJoin: (() -> Unit)? = null,
    onOptions: () -> Unit,
    onTime: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val kj = kjColors()
    val parts = remember(journey) { journey.parts() }
    val canStart = cannotStart == JourneyCannotStartReason.NONE
    val routeTitle = if (from.isNotBlank() && to.isNotBlank()) "$from → $to" else tr("Journey")
    val tripTimeLine =
        swissTime(journey.dep) +
            " – " +
            swissTime(journey.shownArr) +
            " · " +
            shownDuration(journey.dep, journey.shownArr)
    val join = onJoin?.takeIf {
        !following && cannotStart != JourneyCannotStartReason.ENDED && parts.any { it is Part.Ride }
    }
    val hasTripActions =
        (!following && onReplan != null) ||
            join != null ||
            onReminder != null ||
            onSave != null ||
            onShare != null ||
            onTickets != null

    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(start = 16.dp, end = 16.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Sheet header with route, badges, and tabular time summary
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = routeTitle,
                    modifier = Modifier.semantics { heading() },
                    color = kj.ink,
                    fontSize = 18.sp,
                    lineHeight = 23.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                PartChain(parts, fadeWidth = 12.dp, allowWrap = true)
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = tripTimeLine,
                        color = kj.ink2,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Medium,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    )
                    when (cannotStart) {
                        JourneyCannotStartReason.CANCELLED -> KjTag(tr("Cancelled"), KjTagStyle.ALARM)
                        JourneyCannotStartReason.MISSED -> KjTag(tr("Missed connection"), KjTagStyle.ALARM)
                        JourneyCannotStartReason.LEFT_OUT -> KjTag(tr("Skipped"), KjTagStyle.ALARM)
                        JourneyCannotStartReason.ENDED -> KjTag(tr("This journey has ended"), KjTagStyle.NEUTRAL)
                        JourneyCannotStartReason.NONE -> Unit
                    }
                }
            }
            KjRoundButton(
                onClick = onDismiss,
                contentDescription = tr("Close"),
                icon = KIcons.Close,
            )
        }

        if (hasTripActions) {
            Text(
                text = tr("Journey"),
                modifier = Modifier.padding(start = 4.dp, top = 2.dp).semantics { heading() },
                color = kj.ink2,
                fontSize = 13.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
            )
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = kj.card,
                border = BorderStroke(1.dp, kj.line),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.fillMaxWidth()) {
                    var first = true
                    @Composable
                    fun dividerIfNeeded() {
                        if (!first)
                            HorizontalDivider(
                                modifier = Modifier.padding(start = 52.dp),
                                thickness = 1.dp,
                                color = kj.line,
                            )
                        first = false
                    }
                    if (!following && onReplan != null) {
                        dividerIfNeeded()
                        JourneySheetActionRow(
                            icon = Icons.Rounded.Refresh,
                            title = tr(if (!canStart) "Replan" else "Update route"),
                            accent = !canStart,
                            onClick = {
                                onDismiss()
                                onReplan()
                            },
                        )
                    }
                    if (join != null) {
                        dividerIfNeeded()
                        JourneySheetActionRow(
                            icon = Icons.Rounded.People,
                            title = tr("Join this trip"),
                            onClick = {
                                onDismiss()
                                join()
                            },
                        )
                    }
                    if (onReminder != null) {
                        dividerIfNeeded()
                        JourneySheetActionRow(
                            icon = KIcons.Bell,
                            title = tr(if (reminded) "Reminder set: cancel it" else "Remind me when to leave"),
                            accent = reminded,
                            onClick = {
                                onDismiss()
                                onReminder()
                            },
                        )
                    }
                    if (onSave != null) {
                        dividerIfNeeded()
                        JourneySheetActionRow(
                            icon = if (saved) KIcons.BookmarkFilled else KIcons.Bookmark,
                            title = tr(if (saved) "Remove from saved journeys" else "Save journey"),
                            accent = saved,
                            onClick = {
                                onDismiss()
                                onSave()
                            },
                        )
                    }
                    if (onShare != null) {
                        dividerIfNeeded()
                        JourneySheetActionRow(
                            icon = KIcons.Share,
                            title = tr("Share journey"),
                            onClick = {
                                onDismiss()
                                onShare()
                            },
                        )
                    }
                    if (onTickets != null) {
                        dividerIfNeeded()
                        JourneySheetActionRow(
                            icon = KIcons.Ticket,
                            title = tr("Get ticket"),
                            detail = "sbb.ch",
                            onClick = {
                                onDismiss()
                                onTickets()
                            },
                        )
                    }
                }
            }
        }

        Text(
            text = tr("Options"),
            modifier = Modifier.padding(start = 4.dp, top = 2.dp).semantics { heading() },
            color = kj.ink2,
            fontSize = 13.sp,
            lineHeight = 17.sp,
            fontWeight = FontWeight.SemiBold,
        )
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = kj.card,
            border = BorderStroke(1.dp, kj.line),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(Modifier.fillMaxWidth()) {
                if (onFares != null) {
                    JourneySheetActionRow(
                        icon = Icons.Rounded.ConfirmationNumber,
                        title = tr("Fare optimizer"),
                        onClick = {
                            onDismiss()
                            onFares()
                        },
                    )
                    HorizontalDivider(Modifier.padding(start = 52.dp), thickness = 1.dp, color = kj.line)
                }
                JourneySheetActionRow(
                    icon = Icons.Rounded.Tune,
                    title = tr("Travel options"),
                    detail = constraintsSummary,
                    onClick = {
                        onDismiss()
                        onOptions()
                    },
                )
                HorizontalDivider(Modifier.padding(start = 52.dp), thickness = 1.dp, color = kj.line)
                JourneySheetActionRow(
                    icon = Icons.Rounded.Schedule,
                    title = tr("Date and time"),
                    onClick = {
                        onDismiss()
                        onTime()
                    },
                )
            }
        }
    }
}

@Composable
private fun JourneySheetActionRow(
    icon: ImageVector,
    title: String,
    onClick: () -> Unit,
    detail: String = "",
    accent: Boolean = false,
) {
    val kj = kjColors()
    val tileBg = if (accent) kj.okBg else kj.tonal
    val iconTint = if (accent) kj.accentInk else kj.ink
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .heightIn(min = 52.dp)
                .clickable(role = Role.Button, onClick = onClick)
                .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(
            modifier = Modifier.size(30.dp).clip(RoundedCornerShape(8.dp)).background(tileBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(18.dp), tint = iconTint)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(
                text = title,
                color = if (accent) kj.accentInk else kj.ink,
                fontSize = 15.5.sp,
                lineHeight = 20.sp,
                fontWeight = if (accent) FontWeight.SemiBold else FontWeight.Medium,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (detail.isNotBlank()) {
                Text(
                    text = detail,
                    color = kj.ink2,
                    fontSize = 13.sp,
                    lineHeight = 17.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Icon(KIcons.Right, contentDescription = null, modifier = Modifier.size(15.dp), tint = kj.ink3)
    }
}
