package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.RadialGradient
import android.graphics.Shader
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import app.omniroute.santiago.kante.lat
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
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
import kotlin.math.pow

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
    init { VehicleGlyphCache.configure(lowMemory = !allowMeshes) }
    private val ink = Color.rgb(20, 22, 26)
    private val paper = Color.rgb(242, 243, 245)
    private val sun = Color.rgb(255, 211, 75)
    private val blue = Color.rgb(10, 132, 255)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val beam = RadialGradient(0f, 0f, 57f, 0x990a84ff.toInt(), 0x000a84ff, Shader.TileMode.CLAMP)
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
    private var fleet = VehicleDrawing(emptyList(), 0)
    private var fleetReceived = 0L
    private var tripReceived = 0L
    private var renderer: VehicleRenderer3d? = null
    private var load: Job? = null

    fun bind(frame: MapFrame) {
        val old = data
        data = frame
        val changed = old == null || old.vehicleTime != frame.vehicleTime || old.vehicles != frame.vehicles
        val tripChanged = old == null || old.route.trip != frame.route.trip
        if (changed || tripChanged || old.overlay != frame.overlay) {
            load?.cancel()
            if (changed) fleetReceived = frame.overlay?.line?.received ?: SystemClock.elapsedRealtime()
            if (tripChanged) tripReceived = SystemClock.elapsedRealtime()
            val received = fleetReceived
            val tripAt = tripReceived
            val overlay = frame.overlay
            if (frame.vehicles.isEmpty() && frame.route.trip == null && overlay?.focus == null) {
                fleet = VehicleDrawing(emptyList(), received)
            } else {
                load = scope.launch {
                    val next = withContext(Dispatchers.Default) {
                        val trip = frame.route.trip.takeIf { overlay == null }
                        val selected = overlay?.focus
                        val marks = if (selected != null || trip != null || frame.vehicles.any { it.line.mode == Mode.MODE_TRAM })
                            platformIndex(context.applicationContext)?.details
                        else null
                        val list = frame.vehicles.asSequence().filter { v ->
                            (overlay?.key == null || v.key != overlay.key) &&
                                ((v.hasPoint() && v.point.usable()) || (v.from.usable() && v.to.usable()))
                        }.take(300).map { v ->
                            VehicleMotion(v, frame.vehicleTime,
                                trip != null && v.tripId == trip.tripId && v.serviceDate == trip.serviceDate,
                                details = marks)
                        }.toMutableList()
                        // Reserve the focused vehicle even when a busy viewport exceeds the normal cap.
                        if (selected != null) {
                            list.add(VehicleMotion(selected.vehicle, selected.time, true, selected.trip, selected.received, marks))
                        } else if (trip != null && list.none { it.selected }) {
                            trip.mapVehicle()?.let { list.add(VehicleMotion(it, trip.position.t, true, trip, tripAt, marks)) }
                        }
                        VehicleDrawing(list, received).also { it.prewarm(dp, frame.dark) }
                    }
                    fleet = next
                    invalidate()
                }
            }
        }
        if (old == null || old.dark != frame.dark || old.heading != frame.heading ||
            old.userLocation != frame.userLocation || old.accuracy != frame.accuracy ||
            old.origin != frame.origin || old.destination != frame.destination || old.hikePins != frame.hikePins ||
            old.vehicles != frame.vehicles || old.route.trip != frame.route.trip || old.overlay != frame.overlay) invalidate()
    }

    fun followPoint(key: VehicleKey, ahead: Double): Coord? = fleet.followPoint(key, ahead)

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val controller = map ?: return
        val frame = data ?: return
        val position = controller.cameraPosition
        val scale = dp * 2.0.pow(position.zoom) / 78271.51696
        val metres = (scale / cos(Math.toRadians(position.target?.latitude ?: 47.0))).toFloat()
        val bodies = if (allowMeshes && canvas.isHardwareAccelerated && position.zoom >= 15 && position.tilt >= 3) {
            renderer ?: VehicleRenderer3d(dp).also { renderer = it }
        } else null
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
        val user = frame.userLocation
        if (user != null && user.usable()) {
            val p = controller.projection.toScreenLocation(user.latLng())
            val save = canvas.save()
            canvas.translate(p.x, p.y)
            canvas.scale(dp, dp)
            val accuracy = frame.accuracy
            if (accuracy != null && accuracy.isFinite() && accuracy > 0) {
                // Coordinates inside this canvas save are in dp, whereas scale is in screen pixels.
                val radius = accuracy * scale / dp / cos(Math.toRadians(user.lat))
                if (radius in 12.0..(2.0 * maxOf(width, height) / dp)) {
                    paint.style = Paint.Style.STROKE
                    paint.color = 0x730a84ff
                    paint.strokeWidth = 1f
                    canvas.drawCircle(0f, 0f, radius.toFloat(), paint)
                }
            }
            paint.style = Paint.Style.FILL
            paint.color = 0x360a84ff
            canvas.drawCircle(0f, 0f, 22f, paint)
            if (frame.heading != null && frame.heading.isFinite()) {
                canvas.rotate(frame.heading - position.bearing.toFloat())
                paint.color = Color.WHITE
                paint.shader = beam
                canvas.drawArc(-57f, -57f, 57f, 57f, -120f, 60f, true, paint)
                paint.shader = null
            }
            paint.color = Color.WHITE
            paint.setShadowLayer(3f, 0f, 1f, 0x66000000)
            canvas.drawCircle(0f, 0f, 11f, paint)
            paint.clearShadowLayer()
            paint.color = blue
            canvas.drawCircle(0f, 0f, 7.5f, paint)
            canvas.restoreToCount(save)
        }
        frame.hikePins?.cursor?.let { trailPoint(it, 8f) }
        if (running && again && isShown) {
            // Still check for departures and expiry when all visible vehicles are dwelling.
            postInvalidateDelayed(if (fleet.animating && ValueAnimator.areAnimatorsEnabled()) 33L else 1000L)
        }
    }

    fun trimMeshes() {
        renderer = null
        VehicleGlyphCache.trim()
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
        val vehicle: Vehicle = fleet.hit(at, dp, exact) ?: return false
        frame.onVehicle(vehicle)
        return true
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
}
