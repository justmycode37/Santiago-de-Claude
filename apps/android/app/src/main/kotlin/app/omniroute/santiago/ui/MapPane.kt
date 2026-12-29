package app.omniroute.santiago.ui

import android.content.Context
import android.graphics.Color as AndroidColor
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.SwissFormat
import app.omniroute.santiago.api.SwissFormat.toLatLon
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Place
import kante.v1.Trip
import kante.v1.Vehicle
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import org.maplibre.geojson.LineString
import org.maplibre.geojson.Point

private const val SWISSTOPO_LIGHT_STYLE_URL =
    "https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json"

private const val SRC_ROUTE_RIDES = "santiago-route-rides"
private const val SRC_ROUTE_WALKS = "santiago-route-walks"
private const val SRC_STOPS = "santiago-stops"
private const val SRC_VEHICLES = "santiago-vehicles"
private const val SRC_PIN = "santiago-pin"

private const val LAYER_ROUTE_WALKS = "santiago-route-walks-layer"
private const val LAYER_ROUTE_RIDES = "santiago-route-rides-layer"
private const val LAYER_STOPS = "santiago-stops-layer"
private const val LAYER_VEHICLES = "santiago-vehicles-layer"
private const val LAYER_VEHICLE_LABELS = "santiago-vehicle-labels-layer"
private const val LAYER_PIN = "santiago-pin-layer"

internal data class MapOverlayData(
    val rideSegments: List<RouteSegment>,
    val walkSegments: List<RouteSegment>,
    val stops: List<StopMarker>,
    val vehicleMarkers: List<VehicleMarker>,
    val pin: LatLon?,
)

internal data class RouteSegment(
    val points: List<LatLon>,
    val hexColor: String,
    val rgb: Int,
)

internal data class StopMarker(
    val pos: LatLon,
    val name: String,
    val major: Boolean,
)

internal data class VehicleMarker(
    val pos: LatLon,
    val label: String,
    val hexColor: String,
    val rgb: Int,
)

/** Builds map overlay geometry from the active journey, trip, vehicles, and tapped pin. */
internal fun buildMapOverlay(
    journey: Journey?,
    trip: Trip?,
    vehicles: List<Vehicle>,
    tappedPlace: Place?,
    lineColors: LineColorCatalog,
): MapOverlayData {
    val rides = ArrayList<RouteSegment>()
    val walks = ArrayList<RouteSegment>()
    val stops = ArrayList<StopMarker>()

    if (trip != null) {
        val style = lineColors.styleFor(trip.line, trip.headsign)
        val hex = String.format("#%06X", style.backgroundRgb and 0xFFFFFF)
        val decoded =
            decodeFirstPolyline(trip.path, trip.geometry).ifEmpty {
                trip.callsList.mapNotNull { call ->
                    if (call.quay.hasPos()) call.quay.pos.toLatLon() else null
                }
            }
        if (decoded.size >= 2) {
            rides.add(RouteSegment(decoded, hex, style.backgroundRgb))
        }
        trip.callsList.forEachIndexed { idx, call ->
            if (call.quay.hasPos()) {
                val isEndpoint = idx == 0 || idx == trip.callsList.lastIndex
                stops.add(StopMarker(call.quay.pos.toLatLon(), call.quay.stationName, isEndpoint))
            }
        }
    } else if (journey != null) {
        for (leg in journey.legsList) {
            when (leg.kindCase) {
                Leg.KindCase.RIDE -> {
                    val ride = leg.ride
                    val style = lineColors.styleFor(ride.line, ride.headsign)
                    val hex = String.format("#%06X", style.backgroundRgb and 0xFFFFFF)
                    val calls = listOf(ride.from) + ride.intermediateList + listOf(ride.to)
                    val pts =
                        decodeFirstPolyline(ride.path, ride.geometry).ifEmpty {
                            calls.mapNotNull { c -> if (c.quay.hasPos()) c.quay.pos.toLatLon() else null }
                        }
                    if (pts.size >= 2) rides.add(RouteSegment(pts, hex, style.backgroundRgb))
                    calls.forEachIndexed { idx, call ->
                        if (call.quay.hasPos()) {
                            stops.add(
                                StopMarker(
                                    call.quay.pos.toLatLon(),
                                    call.quay.stationName,
                                    idx == 0 || idx == calls.lastIndex,
                                ),
                            )
                        }
                    }
                }
                Leg.KindCase.WALK -> {
                    val walk = leg.walk
                    val pts =
                        SwissFormat.decodePolyline(walk.geometry, precision = 7).ifEmpty {
                            buildList {
                                if (walk.from.hasPos()) add(walk.from.pos.toLatLon())
                                if (walk.to.hasPos()) add(walk.to.pos.toLatLon())
                            }
                        }
                    if (pts.size >= 2) {
                        walks.add(RouteSegment(pts, "#3E6B94", 0x3E6B94))
                    }
                }
                Leg.KindCase.KIND_NOT_SET,
                null -> Unit
            }
        }
    }

    val vehicleMarkers = vehicles.mapNotNull { vehicle ->
        val coord =
            when {
                vehicle.hasPoint() -> vehicle.point
                vehicle.hasFrom() -> vehicle.from
                else -> null
            } ?: return@mapNotNull null
        val style = lineColors.styleFor(vehicle.line, vehicle.headsign)
        VehicleMarker(
            pos = coord.toLatLon(),
            label = SwissFormat.displayLineName(vehicle.line),
            hexColor = String.format("#%06X", style.backgroundRgb and 0xFFFFFF),
            rgb = style.backgroundRgb,
        )
    }

    val pin = tappedPlace?.takeIf { it.hasPos() }?.pos?.toLatLon()
    return MapOverlayData(rides, walks, stops, vehicleMarkers, pin)
}

private fun decodeFirstPolyline(vararg encoded: String): List<LatLon> {
    for (candidate in encoded) {
        if (candidate.isNotEmpty()) {
            val pts = SwissFormat.decodePolyline(candidate, precision = 7)
            if (pts.size >= 2) return pts
        }
    }
    return emptyList()
}

private object MapLibreAvailability {
    @Volatile private var checked = false
    @Volatile private var available = false

    fun isAvailable(context: Context): Boolean {
        if (!checked) {
            synchronized(this) {
                if (!checked) {
                    available =
                        try {
                            MapLibre.getInstance(context.applicationContext)
                            true
                        } catch (_: Throwable) {
                            false
                        }
                    checked = true
                }
            }
        }
        return available
    }
}

/** Interactive MapLibre map with Swiss vector tiles, routes, live vehicles, and tap reverse-geocoding. */
@Composable
fun MapPane(
    journey: Journey?,
    trip: Trip?,
    vehicles: List<Vehicle>,
    tappedPlace: Place?,
    lineColors: LineColorCatalog,
    initialCenter: LatLon,
    initialZoom: Double,
    fitRouteNonce: Int,
    onMapTap: (LatLon) -> Unit,
    onBoundsChanged: (south: Double, west: Double, north: Double, east: Double, center: LatLon, zoom: Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val overlay =
        remember(journey, trip, vehicles, tappedPlace, lineColors) {
            buildMapOverlay(journey, trip, vehicles, tappedPlace, lineColors)
        }

    if (!MapLibreAvailability.isAvailable(context)) {
        FallbackCanvasMap(
            overlay = overlay,
            center = initialCenter,
            onTap = onMapTap,
            modifier = modifier,
        )
        return
    }

    val lifecycleOwner = LocalLifecycleOwner.current
    val currentOnTap by rememberUpdatedState(onMapTap)
    val currentOnBounds by rememberUpdatedState(onBoundsChanged)
    var mapLibreMap by remember { mutableStateOf<MapLibreMap?>(null) }
    var activeStyle by remember { mutableStateOf<Style?>(null) }

    val mapView = remember(context) { MapView(context).apply { onCreate(null) } }
    var destroyed by remember(mapView) { mutableStateOf(false) }
    var clickListener by remember(mapView) { mutableStateOf<MapLibreMap.OnMapClickListener?>(null) }
    var idleListener by remember(mapView) { mutableStateOf<MapLibreMap.OnCameraIdleListener?>(null) }

    fun destroyMap() {
        if (destroyed) return
        destroyed = true
        mapLibreMap?.let { map ->
            clickListener?.let(map::removeOnMapClickListener)
            idleListener?.let(map::removeOnCameraIdleListener)
        }
        clickListener = null
        idleListener = null
        mapLibreMap = null
        activeStyle = null
        mapView.onStop()
        mapView.onDestroy()
    }

    DisposableEffect(lifecycleOwner, mapView) {
        val observer = LifecycleEventObserver { _, event ->
            if (destroyed) return@LifecycleEventObserver
            when (event) {
                Lifecycle.Event.ON_START -> mapView.onStart()
                Lifecycle.Event.ON_RESUME -> mapView.onResume()
                Lifecycle.Event.ON_PAUSE -> mapView.onPause()
                Lifecycle.Event.ON_STOP -> mapView.onStop()
                Lifecycle.Event.ON_DESTROY -> destroyMap()
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            destroyMap()
        }
    }

    AndroidView(
        modifier = modifier.fillMaxSize(),
        factory = {
            mapView.getMapAsync { map ->
                if (destroyed) return@getMapAsync
                mapLibreMap = map
                map.uiSettings.isCompassEnabled = true
                map.uiSettings.isAttributionEnabled = true
                map.uiSettings.isLogoEnabled = false
                map.cameraPosition =
                    CameraPosition.Builder()
                        .target(LatLng(initialCenter.lat, initialCenter.lon))
                        .zoom(initialZoom)
                        .build()

                val onClick = MapLibreMap.OnMapClickListener { latLng ->
                    if (!destroyed) currentOnTap(LatLon(latLng.latitude, latLng.longitude))
                    true
                }
                val onIdle = MapLibreMap.OnCameraIdleListener {
                    if (destroyed) return@OnCameraIdleListener
                    val region = map.projection.visibleRegion.latLngBounds
                    val cam = map.cameraPosition
                    val target = cam.target ?: LatLng(initialCenter.lat, initialCenter.lon)
                    currentOnBounds(
                        region.latitudeSouth,
                        region.longitudeWest,
                        region.latitudeNorth,
                        region.longitudeEast,
                        LatLon(target.latitude, target.longitude),
                        cam.zoom,
                    )
                }
                clickListener = onClick
                idleListener = onIdle
                map.addOnMapClickListener(onClick)
                map.addOnCameraIdleListener(onIdle)

                map.setStyle(Style.Builder().fromUri(SWISSTOPO_LIGHT_STYLE_URL)) { style ->
                    if (destroyed) return@setStyle
                    installOverlayLayers(style)
                    activeStyle = style
                    applyOverlayData(style, overlay)
                }
            }
            mapView
        },
    )

    LaunchedEffect(activeStyle, overlay) {
        val style = activeStyle ?: return@LaunchedEffect
        if (style.isFullyLoaded) {
            applyOverlayData(style, overlay)
        }
    }

    LaunchedEffect(mapLibreMap, fitRouteNonce) {
        val map = mapLibreMap ?: return@LaunchedEffect
        if (fitRouteNonce == 0) return@LaunchedEffect
        val allPoints = buildList {
            overlay.rideSegments.forEach { addAll(it.points) }
            overlay.walkSegments.forEach { addAll(it.points) }
            overlay.stops.forEach { add(it.pos) }
        }
        if (allPoints.size >= 2) {
            val bounds = LatLngBounds.Builder().apply { allPoints.forEach { include(LatLng(it.lat, it.lon)) } }.build()
            map.animateCamera(CameraUpdateFactory.newLatLngBounds(bounds, 72, 120, 72, 420), 450)
        } else if (allPoints.size == 1) {
            val only = allPoints.first()
            map.animateCamera(
                CameraUpdateFactory.newLatLngZoom(LatLng(only.lat, only.lon), 14.0),
                350,
            )
        }
    }
}

private fun installOverlayLayers(style: Style) {
    listOf(SRC_ROUTE_WALKS, SRC_ROUTE_RIDES, SRC_STOPS, SRC_VEHICLES, SRC_PIN).forEach { id ->
        if (style.getSource(id) == null) style.addSource(GeoJsonSource(id))
    }

    if (style.getLayer(LAYER_ROUTE_WALKS) == null) {
        style.addLayer(
            LineLayer(LAYER_ROUTE_WALKS, SRC_ROUTE_WALKS)
                .withProperties(
                    PropertyFactory.lineColor("#3E6B94"),
                    PropertyFactory.lineWidth(3.5f),
                    PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
                    PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
                    PropertyFactory.lineDasharray(arrayOf(1.5f, 1.5f)),
                ),
        )
    }
    if (style.getLayer(LAYER_ROUTE_RIDES) == null) {
        style.addLayer(
            LineLayer(LAYER_ROUTE_RIDES, SRC_ROUTE_RIDES)
                .withProperties(
                    PropertyFactory.lineColor(Expression.get("color")),
                    PropertyFactory.lineWidth(5.0f),
                    PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
                    PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
                ),
        )
    }
    if (style.getLayer(LAYER_STOPS) == null) {
        style.addLayer(
            CircleLayer(LAYER_STOPS, SRC_STOPS)
                .withProperties(
                    PropertyFactory.circleRadius(
                        Expression.switchCase(
                            Expression.get("major"),
                            Expression.literal(6.0f),
                            Expression.literal(3.5f),
                        ),
                    ),
                    PropertyFactory.circleColor(AndroidColor.WHITE),
                    PropertyFactory.circleStrokeWidth(2.2f),
                    PropertyFactory.circleStrokeColor("#15181E"),
                ),
        )
    }
    if (style.getLayer(LAYER_VEHICLES) == null) {
        style.addLayer(
            CircleLayer(LAYER_VEHICLES, SRC_VEHICLES)
                .withProperties(
                    PropertyFactory.circleRadius(8.0f),
                    PropertyFactory.circleColor(Expression.get("color")),
                    PropertyFactory.circleStrokeWidth(1.5f),
                    PropertyFactory.circleStrokeColor(AndroidColor.WHITE),
                ),
        )
    }
    if (style.getLayer(LAYER_VEHICLE_LABELS) == null) {
        style.addLayer(
            SymbolLayer(LAYER_VEHICLE_LABELS, SRC_VEHICLES)
                .withProperties(
                    PropertyFactory.textField(Expression.get("label")),
                    PropertyFactory.textFont(arrayOf("Frutiger Neue Condensed Bold")),
                    PropertyFactory.textSize(9.5f),
                    PropertyFactory.textColor(AndroidColor.WHITE),
                    PropertyFactory.textAllowOverlap(true),
                ),
        )
    }
    if (style.getLayer(LAYER_PIN) == null) {
        style.addLayer(
            CircleLayer(LAYER_PIN, SRC_PIN)
                .withProperties(
                    PropertyFactory.circleRadius(8.0f),
                    PropertyFactory.circleColor("#D61F26"),
                    PropertyFactory.circleStrokeWidth(2.5f),
                    PropertyFactory.circleStrokeColor(AndroidColor.WHITE),
                ),
        )
    }
}

private fun applyOverlayData(style: Style, overlay: MapOverlayData) {
    style
        .getSourceAs<GeoJsonSource>(SRC_ROUTE_RIDES)
        ?.setGeoJson(
            FeatureCollection.fromFeatures(
                overlay.rideSegments.map { seg ->
                    Feature.fromGeometry(
                            LineString.fromLngLats(seg.points.map { Point.fromLngLat(it.lon, it.lat) }),
                        )
                        .apply { addStringProperty("color", seg.hexColor) }
                },
            ),
        )
    style
        .getSourceAs<GeoJsonSource>(SRC_ROUTE_WALKS)
        ?.setGeoJson(
            FeatureCollection.fromFeatures(
                overlay.walkSegments.map { seg ->
                    Feature.fromGeometry(
                        LineString.fromLngLats(seg.points.map { Point.fromLngLat(it.lon, it.lat) }),
                    )
                },
            ),
        )
    style
        .getSourceAs<GeoJsonSource>(SRC_STOPS)
        ?.setGeoJson(
            FeatureCollection.fromFeatures(
                overlay.stops.map { stop ->
                    Feature.fromGeometry(Point.fromLngLat(stop.pos.lon, stop.pos.lat)).apply {
                        addBooleanProperty("major", stop.major)
                        addStringProperty("name", stop.name)
                    }
                },
            ),
        )
    style
        .getSourceAs<GeoJsonSource>(SRC_VEHICLES)
        ?.setGeoJson(
            FeatureCollection.fromFeatures(
                overlay.vehicleMarkers.map { v ->
                    Feature.fromGeometry(Point.fromLngLat(v.pos.lon, v.pos.lat)).apply {
                        addStringProperty("color", v.hexColor)
                        addStringProperty("label", v.label)
                    }
                },
            ),
        )
    val pinFeatures =
        if (overlay.pin != null) {
            listOf(Feature.fromGeometry(Point.fromLngLat(overlay.pin.lon, overlay.pin.lat)))
        } else {
            emptyList()
        }
    style.getSourceAs<GeoJsonSource>(SRC_PIN)?.setGeoJson(FeatureCollection.fromFeatures(pinFeatures))
}

/** Lightweight Canvas map preview used when MapLibre native libraries are not loaded (JVM tests). */
@Composable
private fun FallbackCanvasMap(
    overlay: MapOverlayData,
    center: LatLon,
    onTap: (LatLon) -> Unit,
    modifier: Modifier = Modifier,
) {
    val bgColor = MaterialTheme.colorScheme.surfaceVariant
    val gridColor = MaterialTheme.colorScheme.outlineVariant

    Box(
        modifier =
            modifier.fillMaxSize().background(bgColor).pointerInput(center) {
                detectTapGestures { offset ->
                    val normX = (offset.x / size.width.coerceAtLeast(1)) - 0.5
                    val normY = 0.5 - (offset.y / size.height.coerceAtLeast(1))
                    onTap(LatLon(center.lat + normY * 0.2, center.lon + normX * 0.3))
                }
            },
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val step = 64f
            var x = 0f
            while (x < size.width) {
                drawLine(gridColor, Offset(x, 0f), Offset(x, size.height), strokeWidth = 1f)
                x += step
            }
            var y = 0f
            while (y < size.height) {
                drawLine(gridColor, Offset(0f, y), Offset(size.width, y), strokeWidth = 1f)
                y += step
            }

            val allPoints = buildList {
                overlay.rideSegments.forEach { addAll(it.points) }
                overlay.walkSegments.forEach { addAll(it.points) }
                overlay.stops.forEach { add(it.pos) }
                overlay.vehicleMarkers.forEach { add(it.pos) }
                overlay.pin?.let { add(it) }
            }
            if (allPoints.isEmpty()) return@Canvas

            val minLat = allPoints.minOf { it.lat }
            val maxLat = allPoints.maxOf { it.lat }
            val minLon = allPoints.minOf { it.lon }
            val maxLon = allPoints.maxOf { it.lon }
            val latSpan = (maxLat - minLat).coerceAtLeast(0.01)
            val lonSpan = (maxLon - minLon).coerceAtLeast(0.01)
            val padX = size.width * 0.14f
            val padTop = size.height * 0.12f
            val padBottom = size.height * 0.48f
            val drawW = (size.width - padX * 2f).coerceAtLeast(1f)
            val drawH = (size.height - padTop - padBottom).coerceAtLeast(1f)

            fun project(pt: LatLon): Offset {
                val px = padX + (((pt.lon - minLon) / lonSpan).toFloat() * drawW)
                val py = padTop + ((1.0 - ((pt.lat - minLat) / latSpan)).toFloat() * drawH)
                return Offset(px, py)
            }

            val dash = PathEffect.dashPathEffect(floatArrayOf(12f, 10f))
            for (walk in overlay.walkSegments) {
                val path = Path()
                walk.points.forEachIndexed { i, pt ->
                    val p = project(pt)
                    if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
                }
                drawPath(
                    path = path,
                    color = SantiagoColors.WalkBlue,
                    style = Stroke(width = 6f, cap = StrokeCap.Round, pathEffect = dash),
                )
            }

            for (ride in overlay.rideSegments) {
                val path = Path()
                ride.points.forEachIndexed { i, pt ->
                    val p = project(pt)
                    if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
                }
                drawPath(
                    path = path,
                    color = Color(0xFF000000.toInt() or ride.rgb),
                    style = Stroke(width = 10f, cap = StrokeCap.Round),
                )
            }

            for (stop in overlay.stops) {
                val p = project(stop.pos)
                drawCircle(
                    color = Color.White,
                    radius = if (stop.major) 10f else 6f,
                    center = p,
                )
                drawCircle(
                    color = Color(0xFF15181E),
                    radius = if (stop.major) 10f else 6f,
                    center = p,
                    style = Stroke(width = 3f),
                )
            }

            for (v in overlay.vehicleMarkers) {
                val p = project(v.pos)
                drawCircle(color = Color(0xFF000000.toInt() or v.rgb), radius = 10f, center = p)
            }

            overlay.pin?.let { pin ->
                val p = project(pin)
                drawCircle(color = SantiagoColors.SwissRed, radius = 12f, center = p)
            }
        }
        Text(
            text = "Map",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.align(Alignment.TopStart).padding(12.dp),
        )
    }
}
