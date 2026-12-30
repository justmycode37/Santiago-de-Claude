package app.omniroute.santiago.map

import android.app.ActivityManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.PointF
import android.net.ConnectivityManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.widget.FrameLayout
import androidx.compose.ui.unit.IntOffset
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.glass.GlassLayer
import app.omniroute.santiago.map.levels.LevelLayer
import app.omniroute.santiago.rendering.MapReplay
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.gestures.MoveGestureDetector
import org.maplibre.android.gestures.RotateGestureDetector
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapLibreMapOptions
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.module.http.HttpRequestUtil
import org.maplibre.android.offline.OfflineManager
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.FillExtrusionLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.android.style.sources.VectorSource
import org.maplibre.geojson.MultiPoint
import org.maplibre.geojson.MultiPolygon
import org.maplibre.geojson.Point

/**
 * Returning to the empty main map from a route auto-fit (via Planner's saved viewport restore) arrives on the same
 * frame the expanded planner bar begins collapsing (~184dp -> ~88dp). Resolve against the observed collapsed home top
 * inset so the restored center is not displaced downward by half the transient bar height difference (~48dp).
 */
internal fun shouldUseHomeTopInsetOnRouteReturn(
    command: MapCamera,
    pending: Boolean,
    fromRouteFit: Boolean,
    emptyMainMap: Boolean,
    vehicleActive: Boolean,
): Boolean =
    pending &&
        !command.fit &&
        command.target != null &&
        !command.revealOnly &&
        command.searchPoints.isEmpty() &&
        fromRouteFit &&
        emptyMainMap &&
        !vehicleActive

/** One View and lifecycle per composition. Theme changes replace the style, never the MapView. */
internal class MapSurface(
    context: Context,
    snapshot: Bundle,
    private var frame: MapFrame,
    private val hills: HillSnapshot = HillSnapshot(),
) : FrameLayout(context), DefaultLifecycleObserver, ComponentCallbacks2 {
    private val dp = resources.displayMetrics.density
    private val lowMemoryDevice = context.getSystemService(ActivityManager::class.java)?.isLowRamDevice == true
    private var allowDem = false
    private val camera = CameraState(snapshot)
    private var homeTopWidth = 0
    private var homeTopHeight = 0
    private var homeTopInset = Float.NaN
    private var pendingRouteFit = false
    private val vehicleCamera = VehicleCamera(dp)
    private var vehicleTickPending = false
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var lifecycle: Lifecycle? = null
    private var started = false
    private var resumed = false
    private var released = false
    private val mapView: MapView
    private val initial = camera.initial(resources.displayMetrics.widthPixels, resources.displayMetrics.heightPixels)
    private var lastOverlay: CameraPosition? = null
    private var lastViewportOptions = ""
    internal val engine =
        MapEngineView(
            context,
            frame.theme.styleName,
            initial.engineLook(),
            onGesture = {
                if (!released) {
                    keepManualView()
                    vehicleCamera.moved(frame.explorer, rotated = false)
                    frame.onGesture()
                }
            },
            onFailure = { if (!released) frame.onFailure(frame.error) },
            onLook = ::moveOverlays,
            onPicture = ::showPicture,
        )
    /** The one place the engine is seen: in the frame of [mapView]. */
    private val pictures =
        EnginePictures(dp) { if (!released) frame.onFailure(frame.error) }.also { it.engine = engine }
    private val cameraRests = Runnable { cameraMoves(false) }
    private var waitingLook: MapEngineLook? = null

    /** The engine has drawn: MapLibre's camera is where it looks from ([moveOverlays]). */
    private fun showPicture(ground: Boolean) {
        if (released) return
        if (!ground) {
            pictures.turn.offer(ground = false)
            replay.signsChanged()
            return
        }
        // Events run between two frames, so no frame that began with the camera before gets this picture.
        mapView.queueEvent { pictures.turn.offer(ground = true) }
        map?.triggerRepaint()
    }

    /** A hand or an animation starts to move the camera, or it comes to rest. */
    private fun cameraMoves(on: Boolean) {
        if (released || replay.moving == on) return
        replay.moving = on
        frameRate?.busy()
        glass.cameraMotion(on)
    }

    private fun CameraPosition.engineLook(): MapEngineLook {
        val center = requireNotNull(target)
        return MapEngineLook(center.longitude, center.latitude, zoom, bearing, tilt)
    }

    private fun viewport(position: CameraPosition) {
        val insets = (position.padding ?: DoubleArray(4)).joinToString(",") { (it / dp).toString() }
        val options = "[[$insets],${frame.rotateGestures}]"
        if (options != lastViewportOptions) {
            lastViewportOptions = options
            engine.update("viewport", options)
        }
    }

    private fun moveOverlays(look: MapEngineLook) {
        val controller = map
        if (released) return
        // (MapLibre is not there yet: it starts from here)
        waitingLook = look.takeIf { controller == null }
        if (controller == null) return
        cameraMoves(true)
        removeCallbacks(cameraRests)
        postDelayed(cameraRests, CAMERA_RESTS_MS)
        val current = controller.cameraPosition
        if (current.engineLook() != look) {
            val next =
                CameraPosition.Builder(current)
                    .target(LatLng(look.lat, look.lon))
                    .zoom(look.zoom)
                    .bearing(look.bearing)
                    .tilt(look.pitch)
                    .build()
            controller.moveCamera(CameraUpdateFactory.newCameraPosition(next))
            lastOverlay = controller.cameraPosition
        }
        // The camera has changed and no frame drew it yet: the glass times frames against this.
        glass.inputMoved()
        glass.cameraMoved()
    }

    // Vehicle follow and the app's accessibility controls can also move the target.
    private fun readOverlay(controller: MapLibreMap) {
        val position = controller.cameraPosition
        viewport(position)
        if (position != lastOverlay && position.target != null) {
            lastOverlay = position
            engine.go(position.engineLook())
        }
    }

    /** Vehicles or the Follow marker have a new picture. */
    private fun showMoving(channel: String, json: String) {
        engine.update(channel, json)
        frameRate?.stepped()
    }

    private val allowMeshes = Build.VERSION.SDK_INT >= 29 && !lowMemoryDevice
    private val city = if (allowMeshes) CityLayer(context) else null
    private var buildingVersion = -1
    private val frameRate: MapFrameRate?
    private val markers = MapMarkers(context, scope, update = ::showMoving, hit = engine::hit)
    private val transit = TransitLayer(context, scope, engine::update, engine::hit)
    private val reader =
        MarkReader(
            context,
            shown = { if (released) null else transit.shown() },
            opens = { transit.opens(it, frame) },
            open = { transit.open(it, frame) },
        )
    // Liquid glass, the map's last layer. Inert (no renderer, no layer) until a frame brings a glass link.
    private val glass = GlassLayer().apply { onLiveRegionsChanged = { if (!released) invalidate() } }
    // Signs and glass change over a map that stands still without MapLibre drawing it again.
    private val replay =
        MapReplay().also {
            it.signs = pictures.signs
            it.signsPicture = pictures::count
            glass.replay = it
        }
    private val stations =
        if (allowMeshes) {
            StationLayer(context, scope, ::onStations)
        } else null
    private var roofMask: MultiPoint? = null
    private var appliedMask: MultiPoint? = null
    private var appliedLevelCut: MultiPolygon? = null
    private val levels =
        LevelLayer(
            context = context,
            scope = scope,
            allowMeshes = allowMeshes,
            lowMemory = lowMemoryDevice,
            onState = { state -> if (!released) frame.onLevels(state) },
            onCutChanged = { if (!released) updateOverlays() },
        )
    private var stationProfiles = emptyList<StationProfile>()
    private var raisedWalks = false
    private val tunnels = if (lowMemoryDevice) null else TunnelLayer(scope, ::onTunnels)
    internal var railTunnels: TunnelNetwork? = null
        private set

    private var roadPortals = emptyList<Coord>()
    private var map: MapLibreMap? = null
    private var style: Style? = null
    private var mapIdle = false
    private val readHill = Runnable {
        val controller = map ?: return@Runnable
        val loaded = style ?: return@Runnable
        if (!mapIdle || released || !resumed || frame.covered || !hills.waiting) return@Runnable
        // Query outside the idle callback, on the UI thread required by VectorSource.
        try {
            hills.ready(
                controller.cameraPosition.zoom,
                { p ->
                    val pixel = controller.projection.toScreenLocation(LatLng(p.lat, p.lon))
                    pixel.x >= 0 && pixel.x < width && pixel.y >= 0 && pixel.y < height
                },
            ) {
                loaded
                    .getSourceAs<VectorSource>(HillSnapshot.BASE)
                    ?.querySourceFeatures(arrayOf("transportation"), null)
                    .orEmpty()
            }
        } catch (_: RuntimeException) {
            // A style being replaced cannot supply the streets.
            hills.clear()
        }
    }
    private var shown: StyleKey? = null
    private var requested: StyleKey? = null
    private val look
        get() = StyleKey.of(frame.theme, frame.dark)

    private var loadingStyle: Job? = null
    private var installing = false
    private val recovery = StyleRecovery()
    private var buildingsVisible = false
    private var hikingVisible = false
    private var reliefVisible = false
    private val shapeKeys = mutableMapOf<String, Any>()
    private val shapeJobs = mutableMapOf<String, Job>()
    private val shapes = mutableMapOf<String, Shapes>()
    private var lastViewport: Pair<BBox, Double>? = null
    private val tapMiss = MapTapMiss()
    private val tapSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val overlayLayers = arrayOf("level-sign-platform-bg", "level-sign-platform-solo-bg", "level-sign-island-bg")

    init {
        MapLibre.getInstance(context.applicationContext)
        // The layers over the map read the engine's own tiles: loaded and kept once, and forgotten with them.
        HttpRequestUtil.setOkHttpClient(MapFiles.of(context).client)
        OfflineManager.getInstance(context).setMaximumAmbientCacheSize(0, null)
        val opts =
            MapLibreMapOptions.createFromAttributes(context)
                .camera(initial)
                .minZoomPreference(6.0)
                .maxZoomPreference(20.0)
                .maxPitchPreference(60.0)
                .doubleTapGesturesEnabled(false)
                .rotateGesturesEnabled(false)
                .scrollGesturesEnabled(false)
                .tiltGesturesEnabled(false)
                .zoomGesturesEnabled(false)
                .quickZoomGesturesEnabled(false)
                .compassEnabled(false)
                .logoEnabled(false)
                .attributionEnabled(false)
                .foregroundLoadColor(emptyColor())
        mapView = MapView(context, opts)
        pictures.background = emptyColor()
        viewport(initial)
        frameRate = MapFrameRate.of(mapView.renderView)
        addView(mapView, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        city?.let { layer ->
            layer.onExtrusionsChanged = { if (!released) updateOverlays() }
            layer.onUnsupported = {
                buildingVersion = -1
                if (!released) updateOverlays()
            }
            layer.onLevelsChanged = { if (!released) levels.drawingChanged() }
            layer.attach(mapView)
        }
        stations?.scene = city
        levels.city = city
        levels.markers = markers
        addView(reader, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(markers, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        mapView.onCreate(null)
        mapView.addOnDidFailLoadingMapListener {
            if (installing && !released) {
                val failed = requested
                installing = false
                requested = null
                post {
                    if (requested == null && !released && started) {
                        if (failed == look) retryStyle() else applyTheme()
                    }
                }
            }
        }
        mapView.addOnTileActionListener(hills::tile)
        mapView.addOnDidBecomeIdleListener {
            refreshTunnels()
            mapIdle = true
            if (hills.waiting) post(readHill)
        }
        mapView.getMapAsync { if (!released) connect(it) }
        context.applicationContext.registerComponentCallbacks(this)
    }

    private fun emptyColor() = if (frame.dark) 0xff151920.toInt() else 0xffeef1f2.toInt()

    fun bind(next: Lifecycle, data: MapFrame, mapLabel: String) {
        if (released) return
        // MapLibre exposes its own accessibility node. Label it in the chosen app language.
        if (mapView.contentDescription != mapLabel) mapView.contentDescription = mapLabel
        val returning = data.foreground && !frame.foreground
        val fleetChanged = frame.vehicles.isEmpty() != data.vehicles.isEmpty()
        val changedTarget = frame.overlay?.session != data.overlay?.session || frame.overlay?.key != data.overlay?.key
        if (frame.route.journey !== data.route.journey && data.explorer?.selection?.boundToJourney == true) {
            post { if (!released) frame.explorer?.refreshRide(frame.route.journey) }
        }
        frame = data
        pictures.background = emptyColor()
        hills.follow(data.follow?.takeIf { data.foreground && !data.covered })
        if (lifecycle !== next) {
            lifecycle?.removeObserver(this)
            stopMap()
            if (next.currentState == Lifecycle.State.DESTROYED) {
                release()
                return
            }
            lifecycle = next
            next.addObserver(this)
        }
        if (released) return
        glass.bind(data.glass)
        if (!data.foreground) {
            // Opaque full-screen panels cover the map. Keep its style,
            // camera and icon atlas, but stop drawing vehicles and requesting new tiles.
            if (started) stopMap()
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            return
        }
        if (returning) {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_AUTO
            if (next.currentState.isAtLeast(Lifecycle.State.STARTED)) startMap()
            if (next.currentState.isAtLeast(Lifecycle.State.RESUMED)) resumeMap()
        }
        val surface = map
        if (surface != null) viewport(surface.cameraPosition)
        transit.bind(data, levels.openStations)
        avoidControls()
        markers.bind(data)
        city?.bind(data.buildings, saver = !allowDem || data.overlay?.focus != null)
        if (stations?.bind(data) == true && surface != null && started) {
            lastViewport?.let { stations.refresh(it.first, surface.cameraPosition) }
        }
        levels.onFollowUpdate(data.follow, hiddenLevelPlatformRefs(data))
        applyTheme()
        refreshGeometry(data)
        updateOverlays()
        applyCamera()
        updateVehicleCamera(changedTarget)
        if (fleetChanged) refreshTunnels()
        if (mapIdle && hills.waiting) post(readHill)
        reader.changesSoon()
    }

    fun updateHeading(heading: Float?) {
        if (released || !frame.foreground || frame.covered) return
        markers.updateHeading(heading)
    }

    private fun connect(controller: MapLibreMap) {
        map = controller
        markers.map = controller
        replay.repaintMap = controller::triggerRepaint
        replay.queue = mapView::queueEvent
        glass.repaint = {
            frameRate?.busy()
            replay.glassChanged()
        }
        // MapLibre's GL thread runs queued events after the swap of the frame that queued them (13.8.0 GLThread).
        glass.renderQueue = mapView::queueEvent
        city?.map = controller
        stations?.map = controller
        controller.setLatLngBoundsForCameraTarget(LatLngBounds.from(48.6, 12.2, 44.9, 4.5))
        waitingLook?.let(::moveOverlays)
        readOverlay(controller)
        controller.addOnMapClickListener { point ->
            if (!released) {
                if (levels.isExpanded) {
                    levels.closeExpanded()
                    return@addOnMapClickListener true
                }
                val at = controller.projection.toScreenLocation(point)
                val missed =
                    tapMiss.consume(
                        at.x,
                        at.y,
                        SystemClock.uptimeMillis(),
                        tapSlop,
                        ViewConfiguration.getDoubleTapTimeout(),
                    )
                if (missed || !selectFeature(controller, at)) frame.onTap(point.coord())
            }
            true
        }
        controller.addOnMapLongClickListener { point ->
            if (!released) {
                frame.onLongPress(point.coord())
                positionPopup(controller)
            }
            true
        }
        controller.addOnCameraMoveStartedListener { reason ->
            mapIdle = false
            tunnels?.cancel()
            if (!released && reason == MapLibreMap.OnCameraMoveStartedListener.REASON_API_GESTURE) {
                keepManualView()
                frame.onGesture()
            }
        }
        controller.addOnCameraMoveListener {
            if (!released) {
                readOverlay(controller)
                positionPopup(controller)
                updateOverlays()
                levels.onCameraMove(controller.cameraPosition.tilt)
                markers.onCameraMove()
            }
        }
        controller.addOnCameraIdleListener { idle() }
        controller.addOnMoveListener(
            object : MapLibreMap.OnMoveListener {
                override fun onMoveBegin(detector: MoveGestureDetector) {
                    if (!released) vehicleCamera.moved(frame.explorer, rotated = false)
                }

                override fun onMove(detector: MoveGestureDetector) = Unit

                override fun onMoveEnd(detector: MoveGestureDetector) = Unit
            },
        )
        controller.addOnRotateListener(
            object : MapLibreMap.OnRotateListener {
                override fun onRotateBegin(detector: RotateGestureDetector) {
                    if (!released) vehicleCamera.moved(frame.explorer, rotated = true)
                }

                override fun onRotate(detector: RotateGestureDetector) = Unit

                override fun onRotateEnd(detector: RotateGestureDetector) = Unit
            },
        )
        applyTheme()
        applyCamera()
        updateVehicleCamera()
    }

    private fun applyTheme() {
        val controller = map ?: return
        val key = look
        val theme = key.theme
        if (!started || released || installing || requested == key) return
        loadingStyle?.cancel()
        if (shown == key) {
            requested = null
            if (recovery.loaded()) frame.onMapReady()
            return
        }
        requested = key
        engine.show(theme.styleName)
        val job =
            scope.launch(start = CoroutineStart.LAZY) {
                try {
                    val json = MapStyles.load(context.applicationContext, key, recovery.retrying)
                    if (released || !started || key != look) {
                        requested = null
                        return@launch
                    }
                    mapIdle = false
                    hills.clear()
                    hills.follow(frame.follow?.takeIf { frame.foreground && !frame.covered })
                    style = null
                    shown = null
                    levels.styleLoaded(null)
                    glass.styleLoaded(null)
                    replay.forget()
                    tunnels?.clear()
                    installing = true
                    buildingsVisible = false
                    buildingVersion = -1
                    appliedMask = null
                    appliedLevelCut = null
                    hikingVisible = false
                    reliefVisible = false
                    controller.setStyle(Style.Builder().fromJson(json)) { loaded ->
                        if (released) return@setStyle
                        installing = false
                        style = loaded
                        shown = key
                        requested = null
                        loaded.addImage("santiago-road-portal", roadPortalIcon(theme == BaseMap.NIGHT))
                        for ((name, data) in shapes) updateSource(name, data.json)
                        // The ground under all of it, and the journey where the city looks for it.
                        pictures.install(loaded)
                        city?.styleLoaded(loaded, theme)
                        levels.styleLoaded(loaded)
                        markers.styleChanged()
                        replay.forget()
                        replay.layer()?.let(loaded::addLayer)
                        // Names, stops, pins and vehicles stand over everything that is built on the ground.
                        pictures.installSigns(loaded)
                        // After every other layer, so the glass refracts the overlays and custom layers too.
                        glass.styleLoaded(loaded)
                        updateOverlays()
                        if (recovery.loaded()) frame.onMapReady()
                        idle()
                        // The SDK clears its single style callback after this call returns.
                        // Post a newer request so it cannot lose its callback to an older style.
                        if (key != look) post { applyTheme() }
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    installing = false
                    requested = null
                    retryStyle()
                }
            }
        loadingStyle = job
        job.start()
    }

    private fun retryStyle() {
        if (!started || released) return
        if (!recovery.retrying) frame.onFailure(frame.error)
        requested = look
        val backoff = recovery.failed()
        loadingStyle = scope.launch {
            delay(backoff)
            requested = null
            applyTheme()
        }
    }

    private fun onStations(meshes: List<StationMesh>) {
        if (released) return
        city?.setStations(meshes)
        // Only remove extrusions containing an actual roof sample. A station's rectangular
        // extent would hide nearby blocks as well. Limit the geographic expression per tile.
        val samples =
            meshes
                .asSequence()
                .flatMap { station ->
                    station.roofSamples.asSequence().take(12).map { p ->
                        Point.fromLngLat(station.frame.longitude(p.x), station.frame.latitude(p.y))
                    }
                }
                .take(24)
                .toList()
        roofMask = if (samples.isEmpty()) null else MultiPoint.fromLngLats(samples)
        val profiles = meshes.mapNotNull { it.profile }
        if (stationProfiles != profiles) {
            stationProfiles = profiles
            refreshRoute()
        }
        frame.onStationCredits(meshes.flatMap { it.credits }.distinct())
        updateOverlays()
    }

    private fun updateOverlays() {
        transit.stops(frame, levels.openStations)
        transit.cover(levels.covered(), LevelLayer.COVER_M)
        val loaded = style ?: return
        if (hikingVisible != frame.hiking) {
            hikingVisible = frame.hiking
            loaded
                .getLayer(HIKING)
                ?.setProperties(
                    PropertyFactory.visibility(if (hikingVisible) Property.VISIBLE else Property.NONE),
                )
        }
        val position = map?.cameraPosition ?: return
        val tilt = position.tilt
        val raised = frame.stations3d && !lowMemoryDevice && tilt > 5 && position.zoom >= 14.3
        if (raisedWalks != raised) {
            raisedWalks = raised
            refreshRoute()
        }
        val shade = frame.relief && !frame.satellite && allowDem && tilt > 1.0
        if (shade != reliefVisible) {
            reliefVisible = shade
            loaded
                .getLayer(RELIEF)
                ?.setProperties(
                    PropertyFactory.visibility(if (shade) Property.VISIBLE else Property.NONE),
                )
        }
        val show = frame.buildings && tilt > 1.0
        val mask = if (raised) roofMask else null
        val levelCut = levels.buildingCutMask()
        val version = city?.extrusionVersion ?: 0
        if (show && (mask !== appliedMask || levelCut != appliedLevelCut || version != buildingVersion)) {
            val parts = ArrayList<Expression>(3)
            parts.add(Expression.has("render_height"))
            if (mask != null) parts.add(Expression.gt(Expression.distance(mask), 0.1))
            if (levelCut != null) parts.add(Expression.gt(Expression.distance(levelCut), 0.1))
            val filter = if (parts.size == 1) parts[0] else Expression.all(*parts.toTypedArray())
            loaded.getLayerAs<FillExtrusionLayer>(BUILDINGS)?.setFilter(city?.extrusionFilter(filter) ?: filter)
            appliedMask = mask
            appliedLevelCut = levelCut
            buildingVersion = version
        }
        if (show == buildingsVisible) return
        buildingsVisible = show
        replay.forget()
        loaded
            .getLayer(BUILDINGS)
            ?.setProperties(
                PropertyFactory.visibility(if (show) Property.VISIBLE else Property.NONE),
            )
    }

    private fun refreshTunnels() {
        if (released || !started || !resumed || width <= 0 || height <= 0 || tunnels == null) return
        val controller = map ?: return
        val loaded = style ?: return
        val position = controller.cameraPosition
        val box = controller.projection.visibleRegion.latLngBounds.asBBox()
        val trains = allowMeshes && position.zoom >= 15 && frame.vehicles.any { it.line.mode.onRails() }
        tunnels.update(controller, loaded, box, position.zoom, width, height, trains)
    }

    private fun onTunnels(roads: List<Coord>, tracks: TunnelNetwork?) {
        if (released) return
        if (roads != roadPortals) {
            roadPortals = roads
            updateSource(ROAD_PORTALS, roadPortalShapes(roads))
        }
        if (tracks !== railTunnels) {
            railTunnels = tracks
            markers.tunnels = tracks
        }
    }

    private fun refreshRoute() {
        var route = frame.route
        if (raisedWalks && stationProfiles.isNotEmpty() && route.trip == null && route.journey != null) {
            route = route.copy(profiles = stationProfiles)
        }
        shape(ROUTE, route, route.journey == null && route.trip == null) { routeShapes(route) }
    }

    private fun refreshGeometry(data: MapFrame) {
        refreshRoute()
        val trails = data.trails
        shape(TRAILS, trails, trails.isEmpty()) { trailShapes(trails) }
    }

    private fun shape(name: String, key: Any, empty: Boolean, build: suspend () -> Shapes) {
        if (shapeKeys[name] == key) return
        shapeKeys[name] = key
        shapeJobs.remove(name)?.cancel()
        if (empty) {
            shapes.remove(name)
            updateSource(name, EMPTY_FEATURES)
            if (name == ROUTE) stations?.setWalks(emptyList())
            return
        }
        shapeJobs[name] = scope.launch {
            val data = withContext(Dispatchers.Default) { build() }
            val old = shapes.put(name, data)
            shapeJobs.remove(name)
            if (old?.json != data.json) updateSource(name, data.json)
            if (name == ROUTE) stations?.setWalks(data.walks)
            applyCamera()
        }
    }

    private fun updateSource(name: String, data: String) {
        if (name == ROUTE) {
            engine.update("transit.route", if (data == EMPTY_FEATURES) """{"route":[]}""" else data)
            refreshRouteLines()
            return
        }
        if (name == TRAILS) city?.setLines(name, data.takeUnless { it == EMPTY_FEATURES })
        style?.getSourceAs<GeoJsonSource>(name)?.setGeoJson(data)
    }

    /** The engine has another journey: what stands on the ground lets the open stretches of it be seen. */
    private fun refreshRouteLines() {
        engine.read("transit.lines") { json ->
            if (released) return@read
            val open = OpenRoute.parse(json)
            city?.setRoute(open.lines)
            pictures.route(open.lines, open.width)
            map?.triggerRepaint()
        }
    }

    private fun keepManualView() {
        pendingRouteFit = false
        camera.keepManualView()
    }

    private fun applyCamera() {
        val controller = map ?: return
        val command = frame.camera ?: return
        if (!started || released || width <= 0 || height <= 0) return
        val emptyMainMap = isEmptyMainMap(frame)
        if (shouldClearRouteFitBounds(frame, emptyMainMap)) {
            camera.clearRouteFitBounds()
            pendingRouteFit = false
        }
        val vehicleActive = vehicleCamera.active || frame.explorer?.active == true
        val savedRoute = if (emptyMainMap && !vehicleActive) camera.routeFitBounds() else null
        val releasingRouteFit =
            shouldReleaseRouteFit(
                command = command,
                hasAutoFit = camera.hasAutoFit(),
                hasRouteBounds = savedRoute != null,
                emptyMainMap = emptyMainMap,
                vehicleActive = vehicleActive,
                shapeJobsPending = shapeJobs.isNotEmpty(),
            )
        val resizing = !camera.pending(command)
        val restoringRouteReturn =
            shouldUseHomeTopInsetOnRouteReturn(
                command = command,
                pending = !resizing,
                fromRouteFit = (camera.hasAutoFit() && savedRoute != null) || pendingRouteFit,
                emptyMainMap = emptyMainMap,
                vehicleActive = vehicleActive,
            )
        if (emptyMainMap && !releasingRouteFit && !restoringRouteReturn) {
            val top = frame.topInset.value
            if (top.isFinite() && top >= MIN_HOME_TOP_INSET_DP) {
                if (homeTopWidth != width || homeTopHeight != height) {
                    homeTopWidth = width
                    homeTopHeight = height
                    homeTopInset = top
                } else {
                    homeTopInset = if (homeTopInset.isFinite()) minOf(homeTopInset, top) else top
                }
            }
        }
        if (
            resizing &&
                !releasingRouteFit &&
                (vehicleActive || !camera.needsRefit(command, width, height, frame.topInset.value))
        )
            return
        val bounds = Bounds()
        var routeFit = false
        val fitTop =
            if (releasingRouteFit || restoringRouteReturn) {
                resolveHomeTopInset(
                    frame.topInset.value,
                    homeTopInset,
                    homeTopWidth == width && homeTopHeight == height,
                )
            } else frame.topInset.value
        val insets =
            cameraInsets(
                width,
                height,
                dp,
                fitTop,
                frame.bottomInset.value,
                controlsAtEnd = command.fit || command.revealOnly,
                rtl = layoutDirection == LAYOUT_DIRECTION_RTL,
                creditHeightPx = frame.creditSize.height,
            )
        if (releasingRouteFit && savedRoute != null) {
            bounds.add(savedRoute)
        } else if (command.searchPoints.isNotEmpty()) {
            if (
                !searchNeedsFit(command.searchPoints, width, height, insets) { coords, out ->
                    controller.projection.toScreenLocations(coords, out)
                }
            ) {
                pendingRouteFit = false
                camera.record(command, width, height, frame.topInset.value)
                return
            }
            command.searchPoints.forEach { bounds.add(it) }
        } else if (command.fit) {
            if (shapeJobs.isNotEmpty()) {
                if (frame.route.journey != null || frame.route.trip != null) pendingRouteFit = true
                return
            }
            val route = shapes[ROUTE]?.bounds
            val trails = shapes[TRAILS]?.bounds
            when {
                route != null && !route.empty -> {
                    bounds.add(route)
                    routeFit = true
                }
                trails != null && !trails.empty -> bounds.add(trails)
                else -> frame.places.forEach { bounds.add(it.pos) }
            }
            if (frame.route.trip == null && trails == null) {
                frame.origin?.pos?.let { bounds.add(it) }
                frame.destination?.pos?.let { bounds.add(it) }
            }
            if (!routeFit && (frame.route.journey != null || frame.route.trip != null) && !bounds.empty) {
                routeFit = true
            }
        }
        if (vehicleCamera.active) {
            if (command.fit || command.target != null) {
                if (frame.explorer?.following == true) frame.explorer?.close()
                vehicleCamera.finish(controller, width, height, handoff = true)
            } else vehicleCamera.postpone()
        }
        pendingRouteFit = false
        camera.apply(
            map = controller,
            command = if (resizing && !releasingRouteFit) command.copy(animate = false) else command,
            area = bounds,
            padding = insets,
            width = width,
            height = height,
            top = fitTop,
            routeBounds = if (routeFit) bounds else null,
            trackFit = !releasingRouteFit,
        )
    }

    private val vehicleTick =
        object : Runnable {
            override fun run() {
                vehicleTickPending = false
                val controller = map ?: return
                if (released || !resumed || width <= 0 || height <= 0) return
                val wait =
                    if (frame.explorer?.active == true) {
                        val next = vehicleCamera.step(controller, frame, markers, width, height)
                        if (vehicleCamera.active) keepManualView()
                        next ?: return
                    } else {
                        // Restoring padding during an active pan would cancel that gesture.
                        val hold = vehicleCamera.holdMs
                        if (hold <= 0) {
                            vehicleCamera.finish(controller, width, height, handoff = false)
                            return
                        }
                        hold
                    }
                vehicleTickPending = postDelayed(this, wait)
            }
        }

    private fun updateVehicleCamera(immediate: Boolean = false) {
        if (immediate && vehicleTickPending) {
            removeCallbacks(vehicleTick)
            vehicleTickPending = false
        }
        if (released || !resumed || vehicleTickPending || (frame.overlay == null && !vehicleCamera.active)) return
        vehicleTickPending = post(vehicleTick)
    }

    private fun idle() {
        val controller = map ?: return
        if (released || !started || width <= 0 || height <= 0) return
        readOverlay(controller)
        val position = controller.cameraPosition
        val center = position.target ?: return
        positionPopup(controller, dismissOutside = true)
        camera.save(position)
        val box = controller.projection.visibleRegion.latLngBounds.asBBox()
        val markerBounds = if (markers.width == mapView.width && markers.height == mapView.height) box else null
        markers.onCameraIdle(controller, markerBounds)
        updateOverlays()
        city?.onCameraIdle()
        stations?.refresh(box, position)
        levels.onCameraIdle(
            center = center.coord(),
            zoom = position.zoom,
            tilt = position.tilt,
            language = frame.language,
            follow = frame.follow,
            hiddenPlatformRefs = hiddenLevelPlatformRefs(frame),
        )
        if (lastViewport?.first != box || lastViewport?.second != position.zoom) {
            lastViewport = box to position.zoom
            frame.onViewport(box, position.zoom)
        }
        frame.onCameraChanged(center.coord(), position.zoom, position.bearing, position.tilt)
        reader.changed()
    }

    fun unproject(x: Float, y: Float): Coord? {
        if (released || !started || x !in 0f..width.toFloat() || y !in 0f..height.toFloat()) return null
        return map?.projection?.fromScreenLocation(PointF(x, y))?.coord()
    }

    fun panBy(dx: Float, dy: Float) {
        if (released || !started || !dx.isFinite() || !dy.isFinite()) return
        keepManualView()
        map?.scrollBy(-dx, -dy, 0L)
    }

    fun chooseLevel(floorId: Double?) {
        if (!released) levels.choose(floorId)
    }

    fun toggleLevelsExpanded() {
        if (!released) levels.toggleExpanded()
    }

    fun closeLevelsExpanded() {
        if (!released) levels.closeExpanded()
    }

    private fun hiddenLevelPlatformRefs(data: MapFrame): Set<String> {
        val journey = data.route.journey ?: return emptySet()
        val out = HashSet<String>()
        for (leg in journey.legsList) {
            if (!leg.hasRide()) continue
            val ref = leg.ride.from.quay.label.trim()
            if (ref.isNotEmpty()) out.add(ref)
        }
        return out
    }

    private fun positionPopup(controller: MapLibreMap, dismissOutside: Boolean = false) {
        val popup = frame.popup
        val point = popup.point ?: return
        val at = controller.projection.toScreenLocation(point.latLng())
        if (
            !at.x.isFinite() ||
                !at.y.isFinite() ||
                (dismissOutside && (at.x < 0 || at.x > width || at.y < 0 || at.y > height))
        ) {
            popup.dismiss()
        } else popup.anchor = IntOffset(at.x.roundToInt(), at.y.roundToInt())
    }

    private fun avoidControls() = transit.avoid(frame, width, height, dp, layoutDirection == LAYOUT_DIRECTION_RTL)

    private fun selectFeature(controller: MapLibreMap, at: PointF): Boolean =
        transit
            .tap(
                at,
                frame,
                vehicle = { exact -> markers.select(at, exact) },
                sign = { selectSign(controller, at) },
                zoom = {
                    keepManualView()
                    frame.onGesture()
                    val focus = android.graphics.Point(at.x.roundToInt(), at.y.roundToInt())
                    val change = org.maplibre.android.camera.CameraUpdateFactory.zoomBy(1.0, focus)
                    if (android.animation.ValueAnimator.areAnimatorsEnabled()) controller.easeCamera(change, 350)
                    else controller.moveCamera(change)
                },
            )
            .also { if (it) positionPopup(controller) }

    /** Only signs of the currently open station floor are provided by the floor renderer. */
    private fun selectSign(controller: MapLibreMap, at: PointF): Boolean {
        val sign =
            controller.queryRenderedFeatures(at, *overlayLayers).firstOrNull { it.hasProperty("stationId") }
                ?: return false
        val point = sign.geometry() as? Point ?: return false
        val place =
            Place.newBuilder()
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setId(sign.getStringProperty("stationId"))
                .setName(sign.getStringProperty("name").orEmpty())
                .setPos(coord(point.latitude(), point.longitude()))
                .build()
        frame.onPlatform(place, sign.getStringProperty("ref").orEmpty())
        return true
    }

    // MapLibre confirms a single tap after the double-tap timeout (~300 ms). A visible
    // feature is already an unambiguous target on finger-up. Leave background taps
    // to MapLibre so a double tap on the map tilts it without also dropping a pin.
    private var handledFeature = false
    private val tiltDetector =
        GestureDetector(
                context,
                object : GestureDetector.SimpleOnGestureListener() {
                    var x = 0f
                    var y = 0f
                    var drag = false
                    val slop = ViewConfiguration.get(context).scaledTouchSlop

                    override fun onDown(e: MotionEvent) = true

                    override fun onSingleTapUp(e: MotionEvent): Boolean {
                        val controller = map ?: return false
                        if (e.eventTime - e.downTime >= ViewConfiguration.getLongPressTimeout()) return false
                        android.os.Trace.beginSection("Santiago.tap")
                        handledFeature =
                            try {
                                selectFeature(controller, PointF(e.x, e.y))
                            } finally {
                                android.os.Trace.endSection()
                            }
                        if (!handledFeature) tapMiss.record(e.x, e.y, e.eventTime)
                        return handledFeature
                    }
                },
            )
            .apply { setIsLongpressEnabled(false) }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (!released) {
            frameRate?.busy()
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> glass.touch(true)
                MotionEvent.ACTION_UP,
                MotionEvent.ACTION_CANCEL -> glass.touch(false)
            }
            if (ev.actionMasked == MotionEvent.ACTION_DOWN || ev.actionMasked == MotionEvent.ACTION_CANCEL)
                tapMiss.clear()
            if (vehicleCamera.active || frame.explorer?.active == true) vehicleCamera.touch(ev)
            if (transit.touch(frame, ev, tapSlop, ::startGesture, ::unproject)) return true
            engine.onTouchEvent(ev)
            handledFeature = false
            tiltDetector.onTouchEvent(ev)
            if (handledFeature) {
                // Finish this gesture for the map without scheduling the same selection twice.
                val cancel = MotionEvent.obtain(ev)
                try {
                    cancel.action = MotionEvent.ACTION_CANCEL
                    super.dispatchTouchEvent(cancel)
                    tiltDetector.onTouchEvent(cancel)
                } finally {
                    cancel.recycle()
                }
                return true
            }
        }
        return super.dispatchTouchEvent(ev)
    }

    private fun startGesture(first: MotionEvent) {
        engine.onTouchEvent(first)
        tiltDetector.onTouchEvent(first)
        super.dispatchTouchEvent(first)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        pictures.size(w, h)
        avoidControls()
        replay.forget()
        if (w > 0 && h > 0)
            post {
                applyCamera()
                idle()
                updateVehicleCamera()
            }
    }

    // Overlay Views (the Canvas marker fallback) sit over the GL surface and the glass in it: keep them out of
    // live glass, as the frosted fallback would hide them too.
    override fun drawChild(canvas: Canvas, child: android.view.View, drawingTime: Long): Boolean {
        val clip = if (child === mapView) null else glass.overlayClip()
        if (clip == null) return super.drawChild(canvas, child, drawingTime)
        val save = canvas.save()
        try {
            canvas.clipOutPath(clip)
            return super.drawChild(canvas, child, drawingTime)
        } finally {
            canvas.restoreToCount(save)
        }
    }

    override fun onStart(owner: LifecycleOwner) = startMap()

    override fun onResume(owner: LifecycleOwner) = resumeMap()

    private fun startMap() {
        if (released || started || !frame.foreground) return
        started = true
        allowDem =
            !lowMemoryDevice &&
                runCatching {
                        context.getSystemService(ConnectivityManager::class.java)?.restrictBackgroundStatus !=
                            ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
                    }
                    .getOrDefault(false)
        mapView.onStart()
        city?.bind(frame.buildings, saver = !allowDem || frame.overlay?.focus != null)
        applyTheme()
        applyCamera()
        idle()
    }

    private fun resumeMap() {
        if (released || resumed || !frame.foreground) return
        resumed = true
        engine.running(true)
        mapView.onResume()
        city?.resume()
        replay.running = true
        markers.running = true
        glass.resume()
        updateVehicleCamera()
    }

    override fun onPause(owner: LifecycleOwner) = pauseMap()

    override fun onStop(owner: LifecycleOwner) = stopMap()

    override fun onDestroy(owner: LifecycleOwner) = release()

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        // API 26-33 can report pressure while the map is visible, before UI_HIDDEN.
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) onLowMemory()
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onLowMemory() {
        if (!released) {
            HillLand.clear()
            hills.clear()
            stations?.trim()
            levels.trim()
            city?.trim()
            markers.trimMeshes()
            replay.trim()
            glass.trimMemory()
            tunnels?.clear()
            mapView.onLowMemory()
        }
    }

    private fun pauseMap() {
        if (!resumed) return
        // A full-screen panel may remove the view midway through a gesture, before idle.
        if (width > 0 && height > 0) map?.let { camera.save(it.cameraPosition) }
        tunnels?.cancel()
        removeCallbacks(vehicleTick)
        vehicleTickPending = false
        vehicleCamera.pause()
        resumed = false
        markers.running = false
        replay.running = false
        // (a gesture this ends may never report the camera at rest)
        removeCallbacks(cameraRests)
        replay.moving = false
        // The copy is as large as the screen, and nobody sees it now. The render thread still runs what is queued
        // before
        // it pauses; afterwards it would keep the memory until the map is back.
        replay.trim()
        glass.pause()
        city?.pause()
        engine.running(false)
        mapView.onPause()
    }

    private fun stopMap() {
        pauseMap()
        if (!started) return
        started = false
        tunnels?.cancel()
        // MapLibre's context goes now. The last picture is kept for the next one, so the map comes back with it.
        mapView.queueEvent(pictures::rest)
        mapView.onStop()
        if (!installing) {
            loadingStyle?.cancel()
            requested = null
        }
    }

    fun release() {
        if (released) return
        released = true
        removeCallbacks(readHill)
        removeCallbacks(cameraRests)
        hills.clear()
        pendingRouteFit = false
        lifecycle?.removeObserver(this)
        lifecycle = null
        context.applicationContext.unregisterComponentCallbacks(this)
        scope.cancel()
        stopMap()
        glass.release()
        replay.repaintMap = null
        replay.queue = null
        markers.map = null
        city?.release()
        levels.release()
        stations?.map = null
        stations?.trim()
        map = null
        style = null
        mapView.onDestroy()
        pictures.release()
    }

    private companion object {
        /** The engine draws every frame while the camera moves: this long without another look, and it rests. */
        const val CAMERA_RESTS_MS = 100L
    }
}
