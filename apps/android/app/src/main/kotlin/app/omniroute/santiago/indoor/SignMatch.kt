package app.omniroute.santiago.indoor

import app.omniroute.santiago.indoor.IndoorFilter.Candidate
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/** Station coordinates, local departure snapshots and OCR text stay on this device. */
object SignMatch {
    data class Parse(
        val text: String,
        val words: List<String>,
        val platforms: List<String>,
        val ranges: List<Pair<Int, Int>>,
        val sectors: List<String>,
        val exit: Boolean,
        val arrows: Boolean,
        val platformWord: Boolean,
        val bare: Boolean = false,
    )

    enum class Kind {
        PLATFORM,
        DIRECTION,
        EXIT,
        PASSAGE,
        SHOP,
        AMENITY,
        PROP,
        SECTOR,
        BOARD,
    }

    /** One thing a sign says. [refs]: platforms; [name]: the place's name; [places]: how many places share it. */
    data class Observation(
        val kind: Kind,
        val candidates: List<Candidate>,
        val strength: Double,
        val refs: List<String> = emptyList(),
        val sectors: List<String> = emptyList(),
        val name: String = "",
        val places: Int = 1,
        val exitWord: Boolean = false,
        val line: String = "",
    )

    data class Match(val parsed: Parse, val observations: List<Observation>) {
        val strength: Double
            get() = observations.firstOrNull()?.strength ?: 0.0

        val candidates: List<Candidate>
            get() = observations.firstOrNull()?.candidates ?: emptyList()
    }

    /** A live departure at the station, to read departure boards. */
    data class Departure(val platform: String?, val line: String?, val to: String?)

    private fun ask(op: String, text: String, body: JSONObject.() -> Unit = {}): Any? =
        Rules.ask(RuleName.SIGN_MATCH, JSONObject().put("op", op).put("text", text).apply(body))

    fun norm(s: String?): String = ask("normal", s.orEmpty()) as String

    fun contains(text: String, name: String): Double = (ask("score", text) { put("name", name) } as Number).toDouble()

    private fun JSONObject.strings(key: String): List<String> {
        val a = optJSONArray(key) ?: return emptyList()
        return List(a.length()) { a.getString(it) }
    }

    private fun JSONObject.reading(): Parse {
        val ranges = getJSONArray("ranges")
        return Parse(
            getString("text"),
            strings("words"),
            strings("platforms"),
            List(ranges.length()) { ranges.getJSONArray(it).let { a -> a.getInt(0) to a.getInt(1) } },
            strings("sectors"),
            getBoolean("exit"),
            getBoolean("arrows"),
            getBoolean("platformWord"),
            getBoolean("bare"),
        )
    }

    fun parse(text: String): Parse = (ask("parse", text) as JSONObject).reading()

    private fun point(x: Double, y: Double, li: Int) = JSONObject().put("x", x).put("y", y).put("li", li)

    private val stations = java.util.WeakHashMap<IndoorModel, Pair<JSONArray, JSONArray>>()

    private fun station(m: IndoorModel) =
        synchronized(stations) {
            stations.getOrPut(m) {
                fun node(i: Int) = point(m.x[i], m.y[i], m.li[i])
                val landmarks = JSONArray()
                for (l in m.landmarks) landmarks.put(
                    JSONObject()
                        .put("kind", l.kind.name.lowercase())
                        .put("text", l.text)
                        .put("group", l.group)
                        .put("at", point(l.x, l.y, l.li)),
                )
                val access = JSONArray()
                for (i in m.ek.indices) if (m.ek[i] in IndoorModel.STAIRS..IndoorModel.ELEVATOR)
                    access.put(JSONArray().put(node(m.ea[i])).put(node(m.eb[i])))
                landmarks to access
            }
        }

    private fun JSONObject.observation(): Observation {
        val candidates = getJSONArray("candidates")
        return Observation(
            Kind.valueOf(getString("kind").uppercase()),
            List(candidates.length()) {
                val c = candidates.getJSONObject(it)
                Candidate(
                    c.getDouble("x"),
                    c.getDouble("y"),
                    c.getInt("li"),
                    c.getDouble("sigma"),
                    c.getDouble("w"),
                    c.getString("label"),
                )
            },
            getDouble("strength"),
            refs = strings("refs"),
            sectors = strings("sectors"),
            name = optString("name", ""),
            places = optInt("places", 1),
            exitWord = optBoolean("exitWord"),
            line = optString("line", ""),
        )
    }

    fun match(text: String, m: IndoorModel, departures: List<Departure> = emptyList()): Match {
        val (landmarks, access) = station(m)
        val result =
            ask("match", text) {
                put("landmarks", landmarks)
                put("access", access)
                val board = JSONArray()
                for (d in departures) board.put(
                    JSONObject().put("platform", d.platform).put("to", d.to).put("line", d.line),
                )
                put("departures", board)
            }
                as JSONObject
        val obs = result.getJSONArray("observations")
        return Match(
            result.getJSONObject("parsed").reading(),
            List(obs.length()) { obs.getJSONObject(it).observation() },
        )
    }

    /** Feed every observation of a match into the filter. null: there was none. */
    fun apply(filter: IndoorFilter, match: Match, at: Double): IndoorFilter.Estimate? {
        var est: IndoorFilter.Estimate? = null
        for (o in match.observations) est = filter.landmark(at, o.candidates, o.strength)
        return est
    }

    private fun compact(refs: List<String>) =
        if (refs.size > 3) "${refs.first()}–${refs.last()}" else refs.joinToString(", ")

    /**
     * What an observation says, in your language: [tr] translates the fixed English phrases (the app's `tr`); platform
     * numbers, sector letters and place names stay as the station writes them.
     */
    fun describe(o: Observation, tr: (String) -> String): String =
        when (o.kind) {
            Kind.PLATFORM ->
                (if (o.refs.size == 1) tr("On platform") + " " + o.refs[0]
                else tr("On one of the platforms") + " " + o.refs.joinToString(", ")) +
                    (if (o.sectors.isNotEmpty()) ", " + tr("sector") + " " + o.sectors.joinToString("") else "")
            Kind.DIRECTION ->
                (if (o.refs.size > 1) tr("Sign to platforms") else tr("Sign to platform")) +
                    " " +
                    compact(o.refs) +
                    ": " +
                    tr("near the way there")
            Kind.EXIT -> (if (o.exitWord) tr("Sign to exit") else tr("Exit")) + " “" + o.name + "”" + places(o, tr)
            Kind.PASSAGE -> tr("Passage") + " “" + o.name + "”" + places(o, tr)
            Kind.BOARD ->
                tr("Departure board") +
                    ": " +
                    o.line +
                    " → " +
                    o.name +
                    ", " +
                    tr("platform") +
                    " " +
                    o.refs.joinToString()
            else -> tr("Shop or service") + " “" + o.name + "”" + places(o, tr)
        }

    private fun places(o: Observation, tr: (String) -> String) =
        if (o.places > 1) " (" + o.places + " " + tr("places") + ")" else ""

    /** Every observation, or that nothing matched. */
    fun explain(m: Match, tr: (String) -> String): String =
        if (m.observations.isEmpty()) tr("Nothing on this sign matches this station.")
        else m.observations.joinToString(" · ") { describe(it, tr) }
}
