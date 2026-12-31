package app.omniroute.santiago.map

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.os.Bundle
import android.util.Log
import android.view.View
import android.view.ViewTreeObserver
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.app.MultiWindowModeChangedInfo
import androidx.core.app.OnMultiWindowModeChangedProvider
import androidx.core.util.Consumer
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.map.glass.MapGlass
import app.omniroute.santiago.map.glass.rememberGlassAllowed
import app.omniroute.santiago.map.levels.LevelPickerState
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.LocalGlassAppearance
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.tr
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.Trip
import kante.v1.Vehicle
import kante.v1.Via

/** Give each camera operation a new id. New GPS fixes, trip data and recompositions never reset a pan. */
data class MapCamera(
    val id: Long,
    val target: Coord? = null,
    val zoom: Double? = null,
    val bearing: Double? = null,
    val tilt: Double? = null,
    val fit: Boolean = false,
    val animate: Boolean = true,
    /** A single, ordered search frame, independent of any journey underneath the results. */
    val searchPoints: List<Coord> = emptyList(),
    /** Opening a place card should never displace a marker that's already in the free area. */
    val revealOnly: Boolean = false,
)

/**
 * Hoist above full-screen panels. A drag uses the current map projection without retaining a view or its activity. Only
 * the camera snapshot survives recreation.
 */
@Stable
class SantiagoMapState internal constructor(internal val snapshot: Bundle) {
    internal val hills = HillSnapshot()
    private var surface = java.lang.ref.WeakReference<MapSurface>(null)

    internal fun attach(view: MapSurface) {
        surface = java.lang.ref.WeakReference(view)
    }

    internal fun detach(view: MapSurface) {
        if (surface.get() === view) {
            surface.clear()
            stationCredits = emptyList()
            levels = null
        }
    }

    internal fun chooseLevel(floorId: Double?) {
        surface.get()?.chooseLevel(floorId)
    }

    internal fun toggleLevelsExpanded() {
        surface.get()?.toggleLevelsExpanded()
    }

    internal fun closeLevelsExpanded() {
        surface.get()?.closeLevelsExpanded()
    }

    internal fun tunnelSnapshot(): TunnelNetwork? = surface.get()?.railTunnels

    internal fun unproject(point: androidx.compose.ui.geometry.Offset): Coord? =
        surface.get()?.unproject(point.x, point.y)

    internal fun panBy(delta: androidx.compose.ui.geometry.Offset) {
        surface.get()?.panBy(delta.x, delta.y)
    }

    // A tap preview belongs to this view, not to the saved route or the layer filter.
    internal val popup = MapPopup()
    // Active 3D station mesh credits reported by MapSurface, shared with relocated attribution.
    internal var stationCredits by mutableStateOf<List<String>>(emptyList())
    // Active multi-level station state for the edge level picker (updated only on discrete level transitions).
    internal var levels by mutableStateOf<LevelPickerState?>(null)
    // Measured bottom-start credit size, shared when attribution is elevated above overlays.
    internal var creditSize by mutableStateOf(IntSize.Zero)
}

@Stable
internal class MapPopup {
    var pin by mutableStateOf<Place?>(null)
        private set

    var pressed by mutableStateOf<Coord?>(null)
        private set

    var anchor by mutableStateOf<IntOffset?>(null)
    val point: Coord?
        get() = pressed ?: pin?.pos

    fun show(place: Place) {
        pressed = null
        // Repeated taps on an open pin keep its card and scroll position.
        if (pin == place) return
        pin = place
        anchor = null
    }

    fun press(point: Coord) {
        pin = null
        pressed = point
        anchor = null
    }

    fun dismiss() {
        pin = null
        pressed = null
        anchor = null
    }
}

private val cameraSaver =
    Saver<SantiagoMapState, Bundle>(
        save = { it.snapshot },
        restore = { SantiagoMapState(it) },
    )

@Composable
fun rememberSantiagoMapState(): SantiagoMapState = rememberSaveable(saver = cameraSaver) { SantiagoMapState(Bundle()) }

/**
 * Native swisstopo map. The caller owns observation and permissions, including the vehicle stream for the box returned
 * by onViewport. Insets are the space covered by the planner and sheet; pins and route fits target the remaining area.
 * [vias] are the places a journey was asked to go through, for as long as none is shown.
 */
@Composable
fun SantiagoMap(
    modifier: Modifier = Modifier,
    dark: Boolean = false,
    satellite: Boolean = false,
    origin: Place? = null,
    destination: Place? = null,
    journey: Journey? = null,
    trip: Trip? = null,
    userLocation: Coord? = null,
    heading: Float? = null,
    vehicles: List<Vehicle> = emptyList(),
    places: List<Place> = emptyList(),
    camera: MapCamera? = null,
    topInset: Dp = 100.dp,
    bottomInset: Dp = 0.dp,
    onTap: (Coord) -> Unit = {},
    onPlace: (Place) -> Unit = {},
    onVehicle: (Vehicle) -> Unit = {},
    onViewport: (BBox, Double) -> Unit = { _, _ -> },
    onGesture: () -> Unit = {},
    onFailure: (String) -> Unit = {},
    onLongPress: (Coord) -> Unit = onTap,
    onMapReady: () -> Unit = {},
    onCameraChanged: (Coord, Double, Double, Double) -> Unit = { _, _, _, _ -> },
    trails: List<MapTrail> = emptyList(),
    onPlatform: (Place, String) -> Unit = { stop, _ -> onPlace(stop) },
    onPinMove: ((TripPin, Coord) -> Unit)? = null,
    vehicleTime: Int? = null,
    rotateGestures: Boolean = true,
    activeLeg: Int? = null,
    buildings: Boolean = true,
    accuracy: Float? = null,
    showAttribution: Boolean = true,
    hiking: Boolean = false,
    stations3d: Boolean = true,
    relief: Boolean = true,
    selectedPlace: Place? = null,
    state: SantiagoMapState = rememberSantiagoMapState(),
    platformStationId: String? = null,
    selectedPlatform: String? = null,
    explorer: VehicleExplorer? = null,
    hikePins: HikePins? = null,
    foreground: Boolean = true,
    covered: Boolean = false,
    communityPins: List<Place> = emptyList(),
    onBaseStop: ((String, Coord) -> Unit)? = null,
    follow: FollowState? = null,
    onFollowVehicle: ((String) -> Unit)? = null,
    searchPins: Boolean = false,
    headingProvider: (() -> Float?)? = null,
    renderAttribution: Boolean = showAttribution,
    sheetHeight: Dp = 0.dp,
    friend: Journey? = null,
    vias: List<Via> = emptyList(),
    /** The view tells nothing of where somebody is: more files of the map may be loaded for it. */
    publicView: Boolean = false,
) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val description = tr("Map. Drag with two fingers to move. Pinch to zoom.")
    val labels =
        SignText(
            platform = tr("Platform"),
            bay = tr("Bay"),
            pier = tr("Pier"),
            stairs = tr("Stairs"),
            escalator = tr("Escalator"),
            lift = tr("Lift"),
            ramp = tr("Ramp"),
            up = tr("up to level {1}"),
            down = tr("down to level {1}"),
            start = tr("Starting point"),
            destination = tr("Destination"),
        )
    val reducedMotion = LocalReducedMotion.current
    val followText =
        FollowMarkerText(
            train = tr("Train"),
            tram = tr("Tram"),
            bus = tr("Bus"),
            boat = tr("Boat"),
            cableCar = tr("Cable car"),
            vehicle = tr("Vehicle"),
            timetableOnly = tr("Timetable only"),
            livePaused = tr("Live updates paused"),
            estimatedPosition = tr("Estimated position"),
        )
    val platform =
        if (platformStationId.isNullOrBlank() || selectedPlatform.isNullOrBlank()) null
        else PlatformSelection(platformStationId, selectedPlatform.trim())
    val overlay = explorer?.overlay
    // Liquid glass costs nothing while off: no device listeners, no link, no GL layer.
    // While wanted, stay on Compose frost and defer capability/MapGlass binding until the window
    // has focus (or is genuinely visible in multi-window) and a UI frame passes.
    val glass = rememberMapGlass(LocalGlassRegistry.current, LocalView.current, lifecycle)
    val currentHeading =
        if (headingProvider != null) {
            Snapshot.withoutReadObservation { headingProvider() }
        } else {
            heading
        }
    val frame =
        MapFrame(
            dark,
            satellite,
            origin,
            destination,
            RouteInput(journey, trip, dark, activeLeg, labels, friend = friend),
            userLocation,
            currentHeading,
            overlay?.line?.vehicles ?: vehicles,
            places,
            selectedPlace,
            platform,
            camera,
            topInset,
            bottomInset,
            trails,
            overlay?.line?.time ?: vehicleTime,
            rotateGestures,
            buildings,
            hiking,
            stations3d,
            relief,
            accuracy,
            tr("Could not load the map. Check your connection."),
            onTap,
            onPlace,
            onVehicle,
            onViewport,
            onGesture,
            onFailure,
            onLongPress,
            onMapReady,
            onCameraChanged,
            onPlatform,
            onPinMove,
            { credits -> if (state.stationCredits != credits) state.stationCredits = credits },
            explorer,
            overlay,
            hikePins,
            vias,
            state.popup,
            foreground,
            communityPins,
            app.omniroute.santiago.ui.currentTranslationSnapshot().language,
            onBaseStop,
            follow,
            onFollowVehicle,
            reducedMotion,
            followText,
            searchPins,
            showAttribution,
            if (showAttribution) state.creditSize else IntSize.Zero,
            glass = glass,
            covered = covered,
            sheetHeight = sheetHeight,
            publicView = publicView,
            onLevels = { next -> if (state.levels != next) state.levels = next },
        )
    Box(modifier) {
        key(state) {
            val surfaceRef = remember(state) { MapSurfaceRef() }
            AndroidView<View>(
                modifier = Modifier.fillMaxSize().then(glass?.modifier ?: Modifier),
                // MapSurface owns initialization. Missing ABIs or an unavailable GL runtime
                // must leave search, saved items and timetables reachable.
                factory = { context ->
                    fun unavailable(failure: Throwable): View {
                        Log.w("SantiagoMap", "Native map unavailable: ${failure.javaClass.simpleName}")
                        return View(context).apply { post { if (isAttachedToWindow) frame.onFailure(NO_MAP_RUNTIME) } }
                    }
                    try {
                        MapSurface(context, state.snapshot, frame, state.hills).also {
                            surfaceRef.view = it
                            state.attach(it)
                        }
                    } catch (failure: LinkageError) {
                        unavailable(failure)
                    } catch (failure: RuntimeException) {
                        unavailable(failure)
                    }
                },
                onReset = null,
                onRelease = { view ->
                    if (view is MapSurface) {
                        if (surfaceRef.view === view) surfaceRef.view = null
                        state.detach(view)
                        view.release()
                    }
                },
                update = { (it as? MapSurface)?.bind(lifecycle, frame, description) },
            )
            if (headingProvider != null) {
                MapHeadingObserver(headingProvider) { surfaceRef.view?.updateHeading(it) }
            }
        }
        if (showAttribution && renderAttribution) {
            val systemBottom = WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()
            MapAttribution(
                modifier =
                    Modifier.align(Alignment.BottomStart)
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Start))
                        .padding(start = 10.dp, bottom = maxOf(systemBottom, bottomInset)),
                dark = dark || satellite,
                hiking = hiking,
                relief = relief && !satellite,
                stationCredits = state.stationCredits,
                onCreditSize = { if (state.creditSize != it) state.creditSize = it },
            )
        }
    }
}

internal fun mapAttributionLabel(hiking: Boolean): String =
    "© swisstopo · © OpenStreetMap" + if (hiking) "\n$HIKING_CREDIT · Wanderland" else ""

// Keep Latin copyright names and © marks in reading order inside RTL layouts without
// embedding invisible BiDi control characters or flipping outer alignment and dialog chrome.
private val AttributionTextStyle = TextStyle(textDirection = TextDirection.Ltr)

@Composable private fun attributionTextStyle(): TextStyle = LocalTextStyle.current.merge(AttributionTextStyle)

@Composable
internal fun MapAttribution(
    modifier: Modifier,
    dark: Boolean,
    hiking: Boolean,
    relief: Boolean,
    stationCredits: List<String>,
    contentAlignment: Alignment = Alignment.BottomStart,
    labelPadding: PaddingValues = PaddingValues(bottom = 6.dp),
    onCreditSize: (IntSize) -> Unit = {},
) {
    var show by rememberSaveable { mutableStateOf(false) }
    val links = LocalUriHandler.current
    Box(
        modifier.heightIn(min = 40.dp).clickable(role = Role.Button) { show = true },
        contentAlignment = contentAlignment,
    ) {
        Text(
            text = mapAttributionLabel(hiking),
            color = if (dark) Color.White else Color(0xff30333a),
            fontSize = 10.sp,
            lineHeight = 14.sp,
            style = attributionTextStyle(),
            modifier =
                Modifier.onSizeChanged(onCreditSize)
                    .padding(labelPadding)
                    .background(
                        if (dark) Color(0xcc14161a) else Color(0xd9ffffff),
                        RoundedCornerShape(8.dp),
                    )
                    .padding(horizontal = 6.dp, vertical = 1.dp),
        )
    }
    if (show)
        AlertDialog(
            onDismissRequest = { show = false },
            title = { Text(tr("Map")) },
            text = {
                androidx.compose.foundation.layout.Column(Modifier.verticalScroll(rememberScrollState())) {
                    for ((name, link) in
                        listOf(
                            "© swisstopo" to "https://www.swisstopo.admin.ch/",
                            "© OpenStreetMap contributors" to "https://www.openstreetmap.org/copyright",
                            "opentransportdata.swiss" to "https://opentransportdata.swiss/",
                            "MapLibre Native" to "https://maplibre.org/",
                        )) {
                        TextButton(onClick = { runCatching { links.openUri(link) } }) {
                            Text(name, style = attributionTextStyle())
                        }
                    }
                    if (hiking)
                        TextButton(onClick = { runCatching { links.openUri(HIKING_URL) } }) {
                            Text("$HIKING_CREDIT · Wanderland", style = attributionTextStyle())
                        }
                    if (relief)
                        TextButton(onClick = { runCatching { links.openUri(RELIEF_CREDITS_URL) } }) {
                            Text(RELIEF_CREDIT, style = attributionTextStyle())
                        }
                    for (source in stationCredits) {
                        Text(
                            source,
                            Modifier.padding(horizontal = 12.dp, vertical = 3.dp),
                            fontSize = 13.sp,
                            style = attributionTextStyle(),
                        )
                    }
                }
            },
            confirmButton = { TextButton(onClick = { show = false }) { Text(tr("Close")) } },
        )
}

@Stable
private class MapSurfaceRef {
    var view: MapSurface? = null
}

private class MultiWindowOverrideRef {
    var value: Boolean? = null
}

private fun Context.findActivity(): Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is Activity) return current
        val base = current.baseContext
        if (base === current) return null
        current = base
    }
    return current as? Activity
}

internal fun isMultiWindowGenuinelyVisible(
    inMultiWindowMode: Boolean,
    lifecycleState: Lifecycle.State,
    attachedToWindow: Boolean,
    windowVisibility: Int,
    shown: Boolean,
): Boolean =
    inMultiWindowMode &&
        lifecycleState.isAtLeast(Lifecycle.State.STARTED) &&
        attachedToWindow &&
        windowVisibility == View.VISIBLE &&
        shown

@Composable
internal fun rememberMapGlass(
    registry: GlassRegistry?,
    root: View,
    lifecycle: Lifecycle,
): MapGlass? {
    if (registry == null || !LocalLiquidGlassEnabled.current) return null
    if (!rememberLiveGlassReady(root, lifecycle)) return null
    if (!rememberGlassAllowed()) return null
    val glass = remember(registry, root) { MapGlass(registry, root) }
    MapGlassLook(glass)
    return glass
}

/** Hands [glass] the tone and the user's tuning. Its own scope, so a slider recomposes this and not the map. */
@Composable
private fun MapGlassLook(glass: MapGlass) {
    val light = LocalGlassLight.current
    val appearance = LocalGlassAppearance.current
    val style = GlassStyle.adjusted(light, appearance.frost, appearance.tint, appearance.depth)
    SideEffect { glass.restyle(style) }
}

/**
 * One-shot startup latch deferring live GL glass until our window has focus (or is genuinely visible in multi-window)
 * and a UI frame passes. Compose only while glass is wanted; once admitted, the gating child leaves composition so
 * later focus or style changes cause no churn.
 */
@Composable
internal fun rememberLiveGlassReady(
    view: View,
    lifecycle: Lifecycle,
): Boolean {
    var ready by remember(view) { mutableStateOf(false) }
    if (!ready) {
        LiveGlassAdmissionGate(
            view = view,
            lifecycle = lifecycle,
            onAdmit = { ready = true },
        )
    }
    return ready
}

@Composable
private fun LiveGlassAdmissionGate(
    view: View,
    lifecycle: Lifecycle,
    onAdmit: () -> Unit,
) {
    val windowInfo = LocalWindowInfo.current
    val context = LocalContext.current
    val activity = remember(context, view) { context.findActivity() ?: view.context.findActivity() }
    val multiWindowProvider = activity as? OnMultiWindowModeChangedProvider
    val reportedMultiWindow = remember(activity) { MultiWindowOverrideRef() }

    fun checkMultiWindowVisible(): Boolean {
        val inMultiWindow = reportedMultiWindow.value ?: (activity?.isInMultiWindowMode == true)
        return isMultiWindowGenuinelyVisible(
            inMultiWindowMode = inMultiWindow,
            lifecycleState = lifecycle.currentState,
            attachedToWindow = view.isAttachedToWindow,
            windowVisibility = view.windowVisibility,
            shown = view.isShown,
        )
    }

    var multiWindowVisible by
        remember(view, lifecycle, activity) {
            mutableStateOf(checkMultiWindowVisible())
        }

    DisposableEffect(view, lifecycle, activity) {
        reportedMultiWindow.value = null
        val refresh = {
            val next = checkMultiWindowVisible()
            if (multiWindowVisible != next) multiWindowVisible = next
        }
        val lifecycleObserver = LifecycleEventObserver { _, _ -> refresh() }
        val attachListener =
            object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: View) = refresh()

                override fun onViewDetachedFromWindow(v: View) = refresh()
            }
        val preDrawListener = ViewTreeObserver.OnPreDrawListener {
            refresh()
            true
        }
        val registeredVto = view.viewTreeObserver
        val multiWindowListener =
            Consumer<MultiWindowModeChangedInfo> { info ->
                reportedMultiWindow.value = info.isInMultiWindowMode
                refresh()
            }

        lifecycle.addObserver(lifecycleObserver)
        view.addOnAttachStateChangeListener(attachListener)
        if (registeredVto.isAlive) registeredVto.addOnPreDrawListener(preDrawListener)
        multiWindowProvider?.addOnMultiWindowModeChangedListener(multiWindowListener)
        refresh()

        onDispose {
            reportedMultiWindow.value = null
            lifecycle.removeObserver(lifecycleObserver)
            view.removeOnAttachStateChangeListener(attachListener)
            if (registeredVto.isAlive) registeredVto.removeOnPreDrawListener(preDrawListener)
            val currentVto = view.viewTreeObserver
            if (currentVto !== registeredVto && currentVto.isAlive) {
                currentVto.removeOnPreDrawListener(preDrawListener)
            }
            multiWindowProvider?.removeOnMultiWindowModeChangedListener(multiWindowListener)
        }
    }

    val focused = windowInfo.isWindowFocused
    val canAdmit = focused || multiWindowVisible
    val latestOnAdmit by rememberUpdatedState(onAdmit)

    LaunchedEffect(canAdmit, view, lifecycle, activity, windowInfo) {
        if (!canAdmit) return@LaunchedEffect
        withFrameNanos {}
        if (windowInfo.isWindowFocused || checkMultiWindowVisible()) {
            latestOnAdmit()
        }
    }
}

/** Observes high-rate heading state in a narrow leaf so compass ticks do not recompose the map host. */
@Composable
internal fun MapHeadingObserver(
    headingProvider: () -> Float?,
    onHeading: (Float?) -> Unit,
) {
    val currentHeading = headingProvider()
    SideEffect {
        onHeading(currentHeading)
    }
}

internal const val NO_MAP_RUNTIME = "The native map is unavailable."

/** Separate from journey endpoints so a route to the trailhead can show both. */
data class HikePins(val start: Place, val end: Place, val cursor: Coord? = null) {
    fun includes(place: Place?) = place?.pos == start.pos || place?.pos == end.pos
}

internal class MapFrame(
    val dark: Boolean,
    val satellite: Boolean,
    val origin: Place?,
    val destination: Place?,
    val route: RouteInput,
    val userLocation: Coord?,
    val heading: Float?,
    val vehicles: List<Vehicle>,
    val places: List<Place>,
    val selectedPlace: Place?,
    val platform: PlatformSelection?,
    val camera: MapCamera?,
    val topInset: Dp,
    val bottomInset: Dp,
    val trails: List<MapTrail>,
    val vehicleTime: Int?,
    val rotateGestures: Boolean,
    val buildings: Boolean,
    val hiking: Boolean,
    val stations3d: Boolean,
    val relief: Boolean,
    val accuracy: Float?,
    val error: String,
    val onTap: (Coord) -> Unit,
    val onPlace: (Place) -> Unit,
    val onVehicle: (Vehicle) -> Unit,
    val onViewport: (BBox, Double) -> Unit,
    val onGesture: () -> Unit,
    val onFailure: (String) -> Unit,
    val onLongPress: (Coord) -> Unit,
    val onMapReady: () -> Unit,
    val onCameraChanged: (Coord, Double, Double, Double) -> Unit,
    val onPlatform: (Place, String) -> Unit,
    val onPinMove: ((TripPin, Coord) -> Unit)?,
    val onStationCredits: (List<String>) -> Unit,
    val explorer: VehicleExplorer?,
    val overlay: VehicleOverlay?,
    val hikePins: HikePins? = null,
    /** The places on the way that were asked for, while no journey is shown. */
    val vias: List<Via> = emptyList(),
    val popup: MapPopup = MapPopup(),
    val foreground: Boolean = true,
    val communityPins: List<Place> = emptyList(),
    val language: String = "en",
    val onBaseStop: ((String, Coord) -> Unit)? = null,
    val follow: FollowState? = null,
    val onFollowVehicle: ((String) -> Unit)? = null,
    val reducedMotion: Boolean = false,
    val followText: FollowMarkerText = FollowMarkerText(),
    val searchPins: Boolean = false,
    val showAttribution: Boolean = true,
    val creditSize: IntSize = IntSize.Zero,
    /** The window's glass surfaces, while liquid glass is on and the device allows it. */
    val glass: MapGlass? = null,
    /**
     * An opaque page stands over the whole map, which only keeps its surface to be back at once: nothing moves on it.
     */
    val covered: Boolean = false,
    /** How much of the map's lower part a sheet stands over, as good as opaque: what moves under it is not seen. */
    val sheetHeight: Dp = 0.dp,
    /** What is in view tells nothing of where somebody is. */
    val publicView: Boolean = false,
    /** Discrete updates to the active multi-level station picker state. */
    val onLevels: (LevelPickerState?) -> Unit = {},
) {
    val theme =
        when {
            satellite -> BaseMap.AERIAL
            dark -> BaseMap.NIGHT
            else -> BaseMap.DAY
        }
}
