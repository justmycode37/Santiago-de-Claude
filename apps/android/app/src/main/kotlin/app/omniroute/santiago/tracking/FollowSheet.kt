package app.omniroute.santiago.tracking

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.journeys.DelayBadge
import app.omniroute.santiago.journeys.Disclosure
import app.omniroute.santiago.journeys.KIcons
import app.omniroute.santiago.journeys.KjColors
import app.omniroute.santiago.journeys.KjEase
import app.omniroute.santiago.journeys.KjLineBadge
import app.omniroute.santiago.journeys.KjPillButton
import app.omniroute.santiago.journeys.KjRoundButton
import app.omniroute.santiago.journeys.KjSpareChip
import app.omniroute.santiago.journeys.KjSpring
import app.omniroute.santiago.journeys.KjTag
import app.omniroute.santiago.journeys.KjTagStyle
import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.PlaceRow
import app.omniroute.santiago.journeys.PlatformBadge
import app.omniroute.santiago.journeys.SpareLevel
import app.omniroute.santiago.journeys.TIMELINE_NAME_GAP
import app.omniroute.santiago.journeys.TIMELINE_RAIL_WIDTH
import app.omniroute.santiago.journeys.duration
import app.omniroute.santiago.journeys.formatLevel
import app.omniroute.santiago.journeys.kjColors
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.minutesFromSchedule
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.reduceJourneyMotion
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.stroke
import app.omniroute.santiago.journeys.timelineTimeWidth
import app.omniroute.santiago.journeys.walkMetaSummary
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.currentTranslator
import app.omniroute.santiago.ui.santiagoColors
import kante.v1.Walk
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONException

/** Honors both Compose `LocalReducedMotion` overrides and Android's system animator scale. */
@Composable internal fun rememberFollowReducedMotion(): Boolean = LocalReducedMotion.current || reduceJourneyMotion()

internal fun FollowState.hasFreshTimes(): Boolean = liveAtMs != null && !offline && !liveStale

/**
 * The bottom sheet of a journey being followed, aligned with Santiago mobile web (`.kj` sheet tokens,
 * `apps/web/src/app/live-line.ts` live header cues, `.ride-note` vehicle switch offer, `.tl` Swiss timeline, and
 * `.actionbar` controls). The top `JourneyProgressPill` already carries overall trip progress and times, so this sheet
 * avoids duplicate progress bars and duplicate instruction cards while keeping the live next action legible across all
 * three detents (`low`, `mid`, `full`), tall font scales, Swiss locales, and tablet widths.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun FollowSheet(
    state: FollowState,
    onStop: () -> Unit,
    onRecenter: () -> Unit,
    onReroute: () -> Unit,
    onDetails: () -> Unit,
    onAr: () -> Unit,
    modifier: Modifier = Modifier,
    /** "Update route" on the vehicle found (state.rideOffer): Planner.takeRideOffer(). */
    onAcceptOffer: () -> Unit = {},
    /** "No": Follow.dismissRideOffer(). */
    onDismissOffer: () -> Unit = {},
    hillMap: HillMap? = null,
    accessNotice: @Composable () -> Unit = {},
) {
    val reducedMotion = rememberFollowReducedMotion()
    val translator = currentTranslator()
    val language = currentTranslationSnapshot().language
    val owner = LocalLifecycleOwner.current
    val offset by EngineClock.offsetMs.collectAsState()
    val now by
        produceState(EngineClock.nowMs(), owner, offset) {
            owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                while (true) {
                    value = EngineClock.nowMs()
                    delay(15_000)
                }
            }
        }

    val needsReroute = state.needsRerouteAction()
    val offer = state.rideOffer?.takeIf { !state.arrived }
    val ordinary =
        remember(state, now, language, translator) {
            buildGuidanceHeadline(state, now, language, translator)
        }
    val hill =
        if (hillMap != null && state.walk?.atHillStart == true && ordinary is GuidanceHeadline.Walking) {
            val walk = state.journey.getLegs(state.legIndex).walk
            key(walk, hillMap) {
                val word by
                    produceState<String?>(null) {
                        value =
                            withContext(Dispatchers.Default) {
                                try {
                                    hillStart(walk, hillMap)
                                } catch (_: JSONException) {
                                    null
                                }
                            }
                    }
                word?.let { translator(it) }
            }
        } else null
    val headline = ordinary.withHill(hill)
    val status =
        remember(state, language, translator) {
            buildStatusSummary(state, translator, language)
        }
    val parts = remember(state.journey) { state.journey.parts() }
    val fontScale = LocalDensity.current.fontScale

    FollowTransitionAnnouncer(state = state, language = language, tr = translator, hill = hill)

    BoxWithConstraints(
        modifier = modifier.fillMaxWidth(),
        contentAlignment = Alignment.TopCenter,
    ) {
        val boundedHeight = constraints.hasBoundedHeight
        val fillViewport = boundedHeight && constraints.minHeight > 0
        val layout =
            remember(maxWidth, maxHeight, boundedHeight, fontScale, needsReroute, state.arrived, offer != null) {
                computeFollowLayoutPolicy(
                    maxWidthDp = maxWidth.value,
                    maxHeightDp = maxHeight.value,
                    fontScale = fontScale,
                    hasUrgentHeaderAction = needsReroute || state.arrived || offer != null,
                    boundedHeight = boundedHeight,
                )
            }
        val frameMod =
            Modifier.then(
                    if (layout.maxContentWidth != null) Modifier.widthIn(max = layout.maxContentWidth) else Modifier,
                )
                .fillMaxWidth()
        val scrollState = rememberScrollState()

        when {
            layout.detent == FollowDetentMode.PEEK -> {
                // Collapsed low detent: keep only the visible live header in the accessibility and layout tree
                // so TalkBack never focuses off-screen controls and no action button is duplicated.
                Column(frameMod) {
                    FollowTopBlock(
                        state = state,
                        headline = headline,
                        status = status,
                        offer = offer,
                        showPeekAction = layout.showPeekAction,
                        compact = true,
                        tightSpacing = true,
                        reducedMotion = reducedMotion,
                        language = language,
                        tr = translator,
                        onStop = onStop,
                        onRecenter = onRecenter,
                        onReroute = onReroute,
                        onAcceptOffer = onAcceptOffer,
                        onDismissOffer = onDismissOffer,
                    )
                }
            }
            layout.pinFooter && layout.scrollHeaderWithBody -> {
                // Compact height (mid detent, short landscape, or enlarged font): keep the CTA strip pinned
                // while letting the top instruction and body scroll together so next-step context and onward
                // route are never trapped in a tiny clipped slot.
                Column(if (fillViewport) frameMod.height(maxHeight) else frameMod) {
                    Column(
                        modifier = Modifier.fillMaxWidth().weight(1f, fill = fillViewport).verticalScroll(scrollState),
                    ) {
                        FollowTopBlock(
                            state = state,
                            headline = headline,
                            status = status,
                            offer = offer,
                            showPeekAction = false,
                            compact = false,
                            tightSpacing = true,
                            reducedMotion = reducedMotion,
                            language = language,
                            tr = translator,
                            onStop = onStop,
                            onRecenter = onRecenter,
                            onReroute = onReroute,
                            onAcceptOffer = onAcceptOffer,
                            onDismissOffer = onDismissOffer,
                        )
                        FollowBodyContent(
                            state = state,
                            headline = headline,
                            parts = parts,
                            reducedMotion = reducedMotion,
                            language = language,
                            tr = translator,
                            accessNotice = accessNotice,
                        )
                        Spacer(Modifier.height(6.dp))
                    }
                    FollowActionBar(
                        needsReroute = needsReroute,
                        language = language,
                        tr = translator,
                        onStop = onStop,
                        onRecenter = onRecenter,
                        onReroute = onReroute,
                        onDetails = onDetails,
                        onAr = onAr,
                    )
                }
            }
            layout.pinFooter -> {
                Column(if (fillViewport) frameMod.height(maxHeight) else frameMod) {
                    FollowTopBlock(
                        state = state,
                        headline = headline,
                        status = status,
                        offer = offer,
                        showPeekAction = false,
                        compact = false,
                        tightSpacing = false,
                        reducedMotion = reducedMotion,
                        language = language,
                        tr = translator,
                        onStop = onStop,
                        onRecenter = onRecenter,
                        onReroute = onReroute,
                        onAcceptOffer = onAcceptOffer,
                        onDismissOffer = onDismissOffer,
                    )
                    Column(
                        modifier = Modifier.fillMaxWidth().weight(1f, fill = fillViewport).verticalScroll(scrollState),
                    ) {
                        FollowBodyContent(
                            state = state,
                            headline = headline,
                            parts = parts,
                            reducedMotion = reducedMotion,
                            language = language,
                            tr = translator,
                            accessNotice = accessNotice,
                        )
                        Spacer(Modifier.height(6.dp))
                    }
                    FollowActionBar(
                        needsReroute = needsReroute,
                        language = language,
                        tr = translator,
                        onStop = onStop,
                        onRecenter = onRecenter,
                        onReroute = onReroute,
                        onDetails = onDetails,
                        onAr = onAr,
                    )
                }
            }
            else -> {
                // Tall-font compact height (.sheet-scroll-all) or unbounded parent scroll container.
                Column(
                    modifier = if (boundedHeight) frameMod.verticalScroll(scrollState) else frameMod,
                ) {
                    FollowTopBlock(
                        state = state,
                        headline = headline,
                        status = status,
                        offer = offer,
                        showPeekAction = false,
                        compact = false,
                        tightSpacing = true,
                        reducedMotion = reducedMotion,
                        language = language,
                        tr = translator,
                        onStop = onStop,
                        onRecenter = onRecenter,
                        onReroute = onReroute,
                        onAcceptOffer = onAcceptOffer,
                        onDismissOffer = onDismissOffer,
                    )
                    FollowBodyContent(
                        state = state,
                        headline = headline,
                        parts = parts,
                        reducedMotion = reducedMotion,
                        language = language,
                        tr = translator,
                        accessNotice = accessNotice,
                    )
                    Spacer(Modifier.height(6.dp))
                    FollowActionBar(
                        needsReroute = needsReroute,
                        language = language,
                        tr = translator,
                        onStop = onStop,
                        onRecenter = onRecenter,
                        onReroute = onReroute,
                        onDetails = onDetails,
                        onAr = onAr,
                    )
                }
            }
        }
    }
}

/**
 * Polite 1.dp live region that speaks discrete guidance transitions (next walking manoeuvre, get-off-next, off-route,
 * missed connection, arrival) without chattering on 15s clock ticks or stealing TalkBack focus.
 */
@Composable
private fun FollowTransitionAnnouncer(
    state: FollowState,
    hill: String?,
    language: String,
    tr: (String) -> String,
) {
    val key = remember(state) { discreteAnnouncementKey(state) }
    var lastKey by remember { mutableStateOf<String?>(null) }
    var spoken by remember { mutableStateOf("") }

    LaunchedEffect(key, hill) {
        val previous = lastKey
        lastKey = key
        spoken = ""
        if (previous == null || (previous == key && hill == null)) return@LaunchedEffect
        val message = listOfNotNull(hill, discreteAnnouncementText(state, language, tr)).joinToString(" · ")
        if (message.isBlank()) return@LaunchedEffect
        delay(100)
        spoken = message
        delay(6_000)
        spoken = ""
    }

    Box(
        Modifier.size(1.dp).semantics {
            liveRegion = LiveRegionMode.Polite
            if (spoken.isNotEmpty()) contentDescription = spoken
        },
    )
}

@Composable
private fun FollowTopBlock(
    state: FollowState,
    headline: GuidanceHeadline,
    status: StatusSummary,
    offer: RideOffer?,
    showPeekAction: Boolean,
    compact: Boolean,
    tightSpacing: Boolean,
    reducedMotion: Boolean,
    language: String,
    tr: (String) -> String,
    onStop: () -> Unit,
    onRecenter: () -> Unit,
    onReroute: () -> Unit,
    onAcceptOffer: () -> Unit,
    onDismissOffer: () -> Unit,
) {
    Column(
        modifier =
            Modifier.fillMaxWidth()
                .padding(
                    start = 16.dp,
                    end = 16.dp,
                    top = 2.dp,
                    bottom = if (tightSpacing) 6.dp else 8.dp,
                ),
        verticalArrangement = Arrangement.spacedBy(if (tightSpacing) 4.dp else 6.dp),
    ) {
        AnimatedVisibility(
            visible = offer != null,
            enter =
                if (reducedMotion) EnterTransition.None
                else expandVertically(tween(240, easing = KjSpring)) + fadeIn(tween(160)),
            exit =
                if (reducedMotion) ExitTransition.None
                else shrinkVertically(tween(180, easing = KjEase)) + fadeOut(tween(120)),
        ) {
            offer?.let {
                OfferCard(
                    offer = it,
                    currentArrivalMs = state.arrivalMs,
                    language = language,
                    tr = tr,
                    onAccept = onAcceptOffer,
                    onDismiss = onDismissOffer,
                )
            }
        }

        AnimatedContent(
            targetState = headline,
            contentKey = { it.transitionKey },
            transitionSpec = {
                if (reducedMotion) {
                    (EnterTransition.None togetherWith ExitTransition.None).using(SizeTransform(clip = false))
                } else {
                    (fadeIn(tween(180, easing = KjEase)) togetherWith fadeOut(tween(120, easing = KjEase))).using(
                        SizeTransform(clip = false),
                    )
                }
            },
            label = "followLiveHeadline",
        ) { currentHeadline ->
            GuidanceHeadlineCard(
                headline = currentHeadline,
                showPeekAction = showPeekAction && offer == null,
                compact = compact,
                language = language,
                tr = tr,
                onStop = onStop,
                onRecenter = onRecenter,
                onReroute = onReroute,
            )
        }

        StatusLine(status = status, reducedMotion = reducedMotion)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GuidanceHeadlineCard(
    headline: GuidanceHeadline,
    showPeekAction: Boolean,
    compact: Boolean,
    language: String,
    tr: (String) -> String,
    onStop: () -> Unit,
    onRecenter: () -> Unit,
    onReroute: () -> Unit,
) {
    val kj = kjColors()
    when (headline) {
        is GuidanceHeadline.Arrived -> {
            Row(
                modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                KjGlyphTile(
                    icon = KIcons.Flag,
                    containerColor = kj.okBg,
                    contentColor = kj.ok,
                )
                Column(
                    modifier = Modifier.weight(1f).semantics(mergeDescendants = true) { heading() },
                ) {
                    Text(
                        text = "${tr("Arrived")} · ${headline.destination}".trimEnd(' ', '·'),
                        color = kj.ink,
                        fontSize = 18.sp,
                        lineHeight = 23.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = if (compact) 2 else Int.MAX_VALUE,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (headline.arrivalClock != null) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = "${tr("Arrival")} ${headline.arrivalClock}",
                                color = kj.ink2,
                                fontSize = 14.sp,
                                lineHeight = 18.sp,
                                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                            )
                            if (headline.delayMin != 0) {
                                DelayBadge(headline.delayMin, fontSize = 13.sp)
                            }
                        }
                    }
                }
                if (showPeekAction) {
                    KjPillButton(
                        onClick = onStop,
                        modifier = Modifier.widthIn(min = 44.dp),
                        containerColor = kj.tonal,
                        contentColor = kj.ink,
                        minHeight = 44.dp,
                        horizontalPadding = 14.dp,
                        contentDescription = followWord("Stop guidance", language, tr),
                    ) {
                        Text(
                            text = followStopLabel(language, tr),
                            modifier = Modifier.clearAndSetSemantics {},
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                }
            }
        }

        is GuidanceHeadline.Disruption -> {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = kj.alarmBg,
                shape = RoundedCornerShape(14.dp),
            ) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        modifier =
                            Modifier.weight(1f, fill = false).padding(end = 8.dp).semantics(mergeDescendants = true) {
                                heading()
                            },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = KIcons.Alert,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                            tint = kj.alarm,
                        )
                        if (headline.ride != null) {
                            KjLineBadge(line = headline.ride.line, headsign = headline.ride.headsign)
                        }
                        Column {
                            Text(
                                text = headline.title,
                                color = kj.alarm,
                                fontSize = 16.sp,
                                lineHeight = 20.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            if (!headline.detail.isNullOrBlank() && headline.detail != headline.title) {
                                Text(
                                    text = headline.detail,
                                    color = kj.ink,
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                )
                            }
                        }
                    }
                    KjPillButton(
                        onClick = onReroute,
                        containerColor = kj.ink,
                        contentColor = kj.surface,
                        minHeight = 44.dp,
                        horizontalPadding = 14.dp,
                    ) {
                        Icon(FollowIcons.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                        Text(
                            text = followWord("Replan", language, tr),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }
        }

        is GuidanceHeadline.Walking -> {
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                    verticalAlignment = if (compact) Alignment.CenterVertically else Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    KjGlyphTile(
                        icon =
                            if (headline.directionsUnavailable) KIcons.Alert
                            else FollowIcons.stepVector(headline.kind, headline.rawStepText),
                        containerColor = if (headline.directionsUnavailable) kj.warnBg else kj.tonal,
                        contentColor = if (headline.directionsUnavailable) kj.warn else kj.ink,
                        modifier = if (compact) Modifier else Modifier.padding(top = 2.dp),
                    )
                    Column(
                        modifier = Modifier.weight(1f).semantics(mergeDescendants = true) { heading() },
                    ) {
                        val primaryInstruction =
                            if (headline.stepDistance != null) {
                                "${headline.stepDistance} · ${headline.instruction}"
                            } else {
                                headline.instruction
                            }
                        Text(
                            text = primaryInstruction,
                            color =
                                if (headline.directionsUnavailable && headline.platformChangedAlert) kj.warn
                                else kj.ink,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = if (compact) 2 else Int.MAX_VALUE,
                            overflow = if (compact) TextOverflow.Ellipsis else TextOverflow.Clip,
                        )
                        if (headline.instruction != headline.title && !headline.directionsUnavailable) {
                            val sub =
                                listOfNotNull(
                                        headline.title,
                                        headline.remainingDistance,
                                    )
                                    .joinToString(" · ")
                            if (sub.isNotBlank()) {
                                Text(
                                    text = sub,
                                    color = kj.ink2,
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    maxLines = if (compact) 1 else 2,
                                    overflow = TextOverflow.Ellipsis,
                                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                )
                            }
                        } else if (headline.remainingDistance != null) {
                            Text(
                                text = headline.remainingDistance,
                                color = kj.ink2,
                                fontSize = 13.sp,
                                lineHeight = 17.sp,
                                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                            )
                        }
                    }
                    if (showPeekAction) {
                        KjRoundButton(
                            onClick = onRecenter,
                            contentDescription = followWord("Recenter", language, tr),
                            icon = KIcons.Nav,
                            visualSize = 34.dp,
                        )
                    }
                }

                // Live connection cue under the walk manoeuvre (`[IC 1] Départ 08:31 · 9 min +1 min Voie 6` + GPS hurry
                // cue)
                if (headline.nextRide != null) {
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            KjLineBadge(line = headline.nextRide.line, headsign = headline.nextRide.headsign)
                            val depSummary =
                                listOfNotNull(
                                        headline.nextDepClock?.let { "${tr("Leaves")} $it" },
                                        headline.nextInMinutes,
                                    )
                                    .joinToString(" · ")
                            if (depSummary.isNotBlank()) {
                                Text(
                                    text = depSummary,
                                    color = kj.ink,
                                    fontSize = 14.sp,
                                    lineHeight = 18.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                )
                            }
                            if (headline.nextDelayMin != 0) {
                                DelayBadge(headline.nextDelayMin, fontSize = 13.sp)
                            }
                            if (headline.nextCall != null && headline.nextCall.quay.label.isNotBlank()) {
                                PlatformBadge(call = headline.nextCall, bold = true, fontSize = 13.sp)
                            }
                        }
                        headline.hurry?.let { cue ->
                            val cueColor =
                                when (cue.level) {
                                    HurryLevel.LATE -> kj.alarm
                                    HurryLevel.TIGHT -> kj.warn
                                    HurryLevel.OK -> kj.ok
                                }
                            Text(
                                text = cue.text,
                                color = cueColor,
                                fontSize = 13.5.sp,
                                lineHeight = 18.sp,
                                fontWeight = FontWeight.Bold,
                                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                            )
                        }
                    }
                }
            }
        }

        is GuidanceHeadline.WaitingForRide -> {
            val r = headline.ride
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    KjLineBadge(line = r.line, headsign = r.headsign, large = true)
                    Column(
                        modifier = Modifier.weight(1f).semantics(mergeDescendants = true) { heading() },
                    ) {
                        Text(
                            text = r.headsign.ifBlank { r.to.quay.stationName },
                            color = kj.ink,
                            fontSize = 17.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = if (compact) 2 else Int.MAX_VALUE,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val depText =
                            listOfNotNull(
                                    headline.stationName.takeIf { it.isNotBlank() },
                                    headline.depClock?.let { "${tr("Leaves")} $it" },
                                    headline.inMinutes,
                                )
                                .joinToString(" · ")
                        if (depText.isNotBlank()) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = depText,
                                    color = kj.ink2,
                                    fontSize = 14.sp,
                                    lineHeight = 18.sp,
                                    maxLines = if (compact) 2 else Int.MAX_VALUE,
                                    overflow = TextOverflow.Ellipsis,
                                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                )
                                if (headline.delayMin != 0) {
                                    DelayBadge(headline.delayMin, fontSize = 13.sp)
                                }
                            }
                        }
                    }
                    if (r.from.quay.label.isNotBlank()) {
                        PlatformBadge(call = r.from, long = false, bold = true, fontSize = 15.sp)
                    }
                    if (showPeekAction) {
                        KjRoundButton(
                            onClick = onRecenter,
                            contentDescription = followWord("Recenter", language, tr),
                            icon = KIcons.Nav,
                            visualSize = 34.dp,
                        )
                    }
                }
                if (headline.platformChangedFrom != null) {
                    KjSpareChip(
                        primary = "${tr("Platform changed")} (${tr("was")} ${headline.platformChangedFrom})",
                        level = SpareLevel.TIGHT,
                    )
                }
            }
        }

        is GuidanceHeadline.OnBoardRide -> {
            val r = headline.ride
            val highlightMod =
                if (headline.getOffNext || headline.getOffNow) {
                    Modifier.fillMaxWidth()
                        .background(kj.brandTint, RoundedCornerShape(14.dp))
                        .padding(horizontal = 10.dp, vertical = 8.dp)
                } else {
                    Modifier.fillMaxWidth()
                }
            Column(
                modifier = highlightMod,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 42.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    KjLineBadge(line = r.line, headsign = r.headsign, large = true)
                    Column(
                        modifier = Modifier.weight(1f).semantics(mergeDescendants = true) { heading() },
                    ) {
                        val mainLine =
                            if (headline.getOffNow) {
                                "${tr("Get off now")} · ${headline.exitStation}"
                            } else if (headline.getOffNext) {
                                "${tr("Get off at the next stop")} · ${headline.exitStation}"
                            } else {
                                val stopWord =
                                    headline.stopsToGo
                                        ?.let { count ->
                                            val noun =
                                                if (count == 1) followWord("stop", language, tr)
                                                else followWord("stops", language, tr)
                                            " · $count $noun"
                                        }
                                        .orEmpty()
                                "${followWord("Get off at", language, tr)} ${headline.exitStation}$stopWord"
                            }
                        Text(
                            text = mainLine,
                            color = kj.ink,
                            fontSize = 17.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = if (compact) 2 else Int.MAX_VALUE,
                            overflow = TextOverflow.Ellipsis,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        )
                        val secondParts = buildList {
                            if (!headline.getOffNext && !headline.nextStop.isNullOrBlank()) {
                                val nextAt = headline.nextStopClock?.let { " · $it" }.orEmpty()
                                add("${tr("Next stop")}${followColon(language)}${headline.nextStop}$nextAt")
                            }
                            if (headline.exitClock != null) {
                                add("${tr("Arrival")} ${headline.exitClock}")
                            }
                        }
                        if (secondParts.isNotEmpty() || headline.exitDelayMin != 0 || headline.staysOnBoard) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (secondParts.isNotEmpty()) {
                                    Text(
                                        text = secondParts.joinToString(" · "),
                                        color = if (headline.getOffNext) kj.ink else kj.ink2,
                                        fontSize = 13.5.sp,
                                        lineHeight = 18.sp,
                                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                    )
                                }
                                if (headline.exitDelayMin != 0) {
                                    DelayBadge(headline.exitDelayMin, fontSize = 12.sp)
                                }
                                if (headline.staysOnBoard && !headline.getOffNext) {
                                    KjTag(
                                        text = followWord("Stay on board", language, tr),
                                        style = KjTagStyle.OK,
                                    )
                                }
                            }
                        }
                    }
                    if (headline.exitRide.to.quay.label.isNotBlank()) {
                        PlatformBadge(call = headline.exitRide.to, bold = true, fontSize = 14.sp)
                    }
                    if (showPeekAction) {
                        KjRoundButton(
                            onClick = onRecenter,
                            contentDescription = followWord("Recenter", language, tr),
                            icon = KIcons.Nav,
                            visualSize = 34.dp,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun KjGlyphTile(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    containerColor: Color,
    contentColor: Color,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier = modifier.size(38.dp).background(containerColor, RoundedCornerShape(11.dp)),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = contentColor)
    }
}

/** Matches `.kj .live-tag` / `.jhead-stale` with `.live-dot` pulse honoring reduced motion. */
@Composable
private fun StatusLine(status: StatusSummary, reducedMotion: Boolean) {
    val kj = kjColors()
    val youBlue = santiagoColors.you
    val dotAlpha =
        if ((status.isGps || status.isLive) && !status.isWarning && !reducedMotion) {
            val infinite = rememberInfiniteTransition(label = "followLiveDot")
            val a by
                infinite.animateFloat(
                    initialValue = 1f,
                    targetValue = 0.35f,
                    animationSpec = infiniteRepeatable(tween(800, easing = KjEase), RepeatMode.Reverse),
                    label = "followLiveDotAlpha",
                )
            a
        } else {
            1f
        }

    val textColor =
        when {
            status.isWarning -> kj.warn
            else -> kj.ink2
        }

    Row(
        modifier = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        when {
            status.isWarning ->
                Icon(
                    imageVector = KIcons.Alert,
                    contentDescription = null,
                    modifier = Modifier.size(13.dp),
                    tint = kj.warn,
                )
            status.isGps || status.isLive ->
                Box(
                    modifier =
                        Modifier.size(7.dp)
                            .alpha(dotAlpha)
                            .background(if (status.isGps) youBlue else kj.ok, CircleShape),
                )
            else ->
                Icon(
                    imageVector = KIcons.Clock,
                    contentDescription = null,
                    modifier = Modifier.size(12.dp),
                    tint = kj.ink2,
                )
        }
        Text(
            text = status.text,
            color = textColor,
            fontSize = 12.5.sp,
            lineHeight = 16.sp,
            fontWeight = if (status.isWarning) FontWeight.SemiBold else FontWeight.Medium,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
        )
    }
}

/**
 * Vehicle switch prompt matching web `.pace-note.ride-note` (`index.html:406-441`, `pill.ts:311-352`): "Looks like you
 * are on 10 to Ostring", arrival comparison, one-tap "Update route" or "No".
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OfferCard(
    offer: RideOffer,
    currentArrivalMs: Long?,
    language: String,
    tr: (String) -> String,
    onAccept: () -> Unit,
    onDismiss: () -> Unit,
) {
    val kj = kjColors()
    val arrivalText =
        remember(offer, currentArrivalMs, language, tr) {
            formatOfferArrivalText(offer, currentArrivalMs, language, tr)
        }
    val firstOfferRide =
        remember(offer.journey) {
            offer.journey.legsList.firstOrNull { it.hasRide() }?.ride
        }

    Surface(
        modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
        color = kj.card,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, kj.ok.copy(alpha = 0.28f)),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier.size(34.dp).background(kj.okBg, CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = FollowIcons.Refresh,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                        tint = kj.ok,
                    )
                }
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        val headlineText = buildString {
                            append(tr("Looks like you are on"))
                            append(' ')
                            append(offer.line)
                            if (offer.headsign.isNotBlank()) {
                                append(' ')
                                append(tr("to"))
                                append(' ')
                                append(offer.headsign)
                            }
                        }
                        if (firstOfferRide != null) {
                            KjLineBadge(line = firstOfferRide.line, headsign = offer.headsign)
                        }
                        Text(
                            text = headlineText,
                            color = kj.ink,
                            fontSize = 15.sp,
                            lineHeight = 20.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                    val metaParts =
                        listOfNotNull(
                            offer.nextStop
                                ?.takeIf { it.isNotBlank() }
                                ?.let { "${tr("Next stop")}${followColon(language)}$it" },
                            arrivalText,
                        )
                    if (metaParts.isNotEmpty()) {
                        Text(
                            text = metaParts.joinToString(" · "),
                            color = kj.ink2,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        )
                    }
                }
            }
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                KjPillButton(
                    onClick = onAccept,
                    containerColor = kj.navy,
                    contentColor = Color.White,
                    minHeight = 44.dp,
                    horizontalPadding = 16.dp,
                ) {
                    Text(tr("Update route"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                }
                KjPillButton(
                    onClick = onDismiss,
                    containerColor = kj.tonal,
                    contentColor = kj.ink,
                    minHeight = 44.dp,
                    horizontalPadding = 16.dp,
                ) {
                    Text(tr("No"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

@Composable
private fun FollowBodyContent(
    state: FollowState,
    headline: GuidanceHeadline,
    parts: List<Part>,
    reducedMotion: Boolean,
    language: String,
    tr: (String) -> String,
    accessNotice: @Composable () -> Unit,
) {
    val kj = kjColors()
    if (!state.arrived) {
        Box(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp).layout { measurable, constraints ->
                val placeable = measurable.measure(constraints)
                val gap = if (placeable.height > 0) 8.dp.roundToPx() else 0
                layout(placeable.width, placeable.height + gap) {
                    placeable.placeRelative(0, 0)
                }
            },
        ) {
            accessNotice()
        }
    }

    // Non-duplicate active step details (next turn preview + step list on foot, or boarding position strip before a
    // ride)
    var hasContextCard = false
    when (headline) {
        is GuidanceHeadline.Walking -> {
            val activeWalk = state.journey.legsList.getOrNull(headline.legIndex)?.takeIf { it.hasWalk() }?.walk
            if (activeWalk != null && !headline.directionsUnavailable) {
                ActiveWalkContextCard(
                    walk = activeWalk,
                    legIndex = headline.legIndex,
                    activeStepIndex = headline.stepIndex,
                    thenInstruction = headline.thenInstruction,
                    reducedMotion = reducedMotion,
                    language = language,
                    tr = tr,
                )
                hasContextCard = true
            }
        }
        is GuidanceHeadline.WaitingForRide -> {
            if (headline.sideText != null || headline.sectorsLabel != null || headline.thenStop != null) {
                WaitingStandStrip(
                    sideText = headline.sideText,
                    sectorsLabel = headline.sectorsLabel,
                    thenStop = headline.thenStop,
                    tr = tr,
                )
                hasContextCard = true
            }
        }
        else -> Unit
    }

    HorizontalDivider(
        modifier =
            Modifier.padding(
                start = 16.dp,
                end = 16.dp,
                top = if (hasContextCard) 8.dp else 4.dp,
                bottom = 8.dp,
            ),
        thickness = 1.dp,
        color = kj.line,
    )

    FollowTimeline(
        state = state,
        parts = parts,
        reducedMotion = reducedMotion,
        language = language,
        tr = tr,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ActiveWalkContextCard(
    walk: Walk,
    legIndex: Int,
    activeStepIndex: Int,
    thenInstruction: String?,
    reducedMotion: Boolean,
    language: String,
    tr: (String) -> String,
) {
    val kj = kjColors()
    val (meta, stepFreeBadge) = walkMetaSummary(walk, stepFree = false, stationWarning = false)
    val hasSteps = walk.stepsCount > 1
    if (thenInstruction.isNullOrBlank() && meta.isBlank() && !stepFreeBadge && !hasSteps) return

    var expanded by rememberSaveable(legIndex, walk.geometry) { mutableStateOf(false) }

    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
        color = kj.card,
        shape = RoundedCornerShape(14.dp),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 7.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (!thenInstruction.isNullOrBlank()) {
                Text(
                    text = "${followWord("Then", language, tr)}${followColon(language)}$thenInstruction",
                    color = kj.ink,
                    fontSize = 13.5.sp,
                    lineHeight = 18.sp,
                    fontWeight = FontWeight.Medium,
                )
            }
            if (meta.isNotBlank() || stepFreeBadge) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    if (meta.isNotBlank()) {
                        Text(
                            text = meta,
                            color = kj.ink2,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        )
                    }
                    if (stepFreeBadge) {
                        KjTag(text = followWord("Step-free", language, tr), style = KjTagStyle.OK)
                    }
                }
            }
            if (hasSteps) {
                Disclosure(
                    open = expanded,
                    toggle = { expanded = !expanded },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text =
                            if (expanded) followWord("Hide directions", language, tr)
                            else followPhrase("Walking directions ({1})", language, tr, walk.stepsCount),
                        color = kj.ink,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                AnimatedVisibility(
                    visible = expanded,
                    enter =
                        if (reducedMotion) EnterTransition.None
                        else expandVertically(tween(220, easing = KjEase)) + fadeIn(tween(150)),
                    exit =
                        if (reducedMotion) ExitTransition.None
                        else shrinkVertically(tween(180, easing = KjEase)) + fadeOut(tween(120)),
                ) {
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(bottom = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        walk.stepsList.forEachIndexed { idx, step ->
                            FollowWalkStepRow(
                                step = step,
                                active = idx == activeStepIndex,
                                language = language,
                                tr = tr,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun FollowWalkStepRow(
    step: WalkStep,
    active: Boolean,
    language: String,
    tr: (String) -> String,
) {
    val kj = kjColors()
    val arrive = step.kind == WalkStepKind.WALK_STEP_KIND_ARRIVE
    val label =
        if (step.text.isNotBlank()) {
            localizeWalkInstruction(step.text, language, tr)
        } else {
            step.name.ifBlank { FollowText.distance(step.distM) }
        }
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .then(if (active) Modifier.background(kj.brandTint) else Modifier)
                .semantics(mergeDescendants = true) {
                    if (active) selected = true
                }
                .padding(horizontal = 8.dp, vertical = 8.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = FollowIcons.stepVector(step.kind, step.text),
            contentDescription = null,
            modifier = Modifier.padding(top = 1.dp).size(18.dp),
            tint = if (active) kj.ink else kj.ink2,
        )
        Text(
            text = label,
            modifier = Modifier.weight(1f),
            color = kj.ink,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = if (active || arrive) FontWeight.Bold else FontWeight.Normal,
        )
        if (step.hasLevel() && step.hasToLevel() && step.level != step.toLevel) {
            Row(
                modifier =
                    Modifier.heightIn(min = 20.dp)
                        .background(kj.tonal, RoundedCornerShape(4.dp))
                        .padding(horizontal = 6.dp, vertical = 1.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = formatLevel(step.level),
                    color = kj.ink,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                )
                Icon(KIcons.Go, contentDescription = null, modifier = Modifier.size(11.dp), tint = kj.ink)
                Text(
                    text = formatLevel(step.toLevel),
                    color = kj.ink,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                )
            }
        }
    }
}

/** Boarding aid strip matching `.kj .stand` (`index.html:1545-1556`). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WaitingStandStrip(
    sideText: String?,
    sectorsLabel: String?,
    thenStop: String?,
    tr: (String) -> String,
) {
    val kj = kjColors()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
        color = kj.card,
        shape = RoundedCornerShape(14.dp),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (!sideText.isNullOrBlank()) {
                Text(
                    text = sideText,
                    color = kj.ink,
                    fontSize = 14.5.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Bold,
                )
            }
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                if (!sectorsLabel.isNullOrBlank()) {
                    KjTag(text = sectorsLabel, style = KjTagStyle.STRONG)
                }
                if (!thenStop.isNullOrBlank()) {
                    Text(
                        text = "${tr("Then stops at")} $thenStop",
                        color = kj.ink2,
                        fontSize = 13.5.sp,
                        lineHeight = 18.sp,
                    )
                }
            }
        }
    }
}

/** Swiss `.kj .tl` journey timeline grouped by [Part] (preserving through-service `stayOnBoard` legs). */
@Composable
private fun FollowTimeline(
    state: FollowState,
    parts: List<Part>,
    reducedMotion: Boolean,
    language: String,
    tr: (String) -> String,
) {
    val kj = kjColors()
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        val firstPart = parts.firstOrNull()
        if (firstPart is Part.Foot && state.from.isNotBlank()) {
            Box(Modifier.alpha(if (state.arrived || state.legIndex > firstPart.index) 0.5f else 1f)) {
                PlaceRow(time = firstPart.walk.dep, name = shownName(state.from, tr), isOrigin = true)
            }
        }

        parts.forEachIndexed { idx, part ->
            when (part) {
                is Part.Ride -> {
                    val lastLegIdx = part.index + part.legs.size - 1
                    val isCurrent = !state.arrived && state.legIndex in part.index..lastLegIdx
                    val isDone = state.arrived || state.legIndex > lastLegIdx
                    FollowTimelineRideRow(
                        part = part,
                        isCurrent = isCurrent,
                        isDone = isDone,
                        reducedMotion = reducedMotion,
                        language = language,
                        tr = tr,
                    )
                }
                is Part.Foot -> {
                    val isCurrent = !state.arrived && state.legIndex == part.index
                    val isDone = state.arrived || state.legIndex > part.index
                    val nextRide = parts.drop(idx + 1).filterIsInstance<Part.Ride>().firstOrNull()
                    val prevRide = parts.take(idx).filterIsInstance<Part.Ride>().lastOrNull()
                    FollowTimelineWalkRow(
                        part = part,
                        isCurrent = isCurrent,
                        isDone = isDone,
                        isTransfer = prevRide != null && nextRide != null,
                        targetName =
                            nextRide?.from?.quay?.stationName ?: shownName(state.to, tr).ifBlank { part.walk.to.name },
                        tr = tr,
                    )
                }
            }
        }

        val destName = shownName(state.to, tr).ifBlank { followWord("Destination", language, tr) }
        val arrMs = state.arrivalMs ?: (secs(state.journey.shownArr).takeIf { state.journey.arr > 0 })
        if (arrMs != null || destName.isNotBlank()) {
            FollowDestinationRow(
                name = destName,
                arrivalClock = arrMs?.let(FollowText::clock),
                delayMin = state.arrivalDelayMin,
                kj = kj,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FollowTimelineRideRow(
    part: Part.Ride,
    isCurrent: Boolean,
    isDone: Boolean,
    reducedMotion: Boolean,
    language: String,
    tr: (String) -> String,
) {
    val kj = kjColors()
    val r = part.first
    val stroke = lineColors(r.line, r.headsign).stroke(kj.dark)
    val timeW = timelineTimeWidth()
    val railW = TIMELINE_RAIL_WIDTH
    val rowAlpha = if (isDone) 0.48f else 1f
    val depClock = part.from.depMs()?.let(FollowText::clock)
    val arrClock = part.to.arrMs()?.let(FollowText::clock)
    val depDelay = part.from.minutesFromSchedule(boarding = true) ?: 0
    val intermediate = remember(part) { part.intermediate() }
    var stopsOpen by rememberSaveable(part.index, r.tripId) { mutableStateOf(false) }

    Box(
        modifier =
            Modifier.fillMaxWidth()
                .padding(horizontal = 8.dp)
                .clip(RoundedCornerShape(12.dp))
                .then(if (isCurrent) Modifier.background(kj.card) else Modifier)
                .padding(horizontal = 8.dp, vertical = 4.dp)
                .alpha(rowAlpha)
                .drawBehind {
                    val isRtl = layoutDirection == LayoutDirection.Rtl
                    val railPx = railW.toPx()
                    val railLeft = if (isRtl) size.width - timeW.toPx() - railPx else timeW.toPx()
                    val capR = railPx / 2f
                    val top = 6.dp.toPx()
                    val bot = (size.height - 6.dp.toPx()).coerceAtLeast(top + railPx)
                    val p =
                        Path().apply {
                            addRoundRect(
                                RoundRect(
                                    rect = Rect(railLeft, top, railLeft + railPx, bot),
                                    cornerRadius = CornerRadius(capR, capR),
                                ),
                            )
                        }
                    drawPath(p, stroke)
                },
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Column(
                modifier = Modifier.width(timeW).padding(top = 6.dp, bottom = 6.dp, end = 6.dp),
            ) {
                if (depClock != null) {
                    Text(
                        text = depClock,
                        color = kj.ink,
                        fontSize = 15.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.Bold,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }
                if (depDelay != 0) {
                    DelayBadge(depDelay, fontSize = 12.sp)
                }
                if (arrClock != null) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        text = arrClock,
                        color = kj.ink2,
                        fontSize = 13.5.sp,
                        lineHeight = 17.sp,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }
            }

            Box(
                modifier = Modifier.width(railW),
                contentAlignment = Alignment.TopCenter,
            ) {
                Box(
                    modifier =
                        Modifier.padding(top = 4.dp)
                            .requiredSize(24.dp)
                            .shadow(2.dp, CircleShape)
                            .background(Color.White, CircleShape)
                            .border(2.dp, stroke, CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = KIcons.forMode(r.line.mode),
                        contentDescription = null,
                        modifier = Modifier.size(15.dp),
                        tint = Color(0xFF14161A),
                    )
                }
            }

            Column(
                modifier = Modifier.weight(1f).padding(start = TIMELINE_NAME_GAP, top = 4.dp, bottom = 4.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        modifier = Modifier.weight(1f, fill = false).padding(end = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        KjLineBadge(line = r.line, headsign = r.headsign)
                        Text(
                            text = "${part.from.quay.stationName} → ${part.to.quay.stationName}",
                            color = kj.ink,
                            fontSize = 15.sp,
                            lineHeight = 19.sp,
                            fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.SemiBold,
                            maxLines = 4,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (part.from.quay.label.isNotBlank()) {
                        PlatformBadge(call = part.from, bold = true, fontSize = 13.5.sp)
                    }
                }

                if (part.cancelled) {
                    KjSpareChip(primary = followWord("Cancelled", language, tr), level = SpareLevel.MISSED)
                }

                if (part.legs.size > 1) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(KIcons.Stay, contentDescription = null, modifier = Modifier.size(14.dp), tint = kj.ok)
                        Text(
                            text = followWord("Stay on board", language, tr),
                            color = kj.ok,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }

                if (intermediate.isNotEmpty()) {
                    val stopCount = intermediate.size + 1
                    val durSec =
                        (((part.to.arrMs() ?: 0L) - (part.from.depMs() ?: 0L)) / 1000L).toInt().coerceAtLeast(0)
                    val stopNoun =
                        if (stopCount == 1) followWord("stop", language, tr) else followWord("stops", language, tr)
                    Disclosure(
                        open = stopsOpen,
                        toggle = { stopsOpen = !stopsOpen },
                    ) {
                        Text(
                            text = "$stopCount $stopNoun" + (if (durSec > 0) " · ${duration(durSec)}" else ""),
                            color = kj.ink2,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            fontWeight = FontWeight.SemiBold,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        )
                    }
                    AnimatedVisibility(
                        visible = stopsOpen,
                        enter =
                            if (reducedMotion) EnterTransition.None
                            else expandVertically(tween(200, easing = KjEase)) + fadeIn(tween(140)),
                        exit =
                            if (reducedMotion) ExitTransition.None
                            else shrinkVertically(tween(160, easing = KjEase)) + fadeOut(tween(100)),
                    ) {
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            intermediate.forEach { stop ->
                                val t = (stop.arrMs() ?: stop.depMs())?.let(FollowText::clock).orEmpty()
                                Row(
                                    modifier = Modifier.fillMaxWidth().padding(vertical = 1.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    if (t.isNotEmpty()) {
                                        Text(
                                            text = t,
                                            color = kj.ink2,
                                            fontSize = 13.sp,
                                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                        )
                                    }
                                    Text(
                                        text = stop.quay.stationName,
                                        color = kj.ink2,
                                        fontSize = 13.5.sp,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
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

@Composable
private fun FollowTimelineWalkRow(
    part: Part.Foot,
    isCurrent: Boolean,
    isDone: Boolean,
    isTransfer: Boolean,
    targetName: String,
    tr: (String) -> String,
) {
    val kj = kjColors()
    val wk = part.walk
    val timeW = timelineTimeWidth()
    val railW = TIMELINE_RAIL_WIDTH
    val rowAlpha = if (isDone) 0.48f else 1f
    val mins = (wk.durationS + 59) / 60
    val timeLabel = if (wk.directionsUnavailable || wk.durationS <= 0) "" else duration(wk.durationS)

    Box(
        modifier =
            Modifier.fillMaxWidth()
                .padding(horizontal = 8.dp)
                .clip(RoundedCornerShape(12.dp))
                .then(if (isCurrent) Modifier.background(kj.card) else Modifier)
                .padding(horizontal = 8.dp, vertical = 2.dp)
                .alpha(rowAlpha)
                .drawBehind {
                    val isRtl = layoutDirection == LayoutDirection.Rtl
                    val railPx = railW.toPx()
                    val railLeft = if (isRtl) size.width - timeW.toPx() - railPx else timeW.toPx()
                    val railCenter = railLeft + railPx / 2f
                    val dotRadius = 3.2.dp.toPx()
                    val dotStep = 14.dp.toPx()
                    var y = 6.dp.toPx() + dotRadius
                    while (y < size.height - dotRadius) {
                        drawCircle(kj.dot, dotRadius, Offset(railCenter, y))
                        y += dotStep
                    }
                },
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 38.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier.width(timeW).padding(top = 6.dp, bottom = 6.dp, end = 6.dp),
            ) {
                if (timeLabel.isNotEmpty()) {
                    Text(
                        text = timeLabel,
                        color = kj.ink2,
                        fontSize = 13.sp,
                        lineHeight = 17.sp,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }
            }
            Box(
                modifier = Modifier.width(railW),
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier =
                        Modifier.requiredSize(22.dp).background(if (isCurrent) kj.card else kj.surface, CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(KIcons.Walk, contentDescription = null, modifier = Modifier.size(16.dp), tint = kj.ink)
                }
            }
            val summary =
                when {
                    wk.directionsUnavailable -> tr("Walking directions unavailable")
                    targetName.isNotBlank() -> {
                        val verb = if (isTransfer) tr("Change to") else tr("Walk to")
                        val dist = if (wk.distanceM > 0) " · ${FollowText.distance(wk.distanceM)}" else ""
                        "$verb $targetName$dist"
                    }
                    else ->
                        "${tr("Walk")} $mins ${tr("min")}" +
                            (if (wk.distanceM > 0) " · ${FollowText.distance(wk.distanceM)}" else "")
                }
            Text(
                text = summary,
                modifier = Modifier.weight(1f).padding(start = TIMELINE_NAME_GAP, top = 6.dp, bottom = 6.dp),
                color = if (wk.directionsUnavailable) kj.warn else if (isCurrent) kj.ink else kj.ink2,
                fontSize = 14.5.sp,
                lineHeight = 19.sp,
                fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Medium,
            )
        }
    }
}

/** Matches `.kj .tl-place.to` with `.od-pin` (`index.html:1160`) and live arrival clock. */
@Composable
private fun FollowDestinationRow(
    name: String,
    arrivalClock: String?,
    delayMin: Int,
    kj: KjColors,
) {
    val timeW = timelineTimeWidth()
    Row(
        modifier =
            Modifier.fillMaxWidth().heightIn(min = 38.dp).padding(horizontal = 16.dp, vertical = 6.dp).semantics(
                mergeDescendants = true,
            ) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            modifier = Modifier.width(timeW).padding(end = 6.dp),
        ) {
            if (arrivalClock != null) {
                Text(
                    text = arrivalClock,
                    color = if (delayMin >= 1) kj.alarm else kj.ink,
                    fontSize = 15.5.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
            }
            if (delayMin != 0) {
                DelayBadge(delayMin, fontSize = 12.sp)
            }
        }
        Box(
            modifier = Modifier.width(TIMELINE_RAIL_WIDTH),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                modifier =
                    Modifier.size(14.dp)
                        .background(kj.ink, CircleShape)
                        .padding(4.dp)
                        .background(kj.brand, CircleShape),
            )
        }
        Text(
            text = name,
            modifier = Modifier.weight(1f).padding(start = TIMELINE_NAME_GAP),
            color = kj.ink,
            fontSize = 15.5.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Matches `.kj.sheet-foot` + `.actionbar` (`index.html:1117-1136`, `sheet-content.ts:1163-1173`). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FollowActionBar(
    needsReroute: Boolean,
    language: String,
    tr: (String) -> String,
    onStop: () -> Unit,
    onRecenter: () -> Unit,
    onReroute: () -> Unit,
    onDetails: () -> Unit,
    onAr: () -> Unit,
) {
    val kj = kjColors()
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = kj.surface,
    ) {
        Column(Modifier.fillMaxWidth()) {
            HorizontalDivider(thickness = 1.dp, color = kj.line)
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).heightIn(min = 44.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                KjPillButton(
                    onClick = onStop,
                    modifier = Modifier.widthIn(min = 44.dp),
                    containerColor = kj.tonal,
                    contentColor = kj.ink,
                    minHeight = 44.dp,
                    horizontalPadding = 14.dp,
                    contentDescription = followWord("Stop guidance", language, tr),
                ) {
                    Text(
                        text = followStopLabel(language, tr),
                        modifier = Modifier.clearAndSetSemantics {},
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
                KjRoundButton(
                    onClick = onRecenter,
                    contentDescription = followWord("Recenter", language, tr),
                    icon = KIcons.Nav,
                    visualSize = 44.dp,
                )
                KjPillButton(
                    onClick = onAr,
                    modifier = Modifier.widthIn(min = 44.dp),
                    containerColor = kj.tonal,
                    contentColor = kj.ink,
                    minHeight = 44.dp,
                    horizontalPadding = 14.dp,
                    contentDescription = followWord("AR camera", language, tr),
                ) {
                    Text(
                        text = followWord("AR", language, tr),
                        modifier = Modifier.clearAndSetSemantics {},
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.25.sp,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
                KjPillButton(
                    onClick = onDetails,
                    modifier = Modifier.widthIn(min = 44.dp),
                    containerColor = kj.tonal,
                    contentColor = kj.ink,
                    minHeight = 44.dp,
                    horizontalPadding = 14.dp,
                ) {
                    Icon(KIcons.Info, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text(
                        text = followWord("Details", language, tr),
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (!needsReroute) {
                    KjRoundButton(
                        onClick = onReroute,
                        contentDescription = followWord("Reroute", language, tr),
                        icon = FollowIcons.Refresh,
                        visualSize = 44.dp,
                    )
                }
            }
        }
    }
}
