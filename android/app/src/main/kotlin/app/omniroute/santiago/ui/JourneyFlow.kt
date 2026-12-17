package app.omniroute.santiago.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import app.omniroute.santiago.*
import app.omniroute.santiago.board.BoardSheet
import app.omniroute.santiago.board.TripSheet
import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.sharing.bookmarkFor
import app.omniroute.santiago.sharing.ticketUrl
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.stationKey
import app.omniroute.santiago.sports.SportsConnections
import app.omniroute.santiago.storage.samePlace
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.*
import kante.v1.*

@Composable
internal fun ResultsScreen(model: Planner, modifier: Modifier = Modifier) {
    val response = model.plan
    val settings = model.settings
    val prefs = settings.prefs
    val origin = model.plannedFrom?.displayName() ?: model.onLine
    val destination = model.plannedTo?.displayName().orEmpty()
    val error = model.planError
    if (error != null || response == null) {
        Column(modifier.verticalScroll(rememberScrollState())) {
            JourneyStatusHeader(destination, model.loading, model::closeResults)
            if (!model.loading) {
                val asked = swissDate(model.time ?: (EngineClock.nowMs() / 1_000).toInt())
                if (asked !in model.coverage) Notice(coverageText(model.coverage))
                else Notice(error ?: "No connections found", "Try again") { model.route() }
                if (model.time != null) {
                    Entry(tr("Leave now"), Icons.Rounded.Schedule, onClick = { model.updateTime(null, false) })
                }
                Entry(tr("Travel options"), Icons.Rounded.Tune, onClick = { model.push(Panel.Options) })
                Entry(tr("Date and time"), Icons.Rounded.Schedule, onClick = { model.push(Panel.Time) })
            }
        }
    } else {
        // Observe readiness while the list is actually visible. On restoration
        // the table may already be loaded before the saved plan is installed.
        if (prefs.lessOutside) {
            val shelters by JourneyData.shelterLoad.collectAsState()
            if (!model.loading && shelters is ShelterLoad.Ready) {
                LaunchedEffect(response) { model.adoptShelteredPick() }
            }
        }
        Column(modifier) {
            val context = LocalContext.current
            val follow by Follow.state.collectAsState()
            val plannerVisible = LocalConfiguration.current.screenWidthDp >= 700 || model.sheetFraction < .8f
            val canOnboard = model.destination != null &&
                model.origin == null &&
                model.time == null &&
                !model.arriveBy &&
                context.hasLocation() &&
                model.fix?.current == true &&
                follow == null
            val ski = settings.addons["ski"] == true
            val bike = settings.addons["mtb"] == true
            val request = model.request
            if ((ski || bike) && request != null && model.sheetFraction > .24f) {
                SportsConnections(model.client, request, model.timetable ?: response, ski, bike, model::mountainConnection)
            }
            JourneyResults(response, model::details, modifier = Modifier.fillMaxWidth().weight(1f),
                selected = model.active, onPage = model::page,
                loading = model.loading, lessOutside = prefs.lessOutside, arriveBy = model.arriveBy,
                stepFree = prefs.needsStepFree,
                onLessOutside = if (!plannerVisible) {
                    { settings.update(prefs.copy(lessOutside = it)); model.route() }
                } else null,
                onClose = model::closeResults,
                onOnboard = if (canOnboard) {{ model.push(Panel.Onboard) }} else null,
                from = origin, to = destination,
                collapsed = model.sheetFraction <= .18f, onExpand = model::expand,
                transferMarginS = model.travelOptions?.transferMarginS ?: 0,
                onTime = if (!plannerVisible) {{ model.push(Panel.Time) }} else null)
        }
    }
}

@Composable
internal fun DetailScreen(model: Planner, follow: FollowState?, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val journey = model.active ?: return
    val from = model.plannedFrom
    val to = model.plannedTo
    val settings = model.settings
    val prefs = settings.prefs
    val addons = settings.addons
    val following = follow?.journey?.sameAs(journey) == true
    val record = remember(from, to, journey, model.arriveBy, model.travelOptions) { model.shareRecord() }
    val now = journeyNow()
    val clock by EngineClock.offsetMs.collectAsState()
    val reminded = remember(record, journey, model.reminderRevision, now) { record?.let { context.isReminderSet(it, journey) } == true }
    LaunchedEffect(record, journey, clock) {
        if (record != null) {
            val changed = context.syncDeparture(record, journey) {
                model.tell("Reminder cancelled because boarding is no longer possible.")
            }
            if (changed) model.reminderRevision++
        }
    }
    val bookmark = remember(record, journey, model.senderTiming) {
        record?.let { bookmarkFor(it, journey, model.senderTiming) }
    }
    val savedTrip = bookmark?.let { model.library.findTrip(it.share) }
    val saved = savedTrip != null
    LaunchedEffect(savedTrip?.id, bookmark?.arr) {
        if (savedTrip != null) model.library.extendTrip(savedTrip.id, bookmark.arr)
    }
    var more by remember { mutableStateOf(false) }
    var replace by remember(from, to) { mutableStateOf(false) }
    if (replace && from != null && to != null) {
        AlertDialog(
            onDismissRequest = { replace = false },
            title = { Text(tr("Start following this journey?")) },
            text = { Text(tr("Directions and alerts for your current journey will stop.")) },
            confirmButton = { TextButton(onClick = {
                replace = false
                model.send(Effect.Follow(journey, from, to))
            }) { Text(tr("Start")) } },
            dismissButton = { TextButton(onClick = { replace = false }) { Text(tr("Cancel")) } },
        )
    }
    val actions = JourneyActions(
        onFollow = if (following) {{
            Follow.stop(context)
            model.stack.removeAll { it == Panel.FollowRide }
            model.gesture()
        }} else if (from != null && to != null) {{
            if (follow != null && !follow.arrived) replace = true
            else model.send(Effect.Follow(journey, from, to))
        }} else null,
        onShare = if (record != null) model::share else null,
        onSave = if (bookmark != null) model::save else null,
        onReminder = if (record != null && !following && (reminded ||
            journey.dep - now > 180L && !journey.cancelled && !journey.missed))
            {{ model.send(Effect.Reminder(record, journey)) }} else null,
        onTickets = if (from != null && to != null) {{
            model.send(Effect.Browse(ticketUrl(from, to, journey)))
        }} else null,
        onStation = { model.show(it.asPlace(), it.label.takeIf(String::isNotBlank)) },
        onTrain = { model.ride(it.tripId, it.serviceDate, it.from.quay.id.ifBlank { it.from.quay.stationId }) },
        onFollowVehicle = { model.gesture(); model.explorer.followRide(it, journey) },
        onLeg = { model.focusLeg(it) },
        onStep = { leg, step -> model.focusLeg(leg, step) },
        onAr = if (addons["ar"] == true) {{ model.push(Panel.Addon("ar")) }} else null,
        onMore = { more = true },
        onOverview = { model.highlightedLeg = null; model.move(fit = true) },
        boarding = rememberBoardingFormationSource(model.client, wheelchair = prefs.wheelchair),
        onPlatform3D = if (addons["station-3d"] == true) { quay, train ->
            model.push(Panel.Station(quay.stationId, to = quay.label.takeIf(String::isNotBlank),
                toSector = train?.pickSectors?.firstOrNull(), boarding = train, toQuay = quay))
        } else null,
        onStationWalkBoarding = if (addons["station-3d"] == true) { a, b, train ->
            model.push(Panel.Station(a.stationId, a.label, b.label, a.sectors,
                train?.pickSectors?.firstOrNull() ?: b.sectors, boarding = train, fromQuay = a, toQuay = b))
        } else null,
        // Validate the entrance with the same constraints as the 3D viewer.
        stationWalkPrefs = remember(prefs) {
            StationRouter.Prefs(stepFree = prefs.needsStepFree, fewerStairs = prefs.fewerStairs,
                noEscalators = prefs.noEscalators, wheelchair = prefs.wheelchair, walkKmh = prefs.walkKmh)
        },
        onStationRoute = if (addons["station-3d"] == true) { id, a, b ->
            model.push(Panel.Station(id, fromPoint = a, toPoint = b))
        } else null,
        onStationWalk = if (addons["station-3d"] == true) { a, b ->
            model.push(Panel.Station(a.stationId, a.label, b.label, a.sectors, b.sectors,
                fromQuay = a, toQuay = b))
        } else null,
    )
    JourneyDetails(journey, { model.back() }, modifier, actions, saved = saved, reminded = reminded,
        lessOutside = prefs.lessOutside, from = from?.displayName() ?: follow?.from.orEmpty(),
        to = to?.displayName() ?: follow?.to.orEmpty(), onClose = model::closeResults,
        following = following, stepFree = prefs.needsStepFree, collapsed = model.sheetFraction <= .18f,
        onExpand = model::expand, transferMarginS = model.travelOptions?.transferMarginS ?: 0,
        onOwnTiming = if (model.senderTiming) {{ model.route() }} else null,
        fare = {
            val enabled = addons["fares"] == true
            app.omniroute.santiago.fares.JourneyFare(journey, from, to, enabled && prefs.fareTracking,
                onSuggestions = if (enabled) {{ model.push(Panel.Addon("fares")) }} else null)
        })
    if (more) AlertDialog(onDismissRequest = { more = false }, title = { Text(tr("Journey")) },
        text = {
            Column {
                if (addons["fares"] == true) Entry(tr("Fare optimizer"), Icons.Rounded.ConfirmationNumber,
                    onClick = { more = false; model.push(Panel.Addon("fares")) })
                Entry(tr("Travel options"), Icons.Rounded.Tune, onClick = { more = false; model.push(Panel.Options) })
                Entry(tr("Date and time"), Icons.Rounded.Schedule, onClick = { more = false; model.push(Panel.Time) })
                Entry(tr("Classic map"), Icons.Rounded.Layers, onClick = { more = false; model.classic() })
            }
        }, confirmButton = { TextButton({ more = false }) { Text(tr("Close")) } })
}

@Composable
internal fun Board(model: Planner, panel: Panel.Board, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val station = panel.station
    val initial = remember(panel) { panel.filter }
    val available = model.settings.addons["station-3d"] == true
    val key by produceState<String?>(null, station, available) {
        value = if (available) stationKey(context, station.id) ?: stationKey(context, station.name) else null
        context.widgetStop(station)
    }
    BoardSheet(client = model.client, station = station, onClose = { model.back() },
        onTrip = { model.trip = null; model.push(Panel.TripInfo(it)) }, onDirections = { model.choose(it) },
        onTripAt = { request, quay -> model.trip = null; model.push(Panel.TripInfo(request, quay)) },
        onFollowVehicle = { tripId, date, seq, line, headsign ->
            model.gesture()
            model.explorer.followDeparture(tripId, date, seq, line, headsign, station)
        },
        onStation = model::station, onWidget = {
            if (!context.pinBoard(station)) model.tell("Add the departures widget from your home screen.")
        }, modifier = modifier, initialPlatform = initial,
        onPlatformChange = { panel.filter = it },
        onModel = key?.let { id -> { model.push(Panel.Station(id, panel.platform)) } },
        onModelAt = key?.let { id -> { from -> model.push(Panel.Station(id, from)) } },
        onFrom = { model.choose(station, true) }, onFavorite = { model.toggleFavorite(station) },
        saved = model.library.places.any { samePlace(it.place, station) })
}

@Composable
internal fun TripInfo(model: Planner, panel: Panel.TripInfo, modifier: Modifier = Modifier) {
    TripSheet(client = model.client, request = panel.request, onClose = { model.back() },
        initialPlatform = panel.quayId,
        onFollowVehicle = { trip ->
            model.gesture()
            model.explorer.followTrip(trip, trip.callsList.firstOrNull { it.quay.id == panel.quayId }?.seq)
        },
        onStation3D = if (model.settings.addons["station-3d"] == true) { quay, train ->
            model.push(Panel.Station(quay.stationId, to = quay.label.takeIf(String::isNotBlank),
                toSector = train?.pickSectors?.firstOrNull(), boarding = train))
        } else null,
        onStation = { model.show(it.asPlace(), it.label.takeIf(String::isNotBlank)) },
        onRide = { ref ->
            val label = model.trip?.let { lineLabel(it.line) + " · " + it.headsign }.orEmpty()
            model.fromRide(ref, label)
        }, onLoaded = { trip ->
            val move = model.trip?.tripId != trip.tripId
            model.trip = trip
            if (move) model.move(fit = true)
        }, modifier = modifier)
}

@Composable
internal fun Guidance(model: Planner, follow: FollowState?, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    if (follow == null) {
        LaunchedEffect(Unit) { if (Follow.state.value == null && model.panel == Panel.FollowRide) model.back() }
        return
    }
    FollowSheet(follow, onStop = {
        Follow.stop(context)
        model.gesture()
        model.back()
    }, onRecenter = {
        model.lockPosition = true
        model.faceForward = true
        model.move(follow.position, 17.0, follow.bearing?.toDouble())
    }, onReroute = { model.resumeDirections(follow) }, onDetails = {
        if (model.active?.sameAs(follow.journey) != true) {
            val j = follow.journey
            val a = j.legsList.firstOrNull()
            val b = j.legsList.lastOrNull()
            model.plannedFrom = if (a?.hasWalk() == true) coordinatePlace(a.walk.from.pos, follow.from)
                else a?.ride?.from?.quay?.asPlace()
            model.plannedTo = if (b?.hasWalk() == true) coordinatePlace(b.walk.to.pos, follow.to)
                else b?.ride?.to?.quay?.asPlace()
        }
        model.details(follow.journey)
    }, onAr = {
        if (model.settings.addons["ar"] == true) model.push(Panel.Addon("ar"))
        else model.push(Panel.Addons)
    }, modifier = modifier,
        onAcceptOffer = {
            if (Follow.acceptRideOffer(context)) {
                model.lockPosition = true
                model.faceForward = true
            } else model.tell("That connection is no longer available.")
        }, onDismissOffer = Follow::dismissRideOffer,
        accessNotice = { GuidanceAccess(model.settings.prefs.tripNotice, model.settings.prefs.alightBuzz) },
    )
}
