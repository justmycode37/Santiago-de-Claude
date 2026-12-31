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
import kante.v1.Coord
import kante.v1.Mode
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sqrt
import org.json.JSONArray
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
    val nose: Double,
    val tipWidth: Double,
    val tipTop: Double,
    val glass: Boolean,
) {
    companion object {
        private val train = from(VehicleDesign.TRAIN)
        private val tram = from(VehicleDesign.TRAM)
        private val bus = from(VehicleDesign.BUS)
        private val boat = FleetProfile(9.0, 0.25, 1.0, false)
        private val cabin = FleetProfile(0.3, 0.9, 0.9, true)
        private val other = FleetProfile(0.4, 0.9, 0.9, true)

        private fun from(d: VehicleDesign) = FleetProfile(d.nose, d.tipWidth, d.tipTop, true)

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

/**
 * What stays the same of a vehicle from picture to picture: its colours, badges and shape. [id]: its name in [fleet].
 */
internal class FleetEntry(val fleet: Fleet, val id: String, val motion: VehicleMotion) {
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

/** How the parts of one stand in the world, from its front to its rear, as the shared fleet has them. */
private class FleetCoach(data: JSONObject, frame: WorldFrame, zero: Coord) {
    private val stretch = Mercator.stretch(zero.lat)
    /** Its number from the rear. */
    val part = data.getInt("part")
    val rear = shift(data.getJSONArray("rear"))
    val front = shift(data.getJSONArray("front"))
    val width = data.getDouble("width") * stretch
    val tall = data.getDouble("height") * stretch
    private val flags = data.getInt("flags")
    val cabFront = flags and 1 != 0
    val cabRear = flags and 2 != 0
    /** What joins it to the one before it: from its front, and to the rear of that. */
    val joint = data.optJSONObject("joint")
    val jointRear = joint?.let { shift(it.getJSONArray("rear")) }
    val jointFront = joint?.let { shift(it.getJSONArray("front")) }
    val jointWidth = (joint?.getDouble("width") ?: 0.0) * stretch
    val jointTall = (joint?.getDouble("height") ?: 0.0) * stretch

    init {
        for (p in arrayOf(rear, front)) {
            p[0] += frame.x(zero.lon)
            p[1] += frame.y(zero.lat)
            p[2] = frame.z(p[2] / stretch, p[1])
        }
    }

    private fun shift(a: JSONArray) = DoubleArray(3) { a.getDouble(it) * stretch }
}

/** How one stood when it was last asked for, and by what. */
private class FleetStood(val body: FleetBody, val seas: DoubleArray, val scale: Double, val zoom: Double) {
    var coaches: List<FleetCoach> = emptyList()

    /** (as wide as before, give or take a hundredth) */
    fun holds(o: FleetStood) =
        body === o.body &&
            abs(scale - o.scale) < 0.01 * scale &&
            abs(zoom - o.zoom) < 0.01 &&
            seas.contentEquals(o.seas)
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

    /**
     * What the shared fleet measures from: somewhere near the camera's target, the same for as long as that is near it.
     */
    private var zero: Coord? = null
    private var world: WorldFrame? = null
    private var stood = emptyMap<FleetEntry, FleetStood>()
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
        stand(bodies, frame, cam, matrix, targetW, height, decks)
        for (index in bodies.indices) {
            val drawn = bodies[index]
            val entry = drawn.entry
            if (cars + drawn.seen.count() > limit) continue
            val coaches = stood[entry]?.coaches?.takeIf { it.isNotEmpty() } ?: continue
            val alpha = (if (drawn.stale) 135f / 255f else 1f) * drawn.strength
            val mid = coaches.size / 2
            val stretch = Mercator.stretch(drawn.ends[0])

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

            var ahead: FleetCoach? = null
            var aheadHidden = false

            for ((i, c) in coaches.withIndex()) {
                val (rx, ry, rz) = c.rear
                val (fx, fy, fz) = c.front
                val mx = (fx + rx) / 2
                val my = (fy + ry) / 2
                val mz = (fz + rz) / 2
                val half = hypot(fx - rx, fy - ry) / 2 + c.width
                if (!inView(matrix, mx, my, mz, half)) {
                    ahead = null
                    continue
                }
                val w = clipW(matrix, mx, my, mz)
                val lengthDp = 2 * half / cam.unitsPerDp * targetW / max(w, 1e-6)
                // As the main map: a rail car in a tunnel is drawn at half opacity, its glass dark.
                val hidden = drawn.tunnel[drawn.cars - 1 - c.part]
                val drawnAhead = ahead
                ahead = null
                if (
                    car(
                        entry.profile,
                        c.cabFront,
                        c.cabRear,
                        lengthDp,
                        c.width,
                        c.tall,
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
                    if (drawnAhead != null && c.joint != null)
                        bellows(c, drawnAhead, if (hidden || aheadHidden) alpha / 2 else alpha)
                    ahead = c
                    aheadHidden = hidden

                    cars++
                    drew = true
                    if (lengthDp.toFloat() > maxSpanDp) maxSpanDp = lengthDp.toFloat()
                    if (i == mid - 1) {
                        midPrevDrawn = true
                        midPrevHidden = hidden
                    }
                    if (i == mid) {
                        midDrawn = true
                        midHidden = hidden
                    }

                    val distToMid = abs(i - mid)
                    val prefer = (!hidden && bestHidden) || (hidden == bestHidden && distToMid < bestCarDist)
                    if (prefer) {
                        bestCarDist = distToMid
                        bestHidden = hidden
                        bestAx = mx
                        bestAy = my
                        bestAz = mz + c.tall
                    }
                }
            }
            if (drew) {
                // Even carriage count with both middle halves in the same surface state: anchor at the shared joint, as
                // 2D map.
                val c = coaches[mid]
                if (
                    coaches.size % 2 == 0 &&
                        midPrevDrawn &&
                        midDrawn &&
                        midPrevHidden == midHidden &&
                        midHidden == bestHidden
                ) {
                    val before = coaches[mid - 1]
                    bestAx = (c.front[0] + before.rear[0]) / 2
                    bestAy = (c.front[1] + before.rear[1]) / 2
                    bestAz = (c.front[2] + before.rear[2]) / 2 + c.tall
                }
                if (vehicles < maxCars) {
                    val slot = vehicles
                    drawnEntries[slot] = entry
                    anchorX[slot] = bestAx
                    anchorY[slot] = bestAy
                    anchorZ[slot] = bestAz
                    drawnWidthsM[slot] = c.width / stretch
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

    /**
     * Has the shared fleet say how the parts of those in view stand (engine/rust/crates/coach), for which it is told
     * how high the land is under them: again only once one has moved, that is another height or it is drawn in another
     * size.
     */
    private fun stand(
        bodies: List<FleetBody>,
        frame: WorldFrame,
        cam: TerrainCamera,
        matrix: FloatArray,
        targetW: Double,
        height: (Double, Double, Boolean) -> Double?,
        decks: DeckIndex?,
    ) {
        val stretch = Mercator.stretch(frame.lat(cam.targetY))
        val at =
            zero?.takeIf {
                world === frame &&
                    hypot(frame.x(it.lon) - cam.targetX, frame.y(it.lat) - cam.targetY) < 2000.0 * stretch
            }
                ?: coord(frame.lat(cam.targetY), frame.lon(cam.targetX)).also {
                    zero = it
                    world = frame
                    stood = emptyMap()
                }
        val now = HashMap<FleetEntry, FleetStood>(bodies.size * 2)
        val asked = ArrayList<FleetStood>()
        for (drawn in bodies) {
            val seas = heights(drawn, height, decks)
            val known = seas.filter { !it.isNaN() }
            if (known.isEmpty()) continue
            val ends = drawn.ends
            val last = ends.size - 2
            val x = (frame.x(ends[1]) + frame.x(ends[last + 1])) / 2
            val y = (frame.y(ends[0]) + frame.y(ends[last])) / 2
            val z = frame.z(known.average(), y)
            if (!inView(matrix, x, y, z, (drawn.entry.motion.body.length / 2 + REACH_M) * stretch)) continue
            // (what is nearer to the eye than the camera's target is no wider than that)
            val centerW = clipW(matrix, x, y, z)
            val persp = if (centerW > 1e-6) (centerW / targetW).coerceIn(1.0, 1.75) else 1.0
            val new = FleetStood(drawn, seas, stretch / (cam.unitsPerDp * persp), cam.zoom)
            val had = stood[drawn.entry]?.takeIf { it.holds(new) }
            if (had == null) asked.add(new)
            now[drawn.entry] = had ?: new
        }
        stood = now
        for ((fleet, some) in asked.groupBy { it.body.entry.fleet }) {
            val got = fleet.coaches(at, cam.zoom, 1.0, JSONArray(some.map(::question))) ?: continue
            for ((i, one) in some.withIndex()) {
                val coaches = got.optJSONObject(i)?.getJSONArray("coaches") ?: continue
                one.coaches = List(coaches.length()) { FleetCoach(coaches.getJSONObject(it), frame, at) }.reversed()
            }
        }
    }

    /** (the shared fleet begins with the rear one, and each with its rear) */
    private fun question(s: FleetStood): JSONObject {
        val (body, seas) = s.body to s.seas
        val cars = JSONArray()
        val high = JSONArray()
        for (i in body.cars - 1 downTo 0) {
            val (rear, front) = 4 * i + 2 to 4 * i
            fun place(k: Int) = JSONArray().put(body.ends[k]).put(body.ends[k + 1])
            fun sea(k: Int) = seas[k / 2].takeUnless { it.isNaN() } ?: JSONObject.NULL
            cars.put(JSONArray().put(place(rear)).put(place(front)))
            high.put(JSONArray().put(sea(rear)).put(sea(front)))
        }
        return JSONObject()
            .put("id", body.entry.id)
            .put("cars", cars)
            .put("seas", high)
            .put("seen", JSONArray().put(body.cars - 1 - body.seen.last).put(body.cars - body.seen.first))
            .put("scale", s.scale)
    }

    /** Metres above the sea of the ends of its cars, in their order; NaN over unloaded land. */
    private fun heights(
        drawn: FleetBody,
        height: (Double, Double, Boolean) -> Double?,
        decks: DeckIndex?,
    ): DoubleArray {
        val at = drawn.ends
        val rail = drawn.entry.rail
        val mode = drawn.entry.motion.vehicle.line.mode
        // A boat passing under a road bridge must never climb onto its deck.
        val onDeck = decks != null && (rail || mode == Mode.MODE_BUS || mode == Mode.MODE_ON_DEMAND)
        return DoubleArray(drawn.cars * 2) { i ->
            val lat = at[2 * i]
            val lon = at[2 * i + 1]
            val deck =
                if (onDeck) {
                    val a = 4 * (i / 2)
                    val dx = (at[a + 1] - at[a + 3]) * cos(Math.toRadians(lat))
                    val dy = at[a] - at[a + 2]
                    if (dx == 0.0 && dy == 0.0) null else decks.metres(lon, lat, rail, Math.toDegrees(atan2(dx, dy)))
                } else null
            deck ?: height(lon, lat, rail)?.takeIf { it.isFinite() } ?: Double.NaN
        }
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

    /** Dark-grey articulated accordion bellows from the front of [c] to the rear of the one [ahead]. */
    private fun bellows(c: FleetCoach, ahead: FleetCoach, alpha: Float) {
        if (triangleVertices + FLEET_BELLOWS_TRIANGLE_VERTICES > triangles.size / STRIDE) return
        /** Across [along], as wide and as high as the joint of [c]. */
        fun ring(slot: Int, at: DoubleArray, shift: DoubleArray, along: FleetCoach) {
            val dx = along.front[0] - along.rear[0]
            val dy = along.front[1] - along.rear[1]
            val half = c.jointWidth / 2 / hypot(dx, dy)
            for (k in 0 until 4) {
                val side = if (k < 2) -half else half
                val o = (slot + k) * 3
                coupler[o] = at[0] + shift[0] - dy * side
                coupler[o + 1] = at[1] + shift[1] + dx * side
                coupler[o + 2] = at[2] + shift[2] + if (k == 1 || k == 2) c.jointTall else 0.0
            }
        }
        // 0..3 rear ring (right-low, right-high, left-high, left-low), 4..7 front ring.
        ring(0, c.front, c.jointRear!!, c)
        ring(4, ahead.rear, c.jointFront!!, ahead)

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
        /** Metres beyond half its length to which one may be seen: its width, its height and a bend of its way. */
        private const val REACH_M = 20.0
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
