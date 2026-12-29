package app.omniroute.santiago.map

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.terrain.DemTile
import app.omniroute.santiago.terrain.EARTH_CIRCUMFERENCE
import app.omniroute.santiago.terrain.Mercator
import app.omniroute.santiago.terrain.TerrainDecode
import app.omniroute.santiago.terrain.TerrainLayer
import app.omniroute.santiago.terrain.TileKey
import app.omniroute.santiago.terrain.TileMath
import app.omniroute.santiago.terrain.TileXY
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.HillMap
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.decodeLL
import org.maplibre.android.tile.TileOperation
import org.maplibre.geojson.Feature
import org.maplibre.geojson.LineString
import org.maplibre.geojson.MultiLineString
import org.maplibre.geojson.Point

/**
 * Only the 3D viewer sees the original Terrarium pixels. Keep up to 4 MiB of its recent compressed tiles in memory,
 * including on devices where the picture itself uses a smaller grid.
 */
internal object HillLand {
    private val tiles = linkedMapOf<TileXY, ByteArray>()
    private var size = 0

    @Synchronized
    fun remember(key: TileKey, bytes: ByteArray) {
        if (
            key.layer != TerrainLayer.ELEVATION ||
                key.tile.z != key.layer.maxZoom ||
                bytes.size !in 1..key.layer.maxBytes
        )
            return
        size -= tiles.remove(key.tile)?.size ?: 0
        tiles[key.tile] = bytes
        size += bytes.size
        while (size > 4 * 1024 * 1024 || tiles.size > 32) size -= tiles.remove(tiles.keys.first())!!.size
    }

    @Synchronized fun get(tile: TileXY): ByteArray? = tiles[tile]

    @Synchronized
    fun clear() {
        tiles.clear()
        size = 0
    }
}

/** The walk's start must be inside one fully parsed street tile, with more than 42 metres to spare on every side. */
internal fun hillStreetTile(p: LL): TileXY? {
    val x = Mercator.x01(p.lon)
    val y = Mercator.y01(p.lat)
    val margin = 43.0 * Mercator.stretch(p.lat) / EARTH_CIRCUMFERENCE
    val tile = TileMath.tile(x, y, 14)
    return tile.takeIf {
        TileMath.tile(x - margin, y - margin, 14) == tile && TileMath.tile(x + margin, y + margin, 14) == tile
    }
}

/** Do not let the renderer's clamping turn an unknown height into a measurement. */
internal fun DemTile.hillHeight(p: LL): Double? {
    if (size != 512 || tile.z != TerrainLayer.ELEVATION.maxZoom) return null
    val n = 1 shl tile.z
    val u = Mercator.x01(p.lon) * n - tile.x
    val v = Mercator.y01(p.lat) * n - tile.y
    val edge = 0.5 / size
    if (u < edge || v < edge || u >= 1 - edge || v >= 1 - edge) return null
    return sample(u, v)
}

internal fun hillStreets(features: List<Feature>): List<HillMap.Street>? {
    val streets = mutableListOf<HillMap.Street>()
    for (f in features) {
        val lines =
            when (val geometry = f.geometry()) {
                is LineString -> listOf(geometry.coordinates())
                is MultiLineString -> geometry.coordinates()
                else -> continue
            }
        val kind = f.getStringProperty("class")?.takeIf { it.isNotBlank() } ?: return null
        if (kind == "rail" || kind == "transit") continue
        val layer = f.getStringProperty("layer")
        val separated =
            !f.getStringProperty("brunnel").isNullOrEmpty() ||
                f.getStringProperty("subclass") == "steps" ||
                (layer != null && layer.toDoubleOrNull() != 0.0)
        for (line in lines) {
            if (line.size < 2) return null
            var a = line.first().ll()
            for (i in 1 until line.size) {
                val b = line[i].ll()
                if (a != b) streets.add(HillMap.Street(a, b, separated))
                a = b
            }
        }
    }
    return streets.ifEmpty { null }
}

private fun Point.ll() = LL(latitude(), longitude())

/** One per map surface. Only detached GeoJSON and tile bytes reach the worker in FollowSheet. */
internal class HillSnapshot {
    private val parsed = linkedSetOf<TileXY>()
    private var geometry: String? = null
    private var origin: LL? = null
    private var needed: TileXY? = null
    var map by mutableStateOf<HillMap?>(null)
        private set

    fun clear() {
        parsed.clear()
        follow(null)
    }

    fun tile(op: TileOperation, x: Int, y: Int, z: Int, wrap: Int, overscaled: Int, source: String) {
        if (source != BASE || wrap != 0 || z != 14 || overscaled < 16) return
        val id = TileXY(z, x, y)
        when (op) {
            TileOperation.EndParse -> {
                parsed.add(id)
                if (parsed.size > 32) parsed.remove(parsed.first())
            }
            TileOperation.Error,
            TileOperation.Cancelled,
            TileOperation.StartParse -> {
                parsed.remove(id)
                if (needed == id) map = null
            }
            else -> Unit
        }
    }

    val waiting: Boolean
        get() {
            val tile = needed ?: return false
            return map == null && tile in parsed && HillLand.get(tile.parent(TerrainLayer.ELEVATION.maxZoom)) != null
        }

    fun follow(state: FollowState?) {
        val next =
            state
                ?.takeIf { it.gps && it.walk?.atHillStart == true && !it.rerouting && !it.offRoute && !it.arrived }
                ?.let { it.journey.legsList.getOrNull(it.legIndex)?.walk?.geometry }
        if (geometry == next) return
        geometry = next
        origin = next?.let { decodeLL(it).firstOrNull() }
        needed = origin?.let(::hillStreetTile)
        map = null
    }

    fun ready(zoom: Double, visible: (LL) -> Boolean, read: () -> List<Feature>) {
        val p = origin ?: return
        if (map != null || zoom < 16) return
        val tile = needed ?: return
        if (tile !in parsed) return
        val dem = tile.parent(TerrainLayer.ELEVATION.maxZoom)
        val bytes = HillLand.get(dem) ?: return
        if (!visible(p)) return
        val features = read()
        if (features.isEmpty()) {
            parsed.remove(tile)
            return
        }
        val land by lazy { TerrainDecode.elevation(TileKey(TerrainLayer.ELEVATION, dem), bytes, 512) }
        map = HillMap(height = { land.hillHeight(it) }, streets = { if (it == p) hillStreets(features) else null })
    }

    companion object {
        const val BASE = "base_v1.0.0"
    }
}
