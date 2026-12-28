package app.omniroute.santiago.sports

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapTrail
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.isReducedMotion
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A tap on the map, to be handed to the sheet: a new `id` for every tap, so tapping the same spot twice acts twice. */
data class SportsMapTap(val id: Long, val at: Coord)

/** Layout-only sheet height state so vertical drag and settle animations never recompose sheet content. */
@Stable
private class SheetHeightState(initialPx: Float) {
    var heightPx by mutableFloatStateOf(initialPx)
        private set

    private var animJob: Job? = null

    fun snapTo(targetPx: Float) {
        animJob?.cancel()
        heightPx = targetPx
    }

    fun drag(dy: Float, minPx: Float, maxPx: Float) {
        animJob?.cancel()
        heightPx = (heightPx - dy).coerceIn(minPx, maxPx)
    }

    fun settleTo(targetPx: Float, scope: CoroutineScope, reduced: Boolean) {
        animJob?.cancel()
        if (reduced || abs(heightPx - targetPx) < 0.5f) {
            heightPx = targetPx
            return
        }
        val start = heightPx
        animJob = scope.launch {
            animate(
                initialValue = start,
                targetValue = targetPx,
                animationSpec = SantiagoMotion.springTween(280, reducedMotion = false),
            ) { v, _ ->
                heightPx = v
            }
        }
    }
}

/**
 * Ski areas or mountain biking (docs/ski.md, docs/mtb.md) as a resizable bottom sheet over the app's map: browse the
 * areas, their runs or trails, lifts and places, search and filter them, and plan the quickest way between two points
 * with its times, difficulty and (by bike) metres up and down. The area, the picked item and the routes are drawn on
 * the map by `onRoutes`.
 *
 * The sheet is as tall as three detents of the space it is given (peek, half, nearly all), dragged by its grip, and
 * only the list inside it scrolls. Give it a modifier that fills the map's box; it draws only at the bottom and passes
 * touches above it on.
 *
 * @param bike mountain biking instead of skiing.
 * @param center the map's centre and `bounds` the box on screen: areas are listed in view first, then nearest.
 * @param onRoutes the lines to draw (replaces the last): empty when nothing is to be drawn, and called with none when
 *   the sheet leaves.
 * @param onDirections journeys to a place of the area (a restaurant, a lift's station, the end of a route).
 * @param onWeb the person asked for the web app's version of this add-on.
 * @param userLocation where you are; a route starts there when you are in the area.
 * @param mapTap taps on the map while the sheet is up: pick a point for a route, pick what is there, or open the area
 *   there.
 * @param onFit the map should show this box (an area, a route, the picked run); the sheet's own height is in the map's
 *   bottom inset.
 * @param onEnds the start and the end of the route as places, for the map's pins; null for none.
 * @param onHeight the height the sheet settles at (peek, half or most of the box), for the map's bottom inset.
 * @param trip a journey's way on skis or by bike to show (SportsTripPlanner): a new `id` opens it.
 * @param deviceFix the device's latest fix (time, accuracy, speed), for measuring your speed when you have switched
 *   that on. Better: feed every fix app-wide to `SportsSpeed.of(context, sport).take(fix)`, so it measures with the
 *   sheet closed too.
 * @param memory what this panel keeps while it is away (a journey checked by transit, then Back): pass the same object
 *   each time the same panel comes back, and the area, filters, pick, route and chosen alternative are shown again; a
 *   `trip` already acted on is not opened again.
 */
@Composable
fun SportsSheet(
    bike: Boolean,
    center: Coord,
    bounds: BBox?,
    onRoutes: (List<MapTrail>) -> Unit,
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    onWeb: () -> Unit,
    modifier: Modifier = Modifier,
    userLocation: Coord? = null,
    mapTap: SportsMapTap? = null,
    onFit: (BBox) -> Unit = {},
    onEnds: (Place?, Place?) -> Unit = { _, _ -> },
    onHeight: (Dp) -> Unit = {},
    deviceFix: SportsFix? = null,
    trip: SportsTripRequest? = null,
    onTransport: (() -> Unit)? = null,
    transportTime: String = "",
    memory: SportsSheetMemory? = null,
    skiDay: SkiDayHost? = null,
) {
    val context = LocalContext.current
    val sport = if (bike) Sport.BIKE else Sport.SKI
    val scope = rememberCoroutineScope()
    val controller =
        remember(sport) {
            SportsController(
                    sport,
                    SportsRepository.of(context),
                    SportsStore.of(context),
                    scope,
                    if (bike) null else LiftRadar(LiftRadarFetcher()),
                    SportsSpeed.of(context, sport),
                )
                .also { c -> memory?.take(sport)?.let(c::restore) }
        }
    val mem by rememberUpdatedState(memory)
    LaunchedEffect(deviceFix) { deviceFix?.let { controller.speed?.take(it) } }
    LaunchedEffect(trip?.id) {
        val t = trip ?: return@LaunchedEffect
        // (already acted on before the sheet left and came back: what was chosen since stays)
        if (mem?.tripId == t.id) return@LaunchedEffect
        // (the list of areas first: read from the app's files)
        while (controller.indexState == Load.LOADING) kotlinx.coroutines.delay(20)
        if (controller.openTrip(t)) mem?.tripId = t.id
    }
    DisposableEffect(controller) {
        onDispose {
            mem?.saved = controller.snapshot()
            controller.closeArea()
        }
    }
    val links = LocalUriHandler.current
    val palette = rememberSportsPalette()
    val dark = palette.isDark
    val reduced = isReducedMotion
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val routes by rememberUpdatedState(onRoutes)
    val fitTo by rememberUpdatedState(onFit)
    val ends by rememberUpdatedState(onEnds)
    val directions by rememberUpdatedState(onDirections)
    val closeRef by rememberUpdatedState(onClose)
    val webRef by rememberUpdatedState(onWeb)
    val transportRef by rememberUpdatedState(onTransport)
    val heightRef by rememberUpdatedState(onHeight)

    val stableDirections = remember(sport) { { e: Endpoint -> directions(placeOf(sport, e, "to")) } }
    val stableOpenLink =
        remember(links) {
            { url: String ->
                runCatching { links.openUri(url) }
                Unit
            }
        }
    val stableClose = remember { { closeRef() } }
    val stableWeb = remember { { webRef() } }
    val hasTransport = onTransport != null
    val stableTransport: (() -> Unit)? =
        remember(hasTransport) {
            if (hasTransport) ({ transportRef?.invoke() }) else null
        }

    // you
    val you = userLocation?.let { LngLat(it.lon, it.lat) }
    LaunchedEffect(you) { controller.updateUser(you) }

    // taps on the map: each once
    var lastTap by remember { mutableLongStateOf(mapTap?.id ?: Long.MIN_VALUE) }
    LaunchedEffect(mapTap?.id) {
        val tap = mapTap
        if (tap != null && tap.id != lastTap) {
            lastTap = tap.id
            controller.mapTap(LngLat(tap.at.lon, tap.at.lat))
        }
    }

    // what is drawn: built off the main thread from the state as it is now, and only when it changes
    val area = controller.area
    val showRoutes = controller.planning
    val options = controller.options
    val chosen = controller.chosen
    val picked = controller.picked
    val status = controller.status
    val roads = controller.roads
    val lines by
        produceState(emptyList<MapTrail>(), area, showRoutes, options, chosen, picked, status, roads, dark) {
            value =
                withContext(Dispatchers.Default) {
                    mapLinesFor(area, showRoutes, options, chosen, picked, status, roads, dark)
                        .filter { it.points.size >= 2 }
                        .map { MapTrail(it.points.map { p -> coord(p.lat, p.lon) }, it.color, it.dashed) }
                }
        }
    LaunchedEffect(lines) { routes(lines) }
    DisposableEffect(Unit) {
        onDispose {
            routes(emptyList())
            ends(null, null)
        }
    }
    val fit = controller.fit
    LaunchedEffect(fit?.id) { fit?.let { fitTo(bbox(it.box)) } }
    val start = controller.start
    val end = controller.end
    LaunchedEffect(start, end, showRoutes) {
        if (showRoutes) ends(start?.let { placeOf(sport, it, "start") }, end?.let { placeOf(sport, it, "end") })
        else ends(null, null)
    }

    BackHandler(enabled = controller.open != null || controller.picking != null) { controller.back() }

    val view =
        when {
            controller.open == null -> SportsView.AREAS
            controller.planning -> SportsView.ROUTE
            else -> SportsView.AREA
        }

    // Rounded coordinates only change when panning meaningfully, keeping AreasScreen calm and other views skipped.
    val centerLon = (center.lon * 50).roundToInt() / 50.0
    val centerLat = (center.lat * 50).roundToInt() / 50.0
    val viewBox =
        remember(
            bounds?.southWest?.lon?.let { (it * 20).roundToInt() },
            bounds?.southWest?.lat?.let { (it * 20).roundToInt() },
            bounds?.northEast?.lon?.let { (it * 20).roundToInt() },
            bounds?.northEast?.lat?.let { (it * 20).roundToInt() },
        ) {
            bounds?.let {
                GeoBox(
                    (it.southWest.lon * 20).roundToInt() / 20.0,
                    (it.southWest.lat * 20).roundToInt() / 20.0,
                    (it.northEast.lon * 20).roundToInt() / 20.0,
                    (it.northEast.lat * 20).roundToInt() / 20.0,
                )
            }
        }

    BoxWithConstraints(modifier) {
        val screen = LocalConfiguration.current.screenHeightDp.dp
        val maxH = if (constraints.hasBoundedHeight) maxHeight else screen
        val density = LocalDensity.current
        val maxPx = with(density) { maxH.toPx() }
        val peekPx = with(density) { 128.dp.toPx() }.coerceAtMost(maxPx * .5f)
        val detents = remember(maxPx, peekPx) { floatArrayOf(peekPx, maxPx * .52f, maxPx * .92f) }
        var detent by rememberSaveable { mutableIntStateOf(memory?.detent?.coerceIn(0, 2) ?: 1) }
        val limit = maxPx * .95f
        val sheetHeight = remember { SheetHeightState(detents[detent.coerceIn(0, 2)]) }
        LaunchedEffect(maxPx, peekPx) {
            sheetHeight.snapTo(detents[detent.coerceIn(0, 2)])
        }

        // an area or a route asked for is worth more room than the list of areas needs at peek
        LaunchedEffect(controller.open != null, controller.planning, controller.skiDay != null) {
            if (detent == 0 && (controller.open != null || controller.planning)) {
                detent = 1
                sheetHeight.settleTo(detents[1], scope, reduced)
            }
        }
        LaunchedEffect(detent, maxPx) {
            mem?.detent = detent
            heightRef(with(density) { detents[detent.coerceIn(0, 2)].toDp() })
        }

        Surface(
            modifier =
                Modifier.align(Alignment.BottomCenter).fillMaxWidth().imePadding().layout { measurable, boxConstraints
                    ->
                    val minH = peekPx.roundToInt()
                    val maxHPx = limit.roundToInt().coerceAtLeast(minH)
                    val targetH =
                        boxConstraints.constrainHeight(sheetHeight.heightPx.roundToInt().coerceIn(minH, maxHPx))
                    val child = measurable.measure(boxConstraints.copy(minHeight = targetH, maxHeight = targetH))
                    layout(child.width, targetH) { child.place(0, 0) }
                },
            shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
            color = palette.sheetBg,
            tonalElevation = 0.dp,
            shadowElevation = 11.dp,
            border = if (palette.isDark) BorderStroke(0.5.dp, palette.hair) else null,
        ) {
            Column(Modifier.fillMaxSize()) {
                Grip(
                    onDelta = { sheetHeight.drag(it, peekPx, limit) },
                    onStop = { velocity ->
                        val currentPx = sheetHeight.heightPx
                        val near = detents.indices.minByOrNull { abs(detents[it] - currentPx) } ?: 1
                        val target =
                            when {
                                velocity < -900f -> detents.indices.firstOrNull { detents[it] > currentPx + 8f } ?: 2
                                velocity > 900f -> detents.indices.lastOrNull { detents[it] < currentPx - 8f } ?: 0
                                else -> near
                            }
                        detent = target
                        sheetHeight.settleTo(detents[target], scope, reduced)
                    },
                    onTap = {
                        val target = if (detent == 2) 1 else detent + 1
                        detent = target
                        sheetHeight.settleTo(detents[target], scope, reduced)
                    },
                    canExpand = detent < 2,
                    canCollapse = detent > 0,
                    onExpand = {
                        val target = (detent + 1).coerceAtMost(2)
                        detent = target
                        sheetHeight.settleTo(detents[target], scope, reduced)
                    },
                    onCollapse = {
                        val target = (detent - 1).coerceAtLeast(0)
                        detent = target
                        sheetHeight.settleTo(detents[target], scope, reduced)
                    },
                )
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    AnimatedContent(
                        targetState = view,
                        transitionSpec = {
                            when (sportsViewTransition(initialState, targetState, reduced)) {
                                SportsViewTransition.NONE -> EnterTransition.None togetherWith ExitTransition.None
                                SportsViewTransition.FORWARD -> {
                                    val enter =
                                        slideInHorizontally(SantiagoMotion.springTween(220, false)) { w ->
                                            if (rtl) -(w / 8) else w / 8
                                        } + fadeIn(tween(180))
                                    val exit =
                                        slideOutHorizontally(SantiagoMotion.easeTween(160, false)) { w ->
                                            if (rtl) w / 12 else -(w / 12)
                                        } + fadeOut(tween(130))
                                    enter togetherWith exit
                                }
                                SportsViewTransition.BACK -> {
                                    val enter =
                                        slideInHorizontally(SantiagoMotion.springTween(220, false)) { w ->
                                            if (rtl) w / 8 else -(w / 8)
                                        } + fadeIn(tween(180))
                                    val exit =
                                        slideOutHorizontally(SantiagoMotion.easeTween(160, false)) { w ->
                                            if (rtl) -(w / 12) else w / 12
                                        } + fadeOut(tween(130))
                                    enter togetherWith exit
                                }
                            }
                        },
                        label = "sportsView",
                    ) { currentView ->
                        when (currentView) {
                            SportsView.AREAS ->
                                AreasScreen(
                                    c = controller,
                                    centerLon = centerLon,
                                    centerLat = centerLat,
                                    view = viewBox,
                                    onWeb = stableWeb,
                                    onClose = stableClose,
                                    onTransport = stableTransport,
                                    transportTime = transportTime,
                                    modifier = Modifier.fillMaxSize(),
                                )
                            SportsView.AREA ->
                                AreaScreen(
                                    c = controller,
                                    dayHost = skiDay,
                                    nearby = userLocation,
                                    onDirections = stableDirections,
                                    onLink = stableOpenLink,
                                    onWeb = stableWeb,
                                    onClose = stableClose,
                                    onTransport = stableTransport,
                                    transportTime = transportTime,
                                    modifier = Modifier.fillMaxSize(),
                                )
                            SportsView.ROUTE ->
                                RouteScreen(
                                    c = controller,
                                    onDirections = stableDirections,
                                    onWeb = stableWeb,
                                    onClose = stableClose,
                                    onTransport = stableTransport,
                                    transportTime = transportTime,
                                    modifier = Modifier.fillMaxSize(),
                                )
                        }
                    }
                }
            }
        }
    }
}

private fun bbox(b: GeoBox): BBox =
    BBox.newBuilder().setSouthWest(coord(b.south, b.west)).setNorthEast(coord(b.north, b.east)).build()

/** An endpoint as a place for journeys and the map's pins. */
private fun placeOf(sport: Sport, e: Endpoint, role: String): Place {
    val kind = e.pick?.type?.name?.lowercase() ?: "point"
    val b =
        Place.newBuilder()
            .setId("sports:${sport.folder}:$role:$kind:${e.pick?.index ?: 0}:${e.at.lat}:${e.at.lon}")
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setName(e.title)
            .setPos(coord(e.at.lat, e.at.lon))
    return b.build()
}
