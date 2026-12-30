package app.omniroute.santiago.search

import app.omniroute.santiago.inSwitzerland
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import org.json.JSONArray
import org.json.JSONObject

internal fun searchFlow(event: String, input: Any): Any? = searchIntent("flow", JSONObject().put(event, input))

internal fun searchPlan(text: String, category: Boolean = false) =
    searchFlow("begin", JSONObject().put("text", text).put("category", category).put("pane", true)) as? JSONObject

/** A dismissed field still owns its busy indicator until a newer request takes it over. */
internal fun searchResponse(ticket: Long, current: Long, scope: List<Any?>, active: List<Any?>): JSONObject? =
    searchFlow(
        "response",
        JSONObject()
            .put("ticket", ticket)
            .put("current", current)
            .put("scope", JSONArray(scope.map { it?.toString() }).toString())
            .put(
                "active",
                active.takeIf { it.first() != null }?.let { JSONArray(it.map { v -> v?.toString() }).toString() },
            ),
    )
        as? JSONObject

internal fun searchChoice(
    start: Boolean,
    assigning: Boolean,
    first: Boolean,
    place: Boolean,
    places: Int = 0,
    saved: Boolean = false,
    recent: Boolean = false,
    waiting: Boolean = false,
    category: Boolean = false,
    labelled: Boolean = false,
    tap: Boolean = false,
    direct: Boolean = false,
): JSONObject? =
    searchFlow(
        "select",
        JSONObject()
            .put("pane", true)
            .put("field", if (start) "from" else "to")
            .put("assigning", assigning)
            .put("first", first)
            .put("place", place)
            .put("places", places)
            .put("saved", saved)
            .put("recent", recent)
            .put("waiting", waiting)
            .put("category", category)
            .put("labelled", labelled)
            .put("tap", tap)
            .put("direct", direct),
    )
        as? JSONObject

private fun Coord.point() = JSONArray().put(lon).put(lat)

/** Match the visible map. Only destination queries are relative to a manually selected start. */
internal fun searchOrigin(
    center: Coord,
    bounds: BBox?,
    gps: Coord?,
    origin: Place?,
    pickingDestination: Boolean,
): Coord {
    val view = bounds?.let {
        JSONArray().put(it.southWest.lon).put(it.southWest.lat).put(it.northEast.lon).put(it.northEast.lat)
    }
    val input =
        JSONObject()
            .put("center", center.point())
            .put("view", view)
            .put("gps", gps?.takeIf { it.inSwitzerland() }?.point())
            .put("start", origin?.takeIf { it.hasPos() }?.pos?.point())
            .put("destination", pickingDestination)
    val point = (searchFlow("origin", input) as? JSONObject)?.getJSONArray("point") ?: return center
    return coord(point.getDouble(1), point.getDouble(0))
}

/** Narrow ordinary suggestions during debounce, dropping old category and network status. */
internal fun SearchResults.narrowed(text: String, area: BBox?): SearchResults? {
    if (category != null || text.isBlank()) return null
    val candidates = items.filter { area == null || area.holds(it) }
    val input =
        JSONObject()
            .put("text", text)
            .put("previous", "")
            .put("names", JSONArray(candidates.map { it.name + " " + it.detail }))
    val indices = (searchIntent("narrow", input) as? JSONObject)?.getJSONArray("keep") ?: return null
    val kept = List(indices.length()) { candidates[indices.getInt(it)] }
    return kept.takeIf { it.isNotEmpty() }?.let { SearchResults(it) }
}
