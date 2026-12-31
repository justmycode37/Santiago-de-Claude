package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Line
import org.json.JSONArray
import org.json.JSONObject

/** One on-device ride check for both guidance and nearby vehicle lookup. */
internal object RideDetect {
    data class Stop(val seq: Int, val km: Double, val arr: Long?, val dep: Long?) // unix s

    /** A ride of the journey as it is laid out here. A trip nearby is given whole ([NearbyTrips.candidateOf]). */
    data class Candidate(
        val key: String,
        val live: Boolean,
        val path: List<LL>,
        val stops: List<Stop>,
        val continues: Boolean = false,
        val line: String = "",
        /** The stations it stops at, and whether its end has been reached. */
        val stations: List<String> = emptyList(),
        val got: Boolean = false,
        val cancelled: Boolean = false,
    ) {
        fun json(): JSONObject =
            JSONObject()
                .put("key", key)
                .put("planned", true)
                .put("live", live)
                .put("cancelled", cancelled)
                .put("path", JSONArray(path.map(::point)))
                .put("stops", JSONArray(stops.map { it.json() }))
    }

    fun lineKey(line: Line) = "${line.modeValue}|${line.category}|${line.name}"

    data class Match(
        val key: String,
        val score: Double,
        val boardSeq: Int,
        val lastSeq: Int,
        val nextSeq: Int?,
        val km: Double,
    )

    sealed class Decision {
        data class Planned(val strong: Boolean) : Decision()

        object None : Decision()

        object Unsure : Decision()

        data class Ride(val match: Match) : Decision()
    }

    fun point(p: LL): JSONArray = JSONArray().put(p.lon).put(p.lat)

    private fun Fix.json() =
        JSONObject()
            .put("ll", point(ll))
            .put("t", t.toDouble())
            .put("acc", acc)
            .put("speed", speed?.toDouble())
            .put("course", bearing?.toDouble())

    private fun Stop.json() = JSONObject().put("seq", seq).put("km", km).put("arr", arr).put("dep", dep)

    private fun JSONObject.match() =
        Match(
            getString("key"),
            getDouble("score"),
            getInt("boardSeq"),
            getInt("lastSeq"),
            if (isNull("nextSeq")) null else getInt("nextSeq"),
            getDouble("km"),
        )

    private fun dispatch(question: JSONObject) = Rules.ask(RuleName.RIDE, question) as? JSONObject

    fun pick(search: JSONObject) = dispatch(JSONObject().put("ask", "pick").put("now", 0).put("pick", search))

    fun watch(
        event: JSONObject,
        now: Long,
        fixes: List<Fix> = emptyList(),
        cands: List<JSONObject> = emptyList(),
        crowded: Boolean = false,
    ) =
        dispatch(
            JSONObject()
                .put("ask", "watch")
                .put("now", now)
                .put("watch", event)
                .put("fixes", JSONArray(fixes.map { it.json() }))
                .put("cands", JSONArray(cands))
                .put("crowded", crowded),
        )

    fun decision(d: JSONObject): Decision? =
        when (d.getString("kind")) {
            "planned" -> Decision.Planned(d.getBoolean("strong"))
            "none" -> Decision.None
            "unsure" -> Decision.Unsure
            "ride" -> Decision.Ride(d.getJSONObject("match").match())
            else -> null
        }

    /** The journey's rides as candidates. */
    fun candidates(m: TripModel, got: Set<Int> = emptySet()): List<Candidate> =
        m.rides.map { r ->
            Candidate(
                key = r.leg.key,
                live = r.live != null || r.stops.any { it.live },
                path = r.line,
                continues = r.leg.stayOnBoard || m.journey.exitIndex(r.index) != r.index,
                line = lineKey(r.leg.line),
                stations = r.stops.filterNot { it.skipped }.map { it.quay.stationId },
                got = r.index in got,
                cancelled = r.live?.trip?.cancelled ?: r.leg.cancelled,
                stops =
                    r.stops.mapIndexed { k, c -> Stop(c.seq, r.stopKm[k], c.arrMs()?.div(1000), c.depMs()?.div(1000)) },
            )
        }
}
