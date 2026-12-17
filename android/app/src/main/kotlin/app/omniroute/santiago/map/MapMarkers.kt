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
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Trip
import kante.v1.Vehicle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt

/** The moving layer stays out of the tile renderer and never invalidates a static map. */
internal class MapMarkers(
    context: Context,
    private val scope: CoroutineScope,
    private val allowMeshes: Boolean,
) : View(context) {
    var map: MapLibreMap? = null
    var tunnels: TunnelNetwork? = null
        set(value) {
            if (field === value) return
            field = value
            invalidate()
        }
    var running = false
        set(value) {
            field = value
            if (value) invalidate()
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
    private val fleetContinuity = FleetContinuity()
    private val fleetLayout = FleetLayout()
    private var fleet = VehicleDrawing(emptyList(), 0, fleetLayout)
    private var motionCache: Map<VehicleKey, CachedMotion> = emptyMap()
    private var fleetEntries: List<Pair<VehicleKey, Long>> = emptyList()
    private var activeFleetKeys: Set<VehicleKey> = emptySet()
    private var fleetReceived = 0L
    private var tripReceived = 0L
    private var lastSelectLat = Double.NaN
    private var lastSelectLon = Double.NaN
    private var renderer: VehicleRenderer3d? = null
    private var load: Job? = null

    private data class CachedMotion(
        val vehicle: Vehicle,
        val engineTime: Int?,
        val selected: Boolean,
        val sourceTrip: Trip?,
        val receivedAt: Long,
        val details: PlatformDetails?,
        val motion: VehicleMotion,
    )

    private val followMarkers = FollowMarkerController()
    private val followPainter = FollowMarkerPainter()
    private var exposedVehicleLabel: String? = null
    private var focusedVirtualId: Int = AccessibilityNodeProvider.HOST_VIEW_ID
    private var hoveredVirtualId: Int = AccessibilityNodeProvider.HOST_VIEW_ID
    private val locationOnScreen = IntArray(2)
    private val accessibilityProvider by lazy(LazyThreadSafetyMode.NONE) { FollowAccessibilityProvider() }

    private fun effectiveReducedMotion(frame: MapFrame): Boolean =
        frame.reducedMotion || !ValueAnimator.areAnimatorsEnabled()

    private fun refreshActiveFleetKeys(nowMs: Long): Boolean {
        if (fleetEntries.isEmpty()) {
            if (activeFleetKeys.isEmpty()) return false
            activeFleetKeys = emptySet()
            return true
        }
        var expiredAny = false
        for (entry in fleetEntries) {
            if (entry.first in activeFleetKeys && nowMs - entry.second >= VEHICLE_EXPIRE_MS) {
                expiredAny = true
                break
            }
        }
        if (!expiredAny) return false
        val remaining = HashSet<VehicleKey>(fleetEntries.size)
        for (entry in fleetEntries) {
            if (nowMs - entry.second < VEHICLE_EXPIRE_MS) remaining.add(entry.first)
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

    private fun scheduleFleetBuild(frame: MapFrame, newAnswer: Boolean, nowMs: Long) {
        load?.cancel()
        load = null
        val overlay = frame.overlay
        val (centerLat, centerLon) = viewportCenter(frame)
        lastSelectLat = centerLat
        lastSelectLon = centerLon
        val members = fleetContinuity.resolve(
            nextScope = scopeOf(frame),
            vehicles = frame.vehicles,
            vehicleTime = frame.vehicleTime,
            receivedAt = fleetReceived,
            newAnswer = newAnswer,
            nowMs = nowMs,
            centerLat = centerLat,
            centerLon = centerLon,
            overlayKey = overlay?.key,
            overlayFocus = overlay?.focus,
            routeTrip = frame.route.trip.takeIf { overlay == null },
            tripReceivedAt = tripReceived,
            journeyKeys = journeyKeysOf(frame),
            alreadyShown = fleetLayout.trackedKeys(),
            knownPositions = fleetLayout.snapshotPositions(),
            maxVehicles = FLEET_MAX_VEHICLES,
        )
        if (members.isEmpty()) {
            fleetLayout.clear()
            motionCache = emptyMap()
            fleet = VehicleDrawing(emptyList(), fleetReceived, fleetLayout)
            fleetEntries = emptyList()
            activeFleetKeys = emptySet()
            return
        }
        val prevCache = motionCache
        val received = fleetReceived
        val dark = frame.dark
        val appContext = context.applicationContext
        load = scope.launch {
            val (drawing, nextCache, entries) = withContext(Dispatchers.Default) {
                val needsMarks = members.any {
                    it.selected || it.sourceTrip != null || it.vehicle.line.mode == Mode.MODE_TRAM
                }
                val marks = if (needsMarks) platformIndex(appContext)?.details else null
                val nextMap = HashMap<VehicleKey, CachedMotion>(members.size)
                val motions = ArrayList<VehicleMotion>(members.size)
                for (m in members) {
                    val k = if (m.vehicle.tripId.isNotBlank()) m.vehicle.key else null
                    val cached = if (k != null) prevCache[k] else null
                    val motion = if (cached != null &&
                        cached.vehicle == m.vehicle &&
                        cached.engineTime == m.engineTime &&
                        cached.selected == m.selected &&
                        cached.sourceTrip == m.sourceTrip &&
                        cached.receivedAt == m.receivedAt &&
                        cached.details === marks
                    ) {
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
                        nextMap[k] = CachedMotion(
                            vehicle = m.vehicle,
                            engineTime = m.engineTime,
                            selected = m.selected,
                            sourceTrip = m.sourceTrip,
                            receivedAt = m.receivedAt,
                            details = marks,
                            motion = motion,
                        )
                    }
                }
                val entries = motions.mapNotNull { motion ->
                    val k = motion.vehicle.key
                    if (k.tripId.isBlank()) null else k to (motion.receivedAt ?: received)
                }
                val drawing = VehicleDrawing(motions, received).also { it.prewarm(dp, dark) }
                Triple(drawing, nextMap, entries)
            }
            drawing.attachLayout(fleetLayout)
            fleet = drawing
            motionCache = nextCache
            fleetEntries = entries
            val finishedAt = SystemClock.elapsedRealtime()
            val fresh = HashSet<VehicleKey>(entries.size)
            for (entry in entries) {
                if (finishedAt - entry.second < VEHICLE_EXPIRE_MS) fresh.add(entry.first)
            }
            activeFleetKeys = fresh
            data?.let { bindFollowMarkers(it, finishedAt) }
            invalidate()
        }
    }

    fun bind(frame: MapFrame) {
        val old = data
        data = frame
        val nowMs = SystemClock.elapsedRealtime()
        val scopeChanged = old == null || scopeOf(old) != scopeOf(frame)
        val changed = old == null || old.vehicleTime != frame.vehicleTime || old.vehicles != frame.vehicles
        val tripChanged = old == null || old.route.trip != frame.route.trip
        val journeyChanged = old == null || journeyKeysOf(old) != journeyKeysOf(frame)
        if (scopeChanged || changed || tripChanged || journeyChanged || old.overlay != frame.overlay) {
            if (changed || scopeChanged) fleetReceived = frame.overlay?.line?.received ?: nowMs
            if (tripChanged) tripReceived = nowMs
            scheduleFleetBuild(frame, newAnswer = changed, nowMs = nowMs)
        }
        refreshActiveFleetKeys(nowMs)
        val followChanged = bindFollowMarkers(frame, nowMs)
        if (old == null || followChanged || old.dark != frame.dark || old.heading != frame.heading ||
            old.userLocation != frame.userLocation || old.accuracy != frame.accuracy ||
            old.follow != frame.follow || old.reducedMotion != frame.reducedMotion ||
            old.searchPins != frame.searchPins ||
            (frame.searchPins && old.places.isEmpty() != frame.places.isEmpty()) ||
            old.origin != frame.origin || old.destination != frame.destination || old.hikePins != frame.hikePins ||
            old.vehicles != frame.vehicles || old.route.trip != frame.route.trip || old.overlay != frame.overlay) invalidate()
    }

    fun followPoint(key: VehicleKey, ahead: Double): Coord? = fleet.followPoint(key, ahead)

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val controller = map ?: return
        val frame = data ?: return
        val position = controller.cameraPosition
        val target = position.target
        if (target != null && frame.vehicles.size > FLEET_MAX_VEHICLES && load?.isActive != true &&
            lastSelectLat.isFinite() && lastSelectLon.isFinite()
        ) {
            val dx = (target.longitude - lastSelectLon) * cos(Math.toRadians(target.latitude))
            val movedM = METRES_PER_DEG * hypot(dx, target.latitude - lastSelectLat)
            if (movedM > 800.0) {
                scheduleFleetBuild(frame, newAnswer = false, nowMs = SystemClock.elapsedRealtime())
            }
        }
        val scale = dp * 2.0.pow(position.zoom) / 78271.51696
        val metres = (scale / cos(Math.toRadians(position.target?.latitude ?: 47.0))).toFloat()
        val bodies = if (allowMeshes && canvas.isHardwareAccelerated && position.zoom >= 15 && position.tilt >= 3) {
            renderer ?: VehicleRenderer3d(dp).also { renderer = it }
        } else null
        fleet.placesInFocus = frame.searchPins && (frame.places.isNotEmpty() || frame.selectedPlace != null)
        val again = fleet.draw(canvas, controller, dp, metres, position.zoom, position.tilt, frame.dark, bodies, tunnels)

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

        val nowMs = SystemClock.elapsedRealtime()
        if (refreshActiveFleetKeys(nowMs)) {
            bindFollowMarkers(frame, nowMs)
        }
        val rendered = drawFollowMarkers(
            canvas = canvas,
            frame = frame,
            scale = scale,
            bearingDeg = position.bearing.toFloat(),
            nowMs = nowMs,
        ) { coord -> controller.projection.toScreenLocation(coord.latLng()) }

        frame.hikePins?.cursor?.let { trailPoint(it, 8f) }
        val followBusy = rendered.animating && !effectiveReducedMotion(frame)
        if (running && isShown && (again || followBusy)) {
            val animatorsOn = !effectiveReducedMotion(frame)
            // Still check for departures and expiry when all visible vehicles are dwelling.
            val delayMs = when {
                animatorsOn && (fleet.animating || followBusy) -> 33L
                again -> 1000L
                else -> -1L
            }
            if (delayMs >= 0L) postInvalidateDelayed(delayMs)
        }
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
        }
        VehicleGlyphCache.trim()
        FollowMarkerSprites.trim()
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
