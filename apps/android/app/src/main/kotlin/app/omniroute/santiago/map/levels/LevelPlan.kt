package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.stationIdOf
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.XY
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

/**
 * GeoJSON for the map's own layers: a floor as a plan, for the flat map and phones that draw no levels, and its signs.
 * What is on them the shared rules say.
 */
internal object LevelPlanBuilder {
    const val EMPTY_COLLECTION = """{"type":"FeatureCollection","features":[]}"""

    /** [plan]: a floor's `plan` of the rules, its outlines in local metres. */
    fun planGeoJson(plan: JSONObject, underground: Boolean, model: Station3D.Model): String {
        val features = ArrayList<JSONObject>()
        fun line(points: JSONArray, isRing: Boolean): JSONArray {
            val out = JSONArray()
            points.lists { out.put(model.place(it.xy())) }
            if (isRing && out.length() > 0) out.put(out.get(0))
            return out
        }
        fun area(rings: List<JSONArray>, kind: String) {
            features.add(feature("Polygon", JSONArray(rings.map { line(it, isRing = true) }), kind))
        }
        fun along(points: JSONArray, kind: String) {
            features.add(feature("LineString", line(points, isRing = false), kind))
        }
        plan.getJSONArray("ground").lists { area(it.lists(), if (underground) "pit" else "ground") }
        for (slab in plan.getJSONArray("floors").objects()) {
            area(slab.getJSONArray("rings").lists(), if (slab.getBoolean("platform")) "platform" else "floor")
        }
        plan.getJSONArray("rooms").lists { area(listOf(it), "room") }
        plan.getJSONArray("tracks").lists { along(it, "track") }
        for (flight in plan.getJSONArray("stairs").objects()) {
            val kind = flight.getString("kind").takeIf { it == "escalator" || it == "ramp" } ?: "stairs"
            area(listOf(flight.getJSONArray("ring")), kind)
        }
        plan.getJSONArray("lifts").lists { area(listOf(it), "lift") }
        plan.getJSONArray("walls").lists { along(it, "wall") }
        return collection(features)
    }

    /**
     * Platforms and islands carry `stationId`, `name`, `ref`, `lat`, `lng` (E7 degrees), so that a tap opens their
     * departures (`MapSurface.select`). [hidden]: platforms a journey's own sign stands at already.
     */
    fun signsGeoJson(scene: LevelScene, floor: LevelFloor, language: String, hidden: Set<String> = emptySet()): String {
        val features = ArrayList<JSONObject>()
        for (sign in floor.signs) {
            if (sign.text.isEmpty() || (sign.isPlatform && sign.text in hidden)) continue
            val at = scene.model.place(sign.xy)
            val it = feature("Point", at, layerOf(sign))
            val props = it.getJSONObject("properties").put("text", sign.said(language))
            val stationId = sign.stop?.let(::stationIdOf)
            if (stationId != null) {
                props
                    .put("stationId", stationId)
                    .put("name", scene.name)
                    .put("ref", sign.text.substringBefore('/'))
                    .put("lat", (at.getDouble(1) * 1e7).roundToLong())
                    .put("lng", (at.getDouble(0) * 1e7).roundToLong())
            }
            features.add(it)
        }
        return collection(features)
    }

    /** Which of the map's layers (`level-sign-…`) a sign is in. */
    fun layerOf(sign: LevelSign): String =
        when (sign.kind) {
            // (one that is not half of an island is there from afar as well)
            "platform" -> if (sign.fromZoom < ISLANDS_END) "platform-solo" else "platform"
            "passage" -> "place"
            "exit",
            "up" -> "exit"
            "island",
            "sector",
            "shop" -> sign.kind
            else -> "service"
        }

    /** Of each layer of signs, the zooms it is read at. */
    fun zooms(signs: List<LevelSign>): Map<String, Pair<Double, Double?>> =
        signs.groupBy(::layerOf).mapValues { (_, of) -> of.minOf { it.fromZoom } to of.first().toZoom }

    private const val ISLANDS_END = 18.0

    private fun feature(type: String, coordinates: JSONArray, kind: String) =
        JSONObject()
            .put("type", "Feature")
            .put("geometry", JSONObject().put("type", type).put("coordinates", coordinates))
            .put("properties", JSONObject().put("kind", kind))

    private fun collection(features: List<JSONObject>) =
        JSONObject().put("type", "FeatureCollection").put("features", JSONArray(features)).toString()

    private fun Station3D.Model.place(p: XY): JSONArray {
        val (lat, lon) = toLatLng(p)
        return JSONArray().put(round(lon)).put(round(lat))
    }

    private fun round(v: Double): Double = (v * 1e7).roundToLong() / 1e7
}

internal fun JSONArray.xy() = XY(getDouble(0), getDouble(1))

internal fun JSONArray.objects() = List(length()) { getJSONObject(it) }

internal fun JSONArray.lists() = List(length()) { getJSONArray(it) }

internal inline fun JSONArray.lists(each: (JSONArray) -> Unit) {
    for (i in 0 until length()) each(getJSONArray(i))
}
