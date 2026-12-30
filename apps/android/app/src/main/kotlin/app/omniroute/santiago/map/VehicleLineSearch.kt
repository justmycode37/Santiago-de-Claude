package app.omniroute.santiago.map

import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.searchIntent
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlin.coroutines.coroutineContext
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private fun lineRules(event: String, arg: Any) = searchIntent("lines", JSONObject().put(event, arg))

private fun Line.row() =
    JSONObject().put("key", explorerKey).put("mode", modeValue).put("category", category).put("name", name)

private fun Coord.point() = JSONArray().put(lon).put(lat)

internal data class VehicleLineQuery(val mode: Mode?, val category: String, val number: String) {
    fun json() =
        JSONObject().put("mode", mode?.name?.removePrefix("MODE_")?.lowercase()).put("cat", category).put("num", number)

    fun matches(line: Line): Boolean =
        lineRules("matches", JSONObject().put("q", json()).put("row", line.row())) == true
}

/** A bare postcode or a street with a house number never requests a vehicle window. */
internal fun vehicleLineQuery(input: String): VehicleLineQuery? {
    val q = lineRules("parse", input) as? JSONObject ?: return null
    val mode = if (q.isNull("mode")) null else Mode.valueOf("MODE_" + q.getString("mode").uppercase())
    return VehicleLineQuery(mode, q.getString("cat"), q.getString("num"))
}

internal data class NearbyLine(
    val line: Line,
    val vehicles: List<Vehicle>,
    val headsigns: List<String>,
    val metres: Int,
)

internal fun nearbyLines(query: VehicleLineQuery, vehicles: List<Vehicle>, center: Coord): List<NearbyLine> {
    val rows = JSONArray()
    for (v in vehicles) {
        val at = v.location
        rows.put(
            if (at == null || v.tripId.isBlank() || !v.hasLine()) JSONObject()
            else
                v.line
                    .row()
                    .put("point", at.point())
                    .put("trip", v.tripId)
                    .put("date", v.serviceDate)
                    .put("sign", v.headsign),
        )
    }
    val input = JSONObject().put("q", query.json()).put("from", center.point()).put("rows", rows)
    val groups = lineRules("groups", input) as? JSONArray ?: return emptyList()
    return List(groups.length()) { i ->
        val group = groups.getJSONObject(i)
        val indices = group.getJSONArray("indices")
        val peers = List(indices.length()) { vehicles[indices.getInt(it)] }
        val signs = group.getJSONArray("headsigns")
        NearbyLine(
            peers.first().line,
            peers,
            List(signs.length()) { signs.getString(it) },
            (group.getDouble("nearestKm") * 1000).roundToInt(),
        )
    }
}

private fun JSONArray.box(): BBox {
    fun rounded(index: Int) = (getDouble(index) * 100).roundToInt() / 100.0
    return BBox.newBuilder()
        .setSouthWest(coord(rounded(1), rounded(0)))
        .setNorthEast(coord(rounded(3), rounded(2)))
        .build()
}

internal class VehicleLinePlan(point: Coord) {
    val boxes: List<BBox>
    val delayMs: Long
    val cacheMs: Long

    init {
        val plan = lineRules("windows", point.point()) as JSONObject
        val bounds = plan.getJSONArray("boxes")
        boxes = List(bounds.length()) { bounds.getJSONArray(it).box() }
        delayMs = plan.getLong("delay")
        cacheMs = plan.getLong("cache")
    }
}

internal fun lineSearchBox(point: Coord, regional: Boolean = false) =
    VehicleLinePlan(point).boxes[if (regional) 1 else 0]

internal data class VehicleLineResult(val rows: List<NearbyLine>, val box: BBox, val engineTime: Int)

/** Session-local cache, shared by successive queries while a search field stays open. */
internal class VehicleLineLookup(
    private val now: () -> Long = EngineClock::elapsedMs,
    private val request: suspend (BBox) -> VehiclesResponse,
) {
    private data class Entry(val received: Long, val response: VehiclesResponse)

    private val answers = LinkedHashMap<BBox, Entry>(4, 0.75f, true)

    suspend fun find(
        query: VehicleLineQuery,
        center: Coord,
        plan: VehicleLinePlan = VehicleLinePlan(center),
    ): VehicleLineResult {
        val boxes = plan.boxes.iterator()
        var result = search(query, center, boxes.next(), plan.cacheMs)
        while (result.rows.isEmpty() && boxes.hasNext()) {
            result = search(query, center, boxes.next(), plan.cacheMs)
        }
        return result
    }

    private suspend fun search(query: VehicleLineQuery, center: Coord, box: BBox, cacheMs: Long): VehicleLineResult {
        val received = now()
        val cached = answers[box]?.takeIf { received - it.received in 0L until cacheMs }
        val answer = cached?.response ?: request(box)
        coroutineContext.ensureActive()
        val (matches, cacheable) =
            withContext(Dispatchers.Default) {
                nearbyLines(query, answer.vehiclesList, center) to (answer.serializedSize <= 1_500_000)
            }
        if (cached == null && cacheable) {
            answers[box] = Entry(now(), answer)
            while (answers.size > 4) answers.remove(answers.keys.first())
        }
        return VehicleLineResult(matches, box, answer.t)
    }
}
