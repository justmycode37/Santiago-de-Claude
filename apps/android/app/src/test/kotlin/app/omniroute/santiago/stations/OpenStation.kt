package app.omniroute.santiago.stations

import org.json.JSONArray
import org.json.JSONObject

private fun <T> List<T>.rows(row: JSONObject.(T) -> Unit) = JSONArray(map { JSONObject().apply { row(it) } })

private fun XY.pair() = JSONArray(listOf(x, y))

private fun JSONObject.closed(c: Station3D.Closure?) {
    c?.let { put("closed", JSONObject().put("from", it.from).put("until", it.until).put("note", it.note)) }
}

/**
 * The made-up station as a test has changed it, published and read as every other one is: its names, floors, stops and
 * ways in are this model's, and the rest is what [change] makes of the data script.
 */
internal fun Station3D.Model.open(solid: String? = null, change: JSONObject.() -> Unit = {}): Station3D.Model {
    val script = StationScript.payload(StationFixture.SCRIPT).put("key", key).put("name", name)
    script.put(
        "levels",
        levels.rows { put("id", it.id).put("z", it.z).put("name", it.name).put("sh", it.sh) },
    )
    script.put(
        "stops",
        stops.rows {
            put("uic", it.uic).put("ref", it.ref).put("mode", it.mode).put("name", it.name).put("level", it.level)
            put("xy", it.xy.pair()).put("node", it.node).put("nodes", JSONArray(it.nodes)).put("note", it.note)
            put("at", it.at?.pair()).closed(it.closed)
        },
    )
    script.put(
        "entrances",
        entrances.rows {
            put("name", it.name).put("level", it.level).put("xy", it.xy.pair()).put("node", it.node).closed(it.closed)
        },
    )
    return StationScript.model(script.apply(change).toString(), key, solid)
}

/**
 * Stands in for the engine in the tests of the screen: it does at once what it is told, and says so. How the engine
 * really goes about it is tested there (viewer/tests.rs).
 */
internal fun StationViewState.withEngine() = apply {
    val shows = JSONObject("""{"ready":true,"all":false,"playing":false,"eye":false,"hasBuildings":true}""")
    fun look(vararg at: Pair<String, Any?>) {
        for (part in listOf("step", "floor", "train")) shows.remove(part)
        shows.put("all", false)
        for ((part, what) in at) shows.put(part, what)
    }
    attach { channel, message ->
        val told = JSONObject(message)
        if (channel == "station.way") {
            shows.put("way", told.getJSONObject("way").getInt("n"))
            look()
        }
        if (channel == "station.do")
            when (val what = told.getJSONObject("do").get("what")) {
                "whole" -> look()
                "station" -> look("all" to true)
                "play" -> shows.put("playing", true)
                "pause" -> shows.put("playing", false)
                is JSONObject ->
                    if (what.has("eye")) shows.put("eye", what.get("eye"))
                    else if (!what.has("stride")) what.keys().next().let { look(it to what.get(it)) }
            }
        told(shows.toString())
    }
}
