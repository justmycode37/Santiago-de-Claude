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

    data class Seen(val key: String, val at: Long, val n: Int)

    data class Detection(
        val window: List<Fix>,
        val heading: Double?,
        val decision: Decision,
        val seen: Seen?,
        val sure: Boolean,
    )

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

    /** No result when stationary or when this phone has no rules library. */
    fun detect(fixes: List<Fix>, cands: List<Candidate>, now: Long, seen: Seen?, crowded: Boolean): Detection? {
        if (!Rules.isThere) return null
        val question =
            JSONObject()
                .put("ask", "detect")
                .put("fixes", JSONArray(fixes.map { it.json() }))
                .put("now", now.toDouble())
                .put("cands", JSONArray(cands.map { it.json() }))
                .put("crowded", crowded)
                .put("seen", seen?.let { JSONObject().put("key", it.key).put("at", it.at.toDouble()).put("n", it.n) })
        val answer = Rules.ask(RuleName.RIDE, question) as? JSONObject ?: return null
        val d = answer.getJSONObject("decision")
        val decision =
            when (d.getString("kind")) {
                "planned" -> Decision.Planned(d.getBoolean("strong"))
                "none" -> Decision.None
                "unsure" -> Decision.Unsure
                // A planned leg and its longer, complete trip can share the same key.
                "ride" -> Decision.Ride(cands[d.getInt("index")], d.getJSONObject("match").match())
                else -> return null
            }
        val indices = answer.getJSONArray("indices")
        return Detection(
            (0 until indices.length()).map { fixes[indices.getInt(it)] },
            if (answer.isNull("heading")) null else answer.getDouble("heading"),
            decision,
            answer.optJSONObject("seen")?.let { Seen(it.getString("key"), it.getLong("at"), it.getInt("n")) },
            answer.getBoolean("sure"),
        )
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
