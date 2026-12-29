package app.omniroute.santiago.map

import app.omniroute.santiago.rendering.MarkerAtlas
import app.omniroute.santiago.rendering.MarkerBatch
import app.omniroute.santiago.rendering.MarkerPen
import app.omniroute.santiago.rendering.MarkerPicture
import app.omniroute.santiago.rendering.MarkerSprite
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sinh

private const val RADIUS = 6_378_137.0
/** Origins snap to this grid (Mercator metres), so a still map keeps the same scene from step to step. */
private const val ORIGIN_GRID = 4096.0

/**
 * Sizes, zoom steps and offsets of the vehicle and Follow markers, in MapLibre's logical pixels: what the style layers
 * they replaced said (`vehicle-*` and `follow-*`), kept in one place for the map layer, the drawing without it and the
 * tap test.
 */
internal object MarkerRules {
    /** From this tilt on, coaches stand up as boxes and the badge rises above them. */
    const val RAISED_MIN_TILT = 3.0
    const val OUTLINE_PX = 1.15f
    const val DISC_STROKE_PX = 1.2
    const val FOCUS_STROKE_PX = 2.5
    const val FOCUS_FILL_ALPHA = 0.16f
    const val FOCUS_STROKE_ALPHA = 0.90f
    const val HEADSIGN_EM = 11.0
    const val SECTOR_OFFSET_PX = -0.4 * 11.0
    const val GPS_HALO_PX = 22.0
    const val GPS_HALO_ALPHA = 0.21f
    const val GPS_ACCURACY_ALPHA = 0.45f
    const val GPS_BLUE = 0xff0a84ff.toInt()
    const val BELLOWS_LIGHT = 0xff59606b.toInt()
    const val BELLOWS_DARK = 0xff3a4049.toInt()
    /** Sprites are placed in the atlas this much before the zoom that shows them, for a pinch between two steps. */
    const val PILL_READY_ZOOM = VehicleGlyphMetrics.BODY_MIN_ZOOM
    const val HEADSIGN_READY_ZOOM = VehicleGlyphMetrics.DEST_MIN_ZOOM - 1.0

    private fun line(zoom: Double, z0: Double, v0: Double, z1: Double, v1: Double) =
        v0 + (v1 - v0) * ((zoom - z0) / (z1 - z0)).coerceIn(0.0, 1.0)

    fun bodies(zoom: Double) = zoom >= VehicleGlyphMetrics.BODY_MIN_ZOOM

    fun bellowsPx(zoom: Double) = line(zoom, 15.0, 3.5, 18.0, 12.0)

    fun discPx(zoom: Double) = line(zoom, 15.0, 4.5, 17.0, 7.0)

    fun focusPx(zoom: Double) =
        if (zoom < 15.0) line(zoom, 12.0, 16.0, 15.0, 18.0) else line(zoom, 15.0, 18.0, 18.0, 24.0)

    fun pictogramScale(zoom: Double) =
        if (zoom < 14.0) line(zoom, 8.0, 0.5, 14.0, 0.62) else line(zoom, 14.0, 0.62, 15.0, 0.70)

    fun badgeScale(zoom: Double) = if (zoom >= 18.0) 0.95 else 0.8

    fun pill(zoom: Double) = zoom >= VehicleGlyphMetrics.VEH_PILL_ZOOM

    fun labels(zoom: Double) = zoom >= VehicleGlyphMetrics.DEST_MIN_ZOOM

    fun badgeOffset(raised: Boolean) =
        -(if (raised) VEHICLE_BADGE_OFFSET_3D_DP else VEHICLE_BADGE_OFFSET_2D_DP).toDouble()

    /** The headsign's lower edge above the vehicle's point. */
    fun headsignOffset(zoom: Double, raised: Boolean): Double {
        val em = if (zoom >= 18.0) (if (raised) -4.0 else -3.3) else (if (raised) -3.5 else -2.8)
        return em * HEADSIGN_EM
    }
}

/**
 * What the vehicle layer or the Follow layer shows at one moment: plain numbers the main thread writes in a motion step
 * and MapLibre's render thread lays out for each frame's camera ([paint]). Places are Web Mercator metres east and
 * north of an origin near the camera, so single precision holds them to the millimetre.
 */
internal class MarkerScene : MarkerPicture {
    override var atlasGeneration = 0
    var originX = 0.0
        private set

    var originY = 0.0
        private set

    var dark = false

    /** A coach: up to eight corners (x, y each), its height in metres, its alpha flat and its alpha standing. */
    var carF = FloatArray(CAR_F * 32)
        private set

    /** A coach: corner count, fill, edge, 1 when it runs underground. */
    var carI = IntArray(CAR_I * 32)
        private set

    private var carZ = FloatArray(32)
    private var bellowsZ = FloatArray(32)
    private var discZ = FloatArray(8)
    private var focusZ = FloatArray(2)
    private var badgeZ = FloatArray(64)
    private var hasElevation = false

    var cars = 0
        private set

    /** A bellows between two coaches: both ends and its alpha. */
    var bellowsF = FloatArray(BELLOWS_F * 32)
        private set

    var bellows = 0
        private set

    /** A vehicle without a body to draw: its point and alpha; fill and edge. */
    var discF = FloatArray(DISC_F * 8)
        private set

    var discI = IntArray(DISC_I * 8)
        private set

    var discs = 0
        private set

    /** The ring round the selected vehicle: its point; its colour. */
    var focusF = FloatArray(FOCUS_F * 2)
        private set

    var focusI = IntArray(2)
        private set

    var focuses = 0
        private set

    /** A platform sector letter: its point; its sprite. */
    var sectorF = FloatArray(SECTOR_F * 8)
        private set

    var sectorI = IntArray(8)
        private set

    var sectors = 0
        private set

    /**
     * A vehicle's badge: its point, the pictogram's alpha, the badge's alpha; icon, pill and headsign sprites, 1 when
     * set aside.
     */
    var badgeF = FloatArray(BADGE_F * 64)
        private set

    var badgeI = IntArray(BADGE_I * 64)
        private set

    var badges = 0
        private set

    /** Follow markers: -1 for a sprite means the marker is not shown. */
    var estimatedSprite = -1
        private set

    var rideSprite = -1
        private set

    var gpsSprite = -1
        private set

    private var coneSprite = -1
    private val followF = FloatArray(12)

    /** The part of the scene that can be seen ([limit]). */
    private var limitWest = Float.NEGATIVE_INFINITY
    private var limitSouth = Float.NEGATIVE_INFINITY
    private var limitEast = Float.POSITIVE_INFINITY
    private var limitNorth = Float.POSITIVE_INFINITY

    private val sprite = MarkerSprite()
    private var order = IntArray(0)
    private var orderTmp = IntArray(0)
    private var depth = FloatArray(0)

    override val empty: Boolean
        get() =
            cars == 0 &&
                bellows == 0 &&
                discs == 0 &&
                focuses == 0 &&
                sectors == 0 &&
                badges == 0 &&
                estimatedSprite < 0 &&
                rideSprite < 0 &&
                gpsSprite < 0

    /** Starts a new scene round [longitude], [latitude]. */
    fun begin(longitude: Double, latitude: Double, dark: Boolean, atlasGeneration: Int) {
        originX = floor(cityMercX(longitude) / ORIGIN_GRID) * ORIGIN_GRID
        originY = floor(cityMercY(latitude.coerceIn(-85.0, 85.0)) / ORIGIN_GRID) * ORIGIN_GRID
        this.dark = dark
        this.atlasGeneration = atlasGeneration
        cars = 0
        bellows = 0
        discs = 0
        focuses = 0
        sectors = 0
        badges = 0
        hasElevation = false
        estimatedSprite = -1
        rideSprite = -1
        gpsSprite = -1
        coneSprite = -1
        limitWest = Float.NEGATIVE_INFINITY
        limitSouth = Float.NEGATIVE_INFINITY
        limitEast = Float.POSITIVE_INFINITY
        limitNorth = Float.POSITIVE_INFINITY
    }

    /** While the camera rests, only this part can be seen: [differsVisibly] passes over what moves outside it. */
    fun limit(west: Double, south: Double, east: Double, north: Double) {
        limitWest = west.toFloat()
        limitSouth = south.toFloat()
        limitEast = east.toFloat()
        limitNorth = north.toFloat()
    }

    /** Neither [f] nor [g], the same shape at two moments, reaches the [limit]: [n] points from [at] on. */
    private fun away(f: FloatArray, g: FloatArray, at: Int, n: Int): Boolean {
        var x0 = f[at]
        var x1 = x0
        var y0 = f[at + 1]
        var y1 = y0
        for (k in 0 until n) {
            val p = at + 2 * k
            x0 = minOf(x0, f[p], g[p])
            x1 = maxOf(x1, f[p], g[p])
            y0 = minOf(y0, f[p + 1], g[p + 1])
            y1 = maxOf(y1, f[p + 1], g[p + 1])
        }
        // (a place that is no number compares as false: not away)
        return x1 < limitWest || x0 > limitEast || y1 < limitSouth || y0 > limitNorth
    }

    fun x(longitude: Double) = cityMercX(longitude) - originX

    fun y(latitude: Double) = cityMercY(latitude) - originY

    fun longitude(x: Double) = Math.toDegrees((originX + x) / RADIUS)

    fun latitude(y: Double) = Math.toDegrees(atan(sinh((originY + y) / RADIUS)))

    /** Opens a coach of [n] corners; [corner] follows for each. */
    fun car(
        n: Int,
        height: Float,
        alpha: Float,
        alphaRaised: Float,
        fill: Int,
        edge: Int,
        under: Boolean,
        baseZ: Float = 0f,
    ) {
        if ((cars + 1) * CAR_F > carF.size) {
            carF = carF.copyOf(carF.size * 2)
            carI = carI.copyOf(carI.size * 2)
        }
        if (cars >= carZ.size) carZ = carZ.copyOf(carZ.size * 2)
        carZ[cars] = baseZ
        if (baseZ != 0f) hasElevation = true
        val f = cars * CAR_F
        carF[f + 16] = height
        carF[f + 17] = alpha
        carF[f + 18] = alphaRaised
        val i = cars * CAR_I
        carI[i] = n.coerceAtMost(MarkerPen.MAX_POINTS)
        carI[i + 1] = fill
        carI[i + 2] = edge
        carI[i + 3] = if (under) 1 else 0
        cars++
    }

    /** Corner [index] of the coach last opened. */
    fun corner(index: Int, x: Double, y: Double) {
        if (cars == 0 || index !in 0 until MarkerPen.MAX_POINTS) return
        val f = (cars - 1) * CAR_F + 2 * index
        carF[f] = x.toFloat()
        carF[f + 1] = y.toFloat()
    }

    fun bellows(x0: Double, y0: Double, x1: Double, y1: Double, alpha: Float, baseZ: Float = 0f) {
        if ((bellows + 1) * BELLOWS_F > bellowsF.size) bellowsF = bellowsF.copyOf(bellowsF.size * 2)
        if (bellows >= bellowsZ.size) bellowsZ = bellowsZ.copyOf(bellowsZ.size * 2)
        bellowsZ[bellows] = baseZ
        if (baseZ != 0f) hasElevation = true
        val f = bellows++ * BELLOWS_F
        bellowsF[f] = x0.toFloat()
        bellowsF[f + 1] = y0.toFloat()
        bellowsF[f + 2] = x1.toFloat()
        bellowsF[f + 3] = y1.toFloat()
        bellowsF[f + 4] = alpha
    }

    fun disc(x: Double, y: Double, alpha: Float, fill: Int, edge: Int, baseZ: Float = 0f) {
        if ((discs + 1) * DISC_F > discF.size) {
            discF = discF.copyOf(discF.size * 2)
            discI = discI.copyOf(discI.size * 2)
        }
        if (discs >= discZ.size) discZ = discZ.copyOf(discZ.size * 2)
        discZ[discs] = baseZ
        if (baseZ != 0f) hasElevation = true
        val f = discs * DISC_F
        discF[f] = x.toFloat()
        discF[f + 1] = y.toFloat()
        discF[f + 2] = alpha
        discI[discs * DISC_I] = fill
        discI[discs * DISC_I + 1] = edge
        discs++
    }

    fun focus(x: Double, y: Double, color: Int, baseZ: Float = 0f) {
        if ((focuses + 1) * FOCUS_F > focusF.size) {
            focusF = focusF.copyOf(focusF.size * 2)
            focusI = focusI.copyOf(focusI.size * 2)
        }
        if (focuses >= focusZ.size) focusZ = focusZ.copyOf(focusZ.size * 2)
        focusZ[focuses] = baseZ
        if (baseZ != 0f) hasElevation = true
        focusF[focuses * FOCUS_F] = x.toFloat()
        focusF[focuses * FOCUS_F + 1] = y.toFloat()
        focusI[focuses++] = color
    }

    fun sector(x: Double, y: Double, sprite: Int) {
        if (sprite < 0) return
        if ((sectors + 1) * SECTOR_F > sectorF.size) {
            sectorF = sectorF.copyOf(sectorF.size * 2)
            sectorI = sectorI.copyOf(sectorI.size * 2)
        }
        sectorF[sectors * SECTOR_F] = x.toFloat()
        sectorF[sectors * SECTOR_F + 1] = y.toFloat()
        sectorI[sectors++] = sprite
    }

    /** Badges are drawn in the order they are added: the selected vehicle's last. */
    fun badge(
        x: Double,
        y: Double,
        iconAlpha: Float,
        badgeAlpha: Float,
        icon: Int,
        pill: Int,
        headsign: Int,
        aside: Boolean,
        baseZ: Float = 0f,
    ) {
        if ((badges + 1) * BADGE_F > badgeF.size) {
            badgeF = badgeF.copyOf(badgeF.size * 2)
            badgeI = badgeI.copyOf(badgeI.size * 2)
        }
        if (badges >= badgeZ.size) badgeZ = badgeZ.copyOf(badgeZ.size * 2)
        badgeZ[badges] = baseZ
        if (baseZ != 0f) hasElevation = true
        val f = badges * BADGE_F
        badgeF[f] = x.toFloat()
        badgeF[f + 1] = y.toFloat()
        badgeF[f + 2] = iconAlpha
        badgeF[f + 3] = badgeAlpha
        val i = badges * BADGE_I
        badgeI[i] = icon
        badgeI[i + 1] = pill
        badgeI[i + 2] = headsign
        badgeI[i + 3] = if (aside) 1 else 0
        badges++
    }

    /** `.route-now`: the estimated position while no GPS fix leads the journey. */
    fun estimated(x: Double, y: Double, alpha: Float, sprite: Int) {
        followF[0] = x.toFloat()
        followF[1] = y.toFloat()
        followF[2] = alpha
        estimatedSprite = sprite
    }

    /** `.route-veh`: the ride being followed. */
    fun ride(x: Double, y: Double, alpha: Float, sprite: Int) {
        followF[3] = x.toFloat()
        followF[4] = y.toFloat()
        followF[5] = alpha
        rideSprite = sprite
    }

    /** `.user-dot`: [accuracy] in Mercator metres (0: no ring), [heading] in degrees from north (NaN: no cone). */
    fun gps(x: Double, y: Double, alpha: Float, accuracy: Float, heading: Float, dot: Int, cone: Int) {
        followF[6] = x.toFloat()
        followF[7] = y.toFloat()
        followF[8] = alpha
        followF[9] = accuracy
        followF[10] = heading
        gpsSprite = dot
        coneSprite = cone
    }

    val estimatedX
        get() = followF[0]

    val estimatedY
        get() = followF[1]

    val estimatedAlpha
        get() = followF[2]

    val rideX
        get() = followF[3]

    val rideY
        get() = followF[4]

    val rideAlpha
        get() = followF[5]

    val gpsX
        get() = followF[6]

    val gpsY
        get() = followF[7]

    val gpsAlpha
        get() = followF[8]

    val gpsAccuracy
        get() = followF[9]

    val gpsHeading
        get() = followF[10]

    val gpsCone
        get() = coneSprite

    /**
     * True when [other] differs in any appearance/structure field or when any vertex moved by at least
     * [maxDeltaMercatorM] (Euclidean) in Web Mercator metres. Used to skip publishing sub-quarter-pixel ticks. What
     * moved outside the [limit] of this scene, then and now, does not count.
     */
    fun differsVisibly(other: MarkerScene, maxDeltaMercatorM: Float): Boolean {
        if (atlasGeneration != other.atlasGeneration || dark != other.dark || hasElevation != other.hasElevation)
            return true
        if (originX.toRawBits() != other.originX.toRawBits() || originY.toRawBits() != other.originY.toRawBits())
            return true
        val nCars = cars
        val nBel = bellows
        val nDisc = discs
        val nFoc = focuses
        val nSec = sectors
        val nBdg = badges
        if (
            nCars != other.cars ||
                nBel != other.bellows ||
                nDisc != other.discs ||
                nFoc != other.focuses ||
                nSec != other.sectors ||
                nBdg != other.badges
        )
            return true
        if (
            estimatedSprite != other.estimatedSprite ||
                rideSprite != other.rideSprite ||
                gpsSprite != other.gpsSprite ||
                coneSprite != other.coneSprite
        )
            return true

        val maxSq = maxDeltaMercatorM * maxDeltaMercatorM
        val cf = carF
        val ocf = other.carF
        val ci = carI
        val oci = other.carI
        for (c in 0 until nCars) {
            val i = c * CAR_I
            val n = ci[i]
            if (n != oci[i] || ci[i + 1] != oci[i + 1] || ci[i + 2] != oci[i + 2] || ci[i + 3] != oci[i + 3])
                return true
            val f = c * CAR_F
            if (
                cf[f + 16].toRawBits() != ocf[f + 16].toRawBits() ||
                    cf[f + 17].toRawBits() != ocf[f + 17].toRawBits() ||
                    cf[f + 18].toRawBits() != ocf[f + 18].toRawBits()
            )
                return true
            for (k in 0 until n) {
                val p = f + 2 * k
                val dx = cf[p] - ocf[p]
                val dy = cf[p + 1] - ocf[p + 1]
                if (!(dx * dx + dy * dy < maxSq)) {
                    if (away(cf, ocf, f, n)) break
                    return true
                }
            }
        }
        val bf = bellowsF
        val obf = other.bellowsF
        for (b in 0 until nBel) {
            val f = b * BELLOWS_F
            if (bf[f + 4].toRawBits() != obf[f + 4].toRawBits()) return true
            val dx0 = bf[f] - obf[f]
            val dy0 = bf[f + 1] - obf[f + 1]
            val dx1 = bf[f + 2] - obf[f + 2]
            val dy1 = bf[f + 3] - obf[f + 3]
            if (!(dx0 * dx0 + dy0 * dy0 < maxSq && dx1 * dx1 + dy1 * dy1 < maxSq) && !away(bf, obf, f, 2)) return true
        }
        val df = discF
        val odf = other.discF
        val di = discI
        val odi = other.discI
        for (d in 0 until nDisc) {
            val i = d * DISC_I
            if (di[i] != odi[i] || di[i + 1] != odi[i + 1]) return true
            val f = d * DISC_F
            if (df[f + 2].toRawBits() != odf[f + 2].toRawBits()) return true
            val dx = df[f] - odf[f]
            val dy = df[f + 1] - odf[f + 1]
            if (!(dx * dx + dy * dy < maxSq) && !away(df, odf, f, 1)) return true
        }
        val ff = focusF
        val off = other.focusF
        val fi = focusI
        val ofi = other.focusI
        for (r in 0 until nFoc) {
            if (fi[r] != ofi[r]) return true
            val f = r * FOCUS_F
            val dx = ff[f] - off[f]
            val dy = ff[f + 1] - off[f + 1]
            if (!(dx * dx + dy * dy < maxSq)) return true
        }
        val sf = sectorF
        val osf = other.sectorF
        val si = sectorI
        val osi = other.sectorI
        for (s in 0 until nSec) {
            if (si[s] != osi[s]) return true
            val f = s * SECTOR_F
            val dx = sf[f] - osf[f]
            val dy = sf[f + 1] - osf[f + 1]
            if (!(dx * dx + dy * dy < maxSq)) return true
        }
        val bdgF = badgeF
        val obdgF = other.badgeF
        val bdgI = badgeI
        val obdgI = other.badgeI
        for (b in 0 until nBdg) {
            val i = b * BADGE_I
            if (
                bdgI[i] != obdgI[i] ||
                    bdgI[i + 1] != obdgI[i + 1] ||
                    bdgI[i + 2] != obdgI[i + 2] ||
                    bdgI[i + 3] != obdgI[i + 3]
            )
                return true
            val f = b * BADGE_F
            if (
                bdgF[f + 2].toRawBits() != obdgF[f + 2].toRawBits() ||
                    bdgF[f + 3].toRawBits() != obdgF[f + 3].toRawBits()
            )
                return true
            val dx = bdgF[f] - obdgF[f]
            val dy = bdgF[f + 1] - obdgF[f + 1]
            if (!(dx * dx + dy * dy < maxSq) && !away(bdgF, obdgF, f, 1)) return true
        }
        if (hasElevation) {
            for (c in 0 until nCars) if (carZ[c].toRawBits() != other.carZ[c].toRawBits()) return true
            for (b in 0 until nBel) if (bellowsZ[b].toRawBits() != other.bellowsZ[b].toRawBits()) return true
            for (d in 0 until nDisc) if (discZ[d].toRawBits() != other.discZ[d].toRawBits()) return true
            for (r in 0 until nFoc) if (focusZ[r].toRawBits() != other.focusZ[r].toRawBits()) return true
            for (b in 0 until nBdg) if (badgeZ[b].toRawBits() != other.badgeZ[b].toRawBits()) return true
        }
        val fol = followF
        val ofol = other.followF
        if (estimatedSprite >= 0) for (i in 0..2) if (fol[i].toRawBits() != ofol[i].toRawBits()) return true
        if (rideSprite >= 0) for (i in 3..5) if (fol[i].toRawBits() != ofol[i].toRawBits()) return true
        if (gpsSprite >= 0) for (i in 6..10) if (fol[i].toRawBits() != ofol[i].toRawBits()) return true
        return false
    }

    /** Equal for scenes that draw the same: a step that changed nothing asks for no new frame. */
    fun fingerprint(): Long {
        var h = 1125899906842597L
        val prime = 1099511628211L
        h = (h xor atlasGeneration.toLong()) * prime
        h = (h xor (if (dark) 1L else 0L)) * prime
        val ox = originX.toRawBits()
        h = (h xor ox.toInt().toLong()) * prime
        h = (h xor (ox ushr 32).toInt().toLong()) * prime
        val oy = originY.toRawBits()
        h = (h xor oy.toInt().toLong()) * prime
        h = (h xor (oy ushr 32).toInt().toLong()) * prime
        val nCars = cars
        h = (h xor nCars.toLong()) * prime
        val cf = carF
        val ci = carI
        for (c in 0 until nCars) {
            val n = ci[c * CAR_I]
            val fBase = c * CAR_F
            val corners = 2 * n
            for (k in 0 until corners) h = (h xor cf[fBase + k].toRawBits().toLong()) * prime
            for (k in 16 until CAR_F) h = (h xor cf[fBase + k].toRawBits().toLong()) * prime
        }
        val ciLen = nCars * CAR_I
        for (i in 0 until ciLen) h = (h xor ci[i].toLong()) * prime
        val nBel = bellows
        h = (h xor nBel.toLong()) * prime
        val bf = bellowsF
        val bfLen = nBel * BELLOWS_F
        for (i in 0 until bfLen) h = (h xor bf[i].toRawBits().toLong()) * prime
        val nDisc = discs
        h = (h xor nDisc.toLong()) * prime
        val df = discF
        val dfLen = nDisc * DISC_F
        for (i in 0 until dfLen) h = (h xor df[i].toRawBits().toLong()) * prime
        val di = discI
        val diLen = nDisc * DISC_I
        for (i in 0 until diLen) h = (h xor di[i].toLong()) * prime
        val nFoc = focuses
        h = (h xor nFoc.toLong()) * prime
        val ff = focusF
        val ffLen = nFoc * FOCUS_F
        for (i in 0 until ffLen) h = (h xor ff[i].toRawBits().toLong()) * prime
        val fi = focusI
        for (i in 0 until nFoc) h = (h xor fi[i].toLong()) * prime
        val nSec = sectors
        h = (h xor nSec.toLong()) * prime
        val sf = sectorF
        val sfLen = nSec * SECTOR_F
        for (i in 0 until sfLen) h = (h xor sf[i].toRawBits().toLong()) * prime
        val si = sectorI
        for (i in 0 until nSec) h = (h xor si[i].toLong()) * prime
        val nBdg = badges
        h = (h xor nBdg.toLong()) * prime
        val bdgF = badgeF
        val bdgFLen = nBdg * BADGE_F
        for (i in 0 until bdgFLen) h = (h xor bdgF[i].toRawBits().toLong()) * prime
        val bdgI = badgeI
        val bdgILen = nBdg * BADGE_I
        for (i in 0 until bdgILen) h = (h xor bdgI[i].toLong()) * prime
        if (hasElevation) {
            for (c in 0 until nCars) if (carZ[c].toRawBits() != other.carZ[c].toRawBits()) return true
            for (b in 0 until nBel) if (bellowsZ[b].toRawBits() != other.bellowsZ[b].toRawBits()) return true
            for (d in 0 until nDisc) if (discZ[d].toRawBits() != other.discZ[d].toRawBits()) return true
            for (r in 0 until nFoc) if (focusZ[r].toRawBits() != other.focusZ[r].toRawBits()) return true
            for (b in 0 until nBdg) if (badgeZ[b].toRawBits() != other.badgeZ[b].toRawBits()) return true
        }
        val fol = followF
        h = (h xor estimatedSprite.toLong()) * prime
        if (estimatedSprite >= 0) for (i in 0..2) h = (h xor fol[i].toRawBits().toLong()) * prime
        h = (h xor rideSprite.toLong()) * prime
        if (rideSprite >= 0) for (i in 3..5) h = (h xor fol[i].toRawBits().toLong()) * prime
        h = (h xor gpsSprite.toLong()) * prime
        h = (h xor coneSprite.toLong()) * prime
        if (gpsSprite >= 0) for (i in 6..10) h = (h xor fol[i].toRawBits().toLong()) * prime
        if (hasElevation) {
            for (c in 0 until nCars) h = (h xor carZ[c].toRawBits().toLong()) * prime
            for (b in 0 until nBel) h = (h xor bellowsZ[b].toRawBits().toLong()) * prime
            for (d in 0 until nDisc) h = (h xor discZ[d].toRawBits().toLong()) * prime
            for (r in 0 until nFoc) h = (h xor focusZ[r].toRawBits().toLong()) * prime
            for (b in 0 until nBdg) h = (h xor badgeZ[b].toRawBits().toLong()) * prime
        }
        return h
    }

    override fun paint(pen: MarkerPen, atlas: MarkerAtlas, table: MarkerAtlas.Table?) {
        val camera = pen.camera
        camera.origin(originX, originY)
        val zoom = camera.zoom
        val raised = camera.pitch >= MarkerRules.RAISED_MIN_TILT
        if (MarkerRules.bodies(zoom)) {
            val color = if (dark) MarkerRules.BELLOWS_DARK else MarkerRules.BELLOWS_LIGHT
            val width = MarkerRules.bellowsPx(zoom)
            for (b in 0 until bellows) {
                val f = b * BELLOWS_F
                pen.band(
                    bellowsF[f].toDouble(),
                    bellowsF[f + 1].toDouble(),
                    bellowsF[f + 2].toDouble(),
                    bellowsF[f + 3].toDouble(),
                    width,
                    MarkerBatch.rgba(color, bellowsF[f + 4]),
                    if (hasElevation && raised) bellowsZ[b].toDouble() else 0.0,
                )
            }
            if (raised) paintRaised(pen) else paintFlat(pen)
            val radius = MarkerRules.discPx(zoom)
            for (d in 0 until discs) {
                val alpha = discF[d * DISC_F + 2]
                pen.circle(
                    discF[d * DISC_F].toDouble(),
                    discF[d * DISC_F + 1].toDouble(),
                    radius,
                    MarkerRules.DISC_STROKE_PX,
                    MarkerBatch.rgba(discI[d * DISC_I], alpha),
                    MarkerBatch.rgba(discI[d * DISC_I + 1], alpha),
                    if (hasElevation && raised) discZ[d].toDouble() else 0.0,
                )
            }
        }
        for (r in 0 until focuses) {
            pen.circle(
                focusF[r * FOCUS_F].toDouble(),
                focusF[r * FOCUS_F + 1].toDouble(),
                MarkerRules.focusPx(zoom),
                MarkerRules.FOCUS_STROKE_PX,
                MarkerBatch.rgba(focusI[r], MarkerRules.FOCUS_FILL_ALPHA),
                MarkerBatch.rgba(focusI[r], MarkerRules.FOCUS_STROKE_ALPHA),
                if (hasElevation && raised) focusZ[r].toDouble() else 0.0,
            )
        }
        if (table != null) paintBadges(pen, atlas, table, zoom, raised)
        paintFollow(pen, atlas, table)
    }

    private fun paintFlat(pen: MarkerPen) {
        for (c in 0 until cars) {
            val f = c * CAR_F
            val i = c * CAR_I
            val alpha = carF[f + 17]
            val under = carI[i + 3] != 0
            pen.polygon(
                carF,
                f,
                carI[i],
                0.0,
                MarkerBatch.rgba(carI[i + 1], alpha),
                // (the dashes of a coach underground keep their full strength, as the tunnel line they replace did)
                MarkerBatch.rgba(carI[i + 2], if (under) 1f else alpha),
                MarkerRules.OUTLINE_PX,
                dashed = under,
            )
        }
    }

    private fun paintRaised(pen: MarkerPen) {
        val camera = pen.camera
        val nCars = cars
        if (nCars == 0) return
        if (order.size < nCars) {
            val cap = nCars + 16
            order = IntArray(cap)
            orderTmp = IntArray(cap)
            depth = FloatArray(cap)
        }
        // Underground coaches keep their dashed outline on the ground. Nothing here writes depth, so the bodies
        // are drawn from the farthest to the nearest.
        val cf = carF
        val ci = carI
        var sorted = true
        var prevW = Float.POSITIVE_INFINITY
        for (c in 0 until nCars) {
            val f = c * CAR_F
            val i = c * CAR_I
            val n = ci[i]
            if (ci[i + 3] != 0)
                pen.polygon(cf, f, n, 0.0, 0, MarkerBatch.rgba(ci[i + 2], 1f), MarkerRules.OUTLINE_PX, dashed = true)
            var mx = 0.0
            var my = 0.0
            for (k in 0 until n) {
                mx += cf[f + 2 * k]
                my += cf[f + 2 * k + 1]
            }
            val bz = if (hasElevation) carZ[c].toDouble() else 0.0
            val w = camera.projectW(mx / n, my / n, bz).toFloat()
            depth[c] = w
            order[c] = c
            if (w > prevW) sorted = false
            prevW = w
        }
        if (!sorted) {
            if (nCars <= 32) {
                for (c in 1 until nCars) {
                    val idx = order[c]
                    val w = depth[idx]
                    var at = c
                    while (at > 0 && depth[order[at - 1]] < w) {
                        order[at] = order[at - 1]
                        at--
                    }
                    order[at] = idx
                }
            } else {
                stableSortDescending(nCars)
            }
        }
        for (k in 0 until nCars) {
            val c = order[k]
            val f = c * CAR_F
            val i = c * CAR_I
            val bz = if (hasElevation) carZ[c].toDouble() else 0.0
            pen.prism(cf, f, ci[i], cf[f + 16].toDouble(), ci[i + 1], cf[f + 18], bz)
        }
    }

    /** Bottom-up stable merge sort of `order[0 until n]` by descending `depth[car]`. */
    private fun stableSortDescending(n: Int) {
        var src = order
        var dst = orderTmp
        var width = 1
        while (width < n) {
            var left = 0
            while (left < n) {
                val mid = minOf(left + width, n)
                val right = minOf(mid + width, n)
                var i = left
                var j = mid
                var k = left
                while (i < mid && j < right) {
                    // >= preserves original index order on equal depth (matches insertion sort).
                    if (depth[src[i]] >= depth[src[j]]) dst[k++] = src[i++] else dst[k++] = src[j++]
                }
                while (i < mid) dst[k++] = src[i++]
                while (j < right) dst[k++] = src[j++]
                left = right
            }
            val swap = src
            src = dst
            dst = swap
            width = width shl 1
        }
        if (src !== order) System.arraycopy(src, 0, order, 0, n)
    }

    private fun paintBadges(
        pen: MarkerPen,
        atlas: MarkerAtlas,
        table: MarkerAtlas.Table,
        zoom: Double,
        raised: Boolean,
    ) {
        if (MarkerRules.labels(zoom)) {
            for (s in 0 until sectors) {
                if (!atlas.sprite(table, sectorI[s], sprite)) continue
                pen.sprite(
                    sectorF[s * SECTOR_F].toDouble(),
                    sectorF[s * SECTOR_F + 1].toDouble(),
                    0.0,
                    sprite,
                    1.0,
                    0.5,
                    0.5,
                    0.0,
                    MarkerRules.SECTOR_OFFSET_PX,
                    1f,
                )
            }
        }
        if (!MarkerRules.bodies(zoom)) {
            val scale = MarkerRules.pictogramScale(zoom)
            for (b in 0 until badges) {
                if (!atlas.sprite(table, badgeI[b * BADGE_I], sprite)) continue
                pen.sprite(
                    badgeF[b * BADGE_F].toDouble(),
                    badgeF[b * BADGE_F + 1].toDouble(),
                    0.0,
                    sprite,
                    scale,
                    0.5,
                    0.5,
                    0.0,
                    0.0,
                    badgeF[b * BADGE_F + 2],
                )
            }
            return
        }
        val pill = MarkerRules.pill(zoom)
        val scale = MarkerRules.badgeScale(zoom)
        val offset = MarkerRules.badgeOffset(raised)
        for (b in 0 until badges) {
            val i = b * BADGE_I
            if (badgeI[i + 3] != 0) continue
            // (below the zoom that names the line, and for a vehicle whose pill is not placed yet, the pictogram alone)
            val slot = if (pill && badgeI[i + 1] >= 0) badgeI[i + 1] else badgeI[i]
            if (!atlas.sprite(table, slot, sprite)) continue
            pen.sprite(
                badgeF[b * BADGE_F].toDouble(),
                badgeF[b * BADGE_F + 1].toDouble(),
                if (hasElevation && raised) badgeZ[b].toDouble() else 0.0,
                sprite,
                if (pill) scale else 0.8,
                0.5,
                1.0,
                0.0,
                offset,
                badgeF[b * BADGE_F + 3],
            )
        }
        if (!MarkerRules.labels(zoom)) return
        val lift = MarkerRules.headsignOffset(zoom, raised)
        for (b in 0 until badges) {
            val i = b * BADGE_I
            if (badgeI[i + 3] != 0 || !atlas.sprite(table, badgeI[i + 2], sprite)) continue
            pen.sprite(
                badgeF[b * BADGE_F].toDouble(),
                badgeF[b * BADGE_F + 1].toDouble(),
                if (hasElevation && raised) badgeZ[b].toDouble() else 0.0,
                sprite,
                1.0,
                0.5,
                1.0,
                0.0,
                lift + HEADSIGN_BELOW_TEXT_PX,
                badgeF[b * BADGE_F + 3],
            )
        }
    }

    private fun paintFollow(pen: MarkerPen, atlas: MarkerAtlas, table: MarkerAtlas.Table?) {
        if (table != null && atlas.sprite(table, estimatedSprite, sprite)) {
            pen.sprite(
                estimatedX.toDouble(),
                estimatedY.toDouble(),
                0.0,
                sprite,
                1.0,
                0.5,
                0.5,
                0.0,
                0.0,
                estimatedAlpha,
            )
        }
        if (table != null && atlas.sprite(table, rideSprite, sprite)) {
            pen.sprite(rideX.toDouble(), rideY.toDouble(), 0.0, sprite, 1.0, 0.5, 0.5, 0.0, 0.0, rideAlpha)
        }
        if (gpsSprite < 0) return
        val x = gpsX.toDouble()
        val y = gpsY.toDouble()
        val alpha = gpsAlpha
        if (gpsAccuracy > 0f) {
            pen.groundRing(
                x,
                y,
                gpsAccuracy.toDouble(),
                1.0,
                MarkerBatch.rgba(MarkerRules.GPS_BLUE, MarkerRules.GPS_ACCURACY_ALPHA * alpha),
            )
        }
        pen.circle(
            x,
            y,
            MarkerRules.GPS_HALO_PX,
            0.0,
            MarkerBatch.rgba(MarkerRules.GPS_BLUE, MarkerRules.GPS_HALO_ALPHA * alpha),
            0,
        )
        if (table == null) return
        if (!gpsHeading.isNaN() && atlas.sprite(table, coneSprite, sprite))
            pen.groundSprite(x, y, sprite, gpsHeading.toDouble(), alpha)
        if (atlas.sprite(table, gpsSprite, sprite)) pen.sprite(x, y, 0.0, sprite, 1.0, 0.5, 0.5, 0.0, 0.0, alpha)
    }

    companion object {
        const val CAR_F = 19
        const val CAR_I = 4
        const val BELLOWS_F = 5
        const val DISC_F = 3
        const val DISC_I = 2
        const val FOCUS_F = 2
        const val SECTOR_F = 2
        const val BADGE_F = 4
        const val BADGE_I = 4
        /** The headsign sprite keeps this much room under its letters. */
        const val HEADSIGN_BELOW_TEXT_PX = 1.0

        /** Web Mercator metres a true metre at [latitude]. */
        fun stretch(latitude: Double) = 1.0 / cos(Math.toRadians(latitude)).coerceAtLeast(0.01)
    }
}
