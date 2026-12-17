package app.omniroute.santiago.journeys

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.ui.tr
import app.omniroute.santiago.ui.currentTranslationSnapshot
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
)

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
    onCollapse: (() -> Unit)? = null,
    following: Boolean = false,
    stepFree: Boolean = false,
    collapsed: Boolean = false,
    onExpand: (() -> Unit)? = null,
    transferMarginS: Int = 0,
    fare: (@Composable () -> Unit)? = null,
    onOwnTiming: (() -> Unit)? = null,
) {
    val kj = kjColors()
    val parts = remember(journey) { journey.parts() }
    val changes = remember(parts) { transfers(parts) }
    val transferAt = remember(changes) { changes.associateBy { it.key } }
    val rides = remember(parts) { parts.filterIsInstance<Part.Ride>() }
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
    val modeSummary = if (rides.isEmpty()) {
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

    CompositionLocalProvider(LocalBoardingStrips provides strips) {
        Column(modifier.fillMaxWidth()) {
            // ---- .sheet-head ----
            if (collapsed && focusedLeg >= 0 && focusedLeg in previewLegs(parts)) {
                StepPreview(journey, parts, focusedLeg, focusedStep, preview, overview, onExpand)
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 10.dp, end = 10.dp, bottom = 8.dp),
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
                        )
                        if (collapsed && onExpand != null) {
                            KjRoundButton(
                                onClick = onExpand,
                                contentDescription = tr("Journey details"),
                                icon = KIcons.Up,
                            )
                        } else if (!collapsed && onCollapse != null) {
                            KjRoundButton(
                                onClick = onCollapse,
                                contentDescription = tr("Show on map"),
                                icon = KIcons.Map,
                            )
                        }
                    }

                    // Row 2 (.jhead-times): departure – arrival · duration · changes · outside
                    if (!following) {
                        FlowRow(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 6.dp, end = 6.dp, top = 4.dp)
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
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }

                    // Row 3 (.jhead-act): countdown/delay + platform + reminder bell
                    val showActRow = (!collapsed || following) &&
                        (headerActText.isNotEmpty() || (!aboard && firstRide?.from?.quay?.label?.isNotBlank() == true) || showBell)
                    if (showActRow) {
                        FlowRow(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 6.dp, end = 0.dp, top = 2.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (headerActText.isNotEmpty()) {
                                Row(
                                    modifier = Modifier.padding(end = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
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
                            val platCall = firstRide?.from?.takeIf { !aboard && it.quay.label.isNotBlank() }
                            val onReminder = actions.onReminder?.takeIf { showBell }
                            if (platCall != null || onReminder != null) {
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

            // ---- .sheet-body (unified .tl timeline) ----
            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f, fill = false)
                    .listWhenExpanded(collapsed),
                contentPadding = PaddingValues(top = 4.dp, bottom = 20.dp),
            ) {
                if (!collapsed && focusedLeg >= 0 && actions.onOverview != null) {
                    item(key = "overview") {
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
                    item(key = "sender-timing") {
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
                    item(key = "top-alerts") {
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
                    item(key = "origin") {
                        PlaceRow(time = firstPart.walk.dep, name = from, isOrigin = true)
                    }
                }

                parts.forEachIndexed { i, part ->
                    val transfer = transferAt[part.index]
                    val ladderStops = transfer?.let { ladderByTransferKey[it.key] }
                    if (transfer != null && ladderStops != null) {
                        item(key = "ladder:" + transfer.key) {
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
                        item(key = "change:" + part.index) {
                            TransferBlock(transfer, preview, outdoor?.beforeLeg?.get(transfer.after.index), transferMarginS)
                        }
                    }

                    when (part) {
                        is Part.Ride -> item(key = "ride:" + part.index) {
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
                            item(key = "walk:" + part.index) {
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
                    item(key = "destination") {
                        PlaceRow(time = lastPart.walk.arr, name = to, isOrigin = false)
                    }
                }

                // .foot-note: Total walking
                if (journey.walkS > 0 && rides.isNotEmpty() && !journey.unknownWalk) {
                    item(key = "walking") {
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
            }

            // ---- Pinned .kj.sheet-foot (action bar + fare row) ----
            if (!collapsed) {
                JourneySheetFooter(
                    actions = actions,
                    ridesEmpty = rides.isEmpty(),
                    following = following,
                    canStart = canStart,
                    saved = saved,
                    ended = ended,
                    fare = fare,
                )
            }
        }
    }
}

/** Matches `.kj.sheet-foot` + `.actionbar` (index.html:1117-1325, sheet-content.ts:1153-1186). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun JourneySheetFooter(
    actions: JourneyActions,
    ridesEmpty: Boolean,
    following: Boolean,
    canStart: Boolean,
    saved: Boolean,
    ended: Boolean,
    fare: (@Composable () -> Unit)?,
) {
    val kj = kjColors()
    val onSave = actions.onSave?.takeIf { saved || !ended }
    val onAr = actions.onAr
    val onTickets = actions.onTickets?.takeIf { !ridesEmpty }
    val onShare = actions.onShare
    val onMore = actions.onMore
    val onFollow = actions.onFollow
    val showSave = onSave != null
    val showAr = onAr != null
    val showTicket = onTickets != null
    val hasButtons = onFollow != null || showAr || showTicket || onShare != null || showSave || onMore != null
    val activeFare = fare?.takeIf { !ridesEmpty }
    if (!hasButtons && activeFare == null) return

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = kj.surface,
    ) {
        Column(Modifier.fillMaxWidth()) {
            HorizontalDivider(thickness = 1.dp, color = kj.line)
            BoxWithConstraints(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            ) {
                val compact = maxWidth < 430.dp
                val narrow = maxWidth < 383.dp
                val ticketIconOnly = (compact && showAr) || (narrow && showSave)
                val ticketShort = showSave || maxWidth < 410.dp
                val startHPad = when {
                    narrow && showAr -> 12.dp
                    compact -> 16.dp
                    else -> 20.dp
                }
                val colGap = if (compact) 8.dp else 12.dp

                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (hasButtons) {
                        FlowRow(
                            modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                            horizontalArrangement = Arrangement.spacedBy(colGap),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (onFollow != null) {
                                if (following) {
                                    KjPillButton(
                                        onClick = onFollow,
                                        containerColor = kj.tonal,
                                        contentColor = kj.ink,
                                        horizontalPadding = 16.dp,
                                        contentDescription = tr("Stop following the trip"),
                                    ) {
                                        Text(tr("Stop"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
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
                                        Text(tr("Start"), fontSize = 16.sp, fontWeight = FontWeight.Bold)
                                    }
                                }
                            }
                            if (onAr != null) {
                                KjPillButton(
                                    onClick = onAr,
                                    containerColor = kj.tonal,
                                    contentColor = kj.ink,
                                    horizontalPadding = 14.dp,
                                    contentDescription = tr("AR camera"),
                                ) {
                                    Text(if (currentTranslationSnapshot().language.startsWith("fr")) "RA" else "AR",
                                        modifier = Modifier.clearAndSetSemantics {}, fontSize = 13.sp,
                                        fontWeight = FontWeight.Bold, letterSpacing = 0.25.sp)
                                }
                            }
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
                            if (onShare != null) {
                                KjRoundButton(
                                    onClick = onShare,
                                    contentDescription = tr("Share journey"),
                                    icon = KIcons.Share,
                                    visualSize = 44.dp,
                                )
                            }
                            if (onSave != null) {
                                KjRoundButton(
                                    onClick = onSave,
                                    contentDescription = tr(if (saved) "Remove from saved journeys" else "Save journey"),
                                    icon = if (saved) KIcons.BookmarkFilled else KIcons.Bookmark,
                                    visualSize = 44.dp,
                                    selected = saved,
                                )
                            }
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
                    if (activeFare != null) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(max = 220.dp)
                                .verticalScroll(rememberScrollState()),
                        ) {
                            activeFare()
                        }
                    }
                }
            }
        }
    }
}
