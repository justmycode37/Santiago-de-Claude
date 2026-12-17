package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.RectF
import android.graphics.Typeface
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineClock
import kante.v1.Coord
import kante.v1.LiveState
import kante.v1.Vehicle
import org.maplibre.android.maps.MapLibreMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private const val CORNER_KAPPA_INV = 1f - 0.55228475f
private const val QUEUE_NEAR_REACH_M = 260f
private val NEXT_SNAPSHOT_ID = AtomicLong(1L)
private val SECTOR_TYPEFACE: Typeface by lazy(LazyThreadSafetyMode.PUBLICATION) {
    Typeface.create("sans-serif-medium", Typeface.BOLD)
}

/**
 * Project the whole fleet once per frame. Below zoom 15 vehicles render as circular mode badges;
 * from zoom 15 they draw as true-scale articulated 2D or tilted 3D bodies with floating circular
 * mode badges (icon at z15, icon + line pill from z16, plus headsign from z17), matching
 * src/app/live-vehicles.ts and src/app/sprites.ts.
 */
internal class VehicleDrawing(
    motions: List<VehicleMotion>,
    private val received: Long,
    private var layout: FleetLayout = FleetLayout(),
) {
    private val snapshotId = NEXT_SNAPSHOT_ID.getAndIncrement()

    private class Drawn(val motion: VehicleMotion, val slotKey: FleetSlotKey) {
        val bg = Color.parseColor(motion.colors.bg)
        val fg = Color.parseColor(motion.colors.fg)
        val day = Color.parseColor(motion.colors.line)
        val night = Color.parseColor(motion.colors.dline)
        val edgeLight = shadeVehicle(bg, 0.55f)
        val edgeDark = shadeVehicle(night, 0.55f)
        val roofLight = shadeVehicle(bg, 1.22f)
        val roofDark = shadeVehicle(night, 1.22f)
        val glyph = vehicleGlyph(motion.vehicle.line.mode)
        val extra = motion.vehicle.extra
        val live: Boolean = run {
            val v = motion.vehicle
            val state = if (v.hasLiveInfo() && v.liveInfo.state != LiveState.LIVE_STATE_UNSPECIFIED) {
                v.liveInfo.state
            } else {
                v.live
            }
            state != LiveState.LIVE_STATE_STALE && state != LiveState.LIVE_STATE_TIMETABLE
        }
        val iconLight = VehicleBadgeKey(glyph, bg, fg, "", extra, dark = false)
        val iconDark = VehicleBadgeKey(glyph, bg, fg, "", extra, dark = true)
        val pillLight = VehicleBadgeKey(glyph, bg, fg, motion.label, extra, dark = false)
        val pillDark = VehicleBadgeKey(glyph, bg, fg, motion.label, extra, dark = true)
        private val headsign = motion.vehicle.headsign.trim().take(VehicleGlyphMetrics.HEADSIGN_MAX_CHARS)
        val headsignLight = if (headsign.isEmpty()) null else VehicleHeadsignKey("→ $headsign", dark = false)
        val headsignDark = if (headsign.isEmpty()) null else VehicleHeadsignKey("→ $headsign", dark = true)

        val badge = RectF()
        val hitSegments = FloatArray(max(1, motion.body.cars) * 4)
        val hitHalves = FloatArray(max(1, motion.body.cars))
        var hitCount = 0
        var activeOffset = 0
        var shownState: ShownState? = null
        var backMetres = 0.0
        var wasNear = true
        var near = false
        var sampledBody = false
        var show = false
        var moving = false
        var expired = false
        var dim = false
        var aside = false
        var raised = false
        var bodyWidth = 0f
        var anchorX = 0f
        var anchorY = 0f
        var badgeTop = 0f

        fun iconKey(dark: Boolean) = if (dark) iconDark else iconLight
        fun pillKey(dark: Boolean) = if (dark) pillDark else pillLight
        fun headsignKey(dark: Boolean) = if (dark) headsignDark else headsignLight
        fun edge(dark: Boolean) = if (dark) edgeDark else edgeLight
        fun roof(dark: Boolean) = if (dark) roofDark else roofLight

        fun clearFrame() {
            badge.setEmpty()
            hitCount = 0
            raised = false
            bodyWidth = 0f
            badgeTop = 0f
        }

        fun setPointHit(x: Float, y: Float, half: Float) {
            hitSegments[0] = x
            hitSegments[1] = y
            hitSegments[2] = x
            hitSegments[3] = y
            hitHalves[0] = half
            hitCount = 1
        }
    }

    private var drawn = false
    private var lastReducedMotion = false
    // Keep vehicles moving behind a place list. Its pins take label priority just
    // like a focused ride does, without removing or rebuilding the live fleet.
    var placesInFocus = false
    var animating = false
        private set
    internal val vehicleCount: Int get() = pieces.size
    private val pieces: List<Drawn>
    private val slotKeys: Set<FleetSlotKey>
    init {
        val sorted = motions.sortedBy { it.selected }
        val assigned = HashSet<FleetSlotKey>(sorted.size)
        val list = ArrayList<Drawn>(sorted.size)
        for (i in sorted.indices) {
            val motion = sorted[i]
            val candidate = slotKeyFor(motion.vehicle, snapshotId, i)
            val key = if (assigned.add(candidate)) candidate else FleetSlotKey.Transient(snapshotId, i).also { assigned.add(it) }
            list.add(Drawn(motion, key))
        }
        pieces = list
        slotKeys = assigned
    }
    private val centerCoordinates = DoubleArray(pieces.size * 2)
    private val centerPixels = DoubleArray(pieces.size * 2)
    private var activeCoordinates = DoubleArray(0)
    private var activePixels = DoubleArray(0)
    private val maxCars = motions.maxOfOrNull { it.body.cars } ?: 0
    private val carBx = FloatArray(maxCars)
    private val carBy = FloatArray(maxCars)
    private val carFx = FloatArray(maxCars)
    private val carFy = FloatArray(maxCars)
    private val carUx = FloatArray(maxCars)
    private val carUy = FloatArray(maxCars)
    private val carLen = FloatArray(maxCars)
    private val carUnder = BooleanArray(maxCars)
    private val carValid = BooleanArray(maxCars)

    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = SECTOR_TYPEFACE
        textAlign = Paint.Align.CENTER
    }
    private val path = Path()
    private val dst = RectF()
    private val anchorBuf = FloatArray(2)
    private val ink = 0xff14161a.toInt()
    private var cachedDashKey = -1
    private var cachedDash: DashPathEffect? = null

    private val selectedEntry = pieces.lastOrNull { it.motion.selected }
    private val selected = selectedEntry?.motion
    private val aim = DoubleArray(selected?.len ?: 0)

    /** Bind a retained [FleetLayout] on the UI thread when swapping snapshots in [MapMarkers]. */
    internal fun attachLayout(shared: FleetLayout) {
        layout = shared
        shared.retain(slotKeys)
    }

    internal fun containsKey(key: VehicleKey): Boolean = FleetSlotKey.Stable(key) in slotKeys

    /** Optional off-main-thread warmup for distinct icon and pill badges in this fleet snapshot. */
    fun prewarm(density: Float, dark: Boolean) {
        if (pieces.isEmpty()) return
        val cap = min(pieces.size * 2, 48)
        val seen = HashSet<VehicleBadgeKey>(cap)
        val keys = ArrayList<VehicleBadgeKey>(cap)
        for (item in pieces) {
            val icon = item.iconKey(dark)
            if (seen.add(icon)) keys.add(icon)
        }
        for (item in pieces) {
            val pill = item.pillKey(dark)
            if (seen.add(pill)) keys.add(pill)
        }
        VehicleGlyphCache.prewarm(keys, density, maxNew = 48)
    }

    /** The camera follows the actual glided, queue-adjusted centre, even outside the last drawn frame. */
    fun followPoint(key: VehicleKey, ahead: Double): Coord? =
        followPointAt(key, ahead, SystemClock.elapsedRealtime(), EngineClock.engineNow(), lastReducedMotion)

    internal fun followPointAt(
        key: VehicleKey,
        ahead: Double,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = lastReducedMotion,
    ): Coord? {
        val entry = selectedEntry?.takeIf { it.motion.vehicle.key == key } ?: return null
        val motion = entry.motion
        val receivedAt = motion.receivedAt ?: received
        val expired = if (motion.sourceTrip != null) {
            isTripSubstituteExpired(motion.sourceTrip, receivedAt, nowMs, engineNowS)
        } else {
            nowMs - receivedAt >= VEHICLE_EXPIRE_MS
        }
        if (expired) return null
        val seconds = motion.elapsedAt(engineNowS, nowMs - receivedAt)
        return layout.sampleFollowPoint(
            key = entry.slotKey,
            motion = motion,
            tNow = motion.answerTime + seconds,
            aheadSeconds = if (reducedMotion) 0.0 else ahead,
            out = aim,
        )
    }

    fun draw(
        canvas: Canvas,
        map: MapLibreMap,
        density: Float,
        pxPerMetre: Float,
        zoom: Double,
        tilt: Double,
        dark: Boolean,
        bodies: VehicleRenderer3d?,
        tunnels: TunnelNetwork?,
        reducedMotion: Boolean = false,
        nowMs: Long = SystemClock.elapsedRealtime(),
        engineNowS: Double = EngineClock.engineNow(),
        projector: ((DoubleArray, DoubleArray) -> Unit)? = null,
    ): Boolean {
        val view = if (bodies == null || zoom < VehicleGlyphMetrics.BODY_MIN_ZOOM) null else {
            map.projection3d(map.cameraPosition, canvas.width, canvas.height, density)
        }
        return drawProjected(
            canvas = canvas,
            density = density,
            pxPerMetre = pxPerMetre,
            zoom = zoom,
            tilt = tilt,
            dark = dark,
            bodies = bodies,
            tunnels = tunnels,
            view3d = view,
            nowMs = nowMs,
            engineNowS = engineNowS,
            reducedMotion = reducedMotion,
            project = projector ?: { coords, out -> map.projection.toScreenLocations(coords, out) },
        )
    }

    /**
     * Core frame renderer decoupled from [MapLibreMap] JNI so Robolectric and JVM tests can verify
     * 2D/3D drawing, badges, tunnels, staleness, reduced motion, and hit footprints directly.
     */
    internal fun drawProjected(
        canvas: Canvas,
        density: Float,
        pxPerMetre: Float,
        zoom: Double,
        @Suppress("UNUSED_PARAMETER") tilt: Double,
        dark: Boolean,
        bodies: VehicleRenderer3d?,
        tunnels: TunnelNetwork?,
        view3d: MapProjection3d?,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = false,
        project: (DoubleArray, DoubleArray) -> Unit,
    ): Boolean {
        drawn = false
        animating = false
        lastReducedMotion = reducedMotion
        if (pieces.isEmpty()) return false
        layout.beginFrame()
        val canvasW = canvas.width
        val canvasH = canvas.height
        val hasBounds = canvasW > 0 && canvasH > 0

        var available = false
        for (i in pieces.indices) {
            val item = pieces[i]
            val receivedAt = item.motion.receivedAt ?: received
            val age = nowMs - receivedAt
            item.show = false
            item.near = false
            item.sampledBody = false
            item.moving = false
            item.backMetres = 0.0
            item.expired = if (item.motion.sourceTrip != null) {
                isTripSubstituteExpired(item.motion.sourceTrip, receivedAt, nowMs, engineNowS)
            } else {
                age >= VEHICLE_EXPIRE_MS
            }
            item.dim = age >= VEHICLE_DIM_MS || !item.live || item.motion.estimate
            item.aside = (placesInFocus || selected != null) && !item.motion.selected
            if (item.expired) {
                centerCoordinates[2 * i] = 0.0
                centerCoordinates[2 * i + 1] = 0.0
                continue
            }
            available = true
            val seconds = item.motion.elapsedAt(engineNowS, age)
            val tNow = item.motion.answerTime + seconds
            val state = if (layout.shouldStepThisFrame(
                    i, item.slotKey, item.wasNear || !hasBounds, item.motion.selected,
                    item.motion, nowMs, reducedMotion,
                )
            ) {
                layout.stepVehicle(item.slotKey, item.motion, tNow, nowMs, reducedMotion)
            } else {
                layout.shownState(item.slotKey)
                    ?: layout.stepVehicle(item.slotKey, item.motion, tNow, nowMs, reducedMotion)
            }
            item.shownState = state
            item.moving = !reducedMotion && state.moving
            centerCoordinates[2 * i] = state.lat
            centerCoordinates[2 * i + 1] = state.lon
        }
        if (!available) return false
        project(centerCoordinates, centerPixels)

        val pad = 60f * density
        val wF = canvasW.toFloat()
        val hF = canvasH.toFloat()

        if (zoom < VehicleGlyphMetrics.BODY_MIN_ZOOM) {
            if (hasBounds) {
                for (i in pieces.indices) {
                    val item = pieces[i]
                    if (item.expired) continue
                    val cx = centerPixels[2 * i].toFloat()
                    val cy = centerPixels[2 * i + 1].toFloat()
                    item.wasNear = cx in (-wF - pad)..(2f * wF + pad) && cy in (-hF - pad)..(2f * hF + pad)
                }
            }
            drawPictograms(canvas, density, zoom, dark)
            drawn = true
            return true
        }

        // Queue spacing runs on vehicles in or within one viewport / queue-reach margin of the screen.
        val reachX = max(wF, QUEUE_NEAR_REACH_M * pxPerMetre)
        val reachY = max(hF, QUEUE_NEAR_REACH_M * pxPerMetre)
        layout.beginPlacement()
        for (i in pieces.indices) {
            val item = pieces[i]
            if (item.expired) continue
            val state = item.shownState ?: continue
            val cx = centerPixels[2 * i].toFloat()
            val cy = centerPixels[2 * i + 1].toFloat()
            val holdPx = layout.heldBackMetres(item.slotKey).toFloat() * pxPerMetre
            val nearMinX = -reachX - pad - holdPx
            val nearMaxX = wF + reachX + pad + holdPx
            val nearMinY = -reachY - pad - holdPx
            val nearMaxY = hF + reachY + pad + holdPx
            val isNear = !hasBounds || item.motion.selected ||
                (cx in nearMinX..nearMaxX && cy in nearMinY..nearMaxY)
            item.wasNear = isNear
            item.near = isNear
            if (isNear) {
                layout.addNearCandidate(i, item.slotKey, item.motion, state)
            }
        }
        layout.solveSpacing(nowMs, reducedMotion)
        for (s in 0 until layout.solvedCount) {
            val piece = pieces[layout.solvedPieceIndex(s)]
            piece.backMetres = layout.solvedBackMetres(s)
            if (!reducedMotion && layout.solvedQueueMoving(s)) piece.moving = true
        }

        // Sample full carriage joints only for vehicles whose shifted bodies can touch the screen.
        var packedDoubles = 0
        for (i in pieces.indices) {
            val item = pieces[i]
            if (item.expired || !item.near) continue
            val cx = centerPixels[2 * i].toFloat()
            val cy = centerPixels[2 * i + 1].toFloat()
            val shiftPx = pad + (item.motion.body.length.toFloat() + item.backMetres.toFloat() + 20f) * pxPerMetre
            val mayTouchScreen = !hasBounds || item.motion.selected ||
                (cx in -shiftPx..(wF + shiftPx) && cy in -shiftPx..(hF + shiftPx))
            if (!mayTouchScreen) {
                item.clearFrame()
                continue
            }
            item.sampledBody = true
            item.activeOffset = packedDoubles
            packedDoubles += item.motion.len
        }
        if (packedDoubles == 0) {
            drawn = true
            return true
        }
        if (activeCoordinates.size != packedDoubles) {
            activeCoordinates = DoubleArray(packedDoubles)
            activePixels = DoubleArray(packedDoubles)
        }
        for (item in pieces) {
            if (!item.sampledBody) continue
            val state = item.shownState ?: continue
            state.rec.owner.sampleBody(
                hop = state.rec,
                share = state.f,
                prevTrack = state.prevTrack,
                backM = item.backMetres,
                out = activeCoordinates,
                start = item.activeOffset,
            )
            val age = nowMs - (item.motion.receivedAt ?: received)
            if (item.motion.selected && zoom >= VehicleGlyphMetrics.DEST_MIN_ZOOM && age < VEHICLE_DIM_MS) {
                val approach = item.motion.approachFor(state.rec)
                if (approach != null &&
                    approach.nearby(activeCoordinates[item.activeOffset], activeCoordinates[item.activeOffset + 1])
                ) {
                    drawSectors(canvas, approach, density, dark, item, project)
                }
            }
        }
        project(activeCoordinates, activePixels)

        val minW = VehicleGlyphMetrics.minBodyWidthDp(zoom) * density
        bodies?.begin()

        for (item in pieces) {
            if (!item.sampledBody) continue
            item.clearFrame()
            val index = item.activeOffset
            val x = activePixels[index].toFloat()
            val y = activePixels[index + 1].toFloat()
            val w = max(item.motion.body.width.toFloat() * pxPerMetre, minW)
            item.bodyWidth = w
            val reachPx = pad + (item.motion.body.length.toFloat() * 0.5f + 10f) * pxPerMetre
            item.show = x in -reachPx..(wF + reachPx) && y in -reachPx..(hF + reachPx)
            if (!item.show) continue
            if (item.moving) animating = true

            val bodyAlpha = when {
                item.aside -> 77  // 0.30
                item.dim -> 140   // 0.55
                else -> 255
            }
            val fill = if (dark) item.night else item.bg
            item.anchorX = x
            item.anchorY = y
            item.badgeTop = w * 0.5f

            if (!item.motion.hasDirection) {
                drawFallbackDisc(canvas, x, y, w * 0.8f, fill, item.edge(dark), bodyAlpha, density)
                item.setPointHit(x, y, w * 0.8f)
            } else {
                var raised = false
                if (view3d != null && bodies != null && item.motion.body.design != null) {
                    val radius = bodies.add(
                        view3d, item.motion, fill, index, activeCoordinates, activePixels,
                        pxPerMetre, zoom, canvasW, canvasH, tunnels, bodyAlpha,
                        item.hitSegments, item.hitHalves, anchorBuf,
                    )
                    if (radius > 0f) {
                        raised = true
                        item.raised = true
                        item.hitCount = bodies.lastHitCount
                        item.anchorX = anchorBuf[0]
                        item.anchorY = anchorBuf[1]
                        item.badgeTop = 2f * density
                    }
                }
                if (!raised) {
                    val detail = zoom >= VehicleGlyphMetrics.DEST_MIN_ZOOM && item.motion.selected
                    val drewCars = drawCars2d(canvas, item, dark, density, pxPerMetre, w, fill, bodyAlpha, tunnels, detail)
                    if (!drewCars) {
                        drawFallbackDisc(canvas, x, y, w * 0.8f, fill, item.edge(dark), bodyAlpha, density)
                        item.setPointHit(x, y, w * 0.8f)
                    }
                }
            }
        }

        bodies?.draw(canvas, dark, 255)

        for (item in pieces) {
            if (item.motion.selected && item.show) {
                val fill = if (dark) item.night else item.bg
                drawFocusRing(canvas, item.anchorX, item.anchorY, max(16f * density, item.bodyWidth * 1.6f), fill, density)
            }
        }

        drawBadges(canvas, density, zoom, dark)
        drawn = true
        return true
    }

    /** Below zoom 15: circular mode pictograms matching src/app/live-vehicles.ts lines 613–640. */
    private fun drawPictograms(canvas: Canvas, density: Float, zoom: Double, dark: Boolean) {
        val scale = VehicleGlyphMetrics.iconScaleBelowBody(zoom)
        val pad = 60f * density
        val marginPx = VehicleGlyphMetrics.BADGE_MARGIN_DP * scale * density
        for (i in pieces.indices) {
            val item = pieces[i]
            if (item.expired) continue
            item.clearFrame()
            val x = centerPixels[2 * i].toFloat()
            val y = centerPixels[2 * i + 1].toFloat()
            item.show = x in -pad..(canvas.width + pad) && y in -pad..(canvas.height + pad)
            if (!item.show) continue
            if (item.moving) animating = true
            val sprite = VehicleGlyphCache.badge(item.iconKey(dark), density) ?: continue
            val drawW = sprite.widthDp * scale * density
            val drawH = sprite.heightDp * scale * density
            val alpha = when {
                item.aside -> 77  // 0.30
                item.dim -> 115   // 0.45
                else -> 255
            }
            dst.set(x - drawW * 0.5f, y - drawH * 0.5f, x + drawW * 0.5f, y + drawH * 0.5f)
            bitmapPaint.alpha = alpha
            canvas.drawBitmap(sprite.bitmap, null, dst, bitmapPaint)
            item.badge.set(dst.left + marginPx, dst.top + marginPx, dst.right - marginPx, dst.bottom - marginPx)
            val hitRadius = max(drawW, drawH) * 0.5f + 4f * density
            item.setPointHit(x, y, hitRadius)
            if (item.motion.selected) {
                val ringColor = if (dark) item.night else item.day
                drawFocusRing(canvas, x, y, max(drawW, drawH) * 0.5f + 6f * density, ringColor, density)
            }
        }
    }

    /**
     * Floating badges over every visible non-aside vehicle at zoom >= 15:
     * circular mode icon at z15, icon + line pill from z16, plus headsign from z17.
     * Matches src/app/live-vehicles.ts lines 715–720 & 849–890 (no collision suppression).
     */
    private fun drawBadges(canvas: Canvas, density: Float, zoom: Double, dark: Boolean) {
        val usePill = zoom >= VehicleGlyphMetrics.VEH_PILL_ZOOM
        val showHeadsign = zoom >= VehicleGlyphMetrics.DEST_MIN_ZOOM
        val badgeScale = VehicleGlyphMetrics.badgeScaleAboveBody(zoom)
        val marginPx = VehicleGlyphMetrics.BADGE_MARGIN_DP * badgeScale * density
        var pillsLeft = VehicleGlyphMetrics.PILL_BUDGET_PER_FRAME
        var headsignsLeft = VehicleGlyphMetrics.HEADSIGN_BUDGET_PER_FRAME

        for (item in pieces) {
            if (!item.show || item.aside) continue
            val key = if (usePill) item.pillKey(dark) else item.iconKey(dark)
            var sprite = VehicleGlyphCache.peekBadge(key, density)
            if (sprite == null) {
                if (!usePill || pillsLeft > 0) {
                    sprite = VehicleGlyphCache.badge(key, density, allowCreate = true)
                    if (usePill) pillsLeft--
                } else {
                    sprite = VehicleGlyphCache.badge(item.iconKey(dark), density, allowCreate = true)
                    animating = true
                }
            }
            val badgeAlpha = if (item.dim) 179 else 255 // 0.70 vs 1.0
            var bottom = item.anchorY - item.badgeTop - 3f * density
            if (sprite != null) {
                val drawW = sprite.widthDp * badgeScale * density
                val drawH = sprite.heightDp * badgeScale * density
                dst.set(item.anchorX - drawW * 0.5f, bottom - drawH, item.anchorX + drawW * 0.5f, bottom)
                bitmapPaint.alpha = badgeAlpha
                canvas.drawBitmap(sprite.bitmap, null, dst, bitmapPaint)
                item.badge.set(dst.left + marginPx, dst.top + marginPx, dst.right - marginPx, dst.bottom - marginPx)
                bottom -= drawH - 2f * density
            }
            if (showHeadsign) {
                val hKey = item.headsignKey(dark)
                if (hKey != null) {
                    var hs = VehicleGlyphCache.peekHeadsign(hKey, density)
                    if (hs == null && headsignsLeft > 0) {
                        hs = VehicleGlyphCache.headsign(hKey, density, allowCreate = true)
                        headsignsLeft--
                    }
                    if (hs != null) {
                        val drawW = hs.widthDp * density
                        val drawH = hs.heightDp * density
                        dst.set(item.anchorX - drawW * 0.5f, bottom - drawH, item.anchorX + drawW * 0.5f, bottom)
                        bitmapPaint.alpha = badgeAlpha
                        canvas.drawBitmap(hs.bitmap, null, dst, bitmapPaint)
                    } else {
                        animating = true
                    }
                }
            }
        }
    }

    /** Focus ring in the line's colour over a pale disc (src/app/live-vehicles.ts focusRing). */
    private fun drawFocusRing(canvas: Canvas, cx: Float, cy: Float, radius: Float, color: Int, density: Float) {
        brush.pathEffect = null
        brush.style = Paint.Style.FILL
        brush.color = color
        brush.alpha = 41 // 0.16 * 255
        canvas.drawCircle(cx, cy, radius, brush)
        brush.style = Paint.Style.STROKE
        brush.strokeWidth = 2.5f * density
        brush.color = color
        brush.alpha = 230 // 0.90 * 255
        canvas.drawCircle(cx, cy, radius, brush)
        brush.style = Paint.Style.FILL
    }

    /** Fallback disc when a vehicle has no direction or degenerate carriages (live-vehicles.ts lines 673–677). */
    private fun drawFallbackDisc(
        canvas: Canvas, cx: Float, cy: Float, radius: Float,
        fill: Int, edge: Int, alpha: Int, density: Float,
    ) {
        brush.pathEffect = null
        brush.style = Paint.Style.FILL
        brush.color = fill
        brush.alpha = alpha
        canvas.drawCircle(cx, cy, radius, brush)
        brush.style = Paint.Style.STROKE
        brush.strokeWidth = 1.2f * density
        brush.color = edge
        brush.alpha = alpha
        canvas.drawCircle(cx, cy, radius, brush)
        brush.style = Paint.Style.FILL
    }

    /** ATLAS locates the individual signs. Never infer a continuous kerb from their positions. */
    private fun drawSectors(
        canvas: Canvas,
        approach: PlatformApproach,
        dp: Float,
        dark: Boolean,
        item: Drawn,
        project: (DoubleArray, DoubleArray) -> Unit,
    ) {
        project(approach.coordinates, approach.pixels)
        text.textSize = 11f * dp
        text.strokeWidth = 3f * dp
        text.strokeJoin = Paint.Join.ROUND
        for (i in approach.labels.indices) {
            val x = approach.pixels[2 * i].toFloat()
            val y = approach.pixels[2 * i + 1].toFloat() - 3f * dp
            if (x !in 0f..canvas.width.toFloat() || y !in 0f..canvas.height.toFloat()) continue
            val letter = approach.labels[i].name
            text.style = Paint.Style.STROKE
            text.color = if (dark) ink else Color.WHITE
            canvas.drawText(letter, x, y, text)
            text.style = Paint.Style.FILL
            text.color = if (dark) item.night else item.day
            canvas.drawText(letter, x, y, text)
        }
        text.style = Paint.Style.FILL
    }

    /**
     * Flat 2D vehicle matching src/app/live-vehicles.ts drawVehicle():
     * grey bellows between articulated parts, soft shadow underneath, rounded cab noses vs squared
     * corners, lighter inset roof, front/rear windscreens, crisp darker outline (dashed and 50%
     * body fill in tunnels), and surveyed door breaks at close zoom for the selected vehicle.
     */
    private fun drawCars2d(
        canvas: Canvas,
        item: Drawn,
        dark: Boolean,
        dp: Float,
        pxPerMetre: Float,
        w: Float,
        fill: Int,
        alpha: Int,
        tunnels: TunnelNetwork?,
        detail: Boolean,
    ): Boolean {
        val body = item.motion.body
        val cars = body.cars
        val onRails = tunnels != null && item.motion.vehicle.line.mode.onRails()
        val maxSpan = (canvas.width + canvas.height).toFloat().coerceAtLeast(1024f)
        val halfGapPx = (body.gap.toFloat() * 0.5f) * pxPerMetre
        val hitHalf = w * 0.5f + 2f * dp

        var validCount = 0
        var anySurface = false
        var anyUnder = false
        for (car in 0 until cars) {
            val frontIdx = item.activeOffset + 2 + car * 2
            val rearIdx = frontIdx + 2
            val fx = activePixels[frontIdx].toFloat()
            val fy = activePixels[frontIdx + 1].toFloat()
            val rx = activePixels[rearIdx].toFloat()
            val ry = activePixels[rearIdx + 1].toFloat()
            val dx = fx - rx
            val dy = fy - ry
            val span = hypot(dx, dy)
            if (!span.isFinite() || span < 0.5f || span > maxSpan) {
                carValid[car] = false
                continue
            }
            val ux = dx / span
            val uy = dy / span
            val inset = min(span * 0.2f, halfGapPx)
            val backInset = if (car == cars - 1) 0f else inset
            val frontInset = if (car == 0) 0f else inset
            val length = span - backInset - frontInset
            if (length < 0.5f) {
                carValid[car] = false
                continue
            }
            val bx = rx + ux * backInset
            val by = ry + uy * backInset
            val pfx = fx - ux * frontInset
            val pfy = fy - uy * frontInset
            val under = onRails && tunnels!!.onTunnel(activeCoordinates, frontIdx)
            carValid[car] = true
            carBx[car] = bx
            carBy[car] = by
            carFx[car] = pfx
            carFy[car] = pfy
            carUx[car] = ux
            carUy[car] = uy
            carLen[car] = length
            carUnder[car] = under
            if (under) anyUnder = true else anySurface = true

            val base = validCount * 4
            item.hitSegments[base] = bx
            item.hitSegments[base + 1] = by
            item.hitSegments[base + 2] = pfx
            item.hitSegments[base + 3] = pfy
            item.hitHalves[validCount] = hitHalf
            validCount++
        }
        if (validCount == 0) return false
        item.hitCount = validCount

        // Middle carriage (odd) or joint between the two middle carriages (even), matching live-vehicles.ts lines 704–706.
        val mid = cars / 2
        if (cars % 2 == 1 && carValid[mid]) {
            item.anchorX = (carBx[mid] + carFx[mid]) * 0.5f
            item.anchorY = (carBy[mid] + carFy[mid]) * 0.5f
        } else if (cars % 2 == 0 && mid > 0 && carValid[mid - 1] && carValid[mid]) {
            item.anchorX = (carBx[mid - 1] + carFx[mid]) * 0.5f
            item.anchorY = (carBy[mid - 1] + carFy[mid]) * 0.5f
        } else {
            for (car in 0 until cars) {
                if (carValid[car]) {
                    item.anchorX = (carBx[car] + carFx[car]) * 0.5f
                    item.anchorY = (carBy[car] + carFy[car]) * 0.5f
                    break
                }
            }
        }

        // 1. Grey bellows between articulated carriages, underneath the bodies (50% alpha in tunnels).
        if (cars > 1) {
            for (pass in 0..1) {
                val under = pass == 1
                path.rewind()
                var hasBellows = false
                for (car in 1 until cars) {
                    if (!carValid[car - 1] || !carValid[car]) continue
                    val jointUnder = carUnder[car - 1] || carUnder[car]
                    if (jointUnder != under) continue
                    path.moveTo(carFx[car], carFy[car])
                    path.lineTo(carBx[car - 1], carBy[car - 1])
                    hasBellows = true
                }
                if (hasBellows) {
                    brush.pathEffect = null
                    brush.style = Paint.Style.STROKE
                    brush.strokeCap = Paint.Cap.BUTT
                    brush.strokeWidth = w * 0.74f
                    brush.color = if (dark) 0xff3a4049.toInt() else 0xff59606b.toInt()
                    brush.alpha = if (under) alpha / 2 else alpha
                    canvas.drawPath(path, brush)
                }
            }
        }

        val corner = w * 0.14f
        val nose = w * 0.36f
        val ins = max(1f * dp, w * 0.2f)
        val glassDepth = max(1.2f * dp, w * 0.2f)
        val glassSide = max(0.8f * dp, w * 0.12f)
        val edge = item.edge(dark)
        val roof = item.roof(dark)
        val glass = if (dark) 0xff9fc3ea.toInt() else 0xff1c2a3d.toInt()

        // 2. Soft drop shadow underneath surface carriages.
        if (anySurface) {
            val dy = min(1.5f * dp, w * 0.08f)
            path.rewind()
            for (car in 0 until cars) {
                if (!carValid[car] || carUnder[car]) continue
                val rb = if (car == cars - 1 && body.twoCabs) nose else corner
                val rf = if (car == 0) nose else corner
                appendCarPath(path, carBx[car], carBy[car] + dy, carUx[car], carUy[car], carLen[car], w, rb, rf)
            }
            brush.pathEffect = null
            brush.strokeJoin = Paint.Join.ROUND
            brush.strokeCap = Paint.Cap.ROUND
            brush.style = Paint.Style.STROKE
            brush.strokeWidth = min(3f * dp, w * 0.25f)
            brush.color = 0xff0a0e14.toInt()
            brush.alpha = (alpha * 0.12f).roundToInt()
            canvas.drawPath(path, brush)
            brush.style = Paint.Style.FILL
            brush.alpha = (alpha * 0.24f).roundToInt()
            canvas.drawPath(path, brush)
        }

        // 3. Surface pass then tunnel pass.
        for (pass in 0..1) {
            val under = pass == 1
            if (if (under) !anyUnder else !anySurface) continue
            val bodyAlpha = if (under) alpha / 2 else alpha

            // Car bodies
            path.rewind()
            for (car in 0 until cars) {
                if (!carValid[car] || carUnder[car] != under) continue
                val rb = if (car == cars - 1 && body.twoCabs) nose else corner
                val rf = if (car == 0) nose else corner
                appendCarPath(path, carBx[car], carBy[car], carUx[car], carUy[car], carLen[car], w, rb, rf)
            }
            brush.pathEffect = null
            brush.style = Paint.Style.FILL
            brush.color = fill
            brush.alpha = bodyAlpha
            canvas.drawPath(path, brush)

            // A second translucent fill would make the underground body 75% opaque.
            // Keep just the silhouette and dashed outline under the ground.
            if (!under && w >= 6f * dp) {
                path.rewind()
                var anyRoof = false
                val rRoof = max(0.5f * dp, w * 0.08f)
                val roofW = w - ins * 2f
                if (roofW > 0.5f) {
                    for (car in 0 until cars) {
                        if (!carValid[car] || carUnder[car] != under) continue
                        val backCab = car == cars - 1 && body.twoCabs
                        val front = car == 0
                        val x0 = (if (backCab) nose else corner) * 0.6f + ins * 0.5f
                        val x1 = carLen[car] - (if (front) nose + w * 0.32f else corner * 0.6f + ins * 0.5f)
                        if (x1 > x0) {
                            appendCarPath(
                                path,
                                carBx[car] + carUx[car] * x0,
                                carBy[car] + carUy[car] * x0,
                                carUx[car], carUy[car], x1 - x0, roofW, rRoof, rRoof,
                            )
                            anyRoof = true
                        }
                    }
                }
                if (anyRoof) {
                    brush.color = roof
                    brush.alpha = bodyAlpha
                    canvas.drawPath(path, brush)
                }
            }

            // Front (and rear when two-cab) windscreens behind the cab nose
            if (!under && w >= 5f * dp) {
                path.rewind()
                var anyGlass = false
                val rGlass = glassDepth * 0.4f
                val glassW = w - glassSide * 2f
                if (glassW > 0.5f) {
                    for (car in 0 until cars) {
                        if (!carValid[car] || carUnder[car] != under) continue
                        val front = car == 0
                        val backCab = car == cars - 1 && body.twoCabs
                        if (front) {
                            val gx = carLen[car] - nose * 0.55f - glassDepth
                            if (gx >= 0f && gx + glassDepth <= carLen[car]) {
                                appendCarPath(
                                    path,
                                    carBx[car] + carUx[car] * gx,
                                    carBy[car] + carUy[car] * gx,
                                    carUx[car], carUy[car], glassDepth, glassW, rGlass, rGlass,
                                )
                                anyGlass = true
                            }
                        }
                        if (backCab) {
                            val gx = nose * 0.55f
                            if (gx + glassDepth <= carLen[car]) {
                                appendCarPath(
                                    path,
                                    carBx[car] + carUx[car] * gx,
                                    carBy[car] + carUy[car] * gx,
                                    carUx[car], carUy[car], glassDepth, glassW, rGlass, rGlass,
                                )
                                anyGlass = true
                            }
                        }
                    }
                }
                if (anyGlass) {
                    brush.color = glass
                    brush.alpha = bodyAlpha
                    canvas.drawPath(path, brush)
                }
            }

            // Crisp outer silhouette outline (dashed in a tunnel, at full alpha)
            path.rewind()
            for (car in 0 until cars) {
                if (!carValid[car] || carUnder[car] != under) continue
                val rb = if (car == cars - 1 && body.twoCabs) nose else corner
                val rf = if (car == 0) nose else corner
                appendCarPath(path, carBx[car], carBy[car], carUx[car], carUy[car], carLen[car], w, rb, rf)
            }
            brush.style = Paint.Style.STROKE
            brush.strokeJoin = Paint.Join.ROUND
            brush.strokeCap = Paint.Cap.ROUND
            brush.strokeWidth = (if (w >= 10f * dp) 1.3f else 1f) * dp
            brush.color = edge
            brush.alpha = alpha
            brush.pathEffect = if (under) tunnelDash(w, dp) else null
            canvas.drawPath(path, brush)
            brush.pathEffect = null
        }

        // 4. Published door breaks on the right-hand side at zoom >= 17 for the selected vehicle.
        val doors = body.doors
        if (detail && doors != null) {
            path.rewind()
            var hasDoors = false
            var startM = 0.0
            for (car in cars - 1 downTo 0) {
                val partLen = body.partLength(car)
                if (carValid[car] && !carUnder[car] && partLen > 0.01) {
                    val rx = carBx[car] - carUy[car] * (w * 0.5f)
                    val ry = carBy[car] + carUx[car] * (w * 0.5f)
                    val pxPerMCar = carLen[car] / partLen.toFloat()
                    val half = min(4f * dp, pxPerMCar * 0.6f)
                    for (door in doors) {
                        if (door < startM || door > startM + partLen) continue
                        val at = (door - startM).toFloat() * pxPerMCar
                        path.moveTo(rx + carUx[car] * (at - half), ry + carUy[car] * (at - half))
                        path.lineTo(rx + carUx[car] * (at + half), ry + carUy[car] * (at + half))
                        hasDoors = true
                    }
                }
                startM += partLen + body.gap
            }
            if (hasDoors) {
                brush.pathEffect = null
                brush.style = Paint.Style.STROKE
                brush.strokeCap = Paint.Cap.BUTT
                brush.strokeWidth = 1.5f * dp
                brush.color = if (dark) 0xffd4dbe3.toInt() else 0xffeef0f2.toInt()
                brush.alpha = alpha
                canvas.drawPath(path, brush)
            }
        }
        brush.style = Paint.Style.FILL
        return true
    }

    private fun tunnelDash(w: Float, dp: Float): DashPathEffect {
        val key = (w / max(0.5f, dp * 0.5f)).roundToInt()
        val existing = cachedDash
        if (existing != null && cachedDashKey == key) return existing
        val on = max(3f * dp, w * 0.4f)
        val off = max(2f * dp, w * 0.3f)
        return DashPathEffect(floatArrayOf(on, off), 0f).also {
            cachedDashKey = key
            cachedDash = it
        }
    }

    /**
     * Append a rounded-corner carriage hull starting at rear centre (px, py) along unit (ux, uy),
     * matching src/app/live-vehicles.ts carPath() with asymmetric rear ([rb]) and front ([rf]) radii.
     */
    private fun appendCarPath(
        out: Path,
        px: Float,
        py: Float,
        ux: Float,
        uy: Float,
        length: Float,
        width: Float,
        rb: Float,
        rf: Float,
    ) {
        val halfW = width * 0.5f
        val rBack = rb.coerceIn(0f, min(halfW, length * 0.5f))
        val rFront = rf.coerceIn(0f, min(halfW, length * 0.5f))
        val sx = -uy
        val sy = ux
        val nx = sx * halfW
        val ny = sy * halfW

        val ex = px - nx
        val ey = py - ny
        val bx = px + ux * length - nx
        val by = py + uy * length - ny
        val cx = px + ux * length + nx
        val cy = py + uy * length + ny
        val dx = px + nx
        val dy = py + ny

        val p0x = ex + ux * rBack
        val p0y = ey + uy * rBack
        val fInv = rFront * CORNER_KAPPA_INV
        val bInv = rBack * CORNER_KAPPA_INV

        out.moveTo(p0x, p0y)
        out.lineTo(bx - ux * rFront, by - uy * rFront)
        if (rFront > 0.01f) {
            out.cubicTo(
                bx - ux * fInv, by - uy * fInv,
                bx + sx * fInv, by + sy * fInv,
                bx + sx * rFront, by + sy * rFront,
            )
        }
        out.lineTo(cx - sx * rFront, cy - sy * rFront)
        if (rFront > 0.01f) {
            out.cubicTo(
                cx - sx * fInv, cy - sy * fInv,
                cx - ux * fInv, cy - uy * fInv,
                cx - ux * rFront, cy - uy * rFront,
            )
        }
        out.lineTo(dx + ux * rBack, dy + uy * rBack)
        if (rBack > 0.01f) {
            out.cubicTo(
                dx + ux * bInv, dy + uy * bInv,
                dx - sx * bInv, dy - sy * bInv,
                dx - sx * rBack, dy - sy * rBack,
            )
        }
        out.lineTo(ex + sx * rBack, ey + sy * rBack)
        if (rBack > 0.01f) {
            out.cubicTo(
                ex + sx * bInv, ey + sy * bInv,
                ex + ux * bInv, ey + uy * bInv,
                p0x, p0y,
            )
        }
        out.close()
    }

    /**
     * Hit-test a tap against visible vehicle badges and drawn body/roof/icon footprints
     * (within 16 dp of the outline, matching src/app/live-vehicles.ts vehicleAt()).
     */
    fun hit(point: PointF, dp: Float, exact: Boolean = false): Vehicle? {
        if (!drawn) return null
        // 1. Direct tap on a visible floating badge or circular icon (topmost drawn wins).
        for (i in pieces.indices.reversed()) {
            val item = pieces[i]
            if (!item.show) continue
            if (!item.badge.isEmpty && item.badge.contains(point.x, point.y)) return item.motion.vehicle
        }
        // 2. Tap on or within 16 dp of any drawn carriage, 3D roof/side, disc, or pictogram footprint.
        var best: Vehicle? = null
        var bestOut = if (exact) 0f else VehicleGlyphMetrics.HIT_MARGIN_DP * dp
        for (i in pieces.indices.reversed()) {
            val item = pieces[i]
            if (!item.show || item.hitCount == 0) continue
            val segs = item.hitSegments
            val halves = item.hitHalves
            for (c in 0 until item.hitCount) {
                val base = c * 4
                val d = segmentDistance(point.x, point.y, segs[base], segs[base + 1], segs[base + 2], segs[base + 3])
                val out = d - halves[c]
                if (out < bestOut) {
                    bestOut = out
                    best = item.motion.vehicle
                }
            }
        }
        return best
    }

    private fun segmentDistance(px: Float, py: Float, ax: Float, ay: Float, bx: Float, by: Float): Float {
        val dx = bx - ax
        val dy = by - ay
        val len2 = dx * dx + dy * dy
        if (abs(len2) < 0.01f) return hypot(px - ax, py - ay)
        val t = (((px - ax) * dx + (py - ay) * dy) / len2).coerceIn(0f, 1f)
        return hypot(px - (ax + t * dx), py - (ay + t * dy))
    }
}
