package app.omniroute.santiago.terrain

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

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
    val key get() = "${dataset.name}/$x/$y"
    val url get() = "${dataset.base}${dataset.level}/$x/$y.b3dm"
    private val dx get() = (dataset.region[2] - dataset.region[0]) / (1 shl dataset.level)
    private val dy get() = (dataset.region[3] - dataset.region[1]) / (1 shl dataset.level)
    val west get() = Math.toDegrees(dataset.region[0] + x * dx)
    val east get() = Math.toDegrees(dataset.region[0] + (x + 1) * dx)
    val south get() = Math.toDegrees(dataset.region[1] + y * dy)
    val north get() = Math.toDegrees(dataset.region[1] + (y + 1) * dy)
    override fun equals(other: Any?) = other is BuildingCell && other.key == key && other.dataset.base == dataset.base
    override fun hashCode() = key.hashCode()
}

private val json = Json { ignoreUnknownKeys = true }

internal object BuildingCells {
    /** The datasets' tilesets the root names: (name, absolute address). */
    fun datasetTilesets(rootJson: String, base: String = BUILDINGS_BASE): List<Pair<String, String>> {
        val children = json.parseToJsonElement(rootJson).jsonObject["root"]?.jsonObject?.get("children") as? JsonArray ?: return emptyList()
        val re = Regex("""(?:^|/)([\w-]+)/tileset\.json$""")
        return children.mapNotNull { c ->
            val uri = (c as? JsonObject)?.get("content")?.jsonObject?.get("uri")?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
            val name = re.find(uri)?.groupValues?.get(1) ?: return@mapNotNull null
            if (uri.contains("..") || uri.startsWith("/") || uri.contains("://")) return@mapNotNull null // stay on the host
            name to base + uri
        }
    }

    /** A dataset from its own small tileset, or null when its leaves' level is not known. */
    fun dataset(name: String, url: String, tilesetJson: String): BuildingDataset? {
        val level = BUILDING_LEAF_LEVEL[name] ?: return null
        val r = json.parseToJsonElement(tilesetJson).jsonObject["root"]?.jsonObject?.get("boundingVolume")?.jsonObject?.get("region") as? JsonArray ?: return null
        if (r.size < 4) return null
        val region = DoubleArray(4) { r[it].jsonPrimitive.doubleOrNull ?: return null }
        if (region[2] <= region[0] || region[3] <= region[1]) return null
        return BuildingDataset(name, url.removeSuffix("tileset.json"), region, level)
    }

    /** How far (m) a point is from a cell's box: 0 inside. */
    fun distance(c: BuildingCell, lon: Double, lat: Double): Double {
        val kx = 6378137.0 * PI / 180 * cos(Math.toRadians(lat)); val ky = 6378137.0 * PI / 180
        return hypot(max(max(c.west - lon, 0.0), lon - c.east) * kx, max(max(c.south - lat, 0.0), lat - c.north) * ky)
    }

    /** The cells of every dataset whose box comes within [radius] m of the point, nearest first. */
    fun around(datasets: List<BuildingDataset>, lon: Double, lat: Double, radius: Double): List<BuildingCell> {
        val out = ArrayList<Pair<Double, BuildingCell>>()
        val kx = 6378137.0 * PI / 180 * cos(Math.toRadians(lat)); val ky = 6378137.0 * PI / 180
        for (ds in datasets) {
            val n = 1 shl ds.level
            val dxDeg = Math.toDegrees((ds.region[2] - ds.region[0]) / n); val dyDeg = Math.toDegrees((ds.region[3] - ds.region[1]) / n)
            val w = Math.toDegrees(ds.region[0]); val s = Math.toDegrees(ds.region[1])
            val x0 = ((lon - radius / kx - w) / dxDeg).toInt().coerceAtLeast(0); val x1 = ((lon + radius / kx - w) / dxDeg).toInt().coerceAtMost(n - 1)
            val y0 = ((lat - radius / ky - s) / dyDeg).toInt().coerceAtLeast(0); val y1 = ((lat + radius / ky - s) / dyDeg).toInt().coerceAtMost(n - 1)
            if (lon - radius / kx > w + n * dxDeg || lat - radius / ky > s + n * dyDeg) continue
            for (x in x0..x1) for (y in y0..y1) {
                val c = BuildingCell(ds, x, y)
                val d = distance(c, lon, lat)
                if (d <= radius) out.add(d to c)
            }
        }
        return out.sortedBy { it.first }.map { it.second }
    }

    /** The loading radius (m) for a zoom, as the web app has it: 1,100 m at zoom 16, halved per level, 420–1,500 m. */
    fun radius(zoom: Double, saver: Boolean): Double =
        if (saver) 300.0 else (1100.0 * Math.pow(2.0, 16.0 - zoom)).coerceIn(420.0, 1500.0)
}

/** A b3dm's parts the mesh needs: its RTC centre (ECEF) and each Draco primitive with its node's transform. */
internal class B3dm(val rtc: DoubleArray, val primitives: List<Primitive>, val bytes: ByteArray) {
    /** A primitive's Draco bytes (absolute offset into [bytes]) and its column-major glTF matrix (y up). */
    class Primitive(val offset: Int, val length: Int, val matrix: DoubleArray)

    companion object {
        private fun u32(b: ByteArray, o: Int): Int {
            if (o < 0 || o + 4 > b.size) throw DracoUnsupported("truncated b3dm")
            return (b[o].toInt() and 255) or ((b[o + 1].toInt() and 255) shl 8) or ((b[o + 2].toInt() and 255) shl 16) or ((b[o + 3].toInt() and 255) shl 24)
        }

        fun parse(b: ByteArray): B3dm {
            if (b.size < 28 || String(b, 0, 4, Charsets.US_ASCII) != "b3dm") throw DracoUnsupported("not a b3dm")
            val ftJson = u32(b, 12); val ftBin = u32(b, 16); val btJson = u32(b, 20); val btBin = u32(b, 24)
            if (ftJson < 0 || ftBin < 0 || btJson < 0 || btBin < 0) throw DracoUnsupported("b3dm sizes")
            var at = 28
            val rtc = DoubleArray(3)
            if (ftJson > 0) {
                val ft = json.parseToJsonElement(String(b, at, ftJson, Charsets.UTF_8).trimEnd(' ', '\u0000')).jsonObject
                (ft["RTC_CENTER"] as? JsonArray)?.let { a -> for (i in 0..2) rtc[i] = a[i].jsonPrimitive.doubleOrNull ?: 0.0 }
            }
            at += ftJson + ftBin + btJson + btBin
            if (u32(b, at) != 0x46546c67) throw DracoUnsupported("no glTF binary")
            val jsonLength = u32(b, at + 12)
            val gltf = json.parseToJsonElement(String(b, at + 20, jsonLength, Charsets.UTF_8).trimEnd(' ', '\u0000')).jsonObject
            val binAt = at + 20 + jsonLength
            if (u32(b, binAt + 4) != 0x004e4942) throw DracoUnsupported("no glTF BIN chunk")
            val binStart = binAt + 8
            val binLength = u32(b, binAt)
            if (binLength < 0 || binStart + binLength > b.size) throw DracoUnsupported("BIN chunk size")
            val views = gltf["bufferViews"] as? JsonArray ?: JsonArray(emptyList())
            val meshes = gltf["meshes"] as? JsonArray ?: JsonArray(emptyList())
            val nodes = gltf["nodes"] as? JsonArray ?: JsonArray(emptyList())
            val prims = ArrayList<Primitive>()
            fun visit(i: Int, parent: DoubleArray, depth: Int) {
                if (depth > 32) return
                val node = nodes.getOrNull(i) as? JsonObject ?: return
                val m = mul(parent, nodeMatrix(node))
                node["mesh"]?.jsonPrimitive?.intOrNull?.let { mi ->
                    val ps = (meshes.getOrNull(mi) as? JsonObject)?.get("primitives") as? JsonArray ?: return@let
                    for (p in ps) {
                        val po = p as? JsonObject ?: continue
                        if ((po["mode"]?.jsonPrimitive?.intOrNull ?: 4) != 4) continue
                        val draco = po["extensions"]?.jsonObject?.get("KHR_draco_mesh_compression")?.jsonObject ?: continue
                        val view = views.getOrNull(draco["bufferView"]?.jsonPrimitive?.intOrNull ?: -1) as? JsonObject ?: continue
                        val off = view["byteOffset"]?.jsonPrimitive?.intOrNull ?: 0
                        val len = view["byteLength"]?.jsonPrimitive?.intOrNull ?: continue
                        if (off < 0 || len <= 0 || off + len > binLength) continue
                        prims.add(Primitive(binStart + off, len, m))
                    }
                }
                (node["children"] as? JsonArray)?.forEach { c -> c.jsonPrimitive.intOrNull?.let { visit(it, m, depth + 1) } }
            }
            val scenes = gltf["scenes"] as? JsonArray
            val scene = scenes?.getOrNull(gltf["scene"]?.jsonPrimitive?.intOrNull ?: 0) as? JsonObject
            val roots = (scene?.get("nodes") as? JsonArray)?.mapNotNull { it.jsonPrimitive.intOrNull } ?: nodes.indices.toList()
            for (r in roots) visit(r, IDENTITY, 0)
            return B3dm(rtc, prims, b)
        }

        private val IDENTITY = doubleArrayOf(1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0)

        private fun mul(a: DoubleArray, b: DoubleArray): DoubleArray {
            val o = DoubleArray(16)
            for (c in 0..3) for (r in 0..3) o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3]
            return o
        }

        private fun nodeMatrix(node: JsonObject): DoubleArray {
            (node["matrix"] as? JsonArray)?.takeIf { it.size == 16 }?.let { a -> return DoubleArray(16) { a[it].jsonPrimitive.doubleOrNull ?: 0.0 } }
            fun arr(k: String, d: DoubleArray) = (node[k] as? JsonArray)?.let { a -> DoubleArray(d.size) { a.getOrNull(it)?.jsonPrimitive?.doubleOrNull ?: d[it] } } ?: d
            val t = arr("translation", doubleArrayOf(0.0, 0.0, 0.0)); val q = arr("rotation", doubleArrayOf(0.0, 0.0, 0.0, 1.0)); val s = arr("scale", doubleArrayOf(1.0, 1.0, 1.0))
            val (x, y, z, w) = q.toList()
            return doubleArrayOf(
                (1 - 2 * (y * y + z * z)) * s[0], 2 * (x * y + z * w) * s[0], 2 * (x * z - y * w) * s[0], 0.0,
                2 * (x * y - z * w) * s[1], (1 - 2 * (x * x + z * z)) * s[1], 2 * (y * z + x * w) * s[1], 0.0,
                2 * (x * z + y * w) * s[2], 2 * (y * z - x * w) * s[2], (1 - 2 * (x * x + y * y)) * s[2], 0.0,
                t[0], t[1], t[2], 1.0,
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
    val x: DoubleArray, val y: DoubleArray, val h: DoubleArray,
    /** Three welded points a triangle. */
    val triangles: IntArray,
    /** Each point's piece. */
    val pieceOf: IntArray,
    /** Each piece's lowest height, and its lowest points (within FOOT_ABOVE of it) furthest out eight ways. */
    val pieceMin: DoubleArray,
    val pieceFeet: Array<IntArray>,
) {
    val triangleCount get() = triangles.size / 3
    val pieces get() = pieceMin.size
    /** Bytes held on the heap, about. */
    val bytes get() = x.size * 28L + triangles.size * 4L + pieceMin.size * 48L

    companion object {
        const val FOOT_ABOVE = 0.3
        private const val A = 6378137.0
        private const val F = 1 / 298.257223563
        private const val E2 = F * (2 - F)
        private val B = A * (1 - F)
        private val EP2 = (A * A - B * B) / (B * B)

        /** ECEF to longitude, latitude (degrees) and ellipsoidal height (Bowring; well under a millimetre here). */
        fun geodetic(X: Double, Y: Double, Z: Double, out: DoubleArray) {
            val p = sqrt(X * X + Y * Y)
            val th = atan2(Z * A, p * B)
            val st = sin(th); val ct = cos(th)
            val lat = atan2(Z + EP2 * B * st * st * st, p - E2 * A * ct * ct * ct)
            val sl = sin(lat)
            val n = A / sqrt(1 - E2 * sl * sl)
            out[0] = Math.toDegrees(atan2(Y, X)); out[1] = Math.toDegrees(lat); out[2] = p / cos(lat) - n
        }

        private val WAYS = arrayOf(doubleArrayOf(1.0, 0.0), doubleArrayOf(1.0, 1.0), doubleArrayOf(0.0, 1.0), doubleArrayOf(-1.0, 1.0),
            doubleArrayOf(-1.0, 0.0), doubleArrayOf(-1.0, -1.0), doubleArrayOf(0.0, -1.0), doubleArrayOf(1.0, -1.0))

        /** Decodes a cell. A primitive Draco cannot read here is left out (DracoUnsupported for all of them). */
        fun of(tile: B3dm, frame: WorldFrame, maxTriangles: Int = 400_000): CellBuildings {
            val xs = DoubleList(); val ys = DoubleList(); val hs = DoubleList()
            val tris = IntList()
            val geo = DoubleArray(3)
            var decodedAny = false
            var lastError: DracoUnsupported? = null
            for (prim in tile.primitives) {
                val mesh = try { BuildingDraco.decode(tile.bytes, prim.offset, prim.length) } catch (e: DracoUnsupported) { lastError = e; continue }
                if (tris.size / 3 + mesh.triangleCount > maxTriangles) break
                decodedAny = true
                val m = prim.matrix
                // Weld by the glTF's own position (the stream repeats each corner per face side).
                val weld = HashMap<Long, Int>(mesh.vertexCount)
                val idOf = IntArray(mesh.vertexCount)
                val p = mesh.positions
                for (i in 0 until mesh.vertexCount) {
                    val px = p[i * 3].toDouble(); val py = p[i * 3 + 1].toDouble(); val pz = p[i * 3 + 2].toDouble()
                    val k = (Math.round(px * 1000) and 0x1FFFFF) or ((Math.round(py * 1000) and 0x1FFFFF) shl 21) or ((Math.round(pz * 1000) and 0x1FFFFF) shl 42)
                    idOf[i] = weld.getOrPut(k) {
                        val gx = m[0] * px + m[4] * py + m[8] * pz + m[12]
                        val gy = m[1] * px + m[5] * py + m[9] * pz + m[13]
                        val gz = m[2] * px + m[6] * py + m[10] * pz + m[14]
                        // glTF is y up; 3D Tiles is z up: (x, -z, y), round the RTC centre.
                        geodetic(gx + tile.rtc[0], -gz + tile.rtc[1], gy + tile.rtc[2], geo)
                        xs.add(frame.x(geo[0])); ys.add(frame.y(geo[1])); hs.add(geo[2])
                        xs.size - 1
                    }
                }
                val seen = HashSet<Long>(mesh.triangleCount)
                val ix = mesh.indices
                for (t in 0 until mesh.triangleCount) {
                    val a = idOf[ix[t * 3]]; val b = idOf[ix[t * 3 + 1]]; val c = idOf[ix[t * 3 + 2]]
                    if (a == b || b == c || a == c) continue
                    val lo = min(a, min(b, c)); val hi = max(a, max(b, c)); val mid = a + b + c - lo - hi
                    if (!seen.add((lo.toLong() shl 42) or (mid.toLong() shl 21) or hi.toLong())) continue // the other side
                    tris.add(a); tris.add(b); tris.add(c)
                }
            }
            if (!decodedAny && lastError != null) throw lastError
            val n = xs.size
            // Pieces: points joined by triangles.
            val parent = IntArray(n) { it }
            fun find(i: Int): Int { var r = i; while (parent[r] != r) { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
            val tr = tris.toArray()
            for (t in tr.indices step 3) { val a = find(tr[t]); val b = find(tr[t + 1]); val c = find(tr[t + 2]); parent[b] = a; parent[find(c)] = a }
            val pieceIndex = HashMap<Int, Int>()
            val pieceOf = IntArray(n)
            for (i in 0 until n) pieceOf[i] = pieceIndex.getOrPut(find(i)) { pieceIndex.size }
            val pieces = pieceIndex.size
            val minH = DoubleArray(pieces) { Double.POSITIVE_INFINITY }
            val hv = hs.toArray(); val xv = xs.toArray(); val yv = ys.toArray()
            for (i in 0 until n) if (hv[i] < minH[pieceOf[i]]) minH[pieceOf[i]] = hv[i]
            val best = Array(pieces) { IntArray(8) { -1 } }
            val bestDot = Array(pieces) { DoubleArray(8) { Double.NEGATIVE_INFINITY } }
            for (i in 0 until n) {
                val pc = pieceOf[i]
                if (hv[i] - minH[pc] > FOOT_ABOVE) continue
                for (w in 0..7) {
                    val d = WAYS[w][0] * xv[i] + WAYS[w][1] * yv[i]
                    if (d > bestDot[pc][w]) { bestDot[pc][w] = d; best[pc][w] = i }
                }
            }
            val feet = Array(pieces) { pc -> best[pc].filter { it >= 0 }.distinct().toIntArray() }
            return CellBuildings(xv, yv, hv, tr, pieceOf, minH, feet)
        }
    }

    /**
     * The cell on the land as the terrain draws it, as the layer's vertices ([BuildingMesh.STRIDE] floats each, three
     * a triangle): or null while the land under some piece is not loaded (it is not drawn in the air or under the land).
     * Each piece's foot goes where the land is lowest under its lowest points; walls reaching down to it go [sink] m
     * further, so none floats on a slope.
     */
    fun ground(frame: WorldFrame, landMetres: (Double, Double) -> Double?, sink: Double = 6.0): FloatArray? {
        val offset = DoubleArray(pieces)
        for (pc in 0 until pieces) {
            var g = Double.POSITIVE_INFINITY
            for (i in pieceFeet[pc]) { val m = landMetres(x[i], y[i]) ?: return null; if (m < g) g = m }
            if (g.isInfinite()) return null
            offset[pc] = g - pieceMin[pc]
        }
        return BuildingMesh.vertices(this, frame, offset, sink)
    }
}

/** The layer's vertex layout: x, y, the foot's z (world), the height above it (world units) and the face's shade. */
internal object BuildingMesh {
    const val STRIDE = 5
    private const val LX = -0.45; private const val LY = 0.55; private const val LZ = 0.70

    fun vertices(c: CellBuildings, frame: WorldFrame, offset: DoubleArray, sink: Double): FloatArray {
        val t = c.triangles
        val out = FloatArray(t.size * STRIDE)
        val lightLen = sqrt(LX * LX + LY * LY + LZ * LZ)
        var o = 0
        val zs = DoubleArray(3)
        for (k in t.indices step 3) {
            for (j in 0..2) { val i = t[k + j]; zs[j] = frame.z(c.h[i] + offset[c.pieceOf[i]], c.y[i]) }
            val a = t[k]; val b = t[k + 1]; val d = t[k + 2]
            val ux = c.x[b] - c.x[a]; val uy = c.y[b] - c.y[a]; val uz = zs[1] - zs[0]
            val vx = c.x[d] - c.x[a]; val vy = c.y[d] - c.y[a]; val vz = zs[2] - zs[0]
            var nx = uy * vz - uz * vy; var ny = uz * vx - ux * vz; var nz = ux * vy - uy * vx
            val len = sqrt(nx * nx + ny * ny + nz * nz).takeIf { it > 1e-12 } ?: 1.0
            nx /= len; ny /= len; nz /= len
            // Faces are drawn from both sides: light the side towards the sky / the light.
            if (nz < 0) { nx = -nx; ny = -ny; nz = -nz }
            val lambert = max(0.0, (nx * LX + ny * LY + nz * LZ) / lightLen)
            val roof = abs(nz) > 0.5
            val shade = ((if (roof) 0.70 else 0.62) + 0.38 * lambert).toFloat()
            for (j in 0..2) {
                val i = t[k + j]
                val pc = c.pieceOf[i]
                val above = c.h[i] - c.pieceMin[pc]
                val foot = frame.z(c.pieceMin[pc] + offset[pc] - sink, c.y[i])
                val top = zs[j] - (if (above <= CellBuildings.FOOT_ABOVE) frame.z(sink, c.y[i]) else 0.0)
                out[o++] = c.x[i].toFloat(); out[o++] = c.y[i].toFloat(); out[o++] = foot.toFloat()
                out[o++] = (top - foot).toFloat(); out[o++] = shade
            }
        }
        return out
    }
}

private class DoubleList { var a = DoubleArray(1024); var size = 0
    fun add(v: Double) { if (size == a.size) a = a.copyOf(size * 2); a[size++] = v }
    fun toArray() = a.copyOf(size) }
private class IntList { var a = IntArray(1024); var size = 0
    fun add(v: Int) { if (size == a.size) a = a.copyOf(size * 2); a[size++] = v }
    fun toArray() = a.copyOf(size) }
