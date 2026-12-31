package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.stations.StationRouter.ClosureInfo
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.Relaxed
import app.omniroute.santiago.stations.StationRouter.SectorTime
import app.omniroute.santiago.stations.StationRouter.SectorTimes
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal fun XY.json() = JSONArray().put(x).put(y)

internal fun XYL.json() = JSONArray().put(x).put(y).put(level)

internal fun <T> Iterable<T>.array(item: (T) -> Any) = JSONArray().also { a -> for (v in this) a.put(item(v)) }

internal fun Prefs.json(): JSONObject =
    JSONObject()
        .put("day", day ?: StationRouter.today())
        .put("stepFree", stepFree)
        .put("wheelchair", wheelchair)
        .put("fewerStairs", fewerStairs)
        .put("noEscalators", noEscalators)
        .put("walkKmh", walkKmh.takeIf { it.isFinite() })
        .put("timed", timed)

private fun Endpoint.json(): JSONObject =
    when (this) {
        is Endpoint.Node -> JSONObject().put("node", index)
        is Endpoint.Entrance -> JSONObject().put("entrance", name)
        is Endpoint.Position ->
            JSONObject()
                .put("xy", xy.json())
                .put("level", level)
                .put("number", number)
                .put("uic", uic)
                .put("tolerance", tolerance)
                .put("within", within)
        is Endpoint.Stop ->
            JSONObject()
                .put(
                    "stop",
                    JSONObject()
                        .put("uic", ref.uic)
                        .put("ref", ref.ref)
                        .put("sector", ref.sector)
                        .put("at", ref.at?.json()),
                )
                .put("xy", fallback?.json())
                .put("level", level)
                .put("number", number)
    }

private fun JSONArray.point() = XYL(getDouble(0), getDouble(1), getDouble(2))

private fun <T> JSONArray.items(read: JSONArray.(Int) -> T) = List(length()) { read(it) }

internal fun JSONObject.text(field: String) = if (isNull(field)) null else getString(field)

private fun JSONObject.index(field: String) = if (isNull(field)) null else getInt(field)

private fun JSONObject.closure() =
    ClosureInfo(
        getString("what"),
        text("kind"),
        text("name"),
        text("ref"),
        text("mode"),
        text("note"),
        text("from"),
        text("until"),
    )

private fun JSONObject.route(model: Station3D.Model) =
    StationRouter.Route(
        points = getJSONArray("points").items { getJSONArray(it).point() },
        nodes = getJSONArray("nodes").items { getInt(it) },
        length = getInt("length"),
        seconds = getInt("seconds"),
        steps = getJSONArray("steps").items { RouterWords.step(getJSONObject(it)) },
        dists = getJSONArray("dists").items { getDouble(it) },
        edges = getJSONArray("edges").items { getInt(it) },
        fromDist = getDouble("fromDist"),
        toDist = getDouble("toDist"),
        same = getBoolean("same"),
        relaxed =
            getJSONArray("relaxed").items {
                when (getString(it)) {
                    "wheelchair" -> Relaxed.WHEELCHAIR
                    "stepFree" -> Relaxed.STEP_FREE
                    else -> Relaxed.NO_ESCALATORS
                }
            },
        closed = getJSONArray("closed").items { getJSONObject(it).closure() },
        incomplete = getBoolean("incomplete"),
        throughClosed = getBoolean("throughClosed"),
        blocked = getBoolean("blocked"),
        fromAssumed = optJSONObject("fromAssumed")?.let(RouterWords::assumed),
        toAssumed = optJSONObject("toAssumed")?.let(RouterWords::assumed),
        notice = text("notice"),
        fromStop = index("fromStop")?.let { model.stops[it] },
        toStop = index("toStop")?.let { model.stops[it] },
        fromSectors = optJSONArray("fromSectors")?.items { getString(it) },
        toSectors = optJSONArray("toSectors")?.items { getString(it) },
        fromAt = getBoolean("fromAt"),
        toAt = getBoolean("toAt"),
        isLaid = getBoolean("laid"),
        floors = model.levels,
    )

private fun ask(rule: RuleName, what: String, question: JSONObject): Any? =
    Rules.ask(rule, JSONObject().put(what, question))

/** The coaches and the doors of trains that follow each other (ways/ride.rs), for each what to say of it. */
internal fun ridePlans(ride: JSONObject): JSONArray? = ask(RuleName.WAYS, "ride", ride) as? JSONArray

/** An opened station. Without its [id] it has no answers. */
internal class StationRules(private val model: Station3D.Model, val id: Long?) {
    private fun ask(what: String, from: Any?, to: Any? = null, p: Prefs = Prefs()): JSONObject? {
        val q = JSONObject().put("id", id ?: return null).put("what", what).put("prefs", p.json())
        q.put("from", if (from is Endpoint) from.json() else from).put("to", if (to is Endpoint) to.json() else to)
        val isWay = what == "route" || what == "walk"
        if (isWay) q.put("exact", true)
        return ask(if (isWay) RuleName.STATION_STEPS else RuleName.WAYS, "ask", q) as? JSONObject
    }

    /** [laid]: along the line somebody walks on the floors, not along the graph's. It takes longer to find. */
    fun route(from: Endpoint, to: Endpoint, p: Prefs, laid: Boolean = false): StationRouter.Route? {
        val route = ask(if (laid) "walk" else "route", from, to, p)?.optJSONObject("directions") ?: return null
        return try {
            route.route(model)
        } catch (_: JSONException) {
            null
        }
    }

    fun sectors(from: Endpoint, to: Endpoint, p: Prefs): SectorTimes? {
        val times = ask("sectors", from, to, p)?.optJSONObject("times") ?: return null
        val list =
            times.getJSONArray("sectors").items {
                with(getJSONObject(it)) {
                    SectorTime(getString("name"), getInt("seconds"), getInt("length"), text("via"), optBoolean("warn"))
                }
            }
        return SectorTimes(times.getString("best"), list, times.getInt("spreadSeconds"))
    }

    /** The one of a train's [doors] at [stop] with the shortest walk to it. Null: there is a way to none of them. */
    fun door(from: Endpoint, stop: Endpoint.Stop, doors: List<StationTrain.Door>, p: Prefs): StationTrain.Door? {
        val places = doors.array { JSONObject().put("xy", it.spot.json()).put("sector", it.sector) }
        val walks = ask("doors", from, stop.json().put("doors", JSONArray().put(places)), p)?.optJSONArray("walks")
        return walks?.optJSONArray(0)?.optJSONObject(0)?.let { doors[it.getInt("to")] }
    }

    /** Whether the model has the platform or bay of a timetable. */
    fun has(end: StationWire.Endpoint): Boolean {
        val query =
            JSONObject()
                .put("uic", end.uic)
                .put("ref", end.reference)
                .put("number", end.number)
                .put("xy", end.position?.let { model.toLocal(it.lat, it.lon).json() })
                .put("tolerance", end.tolerance)
        return ask("boarding", query)?.index("stop") != null
    }

    /** An open entrance right there, and its node in the graph. */
    fun entrance(at: Endpoint.Position, day: String): Pair<Station3D.Entrance, Endpoint.Node>? {
        val r = ask("entrance", at, p = Prefs(day = day)) ?: return null
        return Pair(model.entrances[r.index("entrance") ?: return null], Endpoint.Node(r.getInt("node")))
    }

    data class Access(val direct: Endpoint?, val join: Endpoint.Position?, val doors: List<Int>)

    fun access(at: Endpoint.Position, day: String): Access? {
        val r = ask("access", at, p = Prefs(day = day))?.optJSONObject("access") ?: return null
        fun place(xy: XY, level: Double) = Endpoint.Position(xy, level, within = JOIN_M)
        val direct =
            r.index("node")?.let { Endpoint.Node(it) }
                ?: if (r.isNull("level")) null else place(at.xy, r.getDouble("level"))
        val join = r.optJSONArray("join")?.point()?.let { place(it.xy, it.level) }
        return Access(direct, join, r.getJSONArray("doors").items { getInt(it) })
    }

    /** The level of a place on an open way of its floor. */
    fun path(at: Endpoint.Position, day: String) = level("path", at, day)

    /** The level of a place in a hall or passage that has a way beside it. */
    fun hall(at: Endpoint.Position, day: String) = level("hall", at, day)

    private fun level(what: String, at: Endpoint.Position, day: String) =
        ask(what, at, p = Prefs(day = day))?.takeUnless { it.isNull("level") }?.getDouble("level")

    /** Whether this part of a street walk is worth its own view. */
    fun isSection(from: Endpoint, to: Endpoint, p: Prefs) = ask("section", from, to, p)?.getBoolean("shown") == true

    /** The levels of places whose floors are known by their numbers. */
    fun floors(places: List<Pair<XY, Double>>): List<Double?> {
        val query = places.array { (xy, number) -> JSONObject().put("xy", xy.json()).put("number", number) }
        val floors = ask("floors", query)?.optJSONArray("floors") ?: return places.map { null }
        return floors.items { if (isNull(it)) null else getDouble(it) }
    }

    /** Where a "train", or a tram or bus ("vehicle") stands, and the "usual" trains at the ends of a way. */
    fun vehicles(what: String, from: JSONObject): List<JSONObject> {
        val answer = ask(what, from) ?: return emptyList()
        return answer.optJSONArray("layouts")?.items { getJSONObject(it) }
            ?: listOfNotNull(answer.optJSONObject("layout"))
    }

    /** What the station announces on a day. */
    fun notices(day: String): List<String> =
        ask("closures", null, p = Prefs(day = day))
            ?.getJSONObject("closures")
            ?.getJSONArray("notices")
            ?.items { getJSONObject(it).getString("text") }
            .orEmpty()

    private companion object {
        const val JOIN_M = 2.0
    }
}
