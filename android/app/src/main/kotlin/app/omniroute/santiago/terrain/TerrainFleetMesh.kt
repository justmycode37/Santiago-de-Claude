package app.omniroute.santiago.terrain

import app.omniroute.santiago.bridges.DeckIndex
import app.omniroute.santiago.bridges.metres
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.vehicleWindow
import app.omniroute.santiago.map.Body
import app.omniroute.santiago.map.VEHICLE_DIM_MS
import app.omniroute.santiago.map.VEHICLE_EXPIRE_MS
import app.omniroute.santiago.map.VehicleDesign
import app.omniroute.santiago.map.VehicleHull
import app.omniroute.santiago.map.VehicleMotion
import app.omniroute.santiago.map.onRails
import app.omniroute.santiago.map.usable
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Mode
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.round
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt
import java.util.IdentityHashMap

/** When and how many live bodies the tilted terrain view stands up. Pure, so the limits are tested. */
internal object TerrainFleetRules {
    /** As the main map: bodies from zoom 15, and only in a tilted view (vehicle-3d.ts TILTED). */
    fun visible(cam: TerrainCamera) = cam.pitchDeg > 3.0 && cam.zoom >= 15.0

    /** Real metres round the camera target in which vehicles are kept. */
    fun radius(zoom: Double) = when {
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

    fun maxVehicles(lowMemory: Boolean) = if (lowMemory) 40 else 120
    fun maxCars(lowMemory: Boolean) = if (lowMemory) 48 else MAX_FLEET_CARS

    const val MAX_FLEET_CARS = 144
}

/** Cab profile of a body. Symbolic designs from VehicleBodies; boats, cabins and others get a plain box. */
internal class FleetProfile(val height: Double, val nose: Double, val tipWidth: Double, val tipTop: Double, val glass: Boolean) {
    companion object {
        private val train = from(VehicleDesign.TRAIN)
        private val tram = from(VehicleDesign.TRAM)
        private val bus = from(VehicleDesign.BUS)
        private val boat = FleetProfile(3.2, 9.0, 0.25, 1.0, false)
        private val cabin = FleetProfile(2.6, 0.3, 0.9, 0.9, true)
        private val other = FleetProfile(3.0, 0.4, 0.9, 0.9, true)
        private fun from(d: VehicleDesign) = FleetProfile(d.height, d.nose, d.tipWidth, d.tipTop, true)

        fun of(body: Body, mode: Mode): FleetProfile = when (body.design) {
            VehicleDesign.TRAIN -> train
            VehicleDesign.TRAM -> tram
            VehicleDesign.BUS -> bus
            null -> when (mode) {
                Mode.MODE_BOAT -> boat
                Mode.MODE_CABLEWAY, Mode.MODE_LIFT -> cabin
                else -> other
            }
        }
    }
}

/** One kept vehicle: its motion, sampled joints and day colour (0xRRGGBB). */
internal class FleetEntry(val motion: VehicleMotion, val receivedAt: Long) {
    val joints = DoubleArray(motion.len)
    val rgb: Int = parseRgb(motion.colors.bg)
    val profile = FleetProfile.of(motion.body, motion.vehicle.line.mode)
    val rail = motion.vehicle.line.mode.onRails()

    companion object {
        /** #rgb, #rrggbb or #aarrggbb as 0xRRGGBB; a neutral grey for anything else. No android.graphics, so tests run. */
        fun parseRgb(hex: String): Int {
            val s = hex.trim().removePrefix("#")
            val full = if (s.length == 3) s.map { "$it$it" }.joinToString("") else s
            return full.takeLast(6).toIntOrNull(16) ?: 0x5a6270
        }
    }
}

/**
 * The live list arrives as a whole every few seconds. Precompute motions once per list (and when
 * the camera moves far), nearest first and capped, so a frame only samples and meshes.
 */
internal class TerrainFleetMotions(private val build: (Vehicle, Int?) -> VehicleMotion = { v, t -> VehicleMotion(v, t) }) {
    private var list: List<Vehicle>? = null
    private var time: Int? = null
    private var listAt = 0L
    private var centreLat = Double.NaN
    private var centreLon = Double.NaN
    private var builtRadius = 0.0
    private var cap = 0
    var entries: List<FleetEntry> = emptyList()
        private set

    fun update(vehicles: List<Vehicle>, engineTime: Int?, lat: Double, lon: Double, radiusM: Double, maxVehicles: Int, nowMs: Long): List<FleetEntry> {
        val fresh = vehicles !== list || engineTime != time
        if (fresh) listAt = nowMs
        val moved = !centreLat.isFinite() || metresBetween(lat, lon, centreLat, centreLon) > builtRadius * 0.35 ||
            radiusM > builtRadius * 1.01 || radiusM < builtRadius * 0.5
        if (!fresh && !moved && maxVehicles == cap) return entries
        list = vehicles
        time = engineTime
        centreLat = lat
        centreLon = lon
        builtRadius = radiusM
        cap = maxVehicles
        // A little beyond the radius so a camera drift inside the bucket still finds them.
        val keep = radiusM * 1.4
        val near = ArrayList<Pair<Double, Vehicle>>()
        for (v in vehicles) {
            val p = when {
                v.hasPoint() && v.point.usable() -> v.point
                v.from.usable() -> v.from
                else -> continue
            }
            val d = metresBetween(lat, lon, p.lat, p.lon)
            if (d <= keep) near.add(d to v)
        }
        near.sortBy { it.first }
        // Motions are bound to their list's answer time: reuse them only when the camera alone moved.
        val old = IdentityHashMap<Vehicle, FleetEntry>()
        if (!fresh) for (e in entries) old[e.motion.vehicle] = e
        entries = near.asSequence().take(maxVehicles).mapNotNull { (_, v) ->
            old[v] ?: try {
                FleetEntry(build(v, engineTime), listAt)
            } catch (_: Exception) {
                null // One malformed vehicle must never take the scene with it.
            }
        }.toList()
        return entries
    }

    companion object {
        fun metresBetween(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
            val dx = (lon2 - lon1) * cos(Math.toRadians((lat1 + lat2) / 2))
            return 111_195.0 * hypot(dx, lat2 - lat1)
        }
    }
}

private const val MAX_RINGS = 4
private const val MAX_SECTION = 13
private const val MAX_CAR_VERTICES = MAX_RINGS * MAX_SECTION
/** Fine hull with two cab rings: 36 quads and two 13-gon caps, as triangles. */
internal const val FLEET_CAR_TRIANGLE_VERTICES = 3 * (2 * 3 * (MAX_SECTION - 1) + 2 * (MAX_SECTION - 2))
/** Both end loops and the window lines along each glass band. */
internal const val FLEET_CAR_LINE_VERTICES = 2 * (2 * MAX_SECTION + 4 * (MAX_RINGS - 1))

/**
 * Builds the frame's vehicle triangles and outlines in world units (WorldFrame x, y, z), into
 * buffers bounded by [maxCars]. Floats per vertex: x, y, z, r, g, b, a.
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

    private val wx = DoubleArray(64)
    private val wy = DoubleArray(64)
    private val wz = DoubleArray(64)
    private val local = DoubleArray(MAX_CAR_VERTICES * 3)

    /**
     * Samples and meshes [entries] for one frame. [height] gives physical metres at a point (bridge
     * decks included) or null where the land is not loaded. Returns true while a drawn body moves.
     */
    fun build(
        entries: List<FleetEntry>, frame: WorldFrame, cam: TerrainCamera, matrix: FloatArray,
        height: (lon: Double, lat: Double, rail: Boolean) -> Double?, engineNow: Double, nowMs: Long, carLimit: Int = maxCars,
        underground: ((lon: Double, lat: Double) -> Boolean)? = null,
        decks: DeckIndex? = null,
    ): Boolean {
        triangleVertices = 0
        lineVertices = 0
        cars = 0
        vehicles = 0
        var animating = false
        val limit = min(carLimit, maxCars)
        val targetW = clipW(matrix, cam.targetX, cam.targetY, cam.targetZ).takeIf { it > 1e-6 } ?: return false
        val radius = TerrainFleetRules.radius(cam.zoom)
        for (entry in entries) {
            val motion = entry.motion
            val body = motion.body
            if (cars + body.cars > limit) continue
            val age = nowMs - entry.receivedAt
            if (age >= VEHICLE_EXPIRE_MS || !motion.hasDirection) continue
            val alpha = when {
                age >= VEHICLE_DIM_MS -> 135f / 255f
                motion.estimate -> 178f / 255f
                else -> 1f
            }
            val seconds = motion.elapsedAt(engineNow, max(0L, age))
            val moving = try {
                motion.sample(seconds, entry.joints, 0)
            } catch (_: Exception) {
                continue
            }
            val j = entry.joints
            if (!j[0].isFinite() || !j[1].isFinite()) continue
            val cx = frame.x(j[1])
            val cy = frame.y(j[0])
            val stretch = Mercator.stretch(j[0])
            if (hypot(cx - cam.targetX, cy - cam.targetY) > radius * 1.25 * stretch) continue
            if (!joints(entry, frame, height, decks)) continue
            val width = run {
                val minimum = 3.0 * cam.unitsPerDp / stretch
                max(body.width, minimum)
            }
            val profile = entry.profile
            val tall = profile.height * min(2.0, width / body.width)
            var drew = false
            for (i in 0 until body.cars) {
                if (cars >= limit) break
                // Joint i is the car's front, joint i + 1 its rear (VehicleMotion samples front to back).
                val mx = (wx[i] + wx[i + 1]) / 2
                val my = (wy[i] + wy[i + 1]) / 2
                val mz = (wz[i] + wz[i + 1]) / 2
                val half = hypot(wx[i] - wx[i + 1], wy[i] - wy[i + 1]) / 2 + width * stretch
                if (!inView(matrix, mx, my, mz, half)) continue
                val w = clipW(matrix, mx, my, mz)
                val lengthDp = 2 * half / cam.unitsPerDp * targetW / max(w, 1e-6)
                // As the main map: a rail car in a tunnel is drawn at half opacity, its glass dark.
                val hidden = entry.rail && underground != null && underground(
                    (j[3 + 2 * i] + j[5 + 2 * i]) / 2, (j[2 + 2 * i] + j[4 + 2 * i]) / 2)
                if (car(body, profile, i, lengthDp, width * stretch, tall * stretch, entry.rgb,
                        if (hidden) alpha / 2 else alpha, hidden,
                        wx[i + 1], wy[i + 1], wz[i + 1], wx[i], wy[i], wz[i], stretch)) {
                    cars++
                    drew = true
                }
            }
            if (drew) {
                vehicles++
                if (moving) animating = true
            }
        }
        return animating
    }

    /** World positions of the joints; a joint over unloaded land borrows its neighbours' height. */
    private fun joints(entry: FleetEntry, frame: WorldFrame, height: (Double, Double, Boolean) -> Double?, decks: DeckIndex?): Boolean {
        val n = entry.motion.body.cars + 1
        if (n > wx.size) return false
        val j = entry.joints
        val mode = entry.motion.vehicle.line.mode
        val onDeck = decks != null && (entry.rail || mode == Mode.MODE_BUS || mode == Mode.MODE_ON_DEMAND)
        var known = 0
        var sum = 0.0
        for (i in 0 until n) {
            val lat = j[2 + 2 * i]
            val lon = j[3 + 2 * i]
            if (!lat.isFinite() || !lon.isFinite()) return false
            wx[i] = frame.x(lon)
            wy[i] = frame.y(lat)
            // Match the direction of this part of the train, including on curved approaches.
            // A boat passing under a road bridge must never climb onto its deck.
            val deck = if (onDeck && n > 1) {
                val a = 2 + 2 * max(i - 1, 0)
                val b = 2 + 2 * min(i + 1, n - 1)
                val dx = (j[a + 1] - j[b + 1]) * cos(Math.toRadians(lat))
                val dy = j[a] - j[b]
                if (dx == 0.0 && dy == 0.0) null else
                    decks.metres(lon, lat, entry.rail, Math.toDegrees(atan2(dx, dy)))
            } else null
            val h = deck ?: height(lon, lat, entry.rail)?.takeIf { it.isFinite() }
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

    /** One carriage from its rear (r) to its front (f) joint, as ProjectedCar.project but standing in the world. */
    private fun car(
        body: Body, p: FleetProfile, index: Int, lengthDp: Double, width: Double, tall: Double, rgb: Int, alpha: Float,
        hidden: Boolean,
        rx: Double, ry: Double, rz: Double, fx: Double, fy: Double, fz: Double, stretch: Double,
    ): Boolean {
        val dx = fx - rx
        val dy = fy - ry
        val length = hypot(dx, dy)
        val gap = body.gap * stretch
        if (!length.isFinite() || length <= gap + 0.01 * stretch) return false
        val ux = dx / length
        val uy = dy / length
        val first = index == 0
        val last = index == body.cars - 1
        val shape = VehicleHull.at(lengthDp, last && body.twoCabs, first)
        val back = if (last) 0.0 else gap / 2
        val front = if (first) length else length - gap / 2
        val nose = min(p.nose * stretch, (front - back) / 3)
        val stride = shape.stride
        var v = 0
        var sx = 0.0
        var sy = 0.0
        var sz = 0.0
        for (ring in 0 until shape.rings) {
            val tip = (shape.rear && ring == 0) || (shape.front && ring == shape.rings - 1)
            val distance = when {
                ring == 0 -> back
                ring == shape.rings - 1 -> front
                shape.rear && ring == 1 -> back + nose
                else -> front - nose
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
                sx += local[o]; sy += local[o + 1]; sz += local[o + 2]
                v++
            }
        }
        val mx = sx / v
        val my = sy / v
        val mz = sz / v
        val r = ((rgb shr 16) and 255) / 255f
        val g = ((rgb shr 8) and 255) / 255f
        val b = (rgb and 255) / 255f
        for (face in shape.faces) {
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
                fx0 += local[a]; fy0 += local[a + 1]; fz0 += local[a + 2]
            }
            val len = sqrt(nx * nx + ny * ny + nz * nz)
            if (len < 1e-12) continue
            if (nx * (fx0 / idx.size - mx) + ny * (fy0 / idx.size - my) + nz * (fz0 / idx.size - mz) < 0) {
                nx = -nx; ny = -ny; nz = -nz
            }
            val sun = max(0.0, (-0.42 * nx + 0.5 * ny + 0.76 * nz) / (len * 0.9998))
            val light = (0.42 + 0.62 * sun).toFloat().coerceAtMost(1f)
            val glass = face.glass && p.glass && !hidden
            val cr: Float
            val cg: Float
            val cb: Float
            if (glass) {
                val k = 0.75f + 0.25f * light
                cr = GLASS_R * k; cg = GLASS_G * k; cb = GLASS_B * k
            } else {
                cr = r * light; cg = g * light; cb = b * light
            }
            for (t in 1 until idx.lastIndex) {
                put(idx[0], cr, cg, cb, alpha)
                put(idx[t], cr, cg, cb, alpha)
                put(idx[t + 1], cr, cg, cb, alpha)
            }
        }
        // Outlines: both end loops and the long window lines, in the line's darker shade.
        val er = r * 0.55f
        val eg = g * 0.55f
        val eb = b * 0.55f
        val lastRing = (shape.rings - 1) * stride
        for (i in 0 until stride) {
            val n = (i + 1) % stride
            edge(i, n, er, eg, eb, alpha)
            edge(lastRing + i, lastRing + n, er, eg, eb, alpha)
        }
        if (p.glass) for (face in shape.faces) {
            if (!face.glass || face.indices.size != 4) continue
            val a = face.indices
            edge(a[0], a[1], er, eg, eb, alpha)
            edge(a[3], a[2], er, eg, eb, alpha)
        }
        return true
    }

    private fun put(i: Int, r: Float, g: Float, b: Float, a: Float) {
        if (triangleVertices >= triangles.size / STRIDE) return
        val o = triangleVertices * STRIDE
        val s = i * 3
        triangles[o] = local[s].toFloat()
        triangles[o + 1] = local[s + 1].toFloat()
        triangles[o + 2] = local[s + 2].toFloat()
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
