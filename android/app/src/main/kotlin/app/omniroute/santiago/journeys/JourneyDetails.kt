package app.omniroute.santiago.journeys

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.Quay
import kante.v1.RideLeg
import kotlin.math.roundToInt

/** Unavailable actions stay out of the sheet. Leg and walking step indices always correspond
 * to the underlying protocol message, even when through-service rides are grouped. */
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
    /** Like [onStationWalk], with the coaches of the train boarded after the change (null: none known); used in
     *  place of it when set. */
    val onStationWalkBoarding: ((Quay, Quay, BoardingCoaches?) -> Unit)? = null,
    val stationWalkPrefs: StationRouter.Prefs? = null,
)

/** Chrome pinning decisions for [JourneyDetails]. Mirrors mobile web `.kj` and `.sheet-scroll-all`
 *  (`index.html:1108-1120`, `src/app/sheet.ts:202-209`), while keeping compact action buttons pinned
 *  on short sheets (e.g. 360x640 MID) when they leave ample vertical scrolling room. */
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
    if (hasActions &&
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
) {
    val kj = kjColors()
    val reducedMotion = reduceJourneyMotion()
    val parts = remember(journey) { journey.parts() }
    val changes = remember(parts) { transfers(parts) }
    val transferAt = remember(changes) { changes.associateBy { it.key } }
    val rides = remember(parts) { parts.filterIsInstance<Part.Ride>() }
    val ridesEmpty = rides.isEmpty()
    val firstRide = rides.firstOrNull()
    val shelters = rememberShelters(lessOutside)
    val outdoor = remember(journey, lessOutside, shelters) { journeyExposure(journey, lessOutside, shelters) }
    val now = journeyNow()
    val ended = now > journey.arr + 120
    val canStart = !ended && !journey.cancelled && !journey.missed && changes.none { it.missed }
    val showBell = !following && actions.onReminder != null && (reminded || now < journey.dep && !journey.cancelled)
    val aboard = journey.legsList.firstOrNull()?.let { it.hasRide() && it.ride.onboard } == true
    val longWalkLegs = remember(journey) {
        journey.alertsList
            .filter { it.kind == AlertKind.ALERT_KIND_LONG_WALK && it.hasLeg() }
            .mapTo(hashSetOf()) { it.leg }
    }
    val alerts = remember(journey, transferMarginS) { journey.detailAlerts(parts, changes, transferMarginS) }
    val paths = remember(parts) { previewPaths(parts) }
    var focusedLeg by rememberSaveable(journey.id, journey.legsCount, paths) { mutableIntStateOf(-1) }
    var focusedStep by rememberSaveable(journey.id, journey.legsCount, paths) { mutableIntStateOf(-1) }
    val preview = actions.copy(
        onLeg = actions.onLeg?.let { show ->
            { index ->
                focusedLeg = index
                focusedStep = -1
                show(index)
            }
        },
        onStep = actions.onStep?.let { show ->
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
    val ladderByTransferKey = remember(changes) {
        changes.mapNotNull { change ->
            val stops = sharedStops(change.before.legs.last())
            if (stops.isNotEmpty()) change.key to stops else null
        }.toMap()
    }
    val ladderBeforeRide = remember(changes, ladderByTransferKey) {
        changes.mapNotNull { change ->
            ladderByTransferKey[change.key]?.let { change.after.index to it }
        }.toMap()
    }
    val ladderAfterRide = remember(changes, ladderByTransferKey) {
        changes.mapNotNull { change ->
            ladderByTransferKey[change.key]?.let { change.before.index to it }
        }.toMap()
    }
    val absorbedWalks = remember(changes, ladderByTransferKey) {
        buildSet {
            for (change in changes) {
                if (change.key in ladderByTransferKey) {
                    change.walks.forEach { add(it.index) }
                }
            }
        }
    }
    val singleWalkTransfer = remember(changes, ladderByTransferKey) {
        changes.filter { it.key !in ladderByTransferKey && it.walks.size == 1 }
            .associateBy { it.walks.single().index }
    }

    val coachMap = rememberBoardingCoachMap(journey.id)
    val strips = remember(collapsed, coachMap) { BoardingStrips(active = !collapsed, coaches = coachMap) }

    val durationText = duration(journey.arr - journey.dep)
    val modeSummary = if (ridesEmpty) {
        if (journey.walkM > 0) distance(journey.walkM) + " " + tr("on foot") else tr("On foot")
    } else {
        changeLabel(rides.size - 1)
    }
    val outsideSummary = if (outdoor != null) {
        " · " + phrase("{1} min outside", (outdoor.seconds / 60).roundToInt())
    } else ""
    val nights = swissDate(journey.arr).toEpochDay() - swissDate(journey.dep).toEpochDay()

    val firstDep = journey.legsList.firstOrNull()?.let {
        if (it.hasRide()) it.ride.from.departure ?: journey.dep else journey.dep
    } ?: journey.dep
    val gone = !aboard && (firstDep - now) < -45
    val delay = firstRide?.from?.delay(true)
    val headerActText = when {
        ended -> tr("This journey has ended")
        aboard && firstRide != null -> phrase("On board · get off at {1}", firstRide.to.quay.stationName)
        journey.cancelled -> tr("Cancelled")
        else -> departureMessage(journey, now)
    }
    val headerActColor = when {
        ended -> kj.ink3
        journey.cancelled && !aboard -> kj.alarm
        gone -> kj.ink3
        aboard -> kj.ink
        delay != null && delay > 0 -> kj.alarm
        delay != null -> kj.ok
        else -> kj.ink
    }
    val headerActWeight = if (ended || gone) FontWeight.Normal else FontWeight.Bold

    val resolvedActions = rememberFooterActions(actions, ridesEmpty, saved, ended)
    val activeFare = fare?.takeIf { !ridesEmpty }
    val currentFare by rememberUpdatedState(activeFare)
    val movableFare = remember(activeFare != null) {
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

            val estHeaderPx = with(density) {
                val baseDp = when {
                    collapsed -> 76f
                    following -> 80f
                    else -> 108f
                }
                (baseDp * fontScale).dp.roundToPx()
            }
            val estActionsRowPx = with(density) {
                (if (fontScale >= 1.35f && resolvedActions.count >= 4) 96.dp else 44.dp).roundToPx()
            }
            val headerHeightPx = if (rawHeaderPx > 0) rawHeaderPx else estHeaderPx
            val actionsHeightPx = if (!resolvedActions.hasButtons) 0 else {
                (if (rawActionsPx > 0) rawActionsPx else estActionsRowPx) + footerFramePx
            }
            val fareHeightPx = if (activeFare == null || rawFarePx <= 0) 0 else {
                rawFarePx + (if (resolvedActions.hasButtons) fareGapPx else footerFramePx)
            }
            val minTimelineHeightPx = with(density) {
                (176f * fontScale.coerceIn(1f, 1.35f)).dp.roundToPx()
            }
            val minScrollViewportPx = with(density) { 144.dp.roundToPx() }

            val chrome = decideDetailsChromeLayout(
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
                    withFrameNanos { }
                    if (reducedMotion) scrollState.scrollTo(scrollState.maxValue)
                    else scrollState.animateScrollTo(scrollState.maxValue)
                }
            }

            @Composable
            fun HeaderSection() {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .onSizeChanged { if (rawHeaderPx != it.height) rawHeaderPx = it.height },
                ) {
                    if (collapsed && focusedLeg >= 0 && focusedLeg in previewLegs(parts)) {
                        StepPreview(journey, parts, focusedLeg, focusedStep, preview, overview, onExpand)
                    } else {
                        val platCall = firstRide?.from?.takeIf { !aboard && it.quay.label.isNotBlank() }
                        val onReminder = actions.onReminder?.takeIf { showBell }
                        val showActRow = (!collapsed || following) &&
                            (headerActText.isNotEmpty() || platCall != null || onReminder != null)
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(
                                    start = 10.dp,
                                    end = 10.dp,
                                    bottom = if (showActRow && onReminder != null) 4.dp else 8.dp,
                                ),
                        ) {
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
                                    modifier = Modifier
                                        .weight(1f)
                                        .expandOnTap(collapsed, onExpand)
                                        .semantics(mergeDescendants = true) { heading() },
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
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(start = 6.dp, end = 6.dp, top = 2.dp)
                                        .expandOnTap(collapsed, onExpand),
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                    itemVerticalAlignment = Alignment.Bottom,
                                ) {
                                    Row(verticalAlignment = Alignment.Bottom) {
                                        Text(
                                            text = swissTime(journey.dep) + " – " + swissTime(journey.arr),
                                            color = kj.ink,
                                            fontSize = 18.sp,
                                            lineHeight = 24.sp,
                                            fontWeight = FontWeight.Bold,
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
                                        maxLines = if (collapsed) 1 else 3,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }

                            // Row 3 (.jhead-act): countdown/delay + platform + reminder bell
                            if (showActRow) {
                                FlowRow(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(
                                            start = 6.dp,
                                            end = 0.dp,
                                            top = if (onReminder != null) 0.dp else 2.dp,
                                        ),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                    itemVerticalAlignment = Alignment.CenterVertically,
                                ) {
                                    if (headerActText.isNotEmpty()) {
                                        FlowRow(
                                            modifier = Modifier.padding(end = 8.dp),
                                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                                            verticalArrangement = Arrangement.spacedBy(2.dp),
                                            itemVerticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            Text(
                                                text = headerActText,
                                                color = headerActColor,
                                                fontSize = 16.sp,
                                                lineHeight = 20.sp,
                                                fontWeight = headerActWeight,
                                            )
                                            if (!ended && !gone && !aboard && !journey.cancelled && delay != null && delay != 0) {
                                                DelayBadge(delay, fontSize = 15.sp)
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
                                                    modifier = Modifier.padding(end = if (onReminder != null) 0.dp else 6.dp),
                                                )
                                            }
                                            if (onReminder != null) {
                                                KjRoundButton(
                                                    onClick = onReminder,
                                                    contentDescription = tr(if (reminded) "Reminder set: cancel it" else "Remind me when to leave"),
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

            Column(Modifier.fillMaxWidth()) {
                // ---- Pinned .sheet-head (when ample vertical space or collapsed peek) ----
                if (chrome.pinHeader) {
                    HeaderSection()
                }

                // ---- .sheet-body (unified .tl timeline, plus header/fare/footer when compact or large text) ----
                val scrollMod = if (boundedHeight) {
                    Modifier
                        .fillMaxWidth()
                        .weight(1f, fill = !collapsed && (chrome.pinActions || chrome.pinFare))
                        .verticalScroll(scrollState)
                        .listWhenExpanded(collapsed)
                } else {
                    Modifier
                        .fillMaxWidth()
                        .listWhenExpanded(collapsed)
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
                    if (onOwnTiming != null) {
                        key("sender-timing") {
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    text = tr("Timed with the sender's settings: your walks and changes may take longer."),
                                    color = kj.ink2,
                                    fontSize = 13.sp,
                                    lineHeight = 18.sp,
                                )
                                KjPillButton(onClick = onOwnTiming, minHeight = 36.dp, horizontalPadding = 14.dp) {
                                    Text(tr("Plan with my settings"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                                }
                            }
                        }
                    }
                    if (alerts.top.isNotEmpty()) {
                        key("top-alerts") {
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 4.dp),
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
                                TransferBlock(transfer, preview, outdoor?.beforeLeg?.get(transfer.after.index), transferMarginS)
                            }
                        }

                        when (part) {
                            is Part.Ride -> key("ride:" + part.index) {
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
                            is Part.Foot -> if (part.index !in absorbedWalks) {
                                val inlineTransfer = singleWalkTransfer[part.index]
                                key("walk:" + part.index) {
                                    WalkBlock(
                                        part = part,
                                        actions = preview,
                                        start = "",
                                        end = if (i == parts.lastIndex) to else "",
                                        next = parts.getOrNull(i + 1) as? Part.Ride,
                                        long = part.index in longWalkLegs,
                                        stepFree = stepFree,
                                        transfer = inlineTransfer != null || transfer != null,
                                        warnings = alerts.byWalk[part.index].orEmpty(),
                                        activeStep = if (focusedLeg == part.index) focusedStep else -1,
                                        wait = (inlineTransfer?.after?.index ?: parts.getOrNull(i + 1)?.index)?.let {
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
                            PlaceRow(time = lastPart.walk.arr, name = to, isOrigin = false)
                        }
                    }

                    // .foot-note: Total walking
                    if (journey.walkS > 0 && !ridesEmpty && !journey.unknownWalk) {
                        key("walking") {
                            val amount = duration(journey.walkS) +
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
    val onAr: (() -> Unit)? = null,
    val onTickets: (() -> Unit)? = null,
    val onShare: (() -> Unit)? = null,
    val onSave: (() -> Unit)? = null,
    val onMore: (() -> Unit)? = null,
) {
    val showAr: Boolean get() = onAr != null
    val showSave: Boolean get() = onSave != null
    val showTicket: Boolean get() = onTickets != null
    val count: Int = listOfNotNull(onFollow, onAr, onTickets, onShare, onSave, onMore).size
    val hasButtons: Boolean get() = count > 0
}

private val EmptyFooterActions = ResolvedFooterActions()

@Composable
private fun rememberFooterActions(
    actions: JourneyActions,
    ridesEmpty: Boolean,
    saved: Boolean,
    ended: Boolean,
): ResolvedFooterActions = remember(actions, ridesEmpty, saved, ended) {
    ResolvedFooterActions(
        onFollow = actions.onFollow,
        onAr = actions.onAr,
        onTickets = actions.onTickets?.takeIf { !ridesEmpty },
        onShare = actions.onShare,
        onSave = actions.onSave?.takeIf { saved || !ended },
        onMore = actions.onMore,
    )
}

/** Measures [content] at its true height without a nested scroll trap; collapses to 0x0 when [content] emits nothing. */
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
                modifier = Modifier
                    .fillMaxWidth()
                    .onSizeChanged { onRawHeightChanged(it.height) },
            ) {
                content()
            }
        },
        modifier = Modifier
            .fillMaxWidth()
            .drawBehind {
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
        val childConstraints = constraints.copy(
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
    val ticketIconOnly = (compact && resolved.showAr) ||
        (narrow && resolved.showSave) ||
        (compact && fontScale >= 1.25f && (resolved.showSave || resolved.onMore != null))
    val ticketShort = resolved.showSave || innerWidth < 410.dp
    val startHPad = when {
        tight || (narrow && resolved.showAr) -> 12.dp
        compact -> 16.dp
        else -> 20.dp
    }
    val colGap = when {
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
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = horizontalPadding, vertical = verticalPadding),
            ) {
                if (hasButtons) {
                    FlowRow(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 44.dp)
                            .onSizeChanged { onActionsHeightChanged(it.height) },
                        horizontalArrangement = Arrangement.spacedBy(colGap),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        val onFollow = resolved.onFollow
                        if (onFollow != null) {
                            if (following) {
                                KjPillButton(
                                    onClick = onFollow,
                                    containerColor = kj.tonal,
                                    contentColor = kj.ink,
                                    horizontalPadding = 16.dp,
                                    contentDescription = tr("Stop following the trip"),
                                ) {
                                    Text(
                                        text = tr("Stop"),
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Bold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            } else {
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
