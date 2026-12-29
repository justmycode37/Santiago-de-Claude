package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.stationIdOf
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import kotlin.math.abs
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

/**
 * Builds GeoJSON payloads for:
 * 1. The 2D flat-map (and low-RAM fallback) floor plan ([planGeoJson]), matching iOS `LevelPlan.swift`: cut ground
 *    mask, tracks, floors, platforms, rooms, stairs/escalators/ramps, and walls.
 * 2. Level signs ([signsGeoJson]): island platform badges, tappable individual platform numbers (with `stationId`,
 *    `lat`, `lng`, `name`, `ref` matching `MapSurface.select`), sectors, passages, exits, and shops.
 */
internal object LevelPlanBuilder {
    const val EMPTY_COLLECTION = """{"type":"FeatureCollection","features":[]}"""

    fun planGeoJson(
        floor: LevelFloor,
        model: Station3D.Model,
        solid: StationSolid,
    ): String {
        val features = JSONArray()
        val levelId = floor.id

        fun pt(p: XY): JSONArray {
            val (lat, lon) = model.toLatLng(p)
            return JSONArray().put(roundCoord(lon)).put(roundCoord(lat))
        }

        fun closedRing(ring: List<XY>): JSONArray? {
            if (ring.size < 3) return null
            val arr = JSONArray()
            for (p in ring) arr.put(pt(p))
            arr.put(pt(ring[0]))
            return arr
        }

        fun addPoly(outer: List<XY>, holes: List<List<XY>>, kind: String) {
            val rings = JSONArray()
            rings.put(closedRing(outer) ?: return)
            for (h in holes) closedRing(h)?.let(rings::put)
            features.put(
                JSONObject()
                    .put("type", "Feature")
                    .put("geometry", JSONObject().put("type", "Polygon").put("coordinates", rings))
                    .put("properties", JSONObject().put("kind", kind)),
            )
        }

        fun addLine(line: List<XY>, kind: String) {
            if (line.size < 2) return
            val coords = JSONArray()
            for (p in line) coords.put(pt(p))
            features.put(
                JSONObject()
                    .put("type", "Feature")
                    .put("geometry", JSONObject().put("type", "LineString").put("coordinates", coords))
                    .put("properties", JSONObject().put("kind", kind)),
            )
        }

        // 1. Ground cut outline (masks the base map underneath the opened level).
        for (ring in floor.field.outlineRings) {
            addPoly(ring, emptyList(), if (floor.underground) "pit" else "ground")
        }

        // 2. Floor slabs & AV fills.
        for (slab in solid.slabs) {
            if (abs(slab.level - levelId) > 0.05 || slab.rings.isEmpty()) continue
            val outer = slab.rings[0]
            val holes = if (slab.rings.size > 1) slab.rings.subList(1, slab.rings.size) else emptyList()
            addPoly(outer, holes, "floor")
        }
        solid.av?.fills?.forEach { fill ->
            if (abs(fill.level - levelId) < 0.05) addPoly(fill.ring, emptyList(), "floor")
        }

        // 3. Platforms.
        for (area in model.areas) {
            if (abs(area.level - levelId) > 0.05 || area.kind != Station3D.AreaKind.PLATFORM) continue
            addPoly(area.ring, area.holes, "platform")
        }

        // 4. Rooms.
        for (room in solid.rooms) {
            if (abs(room.level - levelId) > 0.05) continue
            addPoly(room.ring, emptyList(), "room")
        }

        // 5. Tracks.
        for (track in LevelFloorMesh.collectTracks(levelId, floor.z, model, solid)) {
            addLine(track, "track")
        }

        // 6. Connectors (stairs, escalators, ramps, lifts).
        val hasSolidConn = solid.connectors.isNotEmpty()
        if (hasSolidConn) {
            for (c in solid.connectors) {
                if (c.levels.none { abs(it - levelId) < 0.05 }) continue
                if (c.kind == "lift" || c.kind == "elevator") {
                    val p = c.xy ?: continue
                    val r = 1.2
                    addPoly(
                        listOf(XY(p.x - r, p.y - r), XY(p.x + r, p.y - r), XY(p.x + r, p.y + r), XY(p.x - r, p.y + r)),
                        emptyList(),
                        "lift",
                    )
                } else if (c.pts.size >= 2) {
                    val kind = if (c.kind == "escalator") "escalator" else if (c.kind == "ramp") "ramp" else "stairs"
                    addLine(c.pts.map { XY(it.x, it.y) }, kind)
                }
            }
        } else {
            for (c in model.connectors) {
                if (c.kind == "elevator" || c.kind == "lift") {
                    if (c.levels.none { abs(it - levelId) < 0.05 }) continue
                    val p = c.xy ?: continue
                    val r = 1.2
                    addPoly(
                        listOf(XY(p.x - r, p.y - r), XY(p.x + r, p.y - r), XY(p.x + r, p.y + r), XY(p.x - r, p.y + r)),
                        emptyList(),
                        "lift",
                    )
                } else if (c.line.size >= 2 && c.line.any { abs(it.level - levelId) < 0.35 }) {
                    val kind = if (c.kind == "escalator") "escalator" else if (c.kind == "ramp") "ramp" else "stairs"
                    addLine(c.line.map { it.xy }, kind)
                }
            }
        }

        // 7. Walls.
        for (wall in solid.walls) {
            if (abs(wall.level - levelId) > 0.05 || wall.kind != "wall") continue
            addLine(wall.line, "wall")
        }
        solid.av?.walls?.forEach { avWall ->
            if (abs(avWall.level - levelId) < 0.05) addLine(avWall.line, "wall")
        }

        return JSONObject().put("type", "FeatureCollection").put("features", features).toString()
    }

    /**
     * GeoJSON for `santiago-level-signs`. Platform and island badges carry `stationId`, `name`, `ref`, `lat`, `lng` (in
     * E7 degrees) so `MapSurface.select` opens departures on tap with zero extra plumbing.
     *
     * [hiddenPlatformRefs] suppresses platform badges already shown by an active journey's board sign.
     */
    fun signsGeoJson(
        stationName: String,
        primaryUic: String,
        signs: List<LevelSign>,
        hiddenPlatformRefs: Set<String> = emptySet(),
    ): String {
        if (signs.isEmpty()) return EMPTY_COLLECTION
        val features = JSONArray()
        for (sign in signs) {
            if (sign.kind == LevelSignKind.PLATFORM && sign.ref in hiddenPlatformRefs) continue
            val kindId =
                if (sign.kind == LevelSignKind.PLATFORM && sign.minZoom < 17.5) "platform-solo" else sign.kind.id
            val props = JSONObject().put("kind", kindId).put("text", sign.text).put("minZoom", sign.minZoom)
            if (sign.maxZoom != null) props.put("maxZoom", sign.maxZoom)
            if (sign.kind == LevelSignKind.PLATFORM || sign.kind == LevelSignKind.ISLAND) {
                val uic = sign.uic.ifEmpty { primaryUic }
                val stationId = uicToStationId(uic)
                if (stationId.isNotEmpty()) {
                    props
                        .put("stationId", stationId)
                        .put("name", stationName)
                        .put("ref", sign.ref)
                        .put("lat", (sign.lat * 1e7).roundToLong())
                        .put("lng", (sign.lon * 1e7).roundToLong())
                }
            }
            features.put(
                JSONObject()
                    .put("type", "Feature")
                    .put(
                        "geometry",
                        JSONObject()
                            .put("type", "Point")
                            .put("coordinates", JSONArray().put(roundCoord(sign.lon)).put(roundCoord(sign.lat))),
                    )
                    .put("properties", props),
            )
        }
        return JSONObject().put("type", "FeatureCollection").put("features", features).toString()
    }

    /**
     * Formats a 7-digit Swiss UIC (`8507000`) into the engine's canonical parent station id
     * (`st:Parentch:1:sloid:7000`).
     */
    internal fun uicToStationId(uic: String): String {
        val clean = uic.trim()
        if (clean.startsWith("st:")) return clean
        return stationIdOf(clean) ?: clean
    }

    private fun roundCoord(v: Double): Double = (v * 1e6).roundToLong() / 1e6
}
