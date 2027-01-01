package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.BBox
import kante.v1.Vehicle
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

/** The vehicles around, for "Looks like you are on the 10: update route?" ([Following]). */
internal object NearbyTrips {
    /** A vehicle picked: its trip, metres from you to its way, and the way it goes (deg). */
    data class Pick(val tripId: String, val serviceDate: String, val d: Double, val heading: Double?)

    /**
     * What picks() found: the trips to ask for (best first), and whether too many go your way right beside you to look
     * at all of them (a station's throat).
     */
    data class Picked(val picks: List<Pick>, val crowded: Boolean)

    /** Half the side of the box to ask about (m): two minutes of travel at your speed, 900 m to 3 km. */
    fun halfFor(speedMs: Double): Double = min(3000.0, max(900.0, speedMs * 120))

    fun boxAround(here: LL, halfM: Double): BBox {
        val sw = Geo.offset(here, -halfM, -halfM)
        val ne = Geo.offset(here, halfM, halfM)
        return BBox.newBuilder().setSouthWest(sw.coord()).setNorthEast(ne.coord()).build()
    }

    fun picks(here: LL, heading: Double?, vehicles: List<Vehicle>, max: Int): Picked {
        fun point(p: LL) = JSONArray().put(p.lon).put(p.lat)
        val rows = vehicles.filter { it.hasFrom() && it.hasTo() }
        val facts = rows.map { v ->
            JSONObject()
                .put("key", tripKey(v.tripId, v.serviceDate))
                .put("extra", v.extra)
                .put("from", point(v.from.ll()))
                .put("to", point(v.to.ll()))
                .put("point", if (v.hasPoint()) point(v.point.ll()) else null)
                .put("next", if (v.onward.hasTo()) point(v.onward.to.ll()) else null)
                .put("heading", if (v.hasHeading()) v.heading else null)
                .put("path", v.way.path)
                .put("onward", v.onward.way.path)
                .put("behind", v.behind.path)
        }
        val out =
            Rules.ask(
                RuleName.RIDE,
                JSONObject()
                    .put("ask", "pick")
                    .put("now", 0)
                    .put(
                        "pick",
                        JSONObject()
                            .put("here", point(here))
                            .put("heading", heading)
                            .put("vehicles", JSONArray(facts))
                            .put("limit", max),
                    ),
            ) as? JSONObject ?: return Picked(emptyList(), false)
        val picks = out.getJSONArray("picks")
        return Picked(
            List(picks.length()) {
                val row = picks.getJSONObject(it)
                val v = rows[row.getInt("index")]
                Pick(
                    v.tripId,
                    v.serviceDate,
                    row.getDouble("d"),
                    if (row.isNull("heading")) null else row.getDouble("heading"),
                )
            },
            out.getBoolean("crowded"),
        )
    }
}
