package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.Scene
import app.omniroute.santiago.kante.Scene.doubles
import app.omniroute.santiago.kante.Scene.floats
import app.omniroute.santiago.kante.Scene.ints
import app.omniroute.santiago.kante.Scene.write
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

// ---------- swissBUILDINGS3D 3.0 cells for the tilted terrain view (docs/map-terrain.md, "Buildings in 3D") ----------
// The same public 3D Tiles the web app streams (3d.geo.admin.ch, no key, nothing about the user sent): a root tileset
// names the datasets (sb3_0, sb2_0 under a release folder), each a regular quadtree whose leaves are
// <dataset>/<level>/<x>/<y>.b3dm, worked out from where they lie. An empty cell answers 403. Pure and testable: the
// GL side is BuildingLayer.kt.

internal const val BUILDINGS_BASE = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/"

/** The leaves' level of each dataset (not in the small tilesets; the web app's LEAF_LEVEL). Others are left out. */
internal val BUILDING_LEAF_LEVEL = mapOf("sb3_0" to 11, "sb2_0" to 9)

/** One dataset: where its leaves are, its region (radians: west, south, east, north) and its leaves' level. */
internal data class BuildingDataset(val name: String, val base: String, val region: DoubleArray, val level: Int)

/** A leaf of a dataset. */
internal data class BuildingCell(val dataset: BuildingDataset, val x: Int, val y: Int) {
    /** Made once: the source looks cells up by it many times a frame. */
    val key: String = "${dataset.name}/$x/$y"
    val url
        get() = "${dataset.base}${dataset.level}/$x/$y.b3dm"

    private val dx
        get() = (dataset.region[2] - dataset.region[0]) / (1 shl dataset.level)

    private val dy
        get() = (dataset.region[3] - dataset.region[1]) / (1 shl dataset.level)

    val west
        get() = Math.toDegrees(dataset.region[0] + x * dx)

    val east
        get() = Math.toDegrees(dataset.region[0] + (x + 1) * dx)

    val south
        get() = Math.toDegrees(dataset.region[1] + y * dy)

    val north
        get() = Math.toDegrees(dataset.region[1] + (y + 1) * dy)

    override fun equals(other: Any?) =
        this === other ||
            other is BuildingCell &&
                other.x == x &&
                other.y == y &&
                other.dataset.name == dataset.name &&
                other.dataset.base == dataset.base

    override fun hashCode() = (dataset.name.hashCode() * 31 + x) * 31 + y
}

private val json = Json { ignoreUnknownKeys = true }

internal object BuildingCells {
    /** The datasets' tilesets the root names: (name, absolute address). */
    fun datasetTilesets(rootJson: String, base: String = BUILDINGS_BASE): List<Pair<String, String>> {
        val children =
            json.parseToJsonElement(rootJson).jsonObject["root"]?.jsonObject?.get("children") as? JsonArray
                ?: return emptyList()
        val re = Regex("""(?:^|/)([\w-]+)/tileset\.json$""")
        return children.mapNotNull { c ->
            val uri =
                (c as? JsonObject)?.get("content")?.jsonObject?.get("uri")?.jsonPrimitive?.contentOrNull
                    ?: return@mapNotNull null
            val name = re.find(uri)?.groupValues?.get(1) ?: return@mapNotNull null
            if (uri.contains("..") || uri.startsWith("/") || uri.contains("://"))
                return@mapNotNull null // stay on the host
            name to base + uri
        }
    }

    /** A dataset from its own small tileset, or null when its leaves' level is not known. */
    fun dataset(name: String, url: String, tilesetJson: String): BuildingDataset? {
        val level = BUILDING_LEAF_LEVEL[name] ?: return null
        val r =
            json
                .parseToJsonElement(tilesetJson)
                .jsonObject["root"]
                ?.jsonObject
                ?.get("boundingVolume")
                ?.jsonObject
                ?.get("region") as? JsonArray ?: return null
        if (r.size < 4) return null
        val region = DoubleArray(4) { r[it].jsonPrimitive.doubleOrNull ?: return null }
        if (region[2] <= region[0] || region[3] <= region[1]) return null
        return BuildingDataset(name, url.removeSuffix("tileset.json"), region, level)
    }

    /** How far (m) a point is from a cell's box: 0 inside. */
    fun distance(c: BuildingCell, lon: Double, lat: Double): Double {
        val kx = 6378137.0 * PI / 180 * cos(Math.toRadians(lat))
        val ky = 6378137.0 * PI / 180
        return hypot(max(max(c.west - lon, 0.0), lon - c.east) * kx, max(max(c.south - lat, 0.0), lat - c.north) * ky)
    }

    /** The cells of every dataset whose box comes within [radius] m of the point, nearest first. */
    fun around(datasets: List<BuildingDataset>, lon: Double, lat: Double, radius: Double): List<BuildingCell> {
        val out = ArrayList<BuildingCell>()
        collectAround(datasets, lon, lat, radius, out, nearestFirst = true)
        return out
    }

    fun collectAround(
        datasets: List<BuildingDataset>,
        lon: Double,
        lat: Double,
        radius: Double,
        out: MutableList<BuildingCell>,
        nearestFirst: Boolean = false,
    ) {
        out.clear()
        val result =
            Scene.batch(12, 36 + 36 * datasets.size) {
                putInt(if (nearestFirst) 1 else 0)
                putInt(datasets.size)
                putDouble(lon)
                putDouble(lat)
                putDouble(radius)
                putInt(0)
                for (ds in datasets) {
                    val n = 1 shl ds.level
                    putDouble(Math.toDegrees(ds.region[0]))
                    putDouble(Math.toDegrees(ds.region[1]))
                    putDouble(Math.toDegrees((ds.region[2] - ds.region[0]) / n))
                    putDouble(Math.toDegrees((ds.region[3] - ds.region[1]) / n))
                    putInt(n)
                }
            } ?: return
        repeat(result.int) { out.add(BuildingCell(datasets[result.int], result.int, result.int)) }
    }

    /** The loading radius (m) for a zoom, as the web app has it: 1,100 m at zoom 16, halved per level, 420–1,500 m. */
    fun radius(zoom: Double, saver: Boolean): Double =
        if (saver) 300.0 else (1100.0 * Math.pow(2.0, 16.0 - zoom)).coerceIn(420.0, 1500.0)
}

/**
 * Reusable 3D view frustum envelope for ranking terrain building cells within the existing loading radius without
 * per-frame allocations. Cells whose 3D relief + roof slab intersects the view frustum (or stays within a hysteresis
 * keep margin while already active) rank ahead of offscreen cells, foreground and view-centre cells first.
 */
internal class BuildingView() {
    var lon = 0.0
        private set

    var lat = 0.0
        private set

    var radius = 0.0
        private set

    var targetX = 0.0
        private set

    var targetY = 0.0
        private set

    var targetZ = 0.0
        private set

    var eyeX = 0.0
        private set

    var eyeY = 0.0
        private set

    var eyeZ = 0.0
        private set

    var distance = 0.0
        private set

    var pitchDeg = 0.0
        private set

    var bearingDeg = 0.0
        private set

    var aspect = 1.0
        private set

    var stretch = 1.0
        private set

    /** World-unit horizontal eye distance where the source's budget stops taking visible cells, or +Infinity. */
    var cutoffWorld = Float.POSITIVE_INFINITY
        internal set

    private var padXY = 0.0
    private var keepMargin = 0.0
    private var stayBonus = 0.0
    private var zLow = 0.0
    private var zHigh = 0.0
    private val pnx = DoubleArray(5)
    private val pny = DoubleArray(5)
    private val pnz = DoubleArray(5)
    private val poff = DoubleArray(5)

    constructor(
        frame: WorldFrame,
        cam: TerrainCamera,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        radius: Double,
    ) : this() {
        update(frame, cam, widthPx, heightPx, density, radius)
    }

    fun update(
        frame: WorldFrame,
        cam: TerrainCamera,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        radius: Double,
    ): BuildingView {
        lon = frame.lon(cam.targetX)
        lat = frame.lat(cam.targetY)
        this.radius = radius
        targetX = cam.targetX
        targetY = cam.targetY
        targetZ = cam.targetZ
        pitchDeg = cam.pitchDeg
        bearingDeg = cam.bearingDeg
        val w = max(1, widthPx).toDouble()
        val h = max(1, heightPx).toDouble()
        aspect = w / h
        stretch = Mercator.stretch(lat)
        val hDp = max(1.0, h / max(0.1f, density).toDouble())
        val d = cam.distance(hDp)
        distance = d
        val p = pitchDeg * PI / 180.0
        val b = bearingDeg * PI / 180.0
        val sinP = sin(p)
        val cosP = cos(p)
        val sinB = sin(b)
        val cosB = cos(b)
        eyeX = targetX - d * sinP * sinB
        eyeY = targetY - d * sinP * cosB
        eyeZ = targetZ + d * cosP
        val fx = sinP * sinB
        val fy = sinP * cosB
        val fz = -cosP
        val ux = cosP * sinB
        val uy = cosP * cosB
        val uz = sinP
        val sx = cosB
        val sy = -sinB
        val near = d * 0.05
        val tanY = tan(FIELD_OF_VIEW_DEG * PI / 360.0)
        val tanX = tanY * aspect
        val invX = 1.0 / hypot(1.0, tanX)
        val invY = 1.0 / hypot(1.0, tanY)
        // Five inward unit-normal frustum half-spaces: front (near), left, right, bottom, top.
        pnx[0] = fx
        pny[0] = fy
        pnz[0] = fz
        poff[0] = near
        pnx[1] = (sx + tanX * fx) * invX
        pny[1] = (sy + tanX * fy) * invX
        pnz[1] = (tanX * fz) * invX
        poff[1] = 0.0
        pnx[2] = (-sx + tanX * fx) * invX
        pny[2] = (-sy + tanX * fy) * invX
        pnz[2] = (tanX * fz) * invX
        poff[2] = 0.0
        pnx[3] = (ux + tanY * fx) * invY
        pny[3] = (uy + tanY * fy) * invY
        pnz[3] = (uz + tanY * fz) * invY
        poff[3] = 0.0
        pnx[4] = (-ux + tanY * fx) * invY
        pny[4] = (-uy + tanY * fy) * invY
        pnz[4] = (-uz + tanY * fz) * invY
        poff[4] = 0.0

        padXY = OVERHANG_M * stretch
        keepMargin = KEEP_MARGIN_M * stretch
        stayBonus = STAY_BONUS_M * stretch
        val radiusWorld = radius * stretch
        val below = max(80.0 * stretch, radiusWorld * 0.12)
        val above = max(90.0 * stretch, radiusWorld * 0.12)
        zLow = targetZ - below
        zHigh = min(targetZ + above, max(targetZ + 20.0 * stretch, eyeZ - near * 0.5))
        return this
    }

    /**
     * Evaluates [cell] in [frame]: returns true when visible (inside the 3D frustum envelope, or within the hysteresis
     * keep band while [active]), and writes `[rank, eyeFlat, eyeFlatFar]` (world units) into [out].
     */
    fun measure(frame: WorldFrame, cell: BuildingCell, active: Boolean, out: DoubleArray): Boolean {
        val wx0 = frame.x(cell.west)
        val wx1 = frame.x(cell.east)
        val wy0 = frame.y(cell.south)
        val wy1 = frame.y(cell.north)
        val x0 = min(wx0, wx1)
        val x1 = max(wx0, wx1)
        val y0 = min(wy0, wy1)
        val y1 = max(wy0, wy1)
        val bx0 = x0 - padXY
        val bx1 = x1 + padXY
        val by0 = y0 - padXY
        val by1 = y1 + padXY
        var outSq = 0.0
        // The generous 3D slab protects roofs on hillsides. It is a poor way
        // to *rank* cells, though. In portrait the bottom plane can include
        // several rows behind the viewer's visible foreground. Estimate the
        // fraction of each cell in view at the current target's elevation.
        // Each plane is linear, so the extrema are opposite cell corners.
        var coverage = 1.0
        val cx = (x0 + x1) * 0.5 - eyeX
        val cy = (y0 + y1) * 0.5 - eyeY
        val dz = targetZ - eyeZ
        for (i in 0..4) {
            val nx = pnx[i]
            val ny = pny[i]
            val nz = pnz[i]
            val px = if (nx >= 0.0) bx1 else bx0
            val py = if (ny >= 0.0) by1 else by0
            val pz = if (nz >= 0.0) zHigh else zLow
            val inside = (px - eyeX) * nx + (py - eyeY) * ny + (pz - eyeZ) * nz - poff[i]
            if (inside < 0.0) outSq += inside * inside
            if (coverage > 0.0) {
                val mid = cx * nx + cy * ny + dz * nz - poff[i]
                val span = abs(nx) * (x1 - x0) + abs(ny) * (y1 - y0)
                if (mid < span * 0.5) {
                    coverage *= if (span > 0.0) max(0.0, 0.5 + mid / span) else 0.0
                }
            }
        }
        val outside = if (outSq == 0.0) 0.0 else sqrt(outSq)
        val visible = outside == 0.0 || (active && outside <= keepMargin)
        val eyeFlat = hypot(max(max(x0 - eyeX, 0.0), eyeX - x1), max(max(y0 - eyeY, 0.0), eyeY - y1))
        val eyeFlatFar = hypot(max(abs(x0 - eyeX), abs(x1 - eyeX)), max(abs(y0 - eyeY), abs(y1 - eyeY)))
        val targetFlat = hypot(max(max(x0 - targetX, 0.0), targetX - x1), max(max(y0 - targetY, 0.0), targetY - y1))
        // A small edge clip has little cost. A sliver at the very bottom
        // should yield to a full block further up the screen.
        val outsideShare = 1.0 - coverage
        val edgeCost = distance * 1.6 * outsideShare * outsideShare
        val base = eyeFlat + TARGET_WEIGHT * targetFlat + edgeCost - (if (active) stayBonus else 0.0)
        out[0] = if (visible) base else OFFSCREEN_RANK + outside * 4.0 + base
        out[1] = eyeFlat
        out[2] = eyeFlatFar
        return visible
    }

    companion object {
        const val OVERHANG_M = 30.0
        const val KEEP_MARGIN_M = 120.0
        const val STAY_BONUS_M = 35.0
        const val RE_RANK_PAN_M = 20.0
        const val RE_RANK_ANGLE_DEG = 1.2
        const val RE_RANK_RADIUS_M = 10.0
        const val TARGET_WEIGHT = 0.25
        const val OFFSCREEN_RANK = 1e8

        fun angleDelta(a: Double, b: Double): Double {
            val d = (a - b) % 360.0
            val wrapped =
                when {
                    d > 180.0 -> d - 360.0
                    d < -180.0 -> d + 360.0
                    else -> d
                }
            return abs(wrapped)
        }
    }
}

/** A b3dm's parts the mesh needs: its RTC centre (ECEF) and each Draco primitive with its node's transform. */
internal class B3dm(val rtc: DoubleArray, val primitives: List<Primitive>, val bytes: ByteArray) {
    /** A primitive's Draco bytes (absolute offset into [bytes]) and its column-major glTF matrix (y up). */
    class Primitive(val offset: Int, val length: Int, val matrix: DoubleArray)

    companion object {
        private fun u32(b: ByteArray, o: Int): Int {
            if (o < 0 || o + 4 > b.size) throw DracoUnsupported("truncated b3dm")
            return (b[o].toInt() and 255) or
                ((b[o + 1].toInt() and 255) shl 8) or
                ((b[o + 2].toInt() and 255) shl 16) or
                ((b[o + 3].toInt() and 255) shl 24)
        }

        /** Primitives of one tile at most, and glTF nodes visited at most (each once). */
        const val MAX_PRIMITIVES = 4096
        const val MAX_NODES = 65_536
        /** RTC_CENTER (ECEF, m) no further than this from the earth's centre. */
        const val MAX_RTC = 7.0e6
        private const val GLB_MAGIC = 0x46546c67
        private const val CHUNK_JSON = 0x4E4F534A
        private const val CHUNK_BIN = 0x004e4942

        /**
         * The tile's parts; anything malformed (offsets, sizes, JSON, a node graph that is not a tree) throws
         * DracoUnsupported.
         */
        fun parse(b: ByteArray): B3dm =
            try {
                parseChecked(b)
            } catch (e: IllegalArgumentException) { // kotlinx.serialization: bad JSON, or an element of another kind
                throw DracoUnsupported("b3dm json")
            } catch (e: IndexOutOfBoundsException) {
                throw DracoUnsupported("truncated b3dm")
            }

        private fun text(b: ByteArray, at: Int, length: Int): String {
            if (at < 0 || length < 0 || at.toLong() + length > b.size) throw DracoUnsupported("truncated b3dm")
            return String(b, at, length, Charsets.UTF_8).trimEnd(' ', '\u0000')
        }

        private fun parseChecked(b: ByteArray): B3dm {
            if (b.size < 28 || String(b, 0, 4, Charsets.US_ASCII) != "b3dm") throw DracoUnsupported("not a b3dm")
            val total = u32(b, 8)
            // byteLength: the whole tile; a longer buffer (padding) is fine, a shorter one is truncated
            if (total < 28 || total > b.size) throw DracoUnsupported("b3dm length")
            val ftJson = u32(b, 12)
            val ftBin = u32(b, 16)
            val btJson = u32(b, 20)
            val btBin = u32(b, 24)
            if (ftJson < 0 || ftBin < 0 || btJson < 0 || btBin < 0) throw DracoUnsupported("b3dm sizes")
            val glbAt = 28L + ftJson + ftBin + btJson + btBin
            if (glbAt + 20 > total) throw DracoUnsupported("b3dm sizes")
            val rtc = DoubleArray(3)
            if (ftJson > 0) {
                val ft =
                    json.parseToJsonElement(text(b, 28, ftJson)) as? JsonObject
                        ?: throw DracoUnsupported("feature table")
                ft["RTC_CENTER"]?.let { e ->
                    val a = e as? JsonArray ?: throw DracoUnsupported("RTC_CENTER")
                    if (a.size != 3) throw DracoUnsupported("RTC_CENTER")
                    for (i in 0..2) rtc[i] =
                        (a[i] as? JsonPrimitive)?.doubleOrNull?.takeIf { it.isFinite() }
                            ?: throw DracoUnsupported("RTC_CENTER")
                    if (sqrt(rtc[0] * rtc[0] + rtc[1] * rtc[1] + rtc[2] * rtc[2]) > MAX_RTC)
                        throw DracoUnsupported("RTC_CENTER")
                }
            }
            val at = glbAt.toInt()
            if (u32(b, at) != GLB_MAGIC || u32(b, at + 4) != 2) throw DracoUnsupported("no glTF binary")
            val glbLength = u32(b, at + 8)
            if (glbLength < 20 || at.toLong() + glbLength > total) throw DracoUnsupported("glTF length")
            val glbEnd = at + glbLength
            val jsonLength = u32(b, at + 12)
            if (u32(b, at + 16) != CHUNK_JSON || jsonLength < 0 || at + 20L + jsonLength + 8 > glbEnd)
                throw DracoUnsupported("glTF JSON chunk")
            val gltf =
                json.parseToJsonElement(text(b, at + 20, jsonLength)) as? JsonObject
                    ?: throw DracoUnsupported("glTF JSON")
            val binAt = at + 20 + jsonLength
            if (u32(b, binAt + 4) != CHUNK_BIN) throw DracoUnsupported("no glTF BIN chunk")
            val binStart = binAt + 8
            val binLength = u32(b, binAt)
            if (binLength < 0 || binStart.toLong() + binLength > glbEnd) throw DracoUnsupported("BIN chunk size")
            val views = gltf["bufferViews"] as? JsonArray ?: JsonArray(emptyList())
            val meshes = gltf["meshes"] as? JsonArray ?: JsonArray(emptyList())
            val nodes = gltf["nodes"] as? JsonArray ?: JsonArray(emptyList())
            if (nodes.size > MAX_NODES) throw DracoUnsupported("nodes")
            fun int(e: JsonElement?) = (e as? JsonPrimitive)?.intOrNull
            val prims = ArrayList<Primitive>()
            // glTF nodes form trees: each is visited once at most, so a node graph with shared or cyclic children
            // cannot multiply the work.
            val visited = BooleanArray(nodes.size)
            fun visit(i: Int, parent: DoubleArray, depth: Int) {
                if (depth > 32 || i !in nodes.indices || visited[i]) return
                visited[i] = true
                val node = nodes[i] as? JsonObject ?: return
                val m = mul(parent, nodeMatrix(node))
                int(node["mesh"])?.let { mi ->
                    val ps = (meshes.getOrNull(mi) as? JsonObject)?.get("primitives") as? JsonArray ?: return@let
                    for (p in ps) {
                        val po = p as? JsonObject ?: continue
                        if ((int(po["mode"]) ?: 4) != 4) continue
                        val draco =
                            (po["extensions"] as? JsonObject)?.get("KHR_draco_mesh_compression") as? JsonObject
                                ?: continue
                        val view = views.getOrNull(int(draco["bufferView"]) ?: -1) as? JsonObject ?: continue
                        if ((int(view["buffer"]) ?: 0) != 0) continue // the GLB's own BIN chunk only
                        val off = int(view["byteOffset"]) ?: 0
                        val len = int(view["byteLength"]) ?: continue
                        if (off < 0 || len <= 0 || off.toLong() + len > binLength) continue
                        if (prims.size >= MAX_PRIMITIVES) throw DracoUnsupported("primitives")
                        prims.add(Primitive(binStart + off, len, m))
                    }
                }
                (node["children"] as? JsonArray)?.forEach { c -> int(c)?.let { visit(it, m, depth + 1) } }
            }
            val scenes = gltf["scenes"] as? JsonArray
            val scene = scenes?.getOrNull(int(gltf["scene"]) ?: 0) as? JsonObject
            val roots =
                (scene?.get("nodes") as? JsonArray)?.mapNotNull { int(it) }
                    ?: run {
                        // No scene: the nodes no other node names as a child.
                        val child = BooleanArray(nodes.size)
                        for (n in nodes) ((n as? JsonObject)?.get("children") as? JsonArray)?.forEach { c ->
                            int(c)?.let { if (it in nodes.indices) child[it] = true }
                        }
                        nodes.indices.filter { !child[it] }
                    }
            for (r in roots) visit(r, IDENTITY, 0)
            return B3dm(rtc, prims, b)
        }

        private val IDENTITY =
            doubleArrayOf(1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0)

        private fun mul(a: DoubleArray, b: DoubleArray): DoubleArray {
            val o = DoubleArray(16)
            for (c in 0..3) for (r in 0..3) o[c * 4 + r] =
                a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3]
            return o
        }

        private fun nodeMatrix(node: JsonObject): DoubleArray {
            fun num(e: JsonElement?) =
                (e as? JsonPrimitive)?.doubleOrNull?.also {
                    if (!it.isFinite()) throw DracoUnsupported("node transform")
                }
            (node["matrix"] as? JsonArray)
                ?.takeIf { it.size == 16 }
                ?.let { a ->
                    return DoubleArray(16) { num(a[it]) ?: 0.0 }
                }
            fun arr(k: String, d: DoubleArray) =
                (node[k] as? JsonArray)?.let { a -> DoubleArray(d.size) { num(a.getOrNull(it)) ?: d[it] } } ?: d
            val t = arr("translation", doubleArrayOf(0.0, 0.0, 0.0))
            val q = arr("rotation", doubleArrayOf(0.0, 0.0, 0.0, 1.0))
            val s = arr("scale", doubleArrayOf(1.0, 1.0, 1.0))
            val (x, y, z, w) = q.toList()
            return doubleArrayOf(
                (1 - 2 * (y * y + z * z)) * s[0],
                2 * (x * y + z * w) * s[0],
                2 * (x * z - y * w) * s[0],
                0.0,
                2 * (x * y - z * w) * s[1],
                (1 - 2 * (x * x + z * z)) * s[1],
                2 * (y * z + x * w) * s[1],
                0.0,
                2 * (x * z + y * w) * s[2],
                2 * (y * z - x * w) * s[2],
                (1 - 2 * (x * x + y * y)) * s[2],
                0.0,
                t[0],
                t[1],
                t[2],
                1.0,
            )
        }
    }
}

/**
 * A cell's buildings, decoded but not yet on the ground: each surface point in the terrain's world x/y and its
 * ellipsoidal height (m, swisstopo's), welded, the double-sided faces once, and grouped into connected pieces (a
 * building, or houses that share a wall: the glTF meshes hold many buildings, and their batch ids are not read).
 */
internal class CellBuildings(
    val x: DoubleArray,
    val y: DoubleArray,
    val h: DoubleArray,
    /** Three welded points a triangle. */
    val triangles: IntArray,
    /** Each point's piece. */
    val pieceOf: IntArray,
    /** Each piece's lowest height, and its lowest points (within FOOT_ABOVE of it) furthest out eight ways. */
    val pieceMin: DoubleArray,
    val pieceFeet: Array<IntArray>,
) {
    val triangleCount
        get() = triangles.size / 3

    val pieces
        get() = pieceMin.size

    /** Bytes held on the heap, about. */
    val bytes
        get() = x.size * 28L + triangles.size * 4L + pieceMin.size * 48L

    companion object {
        const val FOOT_ABOVE = 0.3

        /** Keep bounded Draco decoding cancellable, then send the whole cell in one request. */
        fun of(tile: B3dm, frame: WorldFrame, maxTriangles: Int = 400_000, check: () -> Unit = {}): CellBuildings {
            val meshes = ArrayList<Pair<B3dm.Primitive, DracoMesh>>()
            var room = maxTriangles
            var bytes = 48
            var lastError: DracoUnsupported? = null
            for (prim in tile.primitives) {
                check()
                if (room <= 0) break
                val mesh =
                    try {
                        BuildingDraco.decode(tile.bytes, prim.offset, prim.length, room, check)
                    } catch (e: DracoTooLarge) {
                        break
                    } catch (e: DracoUnsupported) {
                        lastError = e
                        continue
                    }
                if (mesh.positions.any { !it.isFinite() }) {
                    lastError = DracoUnsupported("positions")
                    continue
                }
                meshes += prim to mesh
                room -= mesh.triangleCount
                bytes += 140 + 4 * (mesh.positions.size + mesh.indices.size)
            }
            if (meshes.isEmpty() && lastError != null) throw lastError
            val answer =
                Scene.batch(6, bytes) {
                    putInt(2)
                    putDouble(frame.originLon)
                    putDouble(frame.originLat)
                    write(tile.rtc)
                    putInt(meshes.size)
                    for ((prim, mesh) in meshes) {
                        check()
                        write(prim.matrix)
                        putInt(mesh.vertexCount)
                        putInt(mesh.indices.size)
                        putInt(0)
                        write(mesh.positions)
                        write(mesh.indices)
                    }
                } ?: throw DracoUnsupported("building geometry")
            check()
            val n = answer.int
            val count = answer.int
            val pieces = answer.int
            val x = answer.doubles(n)
            val y = answer.doubles(n)
            val h = answer.doubles(n)
            val triangles = answer.ints(count)
            val pieceOf = answer.ints(n)
            val low = DoubleArray(pieces)
            val feet =
                Array(pieces) { i ->
                    low[i] = answer.double
                    answer.ints(answer.int)
                }
            return CellBuildings(x, y, h, triangles, pieceOf, low, feet)
        }
    }

    /**
     * The cell on the land as the terrain draws it, as the layer's vertices ([BuildingMesh.STRIDE] floats each, three a
     * triangle): or null while the land under some piece is not loaded (it is not drawn in the air or under the land).
     * Each piece's foot goes where the land is lowest under its lowest points; walls reaching down to it go [sink] m
     * further, so none floats on a slope.
     */
    fun ground(frame: WorldFrame, landMetres: (Double, Double) -> Double?, sink: Double = 6.0): FloatArray? {
        val offset = DoubleArray(pieces)
        for (pc in 0 until pieces) {
            var g = Double.POSITIVE_INFINITY
            for (i in pieceFeet[pc]) {
                val m = landMetres(x[i], y[i]) ?: return null
                if (m < g) g = m
            }
            if (g.isInfinite()) return null
            offset[pc] = g - pieceMin[pc]
        }
        return BuildingMesh.vertices(this, frame, offset, sink)
    }
}

/** The layer's vertex layout: x, y, the foot's z (world), the height above it (world units) and the face's shade. */
internal object BuildingMesh {
    const val STRIDE = 5

    fun vertices(c: CellBuildings, frame: WorldFrame, offset: DoubleArray, sink: Double): FloatArray {
        val bytes = 28 + 28 * c.x.size + 16 * c.pieces + 4 * c.triangles.size
        val batch =
            Scene.batch(7, bytes) {
                putInt(c.x.size)
                putInt(c.triangles.size)
                putInt(c.pieces)
                putDouble(frame.oy)
                putDouble(sink)
                write(c.x)
                write(c.y)
                write(c.h)
                write(c.pieceMin)
                write(offset)
                write(c.pieceOf)
                write(c.triangles)
            }
        return batch?.floats(c.triangles.size * STRIDE) ?: FloatArray(0)
    }
}
