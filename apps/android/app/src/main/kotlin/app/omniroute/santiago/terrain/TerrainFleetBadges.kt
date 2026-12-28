package app.omniroute.santiago.terrain

import android.graphics.Bitmap
import android.opengl.GLES20
import android.opengl.GLUtils
import android.util.Log
import app.omniroute.santiago.map.CachedVehicleSprite
import app.omniroute.santiago.map.VehicleBadgeKey
import app.omniroute.santiago.map.VehicleGlyphCache
import app.omniroute.santiago.map.VehicleGlyphMetrics
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

private const val BADGE_TAG = "TerrainFleetBadges"

/**
 * Pure zoom, priority, opacity, scale, and size-estimation rules for 3D terrain vehicle badges. Free of Android
 * graphics/GL types so all selection and collision invariants run in plain JVM tests.
 */
internal object TerrainFleetBadgeRules {
    const val MAX_BADGES = 24
    const val PILL_MIN_ZOOM = 15.55
    const val PILL_EXIT_ZOOM = 15.42
    const val PILL_MIN_PERSP = 0.50
    const val PILL_EXIT_PERSP = 0.45
    const val MIN_PERSP_SCALE = 0.36
    const val MIN_PERSP_EXIT_SCALE = 0.335
    const val FADE_IN_PERSP_END = 0.46
    const val MIN_SPAN_DP = 3.8f
    const val MIN_SPAN_EXIT_DP = 3.4f
    const val VIEWPORT_EDGE_DP = 4f
    const val HUD_CLEARANCE_DP = 2f
    const val ATTACH_INSET_DP = 3.5f

    const val COLLISION_PAD_X_DP = 6f
    const val COLLISION_PAD_Y_DP = 5f
    const val ANCHOR_KEEPOUT_DP = 9f
    const val ROOF_GAP_DP = 4f
    const val HYSTERESIS_BONUS = 32f

    /** Sparse badge ceiling by zoom and memory tier so tilted hubs never turn into overlapping sticker walls. */
    fun maxBadges(zoom: Double, lowMemory: Boolean): Int =
        when {
            zoom < 15.5 -> if (lowMemory) 5 else 8
            zoom < 16.2 -> if (lowMemory) 7 else 12
            zoom < 17.0 -> if (lowMemory) 9 else 16
            else -> if (lowMemory) 11 else 20
        }.coerceAtMost(MAX_BADGES)

    fun maxNewRastersPerFrame(lowMemory: Boolean): Int = if (lowMemory) 1 else 2

    fun maxGlUploadsPerFrame(lowMemory: Boolean): Int = if (lowMemory) 2 else 3

    fun maxCachedTextures(lowMemory: Boolean): Int = if (lowMemory) 24 else 64

    /**
     * Line-number pills close in; compact circular mode icons at wide zoom or far toward the horizon, with hysteresis.
     */
    fun usePill(
        zoom: Double,
        perspScale: Double,
        hasLabel: Boolean,
        focused: Boolean,
        wasPill: Boolean = false,
    ): Boolean {
        if (!hasLabel) return false
        if (focused) return true
        val minZoom = if (wasPill) PILL_EXIT_ZOOM else PILL_MIN_ZOOM
        val minPersp = if (wasPill) PILL_EXIT_PERSP else PILL_MIN_PERSP
        return zoom >= minZoom && perspScale >= minPersp
    }

    /** Matches [VehicleGlyphCache]'s sprite rasterization density bucket without touching Android classes. */
    fun densityBucket(density: Float): Int = (density.coerceIn(1.5f, 2.5f) * 4f).roundToInt()

    /**
     * Keeps a visible near-edge badge's visual pill inside [VIEWPORT_EDGE_DP] of the left/right edges without clipping
     * or detaching it from its vehicle. Shared by planner and GL quad emission.
     */
    fun clampSpriteLeftPx(anchorX: Float, drawW: Float, marginPx: Float, widthPx: Int, dp: Float): Float {
        val edgePx = VIEWPORT_EDGE_DP * dp
        return clampSpriteLeftInSpanPx(anchorX, drawW, marginPx, edgePx, widthPx - edgePx, dp)
    }

    /**
     * Clamps a badge sprite horizontally within [minVisualLeftPx]..[maxVisualRightPx] (accounting for viewport edges
     * and side HUD/rail chrome) while keeping [anchorX] attached inside the visual pill.
     */
    fun clampSpriteLeftInSpanPx(
        anchorX: Float,
        drawW: Float,
        marginPx: Float,
        minVisualLeftPx: Float,
        maxVisualRightPx: Float,
        dp: Float,
    ): Float {
        val visW = max(1f, drawW - marginPx * 2f)
        val rawVisLeft = anchorX - visW * 0.5f
        val attachPx = min(visW * 0.5f, ATTACH_INSET_DP * dp)
        val minVisLeft = max(minVisualLeftPx, anchorX - visW + attachPx)
        val maxVisLeft = min(maxVisualRightPx - visW, anchorX - attachPx)
        val clampedVisLeft =
            if (minVisLeft <= maxVisLeft) {
                rawVisLeft.coerceIn(minVisLeft, maxVisLeft)
            } else {
                rawVisLeft.coerceIn(anchorX - visW + attachPx, anchorX - attachPx)
            }
        return clampedVisLeft - marginPx
    }

    /** Matches map badge sizing (0.80..0.95) with a subtle 3D perspective taper. */
    fun badgeScale(zoom: Double, perspScale: Double): Float {
        val base = (0.74 + (zoom - 15.0) * 0.068).coerceIn(0.74, 0.93)
        val persp = perspScale.coerceAtLeast(0.25).pow(0.24).coerceIn(0.78, 1.06)
        return (base * persp).toFloat()
    }

    /** Minimum separation in dp between two identical line pills so nearby distinct lines win sparse slots. */
    fun sameLineSpacingDp(zoom: Double): Float = if (zoom >= 17.0) 64f else 96f

    /** Badge opacity: fades stale/timetable vehicles, tunnel rail cars, and distant horizon entries smoothly. */
    fun badgeAlpha(
        stale: Boolean,
        estimate: Boolean,
        underground: Boolean,
        perspScale: Double,
        focused: Boolean,
    ): Float {
        var a =
            when {
                stale -> 0.65f
                estimate -> 0.86f
                else -> 1f
            }
        if (underground) a *= 0.45f
        if (!focused && perspScale < FADE_IN_PERSP_END) {
            val t =
                ((perspScale - MIN_PERSP_EXIT_SCALE) / (FADE_IN_PERSP_END - MIN_PERSP_EXIT_SCALE)).coerceIn(0.0, 1.0)
            a *= t.toFloat()
        }
        return a.coerceIn(0f, 1f)
    }

    /**
     * Pure width estimate (total sprite dp including 2 * BADGE_MARGIN_DP) before a sprite is rasterized, matching
     * [VehicleGlyphMetrics.badgeWidthDp] closely without touching Skia Paint.
     */
    fun estimatedSpriteWidthDp(label: String): Float {
        val m2 = VehicleGlyphMetrics.BADGE_MARGIN_DP * 2f
        if (label.isEmpty()) return VehicleGlyphMetrics.BADGE_HEIGHT_DP + m2
        var textW = 0f
        for (i in 0 until label.length) {
            textW +=
                when (label[i]) {
                    ' ' -> 3.8f
                    '1',
                    'I',
                    'i',
                    'l',
                    '|',
                    '.' -> 5.2f
                    'M',
                    'W' -> 11.4f
                    in 'A'..'Z' -> 9.0f
                    else -> 8.2f
                }
        }
        return VehicleGlyphMetrics.badgeWidthDp(textW, hasLabel = true) + m2
    }

    fun estimatedSpriteHeightDp(): Float =
        VehicleGlyphMetrics.BADGE_HEIGHT_DP + VehicleGlyphMetrics.BADGE_MARGIN_DP * 2f

    /** Camera-ward depth clearance in real metres: clears the hull roof/sides while preserving anchor depth order. */
    fun depthClearanceMetres(bodyWidthMetres: Double): Double = max(2.6, bodyWidthMetres * 0.65)

    /**
     * Pure-CPU DEM ray-march from vehicle roof anchor toward camera eye so vehicles hidden behind hills, valley bluffs,
     * or mountain ridges suppress floating badges without GL depth-slicing or GPU readbacks.
     */
    fun isOccludedByTerrain(
        anchorX: Double,
        anchorY: Double,
        anchorZ: Double,
        eyeX: Double,
        eyeY: Double,
        eyeZ: Double,
        stretch: Double,
        groundWorldZ: (worldX: Double, worldY: Double) -> Double?,
    ): Boolean {
        val dx = eyeX - anchorX
        val dy = eyeY - anchorY
        val dz = eyeZ - anchorZ
        val horizDist = hypot(dx, dy)
        val safeStretch = stretch.coerceAtLeast(1.0)
        if (horizDist < 72.0 * safeStretch) return false

        val startT = max(0.08, (42.0 * safeStretch) / horizDist)
        val endT = 0.88
        if (startT >= endT) return false

        val margin = max(6.5 * safeStretch, horizDist * 0.009)
        val steps = 7
        for (s in 0 until steps) {
            val t = startT + (endT - startT) * (s.toDouble() / (steps - 1))
            val rx = anchorX + dx * t
            val ry = anchorY + dy * t
            val rayZ = anchorZ + dz * t
            val landZ = groundWorldZ(rx, ry) ?: continue
            if (landZ > rayZ + margin) return true
        }
        return false
    }

    /** Pack (widthDp, heightDp) into a single Long to avoid Pair/object allocations on cache lookups. */
    fun packDimensions(widthDp: Float, heightDp: Float): Long =
        (widthDp.toRawBits().toLong() shl 32) or (heightDp.toRawBits().toLong() and 0xffffffffL)

    fun unpackWidthDp(packed: Long): Float = Float.fromBits((packed ushr 32).toInt())

    fun unpackHeightDp(packed: Long): Float = Float.fromBits(packed.toInt())
}

/** Zero-allocation lookup for cached badge sprite dimensions in dp, or 0L on a cache miss. */
internal fun interface BadgeDimensionLookup {
    fun peekDimensionsDp(key: VehicleBadgeKey): Long
}

/** Preallocated output slot for one accepted 3D terrain badge in the current frame. */
internal class PlacedFleetBadge {
    var entry: FleetEntry? = null
    var key: VehicleBadgeKey? = null
    var isPill: Boolean = false
    var focused: Boolean = false
    var underground: Boolean = false
    var stale: Boolean = false
    var alpha: Float = 0f
    var scale: Float = 1f
    var anchorWorldX: Double = 0.0
    var anchorWorldY: Double = 0.0
    var anchorWorldZ: Double = 0.0
    var anchorScreenX: Float = 0f
    var anchorScreenY: Float = 0f
    var minVisualLeftPx: Float = 0f
    var maxVisualRightPx: Float = 0f
    var spriteLeftPx: Float = 0f
    var spriteTopPx: Float = 0f
    var spriteRightPx: Float = 0f
    var spriteBottomPx: Float = 0f
    var visualLeftPx: Float = 0f
    var visualTopPx: Float = 0f
    var visualRightPx: Float = 0f
    var visualBottomPx: Float = 0f
    var ndcLeft: Float = 0f
    var ndcTop: Float = 0f
    var ndcRight: Float = 0f
    var ndcBottom: Float = 0f
    var ndcZ: Float = 0f

    fun reset() {
        entry = null
        key = null
    }
}

/**
 * Selects, prioritizes, and lays out sparse non-overlapping mode/line badges directly from [TerrainFleetGeometry]'s
 * drawn vehicles. Preallocates all scratch arrays so steady-state frames perform zero heap allocations.
 */
internal class TerrainFleetBadgePlanner(maxCandidates: Int = TerrainFleetRules.MAX_FLEET_CARS) {
    private val capacity = max(16, maxCandidates)
    private val order = IntArray(capacity)
    private val scores = FloatArray(capacity)
    private val screenX = FloatArray(capacity)
    private val screenY = FloatArray(capacity)
    private val persp = FloatArray(capacity)
    private val alphas = FloatArray(capacity)
    private val scales = FloatArray(capacity)
    private val pills = BooleanArray(capacity)
    private val focusedFlags = BooleanArray(capacity)
    private val ndcDepths = FloatArray(capacity)

    val placed = Array(TerrainFleetBadgeRules.MAX_BADGES) { PlacedFleetBadge() }
    var count = 0
        private set

    fun clear() {
        for (i in 0 until count) placed[i].reset()
        count = 0
    }

    /**
     * Plans up to [TerrainFleetBadgeRules.maxBadges] readable, collision-free badges for the exact [cam] and [matrix]
     * of this frame.
     */
    fun plan(
        geometry: TerrainFleetGeometry,
        cam: TerrainCamera,
        matrix: FloatArray,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        lowMemory: Boolean,
        frameNumber: Long,
        focusTripId: String? = null,
        dimensions: BadgeDimensionLookup? = null,
        hudKeepouts: List<ScreenRect> = TerrainStopObstacles.hudKeepouts(widthPx, heightPx, density),
        majorStopKeepouts: List<ScreenRect> = emptyList(),
        groundWorldZ: ((worldX: Double, worldY: Double) -> Double?)? = null,
    ): Int {
        clear()
        val drawn = min(geometry.vehicles, capacity)
        if (drawn <= 0 || widthPx <= 0 || heightPx <= 0 || !TerrainFleetRules.visible(cam)) return 0
        val dp = density.coerceAtLeast(0.5f)
        val targetW = TerrainFleetGeometry.clipW(matrix, cam.targetX, cam.targetY, cam.targetZ)
        if (targetW <= 1e-6) return 0

        val hDp = max(1.0, heightPx / dp.toDouble())
        val dist = cam.distance(hDp)
        val pRad = Math.toRadians(cam.pitchDeg)
        val bRad = Math.toRadians(cam.bearingDeg)
        val sinP = kotlin.math.sin(pRad)
        val cosP = kotlin.math.cos(pRad)
        val sinB = kotlin.math.sin(bRad)
        val cosB = kotlin.math.cos(bRad)
        val eyeX = cam.targetX - dist * sinP * sinB
        val eyeY = cam.targetY - dist * sinP * cosB
        val eyeZ = cam.targetZ + dist * cosP

        val halfW = widthPx * 0.5f
        val halfH = heightPx * 0.5f
        val edgePadX = 14f * dp
        val edgePadY = 14f * dp

        // UI chrome regions (top-left back pill, right control strip, bottom-left readout card):
        // soft priority penalty so open-viewport vehicles win first without hard-dropping in small viewports.
        val rightChromeX = widthPx - 66f * dp
        val topLeftChromeX = 196f * dp
        val topLeftChromeY = 92f * dp
        val cardChromeX = 268f * dp
        val cardChromeY = heightPx - 178f * dp

        var candidates = 0
        for (i in 0 until drawn) {
            val entry = geometry.drawnEntry(i) ?: continue
            val ax = geometry.drawnAnchorX(i)
            val ay = geometry.drawnAnchorY(i)
            val az = geometry.drawnAnchorZ(i)

            val cw = matrix[3] * ax + matrix[7] * ay + matrix[11] * az + matrix[15]
            if (cw <= 1e-6) continue
            val cx = matrix[0] * ax + matrix[4] * ay + matrix[8] * az + matrix[12]
            val cy = matrix[1] * ax + matrix[5] * ay + matrix[9] * az + matrix[13]
            val cz = matrix[2] * ax + matrix[6] * ay + matrix[10] * az + matrix[14]
            val nzAnchor = cz / cw
            if (nzAnchor < -1.0 || nzAnchor > 1.0) continue

            val sx = ((cx / cw + 1.0) * 0.5 * widthPx).toFloat()
            val sy = ((1.0 - cy / cw) * 0.5 * heightPx).toFloat()
            if (sx < edgePadX || sx > widthPx - edgePadX || sy < edgePadY + 18f * dp || sy > heightPx - edgePadY) {
                continue
            }

            val tripId = entry.motion.vehicle.tripId
            val isFocused = !focusTripId.isNullOrEmpty() && tripId == focusTripId
            val recentlyBadged = entry.lastBadgedFrame >= frameNumber - 3L && entry.lastBadgedFrame != Long.MIN_VALUE
            val perspScale = targetW / cw
            val spanDp = geometry.drawnSpanDp(i)
            val minPersp =
                if (recentlyBadged) TerrainFleetBadgeRules.MIN_PERSP_EXIT_SCALE
                else TerrainFleetBadgeRules.MIN_PERSP_SCALE
            val minSpan =
                if (recentlyBadged) TerrainFleetBadgeRules.MIN_SPAN_EXIT_DP else TerrainFleetBadgeRules.MIN_SPAN_DP
            if (!isFocused && (perspScale < minPersp || spanDp < minSpan)) {
                continue
            }

            val under = geometry.drawnUnderground(i)
            val stale = geometry.drawnStale(i)
            val moving = geometry.drawnMoving(i)
            val alpha =
                TerrainFleetBadgeRules.badgeAlpha(
                    stale = stale,
                    estimate = entry.motion.estimate,
                    underground = under,
                    perspScale = perspScale,
                    focused = isFocused,
                )
            if (alpha < 0.08f) continue

            // Camera-ward depth bias so the badge clears its own hull/slope while foreground buildings occlude it.
            val vx = eyeX - ax
            val vy = eyeY - ay
            val vz = eyeZ - az
            val vLen = sqrt(vx * vx + vy * vy + vz * vz)
            val stretch = geometry.drawnStretch(i)
            val biasWorld =
                min(
                    TerrainFleetBadgeRules.depthClearanceMetres(geometry.drawnWidthMetres(i)) * stretch,
                    vLen * 0.25,
                )
            val invLen = if (vLen > 1e-6) biasWorld / vLen else 0.0
            val dx = ax + vx * invLen
            val dy = ay + vy * invLen
            val dz = az + vz * invLen
            val dw = matrix[3] * dx + matrix[7] * dy + matrix[11] * dz + matrix[15]
            val dcz = matrix[2] * dx + matrix[6] * dy + matrix[10] * dz + matrix[14]
            val ndcZ = if (dw > 1e-6) (dcz / dw).coerceIn(-0.9999, 0.9999).toFloat() else nzAnchor.toFloat()

            var score = entry.priorityBase
            if (isFocused) score += 10_000f
            if (under) score -= 360f
            if (stale) score -= 130f else if (!entry.motion.estimate) score += 90f else score += 30f
            if (moving) score += 26f
            score += (perspScale.coerceIn(0.25, 1.65) * 115.0).toFloat()

            val normDx = (sx - halfW) / max(1f, halfW)
            val normDy = (sy - halfH) / max(1f, halfH)
            score -= hypot(normDx, normDy) * 58f

            val inChrome =
                sx > rightChromeX ||
                    (sx < topLeftChromeX && sy < topLeftChromeY) ||
                    (sx < cardChromeX && sy > cardChromeY)
            if (inChrome && !isFocused) score -= 55f

            if (recentlyBadged) {
                score += TerrainFleetBadgeRules.HYSTERESIS_BONUS
            }
            // Deterministic tiny tie-break in [-0.4, +0.4] so equal-priority twins never oscillate.
            score += ((entry.stableHash and 0xff) - 128) / 320f

            val idx = candidates++
            order[idx] = i
            scores[i] = score
            screenX[i] = sx
            screenY[i] = sy
            persp[i] = perspScale.toFloat()
            alphas[i] = alpha
            scales[i] = TerrainFleetBadgeRules.badgeScale(cam.zoom, perspScale)
            pills[i] =
                TerrainFleetBadgeRules.usePill(
                    zoom = cam.zoom,
                    perspScale = perspScale,
                    hasLabel = entry.motion.label.isNotEmpty(),
                    focused = isFocused,
                    wasPill = recentlyBadged && entry.lastBadgedWasPill,
                )
            focusedFlags[i] = isFocused
            ndcDepths[i] = ndcZ
        }

        if (candidates == 0) return 0

        // In-place insertion sort on primitive indices: zero allocations, fast for <= 120 vehicles.
        for (a in 1 until candidates) {
            val pick = order[a]
            val pickScore = scores[pick]
            val pickHash = geometry.drawnEntry(pick)?.stableHash ?: 0
            var b = a - 1
            while (b >= 0) {
                val prev = order[b]
                val prevScore = scores[prev]
                if (prevScore > pickScore) break
                if (prevScore == pickScore && (geometry.drawnEntry(prev)?.stableHash ?: 0) <= pickHash) break
                order[b + 1] = prev
                b--
            }
            order[b + 1] = pick
        }

        val limit = TerrainFleetBadgeRules.maxBadges(cam.zoom, lowMemory)
        val padX = TerrainFleetBadgeRules.COLLISION_PAD_X_DP * dp
        val padY = TerrainFleetBadgeRules.COLLISION_PAD_Y_DP * dp
        val keepout = TerrainFleetBadgeRules.ANCHOR_KEEPOUT_DP * dp
        val roofGap = TerrainFleetBadgeRules.ROOF_GAP_DP * dp
        val hudClearPx = TerrainFleetBadgeRules.HUD_CLEARANCE_DP * dp
        val sameLinePx = TerrainFleetBadgeRules.sameLineSpacingDp(cam.zoom) * dp
        val sameLineSq = sameLinePx * sameLinePx
        val checkTerrain = groundWorldZ != null && cam.pitchDeg >= 18.0

        for (rank in 0 until candidates) {
            if (count >= limit) break
            val i = order[rank]
            val entry = geometry.drawnEntry(i) ?: continue
            val isPill = pills[i]
            val key = if (isPill) entry.pillKey else entry.iconKey
            val scale = scales[i]
            val packed = dimensions?.peekDimensionsDp(key) ?: 0L
            val spriteWDp =
                if (packed != 0L) {
                    TerrainFleetBadgeRules.unpackWidthDp(packed)
                } else {
                    TerrainFleetBadgeRules.estimatedSpriteWidthDp(key.label)
                }
            val spriteHDp =
                if (packed != 0L) {
                    TerrainFleetBadgeRules.unpackHeightDp(packed)
                } else {
                    TerrainFleetBadgeRules.estimatedSpriteHeightDp()
                }

            val drawW = spriteWDp * scale * dp
            val drawH = spriteHDp * scale * dp
            val marginPx = VehicleGlyphMetrics.BADGE_MARGIN_DP * scale * dp
            val edgePx = TerrainFleetBadgeRules.VIEWPORT_EDGE_DP * dp
            if (drawW - marginPx * 2f > widthPx - edgePx * 2f) continue

            val sx = screenX[i]
            val sy = screenY[i]
            val bottom = sy - roofGap
            val top = bottom - drawH
            val visTop = top + marginPx
            val visBottom = bottom - marginPx

            if (visTop < edgePx || visBottom > heightPx - edgePx) {
                continue
            }

            // Narrow horizontal clamp range around side-anchored HUD/rail chrome when the vehicle
            // itself is outside the chrome, then hard-reject any remaining HUD intersection so the
            // right-hand zoom rail or cards never hide part of a line badge.
            var minVisLeft = edgePx
            var maxVisRight = widthPx - edgePx
            for (hIdx in hudKeepouts.indices) {
                val obs = hudKeepouts[hIdx]
                if (visTop >= obs.bottom || visBottom <= obs.top) continue
                if (obs.left <= edgePx + 1f && obs.right < widthPx - edgePx - 1f && sx > obs.right) {
                    minVisLeft = max(minVisLeft, obs.right + hudClearPx)
                } else if (obs.right >= widthPx - edgePx - 1f && obs.left > edgePx + 1f && sx < obs.left) {
                    maxVisRight = min(maxVisRight, obs.left - hudClearPx)
                }
            }
            if (minVisLeft >= maxVisRight) continue

            val left = TerrainFleetBadgeRules.clampSpriteLeftInSpanPx(sx, drawW, marginPx, minVisLeft, maxVisRight, dp)
            val right = left + drawW
            val visLeft = left + marginPx
            val visRight = right - marginPx

            if (hitsRects(visLeft, visTop, visRight, visBottom, hudKeepouts)) continue

            val isFocused = focusedFlags[i]
            if (
                !isFocused &&
                    majorStopKeepouts.isNotEmpty() &&
                    hitsRects(visLeft, visTop, visRight, visBottom, majorStopKeepouts)
            ) {
                continue
            }

            var collides = false
            for (p in 0 until count) {
                val other = placed[p]
                // 1. Badge-to-badge padded bounding box collision.
                if (
                    visLeft - padX < other.visualRightPx &&
                        visRight + padX > other.visualLeftPx &&
                        visTop - padY < other.visualBottomPx &&
                        visBottom + padY > other.visualTopPx
                ) {
                    collides = true
                    break
                }
                // 2. Do not cover an already-badged higher-priority vehicle's roof anchor.
                if (
                    other.anchorScreenX >= visLeft - keepout &&
                        other.anchorScreenX <= visRight + keepout &&
                        other.anchorScreenY >= visTop - keepout &&
                        other.anchorScreenY <= visBottom + keepout
                ) {
                    collides = true
                    break
                }
                // 3. Same-line pill deduplication within local hub radius so distinct lines share the budget.
                if (!isFocused && isPill && other.isPill && other.key == key) {
                    val ddx = sx - other.anchorScreenX
                    val ddy = sy - other.anchorScreenY
                    if (ddx * ddx + ddy * ddy < sameLineSq) {
                        collides = true
                        break
                    }
                }
            }
            if (collides) continue

            val ax = geometry.drawnAnchorX(i)
            val ay = geometry.drawnAnchorY(i)
            val az = geometry.drawnAnchorZ(i)
            if (
                checkTerrain &&
                    TerrainFleetBadgeRules.isOccludedByTerrain(
                        anchorX = ax,
                        anchorY = ay,
                        anchorZ = az,
                        eyeX = eyeX,
                        eyeY = eyeY,
                        eyeZ = eyeZ,
                        stretch = geometry.drawnStretch(i),
                        groundWorldZ = groundWorldZ!!,
                    )
            ) {
                continue
            }

            val slot = placed[count++]
            slot.entry = entry
            slot.key = key
            slot.isPill = isPill
            slot.focused = isFocused
            slot.underground = geometry.drawnUnderground(i)
            slot.stale = geometry.drawnStale(i)
            slot.alpha = alphas[i]
            slot.scale = scale
            slot.anchorWorldX = ax
            slot.anchorWorldY = ay
            slot.anchorWorldZ = az
            slot.anchorScreenX = sx
            slot.anchorScreenY = sy
            slot.minVisualLeftPx = minVisLeft
            slot.maxVisualRightPx = maxVisRight
            slot.applyQuad(left, top, right, bottom, marginPx, ndcDepths[i], widthPx, heightPx)
            entry.lastBadgedFrame = frameNumber
            entry.lastBadgedWasPill = isPill
        }
        return count
    }

    private fun hitsRects(l: Float, t: Float, r: Float, b: Float, rects: List<ScreenRect>): Boolean {
        for (idx in rects.indices) {
            if (rects[idx].intersects(l, t, r, b)) return true
        }
        return false
    }

    companion object {
        fun PlacedFleetBadge.applyQuad(
            leftPx: Float,
            topPx: Float,
            rightPx: Float,
            bottomPx: Float,
            marginPx: Float,
            ndcZ: Float,
            widthPx: Int,
            heightPx: Int,
        ) {
            spriteLeftPx = leftPx
            spriteTopPx = topPx
            spriteRightPx = rightPx
            spriteBottomPx = bottomPx
            visualLeftPx = leftPx + marginPx
            visualTopPx = topPx + marginPx
            visualRightPx = rightPx - marginPx
            visualBottomPx = bottomPx - marginPx
            ndcLeft = leftPx / widthPx * 2f - 1f
            ndcRight = rightPx / widthPx * 2f - 1f
            ndcTop = 1f - topPx / heightPx * 2f
            ndcBottom = 1f - bottomPx / heightPx * 2f
            this.ndcZ = ndcZ
        }
    }
}

/**
 * GLSL ES 1.00 screen-aligned floating sprite shader for premultiplied ARGB_8888 badge bitmaps. Checked with
 * [ProgramBuilder] in unit tests alongside [TerrainShaders].
 */
internal object TerrainFleetBadgeShaders {
    const val VERTEX =
        """
attribute vec3 aPos;
attribute vec2 aUv;
attribute float aAlpha;
varying vec2 vUv;
varying float vAlpha;
void main() {
    vUv = aUv;
    vAlpha = aAlpha;
    gl_Position = vec4(aPos, 1.0);
}
"""

    const val FRAGMENT =
        """
precision mediump float;
uniform sampler2D uTex;
varying vec2 vUv;
varying float vAlpha;
void main() {
    vec4 c = texture2D(uTex, vUv);
    if (c.a < 0.01) discard;
    gl_FragColor = c * vAlpha;
}
"""
}

private class GpuBadgeTexture {
    var textureId: Int = 0
    var densityBucket: Int = -1
    var widthDp: Float = 0f
    var heightDp: Float = 0f
    var lastUsedFrame: Long = 0L
}

/**
 * Bounded GL texture cache and batched quad renderer for [PlacedFleetBadge]s. Reuses [VehicleGlyphCache] bitmaps (never
 * recycling or pinning shared bitmaps) and strictly caps per-frame CPU rasterizations and GL texture uploads so
 * gestures never stutter.
 */
internal class TerrainFleetBadgeGl {
    private var program = 0
    private var uTex = -1
    private var vbo = 0
    private var failed = false
    private var frameCounter = 0L
    private var lookupDensity = 1f
    private var lookupBucket = TerrainFleetBadgeRules.densityBucket(1f)

    private val glId = IntArray(1)
    private val textures = HashMap<VehicleBadgeKey, GpuBadgeTexture>(64)
    private val keyList = ArrayList<VehicleBadgeKey>(64)
    private val resolved = arrayOfNulls<GpuBadgeTexture>(TerrainFleetBadgeRules.MAX_BADGES)
    private val emitted = BooleanArray(TerrainFleetBadgeRules.MAX_BADGES)
    private val vertices = FloatArray(TerrainFleetBadgeRules.MAX_BADGES * 6 * STRIDE)
    private val drawTextures = IntArray(TerrainFleetBadgeRules.MAX_BADGES)
    private var staging: FloatBuffer? = null

    private val cachedLookup = BadgeDimensionLookup { key ->
        val gpu = textures[key]
        if (gpu != null && gpu.textureId != 0 && gpu.densityBucket == lookupBucket) {
            TerrainFleetBadgeRules.packDimensions(gpu.widthDp, gpu.heightDp)
        } else {
            val cached = VehicleGlyphCache.peekBadge(key, lookupDensity)
            if (cached != null) TerrainFleetBadgeRules.packDimensions(cached.widthDp, cached.heightDp) else 0L
        }
    }

    /** True when at least one winning badge deferred its rasterization or texture upload to the next frame. */
    var pending = false
        private set

    fun onSurfaceCreated() {
        program = 0
        uTex = -1
        vbo = 0
        failed = false
        pending = false
        textures.clear()
        keyList.clear()
    }

    /** Frees unused GL badge textures on memory pressure. */
    fun trim() {
        evict(0, frameCounter + 1L)
    }

    fun dimensionLookup(density: Float): BadgeDimensionLookup {
        lookupDensity = density.coerceAtLeast(0.5f)
        lookupBucket = TerrainFleetBadgeRules.densityBucket(lookupDensity)
        return cachedLookup
    }

    private fun ensureGl(): Boolean {
        if (failed) return false
        if (program == 0) {
            when (
                val r =
                    ProgramBuilder.build(
                        AndroidShaderApi,
                        TerrainFleetBadgeShaders.VERTEX,
                        TerrainFleetBadgeShaders.FRAGMENT,
                        ATTRS,
                    )
            ) {
                is ProgramResult.Ok -> program = r.program
                is ProgramResult.Error -> {
                    failed = true
                    Log.w(BADGE_TAG, "Badge shader ${r.stage}: ${r.log}")
                    return false
                }
            }
            uTex = GLES20.glGetUniformLocation(program, "uTex")
        }
        if (vbo == 0) {
            GLES20.glGenBuffers(1, glId, 0)
            vbo = glId[0]
            if (vbo == 0) {
                failed = true
                return false
            }
        }
        return true
    }

    fun render(
        planner: TerrainFleetBadgePlanner,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        lowMemory: Boolean,
    ) {
        pending = false
        val n = planner.count
        if (n <= 0 || widthPx <= 0 || heightPx <= 0) return
        if (!ensureGl()) return

        frameCounter++
        val dp = density.coerceAtLeast(0.5f)
        val bucket = TerrainFleetBadgeRules.densityBucket(dp)
        val roofGap = TerrainFleetBadgeRules.ROOF_GAP_DP * dp
        var rastersLeft = TerrainFleetBadgeRules.maxNewRastersPerFrame(lowMemory)
        var uploadsLeft = TerrainFleetBadgeRules.maxGlUploadsPerFrame(lowMemory)
        var quads = 0

        // 1. Resolve in descending priority order (0 until n): resident GPU textures hit immediately
        //    with zero CPU/cache/GL work; only true misses or density-bucket changes use frame budget.
        for (idx in 0 until n) {
            resolved[idx] = null
            emitted[idx] = false
            val slot = planner.placed[idx]
            val entry = slot.entry ?: continue
            val wantedKey = slot.key ?: continue

            val resident = textures[wantedKey]
            if (resident != null && resident.textureId != 0 && resident.densityBucket == bucket) {
                resident.lastUsedFrame = frameCounter
                resolved[idx] = resident
                continue
            }

            var sprite: CachedVehicleSprite? = VehicleGlyphCache.peekBadge(wantedKey, dp)
            if (sprite == null) {
                if (rastersLeft > 0) {
                    sprite = VehicleGlyphCache.badge(wantedKey, dp, allowCreate = true)
                    rastersLeft--
                } else {
                    pending = true
                    resolved[idx] = residentIconFallback(slot, entry, bucket)
                    continue
                }
            }
            if (sprite == null || sprite.bitmap.isRecycled) continue

            if (uploadsLeft <= 0) {
                pending = true
                resolved[idx] = residentIconFallback(slot, entry, bucket)
                continue
            }
            val gpu = uploadTexture(wantedKey, resident, sprite, bucket)
            if (gpu != null) {
                uploadsLeft--
                resolved[idx] = gpu
            }
        }

        // 2. Emit non-overlapping quads grouped by textureId so identical badges share one draw call.
        for (i in n - 1 downTo 0) {
            if (emitted[i]) continue
            val gpu = resolved[i] ?: continue
            val texId = gpu.textureId
            for (j in i downTo 0) {
                if (emitted[j]) continue
                val peer = resolved[j] ?: continue
                if (peer.textureId != texId) continue
                emitted[j] = true
                resolved[j] = null
                emitQuad(quads, planner.placed[j], peer.widthDp, peer.heightDp, dp, roofGap, widthPx, heightPx, texId)
                quads++
            }
        }

        evict(TerrainFleetBadgeRules.maxCachedTextures(lowMemory), frameCounter)
        if (quads == 0) return

        val floatCount = quads * 6 * STRIDE
        val buf = ensureBuffer()
        buf.clear()
        buf.put(vertices, 0, floatCount)
        buf.position(0)

        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glUniform1i(uTex, 0)
        // Floating labels draw unbroken over 3D buildings and terrain (matching web live-vehicles.ts);
        // physical 3D vehicle bodies still depth-test in TerrainFleet.render, and DEM ridge visibility runs in plan().
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthMask(false)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glEnable(GLES20.GL_BLEND)
        // VehicleGlyphCache bitmaps are standard Android premultiplied ARGB_8888.
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glDisableVertexAttribArray(3)

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, floatCount * 4, buf, GLES20.GL_STREAM_DRAW)

        val byteStride = STRIDE * 4
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, byteStride, 0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, byteStride, 12)
        GLES20.glEnableVertexAttribArray(2)
        GLES20.glVertexAttribPointer(2, 1, GLES20.GL_FLOAT, false, byteStride, 20)

        var q = 0
        while (q < quads) {
            val texId = drawTextures[q]
            var run = 1
            while (q + run < quads && drawTextures[q + run] == texId) run++
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texId)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, q * 6, run * 6)
            q += run
        }

        GLES20.glDisableVertexAttribArray(1)
        GLES20.glDisableVertexAttribArray(2)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDepthMask(true)
        GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glDisable(GLES20.GL_BLEND)
    }

    private fun residentIconFallback(slot: PlacedFleetBadge, entry: FleetEntry, bucket: Int): GpuBadgeTexture? {
        if (!slot.isPill) return null
        val fallback = textures[entry.iconKey] ?: return null
        if (fallback.textureId == 0 || fallback.densityBucket != bucket) return null
        fallback.lastUsedFrame = frameCounter
        return fallback
    }

    private fun uploadTexture(
        key: VehicleBadgeKey,
        existing: GpuBadgeTexture?,
        sprite: CachedVehicleSprite,
        bucket: Int,
    ): GpuBadgeTexture? {
        val reuseId = existing?.textureId ?: 0
        val id = uploadSharedBitmap(sprite.bitmap, reuseId)
        if (id == 0) return null
        val holder =
            existing
                ?: GpuBadgeTexture().also {
                    textures[key] = it
                    keyList.add(key)
                }
        holder.textureId = id
        holder.densityBucket = bucket
        holder.widthDp = sprite.widthDp
        holder.heightDp = sprite.heightDp
        holder.lastUsedFrame = frameCounter
        return holder
    }

    /**
     * Uploads a shared [VehicleGlyphCache] bitmap (reusing [existingId] in-place when non-zero) without recycling it.
     */
    private fun uploadSharedBitmap(bitmap: Bitmap, existingId: Int): Int {
        if (bitmap.isRecycled) return 0
        val id =
            if (existingId != 0) {
                existingId
            } else {
                GLES20.glGenTextures(1, glId, 0)
                glId[0]
            }
        if (id == 0) return 0
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, id)
        if (existingId == 0) {
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        }
        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        return id
    }

    private fun emitQuad(
        quadIndex: Int,
        slot: PlacedFleetBadge,
        spriteWidthDp: Float,
        spriteHeightDp: Float,
        dp: Float,
        roofGapPx: Float,
        widthPx: Int,
        heightPx: Int,
        textureId: Int,
    ) {
        val drawW = spriteWidthDp * slot.scale * dp
        val drawH = spriteHeightDp * slot.scale * dp
        val marginPx = VehicleGlyphMetrics.BADGE_MARGIN_DP * slot.scale * dp
        val minVisLeft =
            if (slot.maxVisualRightPx > slot.minVisualLeftPx) slot.minVisualLeftPx
            else TerrainFleetBadgeRules.VIEWPORT_EDGE_DP * dp
        val maxVisRight =
            if (slot.maxVisualRightPx > slot.minVisualLeftPx) slot.maxVisualRightPx
            else widthPx - TerrainFleetBadgeRules.VIEWPORT_EDGE_DP * dp
        val left =
            TerrainFleetBadgeRules.clampSpriteLeftInSpanPx(
                slot.anchorScreenX,
                drawW,
                marginPx,
                minVisLeft,
                maxVisRight,
                dp,
            )
        val right = left + drawW
        val bottom = slot.anchorScreenY - roofGapPx
        val top = bottom - drawH
        val x0 = left / widthPx * 2f - 1f
        val x1 = right / widthPx * 2f - 1f
        val yTop = 1f - top / heightPx * 2f
        val yBot = 1f - bottom / heightPx * 2f
        val z = slot.ndcZ
        val a = slot.alpha

        drawTextures[quadIndex] = textureId
        val base = quadIndex * 6 * STRIDE
        writeVertex(base, x0, yTop, z, 0f, 0f, a)
        writeVertex(base + STRIDE, x0, yBot, z, 0f, 1f, a)
        writeVertex(base + STRIDE * 2, x1, yTop, z, 1f, 0f, a)
        writeVertex(base + STRIDE * 3, x1, yTop, z, 1f, 0f, a)
        writeVertex(base + STRIDE * 4, x0, yBot, z, 0f, 1f, a)
        writeVertex(base + STRIDE * 5, x1, yBot, z, 1f, 1f, a)
    }

    private fun writeVertex(offset: Int, x: Float, y: Float, z: Float, u: Float, v: Float, alpha: Float) {
        vertices[offset] = x
        vertices[offset + 1] = y
        vertices[offset + 2] = z
        vertices[offset + 3] = u
        vertices[offset + 4] = v
        vertices[offset + 5] = alpha
    }

    private fun ensureBuffer(): FloatBuffer =
        staging
            ?: ByteBuffer.allocateDirect(vertices.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().also {
                staging = it
            }

    private fun evict(cap: Int, activeFrame: Long) {
        if (textures.size <= cap) return
        while (textures.size > cap) {
            var oldestIdx = -1
            var oldestFrame = Long.MAX_VALUE
            for (i in 0 until keyList.size) {
                val v = textures[keyList[i]] ?: continue
                if (v.lastUsedFrame < activeFrame && v.lastUsedFrame < oldestFrame) {
                    oldestFrame = v.lastUsedFrame
                    oldestIdx = i
                }
            }
            if (oldestIdx < 0) break
            val lastIdx = keyList.size - 1
            val drop = keyList[oldestIdx]
            keyList[oldestIdx] = keyList[lastIdx]
            keyList.removeAt(lastIdx)
            val removed = textures.remove(drop) ?: continue
            if (removed.textureId != 0) {
                glId[0] = removed.textureId
                GLES20.glDeleteTextures(1, glId, 0)
            }
        }
    }

    companion object {
        private const val STRIDE = 6
        private val ATTRS = listOf("aPos", "aUv", "aAlpha")
    }
}
