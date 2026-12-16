package app.omniroute.santiago.map

import android.content.res.AssetManager
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.StationScript
import kante.v1.BBox
import kante.v1.Coord
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min

/** Safe to skip a bad optional file: the native map and its other stations remain usable. */
private inline fun <T> optionalAsset(read: () -> T): T? = try {
    read()
} catch (_: IOException) {
    null
} catch (_: JSONException) {
    null
} catch (_: StationScript.Failure) {
    null
} catch (_: IllegalArgumentException) {
    null
}

/**
 * Read the same local files as station-ghost.ts. Hand-modelled stations have solid.js with
 * measured slabs and vertical links. Rail layouts supply only the coordinate frame here:
 * they have level numbers but no measured floor elevations. Both can have a roof mesh.
 * All parsing, including the inert JSON assignments inside scripts, happens on a worker.
 */
internal class StationAssets(
    private val platforms: Platforms,
    private val layouts: String?,
    private val parts: String?,
    private val read: (String) -> String?,
) {
    private class Site(var longitude: Double = 0.0, var latitude: Double = 0.0, var n: Int = 0)

    private val exteriors by lazy {
        val index = data("stations3d/exterior/index.json")
        val files = mutableMapOf<String, String>()
        index?.optJSONArray("keys")?.strings()?.forEach { files[it] = it }
        index?.optJSONObject("packs")?.let { packs ->
            for (file in packs.keys()) {
                if (!assetName.matches(file)) continue
                packs.optJSONArray(file)?.strings()?.forEach { files[it] = file }
            }
        }
        files
    }

    private val byUic by lazy { data("stations3d/index.js") }

    private val sites by lazy {
        val locations = HashMap<String, Site>()
        fun add(key: String, uic: String) {
            if (!assetName.matches(key)) return
            val at = platforms.railCenter(uic) ?: return
            val site = locations.getOrPut(key) { Site() }
            site.longitude += at.lon
            site.latitude += at.lat
            site.n++
        }
        byUic?.let { index -> for (uic in index.keys()) add(index.optString(uic), uic) }
        if (layouts != null) for (key in exteriors.keys) {
            if (!railKey.matches(key)) continue
            val uic = key.removePrefix("rail-")
            if (byUic?.has(uic) != true) add(key, uic)
        }
        locations
    }

    fun nearest(center: Coord, box: BBox): List<String> {
        val dx = 111195 * cos(Math.toRadians(center.lat))
        val dy = 111195.0
        val radius = 600.0 + min(3000.0, hypot(
            dx * (box.northEast.lon - box.southWest.lon),
            dy * (box.northEast.lat - box.southWest.lat),
        ) / 2)
        val near = ArrayList<Pair<String, Double>>()
        for ((key, station) in sites) {
            val x = (station.longitude / station.n - center.lon) * dx
            val y = (station.latitude / station.n - center.lat) * dy
            val distance = x * x + y * y
            if (distance < radius * radius) near.add(key to distance)
        }
        return near.sortedBy { it.second }.take(4).map { it.first }
    }

    private fun data(path: String): JSONObject? = optionalAsset {
        val text = read(path) ?: return@optionalAsset null
        JSONObject(if (path.endsWith(".js")) StationScript.payload(text) else text)
    }

    fun load(key: String): StationMesh? = optionalAsset {
        require(assetName.matches(key))
        val rail = railKey.matches(key)
        val model = if (rail) {
            val uic = key.removePrefix("rail-")
            if (layouts == null) return@optionalAsset null
            data("stations3d/$layouts/$uic.json")?.getJSONObject("stations")?.getJSONObject(uic)
        } else data("stations3d/$key.solid.js")
        if (model == null) return@optionalAsset null
        val anchor = model.getJSONArray("origin")
        val origin = StationFrame(anchor.getDouble(0), anchor.getDouble(1))
        require(origin.longitude in 4.0..13.0 && origin.latitude in 44.0..49.0)
        val geometry = StationMeshBuilder(key, origin)
        val credits = linkedSetOf<String>()
        val uics = mutableSetOf<String>()
        val levels = mutableMapOf<Double, Double>()
        if (!rail) {
            model.optJSONArray("attribution")?.strings()?.forEach { credits.add(it) }
            byUic?.let { index -> for (uic in index.keys()) if (index.optString(uic) == key) uics.add(uic) }
            model.optJSONArray("levels")?.let { table ->
                for (i in 0 until table.length()) {
                    val row = table.getJSONObject(i)
                    val level = row.optDouble("id", Double.NaN)
                    val height = row.optDouble("z", Double.NaN)
                    if (level.isFinite() && height in -500.0..500.0) levels[level] = height
                }
            }
            geometry.interior(model, levels)
        }
        // The curated Bern roofs already cover the corresponding exterior pack. Do not draw
        // both versions: they have different survey resolutions and form a visible double edge.
        val curated = if (rail || parts == null) null else data("$parts/$key.json")?.optJSONArray("shellMesh")
        if (curated != null && curated.length() > 0) {
            geometry.roofs(curated, 1.0)
            credits.add(SWISS_BUILDINGS)
        } else exteriors[key]?.let { file ->
            val pack = data("stations3d/exterior/$file.json") ?: return@let
            val exterior = pack.optJSONObject("stations")?.optJSONObject(key) ?: pack
            val meshes = exterior.optJSONArray("meshes") ?: return@let
            geometry.roofs(meshes, exterior.optDouble("scale", 1.0))
            if (meshes.length() > 0) credits.add(SWISS_BUILDINGS)
        }
        geometry.finish(credits.filterNot {
            it == "© OpenStreetMap contributors" || it == "opentransportdata.swiss" || it == "© swisstopo"
        }, uics, levels)
    }

    companion object {
        private const val SWISS_BUILDINGS = "swissBUILDINGS3D · © swisstopo"
        private val assetName = Regex("[a-z0-9-]+")
        private val railKey = Regex("rail-85[0-9]{5}")

        fun open(assets: AssetManager, platforms: Platforms): StationAssets {
            fun find(folder: String, prefix: String) = optionalAsset {
                assets.list(folder)?.firstOrNull { it.startsWith(prefix) }
            }
            return StationAssets(
                platforms,
                find("public/stations3d", "layouts-"),
                find("public", "station-ghosts-"),
            ) { path -> assets.open("public/$path").bufferedReader().use { it.readText() } }
        }
    }
}

private fun JSONArray.strings() = List(length()) { opt(it) as? String }.filterNotNull()

private fun JSONArray.vertex(z: Double? = null) =
    StationPoint(getDouble(0), getDouble(1), z ?: getDouble(2))

private fun JSONArray.line(z: Double? = null) = List(length()) { getJSONArray(it).vertex(z) }

private fun StationMeshBuilder.interior(model: JSONObject, levels: Map<Double, Double>) {
    model.optJSONArray("slabs")?.let { slabs ->
        for (i in 0 until slabs.length()) {
            val item = slabs.getJSONObject(i)
            val height = item.optDouble("z", Double.NaN)
            if (!height.isFinite() || abs(height) < 0.01) continue
            val rings = item.getJSONArray("rings")
            plate(height, List(rings.length()) { rings.getJSONArray(it).line(height) })
        }
    }
    model.optJSONArray("walls")?.let { walls ->
        for (i in 0 until walls.length()) {
            val wall = walls.getJSONObject(i)
            if (wall.optString("kind") != "wall" || !wall.has("z")) continue
            path(wall.getJSONArray("line").line(wall.getDouble("z")), connector = false)
        }
    }
    // Like ghost-geometry.ts, keep only rooms large enough to read at a walking zoom.
    // Cadastral walls carry a floor key rather than an elevation. Use only resolved floors.
    model.optJSONArray("rooms")?.let { rooms ->
        for (i in 0 until rooms.length()) {
            val room = rooms.getJSONObject(i)
            val z = room.optDouble("z", Double.NaN)
            if (!z.isFinite()) continue
            val ring = room.optJSONArray("ring")?.line(z) ?: continue
            if (ring.size < 3) continue
            var area = 0.0
            var a = ring.last()
            for (b in ring) {
                area += a.x * b.y - b.x * a.y
                a = b
            }
            if (abs(area) >= 30.0) path(ring + ring.first(), connector = false)
        }
    }
    val survey = model.optJSONObject("av")
    survey?.optJSONArray("walls")?.let { walls ->
        for (i in 0 until walls.length()) {
            val wall = walls.getJSONObject(i)
            val z = levels[wall.optDouble("level", Double.NaN)] ?: continue
            path(wall.getJSONArray("line").line(z), connector = false)
        }
    }
    survey?.optJSONArray("pillars")?.let { pillars ->
        for (i in 0 until pillars.length()) {
            val pillar = pillars.getJSONObject(i)
            val z = levels[pillar.optDouble("level", Double.NaN)] ?: continue
            val top = pillar.optDouble("top", Double.NaN)
            if (!top.isFinite() || top <= z) continue
            val ring = pillar.optJSONArray("ring")?.line(z)?.distinct() ?: continue
            if (ring.size < 3) continue
            val base = StationPoint(ring.sumOf { it.x } / ring.size, ring.sumOf { it.y } / ring.size, z)
            path(listOf(base, base.copy(z = top)), connector = false)
        }
    }
    model.optJSONArray("connectors")?.let { links ->
        for (i in 0 until links.length()) {
            val connector = links.getJSONObject(i)
            if (connector.optString("kind") == "elevator") {
                val xy = connector.optJSONArray("xy") ?: continue
                val zs = connector.optJSONArray("zs") ?: continue
                if (zs.length() < 2) continue
                val heights = List(zs.length()) { zs.getDouble(it) }
                path(listOf(xy.vertex(heights.min()), xy.vertex(heights.max())), connector = true)
            } else {
                val line = connector.optJSONArray("pts")?.line() ?: continue
                if (line.any { abs(it.z) > 0.5 }) path(line, connector = true)
            }
        }
    }
}

private fun StationMeshBuilder.roofs(meshes: JSONArray, scale: Double) {
    require(scale.isFinite() && scale > 0.0)
    for (i in 0 until meshes.length()) {
        val mesh = meshes.getJSONObject(i)
        val vertices = mesh.getJSONArray("positions")
        val triangles = mesh.getJSONArray("indices")
        require(vertices.length() % 3 == 0)
        val positions = List(vertices.length() / 3) { j ->
            StationPoint(vertices.getDouble(3 * j) * scale, vertices.getDouble(3 * j + 1) * scale,
                vertices.getDouble(3 * j + 2) * scale)
        }
        exterior(positions, IntArray(triangles.length()) { triangles.getInt(it) })
    }
}
