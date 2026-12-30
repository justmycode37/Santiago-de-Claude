package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/** One on-device ride check for both guidance and nearby vehicle lookup. */
internal object RideDetect {
    data class Stop(val seq: Int, val km: Double, val arr: Long?, val dep: Long?) // times: unix s

    data class Candidate(
        val key: String,
        val planned: Boolean,
        val live: Boolean,
        val path: List<LL>,
        val stops: List<Stop>,
        val continues: Boolean = false,
    )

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

        data class Ride(val cand: Candidate, val match: Match) : Decision()
    }

    private fun LL.point() = JSONArray().put(lon).put(lat)

    private fun Fix.json() =
        JSONObject()
            .put("ll", ll.point())
            .put("t", t.toDouble())
            .put("acc", acc)
            .put("speed", speed?.toDouble())
            .put("course", bearing?.toDouble())

    private fun Stop.json() = JSONObject().put("seq", seq).put("km", km).put("arr", arr).put("dep", dep)

    private fun Candidate.json() =
        JSONObject()
            .put("key", key)
            .put("planned", planned)
            .put("live", live)
            .put("path", JSONArray(path.map { it.point() }))
            .put("stops", JSONArray(stops.map { it.json() }))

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
        cands: List<Candidate> = emptyList(),
        crowded: Boolean = false,
    ) =
        dispatch(
            JSONObject()
                .put("ask", "watch")
                .put("now", now)
                .put("watch", event)
                .put("fixes", JSONArray(fixes.map { it.json() }))
                .put("cands", JSONArray(cands.map { it.json() }))
                .put("crowded", crowded),
        )

    fun decision(d: JSONObject, cands: List<Candidate>): Decision? =
        when (d.getString("kind")) {
            "planned" -> Decision.Planned(d.getBoolean("strong"))
            "none" -> Decision.None
            "unsure" -> Decision.Unsure
            "ride" -> Decision.Ride(cands[d.getInt("index")], d.getJSONObject("match").match())
            else -> null
        }

    /** The journey's rides as candidates. */
    fun candidates(m: TripModel): List<Candidate> =
        m.rides.map { r ->
            Candidate(
                key = r.leg.key,
                planned = true,
                live = r.live != null || r.stops.any { it.live },
                path = r.line,
                continues = m.journey.exitIndex(r.index) != r.index,
                stops =
                    r.stops.mapIndexed { k, c -> Stop(c.seq, r.stopKm[k], c.arrMs()?.div(1000), c.depMs()?.div(1000)) },
            )
        }
}
