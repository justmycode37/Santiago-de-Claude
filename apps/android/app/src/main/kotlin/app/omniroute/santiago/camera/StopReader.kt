package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Platforms
import java.io.Closeable
import kante.v1.Mode
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal enum class StopEvidence {
    SIGN,
    NEARBY,
    CONFLICT,
    UNCERTAIN,
}

internal data class StopReading(
    val place: Place,
    val evidence: StopEvidence,
    val box: ViewBox?,
    val edges: List<StopEdge>,
    val signEdge: StopEdge?,
    val side: RoadSide?,
    val alternatives: List<Place>,
    val credit: PhotoCredit? = null,
    val visuallySimilar: Boolean = false,
)

/** Keep original spelling and the row order for the indoor sign parser. Never translate camera text. */
internal fun stationSignText(readings: List<Reading>): String {
    val rows = mutableListOf<MutableList<Reading>>()
    for (item in readings.sortedBy { it.box.y }) {
        if (item.score < .7f || item.text.none(Char::isLetterOrDigit)) continue
        val row = rows.firstOrNull { group ->
            val box = group.first().box
            abs(box.y - item.box.y) <= .35f * max(box.height, item.box.height)
        }
        if (row == null) rows.add(mutableListOf(item)) else row.add(item)
    }
    return rows
        .joinToString("\n") { row ->
            row.sortedBy { it.box.left }.joinToString(" ") { it.text.trim() }
        }
        .take(512)
}

/**
 * Which stop a sign names. Camera text remains local: it is matched on the phone with the stops bundled with the APK.
 */
internal class StopReader(val platforms: Platforms, private val references: StopReferences? = null) : Closeable {
    /** What the shared rules were told of the stops around. */
    private class Around(val accuracy: Float?, val reach: Double, val stops: List<Place>, val board: DepartureBoard?)

    private val sight = Sight()
    private var told: Around? = null
    private var knowsCountry = false
    private var countryChoices = emptyList<Place>()

    fun clearSigns() {
        countryChoices = emptyList()
        sight.ask("clearSigns")
    }

    /** [aspect]: the picture's width by its height. */
    fun scan(
        text: List<Reading>,
        aspect: Float,
        fix: CameraFix?,
        heading: Float?,
        board: DepartureBoard?,
        wanted: String? = null,
        still: Boolean = false,
        atMs: Long = System.nanoTime() / 1_000_000L,
    ): StopReading? {
        val origin = fix?.position
        val all = if (origin != null) platforms.stops("", origin, 48) else emptyList()
        val nearby = all.filter { it.distM <= 500 }
        val said = if (text.isEmpty()) null else read(text, aspect, fix, all, board)
        val far = said?.optJSONObject("elsewhere")
        val hit = said?.optJSONObject("stop")
        fun placeOf(h: JSONObject): Place {
            val index = h.getInt("stop")
            return if (origin == null) platforms.stopAt(index) else all[index]
        }
        val named =
            if (far != null)
                platforms.stopAt(far.getJSONObject("hit").getInt("stop"), far.getDouble("distance").roundToInt())
            else hit?.let(::placeOf)
        var sure = said?.getBoolean("sure") == true
        var others = emptyList<Place>()
        if (origin != null) countryChoices = emptyList()
        if (said != null) {
            val found = mutableMapOf<String, Place>()
            fun identify(h: JSONObject): JSONObject {
                val stop = placeOf(h)
                found[stop.id] = stop
                return JSONObject().put("id", stop.id).put("score", h.getDouble("score"))
            }
            val frame =
                JSONObject()
                    .put("at", atMs / 1000.0)
                    .put("still", still)
                    .put("name", hit?.let(::identify))
                    .put("others", JSONArray(said.getJSONArray("others").each { identify(getJSONObject(it)) }))
                    .put("sure", sure)
                    .put("conflict", far != null)
                    .put("edge", said.optJSONObject("edge"))
            if (origin == null) frame.put("earlier", JSONArray(countryChoices.map { it.id }))
            val history = sight.ask("accumulate", frame) ?: return null
            if (history.getBoolean("stale")) return null
            // A weak re-read can retain a recently confirmed local name. Without GPS we still require
            // the current frame to identify the stop uniquely, and never borrow another frame's box or edge.
            if (origin != null && hit != null && far == null) {
                sure = history.getJSONArray("updates").getJSONObject(0).getJSONObject("read").getBoolean("sure")
            }
            history.optJSONArray("candidates")?.let { ids ->
                val byId = countryChoices.associateBy { it.id } + found
                countryChoices = ids.each { byId.getValue(getString(it)) }
                others = countryChoices
            }
        }
        val chosen = named?.takeIf { far != null || sure || origin == null }
        val target = wanted?.let { platforms.stop(it) }
        val place = chosen ?: target ?: nearby.firstOrNull() ?: others.firstOrNull() ?: return null
        val evidence =
            when {
                far != null -> StopEvidence.CONFLICT
                chosen != null -> if (sure) StopEvidence.SIGN else StopEvidence.UNCERTAIN
                nearby.any { it.id == place.id } -> StopEvidence.NEARBY
                else -> StopEvidence.UNCERTAIN
            }
        val plate = if (chosen == null) null else said?.optJSONArray("plate")?.box()
        val edges = platforms.stopEdges(place)
        val edge = said?.optJSONObject("edge")?.takeIf { evidence == StopEvidence.SIGN && !it.getBoolean("maybe") }
        val seen = edge?.let { edges[it.getInt("edge")] }
        val mode = place.modesList.firstOrNull() ?: Mode.MODE_UNSPECIFIED
        val side =
            if (still || evidence == StopEvidence.CONFLICT) null else roadSide(mode, edges, fix, heading, seen, sight)
        val alternatives =
            (listOfNotNull(named) + nearby + others).distinctBy { it.id }.filter { it.id != place.id }.take(5)
        val photos =
            if (evidence == StopEvidence.SIGN) runCatching { references?.photos(place) }.getOrNull().orEmpty()
            else emptyList()
        val credit = (photos.firstOrNull { it.credit.localThumbnail != null } ?: photos.firstOrNull())?.credit
        return StopReading(place, evidence, plate, edges, seen, side, alternatives, credit)
    }

    /** What the shared rules make of the text (docs/ar-matching.md, "sign"). [all]: the stops around, nearest first. */
    private fun read(
        text: List<Reading>,
        aspect: Float,
        fix: CameraFix?,
        all: List<Place>,
        board: DepartureBoard?,
    ): JSONObject? {
        if (!Rules.isThere) return null
        if (fix != null && !tellStops(all, fix.accuracy, board)) return null
        if (!knowsCountry) tellCountry()
        val position = fix?.position?.let { JSONArray().put(it.lon).put(it.lat) } ?: JSONObject.NULL
        val question = JSONObject().put("texts", text.json()).put("aspect", aspect.toDouble()).put("position", position)
        return sight.ask("sign", question)
    }

    private fun tellCountry() {
        val names = JSONArray()
        val at = JSONArray()
        platforms.eachStop { name, lon, lat ->
            names.put(name)
            at.put(lon).put(lat)
        }
        sight.ask("country", JSONObject().put("names", names).put("at", at))
        knowsCountry = true
    }

    /** Only when the stops around or their departures have changed. False: nobody answers. */
    private fun tellStops(all: List<Place>, accuracy: Float?, board: DepartureBoard?): Boolean {
        val old = told
        val reach =
            old?.reach?.takeIf { old.accuracy == accuracy }
                // (not known: as far as a stop can be at all)
                ?: sight.ask("reach", JSONObject().put("accuracy", accuracy?.toDouble() ?: 1e6))?.getDouble("metres")
                ?: return false
        val stops = all.filter { it.distM <= reach }.take(40)
        val live = board?.takeIf { it.complete && stops.any { stop -> stop.id == it.stationId } }
        if (old != null && old.board === live && old.stops.isStill(stops)) {
            told = Around(accuracy, reach, old.stops, live)
            return true
        }
        val question = JSONArray()
        for (stop in stops) question.put(about(stop, live?.takeIf { it.stationId == stop.id }))
        sight.ask("stops", JSONObject().put("stops", question)) ?: return false
        told = Around(accuracy, reach, stops, live)
        return true
    }

    private fun List<Place>.isStill(now: List<Place>) =
        size == now.size && indices.all { this[it].id == now[it].id && abs(this[it].distM - now[it].distM) <= 10 }

    private fun about(stop: Place, board: DepartureBoard?): JSONObject {
        val edges = platforms.edges(stop.id)
        val services = JSONArray()
        fun add(edge: Int?, lines: List<String>, destinations: List<String>) {
            services.put(
                JSONObject()
                    .put("edge", edge ?: JSONObject.NULL)
                    .put("lines", JSONArray(lines))
                    .put("destinations", JSONArray(destinations)),
            )
        }
        for (it in runCatching { references?.services(stop) }.getOrNull().orEmpty()) add(
            it.edge,
            it.lines,
            it.destinations,
        )
        if (board != null) {
            val posts = platforms.stopEdges(stop)
            for (run in board.runs) {
                if (!run.pickup) continue
                add(posts.departure(run)?.let(posts::indexOf), listOf(run.line.name), listOf(run.headsign))
            }
        }
        return JSONObject()
            .put("name", stop.name)
            .put("distance", stop.distM)
            .put("edges", JSONArray(edges.map(platforms::ref)))
            .put("services", services)
    }

    /** What the library keeps for it is freed. It can be used again. */
    override fun close() {
        told = null
        knowsCountry = false
        countryChoices = emptyList()
        sight.close()
    }
}
