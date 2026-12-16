package app.omniroute.santiago

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.camera.CameraScreen
import app.omniroute.santiago.community.CommunitySheet
import app.omniroute.santiago.compat.ClassicHandoff
import app.omniroute.santiago.compat.ClassicTarget
import app.omniroute.santiago.storage.addonNames
import app.omniroute.santiago.community.communityLayers
import app.omniroute.santiago.community.communityPins
import app.omniroute.santiago.fares.FaresScreen
import app.omniroute.santiago.hiking.HikingSheet
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.live.RefreshVisiblePlan
import app.omniroute.santiago.map.*
import app.omniroute.santiago.search.SearchScreen
import app.omniroute.santiago.sports.SportsMapTap
import app.omniroute.santiago.sports.SportsSheet
import app.omniroute.santiago.stations.StationScreen
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.storage.paces
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.*
import app.omniroute.santiago.intro.Introduction
import app.omniroute.santiago.transfers.stationPoint
import app.omniroute.santiago.terrain.TerrainScreen
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.log2

@Composable
internal fun Santiago(model: Planner, dark: Boolean) {
    val panel = if (model.pinTarget == null) model.panel else null
    val settings = model.settings
    val prefs = settings.prefs
    val follow by Follow.state.collectAsStateWithLifecycle()
    // The window manager honors this flag only while the activity is visible.
    // A second Activity (for example the classic map) keeps its own policy.
    val view = androidx.compose.ui.platform.LocalView.current
    if (follow != null) DisposableEffect(view) {
        val previous = view.keepScreenOn
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = previous }
    }
    app.omniroute.santiago.accessibility.LiveAnnouncements(when (panel) {
        Panel.Details -> model.active
        Panel.FollowRide -> follow?.journey
        else -> null
    })
    RefreshVisiblePlan(model, follow)
    val application = LocalContext.current.applicationContext
    // Also covers a language restored from Classic after an upgrade.
    LaunchedEffect(model.ready, settings.language) {
        if (model.ready) withContext(Dispatchers.IO) {
            app.omniroute.santiago.widget.WidgetLocalization.onLanguageChanged(application)
        }
    }
    val shortcuts = remember(model.library.recents, model.library.places, prefs.searchHistory) {
        if (prefs.searchHistory) recentTargets(model.library.recents, model.library.places) else emptyList()
    }
    LaunchedEffect(model.ready, shortcuts) {
        if (model.ready) {
            if (shortcuts.isNotEmpty()) delay(650)
            withContext(Dispatchers.IO) { application.recentShortcuts(shortcuts) }
        }
    }
    val options = remember(prefs) { prefs.options() }
    LaunchedEffect(model.ready, prefs.tripNotice, prefs.alightBuzz, prefs.autoSpeed, options) {
        if (model.ready) Follow.preferences(prefs.tripNotice, prefs.alightBuzz, prefs.autoSpeed, application, options)
    }
    DisposableEffect(settings) {
        Follow.onSpeed = { measured ->
            val current = settings.prefs
            if (current.autoSpeed && measured.isFinite())
                settings.update(current.copy(walkKmh = Follow.presetFor(measured, current.walkKmh, paces)))
        }
        onDispose { Follow.onSpeed = {} }
    }
    BackHandler(enabled = model.explorer.active || model.panel != null || model.pinTarget != null || model.waitingFor != null) {
        if (!model.explorer.active && model.panel is Panel.Search && model.category != null && model.pinTarget == null) {
            model.category = null
            model.query = ""
            model.pins = emptyList()
        } else model.back()
    }
    model.offeredAddon?.let { next ->
        AlertDialog(
            onDismissRequest = { model.offeredAddon = null },
            title = { Text(tr("Enable {1}?").replace("{1}", tr(addonNames.getValue(next.id)))) },
            text = { Text(tr("This link opens with an add-on. You can turn it off later in Settings.")) },
            confirmButton = { TextButton(model::acceptAddonLink) { Text(tr("Enable and open")) } },
            dismissButton = { TextButton({ model.offeredAddon = null }) { Text(tr("Cancel")) } },
        )
    }
    val mapState = rememberSantiagoMapState()
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        val full = Modifier.fillMaxSize().safeDrawingPadding()
        when {
            !model.ready -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            panel is Panel.Station -> StationNavigation(model, panel)
            panel is Panel.Addon && panel.id == "ar" -> CameraScreen(model.client, follow?.journey ?: model.active,
                follow?.legIndex ?: model.highlightedLeg ?: 0, model.fix?.point, model.heading,
                onStop = { model.back(); model.show(it) },
                onTrip = { model.back(); model.trip = null; model.push(Panel.TripInfo(it)) },
                onBack = { model.back() }, onWeb = { model.classic() }, modifier = Modifier.fillMaxSize(),
                accuracyMeters = model.fix?.accuracy, positionAgeMillis = model.fix?.ageMillis,
                onLiveSignConfirmed = model::confirmLiveSign)
            panel is Panel.Addon && panel.id == "fares" -> FaresScreen(model.active, model.plannedFrom,
                model.plannedTo, prefs.fareTracking, { settings.update(prefs.copy(fareTracking = it)) },
                { model.back() }, { model.classic() }, Modifier.fillMaxSize())
            panel == Panel.Intro -> Introduction(model, full)
            panel == Panel.Addons -> AddonsScreen(model, full)
            panel == Panel.Settings -> SettingsScreen(model, full)
            panel == Panel.Saved -> SavedScreen(model, full)
            panel == Panel.Options -> OptionsScreen(model, full)
            panel == Panel.Language -> LanguageScreen(model, full)
            panel is Panel.Search && model.category == null -> SearchScreen(model, panel, full)
            else -> MapWorkspace(model, panel, follow, dark, mapState)
        }
    }
}

@Composable
private fun StationNavigation(model: Planner, panel: Panel.Station) {
    val prefs = model.settings.prefs
    val fix = model.fix?.takeIf { it.ageMillis < 60_000 }
    var scanning by remember(panel) { mutableStateOf(false) }
    var sign by remember(panel) { mutableStateOf<String?>(null) }
    var recent by remember(panel) { mutableStateOf(model.recentSigns.take()) }
    LaunchedEffect(panel) {
        while (recent.isNotEmpty()) {
            val cutoff = recent.first().readMs + app.omniroute.santiago.indoor.RecentStationSigns.TTL_MS
            delay((cutoff - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0))
            recent = recent.drop(1)
        }
    }
    val board = remember(panel, sign) { app.omniroute.santiago.board.cachedSignDepartures(panel.id) }
    StationScreen(panel.id, panel.from, panel.to, prefs.needsStepFree,
        onBack = { model.back() }, onOpenWeb = { model.openClassicStation(panel.id) }, modifier = Modifier.fillMaxSize(),
        from = panel.fromPoint ?: panel.fromQuay?.stationPoint(),
        to = panel.toPoint ?: panel.toQuay?.stationPoint(),
        fromSector = panel.fromSector, toSector = panel.toSector, fewerStairs = prefs.fewerStairs,
        noEscalators = prefs.noEscalators, wheelchair = prefs.wheelchair, walkKmh = prefs.walkKmh,
        day = model.active?.let { formatSwissDate(it.dep, "yyyy-MM-dd", "en") }, firstPerson = prefs.firstPerson,
        here = fix?.let { StationPoint.Coordinate(it.point.lat, it.point.lon) },
        hereAccuracy = fix?.accuracy?.toDouble(), onScanSign = { scanning = true },
        signText = sign, onSignConsumed = { sign = null }, boarding = panel.boarding,
        recentSigns = recent, departures = board, hereAgeMs = fix?.ageMillis)

    // Keep the indoor filter, selected platforms and the current walking step
    // alive while reviewing a sign. Neither the image nor OCR text is saved.
    if (scanning) Dialog(
        onDismissRequest = { scanning = false },
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        CameraScreen(model.client, null, 0, fix?.point, model.heading,
            onStop = {}, onTrip = {}, onBack = { scanning = false }, onWeb = { scanning = false; model.classic() },
            modifier = Modifier.fillMaxSize(), accuracyMeters = fix?.accuracy, positionAgeMillis = fix?.ageMillis,
            onSignText = { sign = it; scanning = false })
    }
}

@Composable
private fun MapWorkspace(model: Planner, panel: Panel?, follow: FollowState?, dark: Boolean, mapState: SantiagoMapState) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val prefs = model.settings.prefs
    val addons = model.settings.addons
    val addon = (panel as? Panel.Addon)?.id
    val hiking = addon == "hiking"
    val sports = addon == "ski" || addon == "mtb"
    val community = addon == "events" || addon == "places"
    val enteringPin = model.pinTarget != null
    val guidance = follow?.takeIf { panel == Panel.FollowRide }
    val fix = model.fix
    val mapBounds = model.bounds
    val exploring = model.explorer.active
    var terrainBounds by remember(model.terrainOpen) { mutableStateOf<BBox?>(null) }
    val trafficBounds = if (model.terrainOpen) terrainBounds else model.explorer.queryBounds(mapBounds)
    val overlays = model.settings.overlays && model.destination == null && model.zoom >= 12.5 &&
        !enteringPin && panel != Panel.FollowRide && panel !is Panel.Search
    val live = if (model.terrainOpen) prefs.liveVehicles && terrainBounds != null
        else exploring || (prefs.liveVehicles && model.zoom >= 10.2 && !sports && !hiking)
    val home = panel == null && !enteringPin
    val showBar = home || panel == Panel.Results || exploring
    var barHeight by remember { mutableStateOf(104.dp) }
    var dockHeight by remember { mutableStateOf(82.dp) }
    var sportsHeight by remember { mutableStateOf(0.dp) }
    var mapTap by remember(addon) { mutableStateOf<SportsMapTap?>(null) }
    var skiFrom by remember(addon) { mutableStateOf<Place?>(null) }
    var skiTo by remember(addon) { mutableStateOf<Place?>(null) }
    val overlayPins = remember(model.pins, model.community, community, sports, hiking, overlays) {
        when {
            hiking || sports -> emptyList()
            community || !overlays -> model.pins
            else -> (model.pins + model.community).distinctBy { it.id.ifBlank { it.name } }
        }
    }

    val requestedArea by rememberUpdatedState(trafficBounds)
    // Terrain and the line explorer already keep their own stable search areas.
    val fixedArea = exploring || model.terrainOpen
    LaunchedEffect(live, fixedArea, lifecycle) {
        if (!live) {
            model.live = null
            model.liveError = false
            return@LaunchedEffect
        }
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val viewport = VehicleViewport()
            snapshotFlow { requestedArea }
                .map { if (fixedArea) it else viewport.cover(it) }
                .distinctUntilChanged()
                .collectLatest { box ->
                    if (box == null) {
                        model.live = null
                        model.liveError = false
                    } else {
                        delay(300)
                        model.vehicles(box)
                    }
                }
        }
    }
    val eventWords = if (overlays && addons["events"] == true) currentTranslationSnapshot().words else emptyMap()
    LaunchedEffect(mapBounds, community, addons, sports, hiking, overlays, eventWords) {
        if (community || sports || hiking) return@LaunchedEffect
        if (!overlays || addons["events"] != true && addons["places"] != true) {
            model.community = emptyList()
            return@LaunchedEffect
        }
        delay(180)
        val layers = communityLayers(context)
        model.community = communityPins(context, model.center, mapBounds,
            addons["events"] == true && layers.events, addons["places"] == true && layers.places, eventWords)
    }
    LaunchedEffect(guidance?.position, guidance?.bearing, model.lockPosition, model.faceForward) {
        if (guidance != null && model.lockPosition && guidance.position != null) {
            model.move(guidance.position, if (guidance.onBoard) 15.5 else 17.5,
                if (model.faceForward) guidance.bearing?.toDouble() else 0.0)
        }
    }

    fun tapped(point: Coord) {
        when {
            exploring -> model.explorer.close()
            enteringPin -> model.dropped(point, model.pinTarget)
            sports -> mapTap = SportsMapTap((mapTap?.id ?: 0L) + 1, point)
            panel is Panel.Info || panel is Panel.Board || panel == Panel.Menu || panel == Panel.Time -> model.back()
            panel == Panel.Results || panel == Panel.Details ->
                if (model.sheetFraction > .18f) model.collapse() else model.expand()
            panel == null -> model.dropped(point)
        }
    }
    fun select(place: Place) {
        if (sports) tapped(place.pos) else model.placeTapped(place)
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val density = LocalDensity.current
        val system = WindowInsets.safeDrawing.asPaddingValues()
        val status = system.calculateTopPadding()
        val navigation = system.calculateBottomPadding()
        val usable = (maxHeight - status - navigation).coerceAtLeast(100.dp)
        val compact = maxWidth > 650.dp && maxWidth > maxHeight
        // In landscape keep the list beside the map. Reducing the map's viewport also
        // makes route fitting, taps and viewport searches use only the visible region.
        val side = compact && !enteringPin && !exploring && panel != null && !sports && model.sheetFraction > .18f
        val pane = if (side) minOf(maxWidth * .46f, 425.dp) else 0.dp
        val inset = if (side) pane + system.calculateStartPadding(androidx.compose.ui.platform.LocalLayoutDirection.current)
            else 0.dp
        val top = when {
            enteringPin -> 68.dp
            showBar -> barHeight + 18.dp
            else -> 0.dp
        }
        val sheet = when {
            exploring || side -> 0.dp
            home -> dockHeight
            sports -> sportsHeight
            enteringPin -> 0.dp
            panel == Panel.Results || panel == Panel.Details ->
                if (model.sheetFraction <= .18f) 116.dp else (usable * model.sheetFraction).coerceAtLeast(124.dp)
            else -> (usable * model.sheetFraction).coerceAtLeast(115.dp)
        }.coerceAtMost(usable)
        val bottom = sheet + navigation
        val room = ((usable - sheet - top).value / 62f).toInt()
        // Android Studio previews have no OpenGL context or native MapLibre library.
        if (!LocalInspectionMode.current) key(model.retryMap) {
            SantiagoMap(
                state = mapState, explorer = model.explorer, selectedPlace = (panel as? Panel.Addon)?.selected ?: (panel as? Panel.Info)?.place,
                platformStationId = (panel as? Panel.Board)?.station?.id, selectedPlatform = (panel as? Panel.Board)?.filter,
                modifier = Modifier.padding(start = inset).fillMaxSize(), dark = dark, satellite = model.satellite,
                origin = when { sports -> skiFrom; hiking -> model.hikePins?.start; else -> model.origin },
                destination = when { sports -> skiTo; hiking -> model.hikePins?.end; else -> model.destination },
                hikePins = model.hikePins.takeUnless { sports },
                journey = if (sports || hiking) null else guidance?.journey ?: model.active,
                trip = model.trip.takeIf { panel is Panel.TripInfo },
                userLocation = guidance?.position ?: fix?.point, heading = guidance?.bearing ?: model.heading,
                accuracy = guidance?.accuracyM ?: fix?.accuracy,
                vehicles = if (live && !model.terrainOpen) model.live?.vehiclesList.orEmpty() else emptyList(),
                places = overlayPins, camera = model.camera, topInset = status + top, bottomInset = bottom,
                onTap = ::tapped, onPlace = ::select, onVehicle = { if (!enteringPin) model.inspectVehicle(it) },
                onViewport = { box, zoom -> model.bounds = box; model.zoom = zoom },
                onGesture = model::mapGesture, onFailure = { model.mapError = it },
                onLongPress = { if (sports) tapped(it) else model.dropped(it, model.pinTarget) },
                onMapReady = { model.mapReady = true; model.mapError = null },
                onCameraChanged = { point, zoom, bearing, pitch ->
                    model.center = point; model.zoom = zoom; model.bearing = bearing; model.tilt = pitch
                },
                trails = model.trails,
                onPlatform = { stop, platform ->
                    if (enteringPin || sports) select(stop) else model.show(stop, platform)
                },
                onPinMove = if (sports || hiking) null else { start, at -> model.dropped(at, start) },
                vehicleTime = model.live?.t, rotateGestures = prefs.twoFingerTurn,
                activeLeg = model.highlightedLeg, buildings = prefs.buildings3d, hiking = hiking,
                stations3d = prefs.stations3dMap && addons["station-3d"] == true,
            )
        }
        Box(Modifier.fillMaxSize().safeDrawingPadding()) {
            val floatingWidth = if (compact) 375.dp else 520.dp
            val bar = Modifier.align(if (compact) Alignment.TopStart else Alignment.TopCenter).padding(start = pane)
                .padding(horizontal = 12.dp, vertical = 10.dp).widthIn(max = floatingWidth).fillMaxWidth()
                .onSizeChanged { barHeight = with(density) { it.height.toDp() } }
            if (exploring) VehicleExplorerCard(model.explorer, model.client, model.live, model.center, mapBounds,
                fix?.takeIf { it.current }?.point, model::ride, { model.show(it) }, bar)
            else if (showBar) PlannerBar(model, bar)
            if (home && !exploring) QuickActions(model, follow, Modifier.align(Alignment.BottomCenter)
                .onSizeChanged { dockHeight = with(density) { it.height.toDp() } }
                .padding(horizontal = 12.dp, vertical = 10.dp).widthIn(max = floatingWidth).fillMaxWidth())
            if (enteringPin) Surface(modifier = Modifier.padding(12.dp).align(Alignment.TopCenter),
                shape = RoundedCornerShape(25.dp), shadowElevation = 5.dp) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    ActionIcon(Icons.Rounded.Close, "Cancel") { model.back() }
                    Text(tr(if (model.pinTarget == true) "Choose a starting point" else "Choose a destination"),
                        modifier = Modifier.padding(end = 16.dp))
                }
            }
            if (room > 0 && (!sports || room >= 2)) MapButtons(model, Modifier.align(Alignment.BottomEnd)
                .padding(end = 14.dp, bottom = sheet + 14.dp), room.coerceAtMost(4))
            val warning = when {
                model.waitingFor != null -> "Waiting for your location"
                model.mapError == NO_MAP_RUNTIME -> NO_MAP_RUNTIME
                model.mapError != null -> "Could not load the map. Check your connection."
                (panel == Panel.Results || panel == Panel.Details) && model.liveStaleAt != null ->
                    tr("Last live update {1}").replace("{1}", formatted((EngineClock.fromPhone(model.liveStaleAt!!) / 1000L).toInt(), "HH:mm"))
                live && model.liveError -> "Live vehicles are unavailable"
                else -> null
            }
            if (warning != null && room > 0) Surface(Modifier.align(Alignment.TopCenter)
                .padding(top = top + 5.dp, start = pane + 16.dp, end = 16.dp),
                shape = RoundedCornerShape(16.dp), shadowElevation = 5.dp) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr(warning), Modifier.weight(1f, fill = false).padding(12.dp)
                        .semantics { liveRegion = LiveRegionMode.Polite }, maxLines = 2,
                        overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                    if (model.mapError == NO_MAP_RUNTIME)
                        TextButton(onClick = { model.classic() }) { Text(tr("Classic map")) }
                    else if (model.mapError != null) TextButton(onClick = {
                        model.mapError = null
                        model.retryMap++
                        model.move(model.center, model.zoom, model.bearing, model.tilt, animate = false)
                    }) { Text(tr("Retry")) }
                    else if (model.waitingFor != null) ActionIcon(Icons.Rounded.Close, "Cancel") { model.back() }
                }
            }
            if (sports) {
                val selectedSport = panel
                val next = selectedSport.transport
                key(selectedSport.sportsMemory) {
                    SportsSheet(addon == "mtb", model.center, mapBounds, { model.trails = it }, model::sportDirections,
                        { model.back() }, { model.classic() }, Modifier.fillMaxSize(), fix?.point, mapTap,
                        onFit = { model.fitArea(it) }, onEnds = { a, b -> skiFrom = a; skiTo = b },
                        onHeight = { sportsHeight = it }, trip = selectedSport.sportsTrip,
                        onTransport = if (next == null) null else { { model.transportConnection(selectedSport) } },
                        transportTime = next?.let { formatted(it.dep, "HH:mm") }.orEmpty(),
                        memory = selectedSport.sportsMemory)
                }
            } else if (panel != null && !exploring) {
                BottomPanel(model, panel, follow, usable,
                    if (side) Modifier.align(Alignment.CenterStart).width(pane).fillMaxHeight()
                    else Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(sheet))
            }
        }
        // Retain the map and the open sport or hiking sheet so their selected trail survives.
        // A separate window also keeps the two OpenGL surfaces from occluding one another.
        if (model.terrainOpen && !LocalInspectionMode.current) {
            Dialog(onDismissRequest = { model.terrainOpen = false },
                properties = DialogProperties(usePlatformDefaultWidth = false,
                    decorFitsSystemWindows = false, dismissOnClickOutside = false)) {
                TerrainScreen(model.center, model.zoom, model.bearing, model.satellite,
                    model.trails, if (sports || hiking) null else guidance?.journey ?: model.active,
                    guidance?.position ?: fix?.takeIf { it.current }?.point,
                    onBack = { model.terrainOpen = false }, modifier = Modifier.fillMaxSize(),
                    initialPitch = model.tilt.takeIf { it > 10.0 } ?: 55.0,
                    buildings = prefs.buildings3d, onBoard = guidance?.onBoard == true,
                    traffic = if (live) model.live else null,
                    onTrafficBounds = if (prefs.liveVehicles) { area -> terrainBounds = area } else null,
                    onSatelliteChange = model::selectMap,
                    onCameraChange = { point, zoom, heading ->
                        model.move(point, zoom, heading, model.tilt, animate = false)
                    })
            }
        }
    }
}

private fun Planner.fitArea(box: BBox) {
    val sw = box.southWest
    val ne = box.northEast
    val span = maxOf(abs(ne.lat - sw.lat) * 1.55, abs(ne.lon - sw.lon), .0002)
    move(coord((ne.lat + sw.lat) / 2, (ne.lon + sw.lon) / 2), log2(185.0 / span).coerceIn(6.0, 17.0),
        direction = 0.0, pitch = 0.0)
}

@Composable
private fun BottomPanel(model: Planner, panel: Panel, follow: FollowState?, height: Dp, modifier: Modifier) {
    val pixels = with(LocalDensity.current) { height.toPx() }.coerceAtLeast(1f)
    val fraction = model.sheetFraction
    val isSmall = fraction < .35f
    val handleLabel = tr(if (isSmall) "Expand" else "Collapse")
    val drag = rememberDraggableState { delta ->
        model.sheetFraction = (model.sheetFraction - delta / pixels).coerceIn(.12f, .97f)
    }
    Surface(modifier, shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp), shadowElevation = 11.dp) {
        Column {
            Box(Modifier.fillMaxWidth().height(25.dp).draggable(drag, Orientation.Vertical, onDragStopped = { speed ->
                model.sheetFraction = when {
                    speed < -600f -> if (model.sheetFraction < .35f) .56f else .94f
                    speed > 600f -> if (model.sheetFraction > .72f) .53f else .12f
                    model.sheetFraction <= .19f -> .12f
                    else -> model.sheetFraction
                }
            }).semantics { contentDescription = handleLabel }.clickable(role = Role.Button) {
                if (isSmall) model.expand() else model.collapse()
            }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(39.dp, 5.dp).background(MaterialTheme.colorScheme.outline.copy(alpha = .48f), CircleShape))
            }
            val content = Modifier.weight(1f).fillMaxWidth()
            key(panel) {
                when (panel) {
                    Panel.Menu -> Menu(model, content)
                    Panel.Nearby -> NearbySheet(model, content)
                    Panel.Onboard -> OnboardSheet(model, content)
                    Panel.Time -> TimeScreen(model, content)
                    Panel.Results -> ResultsScreen(model, content)
                    Panel.Details -> DetailScreen(model, follow, content)
                    Panel.FollowRide -> Guidance(model, follow, content)
                    is Panel.Info -> PlaceSheet(model, panel.place, content)
                    is Panel.Board -> Board(model, panel, content)
                    is Panel.TripInfo -> TripInfo(model, panel, content)
                    is Panel.Search -> SearchScreen(model, panel, content)
                    is Panel.Addon -> when (panel.id) {
                        "station-3d" -> ModelList(model, content)
                        "hiking" -> HikingSheet(model.center, model.bounds,
                            onRoutes = {
                                val first = model.trails.isEmpty()
                                model.trails = it
                                if (first && it.isNotEmpty()) model.move(fit = true)
                            }, onDirections = { model.choose(it) }, onClose = { model.back() },
                            onWeb = { id ->
                                val target = id?.let { ClassicTarget.Hike(it) } ?: ClassicTarget.Hikes
                                model.classic(ClassicHandoff.fragment(target))
                            }, modifier = content, language = model.settings.language, initialHikeId = panel.hikeId,
                            onEndpoints = { start, end ->
                                model.hikePins = if (start != null && end != null) HikePins(start, end) else null
                            },
                            onScrubMarker = { at -> model.hikePins = model.hikePins?.copy(cursor = at) })
                        "events", "places" -> CommunitySheet(panel.id == "events", model.center, model.bounds,
                            onPlaces = { model.pins = it }, onDirections = { model.choose(it) },
                            onClose = { model.back() }, onWeb = { event, place ->
                                val target = event?.let { ClassicTarget.Event(it) }
                                    ?: place?.let { ClassicTarget.Destination(it.pos.lat, it.pos.lon, it.name) }
                                model.classic(ClassicHandoff.fragment(target))
                            }, modifier = content,
                            selected = panel.selected, newcomer = model.settings.prefs.newcomer,
                            onNewcomer = { model.settings.update(model.settings.prefs.copy(newcomer = it)) })
                        else -> Unit
                    }
                    else -> Unit
                }
            }
        }
    }
}
