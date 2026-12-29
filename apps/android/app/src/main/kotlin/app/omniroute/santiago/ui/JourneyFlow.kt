package app.omniroute.santiago.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.*
import app.omniroute.santiago.board.BoardSheet
import app.omniroute.santiago.board.TripSheet
import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.sharing.SentRide
import app.omniroute.santiago.sharing.bookmarkFor
import app.omniroute.santiago.sharing.ticketUrl
import app.omniroute.santiago.sports.SportsConnections
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.stationKey
import app.omniroute.santiago.storage.samePlace
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.*
import kante.v1.*
import kante.v1.Place

private val NoOp: () -> Unit = {}

/**
 * In-place presentation cache remembered only inside a mounted [ResultsScreen]. Keeps the last rendered view-data
 * frozen during [MapSheet]'s 200 ms exit animation after [Planner.clearResult] runs, without copying protos per frame
 * or persisting across a disposed/reopened sheet.
 */
private class ResultsExitHolder {
    var plan: PlanResponse? = null
    var selected: Journey? = null
    var from: String = ""
    var to: String = ""
    var arriveBy: Boolean = false
    var collapsed: Boolean = false
    var plannerVisible: Boolean = true
    var canOnboard: Boolean = false
    var transferMarginS: Int = 0
    var lessOutside: Boolean = false
    var stepFree: Boolean = false
    var errorMessage: String? = null
    var outOfCoverage: Boolean = false
    var showLeaveNow: Boolean = false
    var constraintsSummary: String = ""
    var sent: List<SentRide> = emptyList()

    fun recordPlan(
        plan: PlanResponse,
        selected: Journey?,
        from: String,
        to: String,
        arriveBy: Boolean,
        collapsed: Boolean,
        plannerVisible: Boolean,
        canOnboard: Boolean,
        transferMarginS: Int,
        lessOutside: Boolean,
        stepFree: Boolean,
    ) {
        this.plan = plan
        this.selected = selected
        this.from = from
        this.to = to
        this.arriveBy = arriveBy
        this.collapsed = collapsed
        this.plannerVisible = plannerVisible
        this.canOnboard = canOnboard
        this.transferMarginS = transferMarginS
        this.lessOutside = lessOutside
        this.stepFree = stepFree
        this.errorMessage = null
        this.outOfCoverage = false
        this.showLeaveNow = false
        this.constraintsSummary = ""
    }

    fun recordLoading(to: String) {
        this.plan = null
        this.selected = null
        this.from = ""
        this.to = to
        this.errorMessage = null
        this.outOfCoverage = false
        this.showLeaveNow = false
        this.constraintsSummary = ""
    }

    fun recordError(
        to: String,
        message: String,
        outOfCoverage: Boolean,
        showLeaveNow: Boolean,
        constraintsSummary: String,
        sent: List<SentRide>,
    ) {
        this.plan = null
        this.selected = null
        this.from = ""
        this.to = to
        this.errorMessage = message
        this.outOfCoverage = outOfCoverage
        this.showLeaveNow = showLeaveNow
        this.constraintsSummary = constraintsSummary
        this.sent = sent
    }
}

private class DetailExitHolder {
    var preview: JoinPreview? = null
    var journey: Journey? = null
    var from: Place? = null
    var to: Place? = null
    var fromName: String = ""
    var toName: String = ""
    var saved: Boolean = false
    var reminded: Boolean = false
    var following: Boolean = false
    var lessOutside: Boolean = false
    var stepFree: Boolean = false
    var collapsed: Boolean = false
    var transferMarginS: Int = 0
    var faresEnabled: Boolean = false
    var fareTracking: Boolean = false
    var hasFollow: Boolean = false
    var hasShare: Boolean = false
    var hasSave: Boolean = false
    var hasReminder: Boolean = false
    var hasTickets: Boolean = false
    var hasAr: Boolean = false
    var hasStation3D: Boolean = false
    var alternative: Journey? = null
    var hasReplan: Boolean = false

    fun clear() {
        journey = null
        preview = null
        from = null
        to = null
        fromName = ""
        toName = ""
        alternative = null
    }
}

/** The planned rides a link came with, while the trip cannot be looked up. */
@Composable
private fun SentTimetable(rides: List<SentRide>) {
    val kj = kjColors()
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = kj.card,
        border = BorderStroke(1.dp, kj.line),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val day = dayLabel(swissDate(rides[0].dep), swissDate(EngineClock.nowS()))
            Text(
                phrase("The timetable as it was shared · {1}", day),
                color = kj.ink,
                fontSize = 15.sp,
                fontWeight = FontWeight.Bold,
            )
            for (ride in rides) {
                Column {
                    Text(
                        "${swissTime(ride.dep)} ${ride.line} · ${sentStop(ride.from, ride.fromPlatform)}",
                        color = kj.ink,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Medium,
                    )
                    Text(
                        "${swissTime(ride.arr)} ${sentStop(ride.to, ride.toPlatform)}",
                        color = kj.ink2,
                        fontSize = 14.sp,
                    )
                }
            }
        }
    }
}

@Composable
private fun sentStop(name: String, platform: String): String =
    if (platform.isEmpty()) name else "$name, ${tr(if (platform[0].isDigit()) "Platform" else "Bay")} $platform"

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ResultsScreen(model: Planner, modifier: Modifier = Modifier) {
    val exiting = LocalSheetExiting.current
    val holder = remember { ResultsExitHolder() }
    val response = model.plan
    val settings = model.settings
    val prefs = settings.prefs
    val origin = model.plannedFrom?.displayName() ?: model.onLine
    val destination = model.plannedTo?.displayName().orEmpty()
    val error = model.planError
    val displayPlan = if (exiting) holder.plan else if (error == null) response else null
    if (displayPlan == null) {
        val showErrorCard = if (exiting) holder.errorMessage != null else !model.loading
        val headerDestination = if (exiting) holder.to else destination
        val headerLoading = !exiting && model.loading
        val kj = kjColors()
        Column(modifier.verticalScroll(rememberScrollState())) {
            JourneyStatusHeader(headerDestination, headerLoading, if (exiting) NoOp else model::closeResults)
            if (showErrorCard) {
                val outOfCoverage: Boolean
                val message: String
                val showLeaveNow: Boolean
                val constraintsSummary: String
                val sent: List<SentRide>
                if (exiting) {
                    outOfCoverage = holder.outOfCoverage
                    message = holder.errorMessage.orEmpty()
                    showLeaveNow = holder.showLeaveNow
                    constraintsSummary = holder.constraintsSummary
                    sent = holder.sent
                } else {
                    val asked = swissDate(model.time ?: (EngineClock.nowMs() / 1_000).toInt())
                    outOfCoverage = asked !in model.coverage
                    message = if (outOfCoverage) coverageText(model.coverage) else tr(error ?: "No connections found")
                    showLeaveNow = model.time != null
                    constraintsSummary = activeConstraintsSummary(prefs)
                    sent = if (outOfCoverage) emptyList() else model.sentTimetable
                    SideEffect {
                        holder.recordError(
                            headerDestination,
                            message,
                            outOfCoverage,
                            showLeaveNow,
                            constraintsSummary,
                            sent,
                        )
                    }
                }

                Column(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = kj.card,
                        border = BorderStroke(1.dp, kj.line),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier.fillMaxWidth().padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Icon(
                                    imageVector = if (outOfCoverage) KIcons.Clock else KIcons.Alert,
                                    contentDescription = null,
                                    modifier = Modifier.padding(top = 1.dp).size(18.dp),
                                    tint = if (outOfCoverage) kj.ink2 else kj.warn,
                                )
                                Text(
                                    text = message,
                                    color = kj.ink,
                                    fontSize = 15.sp,
                                    lineHeight = 20.sp,
                                    fontWeight = FontWeight.Medium,
                                )
                            }
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                if (outOfCoverage) {
                                    KjPillButton(
                                        onClick = if (exiting) NoOp else ({ model.push(Panel.Time) }),
                                        containerColor = kj.navy,
                                        contentColor = Color.White,
                                        minHeight = 40.dp,
                                    ) {
                                        Icon(KIcons.Clock, contentDescription = null, modifier = Modifier.size(16.dp))
                                        Text(tr("Date and time"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                                    }
                                } else {
                                    KjPillButton(
                                        onClick = if (exiting) NoOp else ({ model.routeAgain() }),
                                        containerColor = kj.navy,
                                        contentColor = Color.White,
                                        minHeight = 40.dp,
                                    ) {
                                        Icon(
                                            Icons.Rounded.Refresh,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                        )
                                        Text(tr("Try again"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                                    }
                                }
                                if (showLeaveNow) {
                                    KjPillButton(
                                        onClick = if (exiting) NoOp else ({ model.updateTime(null, false) }),
                                        containerColor = kj.surface,
                                        contentColor = kj.ink,
                                        border = BorderStroke(1.dp, kj.line),
                                        minHeight = 40.dp,
                                    ) {
                                        Text(tr("Leave now"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                                    }
                                }
                            }
                        }
                    }
                    if (sent.isNotEmpty()) SentTimetable(sent)
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = kj.card,
                        border = BorderStroke(1.dp, kj.line),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            Entry(
                                title = tr("Travel options"),
                                icon = Icons.Rounded.Tune,
                                detail = constraintsSummary,
                                onClick = if (exiting) NoOp else ({ model.push(Panel.Options) }),
                            )
                            HorizontalDivider(Modifier.padding(start = 62.dp), thickness = 1.dp, color = kj.line)
                            Entry(
                                title = tr("Date and time"),
                                icon = Icons.Rounded.Schedule,
                                onClick = if (exiting) NoOp else ({ model.push(Panel.Time) }),
                            )
                        }
                    }
                }
            } else if (!exiting) {
                SideEffect { holder.recordLoading(headerDestination) }
            }
        }
    } else {
        val context = LocalContext.current
        val follow by Follow.state.collectAsState()
        val livePlannerVisible = LocalConfiguration.current.screenWidthDp >= 700 || model.sheetFraction < .8f
        val liveCanOnboard =
            model.destination != null &&
                model.origin == null &&
                model.time == null &&
                !model.arriveBy &&
                context.hasLocation() &&
                model.fix?.current == true &&
                follow == null
        val liveCollapsed = model.sheetFraction <= .18f
        val liveTransferMarginS = model.travelOptions?.transferMarginS ?: 0

        if (!exiting) {
            SideEffect {
                holder.recordPlan(
                    plan = displayPlan,
                    selected = model.active,
                    from = origin,
                    to = destination,
                    arriveBy = model.arriveBy,
                    collapsed = liveCollapsed,
                    plannerVisible = livePlannerVisible,
                    canOnboard = liveCanOnboard,
                    transferMarginS = liveTransferMarginS,
                    lessOutside = prefs.lessOutside,
                    stepFree = prefs.needsStepFree,
                )
            }
        }

        val shownSelected = if (exiting) holder.selected else model.active
        val shownOrigin = if (exiting) holder.from else origin
        val shownDestination = if (exiting) holder.to else destination
        val shownArriveBy = if (exiting) holder.arriveBy else model.arriveBy
        val shownCollapsed = if (exiting) holder.collapsed else liveCollapsed
        val shownPlannerVisible = if (exiting) holder.plannerVisible else livePlannerVisible
        val shownCanOnboard = if (exiting) holder.canOnboard else liveCanOnboard
        val shownTransferMarginS = if (exiting) holder.transferMarginS else liveTransferMarginS
        val shownLessOutside = if (exiting) holder.lessOutside else prefs.lessOutside
        val shownStepFree = if (exiting) holder.stepFree else prefs.needsStepFree

        Column(modifier) {
            val ski = settings.addons["ski"] == true
            val bike = settings.addons["mtb"] == true
            val request = model.request
            if (!exiting && (ski || bike) && request != null && model.sheetFraction > .24f) {
                SportsConnections(
                    model.client,
                    request,
                    model.timetable ?: displayPlan,
                    ski,
                    bike,
                    model::mountainConnection,
                    publicTrip = model.publicSportsTrip,
                )
            }
            JourneyResults(
                displayPlan,
                if (exiting) ({ _: Journey -> }) else model::details,
                modifier = Modifier.fillMaxWidth().weight(1f),
                selected = shownSelected,
                onPage = if (exiting) ({ _: String -> }) else model::page,
                loading = if (exiting) false else model.loading,
                lessOutside = shownLessOutside,
                arriveBy = shownArriveBy,
                stepFree = shownStepFree,
                onLessOutside =
                    if (!shownPlannerVisible) {
                        if (exiting) ({ _: Boolean -> })
                        else
                            ({
                                settings.update(prefs.copy(lessOutside = it))
                                model.route()
                            })
                    } else null,
                onClose = if (exiting) NoOp else model::closeResults,
                onOnboard =
                    if (shownCanOnboard) {
                        if (exiting) NoOp else ({ model.push(Panel.Onboard) })
                    } else null,
                from = shownOrigin,
                to = shownDestination,
                collapsed = shownCollapsed,
                onExpand = if (exiting) NoOp else model::expand,
                transferMarginS = shownTransferMarginS,
                onTime =
                    if (!shownPlannerVisible) {
                        if (exiting) NoOp else ({ model.push(Panel.Time) })
                    } else null,
            )
        }
    }
}

@Composable
internal fun DetailScreen(model: Planner, follow: FollowState?, modifier: Modifier = Modifier) {
    val exiting = LocalSheetExiting.current
    val holder = remember { DetailExitHolder() }
    val context = LocalContext.current
    val preview = if (exiting) holder.preview else model.joinPreview
    val journey = if (exiting) holder.journey else preview?.shown(follow) ?: model.active
    if (journey == null) {
        if (!exiting) SideEffect { holder.clear() }
        return
    }
    val from = if (exiting) holder.from else preview?.from ?: model.plannedFrom
    val to = if (exiting) holder.to else preview?.to ?: model.plannedTo
    val settings = model.settings
    val prefs = settings.prefs
    val addons = settings.addons
    val following =
        when {
            exiting -> holder.following
            preview != null -> preview.guiding(follow)
            else -> follow?.journey?.sameGuidedRoute(journey) == true
        }
    val record =
        remember(from, to, journey, model.plan, model.arriveBy, model.travelOptions, exiting, preview) {
            if (exiting || preview != null) null else model.shareRecord()
        }
    val now = journeyNow()
    val clock by EngineClock.offsetMs.collectAsState()
    val liveReminded =
        remember(record, journey, model.reminderRevision, now) {
            record?.let { context.isReminderSet(it, journey) } == true
        }
    val reminded = if (exiting) holder.reminded else liveReminded
    if (!exiting) {
        LaunchedEffect(record, journey, clock) {
            if (record != null) {
                val changed =
                    context.syncDeparture(record, journey) {
                        model.tell("Reminder cancelled because boarding is no longer possible.")
                    }
                if (changed) model.reminderRevision++
            }
        }
    }
    val bookmark =
        remember(record, journey) {
            record?.let { bookmarkFor(it, journey) }
        }
    val savedTrip = if (exiting) null else bookmark?.let { model.library.findTrip(it.trip) }
    val saved = if (exiting) holder.saved else savedTrip != null
    if (!exiting) {
        LaunchedEffect(savedTrip?.id, bookmark?.arr) {
            if (savedTrip != null && bookmark != null) model.library.extendTrip(savedTrip.id, bookmark.arr)
        }
    }
    val parts = remember(journey) { journey.parts() }
    val changes = remember(parts) { transfers(parts) }
    val cannotStart = remember(journey, changes, now) { journeyCannotStartReason(journey, changes, now) }
    val ended = cannotStart == JourneyCannotStartReason.ENDED
    val ridesEmpty = remember(parts) { parts.none { it is Part.Ride } }
    val onJoin =
        rememberJoinTrip(
            model,
            journey,
            from,
            to,
            enabled = !exiting && preview == null && !ridesEmpty && (model.request?.viaCount ?: 0) == 0,
        )
    val underDetails = model.stack.getOrNull(model.stack.lastIndex - 1)
    val isSportDetail = underDetails is Panel.Addon && underDetails.sportsTrip != null
    val inCurrentPlan = preview == null && remember(model.plan, journey) { model.plan?.lists(journey) == true }
    val liveViableAlternative =
        remember(
            model.plan,
            journey,
            now,
            model.arriveBy,
            prefs.lessOutside,
            prefs.maxWalkMin,
            isSportDetail,
            inCurrentPlan,
            exiting,
        ) {
            if (exiting || isSportDetail || !inCurrentPlan) null
            else
                findViableAlternative(
                    plan = model.plan,
                    current = journey,
                    now = now,
                    arriveBy = model.arriveBy,
                    lessOutside = prefs.lessOutside,
                    maxWalkMin = prefs.maxWalkMin.toFloat(),
                )
        }
    val viableAlternative = if (exiting) holder.alternative else liveViableAlternative
    // Without a plan on screen (details reopened from guidance after another plan was closed) the model's
    // destination, time and ride still describe that other search, so only this journey's own end counts.
    val canReplan =
        preview == null &&
            !isSportDetail &&
            when {
                inCurrentPlan -> model.destination != null || to != null
                else -> model.plan == null && to != null
            }
    val liveOnReplan: (() -> Unit)? =
        if (following && follow != null) {
            { model.resumeDirections(follow) }
        } else if (canReplan) {
            { replanJourneyPreservingConstraints(model, journey, from, to) }
        } else null

    var more by remember(exiting, preview) { mutableStateOf(false) }
    var replace by remember(from, to, exiting) { mutableStateOf(false) }
    if (!exiting && replace && from != null && to != null) {
        AlertDialog(
            onDismissRequest = { replace = false },
            title = { Text(tr("Start following this journey?")) },
            text = { Text(tr("Directions and alerts for your current journey will stop.")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        replace = false
                        model.send(Effect.Follow(journey, from, to))
                    },
                ) {
                    Text(tr("Start"))
                }
            },
            dismissButton = { TextButton(onClick = { replace = false }) { Text(tr("Cancel")) } },
        )
    }
    val boarding = rememberBoardingFormationSource(model.client, wheelchair = prefs.wheelchair)
    // Validate the entrance with the same constraints as the 3D viewer.
    val stationWalkPrefs =
        remember(prefs) {
            StationRouter.Prefs(
                stepFree = prefs.needsStepFree,
                fewerStairs = prefs.fewerStairs,
                noEscalators = prefs.noEscalators,
                wheelchair = prefs.wheelchair,
                walkKmh = prefs.walkKmh,
            )
        }
    val liveCanReminder =
        record != null &&
            !following &&
            (reminded || journey.dep - now > 180L && cannotStart == JourneyCannotStartReason.NONE)
    val liveStation3D = addons["station-3d"] == true
    val liveFaresEnabled = preview == null && addons["fares"] == true
    val liveFromName = from?.displayName() ?: follow?.from.orEmpty()
    val liveToName = to?.displayName() ?: follow?.to.orEmpty()
    val liveCollapsed = model.sheetFraction <= .18f
    val liveTransferMarginS =
        if (preview != null) prefs.options().transferMarginS else model.travelOptions?.transferMarginS ?: 0

    if (!exiting) {
        SideEffect {
            holder.preview = preview
            holder.journey = journey
            holder.from = from
            holder.to = to
            holder.fromName = liveFromName
            holder.toName = liveToName
            holder.saved = saved
            holder.reminded = reminded
            holder.following = following
            holder.lessOutside = prefs.lessOutside
            holder.stepFree = prefs.needsStepFree
            holder.collapsed = liveCollapsed
            holder.transferMarginS = liveTransferMarginS
            holder.faresEnabled = liveFaresEnabled
            holder.fareTracking = prefs.fareTracking
            holder.hasFollow = following || (from != null && to != null)
            holder.hasShare = record != null
            holder.hasSave = bookmark != null
            holder.hasReminder = liveCanReminder
            holder.hasTickets = preview == null && from != null && to != null
            holder.hasAr = addons["ar"] == true
            holder.hasStation3D = liveStation3D
            holder.alternative = liveViableAlternative
            holder.hasReplan = liveOnReplan != null
        }
    }

    val actions =
        if (exiting) {
            JourneyActions(
                onFollow = if (holder.hasFollow) NoOp else null,
                onShare = if (holder.hasShare) NoOp else null,
                onSave = if (holder.hasSave) NoOp else null,
                onReminder = if (holder.hasReminder) NoOp else null,
                onTickets = if (holder.hasTickets) NoOp else null,
                onStation = { _ -> },
                onTrain = { _ -> },
                onFollowVehicle = { _ -> },
                onLeg = { _ -> },
                onStep = { _, _ -> },
                onAr = if (holder.hasAr) NoOp else null,
                onMore = if (preview == null) NoOp else null,
                onOverview = NoOp,
                boarding = boarding,
                onPlatform3D = if (holder.hasStation3D) ({ _, _ -> }) else null,
                onStationWalkBoarding = if (holder.hasStation3D) ({ _, _, _ -> }) else null,
                stationWalkPrefs = stationWalkPrefs,
                onStationRoute = if (holder.hasStation3D) ({ _, _, _ -> }) else null,
                onStationWalk = if (holder.hasStation3D) ({ _, _ -> }) else null,
                alternative = viableAlternative,
                onSelectAlternative = if (viableAlternative != null) ({ _ -> }) else null,
                onReplan = if (holder.hasReplan) NoOp else null,
            )
        } else {
            JourneyActions(
                onFollow =
                    if (following) {
                        {
                            Follow.stop(context)
                            model.stack.removeAll { it == Panel.FollowRide }
                            if (!isSportDetail && preview == null)
                                prepareJourneyQueryContext(model, journey, from, to, clearIfNoDestination = true)
                            model.gesture()
                        }
                    } else if (from != null && to != null) {
                        {
                            if (follow != null && !follow.arrived) replace = true
                            else model.send(Effect.Follow(journey, from, to))
                        }
                    } else null,
                onShare = if (record != null) model::share else null,
                onSave = if (bookmark != null) model::save else null,
                onReminder =
                    if (
                        record != null &&
                            !following &&
                            (reminded || journey.dep - now > 180L && cannotStart == JourneyCannotStartReason.NONE)
                    ) {
                        { model.send(Effect.Reminder(record, journey)) }
                    } else null,
                onTickets =
                    if (preview == null && from != null && to != null) {
                        {
                            model.send(Effect.Browse(ticketUrl(from, to, journey)))
                        }
                    } else null,
                onStation = { model.show(it.asPlace(), it.label.takeIf(String::isNotBlank)) },
                onTrain = { model.ride(it.tripId, it.serviceDate, it.from.quay.id.ifBlank { it.from.quay.stationId }) },
                onFollowVehicle = {
                    model.gesture()
                    model.explorer.followRide(it, journey)
                },
                onLeg = { model.focusLeg(it) },
                onStep = { leg, step -> model.focusLeg(leg, step) },
                onAr =
                    if (addons["ar"] == true) {
                        { model.push(Panel.Addon("ar")) }
                    } else null,
                onMore = if (preview == null) ({ more = true }) else null,
                onOverview = {
                    model.highlightedLeg = null
                    model.move(fit = true)
                },
                boarding = boarding,
                onPlatform3D =
                    if (liveStation3D)
                        { quay, train ->
                            model.push(
                                Panel.Station(
                                    quay.stationId,
                                    to = quay.label.takeIf(String::isNotBlank),
                                    toSector = train?.pickSectors?.firstOrNull(),
                                    boarding = train,
                                    toQuay = quay,
                                ),
                            )
                        }
                    else null,
                onStationWalkBoarding =
                    if (liveStation3D)
                        { a, b, train ->
                            model.push(
                                Panel.Station(
                                    a.stationId,
                                    a.label,
                                    b.label,
                                    a.sectors,
                                    train?.pickSectors?.firstOrNull() ?: b.sectors,
                                    boarding = train,
                                    fromQuay = a,
                                    toQuay = b,
                                ),
                            )
                        }
                    else null,
                stationWalkPrefs = stationWalkPrefs,
                onStationRoute =
                    if (liveStation3D)
                        { id, a, b ->
                            model.push(Panel.Station(id, fromPoint = a, toPoint = b))
                        }
                    else null,
                onStationWalk =
                    if (liveStation3D)
                        { a, b ->
                            model.push(
                                Panel.Station(
                                    a.stationId,
                                    a.label,
                                    b.label,
                                    a.sectors,
                                    b.sectors,
                                    fromQuay = a,
                                    toQuay = b,
                                ),
                            )
                        }
                    else null,
                alternative = viableAlternative,
                onSelectAlternative =
                    if (viableAlternative != null) {
                        { alt -> model.details(alt) }
                    } else null,
                onReplan = liveOnReplan,
            )
        }
    val fromName = if (exiting) holder.fromName else liveFromName
    val toName = if (exiting) holder.toName else liveToName
    val shownLessOutside = if (exiting) holder.lessOutside else prefs.lessOutside
    val shownStepFree = if (exiting) holder.stepFree else prefs.needsStepFree
    val shownCollapsed = if (exiting) holder.collapsed else liveCollapsed
    val shownTransferMarginS = if (exiting) holder.transferMarginS else liveTransferMarginS
    val shownFaresEnabled = if (exiting) holder.faresEnabled else liveFaresEnabled
    val shownFareTracking = if (exiting) holder.fareTracking else prefs.fareTracking
    JourneyDetails(
        journey,
        if (exiting) NoOp
        else
            ({
                model.back()
                Unit
            }),
        modifier,
        actions,
        onJoin = onJoin,
        sharedJourney = !exiting && preview == null && model.isSharedJourney(journey),
        saved = saved,
        reminded = reminded,
        lessOutside = shownLessOutside,
        from = fromName,
        to = toName,
        onClose = if (exiting) NoOp else if (preview != null) model::closeJoinPreview else model::closeResults,
        following = following,
        stepFree = shownStepFree,
        collapsed = shownCollapsed,
        onExpand = if (exiting) NoOp else model::expand,
        transferMarginS = shownTransferMarginS,
        fare = {
            if (preview != null) {
                preview.label(follow)?.let { row ->
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) { JoinMeetingLabel(row) }
                }
            } else
                app.omniroute.santiago.fares.JourneyFare(
                    journey,
                    from,
                    to,
                    shownFaresEnabled && shownFareTracking,
                    onSuggestions =
                        if (shownFaresEnabled) {
                            if (exiting) NoOp else ({ model.push(Panel.Addon("fares")) })
                        } else null,
                )
        },
    )
    if (!exiting && more) {
        val showBell =
            !following &&
                actions.onReminder != null &&
                (reminded || now < journey.dep && cannotStart == JourneyCannotStartReason.NONE)
        JourneyMoreSheet(
            journey = journey,
            onJoin = onJoin,
            from = fromName,
            to = toName,
            saved = saved,
            reminded = reminded,
            following = following,
            cannotStart = cannotStart,
            constraintsSummary = activeConstraintsSummary(prefs),
            onDismiss = { more = false },
            onReplan = liveOnReplan,
            onReminder = actions.onReminder?.takeIf { showBell },
            onSave = actions.onSave?.takeIf { saved || !ended },
            onShare = actions.onShare,
            onTickets = actions.onTickets?.takeIf { !ridesEmpty },
            onFares =
                if (liveFaresEnabled) {
                    { model.push(Panel.Addon("fares")) }
                } else null,
            onOptions = { openJourneyOptions(model, journey, from, to, isSportDetail) },
            onTime = {
                if (following && follow != null) model.editJourneyTime(follow.journey.dep, false, follow)
                else openJourneyTime(model, journey, from, to, isSportDetail)
            },
        )
    }
}

@Composable
private fun activeConstraintsSummary(prefs: app.omniroute.santiago.storage.Preferences): String = buildList {
    if (prefs.wheelchair) add(tr("Wheelchair accessible")) else if (prefs.stepFree) add(tr("Step-free"))
    if (prefs.extraChangeMin > 0) add("+" + prefs.extraChangeMin + " min")
    if (prefs.lessOutside) add(tr("Less outside"))
}
    .joinToString(" · ")

/** The ride you sit on when a plan was made from on board (`RideLeg.onboard`), always its first leg. */
private fun Journey.onboardRide(): RideLeg? = legsList.firstOrNull()?.takeIf { it.hasRide() && it.ride.onboard }?.ride

/**
 * Ensures [model]'s query state describes the displayed [journey] rather than an unrelated closed search. When
 * [model.plan] lists [journey], the existing query is kept; otherwise foreign search fields are cleared and rebound to
 * [journey]'s own endpoints, leaving live GPS starts and on-board starts open so [Planner.route] acquires a fresh
 * position instead of pinning an old coordinate.
 *
 * When [clearIfNoDestination] is true and [journey] has no destination of its own, foreign search fields are still
 * cleared so opening Time or Travel options cannot reroute that other search.
 */
internal fun prepareJourneyQueryContext(
    model: Planner,
    journey: Journey,
    from: kante.v1.Place?,
    to: kante.v1.Place?,
    dropOnboard: Boolean = false,
    clearIfNoDestination: Boolean = false,
): Boolean {
    val ownsQuery = model.plan?.lists(journey) == true
    val destination = if (ownsQuery) model.destination ?: to else to
    if (destination == null) {
        if (!ownsQuery && clearIfNoDestination) {
            model.origin = null
            model.destination = null
            model.onboard = null
            model.onLine = ""
            model.time = null
            model.arriveBy = false
        }
        return false
    }
    model.destination = destination
    if (!ownsQuery) {
        model.origin = null
        model.onboard = null
        model.onLine = ""
        model.time = null
        model.arriveBy = false
    } else if (dropOnboard && model.onboard != null) {
        // A ride you were on can be cancelled or over by now. Asking Kante to plan from that vehicle again
        // would start from somewhere you no longer are. A cancelled or missed later change keeps it.
        model.onboard = null
        model.onLine = ""
    }
    // Only a place you chose is pinned as the start. The live start and the vehicle position of an on-board
    // plan stay open, so Planner.route() takes a current fix or asks for a new one, never an old position.
    if (
        model.origin == null &&
            model.onboard == null &&
            journey.onboardRide() == null &&
            from != null &&
            !from.isLiveStart() &&
            (from.hasPos() || from.id.isNotBlank())
    ) {
        model.origin = from
    }
    return true
}

internal fun openJourneyOptions(
    model: Planner,
    journey: Journey,
    from: kante.v1.Place?,
    to: kante.v1.Place?,
    isSportDetail: Boolean = false,
) {
    if (!isSportDetail) prepareJourneyQueryContext(model, journey, from, to, clearIfNoDestination = true)
    model.push(Panel.Options)
}

internal fun openJourneyTime(
    model: Planner,
    journey: Journey,
    from: kante.v1.Place?,
    to: kante.v1.Place?,
    isSportDetail: Boolean = false,
) {
    if (!isSportDetail) prepareJourneyQueryContext(model, journey, from, to, clearIfNoDestination = true)
    model.push(Panel.Time)
}

/**
 * Replans a disrupted or ended journey without dropping user constraints (accessibility, walk speed, max walk, extra
 * change time, modes, or less-outside preference — all read from `model.settings.prefs`).
 *
 * The model's destination, time and ride describe [journey] only while it is listed in the plan on screen. Otherwise
 * they belong to another search (a plan closed over a followed trip leaves them behind), so the journey's own [from]
 * and [to] are used with the default "leave now" and nothing of that search is routed. Recovery keeps the original
 * query: a depart-at time is only moved when it has already passed, and then to "now" without saving a time mode, so
 * earlier alternatives and a still viable first leg stay in the answer.
 */
internal fun replanJourneyPreservingConstraints(
    model: Planner,
    journey: Journey,
    from: kante.v1.Place?,
    to: kante.v1.Place?,
    nowSec: Int = EngineClock.nowS(),
) {
    val cannotStart = journeyCannotStartReason(journey, transfers(journey.parts()), nowSec.toLong())
    val isEnded = cannotStart == JourneyCannotStartReason.ENDED
    val disrupted = cannotStart != JourneyCannotStartReason.NONE && !isEnded
    val currentPlan = model.plan
    if (
        !prepareJourneyQueryContext(
            model = model,
            journey = journey,
            from = from,
            to = to,
            dropOnboard = isEnded || journey.onboardRide()?.cancelled == true,
        )
    )
        return
    val onDetailsOverResults =
        model.panel == Panel.Details && model.stack.getOrNull(model.stack.lastIndex - 1) == Panel.Results
    val departAt = model.time?.takeIf { !model.arriveBy }
    when {
        isEnded -> model.updateTime(null, false)
        // updateTime(seconds) would also store the time mode, which an automatic recovery must not change.
        disrupted && departAt != null && departAt <= nowSec -> model.updateTime(null, false)
        model.time != null &&
            model.arriveBy &&
            disrupted &&
            !model.loading &&
            currentPlan?.earlier?.isNotEmpty() == true &&
            onDetailsOverResults -> {
            model.back()
            model.page(currentPlan.earlier)
        }
        else -> model.route()
    }
}

@Composable
internal fun Board(model: Planner, panel: Panel.Board, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val station = panel.station
    val initial = remember(panel) { panel.filter }
    val available = model.settings.addons["station-3d"] == true
    val key by
        produceState<String?>(null, station, available, panel.localOnly) {
            value = if (available) stationKey(context, station.id) ?: stationKey(context, station.name) else null
            if (!panel.localOnly) context.widgetStop(station)
        }
    BoardSheet(
        client = model.client,
        localOnly = panel.localOnly,
        station = station,
        onClose = { model.back() },
        onTrip = {
            model.trip = null
            model.push(Panel.TripInfo(it, localOnly = panel.localOnly))
        },
        onDirections = { model.choose(it, localOnly = panel.localOnly) },
        onTripAt = { request, quay ->
            model.trip = null
            model.push(Panel.TripInfo(request, quay, panel.localOnly))
        },
        onFollowVehicle = { tripId, date, seq, line, headsign ->
            model.gesture()
            model.explorer.followDeparture(tripId, date, seq, line, headsign, station)
        },
        onStation = model::station,
        onWidget = {
            if (!context.pinBoard(station)) model.tell("Add the departures widget from your home screen.")
        },
        modifier = modifier,
        initialPlatform = initial,
        onPlatformChange = { panel.filter = it },
        onModel = key?.let { id -> { model.push(Panel.Station(id, panel.platform)) } },
        onModelAt = key?.let { id -> { from -> model.push(Panel.Station(id, from)) } },
        onFrom = { model.choose(station, start = true, localOnly = panel.localOnly) },
        onFavorite = { model.toggleFavorite(station) },
        saved = model.library.places.any { samePlace(it.place, station) },
    )
}

@Composable
internal fun TripInfo(model: Planner, panel: Panel.TripInfo, modifier: Modifier = Modifier) {
    TripSheet(
        client = model.client,
        localOnly = panel.localOnly,
        request = panel.request,
        onClose = { model.back() },
        initialPlatform = panel.quayId,
        onFollowVehicle = { trip ->
            model.gesture()
            model.explorer.followTrip(trip, trip.callsList.firstOrNull { it.quay.id == panel.quayId }?.seq)
        },
        onStation3D =
            if (model.settings.addons["station-3d"] == true)
                { quay, train ->
                    model.push(
                        Panel.Station(
                            quay.stationId,
                            to = quay.label.takeIf(String::isNotBlank),
                            toSector = train?.pickSectors?.firstOrNull(),
                            boarding = train,
                        ),
                    )
                }
            else null,
        onStation = { model.show(it.asPlace(), it.label.takeIf(String::isNotBlank), localOnly = panel.localOnly) },
        onRide = { ref ->
            val label = model.trip?.let { lineLabel(it.line) + " · " + it.headsign }.orEmpty()
            model.fromRide(ref, label)
        },
        onLoaded = { trip ->
            val move = model.trip?.tripId != trip.tripId
            model.trip = trip
            if (move) model.move(fit = true)
        },
        modifier = modifier,
    )
}

internal fun openGuidanceDetails(model: Planner, follow: FollowState) {
    if (model.joinPreview?.guiding(follow) == true) {
        model.gesture()
        if (model.stack.getOrNull(model.stack.lastIndex - 1) == Panel.Details) model.back()
        else model.push(Panel.Details)
        model.move(fit = true)
        return
    }
    model.joinPreview = null
    if (model.active?.sameGuidedRoute(follow.journey) != true) {
        val query = model.guidanceQuery(follow)
        model.plannedFrom = query?.from
        model.plannedTo = query?.to
    }
    prepareJourneyQueryContext(model, follow.journey, model.plannedFrom, model.plannedTo, clearIfNoDestination = true)
    model.details(follow.journey)
}

@Composable
internal fun Guidance(model: Planner, follow: FollowState?, modifier: Modifier = Modifier, hillMap: HillMap? = null) {
    val context = LocalContext.current
    if (follow == null) {
        LaunchedEffect(Unit) { if (Follow.state.value == null && model.panel == Panel.FollowRide) model.back() }
        return
    }
    FollowSheet(
        follow,
        hillMap = hillMap,
        onStop = {
            Follow.stop(context)
            model.gesture()
            model.back()
        },
        onRecenter = {
            model.lockPosition = true
            model.faceForward = true
            model.move(follow.position, 17.0, follow.bearing?.toDouble())
        },
        onReroute = { model.resumeDirections(follow) },
        onDetails = { openGuidanceDetails(model, follow) },
        onAr = {
            if (model.settings.addons["ar"] == true) model.push(Panel.Addon("ar")) else model.push(Panel.Addons)
        },
        modifier = modifier,
        onAcceptOffer = {
            if (Follow.acceptRideOffer(context)) {
                model.joinPreview = null
                model.lockPosition = true
                model.faceForward = true
            } else model.tell("That connection is no longer available.")
        },
        onDismissOffer = Follow::dismissRideOffer,
        accessNotice = { GuidanceAccess(model.settings.prefs.tripNotice, model.settings.prefs.alightBuzz) },
    )
}
