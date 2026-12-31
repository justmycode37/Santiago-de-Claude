package app.omniroute.santiago.terrain

import app.omniroute.santiago.bridges.DeckIndex
import app.omniroute.santiago.bridges.metres
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Body
import app.omniroute.santiago.map.Fleet
import app.omniroute.santiago.map.FleetView
import app.omniroute.santiago.map.TunnelNetwork
import app.omniroute.santiago.map.VehicleBadgeKey
import app.omniroute.santiago.map.VehicleDesign
import app.omniroute.santiago.map.VehicleGlyph
import app.omniroute.santiago.map.VehicleHull
import app.omniroute.santiago.map.VehicleMotion
import app.omniroute.santiago.map.onRails
import app.omniroute.santiago.map.vehicleGlyph
import app.omniroute.santiago.map.vehicleWindow
import java.util.Locale
import kante.v1.Mode
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sqrt
import org.json.JSONObject

/** When and how many live bodies the tilted terrain view stands up. Pure, so the limits are tested. */
internal object TerrainFleetRules {
    /** As the main map: bodies from zoom 15, and only in a tilted view (vehicle-3d.ts TILTED). */
    fun visible(cam: TerrainCamera) = cam.pitchDeg > 3.0 && cam.zoom >= 15.0

    /** Real metres round the camera target in which vehicles are kept. */
    fun radius(zoom: Double) =
        when {
            zoom < 16.0 -> 2600.0
            zoom < 17.0 -> 1500.0
            else -> 900.0
        }

    /** Keep the subscription stable while dragging within a few city blocks or orbiting. */
    fun area(cam: TerrainCamera, frame: WorldFrame): kante.v1.BBox? {
        if (!visible(cam)) return null
        val r = radius(cam.zoom)
        val step = frame.z(r * 0.5, 0.0)
        val lat = frame.lat(round(cam.targetY / step) * step)
        val lon = frame.lon(round(cam.targetX / step) * step)
        if (lat !in 45.3..48.3 || lon !in 5.3..11.0) return null
        return vehicleWindow(coord(lat, lon), r * 1.65)
    }

    /** What the fleet has to know of the camera: only what is round its target is meshed. */
    fun view(
        cam: TerrainCamera,
        frame: WorldFrame,
        density: Float,
        nowMs: Long,
        reducedMotion: Boolean,
        tunnels: TunnelNetwork?,
        engineNowS: Double = EngineClock.engineNow(),
        isPublic: Boolean = false,
    ): FleetView {
        val at = coord(frame.lat(cam.targetY), frame.lon(cam.targetX))
        val scale = density * Mercator.stretch(at.lat) / cam.unitsPerDp
        val round = vehicleWindow(at, radius(cam.zoom) * 1.25)
        return FleetView(
            round,
            cam.zoom,
            nowMs,
            engineNowS,
            scale.toFloat(),
            reducedMotion,
            tunnels = tunnels,
            at = at,
            tilted = true,
            isPublic = isPublic,
        )
    }

    fun maxVehicles(lowMemory: Boolean) = if (lowMemory) 40 else 120

    fun maxCars(lowMemory: Boolean) = if (lowMemory) 48 else MAX_FLEET_CARS

    const val MAX_FLEET_CARS = 144
}

/** Cab profile of a body. Symbolic designs from VehicleBodies; boats, cabins and others get a plain box. */
internal class FleetProfile(
    val height: Double,
    val nose: Double,
    val tipWidth: Double,
    val tipTop: Double,
    val glass: Boolean,
) {
    companion object {
        private val train = from(VehicleDesign.TRAIN)
        private val tram = from(VehicleDesign.TRAM)
        private val bus = from(VehicleDesign.BUS)
        private val boat = FleetProfile(3.2, 9.0, 0.25, 1.0, false)
        private val cabin = FleetProfile(2.6, 0.3, 0.9, 0.9, true)
        private val other = FleetProfile(3.0, 0.4, 0.9, 0.9, true)

        private fun from(d: VehicleDesign) = FleetProfile(d.height, d.nose, d.tipWidth, d.tipTop, true)

        fun of(body: Body, mode: Mode): FleetProfile =
            when (body.design) {
                VehicleDesign.TRAIN -> train
                VehicleDesign.TRAM -> tram
                VehicleDesign.BUS -> bus
                null ->
                    when (mode) {
                        Mode.MODE_BOAT -> boat
                        Mode.MODE_CABLEWAY,
                        Mode.MODE_LIFT -> cabin
                        else -> other
                    }
            }
    }
}

/** What stays the same of a vehicle from picture to picture: its colours, badges and shape. */
internal class FleetEntry(val motion: VehicleMotion) {
    val rgb: Int = parseRgb(motion.colors.bg)
    val fgRgb: Int = parseRgb(motion.colors.fg, 0xffffff)
    val bgArgb: Int = (0xff shl 24) or rgb
    val fgArgb: Int = (0xff shl 24) or fgRgb
    val profile = FleetProfile.of(motion.body, motion.vehicle.line.mode)
    val rail = motion.vehicle.line.mode.onRails()
    val glyph: VehicleGlyph = vehicleGlyph(motion.vehicle.line.mode)
    val iconKey = VehicleBadgeKey(glyph, bgArgb, fgArgb, "", motion.vehicle.extra, dark = false)
    val pillKey = VehicleBadgeKey(glyph, bgArgb, fgArgb, motion.label, motion.vehicle.extra, dark = false)
    val priorityBase: Float = modePriority(motion.vehicle.line.mode, motion.vehicle.line.category, motion.vehicle.extra)
    val stableHash: Int = run {
        val v = motion.vehicle
        var h = v.tripId.hashCode()
        h = 31 * h + motion.label.hashCode()
        h = 31 * h + v.line.modeValue
        h = 31 * h + v.from.latE7
        31 * h + v.from.lonE7
    }
    @Volatile var lastBadgedFrame: Long = Long.MIN_VALUE
    @Volatile var lastBadgedWasPill: Boolean = false

    /** After another answer its badge stays as it was. */
    fun badgedAs(old: FleetEntry) {
        lastBadgedFrame = old.lastBadgedFrame
        lastBadgedWasPill = old.lastBadgedWasPill
    }

    companion object {
        private val expressCategories =
            setOf(
                "IC",
                "ICE",
                "ICN",
                "EC",
                "IR",
                "IRE",
                "RE",
                "RJ",
                "RJX",
                "TGV",
                "NJ",
                "EN",
                "PE",
                "GEX",
                "BEX",
                "VAE",
                "EXT",
            )

        /** #rgb, #rrggbb or #aarrggbb as 0xRRGGBB; [fallback] for anything else. No android.graphics, so tests run. */
        fun parseRgb(hex: String, fallback: Int = 0x5a6270): Int {
            val s = hex.trim().removePrefix("#")
            val full = if (s.length == 3) s.map { "$it$it" }.joinToString("") else s
            return full.takeLast(6).toIntOrNull(16) ?: fallback
        }

        fun modePriority(mode: Mode, category: String, extra: Boolean): Float {
            val base =
                when (mode) {
                    Mode.MODE_RAIL -> if (category.trim().uppercase(Locale.ROOT) in expressCategories) 96f else 82f
                    Mode.MODE_RACK,
                    Mode.MODE_METRO -> 82f
                    Mode.MODE_TRAM,
                    Mode.MODE_BOAT,
                    Mode.MODE_CABLEWAY,
                    Mode.MODE_LIFT,
                    Mode.MODE_FUNICULAR -> 68f
                    else -> 56f
                }
            return if (extra) base + 14f else base
        }
    }
}

/** A vehicle in one picture of the shared fleet. */
internal class FleetBody(
    val entry: FleetEntry,
    /** Latitude and longitude of each car's front and then of its rear, front car first. */
    val ends: DoubleArray,
    /** Which of them are under the ground. */
    val tunnel: BooleanArray,
    /** Those that have come out where a way begins or ends. */
    val seen: IntRange,
    val moving: Boolean,
    /** Nothing has been heard of it for a while, or nothing is said of where it is. */
    val stale: Boolean,
    /** Less than one while it goes over to another track. */
    val strength: Float,
) {
    val cars = ends.size / 4

    companion object {
        /** [row]: of [Fleet.rows]. Null: without a direction it has no body. */
        fun of(row: JSONObject, entry: FleetEntry): FleetBody? {
            val cars = row.optJSONArray("cars")?.takeIf { it.length() > 0 } ?: return null
            val n = cars.length()
            val under = row.optJSONArray("tunnel")
            val (from, to) = row.getJSONArray("seen").let { it.getInt(0) to it.getInt(1) }
            return FleetBody(
                entry,
                // (Rust begins with the rear one, and each with its rear)
                DoubleArray(n * 4) { i ->
                    cars.getJSONArray(n - 1 - i / 4).getJSONArray(1 - i / 2 % 2).getDouble(i % 2)
                },
                BooleanArray(n) { under?.optBoolean(n - 1 - it) == true },
                n - to until n - from,
                row.getBoolean("moving"),
                row.getBoolean("stale") || !entry.motion.live,
                row.getDouble("strength").toFloat(),
            )
        }
    }
}

private const val MAX_RINGS = 4
private const val MAX_SECTION = 13
private const val MAX_CAR_VERTICES = MAX_RINGS * MAX_SECTION
private const val FLEET_BELLOWS_TRIANGLE_VERTICES = 18
/** Fine hull with two cab rings (36 quads + two 13-gon caps) plus an articulated bellows connector. */
internal const val FLEET_CAR_TRIANGLE_VERTICES =
    3 * (2 * 3 * (MAX_SECTION - 1) + 2 * (MAX_SECTION - 2)) + FLEET_BELLOWS_TRIANGLE_VERTICES
/** Both end loops, window band lines, and longitudinal sill/roof-shoulder edges. */
internal const val FLEET_CAR_LINE_VERTICES = 2 * (2 * MAX_SECTION + 8 * (MAX_RINGS - 1))

/**
 * Builds the frame's vehicle triangles and outlines in world units (WorldFrame x, y, z), into buffers bounded by
 * [maxCars], while recording each drawn vehicle's 3D roof anchor for the badge pass without allocating. Floats per
 * vertex: x, y, z, r, g, b, a.
 */
internal class TerrainFleetGeometry(val maxCars: Int = TerrainFleetRules.MAX_FLEET_CARS) {
    val triangles = FloatArray(maxCars * FLEET_CAR_TRIANGLE_VERTICES * STRIDE)
    val lines = FloatArray(maxCars * FLEET_CAR_LINE_VERTICES * STRIDE)
    var triangleVertices = 0
        private set

    var lineVertices = 0
        private set

    var cars = 0
        private set

    var vehicles = 0
        private set

    private val wx = DoubleArray(128)
    private val wy = DoubleArray(128)
    private val wz = DoubleArray(128)
    private val local = DoubleArray(MAX_CAR_VERTICES * 3)
    private val coupler = DoubleArray(8 * 3)

    private val drawnEntries = arrayOfNulls<FleetEntry>(maxCars)
    private val anchorX = DoubleArray(maxCars)
    private val anchorY = DoubleArray(maxCars)
    private val anchorZ = DoubleArray(maxCars)
    private val drawnWidthsM = DoubleArray(maxCars)
    private val drawnStretches = DoubleArray(maxCars)
    private val drawnSpansDp = FloatArray(maxCars)
    private val drawnUnder = BooleanArray(maxCars)
    private val drawnStale = BooleanArray(maxCars)
    private val drawnStrengths = FloatArray(maxCars)
    private val drawnMoving = BooleanArray(maxCars)

    fun drawnEntry(index: Int): FleetEntry? = drawnEntries[index]

    fun drawnAnchorX(index: Int): Double = anchorX[index]

    fun drawnAnchorY(index: Int): Double = anchorY[index]

    fun drawnAnchorZ(index: Int): Double = anchorZ[index]

    fun drawnWidthMetres(index: Int): Double = drawnWidthsM[index]

    fun drawnStretch(index: Int): Double = drawnStretches[index]

    fun drawnSpanDp(index: Int): Float = drawnSpansDp[index]

    fun drawnUnderground(index: Int): Boolean = drawnUnder[index]

    fun drawnStale(index: Int): Boolean = drawnStale[index]

    fun drawnStrength(index: Int): Float = drawnStrengths[index]

    fun drawnMoving(index: Int): Boolean = drawnMoving[index]

    /**
     * Meshes [bodies] for one frame. [height] gives physical metres at a point (bridge decks included) or null where
     * the land is not loaded.
     */
    fun build(
        bodies: List<FleetBody>,
        frame: WorldFrame,
        cam: TerrainCamera,
        matrix: FloatArray,
        height: (lon: Double, lat: Double, rail: Boolean) -> Double?,
        carLimit: Int = maxCars,
        decks: DeckIndex? = null,
    ) {
        for (k in 0 until vehicles) drawnEntries[k] = null
        triangleVertices = 0
        lineVertices = 0
        cars = 0
        vehicles = 0
        val limit = min(carLimit, maxCars)
        val targetW = clipW(matrix, cam.targetX, cam.targetY, cam.targetZ).takeIf { it > 1e-6 } ?: return
        for (index in bodies.indices) {
            val drawn = bodies[index]
            val entry = drawn.entry
            val body = entry.motion.body
            if (cars + drawn.seen.count() > limit) continue
            val alpha = (if (drawn.stale) 135f / 255f else 1f) * drawn.strength
            if (!stand(drawn, frame, height, decks)) continue
            val midCar = (drawn.seen.first + drawn.seen.last + 1) / 2
            val stretch = Mercator.stretch(drawn.ends[4 * midCar])
            val centerW = clipW(matrix, wx[2 * midCar], wy[2 * midCar], wz[2 * midCar])
            val persp = if (centerW > 1e-6) (centerW / targetW).coerceIn(1.0, 1.75) else 1.0
            val width = run {
                val minimum = 4.2 * cam.unitsPerDp / stretch * persp
                max(body.width, minimum)
            }
            val profile = entry.profile
            val tall = profile.height * min(2.0, width / body.width)
            val worldWidth = width * stretch
            val worldTall = tall * stretch

            var drew = false
            var bestCarDist = Int.MAX_VALUE
            var bestHidden = true
            var bestAx = 0.0
            var bestAy = 0.0
            var bestAz = 0.0
            var midPrevDrawn = false
            var midPrevHidden = false
            var midDrawn = false
            var midHidden = false
            var maxSpanDp = 0f

            var prevCar = -2
            var prevRearX = 0.0
            var prevRearY = 0.0
            var prevRearZ = 0.0
            var prevUx = 0.0
            var prevUy = 0.0
            var prevHidden = false

            for (i in drawn.seen) {
                val fx = wx[2 * i]
                val fy = wy[2 * i]
                val fz = wz[2 * i]
                val rx = wx[2 * i + 1]
                val ry = wy[2 * i + 1]
                val rz = wz[2 * i + 1]
                val mx = (fx + rx) / 2
                val my = (fy + ry) / 2
                val mz = (fz + rz) / 2
                val half = hypot(fx - rx, fy - ry) / 2 + worldWidth
                if (!inView(matrix, mx, my, mz, half)) continue
                val w = clipW(matrix, mx, my, mz)
                val lengthDp = 2 * half / cam.unitsPerDp * targetW / max(w, 1e-6)
                // As the main map: a rail car in a tunnel is drawn at half opacity, its glass dark.
                val hidden = drawn.tunnel[i]
                if (
                    car(
                        profile,
                        i == 0,
                        i == drawn.cars - 1 && body.twoCabs,
                        lengthDp,
                        worldWidth,
                        worldTall,
                        entry.rgb,
                        if (hidden) alpha / 2 else alpha,
                        hidden,
                        rx,
                        ry,
                        rz,
                        fx,
                        fy,
                        fz,
                        stretch,
                    )
                ) {
                    val dx = fx - rx
                    val dy = fy - ry
                    val segLen = hypot(dx, dy)
                    val ux = dx / segLen
                    val uy = dy / segLen
                    if (prevCar == i - 1 && body.gap > 0.04) {
                        val jointAlpha = if (hidden || prevHidden) alpha / 2 else alpha
                        bellows(
                            fx,
                            fy,
                            fz,
                            ux,
                            uy,
                            prevRearX,
                            prevRearY,
                            prevRearZ,
                            prevUx,
                            prevUy,
                            worldWidth * 0.36,
                            worldTall * 0.08,
                            worldTall * 0.84,
                            jointAlpha,
                        )
                    }
                    prevCar = i
                    prevRearX = rx
                    prevRearY = ry
                    prevRearZ = rz
                    prevUx = ux
                    prevUy = uy
                    prevHidden = hidden

                    cars++
                    drew = true
                    if (lengthDp.toFloat() > maxSpanDp) maxSpanDp = lengthDp.toFloat()
                    if (i == midCar - 1) {
                        midPrevDrawn = true
                        midPrevHidden = hidden
                    }
                    if (i == midCar) {
                        midDrawn = true
                        midHidden = hidden
                    }

                    val distToMid = abs(i - midCar)
                    val prefer = (!hidden && bestHidden) || (hidden == bestHidden && distToMid < bestCarDist)
                    if (prefer) {
                        bestCarDist = distToMid
                        bestHidden = hidden
                        bestAx = mx
                        bestAy = my
                        bestAz = mz + worldTall
                    }
                }
            }
            if (drew) {
                // Even carriage count with both middle halves in the same surface state: anchor at the shared joint, as
                // 2D map.
                if (
                    drawn.seen.count() % 2 == 0 &&
                        midPrevDrawn &&
                        midDrawn &&
                        midPrevHidden == midHidden &&
                        midHidden == bestHidden
                ) {
                    bestAx = (wx[2 * midCar] + wx[2 * midCar - 1]) / 2
                    bestAy = (wy[2 * midCar] + wy[2 * midCar - 1]) / 2
                    bestAz = (wz[2 * midCar] + wz[2 * midCar - 1]) / 2 + worldTall
                }
                if (vehicles < maxCars) {
                    val slot = vehicles
                    drawnEntries[slot] = entry
                    anchorX[slot] = bestAx
                    anchorY[slot] = bestAy
                    anchorZ[slot] = bestAz
                    drawnWidthsM[slot] = width
                    drawnStretches[slot] = stretch
                    drawnSpansDp[slot] = maxSpanDp
                    drawnUnder[slot] = bestHidden
                    drawnStale[slot] = drawn.stale
                    drawnStrengths[slot] = drawn.strength
                    drawnMoving[slot] = drawn.moving
                }
                vehicles++
            }
        }
    }

    /** World positions of the ends of its cars; one over unloaded land borrows its neighbours' height. */
    private fun stand(
        drawn: FleetBody,
        frame: WorldFrame,
        height: (Double, Double, Boolean) -> Double?,
        decks: DeckIndex?,
    ): Boolean {
        val n = drawn.cars * 2
        if (n > wx.size) return false
        val at = drawn.ends
        val rail = drawn.entry.rail
        val mode = drawn.entry.motion.vehicle.line.mode
        // A boat passing under a road bridge must never climb onto its deck.
        val onDeck = decks != null && (rail || mode == Mode.MODE_BUS || mode == Mode.MODE_ON_DEMAND)
        var known = 0
        var sum = 0.0
        for (i in 0 until n) {
            val lat = at[2 * i]
            val lon = at[2 * i + 1]
            wx[i] = frame.x(lon)
            wy[i] = frame.y(lat)
            val deck =
                if (onDeck) {
                    val a = 4 * (i / 2)
                    val dx = (at[a + 1] - at[a + 3]) * cos(Math.toRadians(lat))
                    val dy = at[a] - at[a + 2]
                    if (dx == 0.0 && dy == 0.0) null else decks.metres(lon, lat, rail, Math.toDegrees(atan2(dx, dy)))
                } else null
            val h = deck ?: height(lon, lat, rail)?.takeIf { it.isFinite() }
            if (h != null) {
                wz[i] = frame.z(h, wy[i])
                sum += wz[i]
                known++
            } else wz[i] = Double.NaN
        }
        if (known == 0) return false
        val mean = sum / known
        for (i in 0 until n) if (wz[i].isNaN()) wz[i] = nearestKnown(i, n) ?: mean
        return true
    }

    private fun nearestKnown(i: Int, n: Int): Double? {
        for (d in 1 until n) {
            if (i - d >= 0 && !wz[i - d].isNaN()) return wz[i - d]
            if (i + d < n && !wz[i + d].isNaN()) return wz[i + d]
        }
        return null
    }

    /** One carriage from its rear (r) to its front (f), as ProjectedCar.project but standing in the world. */
    private fun car(
        p: FleetProfile,
        cabFront: Boolean,
        cabRear: Boolean,
        lengthDp: Double,
        width: Double,
        tall: Double,
        rgb: Int,
        alpha: Float,
        hidden: Boolean,
        rx: Double,
        ry: Double,
        rz: Double,
        fx: Double,
        fy: Double,
        fz: Double,
        stretch: Double,
    ): Boolean {
        val dx = fx - rx
        val dy = fy - ry
        val length = hypot(dx, dy)
        if (!length.isFinite() || length <= 0.01 * stretch) return false
        val ux = dx / length
        val uy = dy / length
        val shape = VehicleHull.at(lengthDp, cabRear, cabFront)
        val nose = min(p.nose * stretch, length / 3)
        val stride = shape.stride
        var v = 0
        var sx = 0.0
        var sy = 0.0
        var sz = 0.0
        for (ring in 0 until shape.rings) {
            val tip = (shape.rear && ring == 0) || (shape.front && ring == shape.rings - 1)
            val distance =
                when {
                    ring == 0 -> 0.0
                    ring == shape.rings - 1 -> length
                    shape.rear && ring == 1 -> nose
                    else -> length - nose
                }
            val cx = rx + distance * ux
            val cy = ry + distance * uy
            val base = rz + (fz - rz) * (distance / length)
            val breadth = if (tip) p.tipWidth * width else width
            for (i in 0 until stride) {
                val across = shape.section[2 * i] * breadth
                val h = shape.section[2 * i + 1]
                val up = (if (tip && h > 0.45) 0.45 + (h - 0.45) * p.tipTop else h) * tall
                val o = v * 3
                local[o] = cx - uy * across
                local[o + 1] = cy + ux * across
                local[o + 2] = base + up
                sx += local[o]
                sy += local[o + 1]
                sz += local[o + 2]
                v++
            }
        }
        val mx = sx / v
        val my = sy / v
        val mz = sz / v
        val r = ((rgb shr 16) and 255) / 255f
        val g = ((rgb shr 8) and 255) / 255f
        val b = (rgb and 255) / 255f
        val quadsPerRing = stride - 1
        val sideFaceLimit = (shape.rings - 1) * quadsPerRing
        for (faceIdx in shape.faces.indices) {
            val face = shape.faces[faceIdx]
            val idx = face.indices
            // Newell normal, turned outward from the carriage's middle; light as VehicleMesh (north-west sun).
            var nx = 0.0
            var ny = 0.0
            var nz = 0.0
            var fx0 = 0.0
            var fy0 = 0.0
            var fz0 = 0.0
            for (k in idx.indices) {
                val a = idx[k] * 3
                val c = idx[(k + 1) % idx.size] * 3
                nx += (local[a + 1] - local[c + 1]) * (local[a + 2] + local[c + 2])
                ny += (local[a + 2] - local[c + 2]) * (local[a] + local[c])
                nz += (local[a] - local[c]) * (local[a + 1] + local[c + 1])
                fx0 += local[a]
                fy0 += local[a + 1]
                fz0 += local[a + 2]
            }
            val len = sqrt(nx * nx + ny * ny + nz * nz)
            if (len < 1e-12) continue
            if (nx * (fx0 / idx.size - mx) + ny * (fy0 / idx.size - my) + nz * (fz0 / idx.size - mz) < 0) {
                nx = -nx
                ny = -ny
                nz = -nz
            }
            val sun = max(0.0, (-0.42 * nx + 0.5 * ny + 0.76 * nz) / (len * 0.9998))
            val sideLight = (0.50 + 0.54 * sun).toFloat()

            var isNoseRing = false
            var isCabWindscreen = false
            var isChassisSkirt = false
            if (faceIdx < sideFaceLimit && quadsPerRing > 0) {
                val ring = faceIdx / quadsPerRing
                val quad = faceIdx % quadsPerRing
                isNoseRing = (shape.rear && ring == 0) || (shape.front && ring == shape.rings - 2)
                isCabWindscreen =
                    isNoseRing &&
                        p.glass &&
                        when (shape.detail) {
                            2 -> quad in 4..7
                            1 -> quad == 3
                            else -> false
                        }
                isChassisSkirt = !isNoseRing && shape.detail == 2 && (quad == 0 || quad == 11)
            }

            val glass = (face.glass || isCabWindscreen) && p.glass && !hidden
            val cr: Float
            val cg: Float
            val cb: Float
            if (glass) {
                val k = 0.78f + 0.30f * min(1f, sideLight)
                cr = (GLASS_R * k).coerceAtMost(1f)
                cg = (GLASS_G * k).coerceAtMost(1f)
                cb = (GLASS_B * k).coerceAtMost(1f)
            } else if (isChassisSkirt && !hidden) {
                val k = 0.42f + 0.20f * sun.toFloat()
                cr = (0.14f + r * 0.28f) * k
                cg = (0.16f + g * 0.28f) * k
                cb = (0.19f + b * 0.28f) * k
            } else if (!hidden && !isNoseRing && nz > 0.82 * len) {
                // Lighter inset roof crown matching 2D/web shade(fill, 1.22) so roofs stand clear of map roads &
                // shadows.
                val lift = 0.15f + 0.08f * sun.toFloat()
                cr = (r + (1f - r) * lift).coerceIn(0f, 0.98f)
                cg = (g + (1f - g) * lift).coerceIn(0f, 0.98f)
                cb = (b + (1f - b) * lift).coerceIn(0f, 0.98f)
            } else {
                cr = shadeChannel(r, sideLight)
                cg = shadeChannel(g, sideLight)
                cb = shadeChannel(b, sideLight)
            }
            for (t in 1 until idx.lastIndex) {
                put(local, idx[0], cr, cg, cb, alpha)
                put(local, idx[t], cr, cg, cb, alpha)
                put(local, idx[t + 1], cr, cg, cb, alpha)
            }
        }
        // Outlines: end loops, window bands, and longitudinal sill/roof-shoulder creases in a dark contrasting tint.
        val er = r * 0.38f + 0.04f
        val eg = g * 0.38f + 0.05f
        val eb = b * 0.38f + 0.06f
        val lastRing = (shape.rings - 1) * stride
        for (i in 0 until stride) {
            val n = (i + 1) % stride
            edge(i, n, er, eg, eb, alpha)
            edge(lastRing + i, lastRing + n, er, eg, eb, alpha)
        }
        if (p.glass)
            for (faceIdx in 0 until shape.faces.size) {
                val face = shape.faces[faceIdx]
                if (!face.glass || face.indices.size != 4) continue
                val a = face.indices
                edge(a[0], a[1], er, eg, eb, alpha)
                edge(a[3], a[2], er, eg, eb, alpha)
            }
        val shoulderL =
            when (shape.detail) {
                2 -> 4
                1 -> 3
                else -> 1
            }
        val shoulderR =
            when (shape.detail) {
                2 -> 8
                1 -> 4
                else -> 3
            }
        for (ring in 0 until shape.rings - 1) {
            val a = ring * stride
            val b2 = (ring + 1) * stride
            edge(a, b2, er, eg, eb, alpha)
            edge(a + stride - 1, b2 + stride - 1, er, eg, eb, alpha)
            edge(a + shoulderL, b2 + shoulderL, er, eg, eb, alpha)
            edge(a + shoulderR, b2 + shoulderR, er, eg, eb, alpha)
        }
        return true
    }

    /** Dark-grey articulated accordion bellows joining two consecutive carriages across their coupling gap. */
    private fun bellows(
        bx: Double,
        by: Double,
        bz: Double,
        bux: Double,
        buy: Double,
        fx: Double,
        fy: Double,
        fz: Double,
        fux: Double,
        fuy: Double,
        halfW: Double,
        zLow: Double,
        zHigh: Double,
        alpha: Float,
    ) {
        if (triangleVertices + FLEET_BELLOWS_TRIANGLE_VERTICES > triangles.size / STRIDE) return
        fun setCorner(slot: Int, x: Double, y: Double, z: Double) {
            val o = slot * 3
            coupler[o] = x
            coupler[o + 1] = y
            coupler[o + 2] = z
        }
        // 0..3 rear ring (right-low, right-high, left-high, left-low), 4..7 front ring.
        val bLx = -buy * halfW
        val bLy = bux * halfW
        val fLx = -fuy * halfW
        val fLy = fux * halfW
        setCorner(0, bx - bLx, by - bLy, bz + zLow)
        setCorner(1, bx - bLx, by - bLy, bz + zHigh)
        setCorner(2, bx + bLx, by + bLy, bz + zHigh)
        setCorner(3, bx + bLx, by + bLy, bz + zLow)
        setCorner(4, fx - fLx, fy - fLy, fz + zLow)
        setCorner(5, fx - fLx, fy - fLy, fz + zHigh)
        setCorner(6, fx + fLx, fy + fLy, fz + zHigh)
        setCorner(7, fx + fLx, fy + fLy, fz + zLow)

        // Right wall, top roof, left wall (matching #59606B articulated bellows on 2D/web map).
        quad(coupler, 0, 4, 5, 1, BELLOWS_R * 0.80f, BELLOWS_G * 0.80f, BELLOWS_B * 0.80f, alpha)
        quad(coupler, 1, 5, 6, 2, BELLOWS_R, BELLOWS_G, BELLOWS_B, alpha)
        quad(coupler, 2, 6, 7, 3, BELLOWS_R * 0.90f, BELLOWS_G * 0.90f, BELLOWS_B * 0.90f, alpha)
    }

    private fun quad(src: DoubleArray, a: Int, b: Int, c: Int, d: Int, r: Float, g: Float, bl: Float, alpha: Float) {
        put(src, a, r, g, bl, alpha)
        put(src, b, r, g, bl, alpha)
        put(src, c, r, g, bl, alpha)
        put(src, a, r, g, bl, alpha)
        put(src, c, r, g, bl, alpha)
        put(src, d, r, g, bl, alpha)
    }

    private fun shadeChannel(c: Float, factor: Float): Float =
        (if (factor <= 1f) c * factor else c + (1f - c) * (factor - 1f)).coerceIn(0f, 1f)

    private fun put(src: DoubleArray, i: Int, r: Float, g: Float, b: Float, a: Float) {
        if (triangleVertices >= triangles.size / STRIDE) return
        val o = triangleVertices * STRIDE
        val s = i * 3
        triangles[o] = src[s].toFloat()
        triangles[o + 1] = src[s + 1].toFloat()
        triangles[o + 2] = src[s + 2].toFloat()
        triangles[o + 3] = r
        triangles[o + 4] = g
        triangles[o + 5] = b
        triangles[o + 6] = a
        triangleVertices++
    }

    private fun edge(i: Int, k: Int, r: Float, g: Float, b: Float, a: Float) {
        if (lineVertices + 2 > lines.size / STRIDE) return
        lineVertex(i, r, g, b, a)
        lineVertex(k, r, g, b, a)
    }

    private fun lineVertex(n: Int, r: Float, g: Float, b: Float, a: Float) {
        val o = lineVertices * STRIDE
        val s = n * 3
        lines[o] = local[s].toFloat()
        lines[o + 1] = local[s + 1].toFloat()
        lines[o + 2] = local[s + 2].toFloat()
        lines[o + 3] = r
        lines[o + 4] = g
        lines[o + 5] = b
        lines[o + 6] = a
        lineVertices++
    }

    companion object {
        const val STRIDE = 7
        private const val GLASS_R = 0x1c / 255f
        private const val GLASS_G = 0x2a / 255f
        private const val GLASS_B = 0x3d / 255f
        private const val BELLOWS_R = 0x59 / 255f
        private const val BELLOWS_G = 0x60 / 255f
        private const val BELLOWS_B = 0x6b / 255f

        fun clipW(m: FloatArray, x: Double, y: Double, z: Double) = m[3] * x + m[7] * y + m[11] * z + m[15]

        /** Whether a sphere of [radius] world units round a point can touch the view, with a 10 % margin. */
        fun inView(m: FloatArray, x: Double, y: Double, z: Double, radius: Double): Boolean {
            val w = clipW(m, x, y, z)
            val sw = norm(m[3], m[7], m[11])
            if (w + radius * sw <= 0) return false
            val cx = m[0] * x + m[4] * y + m[8] * z + m[12]
            val cy = m[1] * x + m[5] * y + m[9] * z + m[13]
            val reach = 1.1 * w
            return abs(cx) - reach <= radius * (norm(m[0], m[4], m[8]) + 1.1 * sw) &&
                abs(cy) - reach <= radius * (norm(m[1], m[5], m[9]) + 1.1 * sw)
        }

        private fun norm(a: Float, b: Float, c: Float) = sqrt((a * a + b * b + c * c).toDouble())
    }
}
