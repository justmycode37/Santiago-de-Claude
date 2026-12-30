package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.PointF
import android.graphics.Rect
import android.graphics.RectF
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.levels.ActiveLevelFilter
import app.omniroute.santiago.tracking.Follow
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.maps.MapLibreMap

private const val PAN_RESELECT_COALESCE_MS = 80L
/** A sheet that leaves no more of the map free than this (the status bar and a little) hides everything that moves. */
private const val HIDDEN_STRIP_DP = 72f
/** The map shows through beside the round corners of a sheet, this far down. */
private const val SHEET_CORNER_DP = 28f
/**
 * How far a vehicle's badge reaches beyond its own place, without and with the headsign above it (three lines at most).
 */
private const val BADGE_REACH_DP = 48f
private const val HEADSIGN_REACH_DP = 96f
/** On a tilted map the far edge of the screen is that much farther away for the same reach. */
private const val TILTED_REACH = 2.5
/** In battery saver vehicles move ten times a second at most. */
private const val SAVER_STEP_MS = 100L

/**
 * Zero-allocation cache of MapLibre's visible geographic bounds for a stationary camera and viewport. Invalidates
 * automatically whenever target, zoom, bearing, tilt, camera padding, or view size changes, or explicitly on camera
 * move / resize / insets / style / detach events.
 */
internal class VisibleBoundsCache {
    private var valid = false
    private var lat = Double.NaN
    private var lon = Double.NaN
    private var zoom = Double.NaN
    private var bearing = Double.NaN
    private var tilt = Double.NaN
    private var hasPadding = false
    private var pad0 = 0.0
    private var pad1 = 0.0
    private var pad2 = 0.0
    private var pad3 = 0.0
    private var width = 0
    private var height = 0
    private var cached: BBox? = null

    internal val hasCached: Boolean
        get() = valid

    fun invalidate() {
        valid = false
        cached = null
    }

    private fun matches(
        lat: Double,
        lon: Double,
        zoom: Double,
        bearing: Double,
        tilt: Double,
        padding: DoubleArray?,
        width: Int,
        height: Int,
    ): Boolean {
        if (!valid || this.width != width || this.height != height) return false
        if (this.lat != lat || this.lon != lon || this.zoom != zoom || this.bearing != bearing || this.tilt != tilt)
            return false
        val padded = padding != null && padding.size >= 4
        if (hasPadding != padded) return false
        if (!padded) return true
        return pad0 == padding[0] && pad1 == padding[1] && pad2 == padding[2] && pad3 == padding[3]
    }

    fun get(
        lat: Double,
        lon: Double,
        zoom: Double,
        bearing: Double,
        tilt: Double,
        padding: DoubleArray?,
        width: Int,
        height: Int,
    ): BBox? {
        if (width <= 0 || height <= 0) {
            invalidate()
            return null
        }
        return if (matches(lat, lon, zoom, bearing, tilt, padding, width, height)) cached else null
    }

    fun prime(
        lat: Double,
        lon: Double,
        zoom: Double,
        bearing: Double,
        tilt: Double,
        padding: DoubleArray?,
        width: Int,
        height: Int,
        box: BBox?,
    ) {
        val padded = padding != null && padding.size >= 4
        if (
            box == null ||
                width <= 0 ||
                height <= 0 ||
                !lat.isFinite() ||
                !lon.isFinite() ||
                !zoom.isFinite() ||
                !bearing.isFinite() ||
                !tilt.isFinite() ||
                (padded &&
                    (!padding[0].isFinite() ||
                        !padding[1].isFinite() ||
                        !padding[2].isFinite() ||
                        !padding[3].isFinite()))
        ) {
            invalidate()
            return
        }
        this.lat = lat
        this.lon = lon
        this.zoom = zoom
        this.bearing = bearing
        this.tilt = tilt
        hasPadding = padded
        if (padded) {
            pad0 = padding[0]
            pad1 = padding[1]
            pad2 = padding[2]
            pad3 = padding[3]
        } else {
            pad0 = 0.0
            pad1 = 0.0
            pad2 = 0.0
            pad3 = 0.0
        }
        this.width = width
        this.height = height
        cached = box
        valid = true
    }
}

/** Adapts the local feed, platform and terrain samples, accessibility and display timing to the Rust map. */
internal class MapMarkers(
    context: Context,
    private val scope: CoroutineScope,
    private val work: CoroutineDispatcher = Dispatchers.Default,
    private val clockMs: () -> Long = SystemClock::elapsedRealtime,
    private val engineClockS: () -> Double = EngineClock::engineNow,
    private val platforms: suspend (Context) -> Platforms? = ::platformIndex,
    /** Hands a channel of the Rust map its next snapshot, as JSON. */
    private val update: (String, String) -> Unit = { _, _ -> },
    /** What a channel of the Rust map has at a place in pixels, as JSON; at (-1, -1): all of it. */
    private val hit: (String, Float, Float) -> String? = { _, _, _ -> null },
) : View(context) {
    var map: MapLibreMap? = null
        set(value) {
            if (field === value) return
            val detachedMap = field != null && value == null
            field = value
            visibleBoundsCache.invalidate()
            if (detachedMap) {
                release()
            } else if (value != null) {
                released = false
                vehicleDirty = true
                followDirty = true
                val frame = data
                val target = value.cameraPosition.target
                if (frame != null && target != null) {
                    checkPanReselect(frame, target.latitude, target.longitude)
                }
                if (running) stepAndPushNow(forceVehicles = true, forceFollow = true)
            }
        }

    var tunnels: TunnelNetwork? = null
        set(value) {
            if (field === value) return
            field = value
            vehicleDirty = true
            if (running) stepAndPushNow(forceVehicles = true, forceFollow = false)
        }

    var levelFilter: ActiveLevelFilter? = null
        set(value) {
            if (field == value) return
            field = value
            vehicleDirty = true
            if (running) stepAndPushNow(forceVehicles = true, forceFollow = false)
        }

    var running = false
        set(value) {
            if (field == value) return
            field = value
            if (value) {
                vehicleDirty = true
                followDirty = true
                stepAndPushNow(forceVehicles = true, forceFollow = true)
            } else {
                cancelPendingPanCallback()
                cancelPendingTick()
            }
        }

    private val dp = resources.displayMetrics.density

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setWillNotDraw(true)
    }

    private var data: MapFrame? = null
    private var published: String? = null
    private var publishedFollow: String? = null
    private var released = false
    private var buildGeneration = 0L
    private var nextAnswerSeq = 0L
    private var continuityState = FleetContinuitySnapshot.OFF
    private var lastScheduledScope: FleetScope = FleetScope.Off
    private var pendingMaxEngineTime: Int? = null
    private val pendingAnswers = ArrayDeque<PendingAnswer>(4)
    private var pendingReselect = false
    private var panReselectPosted = false
    private var lastPanBuildAtMs = Long.MIN_VALUE
    private var scheduledTickUptimeMs = Long.MIN_VALUE
    private val mainHandler = Handler(Looper.getMainLooper())
    private val fleetLayout = FleetLayout()
    private var fleet = VehicleDrawing(emptyList(), 0, fleetLayout)
    private var motionCache: Map<VehicleKey, CachedMotion> = emptyMap()
    private var fleetEntries: List<FleetEntryMeta> = emptyList()
    private var activeFleetKeys: Set<VehicleKey> = emptySet()
    private var fleetReceived = 0L
    private var tripReceived = 0L
    private var lastSelectLat = Double.NaN
    private var lastSelectLon = Double.NaN
    private var load: Job? = null
    private val visibleBoundsCache = VisibleBoundsCache()
    private var currentHeading: Float? = null
    private var vehicleDirty = true
    private var followDirty = true
    private var lastVehicleStepAtMs = Long.MIN_VALUE
    private var nextVehicleStepAtMs = Long.MIN_VALUE
    /** Between the camera's coming to rest and its next move: until then nothing outside the screen can be seen. */
    internal var cameraRests = false
    private var openBoundsOf: BBox? = null
    private var openBoundsSheet = 0f
    private var openBounds: BBox? = null
    private var lastEffectiveReducedMotion: Boolean? = null
    private val power = context.getSystemService(PowerManager::class.java)
    private var saver = false
    private var lastZoom = 15.0
    private var lastTilt = 0.0

    internal var viewportCenterOverride: Pair<Double, Double>? = null
    internal val activeDrawing: VehicleDrawing
        get() = fleet

    internal val activeKeysSnapshot: Set<VehicleKey>
        get() = activeFleetKeys

    internal val cachedMotionCount: Int
        get() = motionCache.size

    internal val currentVehicleScene: JSONObject
        get() = JSONObject(fleet.picture)

    internal var currentFollowScene: RenderedFollowMarkers? = null
        private set

    internal var vehicleStepsForTest: Int = 0
        private set

    internal var followStepsForTest: Int = 0
        private set

    internal var visibleBoundsComputesForTest: Int = 0
        private set

    internal var skippedVehiclePublishesForTest: Int = 0
        private set

    internal val hasCachedVisibleBoundsForTest: Boolean
        get() = visibleBoundsCache.hasCached

    private data class PendingAnswer(
        val seq: Long,
        val scope: FleetScope,
        val vehicles: List<Vehicle>,
        val vehicleTime: Int?,
        val receivedAt: Long,
        val enqueuedAtMs: Long,
    )

    private data class FleetEntryMeta(
        val key: VehicleKey,
        val receivedAt: Long,
        val sourceTrip: Trip?,
    )

    private data class CachedMotion(
        val vehicle: Vehicle,
        val engineTime: Int?,
        val selected: Boolean,
        val sourceTrip: Trip?,
        val receivedAt: Long,
        val details: PlatformDetails?,
        val motion: VehicleMotion,
    )

    private class FleetBuildResult(
        val nextContinuity: FleetContinuitySnapshot,
        val drawing: VehicleDrawing?,
        val nextCache: Map<VehicleKey, CachedMotion>,
        val entries: List<FleetEntryMeta>,
    )

    private val panReselectRunnable = Runnable {
        panReselectPosted = false
        if (released || !scope.isActive) return@Runnable
        val frame = data ?: return@Runnable
        if (scopeOf(frame) == FleetScope.Off) return@Runnable
        val (centerLat, centerLon) = viewportCenter(frame)
        if (lastSelectLat.isFinite() && lastSelectLon.isFinite()) {
            val dx = (centerLon - lastSelectLon) * cos(Math.toRadians(centerLat))
            val movedM = METRES_PER_DEG * hypot(dx, centerLat - lastSelectLat)
            if (movedM <= PAN_RESELECT_METRES) return@Runnable
        }
        lastPanBuildAtMs = clockMs()
        pendingReselect = true
        ensureBuildLoopRunning()
    }

    private val followMarkers = FollowMarkerController()
    private val ownOnMap =
        OwnOnMap(Follow.own, fleetLayout) { followMarkers.sample(clockMs()).gpsCoord }.apply { start() }
    private var latestFollowVehicleSpec: FollowVehicleSpec? = null
    private var latestFollowVehicleInteractive = false
    private val scratchFollowBounds = RectF()
    private var exposedVehicleLabel: String? = null
    private var focusedVirtualId: Int = AccessibilityNodeProvider.HOST_VIEW_ID
    private var hoveredVirtualId: Int = AccessibilityNodeProvider.HOST_VIEW_ID
    private val locationOnScreen = IntArray(2)
    private val accessibilityProvider by lazy(LazyThreadSafetyMode.NONE) { FollowAccessibilityProvider() }

    fun styleChanged() {
        visibleBoundsCache.invalidate()
        vehicleDirty = true
        followDirty = true
        if (data?.covered == true) {
            cancelPendingTick()
        } else {
            stepAndPushNow(forceVehicles = true, forceFollow = true)
        }
    }

    /** The camera moved: invalidate cached visible bounds and, where this View draws markers itself, follow. */
    fun onCameraMove() {
        visibleBoundsCache.invalidate()
        if (cameraRests) {
            // What moved unseen outside the screen takes its place now, before the camera gets there.
            cameraRests = false
            nextVehicleStepAtMs = Long.MIN_VALUE
            scheduleNextTick(0L)
        }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        visibleBoundsCache.invalidate()
        vehicleDirty = true
        if (!released && running && w > 0 && h > 0 && data != null) {
            stepAndPushNow(forceVehicles = true, forceFollow = false)
        }
    }

    /** Once the camera settles: reselect the fleet for a far pan and refresh the visible vehicles. */
    fun onCameraIdle(controller: MapLibreMap, visibleBounds: BBox? = null) {
        if (released) return
        cameraRests = true
        val position = controller.cameraPosition
        val target = position.target
        if (visibleBounds != null && target != null && width > 0 && height > 0) {
            visibleBoundsCache.prime(
                lat = target.latitude,
                lon = target.longitude,
                zoom = position.zoom,
                bearing = position.bearing,
                tilt = position.tilt,
                padding = position.padding,
                width = width,
                height = height,
                box = visibleBounds,
            )
        } else {
            visibleBoundsCache.invalidate()
        }
        val frame = data ?: return
        if (target != null) {
            checkPanReselect(frame, target.latitude, target.longitude)
        }
        vehicleDirty = true
        followDirty = true
        if (running) stepAndPushNow(forceVehicles = true, forceFollow = true)
    }

    private fun effectiveReducedMotion(frame: MapFrame): Boolean =
        frame.reducedMotion || !ValueAnimator.areAnimatorsEnabled()

    private fun placesInFocusOf(frame: MapFrame): Boolean =
        frame.searchPins && (frame.places.isNotEmpty() || frame.selectedPlace != null)

    private fun isEntryExpired(entry: FleetEntryMeta, nowMs: Long, engineNowS: Double): Boolean =
        if (entry.sourceTrip != null) {
            isTripSubstituteExpired(entry.sourceTrip, entry.receivedAt, nowMs, engineNowS)
        } else {
            nowMs - entry.receivedAt >= VEHICLE_EXPIRE_MS
        }

    private fun refreshActiveFleetKeys(nowMs: Long, engineNowS: Double = engineClockS()): Boolean {
        if (fleetEntries.isEmpty()) {
            if (activeFleetKeys.isEmpty()) return false
            activeFleetKeys = emptySet()
            return true
        }
        var expiredAny = false
        for (entry in fleetEntries) {
            if (entry.key in activeFleetKeys && isEntryExpired(entry, nowMs, engineNowS)) {
                expiredAny = true
                break
            }
        }
        if (!expiredAny) return false
        val remaining = HashSet<VehicleKey>(fleetEntries.size)
        for (entry in fleetEntries) {
            if (!isEntryExpired(entry, nowMs, engineNowS)) remaining.add(entry.key)
        }
        activeFleetKeys = remaining
        return true
    }

    private fun bindFollowMarkers(frame: MapFrame, nowMs: Long): Boolean =
        followMarkers.bind(
            follow = frame.follow,
            userLocation = frame.userLocation,
            heading = currentHeading,
            accuracy = frame.accuracy,
            drawnFleetKeys = activeFleetKeys,
            reducedMotion = effectiveReducedMotion(frame),
            text = frame.followText,
            nowMs = nowMs,
        )

    private fun scopeOf(frame: MapFrame): FleetScope {
        val overlay = frame.overlay
        if (overlay?.line != null) {
            val lineKey = frame.explorer?.line?.line?.explorerKey ?: "overlay:${overlay.session}"
            return FleetScope.Line(lineKey)
        }
        if (frame.hiking || (frame.vehicles.isEmpty() && frame.vehicleTime == null)) {
            return FleetScope.Off
        }
        return FleetScope.Map
    }

    private fun journeyKeysOf(frame: MapFrame): Set<VehicleKey> {
        if (frame.overlay != null) return emptySet()
        val legs = frame.route.journey?.legsList ?: return emptySet()
        if (legs.isEmpty()) return emptySet()
        val keys = HashSet<VehicleKey>(4)
        for (leg in legs) {
            if (leg.hasRide() && leg.ride.tripId.isNotBlank()) keys.add(leg.ride.key)
        }
        return keys
    }

    private fun viewportCenter(frame: MapFrame): Pair<Double, Double> {
        viewportCenterOverride?.let { (lat, lon) ->
            if (lat.isFinite() && lon.isFinite()) return lat to lon
        }
        val target = map?.cameraPosition?.target
        if (target != null && target.latitude.isFinite() && target.longitude.isFinite()) {
            return target.latitude to target.longitude
        }
        val fallback =
            frame.camera?.target?.takeIf { it.usable() }
                ?: frame.overlay?.focus?.vehicle?.location
                ?: frame.userLocation?.takeIf { it.usable() }
                ?: frame.origin?.pos?.takeIf { it.usable() }
        if (fallback != null) return fallback.lat to fallback.lon
        val first = frame.vehicles.firstOrNull { it.usableOnMap() }
        if (first != null) {
            val scratch = DoubleArray(2)
            first.approxLatLon(null, scratch)
            return scratch[0] to scratch[1]
        }
        return 46.9480 to 7.4474
    }

    private val tickRunnable = Runnable {
        scheduledTickUptimeMs = Long.MIN_VALUE
        if (!released && running) stepAndPushNow(forceVehicles = false, forceFollow = false)
    }

    private fun cancelPendingTick() {
        if (scheduledTickUptimeMs != Long.MIN_VALUE) {
            mainHandler.removeCallbacks(tickRunnable)
            scheduledTickUptimeMs = Long.MIN_VALUE
        }
    }

    private fun scheduleNextTick(delayMs: Long) {
        if (delayMs < 0L || !running || released) {
            cancelPendingTick()
            return
        }
        val nowUptime = SystemClock.uptimeMillis()
        val targetUptime = nowUptime + delayMs
        if (scheduledTickUptimeMs != Long.MIN_VALUE) {
            if (scheduledTickUptimeMs in nowUptime..(targetUptime + 8L)) return
            mainHandler.removeCallbacks(tickRunnable)
        }
        scheduledTickUptimeMs = targetUptime
        mainHandler.postDelayed(tickRunnable, delayMs)
    }

    private fun cancelPendingPanCallback() {
        if (panReselectPosted) {
            mainHandler.removeCallbacks(panReselectRunnable)
            panReselectPosted = false
        }
    }

    private fun checkPanReselect(frame: MapFrame, targetLat: Double, targetLon: Double) {
        if (released || !targetLat.isFinite() || !targetLon.isFinite()) return
        if (scopeOf(frame) == FleetScope.Off) return
        val sourceCount = max(frame.vehicles.size, continuityState.lastAnswerVehicles.size)
        if (sourceCount < FLEET_MAX_VEHICLES) return
        if (!lastSelectLat.isFinite() || !lastSelectLon.isFinite()) return
        val dx = (targetLon - lastSelectLon) * cos(Math.toRadians(targetLat))
        val movedM = METRES_PER_DEG * hypot(dx, targetLat - lastSelectLat)
        if (movedM > PAN_RESELECT_METRES) {
            requestPanReselect()
        }
    }

    private fun requestPanReselect() {
        if (released || !scope.isActive) return
        val now = clockMs()
        val waitMs =
            if (lastPanBuildAtMs == Long.MIN_VALUE) {
                0L
            } else {
                (lastPanBuildAtMs + PAN_RESELECT_COALESCE_MS - now).coerceAtLeast(0L)
            }
        if (load?.isActive == true && waitMs == 0L) {
            lastPanBuildAtMs = now
            pendingReselect = true
            return
        }
        if (panReselectPosted) return
        panReselectPosted = true
        if (waitMs > 0L) {
            mainHandler.postDelayed(panReselectRunnable, waitMs)
        } else {
            mainHandler.post(panReselectRunnable)
        }
    }

    private fun clearFleetImmediately(received: Long): Boolean {
        buildGeneration++
        cancelPendingPanCallback()
        pendingAnswers.clear()
        pendingReselect = false
        pendingMaxEngineTime = null
        load?.cancel()
        load = null
        val hadFleet =
            fleet.vehicleCount > 0 ||
                fleetEntries.isNotEmpty() ||
                activeFleetKeys.isNotEmpty() ||
                continuityState != FleetContinuitySnapshot.OFF
        continuityState = FleetContinuitySnapshot.OFF
        fleetLayout.clear()
        motionCache = emptyMap()
        fleet = VehicleDrawing(emptyList(), received, fleetLayout)
        fleetEntries = emptyList()
        activeFleetKeys = emptySet()
        lastSelectLat = Double.NaN
        lastSelectLon = Double.NaN
        vehicleDirty = true
        nextVehicleStepAtMs = Long.MAX_VALUE
        lastVehicleStepAtMs = Long.MIN_VALUE
        return hadFleet
    }

    private fun enqueueFleetUpdate(
        frame: MapFrame,
        nextScope: FleetScope,
        newAnswer: Boolean,
        nowMs: Long,
    ) {
        cancelPendingPanCallback()
        if (newAnswer && nextScope != FleetScope.Off) {
            val refTime = pendingMaxEngineTime ?: continuityState.takeIf { it.scope == nextScope }?.lastEngineTime
            val vt = frame.vehicleTime
            val outOfOrder = refTime != null && refTime != 0 && vt != null && vt != 0 && vt.toUInt() < refTime.toUInt()
            if (!outOfOrder) {
                if (vt != null && vt != 0) pendingMaxEngineTime = vt
                if (pendingAnswers.size >= FLEET_MISS_GRACE + 1) pendingAnswers.removeFirst()
                pendingAnswers.addLast(
                    PendingAnswer(
                        seq = ++nextAnswerSeq,
                        scope = nextScope,
                        vehicles = frame.vehicles,
                        vehicleTime = vt,
                        receivedAt = fleetReceived,
                        enqueuedAtMs = nowMs,
                    ),
                )
            } else {
                pendingReselect = true
            }
        } else {
            pendingReselect = true
        }
        ensureBuildLoopRunning()
    }

    private fun ensureBuildLoopRunning() {
        if (released || !scope.isActive) return
        if (load?.isActive == true) return
        if (pendingAnswers.isEmpty() && !pendingReselect) return
        val gen = buildGeneration
        load = scope.launch {
            runBuildLoop(gen)
        }
    }

    private suspend fun runBuildLoop(gen: Long) {
        while (!released && gen == buildGeneration && scope.isActive) {
            val frame = data ?: break
            val hasAnswers = pendingAnswers.isNotEmpty()
            if (!hasAnswers && !pendingReselect) break

            val answersSnapshot = if (hasAnswers) ArrayList(pendingAnswers) else emptyList()
            val lastTakenSeq = answersSnapshot.lastOrNull()?.seq ?: -1L
            pendingReselect = false

            val nextScope = scopeOf(frame)
            val overlay = frame.overlay
            val (centerLat, centerLon) = viewportCenter(frame)
            lastSelectLat = centerLat
            lastSelectLon = centerLon
            val requestNowMs = clockMs()
            val requestFleetReceived = fleetReceived
            val requestTripReceived = tripReceived
            val requestRouteTrip = frame.route.trip.takeIf { overlay == null }
            val requestJourneyKeys = journeyKeysOf(frame)
            val knownSnapshot = fleetLayout.snapshotKnown()
            val baseContinuity = continuityState
            val prevCache = motionCache
            val appContext = context.applicationContext

            val result =
                withContext(work) {
                    buildFleetOffMain(
                        baseContinuity = baseContinuity,
                        answers = answersSnapshot,
                        nextScope = nextScope,
                        vehicles = frame.vehicles,
                        vehicleTime = frame.vehicleTime,
                        receivedAt = requestFleetReceived,
                        nowMs = requestNowMs,
                        centerLat = centerLat,
                        centerLon = centerLon,
                        overlayKey = overlay?.key,
                        overlayFocus = overlay?.focus,
                        routeTrip = requestRouteTrip,
                        tripReceivedAt = requestTripReceived,
                        journeyKeys = requestJourneyKeys,
                        knownSnapshot = knownSnapshot,
                        prevCache = prevCache,
                        appContext = appContext,
                    )
                }

            if (released || gen != buildGeneration || !scope.isActive) return

            if (lastTakenSeq >= 0L) {
                while (pendingAnswers.isNotEmpty() && pendingAnswers.first().seq <= lastTakenSeq) {
                    pendingAnswers.removeFirst()
                }
            }
            continuityState = result.nextContinuity
            if (pendingAnswers.isEmpty()) {
                pendingMaxEngineTime = result.nextContinuity.lastEngineTime
            }

            if (result.drawing == null) {
                fleetLayout.clear()
                motionCache = emptyMap()
                fleet = VehicleDrawing(emptyList(), requestFleetReceived, fleetLayout)
                fleetEntries = emptyList()
                activeFleetKeys = emptySet()
            } else {
                result.drawing.attachLayout(fleetLayout)
                fleet = result.drawing
                motionCache = result.nextCache
                fleetEntries = result.entries
                val finishedAt = clockMs()
                val engineNow = engineClockS()
                val fresh = HashSet<VehicleKey>(result.entries.size)
                for (entry in result.entries) {
                    if (!isEntryExpired(entry, finishedAt, engineNow)) fresh.add(entry.key)
                }
                activeFleetKeys = fresh
            }
            data?.let { bindFollowMarkers(it, clockMs()) }
            vehicleDirty = true
            followDirty = true
            if (data?.covered == true) {
                cancelPendingTick()
            } else {
                stepAndPushNow(forceVehicles = true, forceFollow = true)
            }
        }
    }

    private suspend fun buildFleetOffMain(
        baseContinuity: FleetContinuitySnapshot,
        answers: List<PendingAnswer>,
        nextScope: FleetScope,
        vehicles: List<Vehicle>,
        vehicleTime: Int?,
        receivedAt: Long,
        nowMs: Long,
        centerLat: Double,
        centerLon: Double,
        overlayKey: VehicleKey?,
        overlayFocus: TimedVehicle?,
        routeTrip: Trip?,
        tripReceivedAt: Long,
        journeyKeys: Set<VehicleKey>,
        knownSnapshot: KnownFleetPositions,
        prevCache: Map<VehicleKey, CachedMotion>,
        appContext: Context,
    ): FleetBuildResult {
        var current = baseContinuity
        var members: List<FleetMember> = emptyList()
        // Count each answer once. Camera or focus changes reselect from the
        // last snapshot without treating missing vehicles as another miss.
        fun resolve(answer: PendingAnswer?, at: Long) {
            val step =
                current.resolve(
                    nextScope = answer?.scope ?: nextScope,
                    vehicles = answer?.vehicles ?: vehicles,
                    vehicleTime = if (answer == null) vehicleTime else answer.vehicleTime,
                    receivedAt = answer?.receivedAt ?: receivedAt,
                    newAnswer = answer != null,
                    nowMs = at,
                    centerLat = centerLat,
                    centerLon = centerLon,
                    overlayKey = overlayKey,
                    overlayFocus = overlayFocus,
                    routeTrip = routeTrip,
                    tripReceivedAt = tripReceivedAt,
                    journeyKeys = journeyKeys,
                    knownSnapshot = knownSnapshot,
                )
            current = step.first
            members = step.second
        }
        for ((index, answer) in answers.withIndex()) {
            val at = if (index == answers.lastIndex) max(answer.enqueuedAtMs, nowMs) else answer.enqueuedAtMs
            resolve(answer, at)
        }
        if (answers.lastOrNull()?.scope != nextScope) resolve(null, nowMs)

        if (members.isEmpty()) {
            return FleetBuildResult(
                nextContinuity = current,
                drawing = null,
                nextCache = emptyMap(),
                entries = emptyList(),
            )
        }

        val needsMarks = members.any {
            it.selected || it.sourceTrip != null || it.vehicle.line.mode == Mode.MODE_TRAM
        }
        val marks = if (needsMarks) platforms(appContext)?.details else null
        val retainCap = FLEET_MAX_VEHICLES * 2
        val nextMap = HashMap<VehicleKey, CachedMotion>(min(retainCap, members.size + prevCache.size))
        val motions = ArrayList<VehicleMotion>(members.size)
        val entries = ArrayList<FleetEntryMeta>(members.size)
        val fallbackReceived = current.lastAnswerReceivedAt.takeIf { it != Long.MIN_VALUE } ?: receivedAt

        for (m in members) {
            val k = if (m.vehicle.tripId.isNotBlank()) m.vehicle.key else null
            val cached = if (k != null) prevCache[k] else null
            val reuseCached =
                cached != null &&
                    cached.vehicle == m.vehicle &&
                    cached.engineTime == m.engineTime &&
                    cached.selected == m.selected &&
                    cached.sourceTrip == m.sourceTrip &&
                    cached.receivedAt == m.receivedAt &&
                    cached.details === marks
            val motion =
                if (reuseCached) {
                    cached.motion
                } else {
                    VehicleMotion(
                        vehicle = m.vehicle,
                        engineTime = m.engineTime,
                        selected = m.selected,
                        sourceTrip = m.sourceTrip,
                        receivedAt = m.receivedAt,
                        details = marks,
                    )
                }
            motions.add(motion)
            if (k != null) {
                nextMap[k] =
                    if (reuseCached) {
                        cached
                    } else {
                        CachedMotion(
                            vehicle = m.vehicle,
                            engineTime = m.engineTime,
                            selected = m.selected,
                            sourceTrip = m.sourceTrip,
                            receivedAt = m.receivedAt,
                            details = marks,
                            motion = motion,
                        )
                    }
                entries.add(FleetEntryMeta(k, m.receivedAt, m.sourceTrip))
            }
        }
        if (baseContinuity.scope == nextScope && prevCache.isNotEmpty() && nextMap.size < retainCap) {
            for ((k, cached) in prevCache) {
                if (nextMap.size >= retainCap) break
                if (k in nextMap || cached.selected || cached.sourceTrip != null) continue
                if (nowMs - cached.receivedAt < VEHICLE_EXPIRE_MS) {
                    nextMap[k] = cached
                }
            }
        }
        val drawing = VehicleDrawing(motions, fallbackReceived)
        return FleetBuildResult(
            nextContinuity = current,
            drawing = drawing,
            nextCache = nextMap,
            entries = entries,
        )
    }

    fun bind(frame: MapFrame) {
        if (released || !scope.isActive) return
        val old = data
        val wasHidden = data?.covered == true || behindSheet()
        data = frame
        currentHeading = frame.heading
        val nowMs = clockMs()
        if (old != null && (old.topInset != frame.topInset || old.bottomInset != frame.bottomInset)) {
            visibleBoundsCache.invalidate()
        }
        val nextScope = scopeOf(frame)
        val scopeChanged = old == null || scopeOf(old) != nextScope
        val vehiclesChanged =
            old == null ||
                old.vehicleTime != frame.vehicleTime ||
                (old.vehicles !== frame.vehicles && old.vehicles != frame.vehicles)
        val tripChanged = old == null || old.route.trip != frame.route.trip
        val journeyChanged =
            old == null ||
                !((old.overlay == null) == (frame.overlay == null) && old.route.journey === frame.route.journey) &&
                    journeyKeysOf(old) != journeyKeysOf(frame)
        val overlayChanged = old == null || old.overlay != frame.overlay

        var fleetClearedNow = false
        if (scopeChanged || vehiclesChanged || tripChanged || journeyChanged || overlayChanged) {
            val engineMs = (engineClockS() * 1000.0).toLong()
            if (vehiclesChanged) Follow.own.know(frame.vehicles)
            if (vehiclesChanged || scopeChanged) {
                // (asked with every answer of the server: no listener for something that may lag by seconds)
                saver = power?.isPowerSaveMode == true
                fleetReceived = frame.overlay?.line?.received ?: vehicleReceipt(frame.vehicleTime, nowMs, engineMs)
            }
            // Returning from the board or station can bind an older cached trip.
            if (tripChanged) {
                tripReceived = vehicleReceipt(frame.route.trip?.position?.t, nowMs, engineMs)
            }

            if (nextScope != lastScheduledScope) {
                lastScheduledScope = nextScope
                pendingAnswers.clear()
                pendingMaxEngineTime = null
                if (load?.isActive == true) {
                    buildGeneration++
                    load?.cancel()
                    load = null
                    continuityState = FleetContinuitySnapshot.OFF
                }
            }

            if (
                nextScope == FleetScope.Off &&
                    frame.overlay?.focus == null &&
                    (frame.overlay != null || frame.route.trip == null)
            ) {
                fleetClearedNow = clearFleetImmediately(fleetReceived)
            } else {
                enqueueFleetUpdate(
                    frame = frame,
                    nextScope = nextScope,
                    newAnswer =
                        vehiclesChanged || (scopeChanged && (frame.vehicles.isNotEmpty() || frame.vehicleTime != null)),
                    nowMs = nowMs,
                )
            }
        }

        val expiredChanged = refreshActiveFleetKeys(nowMs)
        val followChanged = bindFollowMarkers(frame, nowMs)
        val oldPlacesFocus = old != null && placesInFocusOf(old)
        val newPlacesFocus = placesInFocusOf(frame)
        val vehiclesNeedStep =
            old == null ||
                fleetClearedNow ||
                expiredChanged ||
                old.dark != frame.dark ||
                old.theme != frame.theme ||
                old.reducedMotion != frame.reducedMotion ||
                old.searchPins != frame.searchPins ||
                oldPlacesFocus != newPlacesFocus ||
                wasHidden && !frame.covered && !behindSheet() ||
                old.sheetHeight > frame.sheetHeight
        val followNeedsStep =
            old == null ||
                followChanged ||
                old.covered && !frame.covered ||
                expiredChanged ||
                old.dark != frame.dark ||
                old.reducedMotion != frame.reducedMotion

        if (vehiclesNeedStep) vehicleDirty = true
        if (followNeedsStep) followDirty = true
        if (frame.covered) {
            cancelPendingTick()
        } else if (vehiclesNeedStep || followNeedsStep) {
            stepAndPushNow(forceVehicles = vehiclesNeedStep, forceFollow = followNeedsStep)
        }
    }

    /** Fast path for high-rate heading updates: re-evaluates Follow markers only, never re-stepping the fleet. */
    fun updateHeading(heading: Float?) {
        if (released || !scope.isActive) return
        if (sameHeading(currentHeading, heading)) return
        currentHeading = heading
        val frame = data ?: return
        val nowMs = clockMs()
        val expiredChanged = refreshActiveFleetKeys(nowMs)
        val followChanged = bindFollowMarkers(frame, nowMs)
        if (expiredChanged) {
            vehicleDirty = true
            followDirty = true
            stepAndPushNow(forceVehicles = true, forceFollow = true)
        } else if (followChanged) {
            followDirty = true
            stepAndPushNow(forceVehicles = false, forceFollow = true)
        }
    }

    private fun sameHeading(a: Float?, b: Float?): Boolean =
        when {
            a == null && b == null -> true
            a == null || b == null -> false
            !a.isFinite() && !b.isFinite() -> true
            else -> a == b
        }

    private fun isVehicleStepDue(nowMs: Long): Boolean {
        if (!running || data?.covered == true) return false
        val dueAt = nextVehicleStepAtMs
        if (dueAt == Long.MAX_VALUE) return false
        if (dueAt == Long.MIN_VALUE || nowMs < lastVehicleStepAtMs) return true
        return nowMs >= if (behindSheet()) max(dueAt, lastVehicleStepAtMs + HIDDEN_STEP_MS) else dueAt
    }

    /** The sheet stands at its full height over the map. */
    private fun behindSheet(): Boolean {
        val inset = data?.bottomInset?.value ?: return false
        return height > 0 && height / dp - inset <= HIDDEN_STRIP_DP
    }

    private fun nextCombinedDelay(nowMs: Long, reducedMotion: Boolean, followAnimating: Boolean): Long {
        if (!running || released || data?.covered == true) return -1L
        val hidden = behindSheet()
        val followDelay =
            when {
                !followAnimating || reducedMotion -> -1L
                hidden -> HIDDEN_STEP_MS
                else -> MIN_VEHICLE_STEP_MS
            }
        val vehicleDelay =
            when (val dueAt = nextVehicleStepAtMs) {
                Long.MAX_VALUE -> -1L
                Long.MIN_VALUE -> MIN_VEHICLE_STEP_MS
                else ->
                    (if (hidden) max(dueAt, lastVehicleStepAtMs + HIDDEN_STEP_MS) else dueAt)
                        .minus(nowMs)
                        .coerceAtLeast(1L)
            }
        return when {
            followDelay < 0L -> vehicleDelay
            vehicleDelay < 0L -> followDelay
            else -> min(followDelay, vehicleDelay)
        }
    }

    private fun resolveVisibleBounds(controller: MapLibreMap, position: CameraPosition?): BBox? {
        val target = position?.target
        if (target == null || width <= 0 || height <= 0) {
            visibleBoundsCache.invalidate()
            return null
        }
        val lat = target.latitude
        val lon = target.longitude
        val zoom = position.zoom
        val bearing = position.bearing
        val tilt = position.tilt
        val padding = position.padding
        visibleBoundsCache.get(lat, lon, zoom, bearing, tilt, padding, width, height)?.let {
            return it
        }
        visibleBoundsComputesForTest++
        val box = runCatching { controller.projection.visibleRegion.latLngBounds.asBBox() }.getOrNull()
        visibleBoundsCache.prime(lat, lon, zoom, bearing, tilt, padding, width, height, box)
        return box
    }

    /** The part of [visible] above a sheet of [sheetDp] at the foot of the map, while the camera rests. */
    private fun resolveOpenBounds(controller: MapLibreMap, visible: BBox?, sheetDp: Float): BBox? {
        val foot = height - (sheetDp - SHEET_CORNER_DP) * dp
        if (visible == null || !cameraRests || sheetDp <= 0f || foot >= height || foot <= 0f) return visible
        if (visible === openBoundsOf && sheetDp == openBoundsSheet) return openBounds
        val box =
            runCatching {
                val corners =
                    arrayOf(
                            PointF(0f, 0f),
                            PointF(width.toFloat(), 0f),
                            PointF(0f, foot),
                            PointF(width.toFloat(), foot),
                        )
                        .map(controller.projection::fromScreenLocation)
                BBox.newBuilder()
                    .setSouthWest(coord(corners.minOf { it.latitude }, corners.minOf { it.longitude }))
                    .setNorthEast(coord(corners.maxOf { it.latitude }, corners.maxOf { it.longitude }))
                    .build()
            }
                .getOrNull() ?: visible
        openBoundsOf = visible
        openBoundsSheet = sheetDp
        openBounds = box
        return box
    }

    internal fun resolveVisibleBoundsForTest(
        lat: Double,
        lon: Double,
        zoom: Double,
        bearing: Double = 0.0,
        tilt: Double = 0.0,
        padding: DoubleArray? = null,
        compute: () -> BBox?,
    ): BBox? {
        if (width <= 0 || height <= 0) {
            visibleBoundsCache.invalidate()
            return null
        }
        visibleBoundsCache.get(lat, lon, zoom, bearing, tilt, padding, width, height)?.let {
            return it
        }
        visibleBoundsComputesForTest++
        val box = compute()
        visibleBoundsCache.prime(lat, lon, zoom, bearing, tilt, padding, width, height, box)
        return box
    }

    fun followPoint(key: VehicleKey, ahead: Double): Coord? {
        val reduced = data?.let(::effectiveReducedMotion) == true
        return fleet.followPointAt(key, ahead, clockMs(), engineClockS(), reduced)
    }

    private fun stepAndPushNow(
        forceVehicles: Boolean = true,
        forceFollow: Boolean = true,
    ): Long {
        if (released) return -1L
        val frame = data ?: return -1L
        if (frame.covered) {
            if (forceVehicles) vehicleDirty = true
            if (forceFollow) followDirty = true
            cancelPendingTick()
            return -1L
        }
        val nowMs = clockMs()
        val reducedMotion = effectiveReducedMotion(frame)
        if (reducedMotion != lastEffectiveReducedMotion) {
            lastEffectiveReducedMotion = reducedMotion
            vehicleDirty = true
            followDirty = true
        }
        var runVehicles = forceVehicles || vehicleDirty || isVehicleStepDue(nowMs)
        var runFollow = forceFollow || followDirty || followMarkers.animating
        if (!runVehicles && runFollow && frame.follow != null && fleetEntries.isNotEmpty()) {
            if (refreshActiveFleetKeys(nowMs)) {
                bindFollowMarkers(frame, nowMs)
                vehicleDirty = true
                runVehicles = true
            }
        }
        if (!runVehicles && !runFollow) {
            val delay = nextCombinedDelay(nowMs, reducedMotion, followAnimating = followMarkers.animating)
            scheduleNextTick(delay)
            return delay
        }

        if (runVehicles) {
            val engineNow = engineClockS()
            val controller = map
            val position = controller?.cameraPosition
            val zoom = position?.zoom ?: lastZoom
            val tilt = position?.tilt ?: lastTilt
            val lat = position?.target?.latitude ?: 47.0
            val scale = dp * 2.0.pow(zoom) / 78271.51696
            val pxPerMetre = (scale / cos(Math.toRadians(lat)).coerceAtLeast(0.1)).toFloat()
            val visibleBounds = if (controller != null) resolveVisibleBounds(controller, position) else null
            lastZoom = zoom
            lastTilt = tilt

            stepAndPublishVehicles(
                frame = frame,
                visibleBounds = visibleBounds,
                openBounds =
                    if (controller != null) resolveOpenBounds(controller, visibleBounds, frame.sheetHeight.value)
                    else visibleBounds,
                zoom = zoom,
                pxPerMetre = pxPerMetre,
                nowMs = nowMs,
                engineNow = engineNow,
                reducedMotion = reducedMotion,
            )
            // (the dot goes with the vehicle they sit in, step by step)
            if (fleetLayout.hasOwn) runFollow = true
            if (refreshActiveFleetKeys(nowMs, engineNow)) {
                bindFollowMarkers(frame, nowMs)
                followDirty = true
                runFollow = true
            }
        }

        val followAnimating =
            if (runFollow) {
                val rendered = sampleAndPublishFollow(frame, nowMs)
                followDirty = false
                rendered.animating
            } else {
                followMarkers.animating
            }

        val nextDelay = nextCombinedDelay(nowMs, reducedMotion, followAnimating)
        scheduleNextTick(nextDelay)
        return nextDelay
    }

    /** How many metres outside the screen a vehicle can still be seen by its badge; -1 while the camera moves. */
    private fun edgeMarginM(zoom: Double, pxPerMetre: Float): Double {
        if (!cameraRests) return -1.0
        val reachDp = if (zoom >= 17.0) HEADSIGN_REACH_DP else BADGE_REACH_DP
        return reachDp * dp / pxPerMetre.toDouble().coerceAtLeast(1e-6) * (if (lastTilt > 0.0) TILTED_REACH else 1.0)
    }

    private fun stepAndPublishVehicles(
        frame: MapFrame,
        visibleBounds: BBox?,
        zoom: Double,
        pxPerMetre: Float,
        nowMs: Long,
        engineNow: Double,
        reducedMotion: Boolean,
        openBounds: BBox? = visibleBounds,
    ) {
        fleet.placesInFocus = placesInFocusOf(frame)
        vehicleStepsForTest++
        val vehFrame =
            fleet.step(
                visibleBounds,
                zoom,
                tunnels,
                nowMs,
                engineNow,
                reducedMotion,
                edgeMarginM(zoom, pxPerMetre),
                openBounds,
                levelFilter,
            )
        if (published != fleet.picture) {
            published = fleet.picture
            update("vehicles", fleet.picture)
        } else {
            skippedVehiclePublishesForTest++
        }
        vehicleDirty = false
        lastVehicleStepAtMs = nowMs
        val vehicleDelay =
            vehicleUpdateDelayMs(
                running = running,
                reducedMotion = reducedMotion,
                hasAnyActiveVehicles = vehFrame.hasAnyActiveVehicles,
                hasVisibleVehicles = vehFrame.hasVisibleVehicles,
                hasVisibleMoving = vehFrame.hasVisibleMoving,
                maxVisibleSpeedMps = vehFrame.maxVisibleSpeedMps,
                pxPerMetre = pxPerMetre,
                nextStaticEventMs = vehFrame.nextStaticEventMs,
                followAnimating = false,
                nextArrivalMs = vehFrame.nextArrivalMs,
            )
        nextVehicleStepAtMs =
            when {
                vehicleDelay < 0L -> Long.MAX_VALUE
                saver -> nowMs + max(vehicleDelay, SAVER_STEP_MS)
                else -> nowMs + vehicleDelay
            }
    }

    /** Hands the map the Follow markers of this instant. */
    private fun sampleAndPublishFollow(frame: MapFrame, nowMs: Long): RenderedFollowMarkers {
        followStepsForTest++
        val rendered = followMarkers.sample(nowMs)
        currentFollowScene = rendered
        val wire = rendered.mapSnapshot(ownOnMap.dot)
        if (publishedFollow != wire) {
            publishedFollow = wire
            update("follow", wire)
        }
        latestFollowVehicleSpec = rendered.vehicleSpec
        latestFollowVehicleInteractive = rendered.vehicleInteractive
        syncVehicleAccessibility(if (rendered.vehicleInteractive) rendered.vehicleSpec else null)
        return rendered
    }

    /** Core fleet + pan-reselect + follow step exposed for Robolectric tests without MapLibre JNI. */
    internal fun stepFleetForTest(
        centerLat: Double,
        centerLon: Double,
        zoom: Double,
        pxPerMetre: Float,
        tilt: Double = 0.0,
        visibleBounds: BBox? = null,
    ): Long {
        if (released) return -1L
        val frame = data ?: return -1L
        viewportCenterOverride = centerLat to centerLon
        lastZoom = zoom
        lastTilt = tilt
        checkPanReselect(frame, centerLat, centerLon)
        val nowMs = clockMs()
        val engineNow = engineClockS()
        val reducedMotion = effectiveReducedMotion(frame)
        lastEffectiveReducedMotion = reducedMotion
        stepAndPublishVehicles(
            frame = frame,
            visibleBounds = visibleBounds,
            zoom = zoom,
            pxPerMetre = pxPerMetre,
            nowMs = nowMs,
            engineNow = engineNow,
            reducedMotion = reducedMotion,
        )
        if (refreshActiveFleetKeys(nowMs, engineNow)) {
            bindFollowMarkers(frame, nowMs)
        }
        val rendered = sampleAndPublishFollow(frame, nowMs)
        followDirty = false
        return nextCombinedDelay(nowMs, reducedMotion, rendered.animating)
    }

    /** Executes one scheduled timer tick without forcing unrelated channels, for regression tests. */
    internal fun stepTickForTest(): Long = stepAndPushNow(forceVehicles = false, forceFollow = false)

    /** Core Follow marker step exposed for Robolectric tests without MapLibre JNI. */
    internal fun stepFollowMarkersForTest(
        frame: MapFrame,
        nowMs: Long,
    ): RenderedFollowMarkers = sampleAndPublishFollow(frame, nowMs)

    private fun computeFollowVehicleBounds(out: RectF): Boolean {
        out.setEmpty()
        if (!latestFollowVehicleInteractive || latestFollowVehicleSpec == null) return false
        val target = JSONArray(hit("follow", -1f, -1f) ?: return false).optJSONObject(0) ?: return false
        val badge = target.optJSONArray("badge") ?: return false
        fun side(index: Int) = (badge.getDouble(index) * dp).toFloat()
        out.set(side(0), side(1), side(2), side(3))
        return width <= 0 || height <= 0 || out.intersects(0f, 0f, width.toFloat(), height.toFloat())
    }

    private fun hitFollowVehicle(at: PointF, exact: Boolean): FollowVehicleSpec? {
        val spec = latestFollowVehicleSpec ?: return null
        if (!computeFollowVehicleBounds(scratchFollowBounds)) return null
        val minTouch = if (exact) 0f else 48f * dp
        val padX = max(0f, (minTouch - scratchFollowBounds.width()) * 0.5f)
        val padY = max(0f, (minTouch - scratchFollowBounds.height()) * 0.5f)
        return if (
            at.x in (scratchFollowBounds.left - padX)..(scratchFollowBounds.right + padX) &&
                at.y in (scratchFollowBounds.top - padY)..(scratchFollowBounds.bottom + padY)
        )
            spec
        else null
    }

    private fun syncVehicleAccessibility(spec: FollowVehicleSpec?) {
        val nextLabel = spec?.accessibilityLabel
        if (nextLabel == exposedVehicleLabel) return
        exposedVehicleLabel = nextLabel
        val nextImportance = if (nextLabel != null) IMPORTANT_FOR_ACCESSIBILITY_YES else IMPORTANT_FOR_ACCESSIBILITY_NO
        if (importantForAccessibility != nextImportance) {
            importantForAccessibility = nextImportance
        }
        if (nextLabel == null && focusedVirtualId == VIRTUAL_VEHICLE_ID) {
            focusedVirtualId = AccessibilityNodeProvider.HOST_VIEW_ID
        }
        val manager = context.getSystemService(AccessibilityManager::class.java)
        if (manager?.isEnabled == true) {
            sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        }
    }

    fun trimMeshes() {
        if (fleetEntries.isEmpty()) {
            fleetLayout.clear()
            motionCache = emptyMap()
        } else if (motionCache.size > activeFleetKeys.size) {
            motionCache = motionCache.filterKeys { it in activeFleetKeys }
        }
        published = null
        vehicleDirty = true
        followDirty = true
        if (running) stepAndPushNow(forceVehicles = true, forceFollow = true)
    }

    internal fun release() {
        released = true
        ownOnMap.stop()
        buildGeneration++
        cancelPendingPanCallback()
        cancelPendingTick()
        pendingAnswers.clear()
        pendingReselect = false
        pendingMaxEngineTime = null
        lastScheduledScope = FleetScope.Off
        load?.cancel()
        load = null
        visibleBoundsCache.invalidate()
        currentHeading = null
        vehicleDirty = true
        followDirty = true
        lastVehicleStepAtMs = Long.MIN_VALUE
        nextVehicleStepAtMs = Long.MIN_VALUE
        lastEffectiveReducedMotion = null
        published = null
        publishedFollow = null
        update("vehicles", "{}")
        update("follow", "{}")
        continuityState = FleetContinuitySnapshot.OFF
        fleetLayout.clear()
        motionCache = emptyMap()
        fleetEntries = emptyList()
        activeFleetKeys = emptySet()
        fleet = VehicleDrawing(emptyList(), 0, fleetLayout)
        lastSelectLat = Double.NaN
        lastSelectLon = Double.NaN
        latestFollowVehicleSpec = null
        latestFollowVehicleInteractive = false
        setWillNotDraw(true)
    }

    override fun onDetachedFromWindow() {
        cancelPendingPanCallback()
        cancelPendingTick()
        if (!scope.isActive) release()
        super.onDetachedFromWindow()
    }

    fun select(at: PointF, exact: Boolean = false): Boolean {
        val frame = data ?: return false
        val rideMarker = hitFollowVehicle(at, exact)
        if (rideMarker != null) {
            val listener = frame.onFollowVehicle
            if (listener != null && rideMarker.tapMessage.isNotEmpty()) {
                listener.invoke(rideMarker.tapMessage)
                return true
            }
        }
        val json = hit("vehicles", at.x, at.y) ?: return false
        val nearest = JSONArray(json).optJSONObject(0) ?: return false
        if (exact && nearest.getDouble("distance") > 0) return false
        val vehicle = fleet.vehicle(nearest.getString("id")) ?: return false
        frame.onVehicle(vehicle)
        return true
    }

    override fun getAccessibilityNodeProvider(): AccessibilityNodeProvider = accessibilityProvider

    override fun dispatchHoverEvent(event: MotionEvent): Boolean {
        val manager = context.getSystemService(AccessibilityManager::class.java)
        if (manager?.isTouchExplorationEnabled == true && exposedVehicleLabel != null) {
            val hit = hitFollowVehicle(PointF(event.x, event.y), exact = false) != null
            val targetId = if (hit) VIRTUAL_VEHICLE_ID else AccessibilityNodeProvider.HOST_VIEW_ID
            when (event.action) {
                MotionEvent.ACTION_HOVER_ENTER,
                MotionEvent.ACTION_HOVER_MOVE -> {
                    if (targetId != hoveredVirtualId) {
                        val old = hoveredVirtualId
                        hoveredVirtualId = targetId
                        if (targetId == VIRTUAL_VEHICLE_ID)
                            sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_HOVER_ENTER)
                        if (old == VIRTUAL_VEHICLE_ID)
                            sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_HOVER_EXIT)
                    }
                    if (targetId == VIRTUAL_VEHICLE_ID) return true
                }
                MotionEvent.ACTION_HOVER_EXIT -> {
                    if (hoveredVirtualId == VIRTUAL_VEHICLE_ID) {
                        hoveredVirtualId = AccessibilityNodeProvider.HOST_VIEW_ID
                        sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_HOVER_EXIT)
                        return true
                    }
                }
            }
        }
        return super.dispatchHoverEvent(event)
    }

    private fun sendVirtualEvent(virtualViewId: Int, eventType: Int) {
        val p = parent ?: return
        @Suppress("DEPRECATION") val event = AccessibilityEvent.obtain(eventType)
        event.packageName = context.packageName
        event.className = FollowVehicleSpec::class.java.name
        event.setSource(this, virtualViewId)
        latestFollowVehicleSpec?.accessibilityLabel?.let { event.contentDescription = it }
        p.requestSendAccessibilityEvent(this, event)
    }

    /**
     * Exposes only the active-ride `.route-veh` pill to TalkBack; `.user-dot` and `.route-now` stay hidden like web.
     */
    private inner class FollowAccessibilityProvider : AccessibilityNodeProvider() {
        override fun createAccessibilityNodeInfo(virtualViewId: Int): AccessibilityNodeInfo? {
            val spec = latestFollowVehicleSpec
            val bounds = RectF()
            val hasVehicle = spec != null && computeFollowVehicleBounds(bounds)
            if (virtualViewId == HOST_VIEW_ID) {
                @Suppress("DEPRECATION") val host = AccessibilityNodeInfo.obtain(this@MapMarkers)
                onInitializeAccessibilityNodeInfo(host)
                host.isImportantForAccessibility = false
                if (hasVehicle) host.addChild(this@MapMarkers, VIRTUAL_VEHICLE_ID)
                return host
            }
            if (virtualViewId != VIRTUAL_VEHICLE_ID || !hasVehicle) return null

            val minTouch = 48f * dp
            val padX = max(0f, (minTouch - bounds.width()) * 0.5f)
            val padY = max(0f, (minTouch - bounds.height()) * 0.5f)
            val parentRect =
                Rect(
                    (bounds.left - padX).roundToInt(),
                    (bounds.top - padY).roundToInt(),
                    (bounds.right + padX).roundToInt(),
                    (bounds.bottom + padY).roundToInt(),
                )
            getLocationOnScreen(locationOnScreen)
            val screenRect = Rect(parentRect).apply { offset(locationOnScreen[0], locationOnScreen[1]) }

            val clickable = data?.onFollowVehicle != null && spec.tapMessage.isNotEmpty()
            @Suppress("DEPRECATION")
            return AccessibilityNodeInfo.obtain(this@MapMarkers, VIRTUAL_VEHICLE_ID).apply {
                packageName = context.packageName
                className = if (clickable) "android.widget.Button" else "android.widget.ImageView"
                setParent(this@MapMarkers)
                contentDescription = spec.accessibilityLabel
                isVisibleToUser = true
                isFocusable = true
                isEnabled = true
                isAccessibilityFocused = focusedVirtualId == VIRTUAL_VEHICLE_ID
                @Suppress("DEPRECATION") setBoundsInParent(parentRect)
                setBoundsInScreen(screenRect)
                addAction(
                    if (isAccessibilityFocused)
                        AccessibilityNodeInfo.AccessibilityAction.ACTION_CLEAR_ACCESSIBILITY_FOCUS
                    else AccessibilityNodeInfo.AccessibilityAction.ACTION_ACCESSIBILITY_FOCUS,
                )
                if (clickable) {
                    isClickable = true
                    addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
                }
            }
        }

        override fun performAction(virtualViewId: Int, action: Int, arguments: Bundle?): Boolean {
            if (virtualViewId == HOST_VIEW_ID) {
                return performAccessibilityAction(action, arguments)
            }
            if (virtualViewId != VIRTUAL_VEHICLE_ID) return false
            val spec = latestFollowVehicleSpec ?: return false
            return when (action) {
                AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS -> {
                    if (focusedVirtualId == VIRTUAL_VEHICLE_ID) return false
                    focusedVirtualId = VIRTUAL_VEHICLE_ID
                    sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED)
                    true
                }
                AccessibilityNodeInfo.ACTION_CLEAR_ACCESSIBILITY_FOCUS -> {
                    if (focusedVirtualId != VIRTUAL_VEHICLE_ID) return false
                    focusedVirtualId = HOST_VIEW_ID
                    sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUS_CLEARED)
                    true
                }
                AccessibilityNodeInfo.ACTION_CLICK -> {
                    val listener = data?.onFollowVehicle
                    if (listener != null && spec.tapMessage.isNotEmpty()) {
                        listener.invoke(spec.tapMessage)
                        true
                    } else false
                }
                else -> false
            }
        }
    }

    companion object {
        internal const val VIRTUAL_VEHICLE_ID = 1
    }
}
