package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.Rect
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Trip
import kante.v1.Vehicle
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

private const val PAN_RESELECT_COALESCE_MS = 80L

/** The moving layer stays out of the tile renderer and never invalidates a static map. */
internal class MapMarkers(
    context: Context,
    private val scope: CoroutineScope,
    private val allowMeshes: Boolean,
    private val work: CoroutineDispatcher = Dispatchers.Default,
    private val clockMs: () -> Long = SystemClock::elapsedRealtime,
    private val engineClockS: () -> Double = EngineClock::engineNow,
    private val platforms: suspend (Context) -> Platforms? = ::platformIndex,
) : View(context) {
    var map: MapLibreMap? = null
        set(value) {
            if (field === value) return
            val detachedMap = field != null && value == null
            field = value
            cachedProjectorMap = null
            bulkProjector = null
            pointProjector = null
            if (detachedMap) {
                release()
            } else if (value != null) {
                released = false
                val frame = data
                val target = value.cameraPosition.target
                if (frame != null && target != null) {
                    checkPanReselect(frame, target.latitude, target.longitude)
                }
            }
        }
    var tunnels: TunnelNetwork? = null
        set(value) {
            if (field === value) return
            field = value
            invalidate()
        }
    var running = false
        set(value) {
            if (field == value) return
            field = value
            if (value) {
                invalidate()
            } else {
                cancelPendingPanCallback()
                cancelPendingRedraw()
            }
        }

    private val dp = resources.displayMetrics.density
    init {
        VehicleGlyphCache.configure(lowMemory = !allowMeshes)
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val ink = Color.rgb(20, 22, 26)
    private val paper = Color.rgb(242, 243, 245)
    private val sun = Color.rgb(255, 211, 75)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val pin = Path().apply {
        moveTo(0f, 0f)
        cubicTo(-3f, -9f, -13f, -14f, -13f, -21f)
        arcTo(-13f, -34f, 13f, -8f, 180f, 180f, false)
        cubicTo(13f, -14f, 3f, -9f, 0f, 0f)
        close()
    }
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val drag = PointF()
    private val press = PointF()
    private var dragged: Boolean? = null
    val ownsTouch: Boolean get() = dragged != null
    private var moving = false
    private var data: MapFrame? = null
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
    private var scheduledRedrawUptimeMs = Long.MIN_VALUE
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
    private var renderer: VehicleRenderer3d? = null
    private var load: Job? = null
    private var cachedProjectorMap: MapLibreMap? = null
    private var bulkProjector: ((DoubleArray, DoubleArray) -> Unit)? = null
    private var pointProjector: ((Coord) -> PointF)? = null

    internal var viewportCenterOverride: Pair<Double, Double>? = null
    internal val activeDrawing: VehicleDrawing get() = fleet
    internal val activeKeysSnapshot: Set<VehicleKey> get() = activeFleetKeys
    internal val cachedMotionCount: Int get() = motionCache.size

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
    private val followPainter = FollowMarkerPainter()
    private var exposedVehicleLabel: String? = null
    private var focusedVirtualId: Int = AccessibilityNodeProvider.HOST_VIEW_ID
    private var hoveredVirtualId: Int = AccessibilityNodeProvider.HOST_VIEW_ID
    private val locationOnScreen = IntArray(2)
    private val accessibilityProvider by lazy(LazyThreadSafetyMode.NONE) { FollowAccessibilityProvider() }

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
            heading = frame.heading,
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
        val fallback = frame.camera?.target?.takeIf { it.usable() }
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

    private val redrawRunnable = Runnable {
        scheduledRedrawUptimeMs = Long.MIN_VALUE
        if (!released && running && isShown) invalidate()
    }

    private fun cancelPendingRedraw() {
        if (scheduledRedrawUptimeMs != Long.MIN_VALUE) {
            mainHandler.removeCallbacks(redrawRunnable)
            scheduledRedrawUptimeMs = Long.MIN_VALUE
        }
    }

    private fun scheduleNextRedraw(delayMs: Long) {
        if (delayMs < 0L) {
            cancelPendingRedraw()
            return
        }
        val nowUptime = SystemClock.uptimeMillis()
        val targetUptime = nowUptime + delayMs
        if (scheduledRedrawUptimeMs != Long.MIN_VALUE) {
            if (scheduledRedrawUptimeMs in nowUptime..(targetUptime + 8L)) return
            mainHandler.removeCallbacks(redrawRunnable)
        }
        scheduledRedrawUptimeMs = targetUptime
        mainHandler.postDelayed(redrawRunnable, delayMs)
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
        val waitMs = if (lastPanBuildAtMs == Long.MIN_VALUE) {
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
        val hadFleet = fleet.vehicleCount > 0 || fleetEntries.isNotEmpty() ||
            activeFleetKeys.isNotEmpty() || continuityState != FleetContinuitySnapshot.OFF
        continuityState = FleetContinuitySnapshot.OFF
        fleetLayout.clear()
        motionCache = emptyMap()
        fleet = VehicleDrawing(emptyList(), received, fleetLayout)
        fleetEntries = emptyList()
        activeFleetKeys = emptySet()
        lastSelectLat = Double.NaN
        lastSelectLon = Double.NaN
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
            val refTime = pendingMaxEngineTime
                ?: continuityState.takeIf { it.scope == nextScope }?.lastEngineTime
            val vt = frame.vehicleTime
            val outOfOrder = refTime != null && refTime != 0 && vt != null && vt != 0 &&
                vt.toUInt() < refTime.toUInt()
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
                    )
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
            val requestDark = frame.dark
            val knownSnapshot = fleetLayout.snapshotKnown()
            val baseContinuity = continuityState
            val prevCache = motionCache
            val appContext = context.applicationContext
            val density = dp

            val result = withContext(work) {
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
                    dark = requestDark,
                    density = density,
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
            invalidate()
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
        dark: Boolean,
        density: Float,
        appContext: Context,
    ): FleetBuildResult {
        var current = baseContinuity
        var members: List<FleetMember> = emptyList()
        // Count each answer once. Camera or focus changes reselect from the
        // last snapshot without treating missing vehicles as another miss.
        fun resolve(answer: PendingAnswer?, at: Long) {
            val step = current.resolve(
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
            val reuseCached = cached != null &&
                cached.vehicle == m.vehicle &&
                cached.engineTime == m.engineTime &&
                cached.selected == m.selected &&
                cached.sourceTrip == m.sourceTrip &&
                cached.receivedAt == m.receivedAt &&
                cached.details === marks
            val motion = if (reuseCached) {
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
                nextMap[k] = if (reuseCached) {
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
        val drawing = VehicleDrawing(motions, fallbackReceived).also { it.prewarm(density, dark) }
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
        data = frame
        val nowMs = clockMs()
        val nextScope = scopeOf(frame)
        val scopeChanged = old == null || scopeOf(old) != nextScope
        val vehiclesChanged = old == null ||
            old.vehicleTime != frame.vehicleTime ||
            (old.vehicles !== frame.vehicles && old.vehicles != frame.vehicles)
        val tripChanged = old == null || old.route.trip != frame.route.trip
        val journeyChanged = old == null || !(
            (old.overlay == null) == (frame.overlay == null) &&
                old.route.journey === frame.route.journey
            ) && journeyKeysOf(old) != journeyKeysOf(frame)
        val overlayChanged = old == null || old.overlay != frame.overlay

        var fleetClearedNow = false
        if (scopeChanged || vehiclesChanged || tripChanged || journeyChanged || overlayChanged) {
            val engineMs = (engineClockS() * 1000.0).toLong()
            if (vehiclesChanged || scopeChanged) {
                fleetReceived = frame.overlay?.line?.received
                    ?: vehicleReceipt(frame.vehicleTime, nowMs, engineMs)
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

            if (nextScope == FleetScope.Off && frame.overlay?.focus == null &&
                (frame.overlay != null || frame.route.trip == null)
            ) {
                fleetClearedNow = clearFleetImmediately(fleetReceived)
            } else {
                enqueueFleetUpdate(
                    frame = frame,
                    nextScope = nextScope,
                    newAnswer = vehiclesChanged ||
                        (scopeChanged && (frame.vehicles.isNotEmpty() || frame.vehicleTime != null)),
                    nowMs = nowMs,
                )
            }
        }

        val expiredChanged = refreshActiveFleetKeys(nowMs)
        val followChanged = bindFollowMarkers(frame, nowMs)
        val oldPlacesFocus = old != null && placesInFocusOf(old)
        val newPlacesFocus = placesInFocusOf(frame)
        if (old == null || fleetClearedNow || expiredChanged || followChanged ||
            old.dark != frame.dark || old.heading != frame.heading ||
            old.userLocation != frame.userLocation || old.accuracy != frame.accuracy ||
            old.follow != frame.follow || old.reducedMotion != frame.reducedMotion ||
            old.searchPins != frame.searchPins || oldPlacesFocus != newPlacesFocus ||
            old.origin != frame.origin || old.destination != frame.destination ||
            old.hikePins != frame.hikePins
        ) {
            invalidate()
        }
    }

    fun followPoint(key: VehicleKey, ahead: Double): Coord? {
        val reduced = data?.let(::effectiveReducedMotion) == true
        return fleet.followPointAt(key, ahead, clockMs(), engineClockS(), reduced)
    }

    private fun ensureProjectors(controller: MapLibreMap) {
        if (cachedProjectorMap === controller && bulkProjector != null && pointProjector != null) return
        cachedProjectorMap = controller
        bulkProjector = { coords, out -> controller.projection.toScreenLocations(coords, out) }
        pointProjector = { coord -> controller.projection.toScreenLocation(coord.latLng()) }
    }

    private fun computeCadenceDelayMs(
        reducedMotion: Boolean,
        again: Boolean,
        followAnimating: Boolean,
    ): Long {
        val followBusy = followAnimating && !reducedMotion
        return when {
            !reducedMotion && (fleet.animating || followBusy) -> 33L
            again -> 1000L
            else -> -1L
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (released) return
        val controller = map ?: return
        val frame = data ?: return
        ensureProjectors(controller)
        val position = controller.cameraPosition
        val target = position.target
        if (target != null) {
            checkPanReselect(frame, target.latitude, target.longitude)
        }
        val scale = dp * 2.0.pow(position.zoom) / 78271.51696
        val metres = (scale / cos(Math.toRadians(target?.latitude ?: 47.0))).toFloat()
        val bodies = if (allowMeshes && canvas.isHardwareAccelerated && position.zoom >= 15 && position.tilt >= 3) {
            renderer ?: VehicleRenderer3d(dp).also { renderer = it }
        } else null
        val nowMs = clockMs()
        val engineNow = engineClockS()
        val reducedMotion = effectiveReducedMotion(frame)
        fleet.placesInFocus = placesInFocusOf(frame)
        val again = fleet.draw(
            canvas = canvas,
            map = controller,
            density = dp,
            pxPerMetre = metres,
            zoom = position.zoom,
            tilt = position.tilt,
            dark = frame.dark,
            bodies = bodies,
            tunnels = tunnels,
            reducedMotion = reducedMotion,
            nowMs = nowMs,
            engineNowS = engineNow,
            projector = bulkProjector,
        )

        fun pinAt(place: Place?, start: Boolean) {
            if (place == null || !place.pos.usable()) return
            val p = if (dragged == start && moving) drag else controller.projection.toScreenLocation(place.pos.latLng())
            val save = canvas.save()
            canvas.translate(p.x, p.y)
            canvas.scale(dp, dp)
            if (dragged == start && moving) canvas.scale(1.15f, 1.15f)
            val main = if (frame.dark) paper else ink
            paint.color = if (start) (if (frame.dark) ink else Color.WHITE) else main
            paint.style = Paint.Style.FILL
            paint.setShadowLayer(3f, 0f, 1.5f, 0x66000000)
            canvas.drawPath(pin, paint)
            paint.clearShadowLayer()
            if (start) {
                paint.color = main
                paint.style = Paint.Style.STROKE
                paint.strokeJoin = Paint.Join.ROUND
                paint.strokeWidth = 3.5f
                canvas.drawPath(pin, paint)
            }
            paint.style = Paint.Style.FILL
            paint.color = when {
                start -> main
                frame.dark -> ink
                else -> sun
            }
            canvas.drawCircle(0f, -21f, 5f, paint)
            canvas.restoreToCount(save)
        }

        fun trailPoint(coord: Coord, radius: Float) {
            if (!coord.usable()) return
            val p = controller.projection.toScreenLocation(coord.latLng())
            paint.style = Paint.Style.FILL
            paint.color = Color.WHITE
            paint.setShadowLayer(2f * dp, 0f, dp, 0x66000000)
            canvas.drawCircle(p.x, p.y, (radius + 2f) * dp, paint)
            paint.clearShadowLayer()
            paint.color = 0xffc55a82.toInt()
            canvas.drawCircle(p.x, p.y, radius * dp, paint)
        }
        if (!frame.hiking) frame.hikePins?.let {
            // These are trail markers, never draggable journey endpoints.
            trailPoint(it.start.pos, 5f)
            trailPoint(it.end.pos, 5f)
        }
        pinAt(frame.origin, true)
        pinAt(frame.destination, false)

        if (refreshActiveFleetKeys(nowMs, engineNow)) {
            bindFollowMarkers(frame, nowMs)
        }
        val rendered = drawFollowMarkers(
            canvas = canvas,
            frame = frame,
            scale = scale,
            bearingDeg = position.bearing.toFloat(),
            nowMs = nowMs,
            project = requireNotNull(pointProjector),
        )

        frame.hikePins?.cursor?.let { trailPoint(it, 8f) }
        if (running && isShown) {
            // Still check for departures and expiry when all visible vehicles are dwelling.
            scheduleNextRedraw(computeCadenceDelayMs(reducedMotion, again, rendered.animating))
        } else {
            cancelPendingRedraw()
        }
    }

    /** Core fleet + pan-reselect draw path exposed for Robolectric tests without MapLibre JNI. */
    internal fun drawFleetForTest(
        canvas: Canvas,
        centerLat: Double,
        centerLon: Double,
        zoom: Double,
        pxPerMetre: Float,
        bearingDeg: Float = 0f,
        projectBulk: (DoubleArray, DoubleArray) -> Unit,
        projectPoint: (Coord) -> PointF = { PointF(0f, 0f) },
    ): Long {
        if (released) return -1L
        val frame = data ?: return -1L
        viewportCenterOverride = centerLat to centerLon
        checkPanReselect(frame, centerLat, centerLon)
        val nowMs = clockMs()
        val engineNow = engineClockS()
        val reducedMotion = effectiveReducedMotion(frame)
        fleet.placesInFocus = placesInFocusOf(frame)
        val again = fleet.drawProjected(
            canvas = canvas,
            density = dp,
            pxPerMetre = pxPerMetre,
            zoom = zoom,
            tilt = 0.0,
            dark = frame.dark,
            bodies = null,
            tunnels = tunnels,
            view3d = null,
            nowMs = nowMs,
            engineNowS = engineNow,
            reducedMotion = reducedMotion,
            project = projectBulk,
        )
        if (refreshActiveFleetKeys(nowMs, engineNow)) {
            bindFollowMarkers(frame, nowMs)
        }
        val rendered = drawFollowMarkers(
            canvas = canvas,
            frame = frame,
            scale = pxPerMetre.toDouble(),
            bearingDeg = bearingDeg,
            nowMs = nowMs,
            project = projectPoint,
        )
        return if (running) computeCadenceDelayMs(reducedMotion, again, rendered.animating) else -1L
    }

    /** Core Follow marker draw path exposed for Robolectric tests without MapLibre JNI. */
    internal fun drawFollowMarkers(
        canvas: Canvas,
        frame: MapFrame,
        scale: Double,
        bearingDeg: Float,
        nowMs: Long,
        project: (Coord) -> PointF,
    ): RenderedFollowMarkers {
        val rendered = followMarkers.sample(nowMs)
        followPainter.draw(
            canvas = canvas,
            rendered = rendered,
            dp = dp,
            scalePxPerMetre = scale,
            mapBearingDeg = bearingDeg,
            dark = frame.dark,
            viewWidth = width.takeIf { it > 0 } ?: canvas.width,
            viewHeight = height.takeIf { it > 0 } ?: canvas.height,
            project = project,
        )
        syncVehicleAccessibility(followPainter.vehicleSpec)
        return rendered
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
        renderer = null
        if (fleetEntries.isEmpty()) {
            fleetLayout.clear()
            motionCache = emptyMap()
        } else if (motionCache.size > activeFleetKeys.size) {
            motionCache = motionCache.filterKeys { it in activeFleetKeys }
        }
        VehicleGlyphCache.trim()
        FollowMarkerSprites.trim()
    }

    internal fun release() {
        released = true
        buildGeneration++
        cancelPendingPanCallback()
        cancelPendingRedraw()
        pendingAnswers.clear()
        pendingReselect = false
        pendingMaxEngineTime = null
        lastScheduledScope = FleetScope.Off
        load?.cancel()
        load = null
        renderer = null
        cachedProjectorMap = null
        bulkProjector = null
        pointProjector = null
        continuityState = FleetContinuitySnapshot.OFF
        fleetLayout.clear()
        motionCache = emptyMap()
        fleetEntries = emptyList()
        activeFleetKeys = emptySet()
        fleet = VehicleDrawing(emptyList(), 0, fleetLayout)
        lastSelectLat = Double.NaN
        lastSelectLon = Double.NaN
    }

    override fun onDetachedFromWindow() {
        cancelPendingPanCallback()
        cancelPendingRedraw()
        if (!scope.isActive) release()
        super.onDetachedFromWindow()
    }

    /** A pin is grabbed above its geographic tip. Pan, pinch, tilt and long press pass through elsewhere. */
    private fun pinAt(frame: MapFrame, x: Float, y: Float): Boolean? {
        val projection = map?.projection ?: return null
        fun hit(place: Place?): Boolean {
            if (place == null || !place.pos.usable()) return false
            val point = projection.toScreenLocation(place.pos.latLng())
            return abs(x - point.x) <= 21 * dp && y in (point.y - 44 * dp)..(point.y + dp * 3)
        }
        return when {
            hit(frame.destination) -> false
            hit(frame.origin) -> true
            else -> null
        }
    }

    fun select(at: PointF, exact: Boolean = false): Boolean {
        val frame = data ?: return false
        val pin = pinAt(frame, at.x, at.y)
        if (pin != null) {
            val place = (if (pin) frame.origin else frame.destination) ?: return false
            frame.onPlace(place)
            return true
        }
        val rideMarker = followPainter.hitVehicle(at, dp, exact)
        if (rideMarker != null) {
            val listener = frame.onFollowVehicle
            if (listener != null && rideMarker.tapMessage.isNotEmpty()) {
                listener.invoke(rideMarker.tapMessage)
                return true
            }
        }
        val vehicle: Vehicle = fleet.hit(at, dp, exact) ?: return false
        frame.onVehicle(vehicle)
        return true
    }

    override fun getAccessibilityNodeProvider(): AccessibilityNodeProvider = accessibilityProvider

    override fun dispatchHoverEvent(event: MotionEvent): Boolean {
        val manager = context.getSystemService(AccessibilityManager::class.java)
        if (manager?.isTouchExplorationEnabled == true && exposedVehicleLabel != null) {
            val hit = followPainter.hitVehicle(PointF(event.x, event.y), dp) != null
            val targetId = if (hit) VIRTUAL_VEHICLE_ID else AccessibilityNodeProvider.HOST_VIEW_ID
            when (event.action) {
                MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> {
                    if (targetId != hoveredVirtualId) {
                        val old = hoveredVirtualId
                        hoveredVirtualId = targetId
                        if (targetId == VIRTUAL_VEHICLE_ID) sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_HOVER_ENTER)
                        if (old == VIRTUAL_VEHICLE_ID) sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_HOVER_EXIT)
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
        @Suppress("DEPRECATION")
        val event = AccessibilityEvent.obtain(eventType)
        event.packageName = context.packageName
        event.className = FollowVehicleSpec::class.java.name
        event.setSource(this, virtualViewId)
        followPainter.vehicleSpec?.accessibilityLabel?.let { event.contentDescription = it }
        p.requestSendAccessibilityEvent(this, event)
    }

    /** Exposes only the active-ride `.route-veh` pill to TalkBack; `.user-dot` and `.route-now` stay hidden like web. */
    private inner class FollowAccessibilityProvider : AccessibilityNodeProvider() {
        override fun createAccessibilityNodeInfo(virtualViewId: Int): AccessibilityNodeInfo? {
            val spec = followPainter.vehicleSpec
            val hasVehicle = spec != null && !followPainter.vehicleBounds.isEmpty
            if (virtualViewId == HOST_VIEW_ID) {
                @Suppress("DEPRECATION")
                val host = AccessibilityNodeInfo.obtain(this@MapMarkers)
                onInitializeAccessibilityNodeInfo(host)
                host.isImportantForAccessibility = false
                if (hasVehicle) host.addChild(this@MapMarkers, VIRTUAL_VEHICLE_ID)
                return host
            }
            if (virtualViewId != VIRTUAL_VEHICLE_ID || !hasVehicle) return null

            val bounds = followPainter.vehicleBounds
            val minTouch = 48f * dp
            val padX = max(0f, (minTouch - bounds.width()) * 0.5f)
            val padY = max(0f, (minTouch - bounds.height()) * 0.5f)
            val parentRect = Rect(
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
                @Suppress("DEPRECATION")
                setBoundsInParent(parentRect)
                setBoundsInScreen(screenRect)
                addAction(
                    if (isAccessibilityFocused) AccessibilityNodeInfo.AccessibilityAction.ACTION_CLEAR_ACCESSIBILITY_FOCUS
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
            val spec = followPainter.vehicleSpec ?: return false
            return when (action) {
                AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS -> {
                    if (focusedVirtualId == VIRTUAL_VEHICLE_ID) return false
                    focusedVirtualId = VIRTUAL_VEHICLE_ID
                    invalidate()
                    sendVirtualEvent(VIRTUAL_VEHICLE_ID, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED)
                    true
                }
                AccessibilityNodeInfo.ACTION_CLEAR_ACCESSIBILITY_FOCUS -> {
                    if (focusedVirtualId != VIRTUAL_VEHICLE_ID) return false
                    focusedVirtualId = HOST_VIEW_ID
                    invalidate()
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

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val frame = data ?: return false
        val controller = map ?: return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (frame.onPinMove == null) return false
                dragged = pinAt(frame, event.x, event.y) ?: return false
                press.set(event.x, event.y)
                moving = false
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (dragged == null) return false
                if (!moving && hypot(event.x - press.x, event.y - press.y) > touchSlop) {
                    moving = true
                    frame.onGesture()
                    parent.requestDisallowInterceptTouchEvent(true)
                    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                }
                if (moving) {
                    drag.set(event.x, (event.y - dp * 30).coerceIn(0f, height.toFloat()))
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                val start = dragged ?: return false
                val place = if (start) frame.origin else frame.destination
                if (moving) {
                    frame.onPinMove?.invoke(start, controller.projection.fromScreenLocation(drag).coord())
                } else if (place != null) {
                    performClick()
                    frame.onPlace(place)
                }
                clearDrag()
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> clearDrag()
        }
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    private fun clearDrag() {
        parent?.requestDisallowInterceptTouchEvent(false)
        dragged = null
        moving = false
        invalidate()
    }

    companion object {
        internal const val VIRTUAL_VEHICLE_ID = 1
    }
}
