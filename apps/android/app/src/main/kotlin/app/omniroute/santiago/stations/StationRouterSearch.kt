package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.stations.StationRouter.ClosureInfo
import app.omniroute.santiago.stations.StationRouter.End
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.Relaxed
import app.omniroute.santiago.stations.StationRouter.SectorTime
import app.omniroute.santiago.stations.StationRouter.SectorTimes
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

private fun XY.json() = JSONArray().put(x).put(y)

internal fun XYL.json() = JSONArray().put(x).put(y).put(level)

private fun Station3D.Closure.json() = JSONObject().put("from", from).put("until", until).put("note", note)

internal fun <T> Iterable<T>.array(item: (T) -> Any) = JSONArray().also { a -> for (v in this) a.put(item(v)) }

/** Send geometry only. Rust selects the obstacles, walls and track heights relevant to the walk. */
private fun StationSolid.routing(): JSONObject {
    fun line(level: Double, points: List<XY>) = JSONObject().put("level", level).put("line", points.array { it.json() })
    fun block(level: Double, ring: List<XY>) = JSONObject().put("level", level).put("ring", ring.array { it.json() })
    return JSONObject()
        .put("levels", levels.array { JSONObject().put("id", it.id).put("z", it.z) })
        .put(
            "slabs",
            slabs.array { s ->
                JSONObject().put("level", s.level).put("rings", s.rings.array { ring -> ring.array { it.json() } })
            },
        )
        .put("rooms", rooms.array { block(it.level, it.ring) })
        .put("walls", walls.array { line(it.level, it.line).put("kind", it.kind) })
        .put("tracks", tracks.array { t -> JSONObject().put("z", t.z).put("line", t.line.array { it.json() }) })
        .put(
            "av",
            av?.let { survey ->
                JSONObject()
                    .put("pillars", survey.pillars.array { block(it.level, it.ring) })
                    .put("walls", survey.walls.array { line(it.level, it.line) })
            },
        )
}

/** The public parts of the model that kante-ways needs, once per station. */
private fun Station3D.Model.routing(solid: StationSolid?) =
    JSONObject()
        .put("name", name)
        .put(
            "graph",
            JSONObject()
                .put("nodes", graph.nodes.array { it.json() })
                .put(
                    "edges",
                    graph.edges.array { e ->
                        JSONObject()
                            .put("a", e.a)
                            .put("b", e.b)
                            .put("kind", e.kind)
                            .put("len", e.len)
                            .put("oneway", e.oneway)
                            .put("outdoor", e.outdoor)
                            .put("incline", e.incline)
                            .put("wheelchair", e.wheelchair)
                            .put("name", e.name)
                            .put("closed", e.closed?.json())
                    },
                ),
        )
        .put("levels", levels.array { JSONObject().put("id", it.id).put("z", it.z).put("name", it.name) })
        .put(
            "sectorSpans",
            sectorSpans.array { s ->
                JSONObject().put("ref", s.ref).put("name", s.name).put("a", s.a.json()).put("b", s.b.json())
            },
        )
        .put("solid", solid?.routing())
        .put(
            "areas",
            areas
                .filter { it.kind != Station3D.AreaKind.ROOM || it.closed != null }
                .array { a ->
                    JSONObject()
                        .put("level", a.level)
                        .put("kind", a.kind.name.lowercase())
                        .put("name", a.name)
                        .put("ring", a.ring.array { it.json() })
                        .put("holes", a.holes.array { ring -> ring.array { it.json() } })
                        .put("refs", JSONArray(a.refs))
                        .put("closed", a.closed?.json())
                },
        )
        .put(
            "connectors",
            connectors
                .filter { solid != null || it.closed != null }
                .array { c ->
                    JSONObject()
                        .put("kind", c.kind)
                        .put("width", c.width)
                        .put("line", c.line.array { it.json() })
                        .put("xy", c.xy?.json())
                        .put("levels", JSONArray(c.levels))
                        .put("name", c.name)
                        .put("closed", c.closed?.json())
                },
        )
        .put(
            "stops",
            stops.array { s ->
                JSONObject()
                    .put("uic", s.uic)
                    .put("ref", s.ref)
                    .put("mode", s.mode)
                    .put("name", s.name)
                    .put("xy", s.xy.json())
                    .put("at", s.at?.json())
                    .put("level", s.level)
                    .put("node", s.node)
                    .put("nodes", JSONArray(s.nodes))
                    .put("closed", s.closed?.json())
            },
        )
        .put(
            "entrances",
            entrances.array { e ->
                JSONObject()
                    .put("name", e.name)
                    .put("node", e.node)
                    .put("xy", e.xy.json())
                    .put("level", e.level)
                    .put("closed", e.closed?.json())
            },
        )
        .put(
            "sectors",
            sectors.array { s ->
                JSONObject().put("name", s.name).put("ref", s.ref).put("node", s.node).put("xy", s.xy?.json())
            },
        )

private fun Endpoint.json(): JSONObject =
    when (this) {
        is Endpoint.Node -> JSONObject().put("node", index)
        is Endpoint.Entrance -> JSONObject().put("entrance", name)
        is Endpoint.Position -> JSONObject().put("xy", xy.json()).put("level", level)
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
    }

private fun JSONArray.point() = XYL(getDouble(0), getDouble(1), getDouble(2))

private fun <T> JSONArray.items(read: JSONArray.(Int) -> T) = List(length()) { read(it) }

internal fun JSONObject.text(field: String) = if (isNull(field)) null else getString(field)

private fun JSONObject.index(field: String) = if (isNull(field)) null else getInt(field)

private fun JSONObject.end() =
    End(
        node = index("node"),
        edge = optInt("edge", -1),
        s = getDouble("s"),
        point = getJSONArray("point").point(),
        dist = getDouble("dist"),
        stop = index("stop"),
        entrance = index("entrance"),
        onPlatform = getBoolean("onPlatform"),
        at = getBoolean("at"),
        sectors = optJSONArray("sectors")?.items { getString(it) },
    )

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
        floors = model.levels.map { it.id },
    )

internal class StationRules(private val model: Station3D.Model, private val solid: StationSolid? = null) {
    private var id: Long? = null

    @Synchronized
    fun load() {
        val loaded = Rules.ask(RuleName.WAYS, JSONObject().put("load", model.routing(solid))) as? JSONObject
        id = loaded?.getLong("id")
    }

    @Synchronized
    private fun ask(what: String, from: Endpoint, to: Endpoint?, p: Prefs): JSONObject? = ask(what, from.json(), to, p)

    @Synchronized
    private fun ask(what: String, from: JSONObject, to: Endpoint?, p: Prefs): JSONObject? {
        if (id == null) load()
        val prefs =
            JSONObject()
                .put("day", Station3D.Closure.validDay(p.day) ?: StationRouter.today())
                .put("stepFree", p.stepFree)
                .put("wheelchair", p.wheelchair)
                .put("fewerStairs", p.fewerStairs)
                .put("noEscalators", p.noEscalators)
                .put("walkKmh", p.walkKmh.takeIf { it.isFinite() })
        val q = JSONObject().put("what", what).put("from", from).put("to", to?.json()).put("prefs", prefs)
        fun run(): JSONObject? {
            val key = id ?: return null
            val directions = what == "route" || what == "walk"
            val rule = if (directions) RuleName.STATION_STEPS else RuleName.WAYS
            if (directions) q.put("exact", true)
            return Rules.ask(rule, JSONObject().put("ask", q.put("id", key))) as? JSONObject
        }
        val first = run() ?: return null
        if (!first.optBoolean("expired")) return first
        load()
        return run()
    }

    fun route(from: Endpoint, to: Endpoint, p: Prefs): StationRouter.Route? {
        val route = ask(if (solid == null) "route" else "walk", from, to, p)?.optJSONObject("directions") ?: return null
        return try {
            route.route(model)
        } catch (_: JSONException) {
            null
        }
    }

    fun boarding(end: StationWire.Endpoint, viewer: Boolean): Station3D.Stop? {
        val point = end.position?.let { model.toLocal(it.lat, it.lon) }
        val query =
            JSONObject()
                .put("uic", end.uic)
                .put("ref", end.reference.orEmpty())
                .put("level", end.level)
                .put("xy", point?.json())
                .put("tolerance", end.tolerance)
                .put("viewer", viewer)
        return ask("boarding", query, null, Prefs())?.index("stop")?.let(model.stops::getOrNull)
    }

    fun entrance(xy: XY, level: Double?, day: String) =
        ask("entrance", Endpoint.Position(xy, level), null, Prefs(day = day))?.index("node")

    data class Access(val direct: Endpoint?, val join: Endpoint.Position?, val doors: List<Int>)

    fun access(xy: XY, level: Double?, day: String): Access? {
        val r =
            ask("access", Endpoint.Position(xy, level), null, Prefs(day = day))?.optJSONObject("access") ?: return null
        val direct =
            r.index("node")?.let { Endpoint.Node(it) }
                ?: if (r.isNull("level")) null else Endpoint.Position(xy, r.getDouble("level"))
        val join = r.optJSONArray("join")?.point()?.let { Endpoint.Position(it.xy, it.level) }
        return Access(direct, join, r.getJSONArray("doors").items { getInt(it) })
    }

    fun snap(xy: XY, level: Double?, day: String) =
        ask("snap", Endpoint.Position(xy, level), null, Prefs(day = day))?.optJSONObject("hit")?.end()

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
}
